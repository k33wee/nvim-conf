local M = {}

-- The page of a Markdown file as GitHub would show it: a document drawn by
-- `mdpage` (github.com/k33wee/mdpage: real font sizes, tables, code blocks
-- with a box, pictures, SVG logos, badges) over the text of a buffer, line
-- for line. The buffer is a buffer: scrolling, `/` search, yank and `:` work
-- on it; the picture follows the scroll with an offset, so that nothing is
-- drawn again to scroll. What is under the picture (the selection, the
-- cursor) is not seen.
--
-- The picture comes in pieces of rows (a picture cannot be taller than the
-- terminal protocol allows); a piece is sent to the terminal when it first
-- comes into view and kept.

local api = vim.api
local group
local state = {}
local pending = false
local FIRST = 7000000 -- the image ids of the pages (above those of other pages in the window)
local next_id = FIRST

--- `mdpage`, where it is (the shell of a window may not have `~/.cargo/bin`).
local function mdpage()
  local path = vim.fn.exepath 'mdpage'
  if path ~= '' then return path end
  path = (vim.env.HOME or '') .. '/.cargo/bin/mdpage'
  return vim.fn.executable(path) == 1 and path or nil
end

-- (asking the terminal blocks until it answers: once is enough)
local supported_cache

local function supported()
  if supported_cache == nil then
    local ok, yes = pcall(function() return (vim.ui.img._supported()) end)
    supported_cache = ok and yes or false
  end
  return supported_cache
end

local function cell_size()
  local M_images = require 'config.markdown_images'
  return M_images.cell_size() or { width = 10, height = 20 }
end

local function background()
  local colour = vim.fn.synIDattr(vim.fn.hlID 'Normal', 'bg')
  return colour:match '^#%x%x%x%x%x%x$' and colour or (vim.o.background == 'light' and '#ffffff' or '#0d1117')
end

local function out_dir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  return dir
end

--- What `mdpage render` is asked for: the page for so many columns.
local function command(s, cols, cell, out)
  return {
    mdpage(),
    'render',
    s.page,
    '--cols',
    tostring(cols),
    '--cell',
    ('%dx%d'):format(cell.width, cell.height),
    '--out',
    out,
    '--font',
    vim.g.markdown_page_font or 'DejaVu Sans',
    '--mono',
    vim.g.markdown_page_mono or vim.g.markdown_preview_font or 'JetBrainsMono Nerd Font',
    '--background',
    background(),
    '--rows-per-piece',
    '50',
    '--map',
    s.dir .. '/origin.txt',
  }
end

--- The pieces, the lines, the sources mdpage wrote with a prefix, or nil and
--- a reason.
local function page_of(out, cols)
  local meta = vim.fn.readfile(out .. '.meta')[1] or ''
  local pieces, rows, total, width, cw, ch = meta:match '^(%d+) (%d+) (%d+) (%d+) (%d+) (%d+)$'
  if not pieces then return nil, 'no page' end
  return {
    pieces = tonumber(pieces),
    rows = tonumber(rows),
    total = tonumber(total),
    width = tonumber(width),
    cell = { width = tonumber(cw), height = tonumber(ch) },
    lines = vim.fn.readfile(out .. '.txt'),
    -- the line of the file every row shows
    sources = vim.tbl_map(tonumber, vim.fn.readfile(out .. '.map')),
    cols = cols,
  }
end

--- `mdpage render`, waiting for it (the first page).
local function render(s, cols, cell)
  local out = s.dir .. '/page'
  local result = vim.system(command(s, cols, cell, out), { text = true }):wait()
  if result.code ~= 0 then return nil, vim.trim(result.stderr) end
  return page_of(out, cols)
end

local function send(text)
  vim.api.nvim_ui_send(text)
  if vim.env.MARKDOWN_PAGE_DEBUG then
    local f = io.open('/tmp/page-debug.log', 'a')
    if not text:find 'm=1;' then f:write(('%8.1f ms '):format(vim.uv.hrtime() / 1e6) .. text:gsub('%z', '<ESC>'):sub(1, 150) .. '\n') end
    f:close()
  end
end

local function control(fields)
  local parts = {}
  for key, value in pairs(fields) do
    parts[#parts + 1] = key .. '=' .. tostring(value)
  end
  return '\27_G' .. table.concat(parts, ',') .. ',q=2'
end

--- A piece to the terminal, kept there as an image.
local function transmit(s, piece)
  s.png = s.png or {}
  local data = s.png[piece] or vim.fn.readblob(s.out .. '-' .. (piece + 1) .. '.png')
  s.png[piece] = data
  local encoded = vim.base64.encode(data)
  local id = s.ids[piece]
  local at = 1
  while at <= #encoded do
    local last = math.min(at + 4095, #encoded)
    send(control { f = 100, a = 't', t = 'd', i = id, m = last < #encoded and 1 or 0 } .. ';' .. encoded:sub(at, last) .. '\27\\')
    at = last + 1
  end
  s.sent[piece] = true
end

--- A piece out of sight leaves the screen without being sent again when it
--- returns: it is kept in the terminal, shrunk to a pixel of the page's own
--- colour in a corner of the window (a placement alone cannot be deleted).
local function forget(s, win, piece)
  if s.shown[win] and s.shown[win][piece] then
    local at = vim.fn.win_screenpos(win)
    send(
      ('\0277\027[?25l\027[%d;%dH'):format(at[1], at[2])
        .. control { a = 'p', i = s.ids[piece], p = s.shown[win][piece], x = 0, y = 0, w = 1, h = 1, z = 1 }
        .. '\27\\'
        .. '\0278\027[?25h'
    )
    s.shown[win][piece] = nil
  end
end

local function forget_window(s, win)
  for piece in pairs(s.shown[win] or {}) do
    forget(s, win, piece)
  end
  s.shown[win] = {}
end

--- The pieces in view in a window, each with the offset of the scroll.
local function place_window(bufnr, win)
  local s = state[bufnr]
  local info = vim.fn.getwininfo(win)[1]
  if not s or not s.meta or not info then return end
  s.shown[win] = s.shown[win] or {}
  local meta = s.meta
  local top = info.topline - 1
  local rows = info.height - info.status_height - (info.quickfix == 1 and 1 or 0) - info.winbar
  local at = vim.fn.win_screenpos(win)
  local first, last = math.floor(top / meta.rows), math.floor((top + math.max(rows, 1) - 1) / meta.rows)
  local in_view = {}
  for piece = first, last do
    local lines = math.min(meta.total - piece * meta.rows, meta.rows, rows - (piece * meta.rows - top))
    if lines > 0 then
      if not s.sent[piece] then
        next_id = next_id + 1
        s.ids[piece] = next_id
        transmit(s, piece)
      end
      local placement = s.shown[win][piece] or (win * 1000 + piece)
      s.shown[win][piece] = placement
      in_view[piece] = true
      -- the first piece is cut at the top by the scroll; a later one starts at its first row
      local y = math.max(0, (top - piece * meta.rows)) * meta.cell.height
      send( -- a later piece starts lower in the window, where its first row is
        ('\0277\27[?25l\27[%d;%dH'):format(at[1] + math.max(0, piece * meta.rows - top), at[2])
          .. control {
            a = 'p',
            i = s.ids[piece],
            p = placement,
            x = 0,
            y = y,
            w = math.min(meta.width, info.width * meta.cell.width),
            h = lines * meta.cell.height,
            z = 1,
          }
          .. '\27\\'
          .. '\0278\27[?25h'
      )
    end
  end
  for piece in pairs(s.shown[win]) do
    if not in_view[piece] then forget(s, win, piece) end
  end
  s.first = first
end

function M.place(once_more)
  pending = false
  if once_more == nil then
    -- the lines nvim draws for a scroll can reach the terminal after the
    -- picture: once more, when they have
    vim.defer_fn(function() M.place(false) end, 60)
  end
  if not supported() then return end
  for bufnr, s in pairs(state) do
    if api.nvim_buf_is_valid(bufnr) then
      local showing = {}
      for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
        showing[win] = true
        place_window(bufnr, win)
      end
      for win in pairs(s.shown) do
        if not showing[win] then forget_window(s, win) end
      end
    end
  end
end

--- The pages open, for tests and for looking.
function M.debug() return state end

function M.schedule_place()
  if pending then return end
  pending = true
  vim.schedule(M.place)
end

--- The page as mdpage draws it, without waiting for it: `done(meta, out)`
--- or `fail(reason)`.
local function render_async(s, cols, cell, done, fail)
  s.count = (s.count or 0) + 1
  local out = s.dir .. '/page-' .. s.count
  vim.system(command(s, cols, cell, out), { text = true }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then return fail(vim.trim(result.stderr)) end
      local meta = page_of(out, cols)
      if not meta then return fail 'no page' end
      done(meta, out)
    end)
  end)
end

--- The window is not what it was: the page is drawn again for its width, in
--- the background; the page stays until the new one is there.
local function rerender(bufnr)
  local s = state[bufnr]
  if not s or s.rendering or not s.meta then return end
  local win = vim.fn.win_findbuf(bufnr)[1]
  if not win then return end
  local cols = api.nvim_win_get_width(win)
  if s.meta.cols == cols then return end
  s.rendering = true
  s.meta.cols = cols
  -- where the window was: the new lines put it at the top
  local top, view = s.followed, vim.fn.win_execute(win, 'lua return vim.fn.winsaveview()') or {}
  render_async(s, cols, cell_size(), function(meta, out)
    s.rendering = false
    if not api.nvim_buf_is_valid(bufnr) or #vim.fn.win_findbuf(bufnr) == 0 then return end
    -- the pieces of the page that was
    for _, other in ipairs(vim.fn.win_findbuf(bufnr)) do
      forget_window(s, other)
    end
    for _, id in pairs(s.ids) do
      send(control { a = 'd', d = 'i', i = id } .. '\27\\')
    end
    s.ids, s.sent, s.png, s.out = {}, {}, {}, out
    s.meta = meta
    vim.bo[bufnr].modifiable = true
    api.nvim_buf_set_lines(bufnr, 0, -1, false, meta.lines)
    vim.bo[bufnr].modifiable = false
    -- back where it was
    if top then
      go_to(bufnr, top)
    elseif view and view.topline then
      view.topline = math.min(view.topline, math.max(1, #meta.lines - 1))
      vim.fn.win_execute(win, ('lua vim.fn.winrestview(vim.tbl_extend("force", vim.fn.winsaveview(), { topline = %d }))'):format(view.topline))
      M.schedule_place()
    else
      M.schedule_place()
    end
  end, function(reason)
    s.rendering = false
    vim.notify('markdown page: mdpage could not draw the page again: ' .. tostring(reason), vim.log.levels.WARN)
  end)
end

--- Inside the preview: the file as a page in a scratch buffer.
--- The line of the page a line of the file is at: the first row that shows
--- that line, or the one after the last before it.
local function row_of(s, lnum)
  local last = 1
  for row, source in ipairs(s.meta.sources or {}) do
    if source >= lnum then return row end
    if source > 0 then last = row end
  end
  return last
end

--- Scroll the page to a line of the file, in every window that shows it.
local function go_to(bufnr, lnum)
  local s = state[bufnr]
  if not s or not s.meta then return end
  local row = row_of(s, lnum)
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    -- the cursor goes with it (the cursor is not seen under the picture):
    -- a window always keeps its cursor line in view
    pcall(api.nvim_win_set_cursor, win, { row, 0 })
    vim.fn.win_execute(win, ('lua vim.fn.winrestview(vim.tbl_extend("force", vim.fn.winsaveview(), { topline = %d }))'):format(row))
  end
  M.schedule_place()
end

--- Follow the cursor of the file in its buffer (the other nvim writes where
--- it is, see `markdown_preview.sync_file`): the page scrolls to its line.
--- The file changed: the page from its new content, in the background; the
--- window stays where it was (on its line of the file).
local function refresh(s, buf)
  local win = vim.fn.win_findbuf(buf)[1]
  if not win then return end
  local cols = api.nvim_win_get_width(win)
  local lines, _, origin = require('config.markdown_preview').normalize(vim.fn.readfile(s.path), 100000, vim.fn.fnamemodify(s.path, ':h'), true)
  vim.fn.writefile(lines, s.page)
  vim.fn.writefile(vim.tbl_map(tostring, origin), s.dir .. '/origin.txt')
  local top = s.followed
  view = vim.fn.win_execute(win, 'lua return vim.fn.winsaveview()') or {}
  s.rendering = true
  render_async(s, cols, cell_size(), function(meta, out)
    s.rendering = false
    if not api.nvim_buf_is_valid(buf) or #vim.fn.win_findbuf(buf) == 0 then return end
    for _, other in ipairs(vim.fn.win_findbuf(buf)) do
      forget_window(s, other)
    end
    for _, id in pairs(s.ids) do
      send(control { a = 'd', d = 'i', i = id } .. '\27\\')
    end
    s.ids, s.sent, s.png, s.out = {}, {}, {}, out
    s.meta = meta
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, meta.lines)
    vim.bo[buf].modifiable = false
    -- where it was: the line of the file it follows, else the same rows
    if top then
      go_to(buf, top)
    elseif view and view.topline then
      view.topline = math.min(view.topline, math.max(1, #meta.lines - 1))
      vim.fn.win_execute(win, ('lua vim.fn.winrestview(vim.tbl_extend("force", vim.fn.winsaveview(), { topline = %d }))'):format(view.topline))
      M.schedule_place()
    else
      M.schedule_place()
    end
  end, function(reason)
    s.rendering = false
    vim.notify('markdown page: mdpage could not draw the page again: ' .. tostring(reason), vim.log.levels.WARN)
  end)
end

--- Every so often: the file changed on disk (the page again), and where the
--- cursor of the file is (the other nvim writes it, see
--- `markdown_preview.sync_file`): the page scrolls to its line.
local function watch(s, buf)
  local file = require('config.markdown_preview').sync_file()
  s.timer = vim.uv.new_timer()
  s.timer:start(
    120,
    120,
    vim.schedule_wrap(function()
      if s.rendering then return end
      local stat = vim.uv.fs_stat(s.path)
      local mtime = stat and (stat.mtime.sec * 1e9 + stat.mtime.nsec) or nil
      if mtime and s.mtime and mtime ~= s.mtime then
        s.mtime = mtime
        return refresh(s, buf)
      end
      -- (the file is not there until the buffer writes it)
      local ok, content = pcall(vim.fn.readfile, file)
      if not ok or #content < 2 or content[1] ~= s.path then return end
      local lnum = tonumber(content[2])
      if lnum and lnum ~= s.followed then
        s.followed = lnum
        for other, page in pairs(state) do
          if page == s and api.nvim_buf_is_valid(other) then go_to(other, lnum) end
        end
      end
    end)
  )
end

local function follow(s, buf)
  if vim.g.markdown_page_follow == false then return end
  watch(s, buf)
end

function M.open(path)
  if not mdpage() then return require('config.markdown_preview').open_text(path) end
  path = vim.fn.fnamemodify(path, ':p')
  local lines, _, origin = require('config.markdown_preview').normalize(vim.fn.readfile(path), 100000, vim.fn.fnamemodify(path, ':h'), true)
  local stat = vim.uv.fs_stat(path)
  local s = {
    dir = out_dir(),
    page = vim.fn.tempname() .. '.md',
    ids = {},
    sent = {},
    shown = {},
    path = path,
    followed = nil,
    mtime = stat and (stat.mtime.sec * 1e9 + stat.mtime.nsec) or nil,
  }
  vim.fn.writefile(lines, s.page)
  vim.fn.writefile(vim.tbl_map(tostring, origin), s.dir .. '/origin.txt')
  local win = api.nvim_get_current_win()
  local cols = api.nvim_win_get_width(win)
  local meta = render(s, cols, cell_size())
  if not meta then
    vim.notify('markdown page: mdpage could not draw the page: ' .. tostring(meta), vim.log.levels.WARN)
    return require('config.markdown_preview').open_text(path)
  end
  s.meta = meta
  s.out = s.dir .. '/page'
  local buf = api.nvim_create_buf(false, true)
  state[buf] = s
  api.nvim_buf_set_lines(buf, 0, -1, false, meta.lines)
  api.nvim_buf_set_name(buf, 'page://' .. path)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'markdown-page'
  api.nvim_set_hl(0, 'MdPageNormal', { bg = background() })
  api.nvim_win_set_buf(win, buf)
  -- the picture is the page: nothing else in the window
  local options = {
    number = false,
    relativenumber = false,
    signcolumn = 'no',
    foldcolumn = '0',
    wrap = false,
    list = false,
    cursorline = false,
    cursorcolumn = false,
    conceallevel = 0,
    winhl = 'Normal:MdPageNormal,NormalNC:MdPageNormal',
    scrolloff = 0,
    foldmethod = 'manual',
    colorcolumn = '',
  }
  s.windows = s.windows or { [win] = {} }
  for option, value in pairs(options) do
    local before = vim.wo[win][option]
    -- (an option a nvim does not know, or refuses here, is skipped)
    local ok = pcall(function() vim.wo[win][option] = value end)
    if ok then s.windows[win][option] = before end
  end
  vim.w[win].markdown_page = buf
  vim.keymap.set('n', 'q', '<Cmd>close<CR>', { buffer = buf, silent = true })
  vim.keymap.set('n', '<Esc>', '<Cmd>close<CR>', { buffer = buf, silent = true })
  -- the keys of the window go back to the window of the file
  local editor = vim.env.MARKDOWN_PAGE_EDITOR
  if editor and vim.env.KITTY_LISTEN_ON then
    local back = function() vim.system({ 'kitty', '@', '--to', vim.env.KITTY_LISTEN_ON, 'focus-window', '--match', 'id:' .. editor }, { text = true }) end
    vim.keymap.set({ 'n', 'v' }, '<C-h>', back, { buffer = buf, silent = true })
    vim.keymap.set({ 'n', 'v' }, '<C-l>', back, { buffer = buf, silent = true })
  end
  follow(s, buf)
  vim.schedule(M.place)
  return buf
end

local function restore(bufnr)
  local s = state[bufnr]
  if not s then return end
  if s.timer then s.timer:stop() end
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    forget_window(s, win)
    for option, value in pairs(vim.w[win].markdown_page_options or {}) do
      vim.wo[win][option] = value
    end
  end
  for win, options in pairs(s.windows or {}) do
    forget_window(s, win)
    if api.nvim_win_is_valid(win) then
      for option, value in pairs(options) do
        vim.wo[win][option] = value
      end
    end
  end
  state[bufnr] = nil
end

function M.setup()
  group = api.nvim_create_augroup('markdown-page', { clear = true })
  if not supported() then return end
  api.nvim_set_decoration_provider(api.nvim_create_namespace 'markdown-page', { on_win = function() M.schedule_place() end })
  api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'VimResized', 'BufWinEnter', 'WinEnter' }, {
    group = group,
    callback = function(args)
      for bufnr in pairs(state) do
        if api.nvim_buf_is_valid(bufnr) then rerender(bufnr) end
      end
      if args.event ~= 'WinScrolled' or state[args.buf] then M.schedule_place() end
    end,
  })
  api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(args)
      local s = state[args.buf]
      if not s then return end
      for _, id in pairs(s.ids) do
        send(control { a = 'd', d = 'i', i = id } .. '\27\\')
      end
      restore(args.buf)
    end,
  })
  api.nvim_create_autocmd({ 'WinClosed', 'BufWinLeave' }, {
    group = group,
    callback = function(args)
      local win = args.event == 'WinClosed' and tonumber(args.file) or api.nvim_get_current_win()
      for bufnr, s in pairs(state) do
        if s.shown[win] and next(s.shown[win]) then
          forget_window(s, win)
          if args.event == 'BufWinLeave' and s.windows and s.windows[win] then
            for option, value in pairs(s.windows[win]) do
              vim.wo[win][option] = value
            end
          end
        end
      end
    end,
  })
  api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      for _, s in pairs(state) do
        for _, id in pairs(s.ids) do
          send(control { a = 'd', d = 'i', i = id } .. '\27\\')
        end
      end
    end,
  })
end

return M
