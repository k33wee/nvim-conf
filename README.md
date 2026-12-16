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

### Pi (native Neovim UI)

Install [Pi](https://pi.dev) and configure its provider credentials normally.
The integration uses `pi --mode rpc` over pipes, **not** terminal buffers,
external terminal launchers, tmux, or Termux. Ordinary shell terminals are separate.
The legacy Lua module name `config.opencode` is retained for existing config imports.

| Shortcut / command | Action |
| --- | --- |
| `<leader>cp` / `:Pi [text]` | Open a multiline prompt editor |
| `<leader>cP` / `:PiToggle` | Show/hide the transcript without disconnecting |
| Visual `<leader>cp` or `<leader>cP` | Prefill the prompt with file/range and selected text, including unsaved edits |
| `<leader>cm` | Generate a conventional commit subject **and body** from staged changes; copy to clipboard and unnamed register |
| `:PiAbort` / transcript `<C-c>` | Clear the queue, recover queued text as a draft, and abort |
| `:PiNew` | Ask Pi to start a fresh session |
| `:PiModel` | Choose an available provider/model |
| `:PiStop` | Stop this project's owned Pi process |

In the transcript, `i` or Enter opens the composer; `q` hides the panel.
In the composer, **Ctrl-S sends**; Escape then `q` cancels and keeps the draft.
Wait for `[Connected]` before sending. Rejected prompts are kept as drafts;
timeouts do not automatically resend a potentially accepted request.

Each working directory has its own subprocess. Hiding the panel keeps the session
alive; reconnecting within the same Neovim instance reuses Pi's saved session path.
Pi owns session storage, project trust, tools, extensions, and permission decisions.
Extension select/confirm/input/editor dialogs are forwarded to Neovim; cancelling
never grants approval. TUI-only custom widgets and built-in TUI commands such as
`/login` are not available over RPC; use standalone Pi for those.
Owned Pi/Ollama processes are shut down on editor exit; unrelated processes
are never killed. The old `pi_external_terminal` / `opencode_external_terminal`
settings are no longer used.

Optional overrides, set before opening Pi:

```lua
vim.g.pi_command = { 'pi' } -- argv list; also accepts an executable path
vim.g.pi_model = 'openrouter/free'
vim.g.pi_thinking = 'minimal'
```

### Pi inline completion

Minuet ghost text uses **Pi with `zai/glm-5.3-flash` and `low` thinking**, matching
the small-model Pi profile. Pi resolves its own credentials and model catalog,
including `PI_CODING_AGENT_DIR`; Neovim no longer reads or copies API keys.
This is independent of the chat/commit model and the separate local Ollama prompts.

- **Tab** accepts the suggestion; Alt-L accepts one line; Alt-N requests/cycles
  suggestions; Alt-P cycles backwards. Existing AI enable/disable/toggle shortcuts remain.
- `:SelectInlineModel` offers GLM Flash / GLM Highspeed; alternatively use
  `:SelectInlineModel provider/model` for another Pi model. Use built-in providers
  or providers defined in Pi's `models.json`: extension-registered providers are
  intentionally not loaded for background completions.
- `:CheckInlineCompletionProvider` shows the selected profile and Pi availability.
  To verify credentials, run `pi auth check --model zai/glm-5.3-flash --no-refresh`.
- Each request is an asynchronous, isolated Pi print process: no tools, extensions,
  MCP, project resources, or saved conversation. Context goes through stdin, not
  command-line arguments. Background catalog refreshes are disabled, not model requests.
- Minuet limits context to 8,000 characters, debounces typing for 500 ms, and makes
  one suggestion per request with an eight-second deadline. Moving, editing,
  leaving insert mode, or selecting another model cancels pending work; stale
  results cannot overwrite a newer suggestion. A CLI process is started per request,
  trading some startup latency for simple isolation and no persistent agent history.
- Completion is blocked (including manual requests) in scratch, read-only, binary,
  `.env` / `.env.*`, `.pem`, and `.key` buffers. Other enabled buffers send context
  to the selected provider; this is not a general secret-detection guarantee.

Optional defaults, set before Minuet loads:

```lua
vim.g.pi_completion_model = 'zai/glm-5.3-flash'
vim.g.pi_completion_thinking = 'low'
```

Credentials configured through Pi work normally; there is no separate OpenRouter
key requirement for completion anymore.

### Other workflows

- `<leader>tn`: new shell; `<leader>tt`: toggle this tab's managed shells.
  `<leader>tk` kills the current terminal; `<leader>tK` kills all managed shells.
- Ollama prompt shortcuts remain unchanged. `:OllamaServeStop` stops only a server
  started by this Neovim instance, not an existing system service.
- Browser Markdown preview requires Deno. Run `:Lazy build peek.nvim` to build or
  repair preview assets; opening a preview never triggers a blocking build.
- PDFs open in the terminal viewer: however a `.pdf` reaches nvim — Neo-tree
  (`<cr>`, double click), `:e`, `nvim file.pdf`, a fuzzy finder — it is shown
  with `kpdf` in a kitty overlay above the editor instead of being loaded as
  bytes, and `q` returns to nvim. `:PdfOpen file.pdf` does the same for any
  path; outside kitty it opens with the system app. Set
  `g:pdf_open_in_terminal = 0` to keep opening PDFs as raw buffers.
  `kpdf` ships with the kitty config in `~/.pi/terminal`.
- Images (inline in Markdown and when opening an image file) need a kitty
  graphics terminal and ImageMagick. Homebrew's ImageMagick ships without a font
  map, which makes any image containing text (SVG) fail with "unable to read
  font"; run `scripts/imagemagick-fonts.sh` once after installing it.
- `:checkhealth config` checks local integrations, including that font map.
- Markdown has a rendered **page inside the editor window** (`config/markdown_preview.lua`,
  like the preview of an IDE): in normal mode the window shows the document as
  a GitHub-like page next to the file tree; `i`, `a`, `o`, … bring the raw text
  back at the matching position, and leaving insert mode shows the page again.
  `<leader>mp` (or `:MdPreview`) toggles it, `:w` on the page saves the
  Markdown file, and saving re-renders it. The page is produced in the
  background by `scripts/markdown-render.py` (pandoc + headless Chrome, 2x for
  HiDPI); the first render of a file takes a few seconds and shows a notice.
  Set `g:markdown_preview_auto = false` to keep the text and toggle by hand.
  From the shell, `kpdf FILE.md` shows the same page full-window.
- In Telescope pickers (find files, old files, …) a selected picture file is drawn
  in the preview window, centred, instead of "Binary cannot be previewed"
  (`config/telescope_media.lua`); other files are previewed as usual.
- An image file opened in a window (from neo-tree, `:e`, …) is drawn in the
  middle of it, without line numbers or indent guides around it
  (`config/image_center.lua`); the window's settings return when you leave the
  picture.
- Markdown is rendered in the buffer by markview (centered H1, drawn rules, inline
  HTML). `config/markdown_html.lua` adds what neither markview nor image.nvim
  covers: pictures referenced by `<img src=…>` tags (README logos, screenshots)
  are shown, and block tags (`<div>`, `<details>`, `<summary>`) are hidden while
  their content stays. Table rows made only of `<img>` cells render as a
  side-by-side gallery, as they do on GitHub. In Markdown buffers lint findings keep their signs and
  quickfix entry but no inline text, so the rendering stays readable.
- Go debugging remains available; automatic Delve installation requires Go.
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
# Also test the installed Pi CLI's offline RPC handshake (no model requests).
PI_TEST_REAL=1 nvim --headless -u NONE -l tests/run.lua
# Exercise the real installed plugins and shell lifecycle with a fake Pi peer.
nvim --headless -u ./init.lua -l tests/integration.lua
# Verify automatic ghost text and the actual insert-mode Tab mapping (no network).
nvim --headless -u ./init.lua "+lua dofile('tests/completion_ui.lua')"
# Optional live GLM Flash request using synthetic context (may use provider quota).
PI_TEST_COMPLETION=1 nvim --headless -u NONE -l tests/run.lua
```

CI checks formatting and regressions on Neovim 0.11.5 and stable. The tests cover
JSONL fragmentation, Unicode, response ordering, failure/timeout cleanup, drafts,
extension dialogs, session reconnects, commit output, completion cancellation,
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
