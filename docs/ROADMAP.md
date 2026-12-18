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

**Stage 5 — modules.** `#use` resolving real files, namespaces, module-private
symbols, `switch`, `macro`.

**Stage 6 — concurrency.** `async`/`await`, tasks, threads, IPC primitives.
Requires designing the scheduler before writing code; the runtime currently has
no thread support at all.

**Stage 7 — standard library.** `std.string`, `std.math`, `std.collections`,
`std.filesystem`, `std.time`, `std.process`, `std.memory`.

**Stage 8 — tooling.** `astra fmt`, `astra test`, `astra debug`, LSP server,
VS Code extension. The directory skeleton exists; none of it is implemented.

**Stage 9 — IR and optimizer.** Introduce a real intermediate representation,
then constant folding, dead code elimination, and register allocation. The
current backend emits straight from the AST, which is fine for stage 2 but will
not scale.

**Stage 10 — self-hosting.** Compile the compiler with itself. This requires
arrays, structs, strings with allocation, file I/O, and a substantially larger
language surface than exists today. It is a long-term goal, not a near-term
one.

## Known gaps to close before stage 3

* Type mismatch diagnostics underline the offending expression, but multi-line
  expressions fall back to the span of their first token.
* Float formatting is 6-digit, not shortest round-trip.
* No `return` on all paths check for non-Void functions.
* A function that falls off the end returns 0 (Void) or whatever is in `rax`
  (Int); this is not diagnosed.
* `break`/`continue` are validated, but unreachable-code analysis does not
  exist, so `return` followed by statements is silent.
* Very deep recursion exhausts the 64 MiB stack; this now prints
  `astra: stack overflow` and exits 101 (see `docs/ABI_HARDENING.md`).
