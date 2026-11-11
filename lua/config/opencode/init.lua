local M = {}
local chat = require 'config.opencode.chat'
local util = require 'config.opencode.util'

function M.setup()
  vim.keymap.set('n', '<leader>cP', chat.toggle, { desc = 'Pi panel toggle' })
  vim.keymap.set('n', '<leader>cp', function() chat.open() end, { desc = 'Pi prompt' })
  for _, key in ipairs { '<leader>cp', '<leader>cP' } do
    vim.keymap.set('x', key, function()
      local reference = util.get_visual_reference()
      if not reference then return end
      util.leave_visual_mode()
      vim.schedule(function() chat.open(reference) end)
    end, { desc = 'Pi prompt with selected text' })
  end
  vim.keymap.set('n', '<leader>cm', function() require('config.opencode.commit').generate() end, { desc = 'Pi [C]ommit [M]essage to clipboard' })
  vim.api.nvim_create_user_command('Pi', function(opts) chat.open(opts.args ~= '' and opts.args or nil) end, { nargs = '*', desc = 'Compose a Pi prompt' })
  vim.api.nvim_create_user_command('PiToggle', chat.toggle, { desc = 'Toggle the Pi transcript' })
  vim.api.nvim_create_user_command('PiAbort', function() chat.abort() end, { desc = 'Clear queued prompts and abort Pi' })
  vim.api.nvim_create_user_command('PiNew', chat.new_session, { desc = 'Start a new Pi session' })
  vim.api.nvim_create_user_command('PiModel', chat.select_model, { desc = 'Select a Pi model' })
  vim.api.nvim_create_user_command('PiStop', function() chat.stop() end, { desc = 'Disconnect this project from Pi' })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = vim.api.nvim_create_augroup('pi-shutdown', { clear = true }),
    callback = function() chat.stop(true) end,
  })
end

return M
