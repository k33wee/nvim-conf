return {
  {
    'OXY2DEV/markview.nvim',
    ft = { 'markdown', 'quarto', 'rmd' },
    -- A function: the presets are only requirable once the plugin is loaded.
    opts = function()
      return {
        -- `preview` is the in-buffer rendering (headings, lists, tables, links),
        -- not a separate window. With it disabled markview loads but draws nothing.
        preview = {
          enable = true,
        },
        -- Closest a terminal gets to a rendered README: centered H1 with icon,
        -- drawn horizontal rules, HTML tags replaced by their effect (the content
        -- of <div>/<details> stays, only the markup is hidden).
        markdown = {
          headings = require('markview.presets').headings.glow_center,
          horizontal_rules = require('markview.presets').horizontal_rules.solid,
        },
        html = {
          enable = true,
        },
        }
    end,
  },
  {
    'toppair/peek.nvim',
    build = function(plugin)
      if vim.fn.executable 'deno' ~= 1 then error 'peek.nvim requires Deno. Install it, then run :Lazy build peek.nvim' end
      local result = vim.system({ 'deno', 'task', 'build:fast' }, { cwd = plugin.dir, text = true, timeout = 120000 }):wait()
      if result.code ~= 0 then error(result.stderr or 'Failed to build peek.nvim') end
    end,
    cmd = { 'PeekOpen', 'PeekClose' },
    keys = {
      {
        '<leader>mp',
        function() vim.cmd.PeekOpen() end,
        desc = '[M]arkdown [P]review',
      },
      {
        '<leader>mP',
        function() vim.cmd.PeekClose() end,
        desc = '[M]arkdown preview close',
      },
    },
    config = function(plugin)
      local function ensure_peek_assets()
        if vim.fn.executable 'deno' == 1 and vim.uv.fs_stat(plugin.dir .. '/public/main.bundle.js') then return true end
        vim.notify('peek.nvim needs Deno and preview assets. Install Deno, then run :Lazy build peek.nvim.', vim.log.levels.ERROR)
        return false
      end

      local ok, peek = pcall(require, 'peek')
      if not ok then
        vim.schedule(function() vim.notify_once('peek.nvim is unavailable. Run :Lazy build peek.nvim after installing Deno.', vim.log.levels.WARN) end)
        return
      end

      peek.setup {
        auto_load = false,
        close_on_bdelete = true,
        syntax = true,
        theme = vim.o.background,
        update_on_change = true,
        app = 'browser',
        filetype = { 'markdown', 'quarto', 'rmd' },
      }

      vim.api.nvim_create_user_command('PeekOpen', function()
        if not ensure_peek_assets() then return end
        peek.open()
      end, { desc = 'Open Markdown preview' })
      vim.api.nvim_create_user_command('PeekClose', peek.close, { desc = 'Close Markdown preview' })
    end,
  },
}
