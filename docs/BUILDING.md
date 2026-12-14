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
