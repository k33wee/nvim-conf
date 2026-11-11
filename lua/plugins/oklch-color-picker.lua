return {
  {
    'eero-lehtinen/oklch-color-picker.nvim',
    version = '*',
    -- Current releases require 0.12 APIs; avoid their broken error path on 0.11.
    cond = function() return vim.fn.has 'nvim-0.12' == 1 and type(jit) == 'table' end,
    event = 'VeryLazy',
    keys = {
      -- One handed keymap recommended, you will be using the mouse
      {
        '<leader>v',
        function() require('oklch-color-picker').pick_under_cursor() end,
        desc = 'Color pick under cursor',
      },
    },
    opts = {},
  },
}
