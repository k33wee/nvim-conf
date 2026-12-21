local M = {}

-- Markdown rendered in the buffer with nothing but nvim: treesitter's built-in
-- parsers find the structure, extmarks hide the markup and style what is left.
-- No browser, no pandoc, no rendering plugin.
--
--   * headings (a centred H1), rules, quotes, bullets, task lists, tables;
--   * inline bold, italic, strike, code, links, images, `<b>`, `<kbd>`, …;
--   * code blocks: coloured by treesitter when the language's parser is
--     available, shaded otherwise;
--   * `<details>` blocks are folds, closed unless they carry `open`: through
--     nvim-ufo when it is installed (`ufo_folds`), else with `foldexpr`.
--
-- What is drawn depends only on the buffer, except the parts that span the
-- window (rules, fences, the centred H1): those live in each window's own
-- namespace. The decisions (`plain`, `folds`, `table_widths`) are exported
-- for the tests.

local api = vim.api
local ns = api.nvim_create_namespace 'markdown_view'
local FILETYPES = { markdown = true, quarto = true, rmd = true }
local FOLD_EXPR = "v:lua.require'config.markdown_view'.foldexpr()"
local FOLD_TEXT = "v:lua.require'config.markdown_view'.foldtext()"
local UTF8 = '[%z\1-\127\194-\244][\128-\191]*'
local INLINE_TAGS = {
  b = 'MarkdownViewBold',
  strong = 'MarkdownViewBold',
  i = 'MarkdownViewItalic',
  em = 'MarkdownViewItalic',
  code = 'MarkdownViewInlineCode',
  kbd = 'MarkdownViewInlineCode',
  del = 'MarkdownViewStrike',
  s = 'MarkdownViewStrike',
}

---@type table<number, {windows: table<number, number>, tick: number, folds: table, by_line: table, closed: table}>
local state = {}
local parsers = {} -- language name -> whether its treesitter parser could be loaded
local ufo_installed

local function prose(bufnr) return FILETYPES[vim.bo[bufnr].filetype] or false end
local function renderable(bufnr) return api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].buftype == '' and prose(bufnr) end
local function trim(text) return text:match '^%s*(.-)%s*$' or '' end
local function width(text) return vim.fn.strdisplaywidth(text) end
local function strip_tags(text) return trim((text:gsub('<[^>]*>', ''))) end
local function has_ufo()
  if ufo_installed == nil then
    ufo_installed = false
    pcall(function() ufo_installed = require('lazy.core.config').plugins['nvim-ufo'] ~= nil end)
  end
  return ufo_installed
end

-- ---------------------------------------------------------------- highlights

function M.highlights()
  local set = api.nvim_set_hl
  set(0, 'MarkdownViewH1', { default = true, bold = true, fg = '#d2a8ff' })
  set(0, 'MarkdownViewH2', { default = true, bold = true, fg = '#79c0ff' })
  set(0, 'MarkdownViewH3', { default = true, bold = true, fg = '#7ee787' })
  set(0, 'MarkdownViewH4', { default = true, bold = true, fg = '#ffa657' })
  set(0, 'MarkdownViewH5', { default = true, bold = true, fg = '#56d4dd' })
  set(0, 'MarkdownViewH6', { default = true, bold = true, fg = '#8b949e' })
  set(0, 'MarkdownViewRule', { default = true, fg = '#30363d' })
  set(0, 'MarkdownViewQuote', { default = true, italic = true, fg = '#8b949e' })
  set(0, 'MarkdownViewCode', { default = true, link = 'CursorLine' })
  set(0, 'MarkdownViewInlineCode', { default = true, link = '@markup.raw' })
  set(0, 'MarkdownViewBold', { default = true, bold = true })
  set(0, 'MarkdownViewItalic', { default = true, italic = true })
  set(0, 'MarkdownViewStrike', { default = true, strikethrough = true })
  set(0, 'MarkdownViewLink', { default = true, link = '@markup.link' })
  set(0, 'MarkdownViewChecked', { default = true, fg = '#7ee787' })
  set(0, 'MarkdownViewUnchecked', { default = true, fg = '#8b949e' })
  set(0, 'MarkdownViewTable', { default = true, fg = '#30363d' })
  set(0, 'MarkdownViewTableHeader', { default = true, bold = true })
  set(0, 'MarkdownViewSummary', { default = true, bold = true })
  set(0, 'MarkdownViewImage', { default = true, fg = '#8b949e' })
end

-- ------------------------------------------------------------ pure decisions

--- The text an inline Markdown string shows once drawn: markers hidden, the
--- address of a link dropped, an image replaced by its description.
function M.plain(text)
  local parsed = vim.treesitter.get_string_parser(text, 'markdown_inline')
  parsed:parse(true)
  local hidden = {}
  local function mark(from, to)
    for offset = from, to - 1 do
      hidden[offset] = true
    end
  end
  local function walk(node)
    local kind = node:type()
    local from, to = (select(2, node:start())), (select(2, node:end_()))
    if kind == 'image' then
      for child in node:iter_children() do
        if child:type() ~= 'image_description' then mark((select(2, child:start())), (select(2, child:end_()))) end
      end
    elseif kind == 'inline_link' then
      mark(from, from + 1)
      for child in node:iter_children() do
        if child:type() == ']' then mark((select(2, child:start())), to) end
      end
    elseif kind == 'backslash_escape' then
      mark(from, from + 1)
    elseif kind == 'emphasis_delimiter' or kind == 'code_span_delimiter' or kind == 'hard_line_break' or kind == 'html_tag' then
      mark(from, to)
    end
    for child in node:iter_children() do
      walk(child)
    end
  end
  walk(parsed:trees()[1]:root())
  local out = {}
  for index = 1, #text do
    if not hidden[index - 1] then out[#out + 1] = text:sub(index, index) end
  end
  return trim(table.concat(out))
end

--- The `<details>` blocks of a document, as folds: `{ start, end_, level, open, title }`
--- with 0-based rows. A fold starts at its `<summary>` line, so that the
--- closed fold shows the title; a block that is never closed ends with the file.
function M.folds(lines)
  local out, stack = {}, {}
  local function close(block, last)
    local start = block.open_row
    if block.summary_row and block.summary_row > start then start = block.summary_row end
    if last > start then out[#out + 1] = { start = start, end_ = last, level = #stack + 1, open = block.open, title = block.title or '' } end
  end
  for index, line in ipairs(lines) do
    local rest = line:match '^%s*(.*)$'
    if rest:match '^<details%f[^%w-]' then
      local attrs, same = rest:match '^<details([^>]*)>'
      stack[#stack + 1] = { open_row = index - 1, open = (attrs or ''):match '%f[%w]open%f[%W]' ~= nil }
      if rest:match '^<details[^>]*>%s*<summary%f[^%w-]' then
        local block = stack[#stack]
        block.summary_row, block.title = index - 1, M.plain(strip_tags(rest:gsub('^<details[^>]*>', '')))
      end
    end
    local top = stack[#stack]
    if top and top.summary_row == nil and rest:match '^<summary%f[^%w-]' then
      top.summary_row, top.title = index - 1, M.plain(strip_tags(rest))
    end
    if rest:match '^</details%s*>' then
      local block = table.remove(stack)
      if block then close(block, index - 1) end
    end
  end
  while #stack > 0 do
    close(table.remove(stack), #lines - 1)
  end
  table.sort(out, function(a, b) return a.start == b.start and a.end_ < b.end_ or a.start < b.start end)
  return out
end

--- Padding of a table whose rows all have the same number of columns.
--- `rows` are the visible texts of the cells, `aligns` the column alignments
--- (`'left'`, `'center'`, `'right'`); returns `{ left, right }` spaces per
--- cell and the width of each column.
function M.table_widths(rows, aligns)
  local widths, pads = {}, {}
  for _, row in ipairs(rows) do
    for column, cell in ipairs(row) do
      widths[column] = math.max(widths[column] or 0, width(cell))
    end
  end
  for index, row in ipairs(rows) do
    pads[index] = {}
    for column, cell in ipairs(row) do
      local size = width(cell)
      local spare = widths[column] - size
      local left = aligns[column] == 'right' and spare or aligns[column] == 'center' and math.floor(spare / 2) or 0
      pads[index][column] = { left, spare - left }
    end
  end
  return pads, widths
end

-- -------------------------------------------------------------------- drawing

local function hide(bufnr, row, col, end_col)
  if end_col > col then api.nvim_buf_set_extmark(bufnr, ns, row, col, { end_col = end_col, conceal = '' }) end
end

--- The same over several rows.
local function hide_to(bufnr, row, col, end_row, end_col)
  if end_row > row or end_col > col then api.nvim_buf_set_extmark(bufnr, ns, row, col, { end_row = end_row, end_col = end_col, conceal = '' }) end
end

local function hide_line(bufnr, row) return hide(bufnr, row, 0, #api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]) end

local function style(bufnr, row, col, end_row, end_col, group)
  if end_row > row or end_col > col then api.nvim_buf_set_extmark(bufnr, ns, row, col, { end_row = end_row, end_col = end_col, hl_group = group }) end
end

--- The last row of a block: one past the lines of the buffer when the block
--- ends with the file.
local function last_row(bufnr, node) return math.min((select(1, node:end_())), api.nvim_buf_line_count(bufnr) - 1) end

local function virt(bufnr, row, col, chunks) api.nvim_buf_set_extmark(bufnr, ns, row, col, { virt_text = chunks, virt_text_pos = 'inline' }) end

--- Swap each character from `col` to `end_col` for the one at the same place
--- in `by` (a space keeps the character): the drawing keeps the width of the
--- markup, as table rules and quotes have to.
local function replace(bufnr, row, col, end_col, by, group)
  local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  local position, from = col, col + 1
  for out in by:gmatch(UTF8) do
    if position >= end_col then break end
    local _, last = line:find(UTF8, from)
    if not last then break end
    if out ~= ' ' then
      local mark = { end_col = last, conceal = out }
      if group then mark.hl_group = group end
      api.nvim_buf_set_extmark(bufnr, ns, row, position, mark)
    end
    position, from = last, last + 1
  end
end

local function has_parser(language)
  if not language or language == '' then return false end
  local lang = vim.treesitter.language.get_lang(language) or language
  -- language.add() answers nil, not an error, for a language without a parser.
  if parsers[lang] == nil then
    local ok, loaded = pcall(vim.treesitter.language.add, lang)
    parsers[lang] = ok and loaded ~= nil
  end
  return parsers[lang]
end

local function image_label(src) return src:match '([^/]+)$' or 'image' end

--- Markers and tags inside a run of text (`inline` and table cell nodes).
local function inline(ctx, node)
  local bufnr = ctx.bufnr
  local row, col = node:start()
  local lines = api.nvim_buf_get_lines(bufnr, row, (select(1, node:end_())) + 1, false)
  lines[1] = lines[1]:sub(col + 1) -- the run starts at `col` of its first line ...
  local last_col = (select(2, node:end_()))
  lines[#lines] = lines[#lines]:sub(1, last_col) -- ... and ends before the last line does
  local text = table.concat(lines, '\n')
  local parsed = vim.treesitter.get_string_parser(text, 'markdown_inline')
  parsed:parse(true)
  local tags = {} -- open inline tags, waiting for their closing tag

  -- A position inside `text` (row, byte column) -> the same in the buffer.
  local function place(nrow, ncol) return row + nrow, ncol + (nrow == 0 and col or 0) end
  local function box(child)
    local r1, c1 = place(child:start())
    local r2, c2 = place(child:end_())
    return r1, c1, r2, c2
  end

  local function walk(child)
    local kind = child:type()
    local r1, c1, r2, c2 = box(child)
    if kind == 'emphasis_delimiter' or kind == 'code_span_delimiter' or kind == 'hard_line_break' then
      hide(bufnr, r1, c1, c2)
    elseif kind == 'backslash_escape' then
      hide(bufnr, r1, c1, c1 + 1)
    elseif kind == 'emphasis' or kind == 'strong_emphasis' or (kind == 'strikethrough' and child:parent():type() ~= 'strikethrough') then
      local group = kind == 'emphasis' and 'MarkdownViewItalic' or kind == 'strong_emphasis' and 'MarkdownViewBold' or 'MarkdownViewStrike'
      style(bufnr, r1, c1, r2, c2, group)
    elseif kind == 'code_span' then
      style(bufnr, r1, c1, r2, c2, 'MarkdownViewInlineCode')
    elseif kind == 'inline_link' then
      for part in child:iter_children() do
        local kind = part:type()
        if kind == 'link_text' then
          local sr, sc = place(part:start())
          local er, ec = place(part:end_())
          style(bufnr, sr, sc, er, ec, 'MarkdownViewLink')
        elseif kind == ']' then
          -- the text stays; `[` and `](address)` go
          local sr, sc = place(part:start())
          hide(bufnr, r1, c1, c1 + 1)
          hide_to(bufnr, sr, sc, r2, c2)
        end
      end
    elseif kind == 'image' then
      -- a badge (shields.io, a CI badge) is its text; a picture its name
      local label, url = '', nil
      for part in child:iter_children() do
        if part:type() == 'image_description' then label = trim(vim.treesitter.get_node_text(part, text)) end
        if part:type() == 'link_destination' then url = vim.treesitter.get_node_text(part, text) end
      end
      local badge_text = url and require('config.markdown_preview').badge_text(url, label) or nil
      for part in child:iter_children() do
        local sr, sc = place(part:start())
        local er, ec = place(part:end_())
        hide_to(bufnr, sr, sc, er, ec)
      end
      local name = badge_text or (label ~= '' and label or 'image')
      virt(bufnr, r1, c1, { { name, badge_text and 'MarkdownViewInlineCode' or 'MarkdownViewImage' } })
    elseif kind == 'html_tag' then
      local tag = vim.treesitter.get_node_text(child, text)
      local closing, name = tag:match '^<%s*(/?)%s*([%w-]+)'
      hide(bufnr, r1, c1, c2)
      if name == 'img' then
        virt(bufnr, r1, c1, { { image_label(tag:match 'src%s*=%s*["\']([^"\']+)["\']' or 'image'), 'MarkdownViewImage' } })
      elseif closing == '' and INLINE_TAGS[name] then
        tags[#tags + 1] = { name, r2, c2 }
      elseif closing == '/' then
        for index = #tags, 1, -1 do
          if tags[index][1] == name then
            if tags[index][2] == r1 then style(bufnr, r1, tags[index][3], r1, c1, INLINE_TAGS[name]) end
            table.remove(tags, index)
            break
          end
        end
      end
    end
    for grandchild in child:iter_children() do
      walk(grandchild)
    end
  end
  walk(parsed:trees()[1]:root())
  -- The `>` of a quote continued on a later line is not inline Markdown: it
  -- is a child of the buffer's own node, drawn as a bar of the same width.
  for child in node:iter_children() do
    if child:type() == 'block_continuation' then
      local line, column = child:start()
      local marker = api.nvim_buf_get_lines(bufnr, line, line + 1, false)[1]:sub(column + 1, (select(2, child:end_()))):match '^%s*>'
      if marker then
        hide(bufnr, line, column, column + #marker)
        virt(bufnr, line, column, { { (marker:gsub('>', '│')), 'MarkdownViewQuote' } })
      end
    end
  end
end

--- The lines inside a centered container (`<div align="center">`,
--- `<p align="center">`) that have text: 0-based rows.
function M.centered(lines)
  local out, depth, self = {}, 0, false
  for index, line in ipairs(lines) do
    local plain = line:gsub('<[^>]*>', '')
    local inside = depth > 0
    for tag in line:gmatch '<[^>]*>' do
      if tag:match '^</' then
        depth = math.max(0, depth - 1)
      elseif tag:match 'align%s*=%s*["\']center["\']' then
        depth, inside = depth + 1, true
      end
    end
    -- (a container opened and closed on the same line counts)
    local closes = select(2, line:gsub('</', '')) > 0 and depth == 0 and inside
    if (inside and (depth > 0 or closes)) and plain:match '[^%s]' then out[#out + 1] = index - 1 end
  end
  return out
end

local function bullet(ctx, node) return replace(ctx.bufnr, node:start(), select(2, node:start()), (select(2, node:end_())), '• ') end

local BLOCK = {
  atx_heading = function(ctx, node)
    local bufnr, level = ctx.bufnr, 2
    for child in node:iter_children() do
      local marker = child:type():match '^atx_h(%d)_marker$'
      if marker then
        level = tonumber(marker)
        hide(bufnr, child:start(), select(2, child:start()), (select(2, child:end_())))
      elseif child:type() == 'inline' then
        local row, col = child:start()
        style(bufnr, row, col, row, (select(2, child:end_())), 'MarkdownViewH' .. level)
        if level == 1 then
          -- the heading and the spaces before it: the padding goes at the
          -- start of the heading, right after the marker that is hidden
          local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
          local raw = line:sub(col + 1, (select(2, child:end_())))
          ctx.h1[#ctx.h1 + 1] = { row = row, col = col, width = width(M.plain(raw)) + #(raw:match '^%s*' or '') }
        end
      end
    end
  end,

  setext_heading = function(ctx, node)
    local level = 2
    for child in node:iter_children() do
      local kind = child:type()
      if kind:match '^setext_h%d_underline$' then level = tonumber(kind:match '%d') end
    end
    for child in node:iter_children() do
      local row, col = child:start()
      if child:type() == 'paragraph' then style(ctx.bufnr, row, col, row, (select(2, child:end_())), 'MarkdownViewH' .. level) end
      if child:type():match '_underline$' then hide_line(ctx.bufnr, row) end
    end
  end,

  thematic_break = function(ctx, node) ctx.rules[#ctx.rules + 1] = node:start() end,

  link_reference_definition = function(ctx, node)
    for row = node:start(), last_row(ctx.bufnr, node) do
      hide_line(ctx.bufnr, row)
    end
  end,

  block_quote = function(ctx, node)
    local row, col = node:start()
    style(ctx.bufnr, row, col, (select(1, node:end_())), (select(2, node:end_())), 'MarkdownViewQuote')
  end,

  ['|'] = function(ctx, node)
    if node:parent():type():match '^pipe_table_' then
      replace(ctx.bufnr, node:start(), select(2, node:start()), (select(2, node:end_())), '│', 'MarkdownViewTable')
    end
  end,

  block_quote_marker = function(ctx, node) replace(ctx.bufnr, node:start(), select(2, node:start()), (select(2, node:end_())), '│ ', 'MarkdownViewQuote') end,

  list_marker_minus = bullet,
  list_marker_plus = bullet,
  list_marker_star = bullet,

  task_list_marker_checked = function(ctx, node)
    replace(ctx.bufnr, node:start(), select(2, node:start()), (select(2, node:end_())), '✔  ', 'MarkdownViewChecked')
  end,
  task_list_marker_unchecked = function(ctx, node)
    replace(ctx.bufnr, node:start(), select(2, node:start()), (select(2, node:end_())), '☐  ', 'MarkdownViewUnchecked')
  end,

  html_block = function(ctx, node)
    local bufnr = ctx.bufnr
    local summary
    local first, last = node:start(), last_row(ctx.bufnr, node)
    for row = first, last do
      local line = api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
      for at, tag in line:gmatch '()(<[^>]*>)' do
        local col = at - 1
        hide(bufnr, row, col, col + #tag)
        local closing, name = tag:match '^<%s*(/?)%s*([%w-]+)'
        if name == 'img' then
          virt(bufnr, row, col, { { image_label(tag:match 'src%s*=%s*["\']([^"\']+)["\']' or 'image'), 'MarkdownViewImage' } })
        elseif closing == '' and name:match '^h%d$' then
          -- `<h1 align="center">title</h1>`: a heading, its tags hidden
          local end_ = line:find('</' .. name .. '>', at + 1, true)
          if end_ then style(bufnr, row, col + #tag, row, end_ - 1, 'MarkdownViewH' .. tonumber(name:sub(2))) end
        elseif name == 'summary' then
          if closing == '' then
            summary = { row, col + #tag }
          elseif summary then
            style(bufnr, summary[1], summary[2], row, col, 'MarkdownViewSummary')
            summary = nil
          end
        end
      end
    end
  end,

  fenced_code_block = function(ctx, node)
    local bufnr, opening, closing, language = ctx.bufnr, nil, nil, ''
    for child in node:iter_children() do
      local kind = child:type()
      local row, col = child:start()
      if kind == 'fenced_code_block_delimiter' then
        hide(bufnr, row, col, (select(2, child:end_())))
        opening, closing = opening or row, row
      elseif kind == 'info_string' then
        language = trim(vim.treesitter.get_node_text(child, bufnr):gsub('[^%w%+%.%-]', ''))
      elseif kind == 'code_fence_content' and not has_parser(language) then
        -- Without a parser for the language the block is shaded instead of coloured.
        for line = row, last_row(bufnr, child) do
          style(bufnr, line, 0, line, #api.nvim_buf_get_lines(bufnr, line, line + 1, false)[1], 'MarkdownViewCode')
        end
      end
    end
    if opening then ctx.fences[#ctx.fences + 1] = { opening, closing, language } end
  end,

  pipe_table = function(ctx, node)
    local bufnr, rows, header, delimiter = ctx.bufnr, {}, nil, nil
    for child in node:iter_children() do
      local kind = child:type()
      if kind == 'pipe_table_header' then
        header = child
      elseif kind == 'pipe_table_delimiter_row' then
        delimiter = child
      elseif kind == 'pipe_table_row' then
        rows[#rows + 1] = child
      end
    end
    if not header or not delimiter then return end
    table.insert(rows, 1, header)

    -- The alignment of each column comes from its delimiter cell, which is
    -- drawn as a rule of the same width: `:--` becomes `├──`, `--:` `──┤`.
    local aligns = {}
    for column, cell in ipairs(delimiter:named_children()) do
      local raw = vim.treesitter.get_node_text(cell, bufnr)
      local text = trim(raw)
      local left, right = text:match '^:', text:match ':$'
      aligns[column] = left and right and 'center' or right and 'right' or 'left'
      local rule = {}
      for index = 1, #text do
        local char = text:sub(index, index)
        rule[#rule + 1] = char == '-' and '─' or char == ':' and (index == 1 and '├' or '┤') or char
      end
      replace(
        bufnr,
        cell:start(),
        select(2, cell:start()),
        (select(2, cell:end_())),
        (raw:match '^%s*' or '') .. table.concat(rule) .. (raw:match '%s*$' or ''),
        'MarkdownViewTable'
      )
    end

    local texts = {}
    for index, row in ipairs(rows) do
      texts[index] = {}
      for _, cell in ipairs(row:named_children()) do
        if cell:type() == 'pipe_table_cell' then texts[index][#texts[index] + 1] = M.plain(trim(vim.treesitter.get_node_text(cell, bufnr))) end
      end
    end
    local pads = M.table_widths(texts, aligns)
    for index, row in ipairs(rows) do
      local count = 0
      for _, cell in ipairs(row:named_children()) do
        if cell:type() == 'pipe_table_cell' then
          count = count + 1
          local pad = pads[index][count]
          if pad then
            local raw = vim.treesitter.get_node_text(cell, bufnr)
            local line, column = cell:start()
            -- the text of the cell, without the spaces that separate it from the pipes
            local from = column + #(raw:match '^%s*' or '')
            local to = (select(2, cell:end_())) - #(raw:match '%s*$' or '')
            if pad[1] > 0 then virt(bufnr, line, from, { { string.rep(' ', pad[1]) } }) end
            if pad[2] > 0 then virt(bufnr, line, to, { { string.rep(' ', pad[2]) } }) end
            if index == 1 then style(bufnr, line, from, line, to, 'MarkdownViewTableHeader') end
          end
        end
      end
    end
  end,
}

-- The parts that span a window are drawn in the window's own namespace, so
-- that each window sees its own drawing.
local function window_ns(win)
  local ok, current = pcall(api.nvim_win_get_var, win, 'ns')
  if not ok or type(current) ~= 'number' then
    current = api.nvim_create_namespace('markdown_view_' .. win)
    pcall(function() vim.w[win].ns = current end)
  end
  return current
end

local function draw(bufnr, windows)
  local s = state[bufnr] or { windows = {}, closed = {} }
  state[bufnr] = s
  local ctx = { bufnr = bufnr, h1 = {}, rules = {}, fences = {} }
  local parser = vim.treesitter.get_parser(bufnr, 'markdown')
  parser:parse(true)
  local function visit(node)
    local kind = node:type()
    if kind == 'fenced_code_block' then return BLOCK.fenced_code_block(ctx, node) end
    if kind == 'inline' or kind == 'pipe_table_cell' then return inline(ctx, node) end
    local handler = BLOCK[kind]
    if handler then handler(ctx, node) end
    for child in node:iter_children() do
      visit(child)
    end
  end
  visit(parser:trees()[1]:root())
  for _, row in ipairs(ctx.rules) do
    hide_line(bufnr, row)
  end

  for win, columns in pairs(windows) do
    local wns = window_ns(win)
    api.nvim_buf_clear_namespace(bufnr, wns, 0, -1)
    s.windows[win] = wns
    -- A line of the window's width: the chunks, then a rule up to the edge.
    local function wide(row, col, chunks)
      local used = 0
      for _, chunk in ipairs(chunks) do
        used = used + width(chunk[1])
      end
      if columns > used then chunks[#chunks + 1] = { string.rep('─', columns - used), 'MarkdownViewRule' } end
      api.nvim_buf_set_extmark(bufnr, wns, row, col, { virt_text = chunks, virt_text_pos = 'inline' })
    end
    for _, row in ipairs(ctx.rules) do
      wide(row, 0, { { '─', 'MarkdownViewRule' } })
    end
    for _, fence in ipairs(ctx.fences) do
      wide(fence[1], 0, { { '┌─ ', 'MarkdownViewRule' }, { fence[3], 'Title' }, { ' ', 'MarkdownViewRule' } })
      wide(fence[2], 0, { { '└', 'MarkdownViewRule' } })
    end
    -- the lines of `<div align="center">…</div>`: centred like its title
    local lines = api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local headings = {}
    for _, h1 in ipairs(ctx.h1) do
      headings[h1.row] = true
    end
    for _, row in ipairs(M.centered(lines)) do
      if not headings[row] then
        local w = width(M.plain(lines[row + 1]))
        local pad = math.floor(math.max(0, columns - w) / 2)
        -- after the markup hidden at the start of the line, if any
        local at = 0
        for _, mark in ipairs(api.nvim_buf_get_extmarks(bufnr, ns, { row, 0 }, { row, 1 }, { overlap = true, details = true })) do
          if mark[4] and mark[4].conceal ~= nil and mark[3] > at then at = mark[3] end
        end
        if pad > 0 then api.nvim_buf_set_extmark(bufnr, wns, row, at, { virt_text = { { string.rep(' ', pad) } }, virt_text_pos = 'inline' }) end
      end
    end
    for _, h1 in ipairs(ctx.h1) do
      local pad = math.floor(math.max(0, columns - h1.width) / 2)
      if pad > 0 then api.nvim_buf_set_extmark(bufnr, wns, h1.row, h1.col, { virt_text = { { string.rep(' ', pad) } }, virt_text_pos = 'inline' }) end
    end
  end
end

-- --------------------------------------------------------------------- folds

local function fold_map(bufnr)
  local s = state[bufnr]
  if not s or s.tick ~= api.nvim_buf_get_changedtick(bufnr) then
    s = s or { windows = {}, closed = {} }
    state[bufnr] = s
    s.tick = api.nvim_buf_get_changedtick(bufnr)
    s.folds = M.folds(api.nvim_buf_get_lines(bufnr, 0, -1, false))
    s.by_line = {}
    for _, fold in ipairs(s.folds) do
      for row = fold.start, fold.end_ do
        local cell = s.by_line[row] or { level = 0 }
        cell.level = math.max(cell.level, fold.level)
        s.by_line[row] = cell
      end
    end
  end
  return s
end

--- `foldexpr` for Markdown buffers without nvim-ufo: the depth of each line
--- in the `<details>` blocks, `>`/`<` where a fold starts or ends.
function M.foldexpr()
  local bufnr, lnum = api.nvim_get_current_buf(), vim.v.lnum
  if not api.nvim_buf_is_valid(bufnr) or not prose(bufnr) then return 0 end
  local by_line = fold_map(bufnr).by_line
  local here, before = by_line[lnum - 1], by_line[lnum - 2]
  local level, previous = here and here.level or 0, before and before.level or 0
  if level > previous then return '>' .. level end
  if level < previous then return '<' .. level end
  return level
end

function M.foldtext()
  local first, last = vim.v.foldstart, vim.v.foldend
  local title = strip_tags(api.nvim_buf_get_lines(0, first - 1, first, false)[1] or '')
  if title == '' then title = 'details' end
  return ('▸ %s  (%d lines)'):format(title, last - first)
end

--- Folding ranges in nvim-ufo's shape (`provider_selector` returns this
--- function for Markdown). Only blocks closed by default carry a kind, so
--- that `close_fold_kinds_for_ft` closes those and nothing else.
function M.ufo_folds(bufnr)
  local out = {}
  for _, fold in ipairs(fold_map(bufnr or api.nvim_get_current_buf()).folds) do
    local range = { startLine = fold.start, endLine = fold.end_ }
    if not fold.open then range.kind = 'details' end
    out[#out + 1] = range
  end
  return out
end

-- Without nvim-ufo the blocks closed by default are closed once per window;
-- a fold the reader opens is never closed again by a re-render.
local function close_default(bufnr)
  local s = state[bufnr]
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    if vim.wo[win].foldexpr == FOLD_EXPR then
      local view = api.nvim_win_call(win, vim.fn.winsaveview)
      api.nvim_win_call(win, function()
        for _, fold in ipairs(s.folds) do
          if fold.open and vim.fn.foldclosed(fold.start + 1) ~= -1 then vim.cmd(('normal! %dGzo'):format(fold.start + 1)) end
        end
        -- Innermost first: `zc` closes the open folds around the block too.
        for index = #s.folds, 1, -1 do
          local fold = s.folds[index]
          if not s.closed[index] then
            s.closed[index] = true
            if not fold.open and vim.fn.foldclosed(fold.start + 1) == -1 then vim.cmd(('normal! %dGzc'):format(fold.start + 1)) end
          end
        end
      end)
      api.nvim_win_call(win, function() vim.fn.winrestview(view) end)
    end
  end
end

-- --------------------------------------------------------------- window setup

--- Window options of a Markdown buffer: the markup is concealed, and without
--- nvim-ufo the folds come from `foldexpr`. A window that leaves Markdown for
--- another file type gets the global values back.
function M.window_options(bufnr)
  local win = api.nvim_get_current_win()
  if renderable(bufnr) then
    vim.wo[win].conceallevel = 2
    vim.wo[win].concealcursor = 'nicv' -- concealed on the cursor line too (the drawing is not duplicated)
    vim.wo[win].linebreak = true -- wrapped at words, not inside them
    vim.w[win].markdown_view = true
    if not has_ufo() then
      vim.wo[win].foldmethod = 'expr'
      vim.wo[win].foldexpr = FOLD_EXPR
      vim.wo[win].foldtext = FOLD_TEXT
      vim.wo[win].foldenable = true
    end
  elseif vim.w[win].markdown_view then
    vim.wo[win].linebreak = vim.go.linebreak
    vim.wo[win].conceallevel, vim.wo[win].concealcursor = vim.go.conceallevel, vim.go.concealcursor
    if vim.wo[win].foldexpr == FOLD_EXPR then
      vim.wo[win].foldmethod, vim.wo[win].foldexpr, vim.wo[win].foldtext = vim.go.foldmethod, vim.go.foldexpr, vim.go.foldtext
    end
    vim.w[win].markdown_view = nil
  end
end

-- -------------------------------------------------------------------- public

function M.clear(bufnr)
  bufnr = bufnr or api.nvim_get_current_buf()
  if not api.nvim_buf_is_valid(bufnr) then return end
  api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local s = state[bufnr]
  if s then
    for _, wns in pairs(s.windows) do
      pcall(api.nvim_buf_clear_namespace, bufnr, wns, 0, -1)
    end
    s.windows = {}
  end
end

function M.render(bufnr)
  bufnr = bufnr or api.nvim_get_current_buf()
  if not renderable(bufnr) then return end
  M.clear(bufnr)
  local windows = {}
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    windows[win] = vim.fn.getwininfo(win)[1].width
  end
  if vim.treesitter.highlighter.active[bufnr] == nil then pcall(vim.treesitter.start, bufnr, 'markdown') end
  local ok, err = xpcall(draw, debug.traceback, bufnr, windows)
  if not ok then
    vim.notify('markdown_view: ' .. tostring(err), vim.log.levels.WARN)
    return
  end
  fold_map(bufnr)
  if not has_ufo() then close_default(bufnr) end
end

function M.setup()
  M.highlights()
  local group = api.nvim_create_augroup('markdown-view', { clear = true })
  local pending = {}
  -- Coalesce bursts of events: one render per buffer per tick, and none while
  -- the buffer is being edited in insert mode (it is drawn again on leave).
  local function schedule(bufnr)
    pending[bufnr] = true
    vim.schedule(function()
      if not pending[bufnr] then return end
      pending[bufnr] = nil
      if api.nvim_get_current_buf() ~= bufnr or not vim.startswith(vim.fn.mode(), 'i') then M.render(bufnr) end
    end)
  end
  local function if_prose(bufnr, fn)
    if api.nvim_buf_is_valid(bufnr) and renderable(bufnr) then fn(bufnr) end
  end
  api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = { 'markdown', 'quarto', 'rmd' },
    callback = function(args)
      M.window_options(args.buf)
      schedule(args.buf)
    end,
  })
  api.nvim_create_autocmd('BufWinEnter', { group = group, callback = function(args) M.window_options(args.buf) end })
  api.nvim_create_autocmd({ 'TextChanged', 'BufWritePost', 'InsertLeave' }, {
    group = group,
    callback = function(args) if_prose(args.buf, schedule) end,
  })
  api.nvim_create_autocmd('InsertEnter', { group = group, callback = function(args) if_prose(args.buf, M.clear) end })
  api.nvim_create_autocmd({ 'WinResized', 'VimResized' }, {
    group = group,
    callback = function()
      for bufnr in pairs(state) do
        if renderable(bufnr) then schedule(bufnr) end
      end
    end,
  })
  api.nvim_create_autocmd('BufWipeout', { group = group, callback = function(args) state[args.buf] = nil end })
end

return M
