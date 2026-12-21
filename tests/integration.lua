-- Optional: run with the normal config and installed plugins:
-- nvim --headless -u ./init.lua -l tests/integration.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
local errors = {}
local original_notify = vim.notify
vim.notify = function(message, level, opts)
  if level == vim.log.levels.ERROR then errors[#errors + 1] = message end
  original_notify(message, level, opts)
end
local ok, failure = xpcall(function()
  require('lazy').load {
    plugins = {
      'telescope.nvim',
      'neo-tree.nvim',
      'csvview.nvim',
      'oklch-color-picker.nvim',
      'nvim-ufo',
      'nvim-lint',
    },
  }
  for _, command in ipairs { 'CheckInlineCompletionProvider', 'MdPreview', 'PdfOpen', 'OpenWithSystemApp' } do
    assert(vim.fn.exists(':' .. command) == 2, 'Missing command: ' .. command)
  end
  for _, key in ipairs { '<leader>mp', '<leader>mo' } do
    assert(vim.fn.maparg(key, 'n') ~= '', 'Missing mapping: ' .. key)
  end

  -- Exercise the real Minuet backend with an isolated Pi stand-in.
  vim.cmd 'stopinsert'
  vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'local function multiply(a, b)', '  return a *', 'end' })
  vim.api.nvim_win_set_cursor(0, { 2, 11 })
  vim.g.pi_command = { 'python3', root .. '/tests/fixtures/pi.py' }
  vim.env.NVIM_PI_FIXTURE = 'completion'
  local completion
  require('config.inline').complete(
    { lines_before = 'local function multiply(a, b)\n  return a *', lines_after = '\nend', opts = {} },
    function(text) completion = text or false end
  )
  assert(vim.wait(5000, function() return completion ~= nil end, 10))
  assert(completion == ' b', vim.inspect(completion))
  vim.cmd 'SelectInlineModel zai/glm-5.3-highspeed'
  assert(#errors == 0, table.concat(errors, '\n'))

  -- The Markdown renderer with the real plugins: nvim-ufo folds the `<details>`
  -- blocks of README.md and closes those without `open`; markview is gone.
  local warnings = {}
  vim.notify = function(message, level, opts)
    if level == vim.log.levels.WARN then warnings[#warnings + 1] = tostring(message) end
    original_notify(message, level, opts)
  end
  require('lazy').load { plugins = { 'nvim-ufo', 'nvim-treesitter', '3rd/image.nvim' } }
  vim.cmd 'edit README.md'
  local view = require 'config.markdown_view'
  local buf = vim.api.nvim_get_current_buf()
  assert(vim.bo[buf].filetype == 'markdown', 'the README is Markdown')
  assert(vim.wo.conceallevel ~= 2 and vim.wo.linebreak, 'a buffer to edit is plain text, wrapped at words')
  -- ... and drawn only where the page is shown (the preview starts the view)
  view.setup()
  vim.bo[buf].filetype = 'markdown' -- (its FileType event starts the drawing)
  assert(vim.wo.conceallevel == 2, 'with the view on, the window conceals the markup')
  assert(vim.treesitter.highlighter.active[buf] ~= nil, 'treesitter highlights the Markdown buffer')
  -- The drawing is scheduled (one render per tick): wait for it.
  local marks = function() return #vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_create_namespace 'markdown_view', 0, -1) end
  assert(vim.wait(5000, function() return marks() > 100 end, 20), ('the README is drawn (%d marks)'):format(marks()))
  local folds = view.ufo_folds(buf)
  assert(#folds == 15, ('the 15 details blocks of the README: %d'):format(#folds))
  assert(
    vim.wait(5000, function()
      for _, fold in ipairs(folds) do
        -- (a nested block is closed with the block around it: any closed line will do)
        if fold.kind == 'details' and vim.fn.foldclosed(fold.startLine + 1) == -1 then return false end
      end
      return true
    end, 50),
    'nvim-ufo folds the blocks without `open`: '
      .. vim.inspect(vim.tbl_map(function(f) return { f.kind, f.startLine, vim.fn.foldclosed(f.startLine + 1) } end, folds)):gsub('%s+', ' ')
  )
  assert(package.loaded['markview'] == nil, 'markview is not loaded')
  assert(#warnings == 0 and #errors == 0, table.concat(vim.list_extend(warnings, errors), '\n'))
end, debug.traceback)
vim.notify = original_notify
if not ok then
  print(failure)
  vim.cmd 'cquit 1'
end
print 'PASS installed-plugin integration (completion, media commands, Markdown view, UI and lint loading)'
vim.cmd 'qa!'
