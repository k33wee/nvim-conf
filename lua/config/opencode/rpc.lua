-- A JSONL pipe client. Pi owns sessions, permissions, tools, and resource discovery.
local M = {}
local Client = {}
Client.__index = Client

local function cancel(timer)
  if timer and not timer:is_closing() then
    timer:stop()
    timer:close()
  end
end

function Client:write(record)
  if not self.job or self.closing then return false end
  local encoded, payload = pcall(vim.json.encode, record)
  if not encoded then return false end
  local ok, bytes = pcall(vim.fn.chansend, self.job, payload .. '\n')
  return ok and bytes > 0
end

function Client:request(record, callback)
  self.sequence = self.sequence + 1
  record = vim.tbl_extend('force', record, { id = tostring(self.sequence) })
  local pending = { callback = callback or function() end }
  self.pending[record.id] = pending
  pending.timer = vim.defer_fn(function()
    if self.pending[record.id] ~= pending then return end
    self.pending[record.id] = nil
    pending.callback(nil, 'Pi request timed out: ' .. record.type .. ' (it may still be running)')
  end, self.timeout)
  if self:write(record) then return true end
  self.pending[record.id] = nil
  cancel(pending.timer)
  pending.callback(nil, 'Pi is not connected')
  return false
end

function Client:receive(line)
  if line == '' or self.closing then return end
  local ok, record = pcall(vim.json.decode, line)
  if not ok or type(record) ~= 'table' or type(record.type) ~= 'string' then
    self.on_error 'Invalid JSONL received from Pi'
    self:stop()
    return
  end
  if record.type == 'response' then
    local pending = self.pending[record.id]
    if pending then
      self.pending[record.id] = nil
      cancel(pending.timer)
      local data = record.data
      if data == vim.NIL then data = nil end
      pending.callback(data, record.success ~= true and (record.error or 'Pi request failed') or nil)
    elseif record.success == false then
      self.on_error(record.error or 'Pi request failed')
    end
  else
    self.on_event(record)
  end
end

function Client:stop()
  if self.closing then return end
  self.closing = true
  for id, pending in pairs(self.pending) do
    self.pending[id] = nil
    cancel(pending.timer)
    pending.callback(nil, 'Pi disconnected')
  end
  local job = self.job
  if not job then return end
  -- EOF requests orderly shutdown. Only terminate this client's child if it hangs.
  pcall(vim.fn.chanclose, job, 'stdin')
  vim.defer_fn(function()
    if self.job == job then pcall(vim.fn.jobstop, job) end
  end, 1500)
end

function M.start(opts)
  local self = setmetatable({
    sequence = 0,
    closing = false,
    pending = {},
    fragment = '',
    stderr = '',
    timeout = opts.timeout or 30000,
    on_event = opts.on_event or function() end,
    on_error = opts.on_error or function(err) vim.notify(err, vim.log.levels.ERROR) end,
  }, Client)
  local ok, job = pcall(vim.fn.jobstart, opts.args, {
    cwd = opts.cwd,
    on_stdout = function(_, data)
      if self.closing then return end
      -- Neovim splits only on LF; the first/last items can be partial records.
      for index, part in ipairs(data) do
        self.fragment = self.fragment .. part
        if #self.fragment > 16 * 1024 * 1024 then
          self.on_error 'Pi RPC record exceeded 16 MiB'
          self:stop()
          return
        end
        if index < #data then
          local line = self.fragment:gsub('\r$', '')
          self.fragment = ''
          self:receive(line)
        end
      end
    end,
    on_stderr = function(_, data) self.stderr = (self.stderr .. table.concat(data, '\n')):sub(-8192) end,
    on_exit = function(_, code)
      local expected = self.closing
      if not expected and self.fragment ~= '' then self:receive(self.fragment) end
      self.job = nil
      self:stop()
      if opts.on_exit then opts.on_exit(code, expected, vim.trim(self.stderr)) end
    end,
  })
  if not ok or job <= 0 then return nil, 'Failed to start Pi: ' .. tostring(job) end
  self.job = job
  return self
end

return M
