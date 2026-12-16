local M = {}

local function normalize_path(path)
  if not path or path == '' then return nil end

  return vim.fs.normalize(vim.fn.fnamemodify(path, ':p'), { expand_env = false })
end

function M.has_imagemagick() return vim.fn.executable 'magick' == 1 or vim.fn.executable 'convert' == 1 end

function M.image_backend()
  local term = (vim.env.TERM or ''):lower()
  local term_program = (vim.env.TERM_PROGRAM or ''):lower()

  if vim.env.KITTY_WINDOW_ID or term:find('kitty', 1, true) then return 'kitty' end
  if term_program == 'wezterm' or term_program == 'ghostty' then return 'kitty' end
  if vim.fn.executable 'ueberzugpp' == 1 then return 'ueberzug' end

  return nil
end

function M.open(path)
  local target = normalize_path(path or vim.api.nvim_buf_get_name(0))
  if not target then
    vim.notify('No file path available to open with the system app.', vim.log.levels.WARN)
    return
  end

  -- File URIs keep literal $, %, # and spaces intact. Never wait on a GUI app:
  -- SystemObj:wait(timeout) can terminate it when that deadline expires.
  local ok, result, err = pcall(vim.ui.open, vim.uri_from_fname(target))
  if not ok then err = result end
  if err then vim.notify(tostring(err), vim.log.levels.ERROR) end
end

--- Open a PDF in the terminal: `kpdf` (kitty graphics + poppler) in a kitty
--- overlay above nvim; `q` there comes back to the editor. Falls back to the
--- system application outside kitty or when the viewer is missing.
function M.open_pdf(path)
  local target = normalize_path(path or vim.api.nvim_buf_get_name(0))
  if not target then
    vim.notify('No PDF path given.', vim.log.levels.WARN)
    return
  end
  local viewer = vim.fn.exepath 'kpdf'
  if viewer == '' or vim.env.KITTY_LISTEN_ON == nil or vim.fn.executable 'kitty' ~= 1 then
    M.open(target)
    return
  end
  local result = vim.system({
    'kitty',
    '@',
    '--to',
    vim.env.KITTY_LISTEN_ON,
    'launch',
    '--type=overlay',
    '--title=' .. vim.fn.fnamemodify(target, ':t'),
    '--cwd=' .. vim.fn.fnamemodify(target, ':h'),
    viewer,
    target,
  }, { text = true }):wait()
  if result.code ~= 0 then
    vim.notify('kpdf failed: ' .. (result.stderr or ''):gsub('%s+', ' '), vim.log.levels.ERROR)
    M.open(target)
  end
end

function M.open_neotree_node(state)
  local node = state.tree and state.tree:get_node()
  if not node or node.type ~= 'file' then
    vim.notify('Select a file to open with the system app.', vim.log.levels.WARN)
    return
  end

  M.open(node:get_id())
end

return M
