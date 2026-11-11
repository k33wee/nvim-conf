-- Optional real ghost-text/Tab playtest (no network):
-- nvim --headless -u ./init.lua "+lua dofile('tests/completion_ui.lua')"
-- -l mode exits when entering the input loop, before timer assertions can run.
assert(not vim.list_contains(vim.v.argv, '-l'), 'Run this playtest with +lua dofile, not -l')
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.g.pi_command = { 'python3', root .. '/tests/fixtures/pi.py' }
vim.env.NVIM_PI_FIXTURE = 'completion'
require('lazy').load { plugins = { 'minuet-ai.nvim' } }
vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false))
local line = '  return a *'
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'local function multiply(a, b)', line, 'end' })
vim.api.nvim_win_set_cursor(0, { 2, #line - 1 })
vim.b.minuet_virtual_text_auto_trigger = true
local finished = false
local function finish(err)
  if finished then return end
  finished = true
  require('minuet.backends.pi').cancel()
  if err then
    io.stderr:write(tostring(err) .. '\n')
    vim.cmd 'cquit 1'
  end
  io.stdout:write 'PASS automatic Pi ghost text appears and Tab inserts the continuation\n'
  vim.cmd 'qa!'
end
vim.defer_fn(function() finish 'Ghost text did not appear before the deadline' end, 6000)
local function poll()
  if finished then return end
  local ok, visible = pcall(require('minuet.virtualtext').action.is_visible)
  if not ok then
    finish(visible)
    return
  end
  if not visible then
    vim.defer_fn(poll, 20)
    return
  end
  -- Go through the actual insert-mode mapping, not a direct backend/accept call.
  vim.api.nvim_feedkeys(vim.keycode '<Tab>', 'm', false)
  vim.defer_fn(function()
    local actual = vim.api.nvim_buf_get_lines(0, 1, 2, false)[1]
    finish(actual ~= line .. ' b' and ('Tab inserted unexpected content: ' .. vim.inspect(actual)) or nil)
  end, 100)
end
vim.defer_fn(poll, 20)
-- Keep insert mode running while timers and the Pi subprocess drive the test.
-- finish() always exits explicitly, on success or after the six-second deadline.
vim.api.nvim_feedkeys('A', 'xt!', false)
finish 'Insert-mode playtest exited early'
