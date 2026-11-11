local M = {}

function M.setup(opts)
  local ollama = require 'ollama'
  local job
  -- The upstream stop command uses pkill, which can stop an unrelated server.
  -- Track only the process started by this Neovim instance instead.
  ollama.run_serve = function()
    if job then
      vim.notify('This Neovim instance already started Ollama', vim.log.levels.INFO)
      return
    end
    local args = { opts.serve.command }
    vim.list_extend(args, opts.serve.args or {})
    local stderr = ''
    local ok, result = pcall(vim.fn.jobstart, args, {
      on_stderr = function(_, data) stderr = (stderr .. table.concat(data, '\n')):sub(-4096) end,
      on_exit = function(id, code)
        if job ~= id then return end
        job = nil
        if code ~= 0 then vim.notify('Ollama exited: ' .. code .. '\n' .. stderr, vim.log.levels.WARN) end
      end,
    })
    if not ok or result <= 0 then
      vim.notify('Failed to start Ollama: ' .. tostring(result), vim.log.levels.ERROR)
      return
    end
    job = result
  end
  ollama.stop_serve = function(options)
    if not job then
      if not (options and options.silent) then
        vim.notify('No Ollama server owned by this Neovim instance; leaving external servers alone', vim.log.levels.INFO)
      end
      return
    end
    local owned = job
    job = nil
    pcall(vim.fn.jobstop, owned)
  end
  ollama.setup(opts)
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = vim.api.nvim_create_augroup('ollama-shutdown', { clear = true }),
    callback = function() ollama.stop_serve { silent = true } end,
  })
end

return M
