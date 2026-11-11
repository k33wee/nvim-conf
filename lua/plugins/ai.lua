local inline_completion_models = { 'zai/glm-5.3-flash', 'zai/glm-5.3-highspeed' }
local completion_model = vim.g.pi_completion_model or inline_completion_models[1]
local completion_thinking = vim.g.pi_completion_thinking or 'low'
local prompt_model = 'gemma4:e4b'

local function create_ai_commands()
  vim.api.nvim_create_user_command('CheckInlineCompletionProvider', function()
    local options = require('minuet').config.provider_options.pi
    local available, err = require('config.opencode.pi').available(options)
    vim.notify(
      table.concat({
        'Inline completion provider: Pi (isolated print mode)',
        'model: ' .. tostring(options.model),
        'thinking: ' .. tostring(options.thinking),
        available and 'Pi executable: available' or tostring(err),
        'Credentials are resolved by Pi, not Neovim.',
        'Check authentication: pi auth check --model ' .. tostring(options.model) .. ' --no-refresh',
      }, '\n'),
      available and vim.log.levels.INFO or vim.log.levels.WARN,
      { title = 'CheckInlineCompletionProvider' }
    )
  end, { desc = 'Check Pi inline completion setup' })

  vim.api.nvim_create_user_command('SelectInlineModel', function(opts)
    local function choose(model)
      if not model then return end
      local available, err = require('config.opencode.pi').available { model = model, thinking = completion_thinking }
      if not available then
        vim.notify(err, vim.log.levels.ERROR)
        return
      end
      require('minuet.backends.pi').cancel()
      completion_model = model
      local minuet = require 'minuet'
      minuet.config.provider = 'pi'
      minuet.config.provider_options.pi.model = model
      vim.notify('Pi inline completion model: ' .. model, vim.log.levels.INFO)
    end
    if opts.args ~= '' then
      choose(opts.args)
      return
    end
    local models = vim.deepcopy(inline_completion_models)
    if not vim.list_contains(models, completion_model) then table.insert(models, 1, completion_model) end
    vim.ui.select(models, {
      prompt = 'Pi inline completion model:',
      format_item = function(model) return model .. (model == completion_model and ' (current)' or '') end,
    }, choose)
  end, {
    nargs = '?',
    complete = function() return inline_completion_models end,
    desc = 'Select a Pi model for inline completion (or pass provider/model)',
  })
end

return {
  {
    'milanglacier/minuet-ai.nvim',
    event = 'InsertEnter',
    cmd = { 'Minuet', 'CheckInlineCompletionProvider', 'SelectInlineModel' },
    dependencies = { 'saghen/blink.cmp' },
    opts = function()
      return {
        provider = 'pi',
        n_completions = 1,
        context_window = 8000,
        request_timeout = 8,
        throttle = 1000,
        debounce = 500,
        notify = 'error',
        add_single_line_entry = false,
        provider_options = {
          pi = { name = 'Pi', model = completion_model, thinking = completion_thinking },
        },
        enable_predicates = { function() return require('minuet.backends.pi').allowed_buffer() end },
        virtualtext = {
          auto_trigger_ft = { '*' },
          keymap = {
            next = '<M-n>',
            prev = '<M-p>',
            accept_line = '<M-l>',
          },
          show_on_completion_menu = false,
        },
      }
    end,
    config = function(_, opts)
      require('minuet').setup(opts)
      local backend = require 'minuet.backends.pi'
      backend.setup()
      create_ai_commands()
      local function protect_private_buffers()
        if not backend.allowed_buffer() then
          vim.b.minuet_virtual_text_auto_trigger = false
        elseif vim.b.minuet_virtual_text_auto_trigger == nil then
          -- Minuet loads on InsertEnter, after the first buffer's FileType event.
          local filetypes = require('minuet').config.virtualtext.auto_trigger_ft
          if vim.list_contains(filetypes, '*') or vim.list_contains(filetypes, vim.bo.filetype) then vim.b.minuet_virtual_text_auto_trigger = true end
        end
      end
      vim.api.nvim_create_autocmd({ 'FileType', 'BufEnter', 'BufFilePost' }, {
        group = vim.api.nvim_create_augroup('minuet-private-buffers', { clear = true }),
        callback = protect_private_buffers,
      })
      protect_private_buffers()

      local minuet = require 'minuet.virtualtext'
      local blink = require 'blink.cmp'
      vim.keymap.set('i', '<Tab>', function()
        if minuet.action.is_visible() then
          minuet.action.accept()
          return ''
        end
        if blink.snippet_active { direction = 1 } then
          blink.snippet_forward()
          return ''
        end
        return '<Tab>'
      end, { expr = true, silent = true, desc = 'Accept AI suggestion or tab' })
    end,
    keys = {
      { '<leader>ae', '<cmd>Minuet virtualtext enable<CR>', desc = 'AI ghost text enable' },
      { '<leader>ad', '<cmd>Minuet virtualtext disable<CR>', desc = 'AI ghost text disable' },
      { '<leader>at', '<cmd>Minuet virtualtext toggle<CR>', desc = 'AI ghost text toggle' },
    },
  },
  {
    'nomnivore/ollama.nvim',
    cmd = { 'Ollama', 'OllamaModel', 'OllamaServe', 'OllamaServeStop' },
    dependencies = {
      'nvim-lua/plenary.nvim',
    },
    keys = {
      {
        '<leader>oo',
        ":<C-u>lua require('ollama').prompt()<CR>",
        desc = 'Ollama prompt menu',
        mode = { 'n', 'v' },
      },
      {
        '<leader>or',
        ":<C-u>lua require('ollama').prompt('Refactor_Code')<CR>",
        desc = 'Ollama refactor code',
        mode = { 'n', 'v' },
      },
      {
        '<leader>oe',
        ":<C-u>lua require('ollama').prompt('Explain_Code')<CR>",
        desc = 'Ollama explain code',
        mode = { 'n', 'v' },
      },
      {
        '<leader>oc',
        ":<C-u>lua require('ollama').prompt('Custom_Workflow')<CR>",
        desc = 'Ollama custom workflow',
        mode = { 'n', 'v' },
      },
    },
    config = function(_, opts) require('config.ollama').setup(opts) end,
    opts = {
      model = prompt_model,
      url = 'http://127.0.0.1:11434',
      serve = {
        on_start = false,
        command = 'ollama',
        args = { 'serve' },
      },
      prompts = {
        Explain_Code = {
          prompt = table.concat({
            'Explain the selected $ftype code clearly and concisely.',
            'Focus on intent, control flow, important data structures, and any risks.',
            '',
            '$sel',
          }, '\n'),
          model = prompt_model,
          action = 'display',
        },
        Refactor_Code = {
          prompt = table.concat({
            'Refactor the selected $ftype code.',
            'Preserve behavior, improve readability, and keep the diff small.',
            'Return only the final code in a fenced ```$ftype block.',
            '',
            '$sel',
          }, '\n'),
          model = prompt_model,
          action = 'display_replace',
          extract = '```$ftype\n(.-)```',
          options = {
            temperature = 0.2,
          },
        },
        Custom_Workflow = {
          prompt = table.concat({
            '$input',
            '',
            'Use the following $ftype context:',
            '$sel',
          }, '\n'),
          input_label = 'Prompt: ',
          model = prompt_model,
          action = 'display',
        },
      },
    },
  },
}
