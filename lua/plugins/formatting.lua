local function js_formatter(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  local has_eslint = vim.fs.find({
    '.eslintrc',
    '.eslintrc.js',
    '.eslintrc.cjs',
    '.eslintrc.json',
    '.eslintrc.yaml',
    '.eslintrc.yml',
    'eslint.config.js',
    'eslint.config.mjs',
    'eslint.config.cjs',
    'eslint.config.ts',
    'eslint.config.mts',
    'eslint.config.cts',
  }, { upward = true, path = name ~= '' and vim.fs.dirname(name) or vim.fn.getcwd() })[1] ~= nil
  if has_eslint and require('conform').get_formatter_info('eslint_d', bufnr).available then return { 'eslint_d' } end
  return { 'prettier' }
end

return {
  {
    'stevearc/conform.nvim',
    event = { 'BufWritePre' },
    cmd = { 'ConformInfo' },
    keys = {
      {
        '<leader>f',
        function() require('conform').format { async = true, lsp_format = 'fallback' } end,
        mode = '',
        desc = '[F]ormat buffer',
      },
    },
    opts = {
      notify_on_error = true,
      format_on_save = function(bufnr)
        if vim.bo[bufnr].buftype ~= '' then return nil end
        if vim.bo[bufnr].filetype == 'c' or vim.bo[bufnr].filetype == 'cpp' then return nil end
        return { timeout_ms = 500, lsp_format = 'fallback' }
      end,
      formatters_by_ft = {
        lua = { 'stylua' },
        python = function(bufnr)
          local conform = require 'conform'
          if conform.get_formatter_info('ruff_format', bufnr).available then
            return { 'ruff_organize_imports', 'ruff_format' }
          elseif conform.get_formatter_info('black', bufnr).available then
            return { 'isort', 'black' }
          end
          return { 'isort' }
        end,
        rust = { 'rustfmt' },
        markdown = { 'prettier' },
        json = { 'prettier' },
        jsonc = { 'prettier' },
        javascript = js_formatter,
        typescript = js_formatter,
        javascriptreact = js_formatter,
        typescriptreact = js_formatter,
        vue = js_formatter,
      },
    },
  },
}
