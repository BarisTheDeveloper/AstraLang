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

## START HERE — do not rebuild anything

Everything below is **already implemented, committed and passing**. Do not
re-implement it, do not "restructure it first", do not regenerate the compiler.
Your job starts at the *What is left* checklist.

Done and verified (37 tests cover it):

| Area | State | Commit |
|---|---|---|
| lexer, parser, AST, sema, codegen, CLI, diagnostics | working | `f501862` and earlier |
| lexer error recovery on malformed input | working (exit 1, no hang) | `fb01e03` |
| diagnostics fail-closed + `E0200` param limit | working | `e60f3fb` / `262f28a` / `4c7c57d` |
| struct declarations, field access, non-zero offsets | working | `fb01e03` |
| nested structs, depth 2 and 3 | working | verified, no code change needed |
| struct value semantics (copy on init and assignment) | working | `0ec6d19` |
| signed struct-size compare + deferral in sizing | working | `c33c26c` |
| duplicate fields / unknown field types / recursive layouts | working (`E0117`, `E0111`, `E0118`) | `edf9de3` |
| global structs (real size, valid `lea`) | working | `edf9de3` |
| test runner hardening (CRLF, markers, stderr, no-exe-after-error) | working | `aecf6fa` |

Verify before you touch anything:

```bash
bash tools/build_compiler.sh && bash tests/run_tests.sh   # expect 37/37
```

If that is green, the baseline is intact and you have not broken anything yet.

## What is left — do these in order

Each item is a self-contained commit. Run the suite after every one; it must
stay green.

### 1. Struct parameters and returns (P0, silent miscompilation)

Right now a struct argument passes 8 bytes and a struct return copies 8 bytes,
with **no diagnostic**. Pick one:

* **Reject** (small, honest, recommended first): in `sema.asm` `check_fn` /
  call checking, if a parameter or return type has `ty_kind == TY_STRUCT`,
  report a new `E0202` "struct parameters/returns are not supported yet"
  (register it in all five places — see invariant 4). Add a diagnostics test
  that asserts exit 1 and no `.exe`.
* **Implement** (larger): hidden pointer argument for parameters, hidden
  destination pointer in `rcx` for returns, and matching call-site code in
  `codegen.asm`. Only attempt this with tests for both directions.

Do not leave it silent. Silent is the one option that is not acceptable.

### 2. Wire the diagnostic registration guard (P1)

`docs/REVIEW_DIAG_REGISTRATION.md` contains a complete, mutation-tested awk
gate (checks C1–C10) and the one-line hook for `tools/build_compiler.sh`.
Integrate it, then prove it: comment out one `codetab` entry, confirm the build
refuses and leaves no `astra.exe`, restore it.

### 3. Struct diagnostics polish (P1)

* Some struct errors still land on the token after `}` — copy
  `TK_LINE/TK_COL/TK_SLEN` from the name token onto the `N_STRUCT` node in
  `parse_struct`.
* Add `.expected_err_full` fixtures so line **and** column are asserted, not
  just the message text. (`diag_one` in the runner already supports the file;
  no fixture uses it yet.)

### 4. Close the remaining struct P0s

* **Array-of-struct field size == 0** (`struct S { P[1] xs; Int tail; }` writes
  `tail` to the return address). Root cause: `ty_array` caches
  `ty_size(elem)*len` while the element is still `TY_NAMED`, and
  `ty_recount_arrays` runs after sizing is frozen. This one blocks on item 5.
* **Non-lvalue struct copy** (`P q = mk();`): `cg_addr` emits nothing for a
  non-lvalue and `emit_agg_copy` still emits `rep movsb`. Reject it in sema
  until a temporary-object strategy exists.

### 5. Then, and only then: arrays

`Int[4] xs;` is the documented syntax (see `docs/STAGE3_CONTRACTS.md`).
Inline storage in the frame, length part of the type, unsigned `cmp/jb` bounds
check so negative indices fail too. Do not decay to pointers. Do not add array
literals or array assignment in the first cut.

### 6. After arrays: heap and pointers

`Ptr[T]`, `null`, `&`, `*`, `new`/`delete` with a 32-byte header and
double-free detection — full contract in `docs/STAGE3_CONTRACTS.md`. No
pointer arithmetic. Do not start this before arrays are green.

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

See **What is left** above — six ordered items, starting with struct
parameters and returns. Do not start arrays, heap or pointers before the
struct work in items 1–4 is closed out.
