-- Run with: nvim --headless -u NONE -l tests/run.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.rtp:prepend(root)
local passed, failed = 0, 0
local temporary = {}
local original = { system = vim.system, notify = vim.notify, select = vim.ui.select }
local notifications

local function eq(actual, expected) assert(vim.deep_equal(actual, expected), 'Expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual)) end
local function wait(predicate, message) assert(vim.wait(4000, predicate, 10), message or 'Timed out') end
local function tempdir()
  local path = vim.fn.tempname() .. ' space ü'
  vim.fn.mkdir(path, 'p')
  temporary[#temporary + 1] = path
  return path
end
local function test(name, fn)
  notifications = {}
  vim.notify = function(message) notifications[#notifications + 1] = message end
  -- A stand-in for `pi`: the tests need neither the CLI nor credentials.
  vim.g.pi_command = { 'python3', root .. '/tests/fixtures/pi.py' }
  vim.g.pi_completion_model, vim.g.pi_completion_thinking = nil, nil
  vim.env.NVIM_PI_FIXTURE = nil
  local ok, err = xpcall(fn, debug.traceback)
  vim.system, vim.ui.select = original.system, original.select
  vim.cmd 'stopinsert'
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end
  end
  vim.cmd 'silent! only!'
  vim.cmd 'enew!'
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and buf ~= vim.api.nvim_get_current_buf() then vim.api.nvim_buf_delete(buf, { force = true }) end
  end
  vim.cmd.cd(root)
  if ok then
    passed = passed + 1
    print('PASS ' .. name)
  else
    failed = failed + 1
    print('FAIL ' .. name .. '\n' .. err)
  end
end

dofile(root .. '/tests/plugins.lua')(test, eq, tempdir)
dofile(root .. '/tests/completion.lua')(test, eq, tempdir, wait)
dofile(root .. '/tests/markdown_view.lua')(test, eq)
dofile(root .. '/tests/markdown_images.lua')(test, eq)
dofile(root .. '/tests/markdown_preview.lua')(test, eq)

vim.notify = original.notify
for _, path in ipairs(temporary) do
  vim.fn.delete(path, 'rf')
end
print(('\n%d passed, %d failed'):format(passed, failed))
vim.cmd(failed > 0 and 'cquit 1' or 'qa!')
