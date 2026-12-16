local M = {}

-- HTML inside Markdown: what markview (inline HTML only) and image.nvim
-- (markdown `![](...)` only) leave out. READMEs typically open with
--   <div align="center"><img src="docs/icon.svg" width="88">
-- so without this the logo, the screenshots and the raw tags are what you see.
--
--   * `<img src="…" [width="N"]>` renders the picture with image.nvim, also
--     inside tables (a row of `<img>` cells becomes a side-by-side gallery);
--   * block tags (`<div>`, `</div>`, `<details>`, `<summary>`, `<br>`, …) are
--     concealed, keeping their content.
-- Only active where images can be shown (kitty graphics protocol via image.nvim).

local ns = vim.api.nvim_create_namespace 'markdown_html'
local by_buffer = {}
local position_marks = {}
local retries = {}
local position_marks = {}

local function prose(bufnr)
  return vim.list_contains({ 'markdown', 'quarto', 'rmd' }, vim.bo[bufnr].filetype)
end

--- Cells of a table row made only of `<img>` tags (a screenshot gallery), or nil.
---   "| <img src=\"a.png\"> | <img src=\"b.png\"> |"  ->  { { path, col }, … }
local function gallery(line)
  local trimmed = line:match '^%s*|(.*)|%s*$'
  if not trimmed then return nil end
  local cells = {}
  for cell in (trimmed .. '|'):gmatch '(.-)|' do
    local src = cell:match '^%s*<img[^>]-src%s*=%s*["\']([^"\']+)["\'][^>]*>%s*$'
    if not src then return nil end
    cells[#cells + 1] = src
  end
  if #cells == 0 then return nil end
  return cells
end

local function clear(bufnr)
  for _, img in ipairs(by_buffer[bufnr] or {}) do
    pcall(img.clear, img)
  end
  by_buffer[bufnr] = {}
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  if package.loaded['image'] then
    -- position marks created by refresh() live in image.nvim's namespace
    local marks = vim.api.nvim_create_namespace 'image.nvim'
    for _, id in ipairs(position_marks[bufnr] or {}) do
      pcall(vim.api.nvim_buf_del_extmark, bufnr, marks, id)
    end
  end
  position_marks[bufnr] = {}
end

function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) or not prose(bufnr) then return end
  clear(bufnr)
  local image = package.loaded['image']
  if not image then
    -- image.nvim loads on VeryLazy; try again once it had a chance.
    if vim.v.vim_did_enter == 1 and retries[bufnr] ~= true and pcall(require, 'image') then
      retries[bufnr] = true
      vim.defer_fn(function()
        retries[bufnr] = nil
        M.refresh(bufnr)
      end, 1500)
    end
    return
  end

  local dir = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ':p:h')
  local windows = vim.fn.win_findbuf(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  for lnum, line in ipairs(lines) do
    local row = lnum - 1
    local sources = gallery(line)

    -- Gallery row: hide the markup and lay the pictures out side by side, each
    -- with an equal share of the window width.
    if sources then
      for _, win in ipairs(windows) do
        for index, src in ipairs(sources) do
          local path = vim.fn.fnamemodify(dir .. '/' .. src, ':p')
          if vim.fn.filereadable(path) == 1 then
            local share = math.floor(95 / #sources)
            local ok, img = pcall(image.from_file, path, {
              buffer = bufnr,
              window = win,
              x = 0,
              y = row,
              max_width_window_percentage = share,
              with_virtual_padding = index == 1, -- one set of blank lines for the whole row
            })
            if ok and img then
              local x = math.floor((index - 1) * (vim.fn.winwidth(win) * share / 100)) + 2
              -- image.nvim tracks position by an extmark in ITS namespace: the
              -- column of the mark is the on-screen column of the picture.
              local marks = vim.api.nvim_create_namespace 'image.nvim'
              local column = math.min(x, #line)
              img.extmark = { id = vim.api.nvim_buf_set_extmark(bufnr, marks, row, column, {}), row = row, col = column }
              position_marks[bufnr] = position_marks[bufnr] or {}
              table.insert(position_marks[bufnr], img.extmark.id)
              table.insert(by_buffer[bufnr], img)
              pcall(img.render, img, { x = column, y = row })
            end
          end
        end
      end
      if #(by_buffer[bufnr] or {}) > 0 then
        -- Not `conceal`: concealed columns collapse onto one screen column and
        -- the pictures would stack. Text painted in the background colour keeps
        -- every column where it is, so each picture lands in its own cell.
        vim.api.nvim_set_hl(0, 'MarkdownHtmlHidden', { fg = vim.fn.synIDattr(vim.fn.hlID('Normal'), 'bg#'), bg = 'none' })
        vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { end_col = #line, hl_group = 'MarkdownHtmlHidden' })
      end
    else
      for tag in line:gmatch '<%s*/?%a[^>]*>' do
        local col = line:find(tag, 1, true) - 1
        local name = tag:match '^<%s*/?([%a]+)'
        local src = tag:match 'src%s*=%s*["\']([^"\']+)["\']'
        local path = src and (src:match '^https?://' and vim.fn.tempname() or vim.fn.fnamemodify(dir .. '/' .. src, ':p')) or nil

        if name == 'img' and path and vim.fn.filereadable(path) == 1 and #windows > 0 then
          for _, win in ipairs(windows) do
            local ok, img = pcall(image.from_file, path, { buffer = bufnr, window = win, x = col, y = row, with_virtual_padding = true })
            if ok and img then
              -- image.nvim repositions an image from its extmark while scrolling.
              local marks = vim.api.nvim_create_namespace 'image.nvim'
              img.extmark = { id = vim.api.nvim_buf_set_extmark(bufnr, marks, row, col, {}), row = row, col = col }
              position_marks[bufnr] = position_marks[bufnr] or {}
              table.insert(position_marks[bufnr], img.extmark.id)
              table.insert(by_buffer[bufnr], img)
              pcall(img.render, img)
            end
          end
        end

        -- Hide the markup. `<img>` goes only when the picture is shown instead.
        local shown = name == 'img' and #(by_buffer[bufnr] or {}) > 0
        if name ~= 'img' or shown then
          vim.api.nvim_buf_set_extmark(bufnr, ns, row, col, { end_col = col + #tag, conceal = '' })
        end
      end
    end
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup('markdown-html', { clear = true })
  local pending = {}
  local schedule = function(bufnr)
    -- Coalesce bursts of events: only the last one within 300 ms renders.
    pending[bufnr] = true
    vim.defer_fn(function()
      if pending[bufnr] then
        pending[bufnr] = nil
        M.refresh(bufnr)
      end
    end, 300)
  end
  -- FileType's pattern is the filetype; the other events match file names.
  vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = { 'markdown', 'quarto', 'rmd' },
    callback = function(args) schedule(args.buf) end,
  })
  vim.api.nvim_create_autocmd({ 'BufWritePost', 'TextChanged', 'InsertLeave' }, {
    group = group,
    pattern = { '*.md', '*.markdown', '*.quarto', '*.rmd' },
    callback = function(args)
      if prose(args.buf) then schedule(args.buf) end
    end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', { group = group, callback = function(args) clear(args.buf) end })
end

return M
