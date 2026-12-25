# Building

## Requirements

* Windows 10/11 x86-64
* NASM 3.x
* Visual Studio C++ build tools (`link.exe`)
* Windows SDK 10 (`kernel32.lib`)
* Python 3 (only for toolchain discovery)

NASM is installed repo-locally under `tools/nasm/`; the other two must already
be present.

## One-time setup

```bash
curl -L -o tools/nasm.zip https://www.nasm.us/pub/nasm/releasebuilds/3.02/win64/nasm-3.02-win64.zip
unzip -q tools/nasm.zip -d tools/
mv tools/nasm-3.02 tools/nasm
python tools/setup_toolchain.py
```

`setup_toolchain.py` writes `toolchain.conf` with absolute paths to `nasm.exe`,
`link.exe`, the SDK/MSVC import libraries, and the runtime object.

## Build the compiler

```bash
bash tools/build_compiler.sh
```

This assembles every compiler module, assembles the runtime, and links
`build/astra.exe`.

## Use it

```bash
build/astra.exe version
build/astra.exe check  examples/hello.ast
build/astra.exe build  examples/hello.ast
build/astra.exe run    examples/hello.ast
build/astra.exe clean
```

## Tests

```bash
bash tests/run_tests.sh --verbose
```

`tests/run/*.ast` are executed and their stdout compared with `*.expected`
(and stderr with `*.expected_stderr` when present). `tests/runtime/*.ast` are
executed and their **exit code** compared with `*.exit`, which is how panic
paths like division by zero are tested. `tests/diagnostics/*.ast` must fail
with the code listed in `*.expected_err`, and `tests/warnings/*.ast` must
compile successfully while emitting the warning in `*.expected_warn`.

## Troubleshooting

* `error: toolchain.conf not found` — run `python tools/setup_toolchain.py`.
* `link failed` — check that `libs=` in `toolchain.conf` points at existing
  `um/x64`, `ucrt/x64` and MSVC `lib/x64` directories.
* `error: NASM failed` — NASM prints the exact line of the generated `.asm`;
  the file is kept in `build/` for inspection.
* If a stale `LINK` environment variable is set, MSVC's linker treats it as
  default options and fails. Unset it before building.

## Projects

`astra new`, `build`, `run`, `check`, `test` and `clean` for a folder with
`astra.toml`, and `--file` for one source, are described in `docs/STAGE12.md`
(options, configuration, cache). They need `build/self/astrac.exe`
(`bash tools/bootstrap.sh`).

A project with `[dependencies]` is built from what `astra install` put into `packages\`
and never uses the network. `error: not installed: ...` or `astra.lock does not match`
means: run `astra install`. Git has to be in `PATH` for `add`, `install` and `update` of
packages from GitHub (`docs/PACKAGES.md`).

## Language server, formatter, VS Code

```bash
bash tools/bootstrap.sh             # once: build/self/astrac.exe
bash tools/build_lsp.sh             # build/self/astra-lsp.exe
node tools/package_vscode.js        # build/astra-language-VERSION.vsix
bash tests/run_lsp_tests.sh         # their tests (Node.js, no packages)
```

`astra fmt` and `astra lsp` need `astra-lsp.exe` beside `astrac.exe`. Build it again after
a change in `selfhost/` or `lsp/`. An editor may keep the old one running: the script
renames it then, and the editor has to restart the server. Setting up an editor:
`docs/EDITOR_SETUP.md`.

What follows is about the form `astra build file.ast`.

## Command line behaviour


* `--debug`, `--release` and `--ultra` conflict with each other (exit 2);
  repeating one is allowed. `check`, `tokens`, `clean`, `explain`, `version`
  and `help` take no mode flag.
* `build`, `run` and `check` warn about an unknown `--` flag and carry on.
  The warning never changes the exit status. The
  other commands refuse it. Extra file arguments and single-dash flags are
  refused (exit 2).
* File and folder names may have any character (Windows 10 1903 or later; on an older
  Windows a name that the ANSI code page cannot represent is refused, exit 2). NASM
  itself opens only names of that code page, so the `.asm` and `.obj` of `ağaç.ast`
  have another name, `a__a__~<hash>`; the executable is `build\ağaç.exe`. In a folder that
  NASM cannot open, code is assembled without line numbers for a debugger.
* The output is `build\<name>.exe`, relative to the current directory.
  `build\<name>.owner` records the source; building a different source of the
  same name is refused (exit 2) while the first one still exists.
* `build` removes the old executable just before linking, waiting about five
  seconds for it to be released. If it is still in use: exit 3, and it is kept.
  After a failed link no executable is left. Compile and assembly errors keep
  the old one.
* One `build` or `clean` at a time per directory: others wait up to 60 seconds
  (`build\.astra-lock`).
* `clean` deletes only direct children of `build\` listed in its manifest.
* `check` accepts some file names that `build` rejects (no `.ast` extension,
  over-long names).
* With a closed, invalid or read-only standard handle, output is lost and the
  exit status is unchanged. This is permitted behaviour.
