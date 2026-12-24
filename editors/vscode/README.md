# Astra for VS Code

Support for the Astra programming language (`.ast`): errors and warnings while you
type, completion, hover, go to definition, find references, safe rename, parameter
help, outline, symbol search, formatting and highlighting.

All of it but the basic highlighting comes from `astra-lsp.exe`, which is made of the
front end of the Astra compiler, so the editor and `astra check` agree.

## Setup

1. Build the server once, in the Astra repository: `bash tools/bootstrap.sh`, then
   `bash tools/build_lsp.sh`. It is `build\self\astra-lsp.exe`.
2. Tell the extension where it is, unless it is found by itself: put
   `...\AstraLang\build` in `PATH`, or set `astra.server.path` to that folder.

The full guide is `docs/EDITOR_SETUP.md` in the repository.

## Settings

| Setting | Default | |
|---|---|---|
| `astra.server.path` | empty | `astra-lsp.exe`, `astra.exe`, or the folder they are in. Empty: search `PATH`, then `build\self` of the workspace folders |
| `astra.diagnostics.delay` | 120 | milliseconds without typing before errors are updated |
| `astra.trace.server` | `off` | `messages`: how long requests took; `verbose`: every message |

## Commands

* **Astra: Restart Language Server**
* **Astra: Show Language Server Log**

In a folder that is not trusted, the extension starts no server from that folder and
ignores `astra.server.path` of that folder.
