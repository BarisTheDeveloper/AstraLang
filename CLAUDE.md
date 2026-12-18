# CLAUDE.md — working on Astra

Handoff notes for an AI coding agent continuing this project. Read this before
touching anything; it records the constraints, the commands, and the traps that
have already cost real debugging time.

## What this is

Astra is a statically typed, native-compiled language for Windows x86-64.
The **compiler is written entirely in NASM assembly** (~12,250 lines across
`compiler/` and `runtime/`). It emits NASM text, assembles with `nasm.exe` and
links a Windows PE with MSVC `link.exe`.

```
source.ast -> lexer -> parser -> AST -> sema -> NASM text -> nasm.exe -> link.exe -> .exe
```

**Hard constraints — do not violate:**

* No C, C++, Rust, Python or TypeScript anywhere in the compiler or runtime.
  Python appears only in `tools/setup_toolchain.py` (toolchain discovery).
* Windows x86-64 only. No ARM64, no ELF, no Mach-O.
* The runtime is freestanding: `kernel32` only, no CRT. Do not reintroduce
  `msvcrt` — `sprintf` silently prints `0` without CRT initialisation, which is
  why the float formatter is hand-written.
* Never claim a feature works without an executable test. Never weaken or
  delete a test to make a change pass.

## State right now

| | |
|---|---|
| Branch | `stage3-wip` |
| Tests | **426/426 passing** (over 10 minutes) |
| Phase | Stage 3.5-B — pointer lifetime analysis (`E0120`) implemented with documented limits; aggregate params/returns, pointers, `new`/`delete` done; Stage 3 open |

Working: Int/Float/Bool/Char/String/Void, typed declarations, `const`,
`global`, `process` functions (max 4 params), if/while/for/break/continue,
full operator set, `io.print/println/eprint/eprintln`, structs (value copy,
nesting, globals), fixed-size inline arrays (multi-dim, of structs, in structs,
bounds checked), `Ptr[T]`/`null`/`&`/`*`/`new`/`delete`
(`docs/POINTER_DESIGN.md`). `docs/LANGUAGE_SPEC.md` describes the accepted
language.

Functions pass and return structs and arrays by value (`docs/FUNCTION_ABI.md`;
caller copies, result address in `r10`). Escape rule `E0120` is a conservative, flow-insensitive lifetime analysis
(`docs/LIFETIME_ANALYSIS.md`): it rejects returning, storing in a global or
storing through outside pointers a possible local address, with function
summaries. It is not memory safety.

Not implemented: heap arrays, classes, methods, generics, `AnyType`
runtime info, modules, async, exceptions, IR, optimisation.

Verify before you touch anything:

```bash
bash tools/build_compiler.sh && bash tests/run_tests.sh   # expect 426/426
```

The build script used to skip the link step under Git Bash and report a stale
`astra.exe` as built. It now deletes the old exe first; keep it that way.

## What is left

Nothing is queued. Open candidates, in no order: heap arrays and `p[i]`, the
known defects below, `struct S { Void v; }` and `AnyType` parameters (still
accepted), a missing-return diagnostic.

**Out of scope until explicitly asked:** classes, generics, modules, async,
exceptions, `AnyType` runtime type info, IR, optimisation, self-hosting.

## Ground rules that keep this project honest

* One logical change per commit; full suite between commits.
* Never weaken, skip or delete a test to make a change pass.
* Never claim a feature works because it compiles — compile, assemble, link,
  execute, compare output.
* When a fix turns out to be wrong, revert it in the message, not silently.

## Build and test

```bash
python tools/setup_toolchain.py     # once: finds nasm/link/SDK, writes toolchain.conf
bash tools/build_compiler.sh        # -> build/astra.exe
bash tests/run_tests.sh             # full suite
bash tests/run_tests.sh --verbose   # per-test names
```

CLI: `build/astra.exe {build,run,check,clean,explain,tokens,version} <file.ast>`

Run the compiler from the repo root: the driver resolves `build\<base>.asm`
relative to the **current directory**, so running a fixture from elsewhere
gives a misleading `NASM failed` (exit 3).

## Repository map

```
compiler/astra.inc      all shared constants: TT_* tokens, N_* node kinds,
                        TY_* types, NA_* node field offsets, E_* codes, externs
compiler/mem.asm        bump arena, growable string builders (sb_*), b2_* text
                        buffers, Win32 file/process layer, mem_eq
compiler/lexer.asm      source -> tokens
compiler/type.asm       type table: one 32-byte descriptor per type
compiler/parser.asm     recursive descent + precedence climbing -> AST
compiler/sema.asm       symbol tables, scopes, struct table, type checking
compiler/codegen.asm    AST -> NASM text
compiler/diagnostics.asm table of diagnostic codes + Rust-style rendering
compiler/main.asm       CLI, toolchain config, build/run/check/clean
runtime/runtime.asm     freestanding runtime: printing, str_eq, alloc, panic
tests/run_tests.sh      runner (see below)
docs/                   spec, architecture, memory model, roadmap, stage logs
```

## Invariants that will bite you

1. **Type ids are table indices.** `NA_TTYPE` holds an index into the type
   table in `type.asm`; primitives sit at indices 1..8 so old `cmp eax, TY_INT`
   code still works. Composite types are `TY_STRUCT`/`TY_ARRAY`/`TY_PTR`.
   Comparing a type *id* against a type *kind* compiles and is wrong — use
   `ty_kind`.
2. **Aggregate value convention.** `cg_expr` leaves the **address in `rax`**
   for structs/arrays; scalars leave the value in `rax`, Float in `xmm0`.
   Copying is an explicit byte move (`emit_agg_copy` -> `rep movsb`), never a
   pointer alias.
3. **Locals are byte offsets**, not slot indices (`sm_slot_bytes`), 8-aligned,
   counting down from `rbp`. `FRAME_LOCAL_MAX 3904`, saved `r10` at `rbp-4000`,
   temporaries at `TEMPBASE 4608` (`TEMP_MAX 444`). Call arguments are staged in
   temporaries; aggregate copies and results live in per-call blocks of locals.
4. **Diagnostic codes live in five places**: `%define E_*` in `astra.inc`,
   `codetab` in `diagnostics.asm`, the `cs_*` code strings, the `ct_*` titles
   (+ `CODE_COUNT`), and the `codes:` list in `main.asm` for `astra explain`.
   An unregistered code is now fatal (`dg_ice`, exit 3), so forgetting one
   turns a normal error into a compiler crash. This has already happened once.
5. **Node field widths.** `NA_LEN` (+76) and `NA_SPAN` (+80) are adjacent i32s;
   reading `NA_LEN` as a qword swallows the span and makes every name lookup
   fail. Two separate bugs came from exactly this.
6. **Callee-saved discipline.** `rbx`, `r12`–`r15`, `rsi`, `rdi` must be saved
   by any helper that uses them. Several crashes traced to helpers clobbering
   `r12`/`r13` and to reading a child pointer with `mov eax, [node+NA_A]`
   (truncates to 32 bits).

## Known defects

* `build/.astra-artifacts.txt` and `runtime/runtime.obj` are tracked and change
  on every build; restore them before committing unless the runtime changed.
* `E0120` is conservative: it rejects some safe code (marks are per variable and
  never cleared, a value read through a parameter carries its mark) and does
  not detect use of a pointer after its block ends, heap aliasing or use after
  `delete`. See `docs/LIFETIME_ANALYSIS.md`.
* Each call site keeps its own aggregate copy space (no slot reuse), so many
  calls with big aggregates exhaust the 3904 bytes; `E0201` repeats per site.
* **P2**: `rep movsb` is emitted without `cld`, and generated code does not
  preserve `rsi`/`rdi`.
* **P2**: a block whose locals have their address taken keeps its frame slots
  (so a stale pointer never aliases another variable); such arrays in sibling
  blocks add up against the 3904-byte limit. Other blocks reuse slots.
* Stack overflow (about 8000 frames) crashes without a message.

## Test runner contract

* `tests/run/*.ast` — needs `.expected` (stdout). Optional `.expected_stderr`.
  Unexpected stderr fails the test.
* `tests/runtime/*.ast` — needs `.exit` (exact exit code) and optional
  `.expected` / `.expected_stderr`.
* `tests/warnings/*.ast` — needs `.expected_warn`; must exit 0.
* `tests/diagnostics/*.ast` — needs `.expected_err`; must exit 1, emit that
  line, **and** `astra build` must fail leaving no `.exe`.
* A fixture missing its marker file is a **failure**, not a skip.
* Line endings are normalised, so a CRLF checkout does not fail everything.

## Working method that has produced correct results here

* Commit a green checkpoint before starting; keep unverified work off the main
  line.
* One logical fix per commit, full suite between them.
* When a bug is mysterious, add a **one-byte probe** (`diag_write` of a letter
  derived from the value) and bisect — reasoning about register flow in 12k
  lines of hand-written assembly has repeatedly produced wrong theories.
* Reproduce every claimed bug yourself before acting on a report; several
  confident diagnoses were wrong about the cause (though right that something
  was broken).
* Verify by executing: compile -> assemble -> link -> run -> compare output.
  Reading generated `.asm` is not proof.
