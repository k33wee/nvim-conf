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

--- Route every PDF opened in nvim to the terminal viewer, whatever the entry
--- point (Neo-tree, `:e`, `nvim file.pdf`, fuzzy finder): the buffer would only
--- hold binary bytes. Set `g:pdf_open_in_terminal = 0` to keep raw buffers.
function M.setup_pdf()
  vim.api.nvim_create_autocmd('BufReadPre', {
    pattern = '*.pdf',
    group = vim.api.nvim_create_augroup('pdf-open-in-terminal', { clear = true }),
    callback = function(args)
      -- Lua treats 0 as true, so both `0` and `v:false` have to mean "off".
      local setting = vim.g.pdf_open_in_terminal
      if setting == 0 or setting == false or setting == 'no' then return end
      vim.schedule(function()
        if vim.api.nvim_buf_is_valid(args.buf) and vim.api.nvim_get_current_buf() == args.buf then
          -- back to the buffer that was shown before, then drop the PDF bytes
          pcall(vim.cmd, 'bprevious')
          pcall(vim.api.nvim_buf_delete, args.buf, { force = true })
        end
        M.open_pdf(args.file)
      end)
    end,
  })
end

--- Open a file with `kpdf` (the kitty PDF and Markdown viewer): in an overlay
--- (a PDF from neo-tree), or in a split taking half of the window (a Markdown
--- file from `<leader>mp`). Outside kitty, the system opener is used.
function M.open_pdf(path, placement)
  local target = normalize_path(path or vim.api.nvim_buf_get_name(0))
  if not target then
    vim.notify('No file path given.', vim.log.levels.WARN)
    return
  end
  local viewer = vim.fn.exepath 'kpdf'
  if viewer == '' or vim.env.KITTY_LISTEN_ON == nil or vim.fn.executable 'kitty' ~= 1 then
    M.open(target)
    return
  end
  -- A split is a window launched at a location (kitty has no `--type=split`).
  local launch = placement == 'split' and { '--location=vsplit' } or { '--type=overlay' }
  local result = vim
    .system({
      'kitty',
      '@',
      '--to',
      vim.env.KITTY_LISTEN_ON,
      'launch',
      unpack(launch),
      '--title=' .. vim.fn.fnamemodify(target, ':t'),
      '--cwd=' .. vim.fn.fnamemodify(target, ':h'),
      '--env',
      'KPDF_THEME=' .. vim.o.background,
      viewer,
      target,
    }, { text = true })
    :wait()
  if result.code ~= 0 then
    vim.notify('kpdf failed: ' .. (result.stderr or ''):gsub('%s+', ' '), vim.log.levels.ERROR)
    M.open(target)
  end
end

--- Show a Markdown file in the right half of the window: as a page drawn by
--- nvim itself (config/markdown_preview.lua), or with kpdf when
--- `vim.g.markdown_preview_native` is false.
function M.open_markdown(path)
  if vim.g.markdown_preview_native == false then
    M.open_pdf(path, 'split')
  else
    require('config.markdown_preview').launch(path)
  end
end

--- The Markdown file being edited, for kitty's `super+shift+m` shortcut: the
--- shortcut runs outside nvim, so it reads it from this file.
local CURRENT = vim.fn.stdpath 'state' .. '/kitty-markdown'

function M.setup_markdown()
  vim.fn.mkdir(vim.fn.fnamemodify(CURRENT, ':h'), 'p')
  local remember = function()
    local name = vim.api.nvim_buf_get_name(0)
    local markdown = name:lower():match '%.m[d]x?$' or name:lower():match '%.markdown$' or name:lower():match '%.qmd$'
    if markdown and vim.fn.filereadable(name) == 1 then vim.fn.writefile({ name }, CURRENT) end
  end
  vim.api.nvim_create_autocmd({ 'BufEnter', 'FocusGained' }, {
    group = vim.api.nvim_create_augroup('kitty-markdown', { clear = true }),
    callback = remember,
  })
end

function M.open_neotree_node(state)
  local node = state.tree and state.tree:get_node()
  if not node or node.type ~= 'file' then
    vim.notify('Select a file to open with the system app.', vim.log.levels.WARN)
    return
  end

  M.open(node:get_id())
end

function M.setup()
  M.setup_pdf()
  M.setup_markdown()
  -- `<leader>m`: the Markdown file being edited as a page in half of the window, or closed.
  vim.api.nvim_create_user_command('MdPreview', function()
    if vim.g.markdown_preview_native == false then return M.open_pdf(vim.api.nvim_buf_get_name(0), 'split') end
    require('config.markdown_preview').toggle()
  end, { desc = 'The current Markdown file as a page in half of the window, or closed' })
  vim.keymap.set('n', '<leader>p', '<cmd>MdPreview<cr>', { desc = '[P]review the Markdown file in half of the window, or closed' })
  vim.api.nvim_create_user_command('PdfOpen', function(opts) M.open_pdf(opts.args ~= '' and opts.args or nil) end, {
    nargs = '?',
    complete = 'file',
    desc = 'Open a PDF in the terminal viewer (kpdf in kitty; system app elsewhere)',
  })
  vim.api.nvim_create_user_command('OpenWithSystemApp', function(opts) M.open(opts.args ~= '' and opts.args or nil) end, {
    nargs = '?',
    complete = 'file',
    desc = 'Open a file with the system default application',
  })
  vim.keymap.set('n', '<leader>mo', M.open, { desc = '[M]edia [O]pen with system app' })
end

return M
