-- An image file opened in nvim (image.nvim takes over the buffer and draws
-- it) is drawn in the middle of the window, instead of in its top-left corner.
--
-- image.nvim opens such files through `hijack_buffer(path, win, buf, options)`,
-- which accepts a position: wrap it to compute the centre. The picture is
-- anchored to a buffer line, so the vertical offset is made of blank lines.
local M = {}

local centred = {} -- [window] = picture drawn there
local installed = false

--- The picture's size in cells, as image.nvim will draw it (kept in ratio).
local function cells_of(image, win)
  local size = require('image.utils.term').get_size()
  if not size or not image.image_width or not image.image_height then
    return nil
  end
  local aspect = image.image_width / image.image_height
  local columns = math.min(math.floor(vim.api.nvim_win_get_width(win) * 0.94), math.ceil(image.image_width / size.cell_width))
  local rows = math.ceil(columns * size.cell_width / aspect / size.cell_height)
  local max_rows = math.floor(vim.api.nvim_win_get_height(win) * 0.92)
  if rows > max_rows then
    rows = max_rows
    columns = math.ceil(rows * size.cell_height * aspect / size.cell_width)
  end
  return columns, rows
end

--- Draw `image` in the middle of its window (`columns`/`rows` in cells when
--- known, otherwise worked out from the picture's pixels).
function M.centre(image, columns, rows)
  local win, buf = image.window, image.buffer
  if not win or not vim.api.nvim_win_is_valid(win) or not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.api.nvim_win_get_buf(win) ~= buf then
    return
  end
  if not columns or not rows then
    columns, rows = cells_of(image, win)
  end
  if not columns or not rows then
    return
  end
  local top = math.max(0, math.floor((vim.api.nvim_win_get_height(win) - rows) / 2))
  local left = math.max(0, math.floor((vim.api.nvim_win_get_width(win) - columns) / 2))
  local lines = {}
  for _ = 1, top + 1 do
    lines[#lines + 1] = ''
  end
  -- image.nvim places a picture in a normal window by asking nvim where a
  -- buffer cell is on screen: the anchor line must be long enough for that
  -- column to exist.
  lines[top + 1] = string.rep(' ', left)
  local modifiable = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = modifiable
  centred[win] = image
  image:render({ x = left, y = top })
end

-- While a window shows a picture, it has no line numbers, signs, fold column,
-- color column or indent guides around it. The window's own values come back
-- when the picture leaves it.
local PLAIN = { number = false, relativenumber = false, signcolumn = 'no', foldcolumn = '0', colorcolumn = '', list = false, cursorline = false }
local saved = {} -- [window] = its options before the picture

local function hide_chrome(win, buf)
  if not saved[win] then
    local values = {}
    for name in pairs(PLAIN) do
      values[name] = vim.api.nvim_get_option_value(name, { win = win })
    end
    saved[win] = values
  end
  for name, value in pairs(PLAIN) do
    pcall(vim.api.nvim_set_option_value, name, value, { win = win })
  end
  pcall(function() require('ibl').setup_buffer(buf, { enabled = false }) end)
end

local function restore_chrome(win)
  local values = saved[win]
  if not values then
    return
  end
  saved[win] = nil
  if vim.api.nvim_win_is_valid(win) then
    for name, value in pairs(values) do
      pcall(vim.api.nvim_set_option_value, name, value, { win = win })
    end
  end
end

function M.setup()
  if installed or package.loaded['image'] == nil then
    return
  end
  installed = true
  local group = vim.api.nvim_create_augroup('image-centre', { clear = true })
  local is_picture = function(buf) return vim.bo[buf].filetype == 'image_nvim' end
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = group,
    callback = function(args)
      if is_picture(args.buf) then
        hide_chrome(vim.api.nvim_get_current_win(), args.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd('BufWinLeave', {
    group = group,
    callback = function(args)
      if is_picture(args.buf) then
        restore_chrome(vim.api.nvim_get_current_win())
      end
    end,
  })
  local api = require 'image'
  if type(api.hijack_buffer) ~= 'function' then
    return
  end
  local hijack = api.hijack_buffer
  api.hijack_buffer = function(path, win, buf, options)
    local image = hijack(path, win, buf, options)
    if not image or not image.window or not vim.api.nvim_win_is_valid(image.window) then
      return image
    end
    M.centre(image)
    -- The window can still change size right after the buffer is opened (the
    -- UI settles): centre again once it has.
    vim.defer_fn(function()
      if centred[image.window] == image then
        M.centre(image)
      end
    end, 400)
    -- Right after the first render the drawn size is not known yet: it can
    -- differ from the computed one by a cell. Correct it once it is.
    vim.defer_fn(function()
      local drawn = image.rendered_geometry
      if drawn and drawn.width and drawn.height and centred[image.window] == image then
        local columns, rows = cells_of(image, image.window)
        if columns and (drawn.width ~= columns or drawn.height ~= rows) then
          M.centre(image, drawn.width, drawn.height)
        end
      end
    end, 80)
    return image
  end

  -- Keep it in the middle when the window or the screen changes size.
  vim.api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
    group = group,
    callback = function()
      for win, image in pairs(centred) do
        if vim.api.nvim_win_is_valid(win) then
          M.centre(image)
        else
          centred[win] = nil
        end
      end
    end,
  })
end

return M
