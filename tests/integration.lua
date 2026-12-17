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
end, debug.traceback)
vim.notify = original_notify
if not ok then
  print(failure)
  vim.cmd 'cquit 1'
end
print 'PASS installed-plugin integration (completion, media commands, Markdown, UI and lint loading)'
vim.cmd 'qa!'
