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
}
