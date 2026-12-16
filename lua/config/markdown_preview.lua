-- Markdown preview rendered inside the editor window.
--
-- In normal mode the window shows the document as a GitHub-like page: image
-- slices placed by image.nvim, stacked with virtual lines so they scroll as one
-- long page. On the page, the keys that enter insert mode (i, a, o, …) bring
-- the raw text back first; leaving insert mode shows the page again.
--
-- scripts/markdown-render.py produces the page (pandoc + headless Chrome, 2x
-- for HiDPI screens) in the background, when a Markdown file is opened and
-- after every save. Switching between page and text is immediate.
--
--   g:markdown_preview_auto = false   keep the text; use <leader>mp to toggle
--   <leader>mp / :MdPreview           toggle the page in the current window
local M = {}

local script = vim.fn.stdpath('config') .. '/scripts/markdown-render.py'
local cache = vim.fn.stdpath('cache') .. '/markdown-preview'
local marks_namespace = vim.api.nvim_create_namespace 'image.nvim'
local views = {} -- [Markdown buffer] = view
local jobs = {} -- [Markdown buffer] = true while its page is being rendered

-- How the page is displayed: no line numbers, signs, folds or wrapping, and
-- no scroll margin (with it, the last lines push the view past the page).
vim.api.nvim_set_hl(0, 'MarkdownPreviewBg', { bg = '#0d1117' }) -- the page's own background
local PAGE_OPTIONS = { number = false, relativenumber = false, signcolumn = 'no', foldcolumn = '0', list = false, cursorline = false, spell = false, wrap = false, scrolloff = 0, sidescrolloff = 0, winhl = 'Normal:MarkdownPreviewBg,NormalNC:MarkdownPreviewBg' }

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------

local function auto_enabled()
  local setting = vim.g.markdown_preview_auto
  return setting ~= false and setting ~= 0 and setting ~= 'no'
end

local function supported()
  if vim.env.KITTY_WINDOW_ID == nil and (vim.env.TERM or ''):find('kitty', 1, true) == nil then return false end
  -- image.nvim loads late in startup (VeryLazy), after the first buffer's
  -- window exists: load it here when a Markdown file needs it.
  if package.loaded['image'] == nil then
    vim.schedule(function() pcall(require, 'image') end)
    return false
  end
  return true
end

local function term_size()
  local ok, size = pcall(function() return require('image.utils.term').get_size() end)
  if ok and type(size) == 'table' and size.cell_width and size.cell_width > 0 then return size end
  return { cell_width = 8, cell_height = 16 }
end

local function rows_of(height_px, cell_h)
  return math.ceil(height_px / cell_h)
end

local function outdir_for(path)
  return cache .. '/' .. vim.fn.sha256(path):sub(1, 16)
end

local function capture_options(win)
  local values = {}
  for name in pairs(PAGE_OPTIONS) do
    values[name] = vim.api.nvim_get_option_value(name, { win = win })
  end
  return values
end

local function apply_options(win, values)
  for name, value in pairs(values) do
    vim.api.nvim_set_option_value(name, value, { win = win })
  end
end

-- nvim gives a buffer back the window options it was last shown with, so the
-- options are only ever changed right AFTER a buffer switch, never before.
local function restore_options(win, view)
  local saved = view.saved
  view.saved = nil
  if saved and vim.api.nvim_win_is_valid(win) then apply_options(win, saved) end
end

---------------------------------------------------------------------------
-- the page buffer
---------------------------------------------------------------------------

local function preview_buffer(view)
  if view.preview and vim.api.nvim_buf_is_valid(view.preview) then return view.preview end
  local bufnr = vim.api.nvim_create_buf(true, false)
  -- An ordinary (unlisted) buffer, not `nofile`: nvim refuses to write those
  -- before BufWriteCmd can redirect the save to the Markdown file.
  vim.bo[bufnr].buflisted = false
  vim.bo[bufnr].bufhidden = 'hide'
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].undolevels = -1
  vim.api.nvim_buf_set_name(bufnr, 'markdown-preview://' .. vim.fn.fnamemodify(view.path, ':t'))
  view.preview = bufnr
  -- `:w` on the page saves the Markdown file it was made from.
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    buffer = bufnr,
    callback = function()
      vim.bo[bufnr].modified = false
      -- Write the Markdown buffer's lines, not this page: `:write {file}` would
      -- save the current buffer, which is the page.
      local source = view.source
      if vim.api.nvim_buf_is_valid(source) then
        vim.fn.writefile(vim.api.nvim_buf_get_lines(source, 0, -1, false), view.path)
        vim.bo[source].modified = false
      end
    end,
  })
  return bufnr
end

local function drop_images(view)
  for _, image in ipairs(view.images) do
    pcall(image.clear, image)
  end
  view.images = {}
end

local function clear_page(view)
  drop_images(view)
  vim.api.nvim_buf_clear_namespace(preview_buffer(view), marks_namespace, 0, -1)
  view.total_rows = nil
end

--- A single line of text in the page buffer (while rendering, or on error).
local function preview_message(view, text)
  local bufnr = preview_buffer(view)
  clear_page(view)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '', '', '   ' .. text })
  vim.bo[bufnr].modified = false
end

--- Lay the rendered slices out in the page buffer, one under the other.
local function build(view)
  local bufnr = preview_buffer(view)
  clear_page(view)
  local win = view.page_win
  local live = win and vim.api.nvim_win_is_valid(win)
  local count = #view.meta.slices
  view.total_rows = 0
  for _, slice in ipairs(view.meta.slices) do
    view.total_rows = view.total_rows + rows_of(slice.height, view.cell_h)
  end
  -- One buffer line per slice. A line is displayed below the virtual lines of
  -- the slices before it, so line i is displayed at row (their rows) + i: where
  -- slice i has to start.
  -- No spare lines: nvim measures the scroll limit in buffer lines and does
  -- not know how tall the virtual ones are, so anything below the page could
  -- be scrolled until the page is out of the window. keep_page_in_view()
  -- enforces the real limit.
  local lines = {}
  for _ = 1, count do
    lines[#lines + 1] = ''
  end
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modified = false
  if not live then return end

  local image = require 'image'
  for index, slice in ipairs(view.meta.slices) do
    local row = index - 1
    local ok, object = pcall(image.from_file, outdir_for(view.path) .. '/' .. slice.file, {
      buffer = bufnr,
      window = win,
      x = 0,
      y = row,
      with_virtual_padding = true,
      max_height_window_percentage = 100,
      -- Drawn one row up, over its own anchor line, and reserving one row less:
      -- the next slice's line lands exactly where this slice ends. Without
      -- this every slice starts with a row of bare window background, which
      -- shows as a band wherever the terminal background is not opaque.
      render_offset_top = -1,
    })
    if ok and object then
      -- image.nvim follows a picture through an extmark in its own namespace.
      object.extmark = { id = vim.api.nvim_buf_set_extmark(bufnr, marks_namespace, row, 0, {}), row = row, col = 0 }
      view.images[#view.images + 1] = object
      pcall(object.render, object)
    end
  end
  view.built_width, view.built_cell = view.width, view.cell_w
end

---------------------------------------------------------------------------
-- rendering
---------------------------------------------------------------------------

--- Render the page in the background, then rebuild it if it is on screen.
local function render(bufnr)
  local view = views[bufnr]
  if not view or jobs[bufnr] then return end
  local outdir = outdir_for(view.path)
  vim.fn.mkdir(outdir, 'p')
  jobs[bufnr], view.rendering = true, true
  vim.system({ 'python3', script, view.path, outdir, tostring(view.width), tostring(view.slice) }, { text = true }, function(result)
    vim.schedule(function()
      jobs[bufnr], view.rendering = nil, false
      if not views[bufnr] then return end -- the buffer is gone
      local handle = io.open(outdir .. '/meta.json', 'r')
      local meta = handle and handle:read '*a' or ''
      if handle then handle:close() end
      local ok, decoded = pcall(vim.json.decode, meta)
      if result.code ~= 0 or not ok or type(decoded) ~= 'table' or type(decoded.slices) ~= 'table' or #decoded.slices == 0 then
        view.error = ((result.stderr or '') .. (result.stdout or '')):gsub('%s+', ' '):sub(1, 160)
        if view.error == '' then view.error = 'the page could not be rendered' end
        view.meta = nil
        if view.page_win then preview_message(view, 'Markdown preview: ' .. view.error) end
      else
        view.error, view.meta = nil, decoded
        if view.page_win then build(view) end
      end
    end)
  end)
end

--- Measure the window; render when there is no page, or when the size changed.
local function ensure_page(bufnr, win)
  local view = views[bufnr]
  local size = term_size()
  view.width = math.max(400, vim.fn.winwidth(win) * size.cell_width)
  view.cell_w, view.cell_h = size.cell_width, size.cell_height
  view.slice = math.max(200, (vim.fn.winheight(win) - 1) * size.cell_height)
  if jobs[bufnr] then
    return
  elseif not view.meta then
    if view.page_win then preview_message(view, 'Rendering the page…') end
    render(bufnr)
  elseif view.built_width ~= view.width or view.built_cell ~= view.cell_w then
    render(bufnr) -- resized: the old page stays until the new one is ready
  end
end

---------------------------------------------------------------------------
-- page <-> text
---------------------------------------------------------------------------

local hide -- defined below; the page's keys use it

--- Scroll the window by `rows` screen rows (negative: up).
local function scroll_rows(win, rows)
  if rows == 0 or not vim.api.nvim_win_is_valid(win) then return end
  local key = rows > 0 and 'C-e' or 'C-y'
  -- :normal takes literal keys: the \<C-x> notation is only understood inside
  -- a double-quoted :execute argument.
  vim.api.nvim_win_call(win, function()
    vim.cmd('execute "normal! ' .. math.abs(rows) .. '\\<' .. key .. '>"')
  end)
end

--- Row of the page displayed for buffer line `line` (1-based): each slice
--- hangs from its own line and reserves (its rows - 1) lines below it.
local function page_row(view, line)
  local row = line - 1
  for index, slice in ipairs(view.meta.slices) do
    if index >= line then break end
    row = row + rows_of(slice.height, view.cell_h) - 1
  end
  return row
end

--- The page row currently at the top of the window.
local function top_row(view, win)
  local view_ = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  -- `topfill` counts the virtual lines shown above the first buffer line.
  return page_row(view, view_.topline) - (view_.topfill or 0)
end

--- Never let the window scroll past the end of the page: the page's last row
--- may reach the window's bottom row, and no further.
local function keep_page_in_view(view, win)
  if not view.meta or not view.total_rows or not vim.api.nvim_win_is_valid(win) then return end
  if vim.api.nvim_win_get_buf(win) ~= view.preview then return end
  local newest = math.max(view.total_rows - vim.fn.winheight(win), 0)
  local excess = top_row(view, win) - newest
  if excess > 0 then
    view.correcting = true
    scroll_rows(win, -excess)
    view.correcting = nil
  end
end

--- Scroll the page so that it shows the same relative position as the text.
local function scroll_page(view, win, fraction)
  if not view.total_rows or not view.meta then return end
  local target = math.min(math.floor(fraction * view.total_rows), math.max(view.total_rows - 1, 0))
  local before, index = 0, 1
  for position, slice in ipairs(view.meta.slices) do
    local rows = rows_of(slice.height, view.cell_h)
    if target < before + rows or position == #view.meta.slices then
      index = position
      break
    end
    before = before + rows
  end
  pcall(vim.api.nvim_win_set_cursor, win, { index, 0 })
  -- `zz`/`z.` would centre a line that is as tall as a whole slice and scroll
  -- into it; put the slice's line at the top, then move row by row.
  vim.cmd('normal! zt')
  local into = target - page_row(view, index)
  scroll_rows(win, into)
end

--- The page's keys: they bring the text back, then do what they always do.
local function attach_keys(view)
  local back = function(motion)
    return function()
      local win = vim.api.nvim_get_current_win()
      view.switching = true -- `o`/`O` enter and leave insert mode: that must not re-show the page
      hide(view.source, win)
      view.switching = true
      if motion ~= '' then vim.cmd('normal! ' .. motion) end
      vim.cmd 'startinsert'
      vim.schedule(function() view.switching = nil end)
    end
  end
  for key, motion in pairs({ i = '', a = 'l', I = '_', A = '$', o = 'o', O = 'O' }) do
    vim.keymap.set('n', key, back(motion), { buffer = view.preview, silent = true, desc = 'Edit the Markdown (' .. key .. ')' })
  end
  -- A buffer line is as tall as a whole slice: j/k would jump a screenful.
  -- They scroll the page a few rows instead, like a document.
  local scroll = function(rows)
    return function()
      scroll_rows(vim.api.nvim_get_current_win(), math.max(vim.v.count, 1) * rows)
    end
  end
  vim.keymap.set('n', 'j', scroll(3), { buffer = view.preview, silent = true, desc = 'Scroll the page down' })
  vim.keymap.set('n', 'k', scroll(-3), { buffer = view.preview, silent = true, desc = 'Scroll the page up' })
  local go = function(to_end)
    return function()
      local win = vim.api.nvim_get_current_win()
      if not view.meta or not view.total_rows then return end
      local target = to_end and math.max(view.total_rows - vim.fn.winheight(win), 0) or 0
      pcall(vim.api.nvim_win_set_cursor, win, { to_end and #view.meta.slices or 1, 0 })
      scroll_rows(win, target - top_row(view, win))
    end
  end
  vim.keymap.set('n', 'gg', go(false), { buffer = view.preview, silent = true, desc = 'Top of the page' })
  vim.keymap.set('n', 'G', go(true), { buffer = view.preview, silent = true, desc = 'End of the page' })
end

--- Show the page in `win`. One window at a time shows a document's page.
local function show(bufnr, win)
  local view = views[bufnr]
  if view.page_win == win then return end
  if view.page_win and vim.api.nvim_win_is_valid(view.page_win) then hide(bufnr, view.page_win) end
  local fraction = (vim.api.nvim_win_get_cursor(win)[1] - 1) / math.max(vim.api.nvim_buf_line_count(bufnr) - 1, 1)
  view.saved = capture_options(win)
  view.page_win = win
  view.switching = true
  vim.api.nvim_win_set_buf(win, preview_buffer(view))
  view.switching = nil
  apply_options(win, PAGE_OPTIONS)
  attach_keys(view)
  -- image.nvim drops the pictures when their buffer leaves a window: draw them again.
  for _, image in ipairs(view.images) do
    pcall(image.render, image)
  end
  ensure_page(bufnr, win)
  scroll_page(view, win, fraction)
end

--- Bring the text back to the window that shows the page.
function M.hide(bufnr, win)
  local view = views[bufnr]
  if not view or view.page_win ~= win then return end
  view.page_win, view.switching = nil, true
  local fraction = view.total_rows and view.meta and top_row(view, win) / math.max(view.total_rows - 1, 1) or 0
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_buf(win, bufnr)
    restore_options(win, view)
    local count = vim.api.nvim_buf_line_count(bufnr)
    pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(math.floor(fraction * count) + 1, count)), 0 })
    vim.cmd('normal! zz')
  else
    restore_options(win, view)
  end
  -- BufWinEnter for the Markdown buffer has fired by now (synchronously, inside
  -- the switch): it must not show the page again.
  view.switching = nil
end
hide = M.hide

--- The Markdown buffer behind the page shown in `win`, if any.
local function source_in(win)
  local shown = vim.api.nvim_win_get_buf(win)
  for bufnr, view in pairs(views) do
    if view.preview == shown then return bufnr end
  end
end

function M.toggle()
  local win = vim.api.nvim_get_current_win()
  local bufnr = source_in(win)
  if bufnr then
    hide(bufnr, win)
  elseif views[vim.api.nvim_get_current_buf()] then
    show(vim.api.nvim_get_current_buf(), win)
  end
end

--- Start tracking a Markdown buffer; renders its page in the background.
function M.track(bufnr)
  if not supported() then return false end
  local path = vim.api.nvim_buf_get_name(bufnr)
  if path == '' or vim.fn.filereadable(path) == 0 then return false end
  if not views[bufnr] then
    views[bufnr] = { path = path, images = {}, source = bufnr }
    vim.defer_fn(function()
      local win = vim.fn.bufwinid(bufnr)
      if views[bufnr] and win ~= -1 then ensure_page(bufnr, win) end
    end, 800)
  end
  return true
end

---------------------------------------------------------------------------
-- setup
---------------------------------------------------------------------------

function M.setup()
  vim.fn.mkdir(cache, 'p')
  local group = vim.api.nvim_create_augroup('markdown-preview', { clear = true })
  local markdown = { '*.md', '*.markdown', '*.qmd' }

  -- Opening a Markdown file in a window: track it and, in normal mode, show the page.
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = group,
    pattern = markdown,
    callback = function(args)
      if vim.bo[args.buf].buftype ~= '' or (views[args.buf] and views[args.buf].switching) then return end
      if not M.track(args.buf) then return end
      if auto_enabled() and vim.fn.mode() == 'n' then show(args.buf, vim.api.nvim_get_current_win()) end
    end,
  })

  -- The first buffer of a session enters its window before image.nvim is loaded.
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'VeryLazy',
    callback = function()
      local bufnr = vim.api.nvim_get_current_buf()
      if vim.bo[bufnr].buftype ~= '' or vim.bo[bufnr].filetype ~= 'markdown' then return end
      if M.track(bufnr) and auto_enabled() and vim.fn.mode() == 'n' then show(bufnr, vim.api.nvim_get_current_win()) end
    end,
  })

  -- Leaving insert mode shows the page again.
  vim.api.nvim_create_autocmd('InsertLeave', {
    group = group,
    callback = function(args)
      local view = views[args.buf]
      if not view or not auto_enabled() or view.switching then return end
      if vim.fn.mode() ~= 'n' or vim.api.nvim_get_current_buf() ~= args.buf then return end
      show(args.buf, vim.api.nvim_get_current_win())
    end,
  })

  -- Another buffer took over a window that showed the page: give the window its options back.
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = group,
    pattern = '*',
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local shown = vim.api.nvim_win_get_buf(win)
      for bufnr, view in pairs(views) do
        if view.page_win == win and shown ~= view.preview and shown ~= bufnr then
          view.page_win = nil
          restore_options(win, view)
        end
      end
    end,
  })

  -- The page cannot be scrolled past its end.
  vim.api.nvim_create_autocmd({ 'WinScrolled', 'CursorMoved', 'WinResized' }, {
    group = group,
    callback = function(args)
      local view
      if args.buf then
        for _, candidate in pairs(views) do
          if candidate.preview == args.buf or candidate.source == args.buf then view = candidate end
        end
      end
      if view and not view.correcting then keep_page_in_view(view, vim.api.nvim_get_current_win()) end
    end,
  })

  -- Saving re-renders the page.
  vim.api.nvim_create_autocmd({ 'BufWritePost', 'FileChangedShellPost' }, {
    group = group,
    callback = function(args)
      if views[args.buf] then render(args.buf) end
    end,
  })

  vim.api.nvim_create_autocmd({ 'VimResized', 'WinResized' }, {
    group = group,
    callback = function()
      for bufnr, view in pairs(views) do
        if view.page_win and vim.api.nvim_win_is_valid(view.page_win) then ensure_page(bufnr, view.page_win) end
      end
    end,
  })

  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(args)
      local view = views[args.buf]
      if not view then return end
      if view.page_win and vim.api.nvim_win_is_valid(view.page_win) then restore_options(view.page_win, view) end
      drop_images(view)
      if view.preview and vim.api.nvim_buf_is_valid(view.preview) then vim.api.nvim_buf_delete(view.preview, { force = true }) end
      views[args.buf] = nil
    end,
  })

  vim.api.nvim_create_user_command('MdPreview', function() M.toggle() end, { desc = 'Toggle the rendered Markdown page in this window' })
  vim.keymap.set('n', '<leader>mp', '<cmd>MdPreview<cr>', { desc = '[M]arkdown [P]review (page in this window)' })
end

return M
