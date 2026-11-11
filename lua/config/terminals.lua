local M = {}

local managed_toggle_terms = {}

local function preserve_last_window(term)
  local win = term.window
  if not win or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= term.bufnr then return end
  local normal_windows = 0
  for _, candidate in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
    if vim.api.nvim_win_get_config(candidate).relative == '' then normal_windows = normal_windows + 1 end
  end
  if normal_windows == 1 then
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
    term.window = nil
  end
end

local function compact_managed_terms()
  local kept = {}
  for _, term in ipairs(managed_toggle_terms) do
    if term and term.toggle and (not term.bufnr or vim.api.nvim_buf_is_valid(term.bufnr)) then table.insert(kept, term) end
  end
  managed_toggle_terms = kept
  return managed_toggle_terms
end

local function schedule_compact_managed_terms() vim.schedule(compact_managed_terms) end

function M.setup()
  vim.keymap.set('n', '<leader>tt', function()
    local ok = pcall(require, 'toggleterm.terminal')
    if not ok then
      vim.notify('ToggleTerm not found. Run :Lazy to check installation.', vim.log.levels.WARN)
      return
    end

    local tab = vim.api.nvim_get_current_tabpage()
    local terms = vim.tbl_filter(function(term) return term._config_tabpage == tab end, compact_managed_terms())
    if #terms == 0 then return end

    local has_visible = false
    for _, term in ipairs(terms) do
      if term.bufnr and vim.api.nvim_buf_is_valid(term.bufnr) and vim.fn.bufwinid(term.bufnr) ~= -1 then
        has_visible = true
        break
      end
    end

    if has_visible then
      for _, term in ipairs(terms) do
        if term.bufnr and vim.api.nvim_buf_is_valid(term.bufnr) then
          if vim.fn.bufwinid(term.bufnr) ~= -1 then
            preserve_last_window(term)
            term:close()
          end
        end
      end
      schedule_compact_managed_terms()
      return
    end

    for _, term in ipairs(terms) do
      term:toggle()
    end
  end, { desc = 'Toggle existing terminals' })

  vim.keymap.set('n', '<leader>tn', function()
    local ok, terminal_mod = pcall(require, 'toggleterm.terminal')
    if not ok then
      vim.notify('ToggleTerm not found. Run :Lazy to check installation.', vim.log.levels.WARN)
      return
    end

    local Terminal = terminal_mod.Terminal
    local new_term = Terminal:new {
      direction = 'horizontal',
      hidden = true,
      on_open = function() vim.cmd 'startinsert!' end,
      on_close = schedule_compact_managed_terms,
      on_exit = function(term)
        -- ToggleTerm otherwise closes twice after shutdown, stealing focus from
        -- whatever was opened next. Clean up once and preserve unrelated focus.
        term.close_on_exit = false
        vim.schedule(function()
          local focus = vim.api.nvim_get_current_win()
          if term.bufnr and vim.api.nvim_buf_is_valid(term.bufnr) then
            preserve_last_window(term)
            term:shutdown()
          end
          if vim.api.nvim_win_is_valid(focus) then vim.api.nvim_set_current_win(focus) end
          compact_managed_terms()
        end)
      end,
    }
    new_term._config_tabpage = vim.api.nvim_get_current_tabpage()
    table.insert(managed_toggle_terms, new_term)
    new_term:toggle()
  end, { desc = 'Open new horizontal terminal' })

  vim.keymap.set('n', '<leader>tk', function()
    local buf = vim.api.nvim_get_current_buf()
    local is_terminal = vim.bo[buf].buftype == 'terminal' or vim.bo[buf].filetype == 'toggleterm'
    if not is_terminal then
      vim.notify('Current buffer is not a terminal', vim.log.levels.WARN)
      return
    end
    for _, term in ipairs(compact_managed_terms()) do
      if term.bufnr == buf then
        preserve_last_window(term)
        term:shutdown()
        schedule_compact_managed_terms()
        return
      end
    end
    vim.api.nvim_buf_delete(buf, { force = true })
    schedule_compact_managed_terms()
  end, { desc = 'Kill current terminal buffer' })

  vim.keymap.set('n', '<leader>tK', function()
    local terms = compact_managed_terms()
    for _, term in ipairs(terms) do
      preserve_last_window(term)
      term:shutdown()
    end
    schedule_compact_managed_terms()
  end, { desc = 'Kill all managed terminals' })
end

return M
