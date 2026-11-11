return function(test, eq, tempdir, wait)
  local function with_backend(fn)
    local modules = { 'minuet', 'minuet.backends.common', 'minuet.utils', 'minuet.backends.pi', 'minuet.virtualtext', 'blink.cmp' }
    local saved = {}
    for _, name in ipairs(modules) do
      saved[name] = package.loaded[name]
      package.loaded[name] = nil
    end
    local events, notices = {}, {}
    local common = { current_jobs = {} }
    function common.register_job(job) table.insert(common.current_jobs, job) end
    function common.remove_job(job)
      for index, value in ipairs(common.current_jobs) do
        if value == job then
          table.remove(common.current_jobs, index)
          break
        end
      end
    end
    function common.terminate_all_jobs()
      for _, job in ipairs(common.current_jobs) do
        job:kill 'sigterm'
      end
      common.current_jobs = {}
    end
    local utils = {
      run_event = function(name) events[#events + 1] = name end,
      notify = function(message) notices[#notices + 1] = message end,
      get_or_eval_value = function(value) return type(value) == 'function' and value() or value end,
      find_longest_match = function(a, b)
        for len = math.min(#a, #b), 1, -1 do
          if a:sub(1, len) == b:sub(-len) then return a:sub(1, len) end
        end
        return ''
      end,
    }
    local minuet = {}
    function minuet.setup(opts)
      minuet.config = vim.tbl_deep_extend('force', {
        before_cursor_filter_length = 2,
        after_cursor_filter_length = 15,
      }, opts)
    end
    package.loaded.minuet = minuet
    package.loaded['minuet.backends.common'] = common
    package.loaded['minuet.utils'] = utils
    package.loaded['minuet.virtualtext'] = { action = {} }
    package.loaded['blink.cmp'] = {}
    minuet.setup(dofile('lua/plugins/ai.lua')[1].opts())
    local backend = require 'minuet.backends.pi'
    local ok, err = xpcall(function() fn(backend, minuet, common, events, notices) end, debug.traceback)
    backend.cancel()
    pcall(vim.api.nvim_del_augroup_by_name, 'pi-inline-completion')
    pcall(vim.api.nvim_del_augroup_by_name, 'minuet-private-buffers')
    for _, name in ipairs(modules) do
      package.loaded[name] = saved[name]
    end
    assert(ok, err)
  end

  local function mock_system()
    local requests = {}
    vim.system = function(args, opts, callback)
      local job = { pid = #requests + 1, killed = 0 }
      function job:kill(signal)
        eq(signal, 'sigterm')
        self.killed = self.killed + 1
      end
      requests[#requests + 1] = { args = args, opts = opts, callback = callback, job = job }
      return job
    end
    return requests
  end

  local function context() return { lines_before = 'local function multiply(a, b)\n  return a *', lines_after = '\nend', opts = {} } end

  test('Inline completion uses the small Pi profile without changing chat or commit defaults', function()
    with_backend(function(backend, minuet)
      eq(minuet.config.provider, 'pi')
      eq(minuet.config.provider_options.pi.model, 'zai/glm-5.3-flash')
      eq(minuet.config.provider_options.pi.thinking, 'low')
      eq(minuet.config.n_completions, 1)
      local pi = require 'config.opencode.pi'
      vim.g.pi_model, vim.g.pi_thinking = 'main/model', 'high'
      local args = pi.args(minuet.config.provider_options.pi)
      eq(args[#args - 2], 'zai/glm-5.3-flash')
      eq(args[#args], 'low')
      local main_args = pi.args()
      eq(main_args[#main_args - 2], 'main/model')
      eq(main_args[#main_args], 'high')
      assert(backend.is_available())
      vim.g.pi_completion_model, vim.g.pi_completion_thinking = 'custom/fast', 'off'
      eq(dofile('lua/plugins/ai.lua')[1].opts().provider_options.pi, { name = 'Pi', model = 'custom/fast', thinking = 'off' })
    end)
  end)

  test('Pi completion sends only bounded context over stdin, with no tools, resources, sessions or terminal', function()
    with_backend(function(backend, _, common, events)
      local calls = mock_system()
      vim.api.nvim_buf_set_name(0, tempdir() .. '/file.lua')
      vim.bo.filetype = 'lua'
      local result
      backend.complete(context(), function(items) result = items end)
      eq(#calls, 1)
      local request = calls[1]
      for _, flag in ipairs {
        '--print',
        '--no-session',
        '--no-tools',
        '--no-extensions',
        '--no-mcp',
        '--no-context-files',
        '--no-skills',
        '--no-prompt-templates',
        '--no-themes',
        '--offline',
        '--no-approve',
      } do
        assert(vim.list_contains(request.args, flag), 'Missing flag: ' .. flag)
      end
      local prompt = vim.json.decode(request.opts.stdin)
      eq(prompt.before, context().lines_before)
      eq(prompt.after, '\nend')
      eq(prompt.language, 'lua')
      eq(request.opts.timeout, 8000)
      assert(not table.concat(request.args):find(prompt.before, 1, true), 'Source text leaked into argv')
      request.callback { code = 0, stdout = ' b\n' }
      wait(function() return result ~= nil end)
      eq(result, { ' b' })
      eq(common.current_jobs, {})
      eq(events, { 'MinuetRequestStartedPre', 'MinuetRequestStarted', 'MinuetRequestFinished' })
    end)
  end)

  test('Pi completion strips fences and echoed context without destroying leading spaces/newlines', function()
    with_backend(function(backend)
      local calls = mock_system()
      for _, sample in ipairs {
        { '```lua\n b\n```\n', ' b' },
        { context().lines_before .. ' b\nend\n', ' b' },
        { '\n  nested()\n', '\n  nested()' },
        { ' ✓\n', ' ✓' },
      } do
        local result
        backend.complete(context(), function(items) result = items end)
        calls[#calls].callback { code = 0, stdout = sample[1] }
        wait(function() return result ~= nil end)
        eq(result, { sample[2] })
      end
    end)
  end)

  test('Superseded and cancelled Pi requests cannot deliver late suggestions or finish twice', function()
    with_backend(function(backend, _, common, events)
      local calls = mock_system()
      local results, callbacks = {}, 0
      local function receive(items)
        callbacks = callbacks + 1
        if items then results[#results + 1] = items end
      end
      backend.complete(context(), receive)
      backend.complete(context(), receive)
      eq(calls[1].job.killed, 1)
      eq(callbacks, 1)
      calls[1].callback { code = 0, stdout = 'stale\n' }
      calls[2].callback { code = 0, stdout = ' b\n' }
      wait(function() return callbacks == 2 end)
      eq(results, { { ' b' } })
      eq(common.current_jobs, {})
      eq(#vim.tbl_filter(function(name) return name == 'MinuetRequestFinished' end, events), 2)
      backend.cancel()
      eq(callbacks, 2)
    end)
  end)

  test('Changed text, cursor, window, buffer or model invalidate an in-flight completion', function()
    with_backend(function(backend, minuet)
      local calls = mock_system()
      local function stale(mutate)
        local callbacks, result = 0, nil
        backend.complete(context(), function(items)
          callbacks, result = callbacks + 1, items
        end)
        mutate()
        calls[#calls].callback { code = 0, stdout = 'stale\n' }
        wait(function() return callbacks == 1 end)
        eq(result, nil)
      end
      stale(function() vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'changed' }) end)
      stale(function() vim.api.nvim_win_set_cursor(0, { 1, 2 }) end)
      stale(function() vim.cmd 'split' end)
      stale(function() minuet.config.provider_options.pi.model = 'other/model' end)
      stale(function() minuet.config = vim.tbl_deep_extend('force', {}, minuet.config, { provider = 'other' }) end)
      minuet.config.provider = 'pi'
      stale(function() vim.api.nvim_set_current_buf(vim.api.nvim_create_buf(true, false)) end)
    end)
  end)

  test('Insert/buffer lifecycle cancels only the relevant Pi request', function()
    with_backend(function(backend, _, common)
      local calls = mock_system()
      backend.setup()
      backend.setup()
      eq(#vim.api.nvim_get_autocmds { group = 'pi-inline-completion' }, 8)
      local callbacks = 0
      backend.complete(context(), function() callbacks = callbacks + 1 end)
      local unrelated = vim.api.nvim_create_buf(true, false)
      vim.api.nvim_exec_autocmds('BufUnload', { buffer = unrelated })
      eq(callbacks, 0)
      vim.api.nvim_exec_autocmds('InsertLeave', { buffer = 0 })
      eq(callbacks, 1)
      eq(calls[1].job.killed, 1)
      eq(common.current_jobs, {})
      calls[1].callback { code = 143 }
      vim.wait(20)
      eq(callbacks, 1)
    end)
  end)

  test('Cancelling from a Minuet pre-request hook never starts a stray process', function()
    with_backend(function(backend, _, common)
      local calls = mock_system()
      local utils = require 'minuet.utils'
      local run_event = utils.run_event
      utils.run_event = function(name, data)
        run_event(name, data)
        if name == 'MinuetRequestStartedPre' then backend.cancel() end
      end
      local callbacks = 0
      backend.complete(context(), function() callbacks = callbacks + 1 end)
      eq(callbacks, 1)
      eq(#calls, 0)
      eq(common.current_jobs, {})
    end)
  end)

  test('Pi refuses automatic AND manual completion in secret, scratch, binary and read-only buffers', function()
    with_backend(function(backend)
      local calls = mock_system()
      local dir = tempdir()
      for _, name in ipairs { '.env', '.env.local', 'private.pem', 'private.KEY' } do
        vim.api.nvim_buf_set_name(0, dir .. '/' .. name)
        assert(not backend.allowed_buffer())
        backend.complete(context(), function(items) eq(items, nil) end)
      end
      vim.api.nvim_buf_set_name(0, dir .. '/normal.lua')
      assert(backend.allowed_buffer())
      for _, opts in ipairs { { buftype = 'nofile' }, { binary = true }, { modifiable = false } } do
        for key, value in pairs(opts) do
          vim.bo[key] = value
        end
        backend.complete(context(), function(items) eq(items, nil) end)
        vim.bo.buftype, vim.bo.binary, vim.bo.modifiable = '', false, true
      end
      eq(#calls, 0)
    end)
  end)

  test('Pi completion recovers from spawn errors, provider failures, empty and oversized replies', function()
    with_backend(function(backend, _, common, events, notices)
      local callbacks = 0
      vim.system = function() error 'simulated spawn error' end
      backend.complete(context(), function(items)
        callbacks = callbacks + 1
        eq(items, nil)
      end)
      eq(callbacks, 1)
      assert(notices[1]:find('spawn error', 1, true))
      local calls = mock_system()
      backend.complete(context(), function(items)
        callbacks = callbacks + 1
        eq(items, nil)
      end)
      calls[1].callback { code = 124, stderr = 'private diagnostic must not be echoed' }
      wait(function() return callbacks == 2 end)
      assert(not table.concat(notices):find('private diagnostic', 1, true))
      for _, output in ipairs { '\n', string.rep('x', 8193) } do
        backend.complete(context(), function(items)
          callbacks = callbacks + 1
          eq(items, {})
        end)
        calls[#calls].callback { code = 0, stdout = output }
        wait(function() return next(common.current_jobs) == nil end)
      end
      eq(callbacks, 4)
      eq(#vim.tbl_filter(function(name) return name == 'MinuetRequestFinished' end, events), 4)
    end)
  end)

  test('Pi completion setup enables the first normal buffer but respects opt-out; Tab/snippets still work', function()
    with_backend(function(_, minuet)
      local visible, accepted, snippet, forwarded = false, 0, false, 0
      package.loaded['minuet.virtualtext'].action = {
        is_visible = function() return visible end,
        accept = function() accepted = accepted + 1 end,
      }
      package.loaded['blink.cmp'] = {
        snippet_active = function() return snippet end,
        snippet_forward = function() forwarded = forwarded + 1 end,
      }
      vim.b.minuet_virtual_text_auto_trigger = nil
      local spec = dofile('lua/plugins/ai.lua')[1]
      spec.config(nil, spec.opts())
      eq(vim.b.minuet_virtual_text_auto_trigger, true)
      vim.b.minuet_virtual_text_auto_trigger = false
      vim.api.nvim_exec_autocmds('BufEnter', { buffer = 0 })
      eq(vim.b.minuet_virtual_text_auto_trigger, false)
      minuet.config.virtualtext.auto_trigger_ft = {}
      vim.b.minuet_virtual_text_auto_trigger = nil
      vim.api.nvim_exec_autocmds('BufEnter', { buffer = 0 })
      eq(vim.b.minuet_virtual_text_auto_trigger, nil)
      local tab = vim.fn.maparg('<Tab>', 'i', false, true).callback
      eq(tab(), '<Tab>')
      visible = true
      eq(tab(), '')
      eq(accepted, 1)
      visible, snippet = false, true
      eq(tab(), '')
      eq(forwarded, 1)
      vim.api.nvim_buf_set_name(0, tempdir() .. '/.env')
      vim.b.minuet_virtual_text_auto_trigger = true
      vim.api.nvim_exec_autocmds('BufFilePost', { buffer = 0 })
      eq(vim.b.minuet_virtual_text_auto_trigger, false)
      assert(not minuet.config.enable_predicates[1]())
    end)
  end)

  test('Inline model selection supports Pi profiles/custom IDs and cancels the old request', function()
    with_backend(function(backend, minuet)
      local calls = mock_system()
      local spec = dofile('lua/plugins/ai.lua')[1]
      spec.config(nil, spec.opts())
      local callbacks = 0
      backend.complete(context(), function() callbacks = callbacks + 1 end)
      vim.cmd 'SelectInlineModel zai/glm-5.3-highspeed'
      eq(minuet.config.provider_options.pi.model, 'zai/glm-5.3-highspeed')
      eq(callbacks, 1)
      eq(calls[1].job.killed, 1)
      vim.ui.select = function(models, _, callback)
        eq(models, { 'zai/glm-5.3-flash', 'zai/glm-5.3-highspeed' })
        callback(nil)
      end
      vim.cmd 'SelectInlineModel'
      eq(minuet.config.provider_options.pi.model, 'zai/glm-5.3-highspeed')
      vim.cmd 'SelectInlineModel custom/small'
      eq(minuet.config.provider_options.pi.model, 'custom/small')
    end)
  end)

  test('Real subprocess completion uses the Pi fixture and releases timed-out children', function()
    with_backend(function(backend, minuet, common)
      vim.env.NVIM_PI_FIXTURE = 'completion'
      local result
      backend.complete(context(), function(items) result = items end)
      wait(function() return result ~= nil end)
      eq(result, { ' b' })
      eq(common.current_jobs, {})
      vim.env.NVIM_PI_FIXTURE = 'slow_completion'
      minuet.config.request_timeout = 0.1
      local finished = false
      backend.complete(context(), function(items)
        eq(items, nil)
        finished = true
      end)
      wait(function() return finished end)
      eq(common.current_jobs, {})
    end)
  end)

  if vim.env.PI_TEST_COMPLETION == '1' then
    test('Configured GLM Flash produces a real synthetic completion through Pi', function()
      with_backend(function(backend, minuet)
        vim.g.pi_command = { 'pi' }
        local started = vim.uv.hrtime()
        local finished, result = false, nil
        backend.complete(context(), function(items)
          finished, result = true, items
        end)
        assert(vim.wait((minuet.config.request_timeout + 1) * 1000, function() return finished end, 20), 'Live completion timed out')
        assert(result and #result == 1, 'Pi returned no completion')
        eq(vim.trim(result[1]), 'b')
        print(('GLM Flash completion: %.0f ms'):format((vim.uv.hrtime() - started) / 1e6))
      end)
    end)
  end
end
