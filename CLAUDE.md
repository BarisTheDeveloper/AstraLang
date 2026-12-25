# CLAUDE.md — working on Astra

Handoff notes for an AI coding agent continuing this project. Read this before
touching anything; it records the constraints, the commands, and the traps that
have already cost real debugging time.

## What this is

Astra is a statically typed, native-compiled language for Windows x86-64.
The **compiler is written entirely in NASM assembly** (~19,000 lines across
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
| Tests | **8609/8609** expected (about 25 minutes; needs Node.js; `SKIP_SELF=1` leaves out the self-hosted part; `bash tools/run_tests_parallel.sh` runs the same tests in parallel copies on all threads in about 6 minutes, with `2` behind it on two) |
| Phase | Stage 3.9 — architecture review done (`docs/ARCHITECTURE_REVIEW_STAGE3_9.md`); aggregate params/returns, pointers, `new`/`delete` done. Stages 4 and 5: typed IR, validator and lowering of the whole accepted language, **not integrated** (`docs/STAGE4_PROGRESS.md`, `docs/STAGE5_PROGRESS.md`) |

Working: Int/Float/Bool/Char/String/Void, typed declarations, `const`,
`global`, `process` functions (max 16 params), if/while/for/break/continue,
`for each`, enums, `switch`, full operator set, `io.print/println/eprint/eprintln`, structs (value copy,
nesting, globals, methods), fixed-size inline arrays (multi-dim, of structs, in structs,
bounds checked), `Ptr[T]`/`null`/`&`/`*`/`new`/`delete`
(`docs/POINTER_DESIGN.md`). `docs/LANGUAGE_SPEC.md` describes the accepted
language.

Functions pass and return structs and arrays by value (`docs/FUNCTION_ABI.md`;
caller copies, result address in `r10`). A local whose address may outlive it (`return &x`) lives
on the heap (`docs/LIFETIME_ANALYSIS.md`): in the seed `sm_heap_fn` rewrites the tree, in the
self-hosted compiler places go through a pointer (`ON_HEAP`). Both must decide alike.

**Stage 7**: the IR backend (`irlower` -> `irverify` -> `iropt` -> `irgen`,
`irframe` for frame layout) is the default for `build|run|check`; `--ast` selects
the old AST backend, `--no-opt` turns the optimiser off. Neither falls back.
See `docs/STAGE7_*.md`. `tools/run_ir_tests.sh` runs every executable fixture
through it (also `--no-opt`, `--ast`); `tools/diff_test.sh` compares the
backends on random programs; `tools/bench.sh` benchmarks.

Methods, generics (`struct List[T]`, `process max[T]`), `x[i]` on structs and
`std.collections.List/Queue/Map`: section 3 of the language specification.

Not implemented: heap arrays, classes, `AnyType`
runtime info, async, exceptions, cross-block optimisation, inlining.

Verify before you touch anything:

```bash
bash tools/build_compiler.sh && bash tests/run_tests.sh   # expect 8609/8609
```

The build script used to skip the link step under Git Bash and report a stale
`astra.exe` as built. It now deletes the old exe first; keep it that way.

## What is left

Stage 15, the everyday conveniences, is done (`docs/STAGE15.md`). No stage is planned behind
it; Astra is not released yet. After it, in December 2026: memory frees itself, use after `delete`
and an `Int` that overflows stop the program, addresses of local variables can be kept, long paths.
Candidates: the known defects below, and what a first release needs (one download without NASM and the Microsoft linker, a licence, examples).

**Out of scope until explicitly asked:** classes, async, exceptions, `AnyType` runtime type info.

**Stage 8 (done)**: `selfhost/` is a second compiler written in Astra, built by
the seed and then by itself (`bash tools/bootstrap.sh`, stage2 == stage3). The
seed stays the reference implementation and the one the test suite runs: a
change to the language or to a diagnostic goes into both. See
`docs/STAGE8_SELF_HOSTING.md`. `tools/diff_test.sh` with `SELF=` compares them.

**Stage 8.1 (done)**: the suite bootstraps and tests the self-hosted compiler
(`SKIP_SELF=1` to leave it out), and its diagnostics must match the seed's byte
for byte. `tools/diff_diag.sh` mutates fixtures and compares both;
`tools/test_stress.sh` covers large, deep and malformed input. See
`docs/STAGE8_1_HARDENING.md`.

**Stage 11 (done)**: modules and the standard library (`docs/STAGE11.md`,
`docs/STDLIB.md`). A module is one file; a declaration `f` of module N is `f@N`
inside both compilers, and a line number carries its module (seed: above bit 24,
self-hosted: above bit 32), so mask it before printing. Names are bound just
before an expression is checked (`compiler/module.asm`, `selfhost/25_modules.ast`);
later passes know nothing of modules. After a change there also run
`MODULES=1 bash tools/diff_diag.sh`, `MODULES=1 ... tools/diff_test.sh` and
`bash tools/test_selfhost_modules.sh`. `std/` is found relative to the compiler's
own path: a copied `astra.exe` needs a copy of `std/`.

**Stage 12 (done)**: projects (`astra.toml`), incremental builds, `new`, `test`
(`docs/STAGE12.md`). All of it is in the self-hosted compiler (`selfhost/75_units.ast`,
`82`-`88`); the seed only forwards the command line (`try_project` in
`compiler/main.asm`, which must decide as `is_project_command` does). An object is
reused when its key (`unit_key`) matches, so anything new that the code of a module
depends on must go into that key. After a change there: `bash
tests/run_build_tests.sh` and `JOBS=8 bash tools/diff_build.sh 1 80 6` (random edits:
incremental and fresh builds must be byte-identical).

**Stage 13 (done)**: packages from GitHub and folders (`docs/PACKAGES.md` for users,
`docs/STAGE13.md` for how). In `selfhost/89`-`93`; the seed forwards. Only the commands
choose and download; a build follows `astra.lock` and never uses the network. What comes
from a package, a lock file or the cache is untrusted: check it before it becomes a path
or an argument. After a change there: `bash tests/run_package_tests.sh` (local
repositories stand in for GitHub).

**Stage 14 (done)**: language server, `astra fmt`, VS Code extension (`docs/LSP.md`,
`docs/EDITOR_SETUP.md` for users, `docs/STAGE14.md` for how). `tools/build_lsp.sh` makes
`build/self/astra-lsp.exe` out of the front end in `selfhost/` and of `lsp/`; there is no
second parser or checker, and there must not be one. `selfhost/05_host.ast` has the hooks (empty in
the compiler), `RECOVER` is the mode for unfinished code: it answers questions, it never
makes diagnostics. New global state of the front end has to go into `reset_front_end()`
(`lsp/96_analyze.ast`). A String lives as long as its arena: what is kept for later needs
`keep()`; `ASTRA_LSP_TIDY=1` finds what was forgotten. After a change in `selfhost/00`-`45`,
`82`, `89`-`92` or `lsp/`: `bash tests/run_lsp_tests.sh`. A new keyword or literal also goes
into `editors/vscode/syntaxes/astra.tmLanguage.json` (the grammar test compares with the lexer).

**Stage 15 (done)**: conveniences, methods, generics (`docs/STAGE15.md`). A method is a
function `Point.move`, an instance of a generic is read again from the tokens of the
declaration under a name like `List#Int~` (`compiler/generic.asm`, `selfhost/32_generics.ast`)
and checked only when something calls it; passes behind the type checker know neither. So
several functions can have the same token as their place: never look a declaration up by its
token alone. Names for messages go through `mod_shown`, `shown_name`.

**Stage 10 (done)**: the optimizer and code generator of the self-hosted
compiler (`docs/STAGE10.md`: passes, invariants, limits, measurements). The
seed's code generator is unchanged. After a change there: `bash
tools/bootstrap.sh`, `bash tools/test_selfhost_opt.sh`, and random programs with
`SELF=build/self/astrac.exe OPT=1 bash tools/diff_test.sh FIRST COUNT`. A value
of the IR never leaves its block; passes mark, `rebuild()` rewrites.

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

CLI: `build/astra.exe {build,run,check,clean,explain,tokens,version} <file.ast>`,
and for projects and `--file`: `docs/STAGE12.md`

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
compiler/module.asm     modules: loading, names, visibility (between lexer and parser)
compiler/generic.asm    generics: finding them, instances (between lexer and parser)
compiler/parser.asm     recursive descent + precedence climbing -> AST
compiler/sema.asm       symbol tables, scopes, struct table, type checking
compiler/codegen.asm    AST -> NASM text
compiler/ir.inc         typed IR layout, limits, codes (not part of astra.exe)
compiler/ir.asm         IR tables and builder
compiler/irverify.asm   IR validator; tests in tests/ir, tools/build_ir_test.sh
compiler/irlower.asm    AST-to-IR lowering: program, functions, statements (not part of astra.exe); tests
                        in tests/irlower, tools/build_irlower_test.sh
compiler/irlexpr.asm    AST-to-IR lowering: expressions and addresses
compiler/diagnostics.asm table of diagnostic codes + Rust-style rendering
compiler/main.asm       CLI, toolchain config, build/run/check/clean
lsp/                    language server and formatter, in Astra, on the front end of selfhost/
editors/vscode/         the VS Code extension: plain JavaScript, no packages
std/<name>/mod.ast      the standard library, in Astra; every function is in docs/STDLIB.md
runtime/runtime.asm     freestanding runtime: printing, str_eq, alloc, panic
runtime/heap.asm        the heap of a program: `new`, `delete`, texts, the collector, and the
                        shadow in which generated code looks before it uses a pointer
runtime/unicode.asm     writing UTF-8 to a console, and the manifest that makes the A functions
                        of Windows take UTF-8; part of the runtime and of the seed
tests/run_tests.sh      runner (see below)
docs/                   spec, architecture, memory model, roadmap, stage logs
  FUNCTION_ABI.md       calling convention, frame layout, registers
  SEMANTICS_AUDIT.md    edge-case semantics: findings, fixes, unresolved items
  LIFETIME_ANALYSIS.md  which local variables live on the heap, and why
  ABI_HARDENING.md      compiler limits; every known limitation, classified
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
   counting down from `rbp`. Frames are **variable-size**: `[rbp-8]` is the
   saved `r10`, locals/call blocks/snapshots run down to `rbp-L`
   (`L = align16(max slot)`, `FRAME_LOCAL_MAX 0x2000008` = 32 MiB, `E0201`
   beyond; `MAX_VARS 8192`), temporaries sit below (`TEMP_MAX 444`, a
   spanned `E0203`; `check` runs codegen, so it reports it too), then 32
   bytes of shadow space. The prologue is `mov eax, astra_frame_X` /
   `call astra_chkstk` / `sub rsp, astra_frame_X`. Sibling blocks reuse slots;
   call blocks die with their statement. Call arguments are staged in
   temporaries; aggregate copies and results live in per-call blocks of locals.
   Layout and limits: `docs/FUNCTION_ABI.md` (Frame), `docs/ABI_HARDENING.md`.
4. **Diagnostic codes live in five places**: `%define E_*` (warnings: `W_*`) in `astra.inc`,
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

* `runtime/runtime.obj` is tracked and changes on every build; restore it before
  committing unless the runtime changed. `toolchain.conf` and
  `build/.astra-artifacts.txt` are machine-specific and not tracked.
* Paths over 259 characters: every path that goes to a Windows function goes through
  `uc_path` (`runtime/unicode.asm`); the Microsoft linker cannot open them, so it works in
  a short folder then (`mid_exe` in the seed, `WORK_DIR`/`short_dir`). The current folder
  itself cannot be longer.
* The collector (`runtime/heap.asm`) finds pointers on the stack, in registers, in the
  sections of global variables and in objects, nowhere else: a runtime function that keeps
  the only pointer to a String or an object in memory of its own loses it. After a change to
  the runtime or a code generator run fixtures with `ASTRA_HEAP_EVERY=1`. A checked pointer
  is good only until the next call or `delete` (`may_delete` in `selfhost/63_cse.ast`,
  `d_stamp` in `compiler/iropt.asm`).
* A node of the tree of the seed can have two parents (`s += t` on a String shares its target): a
  pass that rewrites nodes has to mark what it has done.
* Call blocks (aggregate copies and results) are released at the end of their
  statement, so only the call sites of one statement add up against the 32 MiB
  frame limit.
* **P2**: generated code does not preserve `rsi`/`rdi` (`rep movsb`), so a
  generated function must never be a Win64 callback. `cld` is now the first
  instruction of both entry points and nothing executes `std`.
* **P2**: a block whose locals have their address taken keeps its frame slots
  (a pointer to one may be used until the function ends); such arrays in sibling
  blocks add up against the 32 MiB limit. Other blocks reuse slots.
* Stack overflow (64 MiB stack) prints `astra: stack overflow` and exits 101.
  Deep recursion is otherwise unchecked: a one-parameter function worked
  100000 deep and overflowed at 1000000.
* Every `add`, `sub`, `imul` and `neg` of an `Int` is followed by `jo astra_overflow` unless
  the result is known to fit (`IRIF_EXACT` in the seed, `overflows()` in
  `selfhost/50_lower.ast`). Code of our own that wants to wrap uses `__wadd`, `__wsub`,
  `__wmul`, which the self-hosted compiler makes one instruction of.
  Known limitations are classified in `docs/ABI_HARDENING.md`.
* Same-named sources share `build\<name>.exe`; `build` refuses while the
  first source exists (`build\<name>.owner`). Unknown `--flags` on `build`,
  `run`, `check` only warn. NASM opens only names of the ANSI code page: the
  `.asm` and `.obj` of any other name are called `a__a__~<hash>` (`mid_base`, `ascii_name`).

## Test runner contract

* `tests/run/*.ast` — needs `.expected` (stdout). Optional `.expected_stderr`.
  Unexpected stderr fails the test.
* `tests/runtime/*.ast` — needs `.exit` (exact exit code) and optional
  `.expected` / `.expected_stderr`.
* `tests/warnings/*.ast` — needs `.expected_warn`; must exit 0. With `.expected` it is
  also run and its output compared; `.expected_warn_full` is the whole output of `check`.
* `tests/lifetime/pos/*.ast` — run tests: needs `.expected` (stdout), same as
  `tests/run`. `tests/lifetime/neg/*.ast` — diagnostics: needs `.expected_err`
  (and optionally `.expected_err_full`, the exact first error block); must exit
  1 and `astra build` must leave no `.exe`.
* `tests/modules/run/*.ast` and `diag/*.ast` — as `tests/run` and
  `tests/diagnostics`, but of several files; those in `tests/modules/lib/` are
  only imported. `tests/std/*.ast` run tests and `tests/std/runtime/*.ast`
  runtime tests of the standard library.
* `tests/diagnostics` may also carry `.expected_err_full`: when present the
  first four lines of output must match it exactly.
* `tests/diagnostics/*.ast` — needs `.expected_err`; must exit 1, emit that
  line, **and** `astra build` must fail leaving no `.exe`.
* `== generated limit tests ==` builds sources on the fly (chain length, nesting,
  arena exhaustion) under `build/gen_*`.
* `== cli ==` checks argument, name and path limits and the parser error cap,
  using `build/cli_tmp/` and `build/cli_*`.
* `tests/run_package_tests.sh` (section `self-packages`): the package manager, in
  `build/pk_tmp/`, without a network.
* `tests/run_lsp_tests.sh` (section `self-lsp`): server, formatter and extension, in
  `build/lsp_tmp/` and `build/vscode_tmp/`; needs Node.js. `tests/lsp/format/*.ast` have the
  formatted text in `.expected`.
* `tests/run_build_tests.sh` (section `self-build`): the build system, in
  `build/bs_tmp/`; `tests/build/config/{good,bad}/*.toml` with the lines the output
  must have.
* `tests/check_examples.ast` (not part of the suite; `build/astra.exe run tests/check_examples.ast`,
  needs the self-hosted compiler): `examples/beginner/*.ast` in every mode of both compilers
  against their `.expected`. A new example goes into its list `names` too.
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
