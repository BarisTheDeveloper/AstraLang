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

Not released yet. The language, the self-hosted compiler, modules, projects, packages, the
language server and the everyday conveniences of Stage 15 (`docs/STAGE15.md`) are done; the
language can still change before 1.0.

Working today:

* `Int`, `Float`, `Bool`, `Char`, `String`, `Void`
* typed variable declarations, `const`, `global` (scalars, structs, arrays)
* `process` functions with up to 16 parameters, return values, recursion
* `if`/`else`, `while`, `for`, `break`, `continue`
* `for each`, `switch` with cases that end by themselves
* **enums**, which print as their names; a `switch` over one must name every value
* full operator set with correct precedence, short-circuit `&&`/`||`
* **structs**: declarations, field read/write, nested structs, value semantics
  (copy on init and on assignment)
* **methods** on structs: `p.move(1, 2)` with `self`, `Point.make(1, 2)` without
* **generics**: `struct Pair[A, B] { ... }`, `process larger[T](T a, T b) -> T`, compiled
  for the types they are used with; `x[i]` and `for each` for structs of your own
* **lists, queues and maps** of any type: `collections.List[Int] xs; xs.push(3);`
* text: `"Hello ${name}"`, `+`; `let x = 5;`; array literals `[1, 2, 3]`
* **fixed-size arrays**: `Int[4] xs;`, multi-dimensional, arrays of structs and
  inside structs, bounds checked at compile time and at run time
* **functions** take and return structs and arrays by value, and pointers
  (`docs/FUNCTION_ABI.md`); `Bool` and `Char` support `==` and `!=`
* **pointers**: `Ptr[T]`, `null`, `&`, `*`, `new T`, `delete p;`. Memory is
  freed by itself, `return &x` is fine, null and use after `delete` stop the program
  (`docs/POINTER_DESIGN.md`)
* `io.print` / `io.println` / `io.eprint` / `io.eprintln`
* integer `/` and `%` by zero, and out-of-bounds indexes, exit 101 with a
  message on stderr
* diagnostics with source excerpts and carets
* CLI: `new`, `build`, `run`, `check`, `test`, `clean`, `add`, `remove`, `install`,
  `update`, `list`, `tree`, `fmt`, `lsp`, `explain`, `tokens`, `version`
* **projects** with `astra.toml`, debug and release profiles, and incremental
  builds: only modules that a change can affect are compiled again
  (`docs/STAGE12.md`)
* **packages** from GitHub and from folders: `astra add owner/repo`, `astra.lock`,
  exact and repeatable versions, offline builds, no registry (`docs/PACKAGES.md`)
* a **language server** made of the compiler's own front end, and an extension for
  **VS Code**: errors while you type, completion, hover, navigation, checked rename,
  highlighting (`docs/EDITOR_SETUP.md`)
* a **formatter**, `astra fmt` (`docs/LSP.md`)
* **modules**: `#use "file.ast"`, `#use std.name`, `pub` and private declarations,
  `module.name` (`docs/LANGUAGE_SPEC.md`, section 8)
* a **standard library** in Astra: `std.io`, `std.string`, `std.math`,
  `std.convert`, `std.memory`, `std.collections`, `std.fs`, `std.sys` (`docs/STDLIB.md`)
* about 7500 automated tests (`bash tests/run_tests.sh`)

Not implemented: heap arrays (use `List[T]`), pointer arithmetic, classes,
`AnyType`, namespaces, macros, async, threads,
exceptions, inlining and loop optimisation.

Known limitations are listed in `CLAUDE.md`.

## Layout

```
compiler/     the compiler (NASM): lexer, parser, sema, codegen, diagnostics, CLI
runtime/      freestanding runtime (NASM, kernel32 only)
std/          the standard library, written in Astra
examples/     sample programs; beginner/ has 15 small ones in learning order
tests/        run + diagnostics test suites
docs/         specification, architecture, memory model, roadmap
selfhost/     the compiler written in Astra
tools/        NASM, toolchain discovery, build and bootstrap scripts
lsp/          the language server and formatter, with the front end of selfhost/
editors/      the extension for VS Code
```

## Building

```bash
python tools/setup_toolchain.py     # once: finds nasm/link/SDK
bash tools/build_compiler.sh        # builds build/astra.exe
bash tests/run_tests.sh             # runs the suite
```

Projects need the compiler written in Astra as well, made once by
`bash tools/bootstrap.sh`:

```bash
build/astra.exe new hello
build/astra.exe run hello
build/astra.exe build --file examples/hello.ast --output hello.exe --release
```

A project uses a package after `astra add owner/repo` in its folder
(`docs/PACKAGES.md`); this needs Git.

For an editor, build the language server, too, and see `docs/EDITOR_SETUP.md`:

```bash
bash tools/build_lsp.sh             # build/self/astra-lsp.exe
```

Details and troubleshooting: `docs/BUILDING.md`.

## Honest notes

* Windows x86-64 only. There is no ARM64 backend and none is claimed.
* The default backend optimises within basic-block chains and allocates
  registers (`--no-opt` turns the optimiser off, `--ast` selects the old
  backend). `--release` and `--ultra` only drop debug information.
* Frames are sized per function (up to 32 MiB of locals, 64 MiB of stack).
  Running out of stack prints `astra: stack overflow` and exits 101.
  See `docs/COMPILER_ARCHITECTURE.md` and `docs/ABI_HARDENING.md`.
* Memory is freed by itself when nothing uses it any more; `delete` is optional, and using
  an object after it stops the program. `docs/ABI_HARDENING.md` classifies the known
  limitations.
* Integer overflow stops the program (`math.wrapping_add` and the like wrap). A shift count outside 0..63 is an error at
  compile time (literal) or a runtime panic.
* Float printing is 6 fractional digits, not shortest round-trip.
* Runtime failures (integer overflow, division by zero, index out of bounds, null dereference, use after `delete`, bad `delete`, out of memory, stack overflow) print to stderr and exit
  with code 101. There is no unwinding.
* A second compiler, written in Astra (`selfhost/`), is built by the NASM one
  and then builds itself to identical output (`bash tools/bootstrap.sh`). It
  prints the same diagnostics as the NASM one and is part of the test suite. The
  runtime stays NASM, and `nasm.exe` and `link.exe` are still needed. See
  `docs/STAGE8_SELF_HOSTING.md` and `docs/STAGE8_1_HARDENING.md`.

## Documentation

| File | Contents |
|------|----------|
| `docs/BEGINNER_GUIDE.md` | first steps, for people who have never written Astra |
| `docs/LANGUAGE_SPEC.md` | exactly what the current compiler accepts |
| `docs/COMPILER_ARCHITECTURE.md` | pipeline, data structures, ABI, frame layout |
| `docs/FUNCTION_ABI.md` | calling convention, aggregates by value, frame layout, registers |
| `docs/ABI_HARDENING.md` | compiler limits and a classification of every known limitation |
| `docs/SEMANTICS_AUDIT.md` | edge-case behaviour: findings, fixes and what is unresolved |
| `docs/LIFETIME_ANALYSIS.md` | pointers to local variables: which variables live on the heap |
| `docs/STAGE8_SELF_HOSTING.md` | the compiler written in Astra: bootstrap, design, limits |
| `docs/STAGE8_1_HARDENING.md` | its verification, stress and differential tests, performance |
| `docs/MEMORY_MODEL.md` | stack/global layout, what allocation exists |
| `docs/POINTER_DESIGN.md` | pointer and heap semantics, and what can go wrong |
| `docs/STDLIB.md` | the standard library: every module and function |
| `docs/STAGE11.md` | the module system: design, rules, limits, tests |
| `docs/STANDARD_LIBRARY.md` | what generated code calls in the runtime |
| `docs/PLATFORM_SUPPORT.md` | supported targets, explicitly unsupported ones |
| `docs/ROADMAP.md` | stage-by-stage plan and known gaps |
| `docs/ARCHITECTURE_REVIEW_STAGE3_9.md` | what was verified before Stage 4, and what remains |
| `docs/PERFORMANCE_BASELINE_STAGE3_9.md` | compile time and memory measurements |
