return function(test, eq, tempdir)
  local function patch(object, replacements, fn)
    local saved = {}
    for key, value in pairs(replacements) do
      saved[key] = object[key]
      object[key] = value
    end
    local ok, err = xpcall(fn, debug.traceback)
    for key in pairs(replacements) do
      object[key] = saved[key]
    end
    assert(ok, err)
  end

  test('Formatters resolve nested ESLint configs without globals; imports run before Ruff', function()
    patch(package.loaded, { conform = { get_formatter_info = function() return { available = true } end } }, function()
      local spec = dofile 'lua/plugins/formatting.lua'
      local opts = spec[1].opts
      local dir = tempdir()
      vim.fn.mkdir(dir .. '/src', 'p')
      vim.fn.writefile({ 'module.exports = {}' }, dir .. '/eslint.config.cjs')
      vim.api.nvim_buf_set_name(0, dir .. '/src/file.ts')
      eq(opts.formatters_by_ft.typescript(0), { 'eslint_d' })
      vim.fn.delete(dir .. '/eslint.config.cjs')
      eq(opts.formatters_by_ft.typescript(0), { 'prettier' })
      eq(opts.formatters_by_ft.python(0), { 'ruff_organize_imports', 'ruff_format' })
      eq(_G.get_js_formatter, nil)
      vim.bo.filetype = 'c'
      eq(opts.format_on_save(0), nil)
      vim.bo.filetype = 'lua'
      assert(opts.format_on_save(0))
      vim.bo.buftype = 'nofile'
      eq(opts.format_on_save(0), nil)
    end)
  end)

  test('Tree-sitter maps sh/help to parser names, tolerates missing parsers, and avoids duplicate autocmds', function()
    local started = {}
    -- nvim-treesitter's plugin/filetypes.lua registers this before config.
    vim.treesitter.language.register('bash', 'sh')
    patch(
      package.loaded,
      { ['nvim-treesitter'] = {
        install = function()
          return { await = function(_, callback) callback() end }
        end,
      } },
      function()
        patch(vim.treesitter, { start = function(buf, lang) started[vim.bo[buf].filetype] = lang end }, function()
          local spec = dofile 'lua/plugins/treesitter.lua'
          spec[1].config()
          spec[1].config()
          eq(#vim.api.nvim_get_autocmds { group = 'kickstart-treesitter' }, 1)
          vim.bo.buftype = ''
          vim.bo.filetype = 'sh'
          vim.bo.filetype = 'help'
          eq(started.sh, 'bash')
          eq(started.help, 'vimdoc')
          vim.wait(20)
        end)
        patch(vim.treesitter, { start = function() error 'parser not installed yet' end }, function() vim.bo.filetype = 'lua' end)
      end
    )
    vim.api.nvim_del_augroup_by_name 'kickstart-treesitter'
  end)

  test('LSP highlights survive multiple clients/buffers; inlay hints are buffer-scoped', function()
    local clients, configured, hints, cleared = {}, {}, nil, nil
    local client = function(id)
      return { id = id, supports_method = function() return true end }
    end
    local first, second = client(1), client(2)
    patch(package.loaded, {
      ['blink.cmp'] = { get_lsp_capabilities = function() return { textDocument = { completion = {} } } end },
      ['mason-tool-installer'] = { setup = function() end },
    }, function()
      patch(vim.lsp, {
        config = function(name, opts) configured[name] = opts end,
        enable = function() end,
        get_client_by_id = function(id) return id == 1 and first or second end,
        get_clients = function(opts) return clients[opts.bufnr] or {} end,
      }, function()
        patch(vim.lsp.buf, { clear_references = function() cleared = vim.api.nvim_get_current_buf() end }, function()
          patch(vim.lsp.inlay_hint, {
            is_enabled = function() return false end,
            enable = function(enabled, opts) hints = { enabled, opts } end,
          }, function()
            dofile('lua/plugins/lsp.lua')[1].config()
            local a, b = vim.api.nvim_create_buf(true, false), vim.api.nvim_create_buf(true, false)
            clients[a], clients[b] = { first, second }, { first }
            local function event(kind, buf, id) vim.api.nvim_exec_autocmds(kind, { buffer = buf, data = { client_id = id } }) end
            event('LspAttach', a, 1)
            event('LspAttach', a, 2)
            event('LspAttach', b, 1)
            local function count(buf) return #vim.api.nvim_get_autocmds { group = 'kickstart-lsp-highlight', buffer = buf } end
            eq(count(a), 4)
            eq(count(b), 4)
            vim.api.nvim_buf_call(a, function() vim.fn.maparg('<leader>th', 'n', false, true).callback() end)
            eq(hints, { true, { bufnr = a } })
            event('LspDetach', a, 1)
            eq(count(a), 4)
            clients[a] = { second }
            event('LspDetach', a, 2)
            eq(count(a), 0)
            eq(count(b), 4)
            eq(cleared, a)
            event('LspDetach', b, 1)
            eq(count(b), 0)
            assert(configured.lua_ls.capabilities.textDocument.completion)
            assert(configured.lua_ls.capabilities.textDocument.foldingRange.lineFoldingOnly)
          end)
        end)
      end)
    end)
    for _, group in ipairs { 'kickstart-lsp-attach', 'kickstart-lsp-detach', 'kickstart-lsp-highlight' } do
      vim.api.nvim_del_augroup_by_name(group)
    end
  end)

  test('System media opening preserves literal filenames and never waits on or kills GUI apps', function()
    local target
    patch(vim.ui, {
      open = function(path)
        target = path
        return { wait = function() error 'Must not wait on the GUI process' end }
      end,
    }, function()
      local path = tempdir() .. '/% # $HOME.png'
      require('config.media').open(path)
      eq(vim.uri_to_fname(target), path)
    end)
    patch(vim.ui, { open = function() error 'no opener' end }, function() require('config.media').open '/tmp/a.png' end)
  end)

  test('Managed shells close/shutdown through ToggleTerm and never kill unmanaged terminals', function()
    package.loaded['config.terminals'] = nil
    local terms = {}
    local Terminal = {}
    function Terminal:new()
      local term = { closed = 0, killed = 0 }
      function term:toggle()
        if not self.bufnr then
          self.bufnr = vim.api.nvim_create_buf(false, true)
          vim.bo[self.bufnr].filetype = 'toggleterm'
        end
        vim.cmd 'split'
        vim.api.nvim_win_set_buf(0, self.bufnr)
        self.window = vim.api.nvim_get_current_win()
      end
      function term:close()
        self.closed = self.closed + 1
        vim.api.nvim_win_close(self.window, true)
      end
      function term:shutdown()
        self.killed = self.killed + 1
        vim.api.nvim_buf_delete(self.bufnr, { force = true })
      end
      terms[#terms + 1] = term
      return term
    end
    patch(package.loaded, { ['toggleterm.terminal'] = { Terminal = Terminal } }, function()
      require('config.terminals').setup()
      local unmanaged = vim.api.nvim_get_current_buf()
      vim.bo[unmanaged].filetype = 'toggleterm'
      local function key(lhs) vim.fn.maparg(lhs, 'n', false, true).callback() end
      key '<leader>tn'
      key '<leader>tn'
      key '<leader>tt'
      eq({ terms[1].closed, terms[2].closed }, { 1, 1 })
      key '<leader>tt'
      key '<leader>tk'
      eq(terms[2].killed, 1)
      key '<leader>tK'
      eq(terms[1].killed, 1)
      assert(vim.api.nvim_buf_is_valid(unmanaged))
    end)
  end)

  test('Ollama stop only targets a process owned by this Neovim instance', function()
    local started, stopped, callbacks = 0, {}, {}
    patch(package.loaded, { ollama = { setup = function() end } }, function()
      patch(vim.fn, {
        jobstart = function(_, opts)
          started = started + 1
          callbacks[started] = opts
          return 100 + started
        end,
        jobstop = function(id) stopped[#stopped + 1] = id end,
      }, function()
        require('config.ollama').setup { serve = { command = 'ollama', args = { 'serve' } } }
        local ollama = require 'ollama'
        ollama.stop_serve()
        eq(stopped, {})
        ollama.run_serve()
        ollama.run_serve()
        eq(started, 1)
        ollama.stop_serve()
        eq(stopped, { 101 })
        ollama.run_serve()
        callbacks[1].on_exit(101, 1)
        ollama.stop_serve()
        eq(stopped, { 101, 102 })
      end)
    end)
    vim.api.nvim_del_augroup_by_name 'ollama-shutdown'
  end)

  test('AI auth honors Pi config directory, environment precedence, and never executes key commands', function()
    local dir = tempdir()
    patch(vim.env, { PI_CODING_AGENT_DIR = dir, OPENROUTER_API_KEY = '', NVIM_FAKE_AUTH_KEY = 'test-env-key' }, function()
      local spec = dofile 'lua/plugins/ai.lua'
      local key = spec[1].opts().provider_options.openai_compatible.api_key
      eq(key(), nil)
      vim.fn.writefile({ '{bad json' }, dir .. '/auth.json')
      eq(key(), nil)
      vim.fn.writefile({ vim.json.encode { openrouter = { type = 'api_key', key = 'test-key' } } }, dir .. '/auth.json')
      eq(key(), 'test-key')
      vim.env.OPENROUTER_API_KEY = 'test-override'
      eq(key(), 'test-override')
      vim.env.OPENROUTER_API_KEY = ''
      vim.fn.writefile({ vim.json.encode { openrouter = { key = 'NVIM_FAKE_AUTH_KEY' } } }, dir .. '/auth.json')
      eq(key(), 'test-env-key')
      vim.fn.writefile({ vim.json.encode { openrouter = { key = '!touch /tmp/do-not-execute' } } }, dir .. '/auth.json')
      eq(key(), nil)
    end)
  end)

  test('AI automatic ghost text stays off in secret files and scratch prompt buffers', function()
    local spec = dofile 'lua/plugins/ai.lua'
    patch(package.loaded, {
      minuet = { setup = function() end },
      ['minuet.virtualtext'] = { action = {} },
      ['blink.cmp'] = {},
    }, function()
      spec[1].config(nil, spec[1].opts())
      vim.api.nvim_buf_set_name(0, tempdir() .. '/.env.local')
      vim.b.minuet_virtual_text_auto_trigger = true
      vim.api.nvim_exec_autocmds('BufEnter', { buffer = 0 })
      eq(vim.b.minuet_virtual_text_auto_trigger, false)
      vim.bo.buftype = 'nofile'
      vim.b.minuet_virtual_text_auto_trigger = true
      vim.api.nvim_exec_autocmds('FileType', { buffer = 0 })
      eq(vim.b.minuet_virtual_text_auto_trigger, false)
    end)
    vim.api.nvim_del_augroup_by_name 'minuet-private-buffers'
  end)

  test('Debugger does not try to install Delve without Go, but retains Go setup when available', function()
    local options, go_setup
    local dap = { listeners = { after = { event_initialized = {} }, before = { event_terminated = {}, event_exited = {} } } }
    patch(package.loaded, {
      dap = dap,
      dapui = { setup = function() end, open = function() end, close = function() end },
      ['mason-nvim-dap'] = { setup = function(opts) options = opts end },
      ['dap-go'] = { setup = function() go_setup = true end },
    }, function()
      for _, available in ipairs { 0, 1 } do
        patch(vim.fn, { executable = function() return available end }, function()
          dofile('lua/plugins/debug.lua').config()
          eq(options.automatic_installation, available == 1)
          eq(options.ensure_installed, available == 1 and { 'delve' } or {})
          assert(go_setup)
        end)
      end
    end)
  end)

  test('Markdown build errors propagate; opening missing assets never starts a blocking build', function()
    local spec = dofile 'lua/plugins/markdown.lua'
    local plugin = { dir = tempdir() }
    patch(vim.fn, { executable = function() return 1 end }, function()
      patch(vim, {
        system = function(_, opts)
          eq(opts.cwd, plugin.dir)
          return { wait = function() return { code = 1, stderr = 'build failed' } end }
        end,
      }, function() assert(not pcall(spec[2].build, plugin)) end)
    end)
    patch(package.loaded, { peek = { setup = function() end, open = function() error 'missing assets must not open' end, close = function() end } }, function()
      patch(vim, { system = function() error 'opening must not build' end }, function()
        spec[2].config(plugin)
        vim.cmd 'PeekOpen'
      end)
    end)
  end)

  test('Graphical color picker is gated on the Neovim APIs it actually requires', function()
    local spec = dofile('lua/plugins/oklch-color-picker.lua')[1]
    for _, available in ipairs { 0, 1 } do
      patch(vim.fn, {
        has = function(feature)
          eq(feature, 'nvim-0.12')
          return available
        end,
      }, function() eq(spec.cond(), available == 1 and type(jit) == 'table') end)
    end
  end)

  test('Fold virtual text handles narrow windows and skips scratch buffers', function()
    local opts = dofile('lua/plugins/ufo.lua')[1].opts
    eq(opts.provider_selector(0, 'markdown', 'nofile'), '')
    eq(opts.provider_selector(0, 'lua', ''), { 'lsp', 'indent' })
    for width = 0, 20 do
      local result = opts.fold_virt_text_handler({ { 'long content', 'Normal' } }, 1, 10, width, function(text, max)
        assert(max >= 0)
        return text:sub(1, max)
      end)
      local text = ''
      for _, part in ipairs(result) do
        text = text .. part[1]
      end
      assert(vim.fn.strdisplaywidth(text) <= width)
    end
  end)

  test('Git undo-stage shortcut calls undo instead of staging the hunk again', function()
    local noop = function() end
    local actions = setmetatable({ undo_stage_hunk = noop }, {
      __index = function()
        return function() end
      end,
    })
    patch(package.loaded, { gitsigns = actions }, function()
      dofile('lua/plugins/git.lua')[1].opts.on_attach(vim.api.nvim_get_current_buf())
      eq(vim.fn.maparg('<leader>hu', 'n', false, true).callback, noop)
    end)
  end)

  test('Telescope preserves and clears the previous prompt without changing word-search/resume behavior', function()
    local captured
    local builtin = setmetatable({}, {
      __index = function()
        return function(opts) captured = opts end
      end,
    })
    patch(package.loaded, {
      telescope = { setup = function() end, load_extension = function() end },
      ['telescope.themes'] = { get_dropdown = function(opts) return opts or {} end },
      ['telescope.builtin'] = builtin,
    }, function()
      dofile('lua/plugins/telescope.lua')[1].config()
      local function key(lhs) vim.fn.maparg(lhs, 'n', false, true).callback() end
      key '<leader>sg'
      captured.on_input_filter_cb 'needle'
      key '<leader>sf'
      eq(captured.default_text, 'needle')
      captured.on_input_filter_cb ''
      key '<leader>sh'
      eq(captured.default_text, '')
      key '<leader>sw'
      eq(captured, nil)
      key '<leader>sr'
      eq(captured, nil)
    end)
    vim.api.nvim_del_augroup_by_name 'telescope-lsp-attach'
  end)
end
