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
      'minuet-ai.nvim',
      'ollama.nvim',
      'peek.nvim',
      'toggleterm.nvim',
      'telescope.nvim',
      'neo-tree.nvim',
      'csvview.nvim',
      'oklch-color-picker.nvim',
      'nvim-ufo',
      'nvim-lint',
      'nvim-dap',
    },
  }
  assert(vim.fn.exists ':Pi' == 2)
  assert(vim.fn.exists ':PeekOpen' == 2)
  assert(vim.fn.exists ':CheckInlineCompletionProvider' == 2)
  assert(require('minuet').config.provider == 'pi')
  assert(require('minuet').config.provider_options.pi.model == 'zai/glm-5.3-flash')
  local function key(lhs) vim.fn.maparg(lhs, 'n', false, true).callback() end
  key '<leader>tn'
  local term_buf = vim.api.nvim_get_current_buf()
  assert(vim.bo[term_buf].buftype == 'terminal')
  key '<leader>tt'
  assert(vim.fn.bufwinid(term_buf) == -1)
  key '<leader>tt'
  assert(vim.fn.bufwinid(term_buf) ~= -1)
  key '<leader>tK'
  assert(not vim.api.nvim_buf_is_valid(term_buf))
  -- Closing the source pane must not make shell hide/kill fail with E444.
  key '<leader>tn'
  term_buf = vim.api.nvim_get_current_buf()
  vim.cmd 'only'
  key '<leader>tt'
  assert(vim.fn.bufwinid(term_buf) == -1)
  key '<leader>tt'
  vim.cmd 'only'
  key '<leader>tk'
  assert(not vim.api.nvim_buf_is_valid(term_buf))
  -- A tab-local toggle must not hide a terminal displayed in another tab.
  key '<leader>tn'
  term_buf = vim.api.nvim_get_current_buf()
  local term_win = vim.api.nvim_get_current_win()
  vim.cmd 'tabnew'
  key '<leader>tt'
  assert(vim.api.nvim_win_is_valid(term_win) and vim.api.nvim_win_get_buf(term_win) == term_buf)
  key '<leader>tK'
  assert(not vim.api.nvim_buf_is_valid(term_buf))

  vim.g.pi_command = { 'python3', root .. '/tests/fixtures/pi.py' }
  vim.env.NVIM_PI_FIXTURE = 'normal'
  local chat = require 'config.opencode.chat'
  chat.open 'integration prompt'
  local composer = vim.api.nvim_get_current_buf()
  assert(vim.bo[composer].buftype == 'nofile')
  assert(vim.b[composer].minuet_virtual_text_auto_trigger == false)
  local function transcript()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):match '^pi://' then return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') end
    end
    return ''
  end
  assert(vim.wait(5000, function() return transcript():find('[Connected]', 1, true) end, 10))
  assert(vim.api.nvim_get_current_buf() == composer, 'Composer focus changed to: ' .. vim.api.nvim_buf_get_name(0))
  vim.fn.maparg('<C-s>', 'n', false, true).callback()
  assert(vim.wait(5000, function() return transcript():find('[Ready]', 1, true) end, 10))
  assert(transcript():find('Final ✓', 1, true))
  assert(not vim.api.nvim_buf_is_valid(composer))
  chat.stop(true)
  vim.wait(100)

  -- Exercise the real Minuet backend with an isolated Pi subprocess.
  vim.cmd 'stopinsert'
  vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'local function multiply(a, b)', '  return a *', 'end' })
  vim.api.nvim_win_set_cursor(0, { 2, 11 })
  vim.env.NVIM_PI_FIXTURE = 'completion'
  local completion
  require('minuet.backends.pi').complete(
    { lines_before = 'local function multiply(a, b)\n  return a *', lines_after = '\nend', opts = {} },
    function(items) completion = items end
  )
  assert(vim.wait(5000, function() return completion ~= nil end, 10))
  assert(vim.deep_equal(completion, { ' b' }), vim.inspect(completion))
  assert(#require('minuet.backends.common').current_jobs == 0)
  vim.cmd 'SelectInlineModel zai/glm-5.3-highspeed'
  assert(require('minuet').config.provider_options.pi.model == 'zai/glm-5.3-highspeed')
  assert(#errors == 0, table.concat(errors, '\n'))
end, debug.traceback)
vim.notify = original_notify
if not ok then
  print(failure)
  vim.cmd 'cquit 1'
end
print 'PASS installed-plugin integration (Pi chat/completion, shell lifecycle, Markdown, UI and debugger loading)'
vim.cmd 'qa!'
