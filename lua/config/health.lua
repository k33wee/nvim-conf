local M = {}

function M.check()
  vim.health.start 'Local integrations'
  if vim.fn.has 'nvim-0.11' == 1 then
    vim.health.ok 'Neovim supports the configured LSP and process APIs'
  else
    vim.health.error 'Neovim 0.11 or newer is required'
  end
  local available, err = require('config.opencode.pi').available()
  if available then
    vim.health.ok 'Pi executable found (native RPC; no terminal or tmux required)'
  else
    vim.health.warn(err, { 'Install Pi or set vim.g.pi_command to an argv list.' })
  end
  for command, feature in pairs {
    deno = 'Markdown browser preview (:Lazy build peek.nvim after installing Deno)',
    ollama = 'local Ollama prompts',
    go = 'automatic Go debugger (Delve) installation',
    lazygit = 'LazyGit',
    magick = 'inline images (ImageMagick)',
  } do
    if vim.fn.executable(command) == 1 or (command == 'magick' and vim.fn.executable 'convert' == 1) then
      vim.health.ok(command .. ': available for ' .. feature)
    else
      vim.health.info(command .. ': not installed; optional feature unavailable: ' .. feature)
    end
  end
  if vim.env.TERM == 'xterm-kitty' then
    vim.health.ok 'Kitty terminal: scrollback opens in Neovim with ctrl+shift+h (see ~/.pi/terminal/README.md)'
  else
    vim.health.info 'Not running in kitty; its scrollback pager (Neovim) is not in use'
  end
  if vim.fn.executable 'magick' == 1 then
    local fonts = vim.tbl_filter(function(line) return line:match '^  Font:' end, vim.fn.systemlist 'magick -list font')
    if #fonts == 0 then
      vim.health.warn('ImageMagick has no font map; images containing text (SVG) fail to load', 'Run scripts/imagemagick-fonts.sh (Homebrew build ships without fonts)')
    else
      vim.health.ok(('ImageMagick font map present (%d fonts)'):format(#fonts))
    end
  end
  if vim.fn.has 'nvim-0.12' == 0 or type(jit) ~= 'table' then
    vim.health.info 'Graphical color picker disabled: its current release requires Neovim 0.12+ with LuaJIT.'
  end
  vim.health.info 'Upstream plugin health checks are not overridden. Use :checkhealth for their diagnostics.'
end

return M
