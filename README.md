# kickstart.nvim

## Introduction

A starting point for Neovim that is:

* Small
* Single-file
* Completely Documented

**NOT** a Neovim distribution, but instead a starting point for your configuration.

> [!NOTE]
> This fork now keeps most startup config in `lua/config/*.lua`, with `init.lua`
> acting as a small entrypoint.

## Local integrations

This configuration requires Neovim 0.11+. Plugin versions remain pinned in
`lazy-lock.json`; use `:Lazy` to manage them.

### Pi

[Pi](https://pi.dev) runs in its own terminal (in kitty: a split, a tab or an OS
window, opened from Pi itself), not inside Neovim: this configuration has no RPC
bridge, chat buffer or terminal emulator. Neovim uses Pi only for inline
completion (`lua/config/pi.lua` builds the `pi` command line).

### Pi inline completion

`lua/config/inline.lua` draws ghost text from **Pi with `zai/glm-5.3-flash` and
`low` thinking**; there is no completion plugin. Pi resolves its own credentials
and model catalog, including `PI_CODING_AGENT_DIR`; Neovim never reads API keys.

- **Tab** accepts the suggestion; Alt-L accepts one line; Alt-N asks again.
  `<leader>ae` / `<leader>ad` / `<leader>at` enable, disable and toggle it
  (`:InlineCompletionEnable`, `:InlineCompletionDisable`, `:InlineCompletionToggle`).
- `:SelectInlineModel` offers GLM Flash / GLM Highspeed, or takes a
  `provider/model`. `:CheckInlineCompletionProvider` shows the profile and whether
  Pi is installed; `pi auth check --model zai/glm-5.3-flash --no-refresh` checks credentials.
- One `pi --mode rpc` child serves the whole Neovim instance: started by the first
  request, stopped after a minute idle, replaced if it exits. It runs without tools,
  extensions, MCP, skills, context files or session, and every request ends with
  `new_session`, so no completion sees an earlier one. This saves the ~320 ms CLI
  start-up of a process per request; the model's own first token (~0.8 s) is the rest.
- Context and suggestions are **scope driven**: Pi sees the construct around the
  cursor (found with Tree-sitter) instead of the whole file, and a suggestion is cut
  at the last line of that scope, so it never proposes code past the closing `end`,
  `}` or similar. `scope = 'block'` (default) is the innermost multi-line construct,
  `'function'` the innermost function or method, `'file'` the old whole-file
  behaviour. Without a parser for the language the file is used.
- Everything else is a limit you can set in `vim.g.inline_completion`:

  ```lua
  vim.g.inline_completion = {
    scope = 'block', -- block | function | file
    context = 8000, -- characters on each side of the cursor
    debounce = 250, -- ms after the last keystroke
    timeout = 8000, -- ms before a request and its Pi process are dropped
    idle = 60000, -- ms before the idle Pi process is stopped
    max_lines = 3, max_chars = 600, -- longer replies are discarded
  }
  ```

- Requests wait 250 ms after the last keystroke and time out after eight seconds. Editing, moving or
  leaving insert mode cancels; a stale reply is never shown. The reply is drawn while it streams,
  so the first words appear at Pi's first token; Tab accepts what is on screen.
- Completion is refused in scratch, read-only, binary, `.env` / `.env.*`, `.pem`
  and `.key` buffers. Other enabled buffers send context to the provider; this is
  not a general secret-detection guarantee.

Optional overrides, set before Neovim starts:

```lua
vim.g.pi_command = { 'pi' } -- argv list; also accepts an executable path
vim.g.pi_completion_model = 'zai/glm-5.3-flash'
vim.g.pi_completion_thinking = 'low'
```

### Other workflows

- Shells stay outside Neovim (kitty splits, or Pi's `/kitty split|tab|window` and
  its `kitty_open` tool). The only terminal buffer Neovim opens is LazyGit's
  floating window (`<leader>gg`).
- PDFs open in the terminal viewer: however a `.pdf` reaches nvim — Neo-tree
  (`<cr>`, double click), `:e`, `nvim file.pdf`, a fuzzy finder — it is shown
  with `kpdf` in a kitty overlay above the editor instead of being loaded as
  bytes, and `q` returns to nvim. `:PdfOpen file.pdf` does the same for any
  path; outside kitty it opens with the system app. Set
  `g:pdf_open_in_terminal = 0` to keep opening PDFs as raw buffers.
  `kpdf` ships with the kitty config in `~/.pi/terminal`.
- Images (when opening an image file; pictures inside Markdown need only the
  kitty graphics terminal) need ImageMagick. Homebrew's ImageMagick ships without a font
  map, which makes any image containing text (SVG) fail with "unable to read
  font"; run `scripts/imagemagick-fonts.sh` once after installing it.
- `:checkhealth config` checks local integrations, including that font map.
- Markdown is rendered in the buffer as you edit (`config/markdown_view.lua`;
  see below). `<leader>mp` (or
  `:MdPreview`) splits the kitty window and shows the file with `kpdf` in the
  right half: rendered pages with rich formatting, HTML and images (pandoc +
  headless Chrome; it needs `pandoc` and Chrome), where collapsible blocks open
  and close with a click. `q` in that half closes it. In kitty,
  `super+shift+m` (⌘⇧M on macOS) does the same from any window; without a
  Markdown file being edited, the new half gets a shell. From the shell,
  `kpdf FILE.md` shows it in an overlay.
- A Markdown buffer is plain text to edit, in normal mode as in insert mode;
  its long lines wrap at words.
- `<leader>mp` shows the file being edited as a page in the right half of the
  kitty window, as GitHub would show it, over an nvim buffer
  (`config/markdown_page.lua`): [mdpage](https://github.com/k33wee/mdpage)
  (Rust) lays the document out and draws it with real font sizes, tables,
  code blocks, pictures, SVG logos and badges; the pieces of the page are
  sent to the terminal once and follow the scroll with an offset. The buffer
  under the picture has the same lines, so scrolling, `/` search and yank
  work on it; the selection and the cursor are not seen under the picture.
  `config/markdown_preview.lua` turns the layout HTML of GitHub into
  Markdown first. Without mdpage the page is the text buffer drawn by
  `config/markdown_view.lua`. `vim.g.markdown_preview` picks another
  renderer: `'mdview'` (github.com/H1rla/markdown-on-kitty: an image with a
  pager) or `'kpdf'` (a browser); `vim.g.markdown_page_font` and
  `vim.g.markdown_page_mono` are the fonts of the page.
  The page follows the cursor of the file: scrolling in its buffer scrolls
  the preview (as `peek.nvim` does; the buffer says where its cursor is in a
  file of the runtime directory, the preview reads it). `vim.g.
  markdown_page_follow = false` turns that off. Pictures that share a line
  are side by side.
- `<leader>mp` shows the file being edited as a page in the right half of the
  kitty window, as an nvim buffer: text to select and scroll like any buffer,
  no browser and no pandoc. `config/markdown_preview.lua` turns the layout
  HTML of GitHub (`<div align="center">`, `<p>`, `<img>`, `<h1
  align="center">`) into Markdown, shields.io badges into text and wraps
  paragraphs at the width of the page; `config/markdown_view.lua` draws it
  (centred title, rules, styles, tables); `config/markdown_images.lua` puts
  the pictures on it with `vim.ui.img` (nvim 0.13, kitty graphics protocol):
  with [mdpage](https://github.com/k33wee/mdpage) every format, SVG logos and
  the badges (drawn as shields.io does) on top of their text; without it PNG
  and GIF decoded in Lua, and no logos. `vim.g.markdown_preview` picks
  another renderer: `'mdview'` (github.com/H1rla/markdown-on-kitty: the page
  as an image with real fonts, not selectable) or `'kpdf'` (a browser).
- `<leader>mp` shows the file being edited as a page in the right half of the
  kitty window, with no browser and no pandoc. `vim.g.markdown_preview`
  picks how: `'native'`, `'mdview'` (the default when it is installed) or
  `'kpdf'` (the browser).
  - `'native'`: a second nvim draws the page, and the page is a buffer: text to
    select and scroll like any other. `config/markdown_preview.lua` turns the
    layout HTML of GitHub (`<div align="center">`, `<p>`, `<img>`, `<h1
    align="center">`) into Markdown, badges into text and wraps paragraphs at
    the width of the page; `config/markdown_view.lua` draws it (centred title,
    rules, styles, tables); `config/markdown_images.lua` shows the pictures
    with `vim.ui.img` (nvim 0.13, kitty graphics protocol), as many as fit side
    by side. With `mdpage` (github.com/k33wee/mdpage, Rust) any picture format,
    SVG logos included, and the badges as shields.io draws them; without it,
    PNG and GIF are decoded in Lua and the others keep their name.
    `vim.g.markdown_preview_font` is the font of the terminal, for the badges.
  - `'mdview'` (github.com/H1rla/markdown-on-kitty, Python with Cairo and
    Pango): the page as one image, text included: real font sizes, tables,
    pictures with captions, but nothing to select. It cannot read the layout
    HTML of GitHub either, so the same `config/markdown_preview.lua` prepares
    the page.
  In Markdown buffers lint findings keep their signs and quickfix entry
  but no inline text, so the rendering stays readable.
- The optional graphical color picker requires Neovim 0.12+ with LuaJIT;
  it stays disabled on older supported editors rather than failing during startup.
- Kitty is the primary terminal on macOS and Linux; its config lives in
  `~/.pi/terminal/kitty` (see that README). kitty's `scrollback_pager` is Neovim
  (`kitty/scrollback-pager.sh`, a wrapper around kitty's documented recipe), so
  `ctrl+shift+h` opens the terminal scrollback in this config and `ctrl+shift+g`
  the last command output. No plugin is involved.
- `:checkhealth config` checks local integrations. Upstream plugin health checks
  are no longer replaced or silenced by copied implementations.

### Validation

Run deterministic regressions with Neovim and Python 3, without installing plugins
or using credentials/network access:

```sh
nvim --headless -u NONE -l tests/run.lua
stylua --check .
```

Optional local checks:

```sh
# Exercise the real installed plugins with a Pi stand-in (no network).
nvim --headless -u ./init.lua -l tests/integration.lua
# Verify automatic ghost text and the actual insert-mode Tab mapping (no network).
nvim --headless -u ./init.lua "+lua dofile('tests/completion_ui.lua')"
# Optional live GLM Flash request using synthetic context (may use provider quota).
PI_TEST_COMPLETION=1 nvim --headless -u NONE -l tests/run.lua
```

CI checks formatting and regressions on Neovim 0.11.5 and stable. The tests cover
completion command-line and stdin isolation, cancellation and stale-result handling,
whitespace handling, private-buffer protection, and local plugin callbacks.

## Installation

### Install Neovim

Kickstart.nvim targets *only* the latest
['stable'](https://github.com/neovim/neovim/releases/tag/stable) and latest
['nightly'](https://github.com/neovim/neovim/releases/tag/nightly) of Neovim.
If you are experiencing issues, please make sure you have at least the latest
stable version. Most likely, you want to install neovim via a [package
manager](https://github.com/neovim/neovim/blob/master/INSTALL.md#install-from-package).
To check your neovim version, run `nvim --version` and make sure it is not
below the latest
['stable'](https://github.com/neovim/neovim/releases/tag/stable) version. If
your chosen install method only gives you an outdated version of neovim, find
alternative [installation methods below](#alternative-neovim-installation-methods).

### Install External Dependencies

External Requirements:
- Basic utils: `git`, `make`, `unzip`, C Compiler (`gcc`)
- [ripgrep](https://github.com/BurntSushi/ripgrep#installation),
  [fd-find](https://github.com/sharkdp/fd#installation)
- Clipboard tool (xclip/xsel/win32yank or other depending on the platform)
- A [Nerd Font](https://www.nerdfonts.com/): optional, provides various icons
  - if you have it set `vim.g.have_nerd_font` in `init.lua` to true
- Emoji fonts (Ubuntu only, and only if you want emoji!) `sudo apt install fonts-noto-color-emoji`
- Language Setup:
  - If you want to write Typescript, you need `npm`
  - If you want to write Golang, you will need `go`
  - etc.

> [!NOTE]
> See [Install Recipes](#Install-Recipes) for additional Windows and Linux specific notes
> and quick install snippets

### Install Kickstart

> [!NOTE]
> [Backup](#FAQ) your previous configuration (if any exists)

Neovim's configurations are located under the following paths, depending on your OS:

| OS | PATH |
| :- | :--- |
| Linux, MacOS | `$XDG_CONFIG_HOME/nvim`, `~/.config/nvim` |
| Windows (cmd)| `%localappdata%\nvim\` |
| Windows (powershell)| `$env:LOCALAPPDATA\nvim\` |

#### Recommended Step

[Fork](https://docs.github.com/en/get-started/quickstart/fork-a-repo) this repo
so that you have your own copy that you can modify, then install by cloning the
fork to your machine using one of the commands below, depending on your OS.

> [!NOTE]
> Your fork's URL will be something like this:
> `https://github.com/<your_github_username>/kickstart.nvim.git`

You likely want to remove `lazy-lock.json` from your fork's `.gitignore` file
too - it's ignored in the kickstart repo to make maintenance easier, but it's
[recommended to track it in version control](https://lazy.folke.io/usage/lockfile).

#### Clone kickstart.nvim

> [!NOTE]
> If following the recommended step above (i.e., forking the repo), replace
> `nvim-lua` with `<your_github_username>` in the commands below

<details><summary> Linux and Mac </summary>

```sh
git clone https://github.com/nvim-lua/kickstart.nvim.git "${XDG_CONFIG_HOME:-$HOME/.config}"/nvim
```

</details>

<details><summary> Windows </summary>

If you're using `cmd.exe`:

```
git clone https://github.com/nvim-lua/kickstart.nvim.git "%localappdata%\nvim"
```

If you're using `powershell.exe`

```
git clone https://github.com/nvim-lua/kickstart.nvim.git "${env:LOCALAPPDATA}\nvim"
```

</details>

### Post Installation

Start Neovim

```sh
nvim
```

That's it! Lazy will install all the plugins you have. Use `:Lazy` to view
the current plugin status. Hit `q` to close the window.

#### Read The Friendly Documentation

Read through the `init.lua` file in your configuration folder for more
information about extending and exploring Neovim. That also includes
examples of adding popularly requested plugins.

> [!NOTE]
> For more information about a particular plugin check its repository's documentation.


### Getting Started

[The Only Video You Need to Get Started with Neovim](https://youtu.be/m8C0Cq9Uv9o)

### FAQ

* What should I do if I already have a pre-existing Neovim configuration?
  * You should back it up and then delete all associated files.
  * This includes your existing init.lua and the Neovim files in `~/.local`
    which can be deleted with `rm -rf ~/.local/share/nvim/`
* Can I keep my existing configuration in parallel to kickstart?
  * Yes! You can use [NVIM_APPNAME](https://neovim.io/doc/user/starting.html#%24NVIM_APPNAME)`=nvim-NAME`
    to maintain multiple configurations. For example, you can install the kickstart
    configuration in `~/.config/nvim-kickstart` and create an alias:
    ```
    alias nvim-kickstart='NVIM_APPNAME="nvim-kickstart" nvim'
    ```
    When you run Neovim using `nvim-kickstart` alias it will use the alternative
    config directory and the matching local directory
    `~/.local/share/nvim-kickstart`. You can apply this approach to any Neovim
    distribution that you would like to try out.
* What if I want to "uninstall" this configuration:
  * See [lazy.nvim uninstall](https://lazy.folke.io/usage#-uninstalling) information
* Why is the kickstart `init.lua` a single file? Wouldn't it make sense to split it into multiple files?
  * The main purpose of kickstart is to serve as a teaching tool and a reference
    configuration that someone can easily use to `git clone` as a basis for their own.
    As you progress in learning Neovim and Lua, you might consider splitting `init.lua`
    into smaller parts. A fork of kickstart that does this while maintaining the
    same functionality is available here:
    * [kickstart-modular.nvim](https://github.com/dam9000/kickstart-modular.nvim)
  * Discussions on this topic can be found here:
    * [Restructure the configuration](https://github.com/nvim-lua/kickstart.nvim/issues/218)
    * [Reorganize init.lua into a multi-file setup](https://github.com/nvim-lua/kickstart.nvim/pull/473)

### Install Recipes

Below you can find OS specific install instructions for Neovim and dependencies.

After installing all the dependencies continue with the [Install Kickstart](#install-kickstart) step.

#### Windows Installation

<details><summary>Windows with Microsoft C++ Build Tools and CMake</summary>
Installation may require installing build tools and updating the run command for `telescope-fzf-native`

See `telescope-fzf-native` documentation for [more details](https://github.com/nvim-telescope/telescope-fzf-native.nvim#installation)

This requires:

- Install CMake and the Microsoft C++ Build Tools on Windows

```lua
{'nvim-telescope/telescope-fzf-native.nvim', build = 'cmake -S. -Bbuild -DCMAKE_BUILD_TYPE=Release && cmake --build build --config Release && cmake --install build --prefix build' }
```
</details>
<details><summary>Windows with gcc/make using chocolatey</summary>
Alternatively, one can install gcc and make which don't require changing the config,
the easiest way is to use choco:

1. install [chocolatey](https://chocolatey.org/install)
either follow the instructions on the page or use winget,
run in cmd as **admin**:
```
winget install --accept-source-agreements chocolatey.chocolatey
```

2. install all requirements using choco, exit the previous cmd and
open a new one so that choco path is set, and run in cmd as **admin**:
```
choco install -y neovim git ripgrep wget fd unzip gzip mingw make
```
</details>
<details><summary>WSL (Windows Subsystem for Linux)</summary>

```
wsl --install
wsl
sudo add-apt-repository ppa:neovim-ppa/unstable -y
sudo apt update
sudo apt install make gcc ripgrep unzip git xclip neovim
```
</details>

#### Linux Install
<details><summary>Ubuntu Install Steps</summary>

```
sudo add-apt-repository ppa:neovim-ppa/unstable -y
sudo apt update
sudo apt install make gcc ripgrep unzip git xclip neovim
```
</details>
<details><summary>Debian Install Steps</summary>

```
sudo apt update
sudo apt install make gcc ripgrep unzip git xclip curl

# Now we install nvim
curl -LO https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz
sudo rm -rf /opt/nvim-linux-x86_64
sudo mkdir -p /opt/nvim-linux-x86_64
sudo chmod a+rX /opt/nvim-linux-x86_64
sudo tar -C /opt -xzf nvim-linux-x86_64.tar.gz

# make it available in /usr/local/bin, distro installs to /usr/bin
sudo ln -sf /opt/nvim-linux-x86_64/bin/nvim /usr/local/bin/
```
</details>
<details><summary>Fedora Install Steps</summary>

```
sudo dnf install -y gcc make git ripgrep fd-find unzip neovim
```
</details>

<details><summary>Arch Install Steps</summary>

```
sudo pacman -S --noconfirm --needed gcc make git ripgrep fd unzip neovim
```
</details>

### Alternative neovim installation methods

For some systems it is not unexpected that the [package manager installation
method](https://github.com/neovim/neovim/blob/master/INSTALL.md#install-from-package)
recommended by neovim is significantly behind. If that is the case for you,
pick one of the following methods that are known to deliver fresh neovim versions very quickly.
They have been picked for their popularity and because they make installing and updating
neovim to the latest versions easy. You can also find more detail about the
available methods being discussed
[here](https://github.com/nvim-lua/kickstart.nvim/issues/1583).


<details><summary>Bob</summary>

[Bob](https://github.com/MordechaiHadad/bob) is a Neovim version manager for
all plattforms. Simply install
[rustup](https://rust-lang.github.io/rustup/installation/other.html),
and run the following commands:

```bash
rustup default stable
rustup update stable
cargo install bob-nvim
bob use stable
```

</details>

<details><summary>Homebrew</summary>

[Homebrew](https://brew.sh) is a package manager popular on Mac and Linux.
Simply install using [`brew install`](https://formulae.brew.sh/formula/neovim).

</details>

<details><summary>Flatpak</summary>

Flatpak is a package manager for applications that allows developers to package their applications
just once to make it available on all Linux systems. Simply [install flatpak](https://flatpak.org/setup/)
and setup [flathub](https://flathub.org/setup) to [install neovim](https://flathub.org/apps/io.neovim.nvim).

</details>

<details><summary>asdf and mise-en-place</summary>

[asdf](https://asdf-vm.com/) and [mise](https://mise.jdx.dev/) are tool version managers,
mostly aimed towards project-specific tool versioning. However both support managing tools
globally in the user-space as well:

<details><summary>mise</summary>

[Install mise](https://mise.jdx.dev/getting-started.html), then run:

```bash
mise plugins install neovim
mise use neovim@stable
```

</details>

<details><summary>asdf</summary>

[Install asdf](https://asdf-vm.com/guide/getting-started.html), then run:

```bash
asdf plugin add neovim
asdf install neovim stable
asdf set neovim stable --home
asdf reshim neovim
```

</details>

</details>
