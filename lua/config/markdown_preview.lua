local M = {}

-- The native Markdown preview (`<leader>mp`): a second nvim in half of the
-- kitty window shows the document as a page, with nothing but the config.
--
-- The document is first *normalized* (`normalize`, pure): the HTML that only
-- exists for layout on GitHub (`<div align="center">`, `<p>`, `<img>`, `<h1
-- align="center">`) becomes Markdown, the badge pictures of shields.io
-- become text, paragraphs are wrapped at the width of the page. What is left
-- is a Markdown buffer that config/markdown_view.lua draws (centred title,
-- rules, styles) and in which config/markdown_images.lua draws the pictures.

local api = vim.api
-- (defined below: the autocmds of setup come first in the file)
local page_window, sync_width

local function strip_tags(text)
  text = text:gsub('<br%s*/?>', ' ')
  text = text:gsub('<strong>(.-)</strong>', '**%1**')
  text = text:gsub('<b>(.-)</b>', '**%1**')
  text = text:gsub('<em>(.-)</em>', '*%1*')
  text = text:gsub('<i>(.-)</i>', '*%1*')
  text = text:gsub('<code>(.-)</code>', '`%1`')
  text = text:gsub('<a [^>]*>(.-)</a>', '%1')
  text = text:gsub('<[^>]+>', '')
  return (text:gsub('%s+', ' '):gsub('^%s', ''):gsub('%s$', ''))
end

local COLOURS = {
  brightgreen = '44cc11',
  green = '97ca00',
  yellow = 'dfb317',
  yellowgreen = 'a4a61d',
  orange = 'fe7d37',
  red = 'e05d44',
  blue = '007ec6',
  grey = '555555',
  gray = '555555',
  lightgrey = '9f9f9f',
  lightgray = '9f9f9f',
  purple = '8957e5',
  pink = 'ff69b4',
  success = '44cc11',
  critical = 'e05d44',
  important = 'fe7d37',
  informational = '007ec6',
  inactive = '6e6e6e',
  silver = 'a8a9ad',
  teal = '009688',
}
local function unescape(text)
  return (text:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end))
end

-- `label-message`, where a single dash separates the two and a doubled one is
-- a dash of the text itself (the syntax of shields.io).
local function label_message(text)
  local first, last
  for at = 1, #text - 1 do
    local dash = text:sub(at, at) == '-' and text:sub(at - 1, at - 1) ~= '-' and text:sub(at + 1, at + 1) ~= '-'
    if dash then
      first = first or at
      last = at
    end
  end
  if not first then return unescape((text:gsub('%-%-', '-'))), '', nil end
  local label = unescape((text:sub(1, first - 1):gsub('%-%-', '-')))
  if first == last then return label, '', nil end
  return label, unescape((text:sub(first + 1, last - 1):gsub('%-%-', '-'))), text:sub(last + 1)
end

--- The parts of a badge: `label, message, colour` (the colour as `#rrggbb`,
--- nil for a badge without one), or nil when this is not a badge.
function M.badge_parts(url, alt)
  local name = url:match 'shields%.io/badge/([^/]+)'
  if not name and url:match 'shields%.io' then name = unescape(url:match '[?&]label=([^&]+)' or 'build') end
  if not name and (url:match 'badge' or (alt or ''):match '%-%-?%w') then name = alt or url end
  if not (name and (url:match 'shields%.io' or url:match 'badge' or name:match '%-%-?%w')) then return nil end
  local label, message, colour = label_message(name)
  colour = colour and (COLOURS[colour:lower()] or (colour:match '^%x%x%x%x%x%x$' and colour or nil)) or nil
  return label, message, colour and '#' .. colour or nil
end

function M.badge_text(url, alt)
  local label, message = M.badge_parts(url, alt)
  if not label then return nil end
  return message ~= '' and (label .. ' · ' .. message) or label
end

--- A badge as the page writes it, with what is needed to colour it.
local function badge(url, alt)
  local label, message, colour = M.badge_parts(url, alt)
  if not label then return nil end
  -- plain text: the colours of the page are put on its two halves
  return { text = message ~= '' and (label .. ' · ' .. message) or label, label = label, message = message, colour = colour }
end

--- A code fence: three or more backticks or tildes after the indentation
--- (an indented line that starts with one backtick is not one).
local function is_fence(line) return #(line:match '^%s*(`+)' or '') >= 3 or #(line:match '^%s*(~+)' or '') >= 3 end
local function is_blank(line) return line:match '^%s*$' ~= nil end
local function starts_block(line)
  return is_blank(line)
    or is_fence(line)
    or line:match '^%s*#'
    or line:match '^%s*<?h%d'
    or line:match '^%s*<'
    or line:match '^%s*>'
    or line:match '^%s*([-*+])%s+'
    or line:match '^%s*%d+[.)]%s+'
    or line:match '^%s*|'
    or line:match '^%s*!%[[^]]*%]%([^)]*%)%s*$'
    or line:match '^%s*([-*_])%s*%1%s*%1[%s%1]*$'
end

--- Text cut into lines of at most `width` cells (links and code are not split
--- inside): the first line as it is, the others indented by `indent`.
local function wrap(text, width, indent)
  -- the spaces of a code span do not break the line
  for span in text:gmatch '`[^`]*`' do
    text = text:gsub(span:gsub('%W', '%%%0'), (span:gsub('%s', '\1')))
  end
  local out, line = {}, nil
  indent = indent or ''
  for word in text:gmatch '%S+' do
    local room = width - (line == nil and 0 or #indent)
    if line == nil then
      -- a word too long for a line has one of its own (cut, if even that is not enough)
      while #word > width do
        out[#out + 1] = word:sub(1, width)
        word = word:sub(width + 1)
      end
      line = word
    elseif #line + 1 + #word <= room then
      line = line .. ' ' .. word
    else
      out[#out + 1] = line
      line = nil
      -- (on the following lines the indent takes room)
      while #word > width - #indent do
        out[#out + 1] = word:sub(1, width - #indent)
        word = word:sub(width - #indent + 1)
      end
      line = word
    end
  end
  if line ~= nil then out[#out + 1] = line end
  for index = 2, #out do
    out[index] = indent .. out[index]
  end
  for index, piece in ipairs(out) do
    out[index] = (piece:gsub('\1', ' '))
  end
  return out
end

--- The pictures and badges of a run of text. `dir` makes a local picture
--- absolute; a picture that is alone in its paragraph comes back as a line.
local function inline(text, dir)
  text = strip_tags(text)
  -- badges, alone or side by side: a shields.io address, or the name of the
  -- picture when it is linked ([![license-GPL-3.0-only](…)](…))
  local badges = {}
  for alt, url in text:gmatch '!%[([^]]*)%]%(([^)]-)%)' do
    local item
    -- a shields.io badge from its address, another badge picture from its name
    item = badge(url, alt)
    if item then badges[#badges + 1] = item end
  end
  local naked = text:gsub('%[?!%[[^]]*%]%([^)]*%)]?', '')
  naked = naked:gsub('^%s*%b()%s*$', ''):gsub('%s+', ' ')
  if #badges > 0 and strip_tags(naked) == '' then return nil, badges end
  -- a picture alone
  local picture = text:match '^%s*!%[[^]]*%]%(([^)%s]+)[^)]*%)%s*$'
  if picture and not picture:match 'shields%.io' then return nil, nil, picture end
  -- in text: a badge is its text, a picture its name
  text = text:gsub('!%[[^]]*%]%(([^)]-)%)', function(url)
    local alt = badge(url)
    return alt or url
  end)
  return (text:gsub('^%s', ''):gsub('%s$', ''))
end

--- A table row made only of pictures.
local function row_of_pictures(line)
  local rest = line:gsub('<img[^>]*>', ''):gsub('!%[[^]]*%]%([^)]*%)', '')
  return select(2, line:gsub('<img[^>]*>', '')) + select(2, line:gsub('!%[[^]]*%]%([^)]*%)', '')) >= 2 and rest:match '^%s*|[%s|]*$' ~= nil
end

local function absolute(path, dir)
  if path:match '^%a[%w+.-]*:' or path:match '^/' then return path end
  return dir .. '/' .. path
end

--- The document as the page shows it: Markdown lines at most `width` cells
--- wide, pictures absolute. `dir` is the directory of the source file.
--- Where the buffer of a Markdown file tells the page (another nvim) where
--- its cursor is, so that the page follows it.
function M.sync_file() return (vim.fn.stdpath 'run') .. '/markdown-page-sync' end

local sync_timer

--- `markup`: the badges and the centred blocks as comments for a renderer that
--- draws them (`markdown_page`), else as text.
function M.normalize(lines, width, dir, markup)
  local out, emit, badges = {}, nil, {}
  local centered = false
  -- the line of the file every line of the page comes from
  local origin, source = {}, 0
  local push
  push = function(line)
    emit()
    out[#out + 1] = line
    origin[#origin + 1] = source
  end
  local function blank()
    if #out > 0 and out[#out] ~= '' then push '' end
  end
  local function block(line)
    blank()
    push(line)
    blank()
  end
  -- badges that follow each other (one per line in the source) share rows
  local pending = {}
  emit = function()
    if #pending == 0 then return end
    local items, row = pending, ''
    pending = {}
    blank()
    local line = #out + 1
    if markup then
      local parts = {}
      for _, item in ipairs(items) do
        parts[#parts + 1] = ('<!--badge %s|%s|%s-->'):format(item.label, item.message, item.colour or '')
      end
      out[#out + 1] = table.concat(parts, ' ')
      blank()
      return
    end
    for _, item in ipairs(items) do
      if row ~= '' and #row + 2 + #item.text > width then
        out[#out + 1] = row
        origin[#origin + 1] = source
        origin[#origin + 1] = source
        line, row = line + 1, ''
      end
      row = row .. (row == '' and '' or '  ') .. item.text
      -- where the two halves of the badge are, for the colours of the page
      badges[#badges + 1] = { line = line, col = #row - #item.text + 2, label = item.label, message = item.message, colour = item.colour }
    end
    out[#out + 1] = row
    origin[#origin + 1] = source
    blank()
  end
  local function paragraph(text)
    local plain, badges, picture = inline(text, dir)
    if badges then
      vim.list_extend(pending, badges)
      return
    end
    emit()
    if picture then return block('![](' .. absolute(picture, dir) .. ')') end
    if plain == '' then return end
    blank()
    for _, piece in ipairs(wrap(plain, width)) do
      push(piece)
    end
    blank()
  end

  local index = 1
  local text = {}
  local function flush()
    if #text > 0 then paragraph(table.concat(text, ' ')) end
    text = {}
  end
  while index <= #lines do
    source = index

    local line = lines[index]
    if is_fence(line) then
      flush()
      push ''
      push(line)
      index = index + 1
      while index <= #lines and not is_fence(lines[index]) do
        push(lines[index])
        index = index + 1
      end
      push(lines[index] or '```')
      push ''
    elseif line:match '^%s*<h(%d)[^>]*>(.-)</h%d>%s*$' then
      flush()
      local level, title = line:match '^%s*<h(%d)[^>]*>(.-)</h%d>%s*$'
      block(('#'):rep(tonumber(level)) .. ' ' .. strip_tags(title))
    elseif line:match '<summary>(.-)</summary>' then
      flush()
      block('**' .. strip_tags(select(1, line:match '<summary>(.-)</summary>')) .. '**')
    elseif line:match '^%s*<img[^>]*>' then
      flush()
      local tag = line:match '^%s*(<img[^>]*>)'
      local src = tag:match 'src%s*=%s*["\']([^"\']+)["\']' or ''
      local w = tag:match 'width%s*=%s*["\']?(%d+)'
      local label = tag:match 'alt%s*=%s*["\']([^"\']+)["\']' or vim.fn.fnamemodify(src, ':t')
      block(w and ('<img src="%s" width="%s" alt="%s">'):format(absolute(src, dir), w, label) or ('![' .. label .. '](' .. absolute(src, dir) .. ')'))
    elseif line:match '^%s*<' and not line:match '^%s*!%[' then
      flush()
      local closing = line:match '^%s*</%s*(%a+)'
      if line:match 'align%s*=%s*["\']center["\']' then
        if markup then push '<!--center-->' end
        centered = true
      elseif centered and (closing == 'div' or closing == 'p') then
        if markup then push '<!--/center-->' end
        centered = false
      end
      -- layout only: <div>, <p>, <details>, <br> …; text wrapped in tags stays
      if strip_tags(line) ~= '' then paragraph(line) end
    elseif line:match '^%s*([-*_])%s*%1%s*%1[%s%1]*$' then
      flush()
      blank()
      push '---'
      blank()
    elseif line:match '^%s*#' then
      flush()
      block(vim.trim(line))
    elseif line:match '^%s*>%s?(.*)' then
      flush()
      local quoted = vim.trim(select(1, line:match '^%s*>%s?(.*)'))
      for _, piece in ipairs(wrap('> ' .. quoted, width, '> ')) do
        push(piece)
      end
    elseif line:match '^%s*([-*+])%s+' or line:match '^%s*%d+[.)]%s+' then
      flush()
      local marker, item = line:match '^%s*([-*+])%s+(.*)'
      if not marker then
        marker, item = line:match '^%s*(%d+[.)])%s+(.*)'
      end
      for _, piece in ipairs(wrap(marker .. ' ' .. vim.trim(inline(item) or strip_tags(item)), width, '  ')) do
        push(piece)
      end
    elseif row_of_pictures(line) then
      -- a row of pictures (a table of screenshots): side by side, and the
      -- table it belonged to goes with it
      flush()
      if out[#out]:match '^|[-| :]*|$' and out[#out - 1]:match '^|' and out[#out - 2] == '' then
        out[#out], out[#out - 1], out[#out - 2] = nil, nil, nil
        origin[#origin], origin[#origin - 1], origin[#origin - 2] = nil, nil, nil
      end
      local tags = {}
      for tag in line:gmatch '<img[^>]*>' do
        local src = tag:match [==[src%s*=%s*["']([^"']+)["']]==] or ''
        local w = tag:match [==[width%s*=%s*["']?(%d+)]==]
        local label = tag:match [==[alt%s*=%s*["']([^"']+)["']]==] or vim.fn.fnamemodify(src, ':t')
        tags[#tags + 1] = w and ('<img src="%s" width="%s" alt="%s">'):format(absolute(src, dir), w, label)
          or ('![' .. label .. '](' .. absolute(src, dir) .. ')')
      end
      for alt, path in line:gmatch '!%[([^]]*)%]%(([^)]-)%)' do
        tags[#tags + 1] = '![' .. alt .. '](' .. absolute(path, dir) .. ')'
      end
      block(table.concat(tags, '  '))
    elseif line:match '^%s*|' then
      flush()
      push(vim.trim(line))
    elseif line:match '^%s*!%[[^]]*%]%([^)]*%)%s*$' then
      flush()
      paragraph(line)
    elseif line:match '^%s+%S' and (out[#out]:match '^%s*([-*+])%s+' or out[#out]:match '^%s*%d+[.)]%s+') then
      -- the indented lines of a list item belong to it: the item is wrapped again
      local from = #out
      while from > 1 and out[from]:match '^%s%s+[^ ]' do
        from = from - 1
      end
      local item_lines = { unpack(out, from) }
      for _ = from, #out do
        out[#out] = nil
        origin[#origin] = nil
      end
      local joined = {}
      for _, piece in ipairs(item_lines) do
        joined[#joined + 1] = #joined == 0 and piece or piece:gsub('^%s*', '')
      end
      joined[#joined + 1] = inline(line) or strip_tags(line)
      local whole = table.concat(joined, ' ')
      local marker = whole:match '^([-*+])%s' or whole:match '^(%d+[.)])%s'
      for _, piece in ipairs(wrap(marker .. ' ' .. vim.trim(whole:sub(#marker + 1)), width, '  ')) do
        push(piece)
      end
    elseif is_blank(line) then
      flush()
    else
      text[#text + 1] = line
    end
    index = index + 1
  end
  flush()
  emit()
  while #out > 0 and out[#out] == '' do
    out[#out] = nil
  end
  return out, badges, origin
end

function M.setup()
  -- the page follows the cursor of the file: where it is, for the page to read
  api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'BufWinEnter' }, {
    group = api.nvim_create_augroup('markdown-preview-sync', { clear = true }),
    pattern = { '*.md', '*.markdown', '*.mdx' },
    callback = function(args)
      if vim.bo[args.buf].buftype ~= '' then return end
      local path, lnum = api.nvim_buf_get_name(args.buf), api.nvim_win_get_cursor(0)[1]
      if sync_timer then sync_timer:stop() end
      sync_timer = vim.uv.new_timer()
      sync_timer:start(40, 0, vim.schedule_wrap(function() pcall(vim.fn.writefile, { vim.fn.fnamemodify(path, ':p'), tostring(lnum) }, M.sync_file()) end))
    end,
  })
  -- the preview as wide as this window, when the terminal is resized
  api.nvim_create_autocmd({ 'VimResized', 'WinResized' }, {
    group = api.nvim_create_augroup('markdown-preview-width', { clear = true }),
    callback = function()
      if page_window() then vim.defer_fn(sync_width, 150) end
    end,
  })
  -- A Markdown buffer is plain text to edit: only its long lines wrap at
  -- words. The drawing (`config/markdown_view.lua`, the pictures) is for the
  -- preview only.
  api.nvim_create_autocmd('FileType', {
    group = api.nvim_create_augroup('markdown-preview', { clear = true }),
    pattern = { 'markdown', 'quarto', 'rmd' },
    callback = function(args)
      for _, win in ipairs(vim.fn.win_findbuf(args.buf)) do
        vim.wo[win].linebreak = true
      end
    end,
  })
end

--- The shields.io badges of the page drawn like GitHub does: a dark label,
--- a coloured value.
function M.colour_badges(buf, badges)
  api.nvim_set_hl(0, 'MdPreviewBadgeLabel', { bg = '#555555', fg = '#ffffff', bold = true })
  local ns = api.nvim_create_namespace 'markdown_preview'
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  require('config.markdown_images').clear_inline(buf)
  for index, badge in ipairs(badges or {}) do
    local name = 'MdPreviewBadge' .. index
    local colour = badge.colour or '#6e6e6e'
    local r, g, b = tonumber(colour:sub(2, 3), 16), tonumber(colour:sub(4, 5), 16), tonumber(colour:sub(6, 7), 16)
    api.nvim_set_hl(0, name, { bg = colour, fg = 0.3 * r + 0.6 * g + 0.1 * b > 150 and '#000000' or '#ffffff', bold = true })
    local row, col = badge.line - 1, badge.col - 1
    -- the badge itself, over its text (which stays, to be selected)
    local cols = #badge.label + (badge.message ~= '' and 3 + #badge.message or 0)
    if vim.fn.executable 'mdpage' == 1 then
      local images = require 'config.markdown_images'
      local cell = images.cell_size() or { width = 10, height = 20 }
      local result = vim
        .system({
          'mdpage',
          'badge',
          '--cols',
          tostring(cols),
          '--cell',
          ('%dx%d'):format(cell.width, cell.height),
          '--label',
          badge.label,
          '--message',
          badge.message,
          '--color',
          badge.colour or '#6e6e6e',
          '--font',
          vim.g.markdown_preview_font or 'JetBrainsMono Nerd Font',
        }, { text = false })
        :wait()
      if result.code == 0 then images.add_inline(buf, row, col, cols, result.stdout) end
    end
    api.nvim_buf_set_extmark(buf, ns, row, col, { end_col = col + #badge.label, hl_group = 'MdPreviewBadgeLabel', priority = 200 })
    if badge.message ~= '' then
      api.nvim_buf_set_extmark(buf, ns, row, col + #badge.label, { end_col = col + #badge.label + 3 + #badge.message, hl_group = name, priority = 200 })
    end
  end
end

--- The headings of the page as GitHub draws them: a bigger font, a rule under
--- the first two levels, over their text (which stays, to be selected).
function M.draw_headings(buf, lines)
  if vim.fn.executable 'mdpage' ~= 1 then return end
  local images = require 'config.markdown_images'
  local cell = images.cell_size() or { width = 10, height = 20 }
  local font = vim.g.markdown_preview_font or 'JetBrainsMono Nerd Font'
  local colour = vim.g.markdown_preview_heading or '#f0f6fc'
  -- the page behind the heading: the colour of the theme, else GitHub's dark
  local background = vim.fn.synIDattr(vim.fn.hlID 'Normal', 'bg')
  background = background:match '^#%x%x%x%x%x%x$' and background or (vim.o.background == 'light' and '#ffffff' or '#0d1117')
  local cols = math.max(20, api.nvim_win_get_width(api.nvim_get_current_win()) - 2)
  local ns = api.nvim_create_namespace 'markdown_preview'
  local fence, count = false, 0
  for index, line in ipairs(lines) do
    if line:match '^%s*```' then fence = not fence end
    local hashes, title = line:match '^(#+)%s+(.-)%s*$'
    if not fence and hashes and #hashes >= 2 and count < 60 then
      local level, rows = #hashes, #hashes <= 2 and 2 or 1
      local result = vim
        .system({
          'mdpage',
          'heading',
          '--text',
          title,
          '--level',
          tostring(level),
          '--cols',
          tostring(cols),
          '--rows',
          tostring(rows),
          '--cell',
          ('%dx%d'):format(cell.width, cell.height),
          '--font',
          font,
          '--color',
          colour,
          '--background',
          background,
        }, { text = false })
        :wait()
      if result.code == 0 then
        -- the room over the line
        if rows > 1 then
          local blank = {}
          for _ = 1, rows - 1 do
            blank[#blank + 1] = { { ' ' } }
          end
          api.nvim_buf_set_extmark(buf, ns, index - 1, 0, { virt_lines = blank, virt_lines_above = true })
        end
        images.add_inline(buf, index - 1, 0, cols, result.stdout, rows - 1)
        count = count + 1
      end
    end
  end
end

--- Inside the preview: the file as a page in a scratch buffer, drawn by
--- `config.markdown_view.lua` (the page drawn by mdpage, `markdown_page.lua`,
--- is the one `open` shows).
function M.open_text(path)
  path = vim.fn.fnamemodify(path, ':p')
  local dir = vim.fn.fnamemodify(path, ':h')
  local width = math.max(40, math.min(vim.o.columns - 6, 110))
  local lines, badges = M.normalize(vim.fn.readfile(path), width, dir)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_name(buf, 'preview://' .. path)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local view = require 'config.markdown_view'
  local images = require 'config.markdown_images'
  view.setup()
  images.setup()
  -- a buffer like any other (the view only draws real files), just not listed
  vim.bo[buf].buftype = ''
  vim.bo[buf].buflisted = false
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'markdown'
  vim.b[buf].markdown_dir = dir
  M.colour_badges(buf, badges)
  M.draw_headings(buf, lines)
  local win = api.nvim_get_current_win()
  api.nvim_win_set_buf(win, buf)
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = 'no'
  vim.wo[win].foldcolumn = '0'
  vim.wo[win].wrap = false
  vim.o.laststatus = 0
  vim.o.cmdheight = 0
  vim.keymap.set('n', 'q', '<cmd>qa!<cr>', { buffer = buf, silent = true })
  vim.keymap.set('n', '<esc>', '<cmd>qa!<cr>', { buffer = buf, silent = true })
  -- the page follows the file
  api.nvim_create_autocmd('FocusGained', {
    buffer = buf,
    callback = function()
      if vim.fn.filereadable(path) == 1 then
        vim.bo[buf].modifiable = true
        local lines, badges = M.normalize(vim.fn.readfile(path), width, dir)
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        M.colour_badges(buf, badges)
        vim.bo[buf].modifiable = false
      end
    end,
  })
  vim.cmd 'normal! gg'
end

--- The file as a page for a viewer that reads Markdown but not the layout
--- HTML of GitHub (mdview, mdfried): its lines.
function M.page(path, width, markup)
  local dir = vim.fn.fnamemodify(path, ':h')
  local lines = M.normalize(vim.fn.readfile(path), width or 110, dir, markup)
  -- (Markdown pictures, not the `<img>` the nvim page uses)
  for index, line in ipairs(lines) do
    lines[index] = line:gsub('<img src="([^"]+)" width="(%d+)" alt="([^"]*)">', '![%3](%1)'):gsub('<img src="([^"]+)" alt="([^"]*)">', '![%2](%1)')
  end
  return lines
end

--- From the editor: the preview of a Markdown file in the right half of the
--- kitty window. By default the page is an nvim buffer (`open`): text to
--- select and scroll like any buffer, drawn by `config.markdown_view.lua`,
--- with pictures, SVG logos and badges as `mdpage` makes them
--- (github.com/k33wee/mdpage) on top of it. `vim.g.markdown_preview` picks
--- another: `'mdview'` (github.com/H1rla/markdown-on-kitty: the page as an
--- image, real fonts, not selectable), `'kpdf'` (a browser).
--- The windows of kitty, by id: `columns` and what they are.
local function windows()
  local file = io.popen('kitty @ --to ' .. vim.fn.shellescape(vim.env.KITTY_LISTEN_ON or '') .. ' ls 2>/dev/null')
  if not file then return {} end
  local text = file:read 'a'
  file:close()
  local ok, list = pcall(vim.json.decode, text or '')
  if not ok or type(list) ~= 'table' then return {} end
  local out = {}
  for _, os_window in ipairs(list) do
    for _, tab in ipairs(os_window.tabs or {}) do
      for _, window in ipairs(tab.windows or {}) do
        out[window.id] = window
      end
    end
  end
  return out
end

--- The preview window at the right of this editor window (live: what kitty
--- says), else where it was written when it was opened.
page_window = function()
  local editor = tonumber(vim.env.KITTY_WINDOW_ID or '')
  if editor then
    for id, window in pairs(windows()) do
      local left = window.neighbors and window.neighbors.left
      if (tonumber(left) == editor) and tostring(window.title):match ' %(preview%)$' then
        local written = io.open(M.sync_file() .. '-window', 'r')
        local text = written and written:read 'a' or ''
        if written then written:close() end
        local path = text:match '^%d+ %d+ ([^\n]*)' or vim.api.nvim_buf_get_name(0)
        return { editor = editor, preview = id, path = path }
      end
    end
  end
  local file = io.open(M.sync_file() .. '-window', 'r')
  if not file then return nil end
  local text = file:read 'a'
  file:close()
  local from, preview, path = text:match '^(%d+) (%d+) ([^\n]*)'
  return from and { editor = tonumber(from), preview = tonumber(preview), path = path } or nil
end

--- The preview as wide as its editor window (kitty splits the width in two
--- otherwise, and a later resize of one does not move the other).
sync_width = function()
  local open = page_window()
  if not open or not vim.env.KITTY_WINDOW_ID or tonumber(vim.env.KITTY_WINDOW_ID) ~= open.editor then return end
  local all = windows()
  local editor, preview = all[open.editor], all[open.preview]
  if not editor or not preview then return end
  local target = math.floor((editor.columns + preview.columns) / 2)
  if preview.columns == target then return end
  vim
    .system({
      'kitty',
      '@',
      '--to',
      vim.env.KITTY_LISTEN_ON,
      'resize-window',
      '--match',
      'id:' .. open.preview,
      '--axis',
      'horizontal',
      '--increment',
      tostring(target - preview.columns),
    }, { text = true })
    :wait()
end

local function close_preview(open)
  vim.system({ 'kitty', '@', '--to', vim.env.KITTY_LISTEN_ON, 'close-window', '--match', 'id:' .. open.preview }, { text = true }):wait()
  os.remove(M.sync_file() .. '-window')
end

--- From the editor: the preview of a Markdown file in the right half of the
--- kitty window. By default the page is an nvim buffer (`open`): text to
--- select and scroll like any buffer, drawn by `config.markdown_view.lua`,
--- with pictures, SVG logos and badges as `mdpage` makes them
--- (github.com/k33wee/mdpage) on top of it. `vim.g.markdown_preview` picks
--- another: `'mdview'` (github.com/H1rla/markdown-on-kitty: the page as an
--- image, real fonts, not selectable), `'kpdf'` (a browser).
function M.launch(path)
  path = vim.fn.fnamemodify(path, ':p')
  if vim.fn.filereadable(path) ~= 1 then return end
  local media = require 'config.media'
  local how = vim.g.markdown_preview
  if how == nil then how = 'native' end
  local mdview = vim.fn.exepath 'mdview'
  if how == 'mdview' and mdview == '' then how = 'native' end
  if how == 'kpdf' or vim.fn.executable 'kitty' ~= 1 or vim.env.KITTY_LISTEN_ON == nil then return media.open_pdf(path, 'split') end
  local command, title
  if how == 'mdview' then
    local dir = vim.fn.fnamemodify(path, ':h')
    local page = vim.fn.tempname() .. '.md'
    vim.fn.writefile(M.page(path), page)
    command = { mdview, '--safe', page }
  else
    command = { vim.v.progpath, '-c', ('lua require("config.markdown_preview").open("%s")'):format(path) }
  end
  title = vim.fn.fnamemodify(path, ':t') .. ' (preview)'
  -- the editor's window goes to the page: its keys come back to the editor
  local editor = vim.env.KITTY_WINDOW_ID
  local result = vim
    .system({
      'kitty',
      '@',
      '--to',
      vim.env.KITTY_LISTEN_ON,
      'launch',
      '--env',
      'MARKDOWN_PAGE_EDITOR=' .. tostring(editor),
      '--location=vsplit',
      '--title=' .. title,
      unpack(command),
    }, { text = true })
    :wait()
  if result.code ~= 0 then return media.open_pdf(path, 'split') end
  local preview = tonumber(vim.trim(result.stdout))
  if vim.env.MARKDOWN_PREVIEW_DEBUG then
    local f = io.open('/tmp/toggle.log', 'a')
    f:write(
      'launch code='
        .. tostring(result.code)
        .. ' out='
        .. vim.inspect(result.stdout)
        .. ' err='
        .. vim.inspect(result.stderr)
        .. ' editor='
        .. tostring(editor)
        .. ' preview='
        .. tostring(preview)
        .. '\n'
    )
    f:close()
  end
  if editor and preview then
    local file = io.open(M.sync_file() .. '-window', 'w')
    if file then
      file:write(('%d %d %s\n'):format(tonumber(editor), preview, path))
      file:close()
    end
    sync_width()
    vim.system({ 'kitty', '@', '--to', vim.env.KITTY_LISTEN_ON, 'focus-window', '--match', 'id:' .. editor }, { text = true }):wait()
  end
end

--- `<leader>m`: the preview of the Markdown file in the window, or closed if
--- it is open.
function M.toggle()
  local open = page_window()
  if vim.env.MARKDOWN_PREVIEW_DEBUG then
    local f = io.open('/tmp/toggle.log', 'a')
    f:write(
      'toggle open='
        .. vim.inspect(open)
        .. ' kitty='
        .. tostring(vim.env.KITTY_WINDOW_ID)
        .. ' win='
        .. vim.inspect(open and windows()[open.preview] and windows()[open.preview].columns)
        .. '\n'
    )
    f:close()
  end
  if open and vim.env.KITTY_WINDOW_ID and tonumber(vim.env.KITTY_WINDOW_ID) == open.editor and windows()[open.preview] then return close_preview(open) end
  M.launch(vim.api.nvim_buf_get_name(0))
end

--- The preview: the page as mdpage draws it over a buffer (the text buffer
--- alone when mdpage is not installed).
function M.open(path) return require('config.markdown_page').open(path) end

return M
