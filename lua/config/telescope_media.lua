-- Picture previews in Telescope: an image file selected in a picker (find
-- files, old files, references…) is drawn in the preview window instead of
-- "Binary cannot be previewed".
--
-- Telescope's buffer previewer calls `preview.filetype_hook` once it has read a
-- file; returning false tells it to stop there, which is where the picture is
-- drawn with image.nvim. Anything that is not a picture goes on as usual.
local M = {}

local PICTURES = { png = true, jpg = true, jpeg = true, gif = true, webp = true, bmp = true }
local shown = nil -- the picture currently in the preview window
local marks = vim.api.nvim_create_namespace 'image.nvim'

local function in_kitty()
  return vim.env.KITTY_WINDOW_ID ~= nil or (vim.env.TERM or ''):find('kitty', 1, true) ~= nil
end

local function drop_picture(bufnr)
  if shown then
    pcall(shown.clear, shown)
    shown = nil
  end
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, marks, 0, -1)
  end
end

function M.filetype_hook(filepath, bufnr, opts)
  if not PICTURES[(filepath:match('%.(%w+)$') or ''):lower()] then
    drop_picture(bufnr)
    return true
  end
  if not in_kitty() or package.loaded['image'] == nil then
    return true
  end
  local win = opts.winid
  if not win or not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(bufnr) then
    return true
  end
  -- The previewer has just filled the buffer with the file's bytes: start from
  -- an empty buffer, without the highlights and marks of the previous file.
  drop_picture(bufnr)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
  for _, namespace in ipairs(vim.api.nvim_get_namespaces()) do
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
  if not pcall(image.render, image) then
    return false
  end
  -- Centre the picture in the preview window: as many blank lines above it as
  -- are left below, and a left margin of half the spare columns.
  local function centre(columns, rows)
    local top = math.max(0, math.floor((vim.api.nvim_win_get_height(win) - rows) / 2))
    local left = math.max(0, math.floor((vim.api.nvim_win_get_width(win) - columns) / 2))
    local lines = {}
    for _ = 1, top + 1 do
      lines[#lines + 1] = ''
    end
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    pcall(image.render, image, { x = left, y = top })
  end
  -- Right after the first render its size in cells is not known yet: work it
  -- out the way image.nvim does, then correct it once the real one is in.
  local size = require('image.utils.term').get_size()
  if size then
    local aspect = image.image_width / image.image_height
    local columns = math.min(math.floor(vim.api.nvim_win_get_width(win) * 0.96), math.ceil(image.image_width / size.cell_width))
    local rows = math.ceil(columns * size.cell_width / aspect / size.cell_height)
    local max_rows = math.floor(vim.api.nvim_win_get_height(win) * 0.94)
    if rows > max_rows then
      rows = max_rows
      columns = math.ceil(rows * size.cell_height * aspect / size.cell_width)
    end
    centre(columns, rows)
    vim.defer_fn(function()
      local drawn = image.rendered_geometry
      if shown == image and drawn and drawn.width and (drawn.width ~= columns or drawn.height ~= rows) then
        centre(drawn.width, drawn.height)
      end
    end, 80)
  end
  return false
end

return M
