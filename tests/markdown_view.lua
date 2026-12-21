-- config/markdown_view.lua: Markdown drawn in the buffer with extmarks only.
return function(test, eq)
  local api = vim.api
  local M = require 'config.markdown_view'
  local ns = api.nvim_create_namespace 'markdown_view'
  M.setup()

  local function marks(buf, row)
    local out = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if mark[2] == row then out[#out + 1] = { col = mark[3], detail = mark[4] } end
    end
    return out
  end
  local function concealed(buf, row)
    local out = {}
    for _, mark in ipairs(marks(buf, row)) do
      if mark.detail.conceal then out[mark.col] = mark.detail.conceal end
    end
    return out
  end
  local function virt_text(buf, row, col)
    for _, mark in ipairs(marks(buf, row)) do
      if mark.col == col and mark.detail.virt_text then return mark.detail.virt_text end
    end
  end
  local function highlighted(buf, row)
    local out = {}
    for _, mark in ipairs(marks(buf, row)) do
      if mark.detail.hl_group then
        out[mark.detail.hl_group] = out[mark.detail.hl_group] or {}
        table.insert(out[mark.detail.hl_group], { mark.col, mark.detail.end_col })
      end
    end
    return out
  end
  local function markdown(lines)
    local buf = api.nvim_get_current_buf()
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].filetype = 'markdown'
    M.window_options(buf)
    M.render(buf)
    return buf
  end

  test('plain() shows the text of inline Markdown without its markup', function()
    eq(M.plain 'a **b** and *c*', 'a b and c')
    eq(M.plain '`code` ~~gone~~', 'code gone')
    eq(M.plain 'see [the docs](http://x "title")', 'see the docs')
    eq(M.plain '![a logo](docs/icon.svg "x")', 'a logo')
    eq(M.plain '<b>bold</b> <kbd>Esc</kbd> <img src="a.png">', 'bold Esc')
    eq(M.plain 'line  \nnext', 'line  \nnext')
    eq(M.plain 'a\\|b', 'a|b')
  end)

  test('folds(): <details> blocks, where the closed fold shows its title', function()
    local folds = M.folds {
      'intro',
      '<details>',
      '<summary>**Usage**</summary>',
      'text',
      '<details open>',
      '<summary>Nested</summary>',
      'inner',
      '</details>',
      '</details>',
      '<details><summary>One line</summary>',
      'never closed',
    }
    eq(folds[1], { start = 2, end_ = 8, level = 1, open = false, title = 'Usage' })
    eq(folds[2], { start = 5, end_ = 7, level = 2, open = true, title = 'Nested' })
    eq(folds[3], { start = 9, end_ = 10, level = 1, open = false, title = 'One line' })
    -- `opened` is not `open`
    eq(M.folds({ '<details opened>', 'a', '</details>' })[1].open, false)
  end)

  test('table_widths(): every column as wide as its widest cell, by alignment', function()
    local pads, widths = M.table_widths({ { 'a', 'xyz' }, { 'longer', '1' }, { '22', 'ab' } }, { 'center', 'right' })
    eq(widths, { 6, 3 })
    eq(pads, { { { 2, 3 }, { 0, 0 } }, { { 0, 0 }, { 2, 0 } }, { { 2, 2 }, { 1, 0 } } })
  end)

  test('The markup is concealed and the text styled, inline and block', function()
    local buf = markdown {
      '# Title',
      '',
      'Some **bold** *it* `code` ~~s~~ [link](http://x "t") ![alt](a/b.png) <b>bt</b> <img src="docs/i.svg">',
      '',
      '> quote',
      '> more',
      '',
      '- [x] done',
      '- [ ] todo',
      '',
      '---',
      '',
      '[ref]: http://example.com',
    }
    eq(concealed(buf, 0), { [0] = '' })
    eq(highlighted(buf, 0).MarkdownViewH1, { { 2, 7 } })
    local line = highlighted(buf, 2)
    eq(line.MarkdownViewBold, { { 5, 13 }, { 72, 74 } })
    eq(line.MarkdownViewItalic, { { 14, 18 } })
    eq(line.MarkdownViewInlineCode, { { 19, 25 } })
    eq(line.MarkdownViewStrike, { { 26, 31 } })
    eq(line.MarkdownViewLink, { { 33, 37 } })
    -- the markers of `**bold**`
    for _, col in ipairs { 5, 6, 11, 12 } do
      eq(concealed(buf, 2)[col], '')
    end
    -- `[link](… "t")`: the address is hidden
    eq(concealed(buf, 2)[32], '')
    eq(concealed(buf, 2)[37], '')
    -- `![alt](…)`: the description is the name of the picture, the rest is hidden
    eq(concealed(buf, 2)[53], '')
    eq(concealed(buf, 2)[54], '')
    eq(concealed(buf, 2)[58], '')
    eq(virt_text(buf, 2, 53), { { 'alt', 'MarkdownViewImage' } })
    eq(concealed(buf, 2)[69], '') -- `<b>`
    eq(virt_text(buf, 2, 79), { { 'i.svg', 'MarkdownViewImage' } })
    -- quotes, bullets, task lists
    eq(concealed(buf, 4), { [0] = '│' })
    eq(concealed(buf, 5), { [0] = '' })
    eq(virt_text(buf, 5, 0), { { '│', 'MarkdownViewQuote' } })
    eq(highlighted(buf, 4).MarkdownViewQuote[1][1], 0)
    eq(concealed(buf, 7), { [0] = '•', [2] = '✔' })
    eq(highlighted(buf, 7).MarkdownViewChecked, { { 2, 3 } })
    eq(concealed(buf, 8), { [0] = '•', [2] = '☐' })
    eq(highlighted(buf, 8).MarkdownViewUnchecked, { { 2, 3 } })
    -- a rule and a link definition leave nothing of the markup
    eq(concealed(buf, 10), { [0] = '' })
    eq(concealed(buf, 12), { [0] = '' })
  end)

  test('Tables: the pipes and dashes are drawn as rules, the cells aligned', function()
    local buf = markdown {
      '| a | bb |',
      '|---|:-:|',
      '| 1 | ccc |',
    }
    eq(concealed(buf, 0), { [0] = '│', [4] = '│', [9] = '│' })
    eq(concealed(buf, 1), { [0] = '│', [1] = '─', [2] = '─', [3] = '─', [4] = '│', [5] = '├', [6] = '─', [7] = '┤', [8] = '│' })
    eq(highlighted(buf, 0).MarkdownViewTableHeader, { { 2, 3 }, { 6, 8 } })
    -- the centre-aligned column is as wide as `ccc`: `bb` gets a space after it
    eq(virt_text(buf, 0, 6), nil)
    eq(virt_text(buf, 0, 8), { { ' ' } })
    eq(virt_text(buf, 2, 10), nil)
  end)

  test('Code blocks: a frame of the window width; shaded only without a parser', function()
    local buf = markdown { '```lua', 'local x = 1', '```', '', '```nope', 'x', '```' }
    eq(concealed(buf, 0), { [0] = '' })
    eq(vim.tbl_get(marks(buf, 0)[1], 'detail', 'end_col'), 3)
    eq(highlighted(buf, 1), {})
    eq(highlighted(buf, 5).MarkdownViewCode, { { 0, 1 } })
    local win = api.nvim_get_current_win()
    local frame = api.nvim_buf_get_extmarks(buf, vim.w[win].ns, 0, -1, { details = true })
    eq(#frame, 4)
    eq(frame[1][4].virt_text[2], { 'lua', 'Title' })
    eq(vim.fn.strdisplaywidth(table.concat(vim.tbl_map(function(chunk) return chunk[1] end, frame[1][4].virt_text))), vim.fn.winwidth(win))
  end)

  test('HTML blocks: tags concealed, the summary styled, blocks folded by default', function()
    local buf = markdown {
      'before',
      '<details open>',
      '<summary>**Show**</summary>',
      'hidden',
      '</details>',
      '<details>',
      '<summary>More</summary>',
      'hidden too',
      '</details>',
      'after',
    }
    eq(concealed(buf, 2), { [0] = '', [17] = '' })
    eq(highlighted(buf, 2).MarkdownViewSummary, { { 9, 17 } })
    eq(M.ufo_folds(buf), { { startLine = 2, endLine = 4, kind = nil }, { startLine = 6, endLine = 8, kind = 'details' } })
    -- Without nvim-ufo the window folds by `foldexpr` and closed the default-closed block
    eq(vim.wo.foldmethod, 'expr')
    eq(vim.fn.foldclosed(3), -1) -- `<details open>` stays open
    eq(vim.fn.foldclosed(7), 7) -- without `open` it is closed
    -- A fold the reader opens stays open across a re-render
    vim.cmd 'normal! 7Gzo'
    eq(vim.fn.foldclosed(7), -1)
    M.render(buf)
    eq(vim.fn.foldclosed(7), -1)
  end)

  test('Window options follow the file type in and out of Markdown', function()
    local buf = markdown { 'text' }
    eq(vim.wo.conceallevel, 2)
    eq(vim.wo.foldmethod, 'expr')
    vim.bo[buf].filetype = 'lua'
    M.window_options(buf)
    eq(vim.wo.conceallevel, vim.go.conceallevel)
    eq(vim.wo.foldmethod, vim.go.foldmethod)
    eq(vim.wo.foldexpr, vim.go.foldexpr)
  end)

  test('centered(): the text lines inside a centered container', function()
    local rows = M.centered {
      '<div align="center">',
      '',
      '<img src="icon.svg" width="88">',
      '',
      '<h1 align="center">Title</h1>',
      'English · Italiano',
      '</div>',
      '',
      'outside',
      '<p align="center">![CI](badge.svg)</p>',
    }
    eq(rows, { 4, 5, 9 })
    eq(M.centered { 'plain', 'text' }, {})
    eq(require('config.markdown_preview').badge_text('https://img.shields.io/badge/version-0.9.0-blue', ''), 'version · 0.9.0')
    eq(require('config.markdown_preview').badge_text('https://img.shields.io/badge/license-GPL--3.0--only-yellow', ''), 'license · GPL-3.0-only')
    eq(require('config.markdown_preview').badge_text('https://ci.example/badge.svg', 'CI'), 'CI')
    eq(require('config.markdown_preview').badge_text('docs/icon.svg', 'logo'), nil)
  end)
end
