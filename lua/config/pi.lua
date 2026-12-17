-- Pi as the inline completion provider: Pi resolves the model and its credentials.
local M = {}

--- The completion profile. Override with `vim.g.pi_completion_model` / `vim.g.pi_completion_thinking`.
function M.profile() return { name = 'Pi', model = vim.g.pi_completion_model or 'zai/glm-5.3-flash', thinking = vim.g.pi_completion_thinking or 'low' } end

function M.args(opts)
  opts = opts or M.profile()
  local command = vim.g.pi_command or 'pi'
  if type(command) == 'string' then command = { command } end
  if type(command) ~= 'table' or not vim.islist(command) or #command == 0 then error 'vim.g.pi_command must be an executable or an argv list' end
  for _, arg in ipairs(command) do
    if type(arg) ~= 'string' or arg == '' then error 'vim.g.pi_command must contain non-empty strings' end
  end
  local model, thinking = opts.model, opts.thinking
  if type(model) ~= 'string' or model == '' then error 'The completion model must be a non-empty provider/model' end
  if type(thinking) ~= 'string' or thinking == '' then error 'The completion thinking level must be a non-empty string' end
  return vim.list_extend(vim.deepcopy(command), { '--model', model, '--thinking', thinking })
end

function M.available(opts)
  local ok, args = pcall(M.args, opts)
  if not ok then return false, args end
  if vim.fn.executable(args[1]) ~= 1 then return false, 'Pi executable not found: ' .. args[1] end
  return true
end

--- A bare completion engine over RPC: no tools, resources, session or history.
function M.rpc_args(system_prompt, opts)
  return vim.list_extend(M.args(opts), {
    '--mode',
    'rpc',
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
