-- Picture previews in Telescope: an image file selected in a picker (find
-- files, old files, …) is drawn in the preview window, centred, instead of
-- "Binary cannot be previewed".
--
-- Two hooks, because Telescope keeps a buffer per previewed path and, when a
-- path is selected again, reuses that buffer without previewing it again:
--   * `preview.filetype_hook` draws the picture (returning false stops
--     Telescope there); text files go on as usual;
-- * the buffer previewer maker is told the picture was not shown before, so
--   Telescope runs the preview again and the hook can redraw it.
local M = {}

local PICTURES = { png = true, jpg = true, jpeg = true, gif = true, webp = true, bmp = true }
local MARKS = vim.api.nvim_create_namespace 'image.nvim'
local shown = nil -- the picture currently in the preview window
local installed = false

local function is_picture(filepath)
  return PICTURES[(filepath:match('%.(%w+)$') or ''):lower()] == true
end

local function in_kitty()
  return vim.env.KITTY_WINDOW_ID ~= nil or (vim.env.TERM or ''):find('kitty', 1, true) ~= nil
end

local function drop_picture()
  if shown then
    pcall(shown.clear, shown)
    shown = nil
  end
end

--- The picture in `columns` x `rows` cells, in the middle of the window.
local function centre(image, bufnr, win, columns, rows)
  local top = math.max(0, math.floor((vim.api.nvim_win_get_height(win) - rows) / 2))
  local left = math.max(0, math.floor((vim.api.nvim_win_get_width(win) - columns) / 2))
  local lines = {}
  for _ = 1, top + 1 do
    lines[#lines + 1] = ''
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  pcall(image.render, image, { x = left, y = top })
end

function M.filetype_hook(filepath, bufnr, opts)
  if not is_picture(filepath) then
    drop_picture()
    return true
  end
  local win = opts and opts.winid
  if not in_kitty() or package.loaded['image'] == nil then
    return true
  end
  if not win or not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(bufnr) then
    return true
  end
  -- The previewer has just filled the buffer with the file's bytes: start from
  -- an empty buffer, without the highlights and marks of the previous file.
  drop_picture()
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
  for _, namespace in pairs(vim.api.nvim_get_namespaces()) do
    pcall(vim.api.nvim_buf_clear_namespace, bufnr, namespace, 0, -1)
  end
  local ok, image = pcall(require('image').from_file, filepath, {
    buffer = bufnr,
    window = win,
    x = 0,
    y = 0,
    with_virtual_padding = true,
    max_width_window_percentage = 96,
    max_height_window_percentage = 94,
  })
  if not ok or not image then
    return true
  end
  shown = image
  pcall(image.render, image)
  -- Right after the first render the picture's size in cells is not known
  -- yet: work it out the way image.nvim does, then correct it once it is.
  local size = require('image.utils.term').get_size()
  if size and image.image_width and image.image_height then
    local aspect = image.image_width / image.image_height
    local columns = math.min(math.floor(vim.api.nvim_win_get_width(win) * 0.96), math.ceil(image.image_width / size.cell_width))
    local rows = math.ceil(columns * size.cell_width / aspect / size.cell_height)
    local max_rows = math.floor(vim.api.nvim_win_get_height(win) * 0.94)
    if rows > max_rows then
      rows = max_rows
      columns = math.ceil(rows * size.cell_height * aspect / size.cell_width)
    end
    centre(image, bufnr, win, columns, rows)
    vim.defer_fn(function()
      local drawn = image.rendered_geometry
      if shown == image and drawn and drawn.width and drawn.height and (drawn.width ~= columns or drawn.height ~= rows) then
        centre(image, bufnr, win, drawn.width, drawn.height)
      end
    end, 80)
  end
  return false
end

--- Forget the picture as soon as its preview goes away: the terminal keeps a
--- drawing until something deletes it, so it would stay over the editor.
function M.forget()
  drop_picture()
end

--- Make Telescope preview a picture again every time it is selected.
function M.setup()
  if installed then
    return
  end
  -- The tests load this config with a stand-in for Telescope.
  local ok, config = pcall(require, 'telescope.config')
  if not ok or type(config.values) ~= 'table' or type(config.values.buffer_previewer_maker) ~= 'function' then
    return
  end
  installed = true
  local maker = config.values.buffer_previewer_maker
  config.values.buffer_previewer_maker = function(filepath, bufnr, opts)
    opts = opts or {}
    -- `bufname` is Telescope's "this buffer already shows that file": true
    -- only for text, whose lines stay in the buffer.
    if is_picture(filepath) then
      opts.bufname = nil
    end
    return maker(filepath, bufnr, opts)
  end
  local group = vim.api.nvim_create_augroup('telescope-media', { clear = true })
  -- The picker closed (Escape, Enter, …).
  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'TelescopeCleanup',
    callback = M.forget,
  })
  -- Or its preview window did, without the picker (a layout change).
  vim.api.nvim_create_autocmd({ 'WinClosed', 'BufWinLeave' }, {
    group = group,
    callback = function(args)
      if shown and (tonumber(args.match) == shown.window or args.buf == shown.buffer) then
        drop_picture()
      end
    end,
  })
end

return M
