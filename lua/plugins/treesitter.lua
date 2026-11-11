return {
  {
    'nvim-treesitter/nvim-treesitter',
    build = ':TSUpdate',
    config = function()
      local parsers = { 'bash', 'c', 'diff', 'html', 'lua', 'luadoc', 'markdown', 'markdown_inline', 'query', 'vim', 'vimdoc' }
      local function attach(buf)
        if not vim.api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= '' then return end
        local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
        if vim.list_contains(parsers, lang) then pcall(vim.treesitter.start, buf, lang) end
      end
      vim.api.nvim_create_autocmd('FileType', {
        group = vim.api.nvim_create_augroup('kickstart-treesitter', { clear = true }),
        callback = function(event) attach(event.buf) end,
      })
      -- Parser names are not filetypes (bash -> sh, vimdoc -> help).
      require('nvim-treesitter').install(parsers):await(function()
        vim.schedule(function()
          for _, buf in ipairs(vim.api.nvim_list_bufs()) do
            attach(buf)
          end
        end)
      end)
    end,
  },
}
