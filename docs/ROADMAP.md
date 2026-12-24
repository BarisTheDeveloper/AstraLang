# Roadmap

The rule for every stage: a small, correct, working compiler beats a large
unfinished one. Each stage below is only marked done when its tests pass.

## Done

**Stage 0 — toolchain.** NASM + MSVC linker discovery, freestanding runtime that
prints strings, integers, booleans, chars and floats without a CRT.

**Stage 1 — hello world.** Lexer, parser, minimal codegen, `astra build`
producing a working PE. Verified.

**Stage 2 — core language.** Variables, `const`, `global`, arithmetic with
correct precedence, comparisons, logical operators, `if`/`else`, `while`,
`for`, `break`/`continue`, functions with up to four parameters, recursion,
strings, floats, diagnostics E0001–E0300 with source excerpts, CLI
(`build`, `run`, `check`, `clean`, `explain`, `tokens`), automated test suite.

## Next, in order

**Stage 3 — types and aggregates.** Structs, arrays, `AnyType` with real
runtime type tags, generic type parameters, member access, `for each`.
This is the first stage that needs heap allocation, so it also brings
`astra_alloc` into the language surface and makes `new`/ownership rules
explicit.

**Stage 4 — classes and methods.** Class declarations, `init`, visibility
(`priv`/`pub`/`prot` become meaningful), method dispatch, `override`.

**Stage 5 — modules.** Done, as "Stage 11" of the stage logs: `docs/STAGE11.md`.
Namespace blocks, `switch` and `macro` are not.

**Stage 6 — concurrency.** `async`/`await`, tasks, threads, IPC primitives.
Requires designing the scheduler before writing code; the runtime currently has
no thread support at all.

**Stage 7 — standard library.** The first part is done (`docs/STDLIB.md`: io,
string, math, convert, memory, collections, fs); `std.time`,
`std.process` and the others are not.

**Stage 8 — tooling.** Projects, incremental builds, `astra new` and `astra test`
are done (`docs/STAGE12.md`), packages from GitHub (`docs/PACKAGES.md`), and `astra fmt`, the
language server and the VS Code extension (`docs/STAGE14.md`). A debugger and a profiler are not.

**Stage 9 — IR and optimizer.** Introduce a real intermediate representation,
then constant folding, dead code elimination, and register allocation. The
current backend emits straight from the AST, which is fine for stage 2 but will
not scale.

**Stage 10 — self-hosting.** Done early, under the name "Stage 8" in the stage
logs: see `docs/STAGE8_SELF_HOSTING.md`. The runtime is still NASM.

## Known gaps to close before stage 3

* Type mismatch diagnostics underline the offending expression, but multi-line
  expressions fall back to the span of their first token.
* Float formatting is 6-digit, not shortest round-trip.
* No `return` on all paths check for non-Void functions.
* A non-`Void` function that falls off the end returns zero; this is not
  diagnosed (`ABI_HARDENING.md`).
* `break`/`continue` are validated, but unreachable-code analysis does not
  exist, so `return` followed by statements is silent.
* Very deep recursion exhausts the 64 MiB stack; this now prints
  `astra: stack overflow` and exits 101 (see `docs/ABI_HARDENING.md`).
