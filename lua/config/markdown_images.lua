local M = {}

-- Pictures of a Markdown buffer, drawn by the kitty graphics protocol with
-- nothing but nvim: no rendering plugin, no decoder to run.
--
--   * `![alt](path)` and `<img src="path" [width="N"]>` are found outside
--     code fences (`find`);
--   * the room for a picture is made with blank `virt_lines` under its line,
--     so it scrolls and folds with the text (`layout`);
--   * a PNG or GIF is decoded and resized here to the size it will have on
--     screen (`png`, `gif`, `resize`) and shown with `vim.ui.img`, the
--     image API of nvim 0.13 (kitty graphics protocol): the terminal draws
--     it in the cells the module asks for, and the TUI keeps it in step
--     with its own output. Each picture is placed again after every redraw,
--     in every window that shows the buffer;
--   * the size of a terminal cell comes from the terminal itself
--     (`cell_size`: `TIOCGWINSZ` reports the window in pixels, the same
--     call kitty's own icat makes). Without it (no tty, another terminal,
--     an override) a cell of `vim.g.markdown_cell_size` is assumed.
--
-- JPEG, WebP and SVG are not decoded: their line keeps the name that
-- config/markdown_view.lua draws.

local api, uv = vim.api, vim.uv
local ns = api.nvim_create_namespace 'markdown_images'
local APC, ST = '\27_G', '\27\\'
local FILETYPES = { markdown = true, quarto = true, rmd = true }
local MAX_HEIGHT = 0.45 -- of the lines of the window
local MAX_GIF_PIXELS = 1500000 -- decoding is pure Lua: larger GIFs keep their name
local CHUNK = 3072 -- raw bytes per transmission chunk (4096 of base64)

---@type {cell: table?, fd: number?, next_id: number, loaded: table<number, table>, images: table<number, table>, placed: table<number, number[]>, pending: boolean}
local state = { loaded = {}, images = {}, inline = {}, pending = false }

local function prose(bufnr) return FILETYPES[vim.bo[bufnr].filetype] or false end
local function writable(bufnr) return api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].buftype == '' and prose(bufnr) end

local ok_ffi, ffi = pcall(require, 'ffi')
if ok_ffi then
  ffi.cdef [[
    typedef struct { unsigned short rows, cols, xpixel, ypixel; } markdown_images_winsize;
    int ioctl(int fd, unsigned long request, ...);
    typedef unsigned char Bytef;
    typedef unsigned long uLong;
    typedef unsigned long uLongf;
    int uncompress(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen);
    int compress2(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, int level);
  ]]
end
local bit = require 'bit'
local CRC = {}
for index = 0, 255 do
  local value = index
  for _ = 1, 8 do
    value = bit.band(value, 1) ~= 0 and bit.bxor(bit.rshift(value, 1), 0xedb88320) or bit.rshift(value, 1)
  end
  CRC[index] = value
end
local zlib = ok_ffi and ffi.load 'z' or nil

--- `{ width, height }` of a terminal cell in pixels, or nil when unknown.
function M.cell_size()
  if state.cell then return state.cell end
  local set = vim.g.markdown_cell_size
  if type(set) == 'table' and type(set[1]) == 'number' and type(set[2]) == 'number' then
    state.cell = { width = set[1], height = set[2] }
    return state.cell
  end
  if ok_ffi and vim.fn.has 'ttyout' == 1 then
    -- TIOCGWINSZ: Linux and macOS disagree on the number.
    local request = jit.os == 'OSX' and 0x40087468 or 0x5413
    local size = ffi.new 'markdown_images_winsize'
    if ffi.C.ioctl(1, request, size) == 0 and size.cols > 0 and size.rows > 0 and size.xpixel > 0 and size.ypixel > 0 then
      state.cell = { width = size.xpixel / size.cols, height = size.ypixel / size.rows }
      return state.cell
    end
  end
  return nil
end

--- Whether pictures can be drawn at all: the image API of nvim and a
--- terminal that speaks the kitty graphics protocol.
function M.supported()
  local ok, yes = pcall(function() return (vim.ui.img._supported()) end)
  return ok and yes or false
end

-- ------------------------------------------------------------ pure decisions

--- The pictures of a document: `{ row, col, path, width?, alt? }` with 0-based
--- rows and byte columns, outside code fences. `width` is the pixel width of
--- an `<img width="N">` tag.
function M.find(lines)
  local out, fence = {}, nil
  for index, line in ipairs(lines) do
    local marker = line:match '^%s*(`+)' or line:match '^%s*(~+)'
    if marker and #marker >= 3 then
      local char = marker:sub(1, 1)
      if fence == char then
        fence = nil
      elseif fence == nil then
        fence = char
      end
    elseif fence == nil then
      for at, alt, path in line:gmatch '()!%[([^]]*)%]%(([^)%s]+)[^)]*%)' do
        out[#out + 1] = { row = index - 1, col = at - 1, path = path, alt = alt }
      end
      for at, tag in line:gmatch '()(<img[^>]*>)' do
        local path = tag:match 'src%s*=%s*["\']([^"\']+)["\']'
        if path then out[#out + 1] = { row = index - 1, col = at - 1, path = path, width = tonumber(tag:match 'width%s*=%s*["\']?(%d+)') } end
      end
    end
  end
  return out
end

local function be16(data, at) return data:byte(at) * 256 + data:byte(at + 1) end
local function le16(data, at) return data:byte(at) + data:byte(at + 1) * 256 end

--- `{ width, height, kind }` of a picture file from its header: `kind` is
--- `png`, `gif` or `other` (the last without a size).
function M.dimensions(path)
  local fd = uv.fs_open(path, 'r', 438)
  if not fd then return nil end
  local head = uv.fs_read(fd, 32) or ''
  uv.fs_close(fd)
  local out = { kind = 'other' }
  if head:sub(1, 8) == '\137PNG\r\n\26\n' then
    out.kind, out.width, out.height = 'png', be16(head, 17) * 65536 + be16(head, 19), be16(head, 21) * 65536 + be16(head, 23)
  elseif head:sub(1, 4) == 'GIF8' then
    out.kind, out.width, out.height = 'gif', le16(head, 7), le16(head, 9)
  end
  return out
end

--- The cells a picture takes: `{ cols, rows, width, height }` (the last two
--- in pixels on screen). A picture is never enlarged beyond its size unless
--- `width` (pixels) is asked for; it is kept inside `limit` columns and rows.
function M.fit(iw, ih, limit, cell, width)
  local scale = width and width / iw or math.min(limit.cols * cell.width / iw, limit.rows * cell.height / ih, 1)
  local w, h = iw * scale, ih * scale
  return { cols = math.max(1, math.ceil(w / cell.width - 0.001)), rows = math.max(1, math.ceil(h / cell.height - 0.001)), width = w, height = h }
end

local function deinterlace(row, height)
  local groups = { { 0, 8 }, { 4, 8 }, { 2, 4 }, { 1, 2 } }
  local at = row
  for _, group in ipairs(groups) do
    local start, step = group[1], group[2]
    local count = math.ceil((height - start) / step)
    if at < count then return start + at * step end
    at = at - count
  end
  return math.min(row, height - 1)
end

local function lzw(data, min_code, limit)
  local clear, stop = 2 ^ min_code, 2 ^ min_code + 1
  local size, next_code, dictionary, previous = min_code + 1, stop + 1, {}, nil
  for code = 0, clear - 1 do
    dictionary[code] = { code }
  end
  local out, count, acc, bits, at = {}, 0, 0, 0, 1
  while count < limit and at <= #data do
    acc, bits, at = acc + data:byte(at) * 2 ^ bits, bits + 8, at + 1
    while bits >= size and count < limit do
      local code = acc % 2 ^ size
      acc, bits = math.floor(acc / 2 ^ size), bits - size
      if code == clear then
        size, next_code, previous = min_code + 1, stop + 1, nil
      elseif code == stop then
        return out
      else
        local run = dictionary[code]
        if not run then
          run = {}
          for index, value in ipairs(previous) do
            run[index] = value
          end
          run[#run + 1] = previous[1]
        end
        for _, value in ipairs(run) do
          count = count + 1
          out[count] = value
          if count >= limit then break end
        end
        if previous then
          local joined = {}
          for index, value in ipairs(previous) do
            joined[index] = value
          end
          joined[#joined + 1] = run[1]
          dictionary[next_code] = joined
          next_code = next_code + 1
          if next_code == 2 ^ size and size < 12 then size = size + 1 end
        end
        previous = run
      end
    end
  end
  return out
end

--- A GIF as RGBA pixels: `data, width, height` (the first frame), or `nil,
--- reason`. Pure Lua, so only for pictures up to MAX_GIF_PIXELS pixels.
function M.gif(data)
  if data:sub(1, 4) ~= 'GIF8' then return nil, 'not a GIF' end
  local width, height = le16(data, 7), le16(data, 9)
  if width * height > MAX_GIF_PIXELS then return nil, 'too large to decode here' end
  local out = {}
  local flags, at, transparent = data:byte(11), 14, -1
  local function palette(size)
    local colors = {}
    for index = 1, size do
      colors[index] = { data:byte(at, at + 2) }
      at = at + 3
    end
    return colors
  end
  local gct = (flags & 0x80) ~= 0 and palette(2 ^ ((flags & 7) + 1)) or nil
  while at <= #data do
    local kind = data:byte(at)
    at = at + 1
    if kind == 0x3B then
      break
    elseif kind == 0x21 then
      local label = data:byte(at)
      at = at + 1
      if label == 0xF9 and data:byte(at) == 4 then transparent = (data:byte(at + 1) & 0x01) ~= 0 and data:byte(at + 4) or -1 end
      while data:byte(at) > 0 do
        at = at + data:byte(at) + 1
      end
      at = at + 1
    elseif kind == 0x2C then
      local left, top, iw, ih = le16(data, at), le16(data, at + 2), le16(data, at + 4), le16(data, at + 6)
      local lflags = data:byte(at + 8)
      at = at + 9
      local colors = (lflags & 0x80) ~= 0 and palette(2 ^ ((lflags & 7) + 1)) or gct
      local min_code, blocks = data:byte(at), {}
      at = at + 1
      while data:byte(at) > 0 do
        blocks[#blocks + 1] = data:sub(at + 1, at + data:byte(at))
        at = at + data:byte(at) + 1
      end
      local indices = lzw(table.concat(blocks), min_code, iw * ih)
      local interlaced = (lflags & 0x40) ~= 0
      for index = 1, iw * ih do
        local x, y = (index - 1) % iw, math.floor((index - 1) / iw)
        if interlaced then y = deinterlace(y, ih) end
        local dx, dy = left + x, top + y
        local color = colors and colors[indices[index] + 1]
        if dx < width and dy < height and color then
          out[dy * width + dx + 1] = string.char(color[1], color[2], color[3], indices[index] == transparent and 0 or 255)
        end
      end
      break
    else
      return nil, 'unexpected block'
    end
  end
  return table.concat(out), width, height
end

local function be32(data, at) return data:byte(at) * 16777216 + data:byte(at + 1) * 65536 + data:byte(at + 2) * 256 + data:byte(at + 3) end

--- RGBA pixels (`data`, `width`, `height`) at another size: every pixel of
--- the result is the average of the pixels of the source over its area.
function M.resize(data, width, height, target_width, target_height)
  if target_width == width and target_height == height then return data, width, height end
  local source, out = ffi.cast('uint8_t*', ffi.new('uint8_t[?]', 0)), nil
  source = ffi.cast('const uint8_t*', data)
  local size = target_width * target_height * 4
  if size > 64 * 1024 * 1024 then return nil, 'too large' end
  out = ffi.new('uint8_t[?]', size)
  local sx, sy = width / target_width, height / target_height
  local at = 0
  for y = 0, target_height - 1 do
    local y0, y1 = y * sy, math.min(height, (y + 1) * sy)
    for x = 0, target_width - 1 do
      local x0, x1 = x * sx, math.min(width, (x + 1) * sx)
      local r, g, b, a, n = 0, 0, 0, 0, 0
      for yy = math.floor(y0), math.ceil(y1) - 1 do
        local wy = math.min(y1, yy + 1) - math.max(y0, yy)
        if wy > 0 then
          for xx = math.floor(x0), math.ceil(x1) - 1 do
            local wx = math.min(x1, xx + 1) - math.max(x0, xx)
            if wx > 0 and xx < width and yy < height then
              local pixel = (yy * width + xx) * 4
              local weight = wx * wy
              r, g, b, a = r + source[pixel] * weight, g + source[pixel + 1] * weight, b + source[pixel + 2] * weight, a + source[pixel + 3] * weight
              n = n + weight
            end
          end
        end
      end
      if n > 0 then
        out[at], out[at + 1], out[at + 2], out[at + 3] = math.floor(r / n + 0.5), math.floor(g / n + 0.5), math.floor(b / n + 0.5), math.floor(a / n + 0.5)
      end
      at = at + 4
    end
  end
  return ffi.string(out, size), target_width, target_height
end

--- A PNG as RGBA pixels at the size it is to be shown: `data, width, height`,
--- or `nil, reason`. 8 and 16 bit pictures of every colour type, not
--- interlaced; zlib does the inflation.
function M.png(data, target_width, target_height)
  if data:sub(1, 8) ~= '\137PNG\r\n\26\n' then return nil, 'not a PNG' end
  local at, width, height, depth, color, palette, transparency, compressed = 9, 0, 0, 0, 0, nil, nil, {}
  while at + 12 <= #data + 1 do
    local length, kind = be32(data, at), data:sub(at + 4, at + 7)
    if kind == 'IHDR' then
      width, height, depth, color = be32(data, at + 8), be32(data, at + 12), data:byte(at + 16), data:byte(at + 17)
      if data:byte(at + 20) ~= 0 then return nil, 'interlaced PNG' end
    elseif kind == 'PLTE' then
      palette = data:sub(at + 8, at + 7 + length)
    elseif kind == 'tRNS' then
      transparency = data:sub(at + 8, at + 7 + length)
    elseif kind == 'IDAT' then
      compressed[#compressed + 1] = data:sub(at + 8, at + 7 + length)
    elseif kind == 'IEND' then
      break
    end
    at = at + length + 12
  end
  target_width, target_height = target_width or width, target_height or height
  local channels = ({ [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 })[color]
  if not channels or (depth ~= 8 and depth ~= 16) then return nil, 'unsupported PNG' end
  if width * height > 20 * 1024 * 1024 then return nil, 'too large' end
  local bytes, bpp = math.floor(depth / 8), channels * math.floor(depth / 8)
  local stride = width * bpp
  local raw = ffi.new('uint8_t[?]', height * (stride + 1))
  local size = ffi.new('uLongf[1]', height * (stride + 1))
  local source = table.concat(compressed)
  if zlib.uncompress(raw, size, ffi.cast('const Bytef*', source), #source) ~= 0 then return nil, 'corrupt PNG' end
  -- the filter of each row (None, Sub, Up, Average, Paeth) undone in place
  for row = 0, height - 1 do
    local line, previous = row * (stride + 1), (row - 1) * (stride + 1)
    local filter = raw[line]
    for column = 0, stride - 1 do
      local a = column >= bpp and raw[line + 1 + column - bpp] or 0
      local b = row > 0 and raw[previous + 1 + column] or 0
      local c = row > 0 and column >= bpp and raw[previous + 1 + column - bpp] or 0
      local value = raw[line + 1 + column]
      if filter == 1 then
        value = value + a
      elseif filter == 2 then
        value = value + b
      elseif filter == 3 then
        value = value + math.floor((a + b) / 2)
      elseif filter == 4 then
        local p, pa, pb, pc = a + b - c, math.abs(a + b - c - a), math.abs(a + b - c - b), math.abs(a + b - c - c)
        value = value + (pa <= pb and pa <= pc and a or pb <= pc and b or c)
      end
      raw[line + 1 + column] = value & 255
    end
  end
  local out = ffi.new('uint8_t[?]', width * height * 4)
  for row = 0, height - 1 do
    for column = 0, width - 1 do
      local from, to = row * (stride + 1) + 1 + column * bpp, (row * width + column) * 4
      local pixel = ffi.cast('uint8_t*', raw) + from
      local r, g, b, a
      if color == 3 then
        local index = pixel[0] * 3
        r, g, b = palette:byte(index + 1, index + 3)
        a = transparency and index / 3 < #transparency and transparency:byte(index / 3 + 1) or 255
      elseif color == 0 or color == 4 then
        r, g, b = pixel[0], pixel[0], pixel[0]
        a = color == 4 and pixel[bytes]
          or (transparency and (transparency:byte(1) * 256 + transparency:byte(2) == pixel[0] * (depth == 16 and 257 or 1)) and 0 or 255)
      else
        r, g, b = pixel[0], pixel[bytes], pixel[2 * bytes]
        a = color == 6 and pixel[3 * bytes] or 255
      end
      out[to], out[to + 1], out[to + 2], out[to + 3] = r, g, b, a
    end
  end
  return M.resize(ffi.string(out, width * height * 4), width, height, target_width, target_height)
end

-- ---------------------------------------------------------------- transmission

-- Straight to the terminal: nvim's own output is flushed between redraws.
--- RGBA pixels as a PNG file: the format the terminal draws reliably
--- (raw pixels are refused by kitty 0.51 without an error).
function M.encode_png(data, width, height)
  local source = ffi.new('uint8_t[?]', height * (1 + width * 4))
  for row = 0, height - 1 do
    ffi.copy(source + row * (1 + width * 4) + 1, data:sub(row * width * 4 + 1, (row + 1) * width * 4), width * 4)
  end
  local dest = ffi.new('uint8_t[?]', height * (1 + width * 4) + 1024)
  local size = ffi.new('uLongf[1]', height * (1 + width * 4) + 1024)
  if zlib.compress2(dest, size, source, height * (1 + width * 4), 3) ~= 0 then return nil, 'cannot compress' end
  local function crc(text)
    local value = 0xffffffff
    for index = 1, #text do
      value = bit.bxor(CRC[bit.band(value ~ text:byte(index), 255)], bit.rshift(value, 8))
    end
    return value ~ 0xffffffff
  end
  local function chunk(kind, body)
    -- the sum is a signed 32 bit number: its bytes, most significant first
    local sum, out = crc(kind .. body), {}
    for shift = 24, 0, -8 do
      out[#out + 1] = string.char(bit.band(bit.rshift(sum, shift), 255))
    end
    local n = #body
    return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) .. kind .. body .. table.concat(out)
  end
  return '\137PNG\r\n\26\n'
    .. chunk('IHDR', string.char(0, 0, math.floor(width / 256) % 256, width % 256, 0, 0, math.floor(height / 256) % 256, height % 256, 8, 6, 0, 0, 0))
    .. chunk('IDAT', ffi.string(dest, tonumber(size[0])))
    .. chunk('IEND', '')
end

-- --------------------------------------------------------------------- layout

--- `mdpage` (github.com/k33wee/mdpage): every picture format, SVG logos and
--- the badges as PNG of the size of cells. Optional: without it the pictures
--- are decoded here (PNG and GIF only).
local function mdpage(command, path, cols, rows, cell)
  if vim.fn.executable 'mdpage' ~= 1 then return nil end
  local result = vim
    .system({ 'mdpage', command, path, '--cols', tostring(cols), '--rows', tostring(rows), '--cell', ('%dx%d'):format(cell.width, cell.height) }, { text = false })
    :wait()
  if result.code ~= 0 then return nil, 'mdpage: ' .. vim.trim(vim.fn.iconv(result.stderr, 'utf-8', 'utf-8') or '') end
  return result.stdout
end

--- The room a picture takes, in cells, from `mdpage` (`nil` without it).
function M.size(path, limit, cell, width)
  if vim.fn.executable 'mdpage' ~= 1 then return nil end
  local args = {
    'mdpage',
    'picture-size',
    path,
    '--max-cols',
    tostring(limit.cols),
    '--max-rows',
    tostring(limit.rows),
    '--cell',
    ('%dx%d'):format(cell.width, cell.height),
  }
  if width then vim.list_extend(args, { '--width', tostring(width) }) end
  local result = vim.system(args, { text = true }):wait()
  if result.code ~= 0 then return nil end
  local cols, rows = result.stdout:match '^(%d+)%s+(%d+)'
  if not cols then return nil end
  return { cols = tonumber(cols), rows = tonumber(rows) }
end

--- A picture as `mdpage` gives it: a PNG exactly `cols`×`rows` cells big.
function M.picture(path, cols, rows, cell) return mdpage('picture', path, cols, rows, cell) end

--- The picture of a file at a size, decoded, resized and encoded as PNG.
local function pixels(path, stat, width, height)
  local fd = uv.fs_open(path, 'r', 438)
  local data = fd and uv.fs_read(fd, stat.size)
  if fd then uv.fs_close(fd) end
  if not data then return nil, 'cannot read' end
  local out, reason
  if data:sub(1, 8) == '\137PNG\r\n\26\n' then
    out, reason = M.png(data, width, height)
  else
    local raw, w, h = M.gif(data)
    out = raw and M.resize(raw, w, h, width, height)
  end
  if not out then return nil, reason end
  return M.encode_png(out, width, height)
end

--- The PNG of a file at a size: the same as long as the file does not change
--- or the window is not resized.
local function image_id(path, cols, rows, cell)
  local stat = uv.fs_stat(path)
  if not stat then return nil end
  local known = state.loaded[path]
  if known and known.mtime == stat.mtime.sec and known.size == stat.size and known.cols == cols and known.rows == rows then
    return known.png or 'no terminal'
  end
  -- the pictures of the old file, or size, go
  for _, images in pairs(state.images) do
    for _, image in ipairs(images) do
      if image.path == path and image.id then
        vim.ui.img.del(image.id)
        image.id = nil
      end
    end
  end
  local png, reason
  if M.supported() then
    if vim.fn.executable 'mdpage' == 1 then
      png, reason = M.picture(path, cols, rows, cell)
    else
      local data = pixels(path, stat, cols * cell.width, rows * cell.height)
      png = data
    end
    if not png then
      vim.notify('markdown_images: ' .. vim.fn.fnamemodify(path, ':t') .. ': ' .. tostring(reason or 'cannot decode'), vim.log.levels.WARN)
      return nil
    end
  end
  -- (without a terminal the layout still wants a placeholder)
  local id = png or 'no terminal'
  state.loaded[path] = { png = id ~= 'no terminal' and id or nil, mtime = stat.mtime.sec, size = stat.size, cols = cols, rows = rows }
  return id
end

--- The pictures on the text of a buffer (the badges) go: the page is made
--- again.
function M.clear_inline(bufnr)
  for _, image in ipairs(state.inline[bufnr] or {}) do
    if image.id then vim.ui.img.del(image.id) end
  end
  state.inline[bufnr] = nil
end

--- A picture of a badge (or any small picture) that covers `cols` cells of a
--- line, in place of its text, which stays to be selected. It is kept over
--- the layouts of the buffer.
--- (a picture of more lines than the one it covers, as a heading, takes
--- `above` lines over its own)
function M.add_inline(bufnr, row, col, cols, png, above)
  local list = state.inline[bufnr] or {}
  state.inline[bufnr] = list
  list[#list + 1] = { line = row, col = col, fit = { cols = cols, rows = 0 }, png = png, shown = false, above = above or 0 }
  M.schedule_place()
end

--- The room for every picture of the buffer: blank virtual lines under its
--- own line, as many as the picture is tall in the windows that show it.
function M.layout(bufnr)
  bufnr = bufnr or api.nvim_get_current_buf()
  if not writable(bufnr) then return end
  api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  -- the pictures of the layout that goes are forgotten
  for _, image in ipairs(state.images[bufnr] or {}) do
    if image.id then vim.ui.img.del(image.id) end
  end
  state.images[bufnr] = {}
  local pictures = M.find(api.nvim_buf_get_lines(bufnr, 0, -1, false))
  local cell = M.cell_size() or { width = 10, height = 18 }
  local limit = { cols = 78, rows = 20 }
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    local info = vim.fn.getwininfo(win)[1]
    if info then
      limit.cols = math.min(limit.cols, info.width - 1)
      limit.rows = math.min(limit.rows, math.floor(info.height * MAX_HEIGHT))
    end
  end
  -- (the page names its directory itself: its buffer has no file)
  local dir = vim.b[bufnr].markdown_dir or vim.fn.fnamemodify(api.nvim_buf_get_name(bufnr), ':p:h')
  -- the pictures of a line share its width: together they fit the window
  local groups, order, seen = {}, {}, {}
  for _, picture in ipairs(pictures) do
    local path = picture.path:match '^/' and picture.path or vim.fn.fnamemodify(dir .. '/' .. picture.path, ':p')
    -- remote pictures are not fetched
    local dims = not (picture.path:match '^%a[%w+.-]*:' or picture.path:match '^//') and (M.size(path, limit, cell, picture.width) or M.dimensions(path)) or nil
    local entry = { picture = picture, path = path, dims = dims }
    if dims and dims.cols and not dims.kind then
      if not seen[picture.row] then
        seen[picture.row] = { total = 0, members = {} }
        order[#order + 1] = picture.row
      end
      local group = seen[picture.row]
      group.members[#group.members + 1] = entry
      group.total = group.total + dims.cols
    elseif dims and dims.width and dims.kind ~= 'other' then
      if not seen[picture.row] then
        seen[picture.row] = { total = 0, members = {}, plain = true }
        order[#order + 1] = picture.row
      end
      local group = seen[picture.row]
      group.members[#group.members + 1] = entry
      group.total = group.total + (picture.width or dims.width)
    end
  end
  for _, row in ipairs(order) do
    local group = seen[row]
    local scale = group.plain and math.min(1, limit.cols * cell.width / math.max(1, group.total)) or 1
    local offset, plan, tallest = 0, {}, 0
    for _, entry in ipairs(group.members) do
      local picture, dims = entry.picture, entry.dims
      local fit
      if group.plain then
        fit = M.fit(dims.width, dims.height, limit, cell, (picture.width or dims.width) * scale)
        fit.width, fit.height = math.max(1, math.floor(fit.width)), math.max(1, math.floor(fit.height))
      else
        local cols = math.max(1, math.floor(dims.cols * scale))
        fit = { width = cols * cell.width, height = dims.rows * cell.height, cols = cols, rows = dims.rows }
      end
      plan[#plan + 1] = { entry = entry, fit = fit, offset = offset }
      offset = offset + fit.cols + 2
      tallest = math.max(tallest, fit.rows)
    end
    for index, item in ipairs(plan) do
      local entry, fit = item.entry, item.fit
      local picture = entry.picture
      local id = image_id(entry.path, fit.cols, fit.rows, cell)
      if id then
        -- (the room under the line is made once, as tall as its tallest picture)
        local blank = {}
        for _ = 1, (index == 1 and tallest or 0) do
          blank[#blank + 1] = { { ' ' } }
        end
        local mark = api.nvim_buf_set_extmark(bufnr, ns, picture.row, 0, { virt_lines = blank })
        local images = state.images[bufnr]
        images[#images + 1] = {
          mark = mark,
          line = picture.row,
          offset = item.offset,
          path = entry.path,
          png = type(id) == 'string' and id ~= 'no terminal' and id or nil,
          fit = fit,
          shown = false,
        }
      end
    end
  end
end

--- Draw the pictures of every window on the screen, after the redraw that
--- showed their lines: a picture whose line is in view is placed under the
--- line (or on its text, for a badge), cut at the bottom of its window; the
--- others are removed until they are in view again.
function M.place()
  state.pending = false
  if not M.supported() then return end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local bufnr = api.nvim_win_get_buf(win)
    local images = {}
    vim.list_extend(images, state.images[bufnr] or {})
    vim.list_extend(images, state.inline[bufnr] or {})
    if #images > 0 then
      local info = vim.fn.getwininfo(win)[1]
      for _, image in ipairs(images) do
        local mark = api.nvim_buf_get_extmark_by_id(bufnr, ns, image.mark or -1, {})
        local row = image.mark and mark[1] or image.line
        local col = image.mark and 1 or (image.col or 0) + 1
        -- the lines the picture has: from the one under its own to the bottom
        -- of the window (its own blank lines are not buffer lines)
        local at = row and vim.fn.screenpos(win, row + 1, col) or nil
        local bottom = vim.fn.win_screenpos(win)[2] + (info and info.height or 0) - 1
        if image.fit.rows == 0 then
          -- on the text of its line
          local shown = at and at.row - (image.above or 0) > 0 and at.col > 0 and vim.fn.foldclosed(row + 1) == -1
          if shown then
            local opts =
              { row = at.row - (image.above or 0), col = at.col, width = math.min(image.fit.cols, info.width - at.col + 1), height = 1 + (image.above or 0) }
            if image.id then
              vim.ui.img.set(image.id, opts)
            else
              image.id = vim.ui.img.set(image.png, opts)
            end
            image.shown = true
          elseif image.id then
            vim.ui.img.del(image.id)
            image.id, image.shown = nil, false
          end
        elseif image.png then
          if at then at.col = at.col + (image.offset or 0) end
          local visible = at and math.min(image.fit.rows, bottom - at.row) or 0
          if at and at.row > 0 and at.col > 0 and visible > 0 and vim.fn.foldclosed(row + 1) == -1 then
            -- (never wider than the window: kitty refuses a placement that
            -- runs past the edge of its window)
            local opts = { row = at.row + 1, col = at.col, width = math.min(image.fit.cols, info.width - at.col + 1), height = visible }
            if image.id then
              vim.ui.img.set(image.id, opts)
            else
              image.id = vim.ui.img.set(image.png, opts)
            end
            image.shown = true
          elseif image.id then
            -- out of sight: the picture goes (it is made again when it returns)
            vim.ui.img.del(image.id)
            image.id, image.shown = nil, false
          end
        end
      end
    end
  end
end

function M.schedule_place()
  if state.pending then return end
  state.pending = true
  vim.schedule(M.place)
end

--- Make the pictures go away until the next placement.
function M.clear()
  if not M.supported() then return end
  for _, list in pairs { state.images, state.inline } do
    for _, images in pairs(list) do
      for _, image in ipairs(images) do
        if image.id then
          vim.ui.img.del(image.id)
          image.id, image.shown = nil, false
        end
      end
    end
  end
end

--- Forget the pictures of the terminal (on leaving nvim).
function M.forget()
  if M.supported() then vim.ui.img.del(math.huge) end
  for path in pairs(state.loaded) do
    state.loaded[path] = nil
  end
  state.inline = {}
end

function M.setup()
  local group = api.nvim_create_augroup('markdown-images', { clear = true })
  -- Coalesce bursts of events: one layout per buffer per tick.
  local pending = {}
  local function schedule(bufnr)
    pending[bufnr] = true
    vim.schedule(function()
      if not pending[bufnr] then return end
      pending[bufnr] = nil
      M.layout(bufnr)
      M.schedule_place()
    end)
  end
  local function if_prose(bufnr, fn)
    if api.nvim_buf_is_valid(bufnr) and writable(bufnr) then fn(bufnr) end
  end
  api.nvim_create_autocmd('FileType', { group = group, pattern = { 'markdown', 'quarto', 'rmd' }, callback = function(args) schedule(args.buf) end })
  api.nvim_create_autocmd({ 'TextChanged', 'BufWritePost', 'InsertLeave' }, {
    group = group,
    callback = function(args) if_prose(args.buf, schedule) end,
  })
  -- While typing the markup is shown as it is: the pictures come back on leave.
  api.nvim_create_autocmd('InsertEnter', { group = group, callback = function(args) if_prose(args.buf, M.clear) end })
  -- A resized terminal may have other cells (a change of font size).
  api.nvim_create_autocmd({ 'VimResized', 'WinResized' }, {
    group = group,
    callback = function()
      state.cell = nil
      for bufnr in pairs(state.images) do
        if writable(bufnr) then schedule(bufnr) end
      end
      M.schedule_place()
    end,
  })
  api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, { group = group, callback = M.forget })
  api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(args)
      for _, image in ipairs(state.images[args.buf] or {}) do
        if image.id then vim.ui.img.del(image.id) end
      end
      state.images[args.buf] = nil
      state.inline[args.buf] = nil
    end,
  })
  -- Every redraw of a window may have moved its pictures.
  api.nvim_set_decoration_provider(ns, { on_win = function() M.schedule_place() end })
end

return M
