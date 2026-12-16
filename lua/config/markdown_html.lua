local M = {}

-- HTML inside Markdown: what markview (inline HTML only) and image.nvim
-- (markdown `![](...)` only) leave out. READMEs typically open with
--   <div align="center"><img src="docs/icon.svg" width="88">
-- so without this the logo, the screenshots and the raw tags are what you see.
--
--   * `<img src="…" [width="N"]>` renders the picture with image.nvim;
--   * block tags (`<div>`, `</div>`, `<details>`, `<summary>`, `<br>`, …) are
--     concealed, keeping their content.
-- Only active where images can be shown (kitty graphics protocol via image.nvim).

local ns = vim.api.nvim_create_namespace 'markdown_html'
local by_buffer = {}

local function prose(bufnr)
  return vim.list_contains({ 'markdown', 'quarto', 'rmd' }, vim.bo[bufnr].filetype)
end

local function clear(bufnr)
  for _, img in ipairs(by_buffer[bufnr] or {}) do
    pcall(img.clear, img)
  end
  by_buffer[bufnr] = {}
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
end

function M.refresh(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(bufnr) or not prose(bufnr) then return end
  clear(bufnr)
  if not package.loaded['image'] then return end

  local dir = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ':p:h')
  local windows = vim.fn.win_findbuf(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  for lnum, line in ipairs(lines) do
    local row = lnum - 1
    for tag in line:gmatch '<%s*/?%a[^>]*>' do
      local col = line:find(tag, 1, true) - 1
      local name = tag:match '^<%s*/?([%a]+)'
      local src = tag:match 'src%s*=%s*["\']([^"\']+)["\']'
      local path = src and (src:match '^https?://' and vim.fn.tempname() or vim.fn.fnamemodify(dir .. '/' .. src, ':p')) or nil

      if name == 'img' and path and vim.fn.filereadable(path) == 1 and #windows > 0 then
        for _, win in ipairs(windows) do
          local ok, img = pcall(require('image').from_file, path, { buffer = bufnr, window = win, x = col, y = row, with_virtual_padding = true })
          if ok and img then
            -- image.nvim repositions an image from its extmark while scrolling.
            img.extmark = { id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, col, {}), row = row, col = col }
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
