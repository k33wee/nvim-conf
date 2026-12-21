-- config/markdown_preview.lua: the document as the page shows it.
return function(test, eq)
  local M = require 'config.markdown_preview'

  local source = {
    '<div align="center">',
    '',
    '<img src="docs/icon.svg" width="128" alt="icon">',
    '',
    '<h1 align="center">anime-levisione</h1>',
    '',
    '<p align="center">',
    '  <a href="x">![CI](https://img.shields.io/github/actions/workflow/status/o/r/ci.yml?branch=main&label=CI)</a>',
    '  ![version](https://img.shields.io/badge/version-0.9.0-blue)',
    '  ![license](https://img.shields.io/badge/license-GPL--3.0--only-yellow)',
    '</p>',
    '',
    '<p align="center"><em>English · Italiano</em></p>',
    '',
    '</div>',
    '',
    'A keyboard-first anime browser for **desktop terminals**, a `desktop GUI` and <kbd>Android</kbd>, all on one Rust core.',
    'Search AnimeWorld, and track your watchlist,',
    'download episodes for offline playback.',
    '',
    '![screenshot](docs/demo.png "title")',
    '',
    '*Screenshots use synthetic sample titles.*',
    '',
    '---',
    '',
    '## Features',
    '',
    '- one thing that is quite long and needs to be wrapped because it goes over the width of the page for sure',
    '- two',
    '  continued',
    '',
    '> quoted text',
    '',
    '```lua',
    'local x = 1 -- code',
    '```',
    '',
    '<details><summary>Install</summary>',
    'hidden',
    '</details>',
  }

  test('normalize(): the page as Markdown, 70 cells wide', function()
    local page = M.normalize(source, 70, '/repo')
    local at = {}
    for index, line in ipairs(page) do
      at[line] = index
    end
    -- the layout HTML is gone, what it asked for stays
    eq(at['<img src="/repo/docs/icon.svg" width="128" alt="icon">'] ~= nil, true)
    eq(at['# anime-levisione'] ~= nil, true)
    eq(at['CI  version · 0.9.0  license · GPL-3.0-only'] ~= nil, true)
    -- (with where to put the colours)
    local lines, badges = M.normalize(source, 70, '/repo')
    eq(#badges, 3)
    eq(
      { badges[2].line, badges[2].col, badges[2].label, badges[2].message, badges[2].colour },
      { at['CI  version · 0.9.0  license · GPL-3.0-only'], 6, 'version', '0.9.0', '#007ec6' }
    )
    eq(badges[3].colour, '#dfb317')
    eq(badges[1].colour, nil)
    eq(at['*English · Italiano*'] ~= nil, true)
    eq(at['![](/repo/docs/demo.png)'] ~= nil, true)
    eq(at['---'] ~= nil, true)
    eq(at['## Features'] ~= nil, true)
    eq(at['**Install**'] ~= nil, true)
    -- the code block is kept as it is, the paragraph after <details> too
    eq(at['local x = 1 -- code'] ~= nil, true)
    eq(at['hidden'] ~= nil, true)
    for _, line in ipairs(page) do
      eq(line:match '^%s*<' == nil or vim.startswith(line, '<img'), true)
      eq(line:match '^%s*<' ~= nil or #line <= 70, true)
    end
    -- the paragraph: wrapped, the tags as Markdown
    local joined = {}
    local start = 1
    while not page[start]:find 'keyboard%-first' do
      start = start + 1
    end
    for index = start, #page do
      if page[index] == '' then break end
      joined[#joined + 1] = page[index]
    end
    eq(
      table.concat(joined, ' '),
      'A keyboard-first anime browser for **desktop terminals**, a `desktop GUI` and Android, all on one Rust core. Search AnimeWorld, and track your watchlist, download episodes for offline playback.'
    )
    -- a list item: wrapped under its text, the next item follows
    local item = 1
    while not page[item]:match '^%- one thing' do
      item = item + 1
    end
    eq(#page[item] <= 70, true)
    eq(page[item + 1]:match '^  %S' ~= nil, true)
    eq(vim.tbl_contains(page, '- two continued'), true) -- (its indented line joined it)
    eq(at['> quoted text'] ~= nil, true)
    -- no blank line at the start or the end, never two in a row
    eq(page[1] ~= '', true)
    eq(page[#page] ~= '', true)
    for index = 2, #page do
      eq(page[index] == '' and page[index - 1] == '', false)
    end
  end)

  test('normalize(): a narrow page wraps further, nothing is lost', function()
    local wide, narrow = M.normalize(source, 110, '/repo'), M.normalize(source, 30, '/repo')
    eq(#narrow >= #wide, true)
    for _, line in ipairs(narrow) do
      eq(line:match '^%s*[<!`]' ~= nil or #line <= 30, true)
    end
    local chars = function(page)
      local count = 0
      for _, line in ipairs(page) do
        count = count + #line:gsub('%s', '')
      end
      return count
    end
    eq(chars(narrow) >= chars(wide), true)
  end)

  test('normalize(): empty and odd documents', function()
    eq(M.normalize({}, 70, '/repo'), {})
    eq(M.normalize({ '', 'text', '' }, 70, '/repo'), { 'text' })
    -- a fence that is never closed still ends the page
    local page = M.normalize({ '```', 'code' }, 70, '/repo')
    eq(page[#page], '```')
    -- remote pictures and absolute ones are left alone
    local links = vim.tbl_filter(
      function(line) return line ~= '' end,
      M.normalize({ '![x](https://e/x.png)', '![y](/abs/y.png)', '![z](rel/z.png)' }, 70, '/repo')
    )
    table.sort(links)
    eq(links, { '![](/abs/y.png)', '![](/repo/rel/z.png)', '![](https://e/x.png)' })
  end)

  test('the module keeps what the rest of the config calls', function()
    -- (<leader>mp opens the page through `open`, launched in another nvim)
    eq(
      vim.tbl_map(type, { M.open, M.launch, M.toggle, M.page, M.normalize, M.setup, M.sync_file, M.badge_text, M.open_text }),
      { 'function', 'function', 'function', 'function', 'function', 'function', 'function', 'function', 'function' }
    )
    local page = require 'config.markdown_page'
    eq(vim.tbl_map(type, { page.open, page.setup, page.place }), { 'function', 'function', 'function' })
    -- and the key is where the editor sets it
    local media = table.concat(vim.fn.readfile 'lua/config/media.lua', '\n')
    eq(media:find("'n', '<leader>mp', '<cmd>MdPreview<cr>'", 1, true) ~= nil, true)
  end)

  test('normalize(): an indented line starting with a backtick is not a code fence', function()
    -- (the fence is three backticks; `code` in a list item is not)
    local page = M.normalize({ '1. One:', '', '   - Send `x` first,', '     `y` after.', '', '```sh', 'a login', 'a sync', '```', '', 'After.' }, 70)
    eq(page, { '1. One:', '- Send `x` first, `y` after.', '', '```sh', 'a login', 'a sync', '```', '', 'After.' })
  end)
end
