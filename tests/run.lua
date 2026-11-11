-- Run with: nvim --headless -u NONE -l tests/run.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.rtp:prepend(root)
local passed, failed = 0, 0
local clients, temporary = {}, {}
local original = { system = vim.system, notify = vim.notify, setreg = vim.fn.setreg, select = vim.ui.select, input = vim.ui.input }
local notifications

local function eq(actual, expected) assert(vim.deep_equal(actual, expected), 'Expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual)) end
local function wait(predicate, message) assert(vim.wait(4000, predicate, 10), message or 'Timed out') end
local function tempdir()
  local path = vim.fn.tempname() .. ' space ü'
  vim.fn.mkdir(path, 'p')
  temporary[#temporary + 1] = path
  return path
end
local function fixture_log()
  local lines = vim.fn.readfile(vim.env.NVIM_PI_LOG)
  local records = {}
  for _, line in ipairs(lines) do
    records[#records + 1] = vim.json.decode(line)
  end
  return records
end
local function logged(kind)
  if vim.fn.filereadable(vim.env.NVIM_PI_LOG) == 0 then return nil end
  for _, entry in ipairs(fixture_log()) do
    if entry.type == kind then return entry end
  end
end
local function test(name, fn)
  notifications = {}
  vim.notify = function(message) notifications[#notifications + 1] = message end
  vim.g.pi_command = { 'python3', root .. '/tests/fixtures/pi.py' }
  vim.g.pi_model, vim.g.pi_thinking = nil, nil
  vim.g.pi_completion_model, vim.g.pi_completion_thinking = nil, nil
  vim.env.NVIM_PI_FIXTURE = 'normal'
  vim.env.NVIM_PI_SESSION_FILE = ''
  vim.env.NVIM_PI_LOG = tempdir() .. '/records.jsonl'
  local ok, err = xpcall(fn, debug.traceback)
  vim.system, vim.fn.setreg, vim.ui.select, vim.ui.input = original.system, original.setreg, original.select, original.input
  local chat = package.loaded['config.opencode.chat']
  if chat then chat.stop(true) end
  for _, client in ipairs(clients) do
    client:stop()
  end
  vim.wait(2500, function()
    for _, client in ipairs(clients) do
      if client.job then return false end
    end
    return true
  end, 10)
  clients = {}
  vim.cmd 'stopinsert'
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then pcall(vim.api.nvim_win_close, win, true) end
  end
  vim.cmd 'silent! tabonly!'
  vim.cmd 'silent! only!'
  vim.cmd 'enew!'
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and buf ~= vim.api.nvim_get_current_buf() then vim.api.nvim_buf_delete(buf, { force = true }) end
  end
  vim.cmd.cd(root)
  for name2 in pairs(package.loaded) do
    if name2:match '^config%.opencode' then package.loaded[name2] = nil end
  end
  if ok then
    passed = passed + 1
    print('PASS ' .. name)
  else
    failed = failed + 1
    print('FAIL ' .. name .. '\n' .. err)
  end
end
local function start(opts)
  opts = opts or {}
  opts.args = opts.args or vim.list_extend(require('config.opencode.pi').args(), { '--mode', 'rpc' })
  opts.cwd = opts.cwd or root
  local client, err = require('config.opencode.rpc').start(opts)
  assert(client, err)
  clients[#clients + 1] = client
  return client
end
local function transcript()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf):match '^pi://' then return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), buf end
  end
  return ''
end
local function connected()
  wait(function() return transcript():find('[Connected]', 1, true) end, 'Chat did not connect')
end

test('Pi argv is shell-free and configurable; print mode disables tools and MCP', function()
  vim.g.pi_command = { '/bin/a path', '--custom' }
  vim.g.pi_model, vim.g.pi_thinking = 'provider/model', 'high'
  local pi = require 'config.opencode.pi'
  eq(pi.args(), { '/bin/a path', '--custom', '--model', 'provider/model', '--thinking', 'high' })
  assert(vim.list_contains(pi.print_args 'system', '--no-mcp'))
  vim.g.pi_command = {}
  assert(not pi.available())
  vim.g.pi_command = { unexpected = 'pi' }
  assert(not pi.available())
  vim.g.pi_command = { 'pi' }
  vim.g.pi_model = 42
  assert(not pi.available())
end)

test('RPC frames fragmented UTF-8 and CRLF records; waits through agent_settled', function()
  local events, accepted = {}, false
  local client = start { on_event = function(event) events[#events + 1] = event end }
  client:request({ type = 'prompt', message = 'hello\nworld' }, function(_, err)
    assert(not err, err)
    accepted = true
  end)
  wait(function() return #events > 0 and events[#events].type == 'agent_settled' end)
  assert(accepted)
  eq(events[4].assistantMessageEvent.delta, 'draft ✓\226\128\168')
  assert(logged('prompt').message == 'hello\nworld')
end)

test('RPC correlates out-of-order responses and reports command failures', function()
  local order, errors = {}, {}
  local client = start()
  client:request({ type = 'hold' }, function(data) order[#order + 1] = data.order end)
  client:request({ type = 'release' }, function(data) order[#order + 1] = data.order end)
  client:request({ type = 'fail' }, function(_, err) errors[#errors + 1] = err end)
  wait(function() return #order == 2 and #errors == 1 end)
  eq(order, { 2, 1 })
  eq(errors, { 'rejected request' })
  assert(next(client.pending) == nil)
end)

test('RPC startup failure, malformed records, timeout and shutdown do not hang', function()
  local client, err = require('config.opencode.rpc').start { args = { '/does/not/exist' }, cwd = root }
  assert(not client and err)
  vim.env.NVIM_PI_FIXTURE = 'invalid'
  local protocol_error
  client = start { on_error = function(failure) protocol_error = failure end }
  wait(function() return protocol_error ~= nil and client.job == nil end)
  vim.env.NVIM_PI_FIXTURE = 'hang'
  client = start { timeout = 50 }
  local calls = 0
  client:request({ type = 'get_state' }, function(_, failure)
    calls = calls + 1
    assert(failure:find('timed out', 1, true))
  end)
  wait(function() return calls == 1 end)
  client:stop()
  assert(not client:write { type = 'prompt' })
  eq(next(client.pending), nil)
end)

test('RPC serialization failures release pending requests instead of crashing', function()
  local client = start()
  local failure
  eq(client:request({ type = 'prompt', invalid = function() end }, function(_, err) failure = err end), false)
  assert(failure)
  eq(next(client.pending), nil)
end)

test('RPC unexpected exit fails pending requests once and preserves stderr', function()
  vim.env.NVIM_PI_FIXTURE = 'exit'
  local result, count = nil, 0
  local client = start { on_exit = function(code, expected, stderr) result = { code, expected, stderr } end }
  client:request({ type = 'get_state' }, function(_, err)
    assert(err)
    count = count + 1
  end)
  wait(function() return result ~= nil end)
  eq(result, { 7, false, 'fixture startup failed' })
  eq(count, 1)
end)

test('Native chat replaces streaming drafts with final text and keeps shells untouched', function()
  vim.cmd 'new'
  local other = vim.api.nvim_get_current_buf()
  vim.bo[other].buftype = 'nofile'
  vim.bo[other].filetype = 'toggleterm'
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  assert(chat.send 'hello')
  wait(function() return transcript():find('[Ready]', 1, true) end)
  local text, buf = transcript()
  assert(text:find('Final ✓', 1, true) and not text:find('draft', 1, true))
  assert(text:find('tool output', 1, true))
  assert(vim.fn.bufwinid(other) ~= -1, 'Pi hid an unrelated shell')
  eq(vim.bo[buf].buftype, 'nofile')
  assert(not vim.bo[buf].modifiable)
  chat.toggle()
  eq(vim.fn.bufwinid(buf), -1)
  chat.toggle()
  eq(#vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log()), 1)
end)

test('Deleting a transcript during streaming safely recreates it with authoritative output', function()
  vim.env.NVIM_PI_FIXTURE = 'pause_stream'
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  chat.send 'hello'
  wait(function() return transcript():find('draft', 1, true) end)
  local _, buf = transcript()
  vim.api.nvim_buf_delete(buf, { force = true })
  wait(function() return transcript():find('[Ready]', 1, true) end)
  assert(transcript():find('Final ✓', 1, true))
end)

test('Chat composer is multiline and preserves a cancelled draft', function()
  local chat = require 'config.opencode.chat'
  chat.open 'first\nsecond'
  connected()
  local editor = vim.api.nvim_get_current_buf()
  eq(vim.api.nvim_buf_get_lines(editor, 0, -1, false), { 'first', 'second' })
  vim.cmd 'stopinsert'
  vim.fn.maparg('q', 'n', false, true).callback()
  chat.open()
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { 'first', 'second' })
  vim.fn.maparg('<C-s>', 'n', false, true).callback()
  wait(function() return logged 'prompt' ~= nil end)
  eq(logged('prompt').message, 'first\nsecond')
end)

test('Chat rejects early submission without losing text; abort clears queue first', function()
  local chat = require 'config.opencode.chat'
  chat.open 'early draft'
  eq(chat.send 'early draft', false)
  connected()
  chat.abort()
  wait(function() return logged 'abort' ~= nil end)
  local kinds = {}
  for _, entry in ipairs(fixture_log()) do
    if entry.type then kinds[#kinds + 1] = entry.type end
  end
  eq(kinds, { 'get_state', 'clear_queue', 'abort' })
end)

test('Aborting restores queued prompts without overwriting an open draft', function()
  vim.env.NVIM_PI_FIXTURE = 'queue'
  local chat = require 'config.opencode.chat'
  chat.open 'already drafting'
  connected()
  chat.abort()
  wait(function() return logged 'abort' ~= nil end)
  eq(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n'), 'already drafting\n\nsteer me\n\nfollow up')
end)

test('Chat restarts its own process after stop, and handles rejected prompts', function()
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  chat.send 'reject'
  wait(function() return table.concat(notifications):find('prompt rejected', 1, true) end)
  chat.stop()
  chat.open()
  wait(function()
    return #vim.tbl_filter(function(entry) return entry.type == 'get_state' end, fixture_log()) == 2
  end)
end)

test('Extension dialogs require a user decision; input, editor and cancellation round-trip', function()
  vim.env.NVIM_PI_FIXTURE = 'ui'
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  local choose, enter
  vim.ui.select = function(items, _, callback)
    eq(items[1], choose and 'Allow' or 'No')
    choose = callback
  end
  vim.ui.input = function(opts, callback)
    eq(opts.default, nil)
    enter = callback
  end
  chat.send 'confirm'
  wait(function() return choose ~= nil end)
  assert(not logged 'extension_ui_response', 'A permission dialog was answered automatically')
  choose 'No'
  wait(function() return logged 'extension_ui_response' ~= nil end)
  eq(logged('extension_ui_response').confirmed, false)
  -- Wait for the second select dialog rather than depending on process startup delays.
  local old_choose = choose
  chat.send 'select'
  wait(function() return choose ~= old_choose end)
  choose(nil)
  chat.send 'input'
  wait(function() return enter ~= nil end)
  enter 'typed value'
  chat.send 'editor'
  wait(function() return vim.api.nvim_win_get_config(0).relative ~= '' end)
  eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), { 'edit', 'me' })
  vim.fn.maparg('<C-s>', 'n', false, true).callback()
  wait(function()
    for _, entry in ipairs(fixture_log()) do
      if entry.id == 'dialog-editor' and entry.type == 'extension_ui_response' then return true end
    end
  end)
  local responses = {}
  for _, entry in ipairs(fixture_log()) do
    if entry.type == 'extension_ui_response' then responses[entry.id] = entry end
  end
  assert(responses['dialog-select'].cancelled)
  eq(responses['dialog-input'].value, 'typed value')
  eq(responses['dialog-editor'].value, 'edit\nme')
end)

test('Late permission responses never cross into a replacement Pi process', function()
  vim.env.NVIM_PI_FIXTURE = 'ui'
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  local choose
  vim.ui.select = function(_, _, callback) choose = callback end
  chat.send 'confirm'
  wait(function() return choose ~= nil end)
  chat.stop()
  chat.open()
  wait(function()
    local _, count = transcript():gsub('%[Connected%]', '')
    return count == 2
  end)
  choose 'Yes'
  vim.wait(50)
  assert(not logged 'extension_ui_response', 'Old permission response was written to a new process')
  chat.send 'set_editor_text'
  wait(function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n') == 'from extension' end)
end)

test('Different project directories keep independent Pi clients and conversations', function()
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  local first_win = vim.api.nvim_get_current_win()
  vim.cmd 'tabnew'
  local dir = tempdir()
  vim.cmd.cd(dir)
  chat.toggle()
  local second_buf = vim.api.nvim_get_current_buf()
  wait(function() return table.concat(vim.api.nvim_buf_get_lines(second_buf, 0, -1, false), '\n'):find('[Connected]', 1, true) end)
  local starts = vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log())
  eq(#starts, 2)
  eq(starts[1].cwd, root)
  eq(starts[2].cwd, dir)
  chat.stop()
  vim.api.nvim_set_current_win(first_win)
  chat.send 'first project still connected'
  wait(function() return transcript():find('first project still connected', 1, true) end)
end)

test('Pi session paths survive reconnects; PiNew deliberately starts fresh', function()
  local file = tempdir() .. '/pi-session.jsonl'
  vim.fn.writefile({}, file)
  vim.env.NVIM_PI_SESSION_FILE = file
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  chat.stop()
  chat.open()
  wait(function()
    return #vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log()) == 2
  end)
  local starts = vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log())
  assert(vim.list_contains(starts[2].argv, '--session'))
  eq(starts[2].argv[#starts[2].argv], file)
  wait(function()
    return #vim.tbl_filter(function(entry) return entry.type == 'get_state' end, fixture_log()) == 2
  end)
  -- A command can be logged before its response reaches Neovim.
  wait(function()
    local _, count = transcript():gsub('%[Connected%]', '')
    return count == 2
  end)
  chat.new_session()
  wait(function() return transcript():find('New session', 1, true) end)
  chat.stop()
  chat.open()
  wait(function()
    return #vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log()) == 3
  end)
  starts = vim.tbl_filter(function(entry) return entry.argv ~= nil end, fixture_log())
  assert(not vim.list_contains(starts[3].argv, '--session'))
end)

test('Pi model selection uses provider/model IDs and respects cancelled session switches', function()
  vim.env.NVIM_PI_FIXTURE = 'cancel'
  local chat = require 'config.opencode.chat'
  chat.toggle()
  connected()
  vim.ui.select = function(models, _, callback) callback(models[1]) end
  chat.select_model()
  wait(function() return logged 'set_model' ~= nil end)
  eq(logged('set_model').provider, 'fixture')
  eq(logged('set_model').modelId, 'model')
  chat.new_session()
  wait(function() return table.concat(notifications):find('cancelled by Pi', 1, true) end)
  assert(not transcript():find('New session', 1, true))
end)

test('Visual references include absolute spaced paths and unsaved selected content', function()
  local path = tempdir() .. '/a file.lua'
  vim.api.nvim_buf_set_name(0, path)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one', 'unsaved', 'three' })
  vim.fn.setpos("'<", { 0, 2, 1, 0 })
  vim.fn.setpos("'>", { 0, 3, 1, 0 })
  local util = require 'config.opencode.util'
  local reference = util.get_visual_reference()
  assert(reference:find(vim.json.encode(path), 1, true))
  assert(reference:find('unsaved\nthree', 1, true))
  assert(not util.file_line_reference(0, 1))
  assert(not util.file_line_reference(1, 99))
end)

local function git_fixture()
  local dir = tempdir()
  assert(vim.system({ 'git', 'init', '-q', dir }):wait().code == 0)
  vim.fn.writefile({ string.rep('a', 10000) }, dir .. '/staged.txt')
  assert(vim.system({ 'git', '-C', dir, 'add', 'staged.txt' }):wait().code == 0)
  vim.cmd.cd(dir)
  return dir
end

test('Commit generation retains bullets, uses stdin, pins cwd, and rejects duplicates', function()
  local dir = git_fixture()
  local registers = {}
  vim.fn.setreg = function(name, value) registers[name] = value end
  local commit = require 'config.opencode.commit'
  commit.generate()
  commit.generate()
  vim.cmd.cd(root)
  wait(function() return registers['"'] ~= nil end)
  eq(registers['"'], 'fix: preserve the full message\n\n- Keep both highlights\n- Handle errors')
  eq(registers['+'], registers['"'])
  local records = fixture_log()
  eq(records[1].cwd, dir)
  assert(records[2].stdin:find('diff truncated', 1, true))
  assert(#records[2].stdin < 6100)
  assert(table.concat(notifications):find('already in progress', 1, true))
end)

test('Commit spawn errors release the guard and clipboard failure keeps unnamed register', function()
  git_fixture()
  local commit = require 'config.opencode.commit'
  vim.system = function() error 'simulated spawn error' end
  commit.generate()
  assert(table.concat(notifications):find('simulated spawn error', 1, true))
  vim.system = original.system
  local message
  vim.fn.setreg = function(name, text)
    if name == '+' then error 'no clipboard' end
    message = text
  end
  commit.generate()
  wait(function() return message ~= nil end)
  assert(message:find('Keep both highlights', 1, true))
end)

test('Oversized UTF-8 diff lines truncate safely, and scoped breaking commit subjects are retained', function()
  local calls, registers = 0, {}
  vim.fn.setreg = function(name, value) registers[name] = value end
  vim.system = function(_, opts, callback)
    calls = calls + 1
    if calls == 1 then
      callback { code = 0, stdout = string.rep('✓', 3000) }
    else
      assert(#opts.stdin < 6100)
      assert(pcall(vim.json.encode, { prompt = opts.stdin }))
      callback { code = 0, stdout = 'fix(rpc)!: use native pipes\n\n- Keep context' }
    end
  end
  require('config.opencode.commit').generate()
  wait(function() return registers['"'] ~= nil end)
  eq(registers['"'], 'fix(rpc)!: use native pipes\n\n- Keep context')
end)

test('Empty staged diffs and failed or empty Pi replies never overwrite registers', function()
  local dir = tempdir()
  assert(vim.system({ 'git', 'init', '-q', dir }):wait().code == 0)
  vim.cmd.cd(dir)
  local writes = 0
  vim.fn.setreg = function() writes = writes + 1 end
  local commit = require 'config.opencode.commit'
  commit.generate()
  wait(function() return table.concat(notifications):find('No staged changes', 1, true) end)
  eq(writes, 0)
  git_fixture()
  for _, mode in ipairs { 'failure', 'empty' } do
    vim.env.NVIM_PI_FIXTURE = mode
    local before = #notifications
    commit.generate()
    wait(function() return #notifications > before + 1 end)
    eq(writes, 0)
  end
end)

dofile(root .. '/tests/plugins.lua')(test, eq, tempdir)
dofile(root .. '/tests/completion.lua')(test, eq, tempdir, wait)

if vim.env.PI_TEST_REAL == '1' then
  test('Installed Pi completes a real offline RPC handshake without credentials', function()
    local ready
    vim.g.pi_command = { 'pi' }
    local client = start {
      args = vim.list_extend(require('config.opencode.pi').args(), {
        '--mode',
        'rpc',
        '--offline',
        '--no-session',
        '--no-extensions',
        '--no-mcp',
        '--no-skills',
        '--no-context-files',
        '--no-prompt-templates',
        '--no-themes',
      }),
    }
    client:request({ type = 'get_state' }, function(data, err)
      assert(not err, err)
      ready = data
    end)
    wait(function() return ready ~= nil end)
    assert(type(ready.sessionId) == 'string')
    eq(ready.model.provider, 'openrouter')
    eq(ready.model.id, 'openrouter/free')
  end)
end

vim.notify = original.notify
for _, path in ipairs(temporary) do
  vim.fn.delete(path, 'rf')
end
print(('\n%d passed, %d failed'):format(passed, failed))
vim.cmd(failed > 0 and 'cquit 1' or 'qa!')
