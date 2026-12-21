local media = require 'config.media'

return {
  {
    '3rd/image.nvim',
    build = false,
    event = 'VeryLazy',
    config = function()
      if not media.has_imagemagick() then return end

      local backend = media.image_backend()
      if not backend then return end

      require('image').setup {
        backend = backend,
        processor = 'magick_cli',
        integrations = {
          -- Pictures inside Markdown come from config/markdown_images.lua
          -- (kitty graphics protocol, no decoder to run); image.nvim only
          -- opens image files.
          markdown = { enabled = false },
          html = { enabled = false },
          css = { enabled = false },
        },
        max_height_window_percentage = 50,
        window_overlap_clear_enabled = true,
        editor_only_render_when_focused = true,
        hijack_file_patterns = {
          '*.png',
          '*.jpg',
          '*.jpeg',
          '*.gif',
          '*.webp',
          '*.avif',
          '*.svg',
        },
      }
      -- An image opened as a file is drawn in the middle of the window.
      require('config.image_center').setup()
    end,
  },
}
