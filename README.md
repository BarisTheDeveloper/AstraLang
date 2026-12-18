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

Stage 3.4: structs, fixed-size arrays, typed pointers, single-object heap
allocation and aggregate function parameters and returns work end to end.
Stage 3 is not finished.

Working today:

* `Int`, `Float`, `Bool`, `Char`, `String`, `Void`
* typed variable declarations, `const`, `global` (scalars, structs, arrays)
* `process` functions with up to 4 parameters, return values, recursion
* `if`/`else`, `while`, `for`, `break`, `continue`
* full operator set with correct precedence, short-circuit `&&`/`||`
* **structs**: declarations, field read/write, nested structs, value semantics
  (copy on init and on assignment)
* **fixed-size arrays**: `Int[4] xs;`, multi-dimensional, arrays of structs and
  inside structs, bounds checked at compile time and at run time
* **functions** take and return structs and arrays by value, and pointers
  (`docs/FUNCTION_ABI.md`); `Bool` and `Char` support `==` and `!=`
* **pointers**: `Ptr[T]`, `null`, `&`, `*`, `new T`, `delete p;` (not memory
  safe; see `docs/POINTER_DESIGN.md`)
* `io.print` / `io.println` / `io.eprint` / `io.eprintln`
* integer `/` and `%` by zero, and out-of-bounds indexes, exit 101 with a
  message on stderr
* diagnostics with source excerpts and carets
* CLI: `build`, `run`, `check`, `clean`, `explain`, `tokens`, `version`
* 311 automated tests (`bash tests/run_tests.sh`)

Not implemented: heap arrays, pointer arithmetic, classes, methods, enums,
generics, `AnyType`, namespaces, modules, macros, `switch`, async, threads,
exceptions, IR and optimisation.

Known limitations are listed in `CLAUDE.md`.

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
* Runtime failures (division by zero, index out of bounds, panic) print to stderr and exit
  with code 101. There is no unwinding.
* The compiler is not self-hosting. Self-hosting is stage 10.

## Documentation

| File | Contents |
|------|----------|
| `docs/LANGUAGE_SPEC.md` | exactly what the current compiler accepts |
| `docs/COMPILER_ARCHITECTURE.md` | pipeline, data structures, ABI, frame layout |
| `docs/FUNCTION_ABI.md` | calling convention, aggregates by value, frame layout |
| `docs/MEMORY_MODEL.md` | stack/global layout, what allocation exists |
| `docs/POINTER_DESIGN.md` | pointer and heap semantics, and what is unsafe |
| `docs/STANDARD_LIBRARY.md` | implemented runtime surface and gaps |
| `docs/PLATFORM_SUPPORT.md` | supported targets, explicitly unsupported ones |
| `docs/ROADMAP.md` | stage-by-stage plan and known gaps |
