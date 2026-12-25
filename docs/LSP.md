# The language server and the formatter

`build\self\astra-lsp.exe` tells an editor what the compiler knows of a program: errors
while you type, completion, hover, navigation, rename, highlighting. It is also
`astra fmt`. How to set up an editor: `docs/EDITOR_SETUP.md`. How it is made:
`docs/STAGE14.md`.

```bash
bash tools/bootstrap.sh       # once: the compiler written in Astra
bash tools/build_lsp.sh       # build/self/astra-lsp.exe
```

It finds the standard library from its own place, like the compiler: copy it only
together with `std\`. It never builds a program, never uses the network, never starts
another program and never writes a file, except that `astra fmt` writes the sources it
is told to format.

## Any editor

Start `astra-lsp.exe`, or `astra lsp`, without arguments and speak LSP 3.17 over standard
input and output (`Content-Length` framing, JSON-RPC 2.0, UTF-8, positions in UTF-16).
Nothing but messages is written there.

| Request | |
|---|---|
| `initialize`, `initialized`, `shutdown`, `exit` | exit code 0 after `shutdown`, else 1; also 1 when the input ends |
| `textDocument/didOpen`, `didChange`, `didSave`, `didClose` | whole texts and changed ranges; a change with an old version is ignored |
| `textDocument/publishDiagnostics` | sent by the server, with the version it is about |
| `textDocument/completion` | asked for by `.` `"` `/` `#` and while a name is typed |
| `textDocument/hover` | Markdown, or plain text when the editor has no Markdown |
| `textDocument/definition`, `references`, `documentHighlight` | |
| `textDocument/prepareRename`, `rename` | see "Rename" |
| `textDocument/signatureHelp` | asked for by `(` `,` |
| `textDocument/documentSymbol`, `workspace/symbol` | |
| `textDocument/formatting`, `rangeFormatting` | |
| `textDocument/semanticTokens/full` | |
| `workspace/didChangeWorkspaceFolders`, `didChangeWatchedFiles`, `didChangeConfiguration` | |
| `$/cancelRequest` | a request that waits, or between two programs of one that looks at many: error -32800 |

Watch `**/*.ast`, `**/astra.toml` and `**/astra.lock`: a change of a file that is not
open is noticed when the editor tells of it, or when the file is needed again.

Options, in `initializationOptions` or as `settings.astra` of
`workspace/didChangeConfiguration`:

| Option | Default | |
|---|---|---|
| `debounce` | 120 | milliseconds without an edit before diagnostics are made |
| `log` | false | `window/logMessage` for each request with its time |

`astra/status` is a request of its own: how many programs were analyzed, how many modules
the last one had, how much memory the texts take.

Errors: -32700 no JSON, -32600 no request, -32601 unknown method, -32602 a position is
missing, -32002 not initialized, -32803 a rename that is refused, with the reason,
-32800 cancelled, -32603 the server failed on this one request and goes on.

## What a file is judged as

* A file in a folder with `astra.toml` here or above belongs to that **project**. The
  program that starts at `package.entry` is checked, and every file it reaches is judged
  as part of it, exactly as `astra check` does.
* A file that program does not reach (a test in `tests\`, a module nobody uses yet) is
  checked by itself, with the packages of the project. So is a file outside of any
  project. Such a file may be without `main`: `E0106` is not reported for it.
* Texts in the editor count, saved or not, also for the files that import them.
* Packages come from `astra.lock` and `packages\`, as in a build. When they are missing or
  do not match, that is said once, in `astra.toml` at `[dependencies]`, with the command
  that helps. The rest of the program is still understood.
* Files in `packages\` can be opened and read; they belong to the project they are in.

Diagnostics are those of the compiler: same code, same text, same place, source `Astra`.
`tests/lsp/compare.js` compares them with `astrac check` for every test of this repository.
After 100 errors in a program no more are shown.

## Unfinished code

A program with errors is gone through a second time in a mode that goes on where the
compiler stops. Its result is only used to answer questions, never for diagnostics, so
the server does not call a program right that the compiler refuses. Completion after `p.`,
in an open call or in a function without its closing brace works.

What cannot be understood stays unanswered: no symbol, no hover. Nothing is guessed from
the text.

## Completion

Offered is what the checker would accept there: locals that are visible at that place,
the declarations of the file, public ones of the modules it imports, module names, built-in
types, and the keywords the grammar has in that place. After a dot: the fields of a
struct, the public names of a module, `io.print...`, the modules of `std`. After `#use`:
`std`, the packages of the project, then their modules; in quotes, files and folders.
Private names of other modules are not offered.

## Hover

The declaration as it is written, its comment, what it is, and the module and package it
comes from. The comment is the `//`, `///` or `/* */` text directly above a declaration,
or behind it on its line. For a module it is the comment at the start of its file.

## Rename

A rename is done only when it can be shown to change nothing but the name:

1. All files of the project (or folder) that have the old or the new name are looked at,
   and those of the other projects in the workspace that use this one as a package.
2. The edits are made on copies in memory and every program they belong to is
   analyzed again.
3. There must be no error, and every name in every program must still mean the same
   declaration. A new name that hides another, or is hidden, is refused here.

Refused as well: names of the standard library and of packages, `main`, modules (they are
named by their file), keywords, and any rename while one of those programs has errors.
Comments and strings are not changed. The error says why.

## The formatter

```
astra fmt                     the project: src\, tests\ and the other folders, not packages\ or build\
astra fmt FILE|FOLDER...      these
astra fmt --check [...]       change nothing; exit code 1 when a file is not formatted
```

Exit codes: 0 done, 1 a file could not be read or formatted (or `--check` found one),
2 wrong arguments.

Only white space changes: spaces and line breaks between tokens, never a token, a
comment or a string. Formatting twice gives what formatting once gave.

* Four spaces for each `{`; `{` on the line of its header; `} else {` on one line.
* One space around operators and after commas, none inside parentheses, `a[i]`, `Ptr[T]`.
* Line breaks stay where they are: a function in one line stays in one line, and
  a statement over several lines keeps them, indented at least once.
* At most one empty line in a row, none at the start of a block or file.
* Comments behind code keep their column when there is room.
* The kind of line end of the file stays.

A file with a lexical error or with braces that do not match is not touched. Other
errors do not matter.

Settings are in `astra.toml` and win over those of the editor, so that a project looks
the same for everyone:

```toml
[format]
indent = 4                # 1 to 16 spaces
max_blank_lines = 1       # 0 to 10
```

## Limits

* The limits of the compiler hold: 250 modules, 262144 tokens and as many tree nodes,
  1024 structs, 8192 functions in one program.
* 4096 files can be known at once, 1000 of them with diagnostics.
* `workspace/symbol` and rename look at 4096 files at most; a rename that would need
  more is refused.
* A file named outside the ANSI code page of Windows cannot be read, as in the compiler.
* No code actions, folding, call hierarchy, inlay hints or `semanticTokens/range`.
