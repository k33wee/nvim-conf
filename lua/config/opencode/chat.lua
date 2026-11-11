local M = {}
local pi = require 'config.opencode.pi'
local rpc = require 'config.opencode.rpc'
local sessions = {}
local open_editor

local function notify(message, level) vim.notify(message, level or vim.log.levels.INFO, { title = 'Pi' }) end

local function buffer(session)
  local exists = session.buf and vim.api.nvim_buf_is_valid(session.buf)
  if exists and vim.api.nvim_buf_is_loaded(session.buf) then return session.buf end
  session.buf = exists and session.buf or vim.api.nvim_create_buf(false, true)
  vim.bo[session.buf].bufhidden = 'hide'
  vim.bo[session.buf].filetype = 'markdown'
  vim.b[session.buf].minuet_virtual_text_auto_trigger = false
  vim.bo[session.buf].swapfile = false
  vim.api.nvim_buf_set_name(session.buf, 'pi://' .. session.cwd)
  vim.api.nvim_buf_set_lines(session.buf, 0, -1, false, { '# Pi', '', session.cwd, '', 'i: prompt  q: hide  <C-c>: abort', '' })
  vim.bo[session.buf].modifiable = false
  session.assistant = nil
  vim.keymap.set('n', 'q', function() M.toggle() end, { buffer = session.buf, desc = 'Hide Pi' })
  for _, key in ipairs { 'i', '<CR>' } do
    vim.keymap.set('n', key, function()
      open_editor(session, 'Pi prompt', session.draft or '', function(text) return M.send(text, session) end, true)
    end, {
      buffer = session.buf,
      desc = 'Compose Pi prompt',
    })
  end
  vim.keymap.set('n', '<C-c>', function() M.abort(session) end, { buffer = session.buf, desc = 'Abort Pi' })
  return session.buf
end

local function replace(session, first, last, lines)
  local buf = buffer(session)
  local old_count = vim.api.nvim_buf_line_count(buf)
  local followers = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.api.nvim_win_get_cursor(win)[1] >= old_count - 1 then followers[#followers + 1] = win end
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, first, last, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  for _, win in ipairs(followers) do
    vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
  end
end

local function append(session, text)
  local count = vim.api.nvim_buf_line_count(buffer(session))
  local lines = vim.split(text, '\n', { plain = true })
  replace(session, count, count, lines)
  return count, count + #lines
end

local function text_content(message)
  if type(message.content) == 'string' then return message.content end
  local parts = {}
  for _, part in ipairs(message.content or {}) do
    if part.type == 'text' then parts[#parts + 1] = part.text end
  end
  return table.concat(parts, '\n')
end

local function display_assistant(session, text)
  buffer(session)
  if not session.assistant then
    append(session, '\n## Pi\n')
    local first, last = append(session, '')
    session.assistant = { first = first, last = last }
  end
  local active = session.assistant
  local lines = vim.split(text, '\n', { plain = true })
  replace(session, active.first, active.last, lines)
  active.last = active.first + #lines
end

local function show(session)
  local buf = buffer(session)
  local wins = vim.fn.win_findbuf(buf)
  for _, win in ipairs(wins) do
    if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd 'botright vsplit'
  vim.api.nvim_win_set_buf(0, buf)
  vim.api.nvim_win_set_width(0, math.max(20, math.floor(vim.o.columns * 0.4)))
  vim.wo.wrap = true
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn = 'no'
end

open_editor = function(session, title, prefill, submit, is_prompt)
  if session.editor and vim.api.nvim_win_is_valid(session.editor) then
    notify('Finish or cancel the current Pi editor first', vim.log.levels.WARN)
    vim.api.nvim_set_current_win(session.editor)
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].filetype = 'markdown'
  vim.b[buf].minuet_virtual_text_auto_trigger = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(prefill, '\n', { plain = true }))
  local width = math.max(1, math.min(90, vim.o.columns - 4))
  local height = math.max(1, math.min(12, vim.o.lines - 6))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = 'minimal',
    border = 'rounded',
    title = ' ' .. title .. ' | Ctrl-S send, q cancel (normal mode) ',
  })
  session.editor = win
  session.editor_buf = buf
  session.editor_is_prompt = is_prompt
  local submitted = false
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = function()
      session.editor = nil
      session.editor_buf = nil
      if not submitted then
        local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
        if is_prompt then session.draft = text end
        submit(nil)
      end
    end,
  })
  vim.keymap.set({ 'n', 'i' }, '<C-s>', function()
    local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    if submit(text) == false then return end
    submitted = true
    if is_prompt then session.draft = '' end
    vim.cmd 'stopinsert'
    close()
  end, { buffer = buf, desc = 'Submit Pi editor' })
  vim.keymap.set('n', 'q', close, { buffer = buf, desc = 'Cancel Pi editor' })
  vim.api.nvim_win_set_cursor(win, { vim.api.nvim_buf_line_count(buf), 0 })
  vim.cmd 'startinsert!'
end

local function set_draft(session, text)
  session.draft = text
  if session.editor_is_prompt and session.editor_buf and vim.api.nvim_buf_is_valid(session.editor_buf) then
    vim.api.nvim_buf_set_lines(session.editor_buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
  end
end

local function extension_ui(session, request)
  local client = session.client
  local function respond(fields)
    -- A late dialog must never write to a replacement process.
    if session.client ~= client then return end
    client:write(vim.tbl_extend('force', { type = 'extension_ui_response', id = request.id }, fields))
  end
  if request.method == 'select' then
    vim.ui.select(request.options or {}, { prompt = request.title }, function(value) respond(value and { value = value } or { cancelled = true }) end)
  elseif request.method == 'confirm' then
    vim.ui.select(
      { 'No', 'Yes' },
      { prompt = (request.title or 'Pi') .. ': ' .. (request.message or '') },
      function(value) respond { confirmed = value == 'Yes' } end
    )
  elseif request.method == 'input' then
    vim.ui.input({ prompt = (request.title or 'Pi') .. ': ' }, function(value) respond(value and { value = value } or { cancelled = true }) end)
  elseif request.method == 'editor' then
    if session.editor and vim.api.nvim_win_is_valid(session.editor) then
      respond { cancelled = true }
      notify('Pi requested an editor while another editor is open', vim.log.levels.WARN)
      return
    end
    open_editor(
      session,
      request.title or 'Pi extension',
      request.prefill or '',
      function(value) respond(value and { value = value } or { cancelled = true }) end
    )
  elseif request.method == 'notify' then
    local levels = { info = vim.log.levels.INFO, warning = vim.log.levels.WARN, error = vim.log.levels.ERROR }
    notify(request.message or '', levels[request.notifyType])
  elseif request.method == 'set_editor_text' then
    set_draft(session, request.text or '')
  end
end

local function event(session, record)
  if record.type == 'message_start' and record.message.role == 'assistant' then
    session.assistant = nil
    display_assistant(session, '')
  elseif record.type == 'message_update' then
    local update = record.assistantMessageEvent or {}
    if update.type == 'text_delta' then
      buffer(session)
      if not session.assistant then display_assistant(session, '') end
      local active = session.assistant
      -- Update just the tail line, not the entire response on every token.
      local tail = vim.api.nvim_buf_get_lines(session.buf, active.last - 1, active.last, false)[1]
      local lines = vim.split(tail .. update.delta, '\n', { plain = true })
      replace(session, active.last - 1, active.last, lines)
      active.last = active.last + #lines - 1
    end
  elseif record.type == 'message_end' then
    local message = record.message
    if message.role == 'assistant' then
      display_assistant(session, text_content(message))
      session.assistant = nil
      if message.errorMessage then append(session, '\nError: ' .. message.errorMessage) end
    elseif message.role == 'user' or (message.role == 'custom' and message.display) then
      append(session, '\n## You\n\n' .. text_content(message))
    end
  elseif record.type == 'tool_execution_start' then
    append(session, '\nTool: ' .. record.toolName)
  elseif record.type == 'tool_execution_end' then
    local output = text_content(record.result or {})
    append(session, (record.isError and 'Tool failed: ' or 'Tool finished: ') .. record.toolName .. (output ~= '' and '\n' .. output:sub(1, 4000) or ''))
  elseif record.type == 'agent_settled' then
    append(session, record.aborted and '\n[Aborted]' or '\n[Ready]')
    session.client:request({ type = 'get_state' }, function(data, err)
      if not err and data then session.session_file = data.sessionFile end
    end)
  elseif record.type == 'extension_ui_request' then
    extension_ui(session, record)
  elseif record.type == 'extension_error' then
    notify(record.error or 'Pi extension failed', vim.log.levels.ERROR)
  elseif record.type == 'auto_retry_start' then
    append(session, '\nRetrying: ' .. (record.errorMessage or 'provider error'))
  elseif record.type == 'compaction_start' then
    append(session, '\n[Compacting context]')
  end
end

local function current()
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  for _, session in pairs(sessions) do
    if session.buf == buf or session.editor == win then return session end
  end
  local cwd = vim.uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd()
  if not sessions[cwd] then sessions[cwd] = { cwd = cwd } end
  return sessions[cwd]
end

local function connect(session)
  if session.client and not session.client.closing then return true end
  local available, err = pi.available()
  if not available then
    notify(err, vim.log.levels.ERROR)
    return false
  end
  local args = vim.list_extend(pi.args(), { '--mode', 'rpc' })
  if session.session_file and vim.uv.fs_stat(session.session_file) then vim.list_extend(args, { '--session', session.session_file }) end
  local client
  client, err = rpc.start {
    args = args,
    cwd = session.cwd,
    on_event = function(record)
      if session.client == client then event(session, record) end
    end,
    on_error = function(failure) notify(failure, vim.log.levels.ERROR) end,
    on_exit = function(code, expected, stderr)
      if session.client ~= client then return end
      session.client = nil
      session.ready = false
      if not expected then
        append(session, '\n[Pi exited: ' .. code .. ']\n' .. stderr)
        notify('Pi exited: ' .. code .. (stderr ~= '' and '\n' .. stderr or ''), vim.log.levels.ERROR)
      end
    end,
  }
  if not client then
    notify(err, vim.log.levels.ERROR)
    return false
  end
  session.client = client
  session.ready = false
  client:request({ type = 'get_state' }, function(data, failure)
    if session.client ~= client or client.closing then return end
    if failure then
      notify(failure, vim.log.levels.ERROR)
      client:stop()
    else
      session.ready = true
      session.session_file = data and data.sessionFile
      append(session, '\n[Connected]')
    end
  end)
  return true
end

function M.open(prefill)
  local session = current()
  show(session)
  if not connect(session) then return end
  if prefill ~= nil then session.draft = prefill end
  open_editor(session, 'Pi prompt', session.draft or '', function(text) return M.send(text, session) end, true)
end

function M.toggle()
  local session = current()
  local buf = buffer(session)
  if vim.fn.bufwinid(buf) ~= -1 then
    if session.editor and vim.api.nvim_win_is_valid(session.editor) then vim.api.nvim_win_close(session.editor, true) end
    -- Hide only our panel; other terminals and windows are never touched.
    local win = vim.fn.bufwinid(buf)
    if #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(win, true)
    else
      vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
    end
    return
  end
  show(session)
  connect(session)
end

function M.send(text, session)
  if text == nil then return end
  if vim.trim(text) == '' then return false end
  session = session or current()
  if not connect(session) or not session.ready then
    notify('Pi is still connecting; your draft has been kept. Retry Ctrl-S when connected.', vim.log.levels.WARN)
    return false
  end
  local client = session.client
  return client:request({ type = 'prompt', message = text, streamingBehavior = 'followUp' }, function(_, failure)
    if failure then
      session.draft = text
      notify(failure .. ' (prompt kept as draft)', vim.log.levels.ERROR)
    end
  end)
end

function M.abort(session)
  session = session or current()
  if not session.client or not session.ready then return end
  local client = session.client
  client:request({ type = 'clear_queue' }, function(data, failure)
    if failure then
      notify(failure, vim.log.levels.ERROR)
      return
    end
    local queued = vim.list_extend(data and data.steering or {}, data and data.followUp or {})
    if #queued > 0 then
      local previous = session.draft or ''
      if session.editor_is_prompt and session.editor_buf and vim.api.nvim_buf_is_valid(session.editor_buf) then
        previous = table.concat(vim.api.nvim_buf_get_lines(session.editor_buf, 0, -1, false), '\n')
      end
      set_draft(session, (previous ~= '' and previous .. '\n\n' or '') .. table.concat(queued, '\n\n'))
      notify 'Queued prompts restored to the Pi draft'
    end
    client:request({ type = 'abort' }, function(_, err)
      if err then notify(err, vim.log.levels.ERROR) end
    end)
  end)
end

function M.new_session()
  local session = current()
  if not connect(session) or not session.ready then return end
  session.client:request({ type = 'new_session' }, function(data, err)
    if err then
      notify(err, vim.log.levels.ERROR)
    elseif data and data.cancelled then
      notify('New session cancelled by Pi', vim.log.levels.WARN)
    else
      session.session_file = nil
      append(session, '\n---\nNew session\n')
    end
  end)
end

function M.select_model()
  local session = current()
  if not connect(session) or not session.ready then return end
  local client = session.client
  client:request({ type = 'get_available_models' }, function(data, err)
    if err then
      notify(err, vim.log.levels.ERROR)
      return
    end
    vim.ui.select(data.models or {}, {
      prompt = 'Pi model:',
      format_item = function(model) return model.provider .. '/' .. model.id end,
    }, function(model)
      if not model or session.client ~= client then return end
      client:request(
        { type = 'set_model', provider = model.provider, modelId = model.id },
        function(_, failure) notify(failure or ('Model: ' .. model.provider .. '/' .. model.id), failure and vim.log.levels.ERROR or vim.log.levels.INFO) end
      )
    end)
  end)
end

function M.stop(all)
  if all then
    for _, session in pairs(sessions) do
      if session.client then session.client:stop() end
    end
  else
    local session = current()
    if session.client then session.client:stop() end
    session.ready = false
  end
end

return M
