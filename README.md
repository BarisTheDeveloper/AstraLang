# Astra

A compiled, statically typed, low-level language for Windows x86-64.

**The compiler is written in NASM assembly** — no C, no Rust, no Python, no
TypeScript anywhere in the compiler or runtime. It parses `.ast` source,
type-checks it, emits x86-64 NASM, assembles with `nasm.exe` and links a native
PE with MSVC `link.exe`.

```
$ build/astra.exe run examples/hello.ast
built build\hello.exe
Hello, Astra!
```

## Status

Stage 2 of the roadmap: a small language that actually works end to end.

Working today:

* `Int`, `Float`, `Bool`, `Char`, `String`, `Void`
* typed variable declarations, `const`, `global`
* `process` functions with up to 4 parameters, return values, recursion
* `if`/`else`, `while`, `for`, `break`, `continue`
* full operator set with correct precedence, short-circuit `&&`/`||`
* `io.print` / `io.println` for every supported type, plus `io.eprint` /
  `io.eprintln` writing to stderr
* `break`/`continue` are rejected outside a loop (`E0110`)
* integer `/` and `%` are guarded: division by zero prints to stderr and exits
  101 instead of faulting
* diagnostics `E0001`–`E0300` with source excerpts and carets
* CLI: `build`, `run`, `check`, `clean`, `explain`, `tokens`, `version`
* 22 automated tests (`bash tests/run_tests.sh`): run, runtime, warning and
  diagnostics suites

Not implemented, and rejected with `E0300` rather than silently ignored:
classes, structs, enums, generics, `AnyType`, namespaces, modules, macros,
`switch`, `async`, threads, exceptions, pointers, IR, and any optimisation.
See `docs/ROADMAP.md`.

## Layout

```
compiler/     the compiler (NASM): lexer, parser, sema, codegen, diagnostics, CLI
runtime/      freestanding runtime (NASM, kernel32 only)
std/          standard library modules (std.io implemented via the runtime)
examples/     sample programs
tests/        run + diagnostics test suites
docs/         specification, architecture, memory model, roadmap
tools/        NASM, toolchain discovery, build script
lsp/ debugger/ formatter/ vscode-extension/   skeleton only, no code yet
```

## Building

```bash
python tools/setup_toolchain.py     # once: finds nasm/link/SDK
bash tools/build_compiler.sh        # builds build/astra.exe
bash tests/run_tests.sh             # runs the suite
```

Details and troubleshooting: `docs/BUILDING.md`.

## Honest notes

* Windows x86-64 only. There is no ARM64 backend and none is claimed.
* No optimisation passes: `--release` and `--ultra` currently only drop debug
  information. `--ultra` does not optimise anything.
* Every function reserves a fixed 8 KiB frame; that is a deliberate
  simplification, documented in `docs/COMPILER_ARCHITECTURE.md`.
* Float printing is 6 fractional digits, not shortest round-trip.
* Runtime failures (integer division by zero, panic) print to stderr and exit
  with code 101. There is no unwinding.
* The compiler is not self-hosting. Self-hosting is stage 10 and needs arrays,
  structs and heap allocation first.

## Documentation

| File | Contents |
|------|----------|
| `docs/LANGUAGE_SPEC.md` | exactly what the current compiler accepts |
| `docs/COMPILER_ARCHITECTURE.md` | pipeline, data structures, ABI, frame layout |
| `docs/MEMORY_MODEL.md` | stack/global layout, what allocation exists |
| `docs/STANDARD_LIBRARY.md` | implemented runtime surface and gaps |
| `docs/PLATFORM_SUPPORT.md` | supported targets, explicitly unsupported ones |
| `docs/ROADMAP.md` | stage-by-stage plan and known gaps |
