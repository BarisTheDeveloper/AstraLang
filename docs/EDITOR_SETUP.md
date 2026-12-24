# Setting up an editor

## VS Code, step by step

Windows 10 or 11, x64. You need VS Code 1.75 or newer and what the compiler needs
(`docs/BUILDING.md`); Node.js only to make the extension file, no npm packages.

**1. Build the compiler and the server**, in Git Bash in the repository:

```bash
python tools/setup_toolchain.py     # once
bash tools/build_compiler.sh        # build/astra.exe
bash tools/bootstrap.sh             # build/self/astrac.exe
bash tools/build_lsp.sh             # build/self/astra-lsp.exe
```

**2. Make and install the extension:**

```powershell
node tools/package_vscode.js
```
```powershell
code --install-extension build\astra-language-0.14.0.vsix
```

If `code` is not found, in VS Code: Extensions, `...`, *Install from VSIX...*.

**3. Tell it where the server is.** One of:

* Work in the repository itself: nothing to do, `build\self` of the workspace is searched.
* Put the folder `build` of the repository into `PATH` (then `astra` works in every
  terminal, too) and start VS Code again.
* Set `astra.server.path` in the settings to that folder, to `astra.exe` or to
  `astra-lsp.exe`.

**4. Try it.** Open a folder with `astra.toml` (`astra new hello` makes one) and a `.ast`
file. At the right of the status bar is `✓ Astra`. Type `io.`: four names are offered.

### Format on save

```json
"[astra]": { "editor.formatOnSave": true }
```

Indentation comes from `[format]` in `astra.toml` when it is there, else from
`editor.tabSize`.

### Several projects

One server serves the whole window. Every folder of the workspace, and every project
directly in one, is found by its `astra.toml`.

### Packages

The editor never installs anything. When `astra.toml` shows "the dependencies are not
installed", run `astra install` in that project; the editor notices.

## When something is wrong

| | |
|---|---|
| "The Astra language server was not found" | step 3; *Astra: Show Language Server Log* lists the places that were searched |
| The folder is not trusted | the server is not started from it; trust the folder, or use `PATH` |
| "ended 4 times in a short time" | the log has the exit codes; *Astra: Restart Language Server* tries again. A bug report needs the file that was open |
| `build_lsp.sh` says the old server is still running | restart it with *Astra: Restart Language Server* |
| No highlighting | the file has to end in `.ast`; check the language at the right of the status bar |
| "cannot rename safely ..." | the message says what is in the way (`docs/LSP.md`, "Rename") |
| What is sent and how long it takes | set `astra.trace.server` to `messages` or `verbose` |

## Other editors

Any editor with a language client: the command is `astra-lsp.exe` (or `astra lsp`), no
arguments, for files `*.ast`; the root is the folder with `astra.toml`.

Neovim 0.11:

```lua
vim.filetype.add({ extension = { ast = 'astra' } })
vim.lsp.config('astra', { cmd = { 'C:/path/to/build/self/astra-lsp.exe' }, filetypes = { 'astra' }, root_markers = { 'astra.toml', '.git' } })
vim.lsp.enable('astra')
```

Only VS Code is tested. The TextMate grammar `editors/vscode/syntaxes/astra.tmLanguage.json`
works by itself where such grammars are used.

## Working on the extension

It is plain JavaScript without a build step: open `editors/vscode` in VS Code and press
F5, or start `code --extensionDevelopmentPath=<repository>\editors\vscode`.

```bash
bash tests/run_lsp_tests.sh          # server, formatter, extension (with a stand-in for VS Code)
node editors/vscode/test/real.js     # the same in the real VS Code; opens a window for some seconds
```
