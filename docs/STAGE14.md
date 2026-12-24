# Stage 14: language server, formatter, VS Code

Starting HEAD `b1d67929f52fa018eba1c8197eb66564b1022ce9` (verified: branch
`stage3-wip`, equal to `origin/stage3-wip`, no changed tracked files).
What it does and how to use it: `docs/LSP.md`, `docs/EDITOR_SETUP.md`. This file is about
how it works.

## Checklist

| Part | State | Where |
|---|---|---|
| Audit | done | "What existed" |
| Front end for unfinished code | done | `RECOVER` in `selfhost/10`, `25`, `30`, `40` |
| Server: protocol, documents, lifecycle | done | `lsp/94_json.ast`, `95_text.ast`, `99_server.ast` |
| Diagnostics | done | `lsp/96_analyze.ast`, `97_project.ast` |
| Hover, definition, highlights, signature help, outline, semantic tokens | done | `lsp/98_query.ast` |
| Completion | done | `lsp/98b_complete.ast` |
| References, rename, workspace symbols | done | `lsp/98c_rename.ast` |
| Formatter, `astra fmt`, `[format]` | done | `lsp/98d_format.ast`, `selfhost/82_toml.ast` |
| VS Code extension, grammar | done | `editors/vscode/` |
| Tests | done | `tests/run_lsp_tests.sh` (section `self-lsp`) |
| Benchmarks | done | `docs/STAGE14_BENCH.txt` |
| Deferred | | "Left out" |

## What existed

* **Places survive.** Tokens have line, column, length and start; tree nodes have their
  token. Declarations did not have an end, so the parser now notes the last token of a
  declaration, a statement and a block (hook `note_end`).
* **Names have an identity, tokens did not.** The checked tree has the index of the
  function, global, field or variable that a name means. `index_program()` walks it and
  notes for every token what it names, and for every local where it is visible. Two
  things were not in the tree and are told by the front end through hooks in
  `selfhost/05_host.ast`: which struct a type name means and which module an import is. In
  the compiler these hooks are empty functions.
* **The checker runs without code generation** (`front_end()`, as in `astra check`).
* **It ends the process** at the first unreadable file, after 20 syntax errors or at a
  limit, and prints as it goes. The server catches both (below).
* **State is global** and is made for one run. Everything the front end has is set back
  in `reset_front_end()`; the arena is given back as a whole.
* **The seed** has the same front end in assembly. It is the reference for the language,
  but nothing of it can be asked twice in one process, so the server is made of the
  self-hosted one, whose diagnostics are the same (stage 8.1).

## Decisions

**One program out of the compiler's own files.** `tools/build_lsp.sh` puts
`selfhost/00`, `08`-`45`, `82`, `89`-`92` and `lsp/` together. `selfhost/05_host.ast` has the
hooks as empty functions; the server has its own `lsp/05_host.ast` instead. There is no
second parser and no second checker, so there is nothing to keep in step. The server is
not part of the bootstrap.

**Analyze the whole program after every edit.** The front end takes about 30 ms for
14,000 lines, less than the delay after a letter. Keeping parts of an old analysis would
be the largest source of wrong answers in such a server and would save nothing anyone
can feel. What is kept: the texts of files (read again only when time or size changed),
the project with its packages, and the last program as long as nothing changed, so that
ten questions after one edit cost one analysis.

**Two passes.** The first is the compiler as it is, and the only one whose errors are
shown. Only when it stopped early does a second pass follow, with `RECOVER` on, silent,
which goes on after errors and always moves forward. So tolerance can never make a wrong
program look right, and `astra build` is not touched: in the compiler `RECOVER` is a
constant, `false`.

**Ending is caught.** `__catch()` works like `setjmp`: `__exit`, a panic (index, null,
memory) or a wrong address comes back there, up to four deep. A failure costs one
answer, not the server. A stack overflow is not caught; the nesting limits of the parser
come first.

**Memory in arenas** (`__arena`): message, program, waiting messages, project, work, and two
for texts, between which the living ones move when half of it is garbage. A session
of 2,000 edits stays at the same size (tested). A String that outlives its arena is the
typical mistake of this design; three were found while testing. With `ASTRA_LSP_TIDY=1`
the server therefore overwrites every arena it gives back and moves the texts on every
edit, and all tests run a second time in that mode.

**Rename is proven, not hoped for.** See `docs/LSP.md`. The proof is a hash over what
every name token of a program refers to, as (file, place) of the declaration, before and
after.

**The formatter moves white space only.** It works on tokens and comments, not on the
tree, so it needs no correct program and cannot lose anything. That tokens are the same
before and after is tested on every source of this repository.

**Edits come first.** During an analysis for diagnostics the input is looked at every 256
statements. An edit that has arrived ends the analysis, whose result would be old. An
analysis for a request is finished: 30 ms.

**The extension has no packages.** Its JSON-RPC client is one file. So there is no
`node_modules`, no build step and nothing to download.

## Changes to the compiler

* `runtime/runtime.asm`: `__catch`, `__uncatch`, `__capture`, `__arena`, `__arena_size`,
  `__arena_reset`, `__stdin_wait`, `__stdin_read`, `__send`, `__stamp`, `__recode`; `__canon` also
  takes a folder when the path ends in `\`. None of them can be used by programs: names
  that start with `__` are only for the compiler and `std`.
* `selfhost/08_files.ast` has helpers for paths and hashes that were in `75` and `84`.
* `astra fmt` and `astra lsp` in both compilers start `astra-lsp.exe`, which is beside the
  compiler or in `self\`; without it they say how to build it.
* `astra.toml` may have `[format]`. No other command, message or file has changed.

## Tests

`bash tests/run_lsp_tests.sh`: Node.js, no packages, no network.

* `tests/lsp/run.js`: every feature over the real protocol, damaged messages, old
  versions, cancelled requests, projects with a package (a local repository stands in
  for GitHub) without Git in `PATH`, a source typed letter by letter, sources damaged at
  random (`SEED=`, `ROUNDS=`), 2,000 edits with memory measured.
* The same with `ASTRA_LSP_TIDY=1`.
* `tests/lsp/compare.js`: diagnostics of all fixtures against `astrac check`.
* `editors/vscode/test/run.js`: the extension with a stand-in for `vscode` and the real
  server: start, crash, restart, missing server, folders, paths with spaces and umlauts;
  the grammar against the rules of the lexer on every source of the repository.
* `editors/vscode/test/real.js`, by hand: the same in the installed VS Code, and the grammar
  against VS Code's own engine.

## Results

Medians of 15 runs, conditions and all cases in `docs/STAGE14_BENCH.txt`:

| | 9 lines | 61 modules, 10,000 lines | one file, 14,038 lines |
|---|---|---|---|
| first diagnostics in a new server | 3 ms | 25 ms | 32 ms |
| diagnostics after typing | 3 ms | 26 ms | 31 ms |
| completion, hover, definition | 2 ms | 2 ms | 2 ms |
| rename, with its proof | 3 ms | 44 ms | 45 ms |
| memory in use | 5 MiB | 17 MiB | 43 MiB |

The server starts in 5 ms, a program file Windows has never seen in 120 ms. Memory does
not grow over 1,000 more edits.

Fresh build, then `bash tests/run_tests.sh` (serial, whole suite, commit `2afe513`): 5850
passed, 0 failed, exit 0 (53 minutes).

Checks before the commits: the whole suite in parallel copies 5850 passed, 0 failed;
bootstrap stage2 == stage3; 80 projects with 6 random edits each, incremental against
fresh (`tools/diff_build.sh 1 80 6`): 0 different; 160 random programs through both
compilers, half of them with modules: 0 mismatched; 400 damaged sources, half of them with
modules: the same diagnostics.

## Limits

* See "Limits" in `docs/LSP.md`.
* The strict pass stops where the compiler stops: after a syntax error the type errors of
  the rest are not shown, as on the command line.
* `workspace/symbol` and rename analyze every program they need. In a large workspace of
  loose files, each file is one.
* A rename knows the programs of the project, and of the projects in the workspace that
  use it as a path dependency. Projects outside of the workspace are not known.

## Left out

Code actions, folding, inlay hints, call hierarchy, type definition, `semanticTokens/range`,
progress messages. Publishing in the VS Code Marketplace. Debugging, as the
stage says.
