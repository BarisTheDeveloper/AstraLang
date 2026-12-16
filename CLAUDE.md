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
| HEAD | `edf9de3` |
| Tests | **37/37 passing** |
| Phase | Stage 3.2 (struct memory safety) — Phases A/B/C done, D/E not |

Working: Int/Float/Bool/Char/String/Void, typed declarations, `const`,
`global`, `process` functions (max 4 params), if/while/for/break/continue,
full operator set, `io.print/println/eprint/eprintln`, struct declarations,
field access, nested structs (depth 2–3), struct value copy (init and
assignment), global structs, diagnostics E0001–E0300 + W0001.

Not implemented: **arrays, heap, pointers**, classes, methods, generics,
`AnyType` runtime info, modules, async, exceptions, IR, optimisation.
Struct **parameters and returns are unsupported and currently miscompile
silently** — that must become a diagnostic, not stay silent.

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
   counting down from `rbp`. `FRAME_LOCAL_MAX 3904`, args at `ARGBASE 4096`,
   temporaries at `TEMPBASE 4608`.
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

## Known defects (verified, not fixed)

* **P0 — array-of-struct field sizes zero.** A field `P[n]` contributes 0 bytes
  because `ty_array` caches `ty_size(elem)*len` while the element is still
  `TY_NAMED`; `struct S { P[1] xs; Int tail; }` writes `tail` to the return
  address (exit 139). Needs arrays.
* **P0 — non-lvalue struct copy.** `P q = mk();` emits a wild `rep movsb`
  because `cg_addr` emits nothing for a non-lvalue.
* **P0 — struct params/returns.** Params: no frame-limit check, only 8 bytes
  passed. Returns: 8 bytes copied. Both silent.
* **P1 — registration guard** is designed (`docs/REVIEW_DIAG_REGISTRATION.md`,
  mutation-tested) but not wired into the build.
* **P1 — spans**: some struct diagnostics still point at the token after `}`.
* **P2**: >256 fields / >64 structs silently dropped; `rep movsb` emitted
  without `cld`; block scopes never release slots; `global Q q = p;` silently
  zero-initialises.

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

## Where to go next

Order matters — each step depends on the previous one being green:

1. **Struct params/returns**: either implement the hidden-pointer ABI or reject
   with a diagnostic (`E0202`). Silently wrong code is the worst option.
2. **Wire the registration guard** (`docs/REVIEW_DIAG_REGISTRATION.md`).
3. **Arrays** — this also unblocks the P0 array-of-struct size bug.
4. Then **heap** and **pointers** (`Ptr[T]`, `&`, `*`, `null`), per
   `docs/STAGE3_CONTRACTS.md`.

Do not start arrays/heap/pointers until the struct work above is closed out.
