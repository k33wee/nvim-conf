return function(test, eq, tempdir, wait)
  local inline = require 'config.inline'
  inline.setup()
  local buffer -- the buffer every test runs in

  local function open(name)
    -- Every test gets a fresh module and Pi process: no reply of an earlier test can leak in.
    inline.cancel()
    if inline.peer_job() then vim.fn.jobstop(inline.peer_job()) end
    package.loaded['config.inline'] = nil
    inline = require 'config.inline'
    inline.setup()
    buffer = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(buffer)
    vim.api.nvim_buf_set_name(buffer, tempdir() .. '/' .. (name or 'file.lua'))
    vim.bo.filetype = 'lua'
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'local function multiply(a, b)', '  return a *', 'end' })
    vim.api.nvim_win_set_cursor(0, { 2, 11 })
  end
  local function context() return { lines_before = 'local function multiply(a, b)\n  return a *', lines_after = '\nend' } end
  local function complete(ctx)
    local result
    inline.complete(ctx or context(), function(text, err) result = text or err or false end)
    assert(vim.wait(5000, function() return result ~= nil end, 10), 'No completion reply')
    return result
  end
  local function fixture(mode)
    vim.env.NVIM_PI_FIXTURE = mode
    inline.cancel()
  end
  local function mode_is(expected) return vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[2] == expected end

  test('Pi argv is shell-free and configurable; RPC mode loads no tools, resources or session', function()
    vim.g.pi_command = { '/bin/a path', '--custom' }
    vim.g.pi_completion_model, vim.g.pi_completion_thinking = 'provider/model', 'high'
    local pi = require 'config.pi'
    eq(pi.args(), { '/bin/a path', '--custom', '--model', 'provider/model', '--thinking', 'high' })
    eq(pi.args { model = 'other/model', thinking = 'off' }, { '/bin/a path', '--custom', '--model', 'other/model', '--thinking', 'off' })
    for _, flag in ipairs { '--mode', 'rpc', '--no-session', '--no-tools', '--no-extensions', '--no-mcp', '--no-skills', '--no-context-files', '--no-themes' } do
      assert(vim.list_contains(pi.rpc_args 'system', flag), 'Missing flag: ' .. flag)
    end
    for _, command in ipairs { {}, { unexpected = 'pi' }, { 42 }, '' } do
      vim.g.pi_command = command
      assert(not pi.available())
    end
    vim.g.pi_command = 'pi'
    vim.g.pi_completion_model = 42
    assert(not pi.available())
  end)

  test('A completion arrives from the Pi fixture, stripped of fences and echoed context', function()
    open()
    eq(complete(), ' b')
    eq(complete { lines_before = 'x = 1\n  return ', lines_after = '' }, ' b')
    vim.env.NVIM_PI_FIXTURE = 'fenced'
    eq(complete(), ' b')
  end)

  test('Replies that echo the request or are empty never become a suggestion', function()
    open()
    eq(complete { lines_before = 'x = 1\n  return ', lines_after = '' }, ' b')
    assert(inline.clean('```lua\n b\n```', 'return ') == ' b')
    assert(inline.clean('rn b', 'return ') == 'b')
    assert(inline.clean('eturn b', 'return ') == 'b')
    assert(inline.clean('', 'x') == nil)
    assert(inline.clean('a\nb\nc', 'x') == 'a\nb\nc')
    assert(inline.clean('a\nb\nc\nd', 'x') == 'a\nb\nc')
    assert(#inline.clean(string.rep('a', 700), 'x') == 600)
  end)

  test('Text, cursor, window, buffer or mode changes discard an in-flight completion', function()
    open()
    local function stale(mutate)
      local result
      inline.complete(context(), function(text) result = text or false end)
      mutate()
      assert(vim.wait(5000, function() return result ~= nil end, 10))
      eq(result, false)
    end
    stale(function() vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'changed' }) end)
    open()
    stale(function() vim.api.nvim_win_set_cursor(0, { 1, 2 }) end)
    open()
    stale(function() vim.cmd 'split' end)
    vim.cmd 'only'
    open()
    stale(function() vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false)) end)
  end)

  test('Leaving insert mode cancels the request once and keeps the Pi process for the next one', function()
    open()
    eq(complete(), ' b')
    local job = inline.peer_job()
    assert(job and job > 0, 'No Pi process')
    local calls = 0
    inline.complete(context(), function() calls = calls + 1 end)
    vim.api.nvim_exec_autocmds('InsertLeave', { buffer = buffer })
    eq(calls, 1)
    eq(inline.peer_job(), job)
    eq(complete(), ' b')
    eq(inline.peer_job(), job)
  end)

  test('Private, scratch, binary and read-only buffers are refused without starting Pi', function()
    for _, name in ipairs { '.env', '.env.local', 'private.pem', 'private.KEY' } do
      open(name)
      assert(not inline.allowed_buffer())
      eq(complete(), false)
    end
    open()
    assert(inline.allowed_buffer())
    for _, opts in ipairs { { buftype = 'nofile' }, { binary = true }, { modifiable = false } } do
      for key, value in pairs(opts) do
        vim.bo[key] = value
      end
      eq(complete(), false)
      vim.bo.buftype, vim.bo.binary, vim.bo.modifiable = '', false, true
    end
  end)

  test('Tab inserts the whole ghost text; Alt-L only its first line', function()
    open()
    local tab = vim.fn.maparg('<Tab>', 'i', false, true).callback
    local line = vim.fn.maparg('<M-l>', 'i', false, true).callback
    vim.api.nvim_buf_call(buffer, function()
      inline.show_for_test ' b\n+ 1'
      assert(inline.visible())
      line()
      -- The cursor sits before `*`: the first line is inserted there.
      -- How much of the stream landed depends on timing: at least the first piece.
      assert(vim.startswith(vim.api.nvim_buf_get_lines(buffer, 1, 2, false)[1], '  return a  b'))
      assert(not inline.visible())
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { 'local function multiply(a, b)', '  return a *', 'end' })
      vim.api.nvim_win_set_cursor(0, { 2, 11 })
      inline.show_for_test ' b\n+ 1'
      tab()
      eq(vim.api.nvim_buf_get_lines(buffer, 1, 3, false), { '  return a  b', '  + 1*' })
      assert(not inline.visible())
    end)
  end)

  test('Context is the scope around the cursor, and a suggestion stops at its last line', function()
    open()
    vim.api.nvim_buf_set_lines(
      buffer,
      0,
      -1,
      false,
      { 'local M = {}', '', 'function M.a(x)', '  if x then', '    return x + 1', '  end', '  return 0', 'end', 'return M' }
    )
    vim.treesitter.start(buffer, 'lua')
    local function scope(kind, row)
      inline.configure { scope = kind }
      local first, last = inline.scope(buffer, row - 1)
      return first and { first + 1, last + 1 } or nil
    end
    eq(scope('block', 5), { 4, 6 })
    eq(scope('function', 5), { 3, 8 })
    eq(scope('file', 5), nil)
    eq(scope('function', 1), nil)
    eq(scope('block', 2), { 1, 10 }) -- outside any construct: the file
    assert(not pcall(inline.configure, { scope = 'nope' }))
    inline.configure { scope = 'block' }
    vim.api.nvim_win_set_cursor(0, { 5, 2 })
    local ctx = inline.context_for_test()
    eq(ctx.lines_after, '  end') -- up to and including the block's `end`
    eq(ctx.last_row, 5)
    eq(inline.bound('a\nb\nc', 5, 5), 'a') -- the last line inside the scope
    eq(inline.bound('a\nb', 6, 5), 'a\nb') -- a block ending on the cursor's line has full room
    eq(inline.bound('a\nb', 7, nil), 'a\nb')
    vim.api.nvim_win_set_cursor(0, { 5, 6 })
    ctx = inline.context_for_test()
    assert(vim.startswith(ctx.lines_before, '  if x then\n    re'), ctx.lines_before)
    assert(vim.endswith(ctx.lines_before, '  if x then\n    re'))
    inline.configure {}
  end)

  test('The reply is drawn while it streams; Tab accepts what is shown and stops the rest', function()
    open()
    vim.env.NVIM_PI_FIXTURE = 'stream'
    local final
    inline.complete(context(), function(text) final = text or false end, false, function(text)
      if text then inline.show_for_test(text) end
    end)
    assert(vim.wait(3000, function() return inline.visible() end, 10), 'Nothing was drawn while streaming')
    vim.api.nvim_buf_call(buffer, function()
      assert(inline.accept())
      -- How much of the stream landed depends on timing: at least the first piece.
      assert(vim.startswith(vim.api.nvim_buf_get_lines(buffer, 1, 2, false)[1], '  return a  b'))
    end)
    assert(vim.wait(3000, function() return final ~= nil end, 10))
    eq(final, false) -- cancelled by the accept: the rest of the stream is dropped
  end)

  test('Disabling stops requests; the model command checks Pi and keeps the process honest', function()
    open()
    inline.set_enabled(false)
    local requested = false
    local original = inline.request
    inline.request = function() requested = true end
    vim.api.nvim_exec_autocmds('CursorMovedI', { buffer = buffer })
    vim.wait(700)
    inline.request = original
    assert(not requested)
    inline.set_enabled(true)
    vim.cmd 'SelectInlineModel zai/glm-5.3-highspeed'
    eq(inline.model(), 'zai/glm-5.3-highspeed')
    vim.g.pi_command = '/does/not/exist'
    vim.cmd 'SelectInlineModel other/model'
    eq(inline.model(), 'zai/glm-5.3-highspeed')
  end)

  test('A reply that never comes times out, drops the process and recovers', function()
    open()
    inline.set_timeout(100)
    vim.env.NVIM_PI_FIXTURE = 'slow'
    eq(complete(), 'Pi timed out')
    vim.env.NVIM_PI_FIXTURE = 'completion'
    inline.set_timeout(8000)
    eq(complete(), ' b')
  end)
end
