local media = require 'config.media'

return {
  {
    'nvim-neo-tree/neo-tree.nvim',
    version = '*',
    cmd = 'Neotree',
    dependencies = {
      'nvim-lua/plenary.nvim',
      'nvim-tree/nvim-web-devicons',
      'MunifTanjim/nui.nvim',
    },
    keys = {
      { '<leader>e', '<cmd>Neotree toggle<CR>', desc = 'Explorer (Neo-tree)' },
      { '\\', '<cmd>Neotree reveal<CR>', desc = 'NeoTree reveal', silent = true },
    },
    opts = {
      commands = {
        open_with_system_app = function(state) media.open_neotree_node(state) end,
        open_pdf = function(state)
          local node = state.tree and state.tree:get_node()
          if not node or node.type ~= 'file' then
            vim.notify('Select a file to open as PDF.', vim.log.levels.WARN)
            return
          end
          media.open_pdf(node:get_id())
        end,
        -- Enter on a PDF opens it in the terminal viewer instead of an empty buffer.
        -- (neo-tree does not let `commands` replace a built-in, hence the new name.)
        open_or_pdf = function(state)
          local node = state.tree and state.tree:get_node()
          if node and node.type == 'file' and node.name:match '%.pdf$' then
            media.open_pdf(node:get_id())
            return
          end
          require('neo-tree.sources.filesystem.commands').open(state)
        end,
      },
      window = {
        mappings = {
          ['<space>'] = 'none',
          ['O'] = 'open_with_system_app',
          ['P'] = 'open_pdf',
          ['<cr>'] = 'open_or_pdf',
        },
      },
      filesystem = {
        follow_current_file = { enabled = true },
        window = {
          mappings = {
            ['\\'] = 'close_window',
            ['O'] = 'open_with_system_app',
            ['P'] = 'open_pdf',
            ['<cr>'] = 'open_or_pdf',
          },
        },
      },
    },
    init = function()
      vim.api.nvim_create_user_command('OpenWithSystemApp', function(opts) media.open(opts.args ~= '' and opts.args or nil) end, {
        nargs = '?',
        complete = 'file',
        desc = 'Open a file with the system default application',
      })

      vim.keymap.set('n', '<leader>mo', media.open, { desc = '[M]edia [O]pen with system app' })

      vim.api.nvim_create_user_command('PdfOpen', function(opts) media.open_pdf(opts.args ~= '' and opts.args or nil) end, {
        nargs = '?',
        complete = 'file',
        desc = 'Open a PDF in the terminal viewer (kpdf in kitty; system app elsewhere)',
      })

      vim.api.nvim_create_autocmd('VimEnter', {
        desc = 'Open Neo-tree when opening a directory',
        group = vim.api.nvim_create_augroup('neotree-auto-open', { clear = true }),
        callback = function(data)
          local directory = vim.fn.isdirectory(data.file) == 1
          if not directory then return end
          local dir = vim.fn.fnamemodify(data.file, ':p')
          vim.cmd.cd(dir)
          vim.schedule(function() vim.cmd('Neotree current dir=' .. vim.fn.fnameescape(dir)) end)
        end,
      })
    end,
  },
}
