return {
  {
    -- Main LSP Configuration
    'neovim/nvim-lspconfig',
    dependencies = {
      -- Automatically install LSPs and related tools to stdpath for Neovim
      -- Mason must be loaded before its dependents so we need to set it up here.
      -- NOTE: `opts = {}` is the same as calling `require('mason').setup({})`
      { 'mason-org/mason.nvim', opts = {} },
      'WhoIsSethDaniel/mason-tool-installer.nvim',

      -- Useful status updates for LSP.
      { 'j-hui/fidget.nvim', opts = {} },

      -- Allows extra capabilities provided by blink.cmp
      'saghen/blink.cmp',
    },
    config = function()
      vim.lsp.log.set_level 'error'
      local highlight_group = vim.api.nvim_create_augroup('kickstart-lsp-highlight', { clear = true })
      vim.api.nvim_create_autocmd('LspDetach', {
        group = vim.api.nvim_create_augroup('kickstart-lsp-detach', { clear = true }),
        callback = function(event)
          for _, remaining in ipairs(vim.lsp.get_clients { bufnr = event.buf }) do
            if remaining.id ~= event.data.client_id and remaining:supports_method('textDocument/documentHighlight', event.buf) then return end
          end
          vim.api.nvim_buf_call(event.buf, vim.lsp.buf.clear_references)
          vim.api.nvim_clear_autocmds { group = highlight_group, buffer = event.buf }
        end,
      })
      vim.api.nvim_create_autocmd('LspAttach', {
        group = vim.api.nvim_create_augroup('kickstart-lsp-attach', { clear = true }),
        callback = function(event)
          local map = function(keys, func, desc, mode)
            mode = mode or 'n'
            vim.keymap.set(mode, keys, func, { buffer = event.buf, desc = 'LSP: ' .. desc })
          end

          map('grn', vim.lsp.buf.rename, '[R]e[n]ame')
          map('gra', vim.lsp.buf.code_action, '[G]oto Code [A]ction', { 'n', 'x' })
          map('grD', vim.lsp.buf.declaration, '[G]oto [D]eclaration')

          local client = vim.lsp.get_client_by_id(event.data.client_id)
          if
            client
            and client:supports_method('textDocument/documentHighlight', event.buf)
            and #vim.api.nvim_get_autocmds { group = highlight_group, buffer = event.buf } == 0
          then
            vim.api.nvim_create_autocmd({ 'CursorHold', 'CursorHoldI' }, {
              buffer = event.buf,
              group = highlight_group,
              callback = vim.lsp.buf.document_highlight,
            })
            vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
              buffer = event.buf,
              group = highlight_group,
              callback = vim.lsp.buf.clear_references,
            })
          end

          if client and client:supports_method('textDocument/inlayHint', event.buf) then
            map(
              '<leader>th',
              function() vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled { bufnr = event.buf }, { bufnr = event.buf }) end,
              '[T]oggle Inlay [H]ints'
            )
          end
        end,
      })

      local capabilities = require('blink.cmp').get_lsp_capabilities()

      -- nvim-ufo: advertise foldingRange support to LSP servers
      capabilities.textDocument.foldingRange = {
        dynamicRegistration = false,
        lineFoldingOnly = true,
      }

      local servers = {
        basedpyright = {}, -- Better than pyright for uv projects
        ruff = {}, -- Ruff as LSP (linting + quick fixes)
        rust_analyzer = {},
        ts_ls = {},
      }

      local ensure_installed = {
        'lua-language-server',
        'stylua',
        'basedpyright',
        'ruff',
        'rust-analyzer',
        'typescript-language-server',
        'prettier',
        'markdownlint-cli2',
        'yamlfmt',
        'yaml-language-server',
        'vue-language-server',
        'astro-language-server',
        'buf',
        'docker-language-server',
        'docker-compose-language-service',
        'protols',
        'postgres-language-server',
        'protolint',
        'sql-formatter',
        'uv',
      }

      require('mason-tool-installer').setup { ensure_installed = ensure_installed }

      for name, server in pairs(servers) do
        server.capabilities = vim.tbl_deep_extend('force', {}, capabilities, server.capabilities or {})
        vim.lsp.config(name, server)
        vim.lsp.enable(name)
      end

      vim.lsp.config('lua_ls', {
        capabilities = capabilities,
        on_init = function(client)
          if client.workspace_folders then
            local path = client.workspace_folders[1].name
            if path ~= vim.fn.stdpath 'config' and (vim.uv.fs_stat(path .. '/.luarc.json') or vim.uv.fs_stat(path .. '/.luarc.jsonc')) then return end
          end

          client.config.settings.Lua = vim.tbl_deep_extend('force', client.config.settings.Lua, {
            runtime = {
              version = 'LuaJIT',
              path = { 'lua/?.lua', 'lua/?/init.lua' },
            },
            workspace = {
              checkThirdParty = false,
              library = vim.api.nvim_get_runtime_file('', true),
            },
          })
        end,
        settings = {
          Lua = {},
        },
      })
      vim.lsp.enable 'lua_ls'
    end,
  },
}
