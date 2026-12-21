-- config/markdown_images.lua: pictures of a Markdown buffer through the kitty
-- graphics protocol. The terminal itself is not exercised here: without a tty
-- nothing is transmitted, and only the decisions and the layout are checked.
return function(test, eq)
  local api = vim.api
  local M = require 'config.markdown_images'
  local ns = api.nvim_create_namespace 'markdown_images'
  -- A 4x2 GIF: red, green, blue, yellow / yellow, blue, green, red.
  local GIF = 'R0lGODdhBAACAIEAAP8AAAD/AAAA////ACwAAAAABAACAAAIDAABBBAwYICAAAACAgA7'
  local function write(path, bytes)
    local fd = assert(io.open(path, 'wb'))
    fd:write(bytes)
    fd:close()
  end

  test('find(): the pictures outside code fences', function()
    local found = M.find {
      '![logo](docs/icon.png)',
      'text <img src="a b.png" width="88" alt="x"> more',
      '![remote](https://example.com/x.png)',
      '```',
      '![not a picture](in/fence.png)',
      '```',
      '~~~',
      '![also not](tilde.png)',
      '~~~',
      '![one](one.png "title")',
    }
    eq(vim.tbl_map(function(p) return { p.row, p.col, p.path, p.width } end, found), {
      { 0, 0, 'docs/icon.png', nil },
      { 1, 5, 'a b.png', 88 },
      { 2, 0, 'https://example.com/x.png', nil },
      { 9, 0, 'one.png', nil },
    })
    eq(found[2].alt, nil)
    eq(found[1].alt, 'logo')
  end)

  test('dimensions(): read from the header, without decoding', function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, 'p')
    write(dir .. '/a.png', string.char(137) .. 'PNG\r\n\26\n' .. string.rep('\0', 4) .. 'IHDR' .. '\0\0\1\0' .. '\0\0\0\192' .. string.rep('\0', 9))
    write(dir .. '/a.gif', vim.base64.decode(GIF))
    write(dir .. '/a.jpg', '\255\216\255')
    eq(M.dimensions(dir .. '/a.png'), { kind = 'png', width = 256, height = 192 })
    eq(M.dimensions(dir .. '/a.gif'), { kind = 'gif', width = 4, height = 2 })
    eq(M.dimensions(dir .. '/a.jpg'), { kind = 'other' })
    eq(M.dimensions(dir .. '/missing.png'), nil)
    vim.fn.delete(dir, 'rf')
  end)

  test('fit(): inside the window, never enlarged unless a width is asked for', function()
    local cell, limit = { width = 10, height = 20 }, { cols = 80, rows = 10 }
    -- 40x20 px at 1:1: 4 columns, 1 row
    eq(M.fit(40, 20, limit, cell), { cols = 4, rows = 1, width = 40, height = 20 })
    -- 1600x400 px does not fit in 800x200 px: halved
    local fit = M.fit(1600, 400, limit, cell)
    eq({ fit.cols, fit.rows }, { 80, 10 })
    -- tall: limited by the height
    eq({ M.fit(100, 2000, limit, cell).rows }, { 10 })
    -- `<img width="100">` asks for 100 px whatever the size
    eq(M.fit(40, 20, limit, cell, 100), { cols = 10, rows = 3, width = 100, height = 50 })
    -- one pixel pictures still take a cell
    eq({ M.fit(1, 1, limit, cell).cols, M.fit(1, 1, limit, cell).rows }, { 1, 1 })
  end)

  test('gif(): the first frame as RGBA pixels', function()
    local pixels, width, height = M.gif(vim.base64.decode(GIF))
    eq({ width, height }, { 4, 2 })
    eq(#pixels, 4 * 2 * 4)
    local row, at = {}, 1
    for _ = 1, 4 do
      row[#row + 1] = { pixels:byte(at, at + 2) }
      at = at + 4
    end
    eq(row, { { 255, 0, 0 }, { 0, 255, 0 }, { 0, 0, 255 }, { 255, 255, 0 } })
    eq(pixels:byte(17, 19), 255)
    eq(pixels:byte(29, 31), 255)
    eq({ (M.gif 'nope') }, { nil })
  end)

  -- A PNG from raw pixels: the chunk structure of the file, zlib for the data.
  local function png(width, height, channels, filter, pixels, color, before)
    local ffi = require 'ffi'
    ffi.cdef [[
      typedef unsigned char Bytef;
      typedef unsigned long uLong;
      typedef unsigned long uLongf;
      int compress2(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, int level);
    ]]
    local zlib = ffi.load 'z'
    local raw = {}
    for row = 0, height - 1 do
      raw[#raw + 1] = string.char(filter)
      for column = 0, width - 1 do
        for channel = 0, channels - 1 do
          local at = (row * width + column) * channels + channel + 1
          raw[#raw + 1] = string.char(pixels[at] or 0)
        end
      end
    end
    local source = table.concat(raw)
    local dest = ffi.new('uint8_t[?]', #source + 1024)
    local size = ffi.new('uLongf[1]', #source + 1024)
    assert(zlib.compress2(dest, size, ffi.cast('const Bytef*', source), #source, 6) == 0)
    local function chunk(kind, body)
      return string.char(math.floor(#body / 16777216) % 256, math.floor(#body / 65536) % 256, math.floor(#body / 256) % 256, #body % 256)
        .. kind
        .. body
        .. string.rep('\0', 4)
    end
    local header = '\137PNG\r\n\26\n' .. chunk('IHDR', string.char(0, 0, 0, width, 0, 0, 0, height, 8, color, 0, 0, 0))
    return header .. (before and chunk('PLTE', before) or '') .. chunk('IDAT', ffi.string(dest, size[0])) .. chunk('IEND', '')
  end

  test('png(): RGBA from every colour type, whatever the row filter', function()
    -- 2x2 RGBA (colour type 6), rows filtered Sub and Up: one colour each
    local rgba = png(2, 2, 4, 0, { 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 255, 255, 255, 255, 0 }, 6)
    local data, width, height = M.png(rgba)
    eq({ width, height, #data or height }, { 2, 2, 16 })
    eq({ data:byte(1, 4) }, { 255, 0, 0, 255 })
    eq({ data:byte(5, 8) }, { 0, 255, 0, 128 })
    eq({ data:byte(13, 16) }, { 255, 255, 255, 0 })
    -- a filtered grey row (filter 2, Up) and a palette picture
    local grey = png(2, 2, 1, 2, { 10, 200, 10, 10 }, 0)
    local shades = M.png(grey)
    eq({ shades:byte(1, 4) }, { 10, 10, 10, 255 })
    eq({ shades:byte(9, 12) }, { 20, 20, 20, 255 })
    -- two indexed pixels and the palette that gives them their colours
    local colored = M.png(png(2, 1, 1, 0, { 0, 1 }, 3, string.char(255, 0, 0, 0, 0, 255)))
    eq({ colored:byte(1, 3) }, { 255, 0, 0 })
    eq({ colored:byte(5, 7) }, { 0, 0, 255 })
    eq({ (M.png 'nope') }, { nil })
  end)

  test('encode_png(): a file the terminal decodes, also past 64 KiB of data', function()
    -- 200x150 pixels of noise: more than 64 KiB once compressed badly
    local noise = {}
    math.randomseed(7)
    for index = 1, 200 * 150 * 4 do
      noise[index] = string.char(math.random(0, 255))
    end
    local file = M.encode_png(table.concat(noise), 200, 150)
    eq(#file > 65536, true)
    local back, width, height = M.png(file)
    eq({ width, height, back }, { 200, 150, table.concat(noise) })
  end)

  test('resize(): every pixel the average of the pixels it covers', function()
    local source = string.char(255, 0, 0, 255, 0, 0, 255, 255, 255, 0, 0, 255, 0, 0, 255, 255) -- 2x1
    local data, width, height = M.resize(source, 2, 1, 1, 1)
    eq({ width, height }, { 1, 1 })
    eq({ data:byte(1, 4) }, { 128, 0, 128, 255 })
    -- at the same size the pixels are the same
    eq(M.resize(source, 2, 1, 2, 1), source)
    -- enlarged: the nearest source pixel, an average of one
    local big = M.resize(source, 2, 1, 4, 1)
    eq({ #big }, { 16 })
    eq({ big:byte(1, 4) }, { 255, 0, 0, 255 })
    eq({ big:byte(13, 16) }, { 0, 0, 255, 255 })
  end)

  test('cell_size(): the override, else the terminal (none without a tty)', function()
    vim.g.markdown_cell_size = { 11, 22 }
    eq(M.cell_size(), { width = 11, height = 22 })
    vim.g.markdown_cell_size = nil
    M.setup()
    -- The override was read once: the module forgets it on a resize.
    vim.cmd 'doautocmd VimResized'
    eq(M.cell_size(), nil)
  end)

  test('layout(): blank lines under a picture, as tall as it will be', function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, 'p')
    -- a 40x20 PNG and a 4x2 GIF next to a Markdown file
    write(dir .. '/pic.png', string.char(137) .. 'PNG\r\n\26\n' .. string.rep('\0', 4) .. 'IHDR' .. '\0\0\0\40' .. '\0\0\0\20' .. string.rep('\0', 9))
    write(dir .. '/pic.gif', vim.base64.decode(GIF))
    write(dir .. '/pic.jpg', '\255\216\255')

    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_name(buf, dir .. '/doc.md') -- the pictures are looked up next to the file
    local function markdown(lines)
      api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].filetype = 'markdown'
      vim.g.markdown_cell_size = { 10, 20 }
      vim.cmd 'doautocmd VimResized'
      M.layout(buf)
    end
    local function blank_lines(row)
      for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        if mark[2] == row then return #mark[4].virt_lines end
      end
      return nil
    end

    markdown { '# Title', '', '![pic](pic.png)', '', 'after', '', '![tiny](pic.gif)', '![none](pic.jpg)', '![remote](https://x/y.png)', '![missing](no.png)' }
    eq(blank_lines(2), 1) -- 20 px tall in cells of 20 px
    eq(blank_lines(6), 1)
    for row = 0, 9 do
      if row ~= 2 and row ~= 6 then eq(blank_lines(row), nil) end
    end
    -- the lines follow the text when something is inserted above
    api.nvim_buf_set_lines(buf, 0, 0, false, { 'pushed down', 'twice' })
    M.layout(buf)
    eq(blank_lines(4), 1)
    eq(blank_lines(2), nil)
    -- a picture alone in the file
    markdown { '![pic](pic.png)' }
    eq(blank_lines(0), 1)
    -- no picture at all
    markdown { 'just text' }
    eq(api.nvim_buf_get_extmarks(buf, ns, 0, -1), {})
    vim.g.markdown_cell_size = nil
    vim.fn.delete(dir, 'rf')
  end)
end
