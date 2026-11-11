local M = {}

function M.args(opts)
  opts = opts or {}
  local command = vim.g.pi_command or { 'pi' }
  if type(command) == 'string' then command = { command } end
  if type(command) ~= 'table' or not vim.islist(command) or #command == 0 then error 'vim.g.pi_command must be an executable or an argv list' end
  local args = vim.deepcopy(command)
  for _, arg in ipairs(args) do
    if type(arg) ~= 'string' or arg == '' then error 'vim.g.pi_command must contain non-empty strings' end
  end
  local model, thinking = opts.model or vim.g.pi_model or 'openrouter/free', opts.thinking or vim.g.pi_thinking or 'minimal'
  if type(model) ~= 'string' or model == '' then error 'vim.g.pi_model must be a non-empty string' end
  if type(thinking) ~= 'string' or thinking == '' then error 'vim.g.pi_thinking must be a non-empty string' end
  vim.list_extend(args, { '--model', model, '--thinking', thinking })
  return args
end

function M.available(opts)
  local ok, args = pcall(M.args, opts)
  if not ok then return false, args end
  if vim.fn.executable(args[1]) ~= 1 then return false, 'Pi executable not found: ' .. args[1] end
  return true
end

function M.print_args(system_prompt, opts)
  return vim.list_extend(M.args(opts), {
    '--print',
    '--no-session',
    '--no-context-files',
    '--no-tools',
    '--no-extensions',
    '--no-mcp',
    '--no-skills',
    '--no-prompt-templates',
    '--no-themes',
    '--system-prompt',
    system_prompt,
  })
end

return M
