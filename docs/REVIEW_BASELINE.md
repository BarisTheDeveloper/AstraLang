# Astra — Baseline Architecture Review (before Stage 3)

**Baseline reviewed:** commit `f501862` ("baseline: stage 1 stabilization complete,
22/22 tests"). Every citation below is `file:line` in **that revision**, not in the
working tree.

**Method:** read-only. No build, no test run, no source file touched. Findings come
from reading `compiler/*.asm`, `runtime/runtime.asm` and `docs/*.md`. Where a defect
is "latent" I say so explicitly and explain why 22/22 still passes.

**Note on the working tree:** at review time `git status` shows an uncommitted
Stage-3 patch in progress (`compiler/type.asm` untracked; `parser.asm` +303 lines;
`astra.inc` +45; `sema.asm` +42; `codegen.asm` ±3). Line numbers therefore differ
between this document and the working tree. Re-verify citations against
`git show HEAD:<file>` before acting on them, or re-pin the numbers when that patch
lands.

---

## 0. Verdict

The stage-2 pipeline is coherent and honestly documented, and its central
abstraction — *"a value is one 8-byte register (`rax`/`xmm0`) or one 8-byte frame
slot"* — is applied consistently. That consistency is exactly the problem: the
abstraction is load-bearing in five places that Stage 3 must break at once
(value production, slot addressing, argument staging, aggregate zero/copy, and
function return), and only one of those five is localised.

The three findings that should shape the plan:

1. **Argument staging is not nesting-safe** — `f(g(1), g(2))` miscompiles today
   (§2.2). The doc claims this case is handled. Nothing tests it, so it is silent
   and it is the exact mechanism aggregates will lean on hardest.
2. **The 8 KiB frame is a single-pass decision** (§2.4). Aggregate locals cannot be
   sized without a second pass or a much larger fixed frame, and the only thing
   keeping locals from colliding with the argument area is an arbitrary `500`
   compare in `sema.asm`.
3. **The diagnostics table fails open** (§5). A new `E_*` code that is not also
   added to `codetab` *and* `CODE_COUNT` is not printed **and not counted**, so the
   error silently disappears and codegen runs on a broken AST. Stage 3 adds ~8
   codes; this is the single cheapest way to lose a day.

---

## 1. The value model as implemented

### 1.1 Where values are produced and consumed

| Producer | Writes to | Site |
|---|---|---|
| integer / bool / char literal | `rax` | `codegen.asm:427-434` |
| float literal | `xmm0` (bits staged through `rax`) | `codegen.asm:435-444` |
| string literal | `rax` = pointer to `.rdata` descriptor | `codegen.asm:445-459` |
| local read | `rax` or `xmm0` | `codegen.asm:460-488` |
| global read | `rax` / `xmm0` via RIP-relative | `codegen.asm:489-514` |
| binary op | `rax` + `rcx` (int) or `xmm0` + `xmm1` (float) | `codegen.asm:559-673`, `1245-1342`, `1359-1432` |
| call | `rax` / `xmm0`, per the internal ABI | `codegen.asm:1059-1069` |
| assignment | `store_to` | `codegen.asm:320-384` |

Consumers are the mirror image: `store_to` (`codegen.asm:320`), the argument stager
(`codegen.asm:959-988`), the argument register loader (`codegen.asm:995-1058`),
`store_to` on return (`codegen.asm:1563-1571`), and the printers
(`codegen.asm:158-162`).

### 1.2 The single-register assumptions, verbatim

* **One return register.** The ABI table in `docs/COMPILER_ARCHITECTURE.md:122-127`
  and the codegen header `codegen.asm:5-9` both say: `Int/Bool/Char/String → rax`,
  `Float → xmm0`. `return` evaluates into that register and jumps
  (`codegen.asm:1563-1572`). There is no hidden result pointer, so a struct return
  has nowhere to go, and the Win64 rule (aggregate > 8 bytes returned via a
  caller-supplied buffer in `rcx`) collides head-on with the existing "int arg 0 =
  rcx" assignment in `codegen.asm:1004-1019`.
* **One slot per entity.** `NA_SLOT` is a 32-bit *index* with no size field
  (`astra.inc:162-167`), and `slot_off` is `8*(slot+1)` (`codegen.asm:311-315`).
  There is no representation anywhere for "this variable occupies N bytes" or
  "this expression's value lives at an address". A 24-byte struct needs three slots
  **and** a rule for taking the address of the first — neither exists.
* **One temp per expression level.** `temp_off(i) = 4608 + 8i`
  (`codegen.asm:295-299`) with `cg_temp` incremented around operands
  (`codegen.asm:530-532`). Eight bytes per level, hard-wired; a multi-slot value
  needs either N consecutive temps (changing every `dec qword [cg_temp]` site) or
  an address-based temp.
* **One argument slot per argument, indexed only by position.**
  `arg_off(i) = 4096 + 8i` (`codegen.asm:302-306`). See §2.2 — this one is already
  wrong.
* **No address-of anywhere.** The only `lea` the backend emits is for a string
  literal (`codegen.asm:451-458`). `check_lvalue` accepts only `N_IDENT` and
  returns a *type*, not an address (`sema.asm:1554-1610`); every other lvalue shape
  reports `E0102 "not found in this scope"` (`sema.asm:1599-1605`), which is the
  wrong diagnostic for `p.x = 1` and will be actively misleading in Stage 3.

### 1.3 What a composite value breaks

* **Assignment/copy**: `store_to` emits exactly one `mov [rbp-off], rax` or
  `movsd` (`codegen.asm:334-352`). Value-semantics structs need a `rep movsb` (or
  an inline fixed-size copy) plus a size — neither the node nor the symbol record
  carries a size (§3).
* **Zero-init**: `zero_var` emits `mov qword [rbp-off], 0`
  (`codegen.asm:1460-1475`) and **does not check `FL_GLOBAL`** — for a global node
  `NA_SLOT` is never assigned (`sema.asm:536-551` sets only `G_*` fields), so it
  would zero `[rbp-8]`, i.e. local slot 0 of whatever function is being emitted.
  Unreachable today because global decls are never statements; it is precisely the
  function Stage 3 will extend to zero arrays.
* **Equality**: only `String` gets a special path (`codegen.asm:676-711`,
  `t_streq*` at `161,165-167`); everything else falls through to `cmp rax, rcx`
  (`codegen.asm:1314`). A struct `==` would silently compare the first word.
* **Printing**: the printer is chosen from the static type
  (`codegen.asm:1077-1110`); an aggregate has no printer and no fallback error.

---

## 2. Frame and slot accounting

### 2.1 The real layout

| Region | Formula | Actual extent | Documented as |
|---|---|---|---|
| locals | `8*(slot+1)` (`codegen.asm:311-315`) | slot 0 → `rbp-8` … slot 399 → `rbp-3200` | `rbp-8..rbp-3200`, "400 slots" (`MEMORY_MODEL.md:16`, `codegen.asm:12`) |
| unused gap | — | `rbp-3208 .. rbp-4000` | not documented |
| call args | `4096 + 8*i` (`codegen.asm:302-306`) | `rbp-4096 .. rbp-4120` for i=0..3; region physically 512 B | `rbp-4096..rbp-4128` (`MEMORY_MODEL.md:17`) |
| temporaries | `4608 + 8*i` (`codegen.asm:295-299`) | `rbp-4608 .. rbp-8184` for i≤447 | `rbp-4608..` (`MEMORY_MODEL.md:18`) |
| frame | `%define FRAME 8192` (`codegen.asm:25`) | `sub rsp, 8192` (`codegen.asm:1763-1769`) | "fixed 8 KiB" (`COMPILER_ARCHITECTURE.md:104`) |

Three inconsistencies worth fixing before anyone trusts the numbers:

* `codegen.asm:12-13` (file header) claims locals stop at `rbp-3200` **and** that
  temporaries start at `rbp-4096-8*k` — the second claim contradicts `TEMPBASE`
  (`codegen.asm:27,298`). Three documents, three descriptions
  (`codegen.asm:12-13`, `COMPILER_ARCHITECTURE.md:106-110`, `MEMORY_MODEL.md:14-18`).
* `%define MAXSLOT 400` (`codegen.asm:28`) is **never referenced anywhere in the
  file** (grep: only the definition). There is no enforcement of the locals region.
* The only guard is `cmp rax, 500 / jae .done` in `check_vardecl`
  (`sema.asm:944-946`), on `sm_nlocal` (locals **and** params). So today slots
  400-499 are emitted into `rbp-3208..rbp-4000`: harmless, but outside the
  documented region. Slot 511 would land exactly on arg slot 0 (`rbp-4096`) —
  the collision is prevented only by that magic `500`. **Struct locals will raise
  the slot count by an order of magnitude and this constant is the only thing
  standing between the locals and the argument area.**

Note the cap is *silent*: at entry 501 the declaration is simply not registered
(`sema.asm:946` jumps to `.done` before `NA_SLOT` is written at `sema.asm:965-966`),
so the user sees `E0102 undefined variable` on use, not "too many locals". There is
no dedicated code for it.

`sm_nslot` is incremented per declaration and **never decremented** — `check_block`
restores only `sm_nlocal` (`sema.asm:691-692`), so sibling blocks do not reuse slots.
That is the safe choice for pointer-free code, but it means the 500-slot budget is
consumed by *total declarations*, not peak liveness: twenty blocks of 30 locals
fails while only 30 are live.

### 2.2 P0 — argument slots are not nesting-safe

`docs/COMPILER_ARCHITECTURE.md:116-120` promises: *"a nested call inside an
expression must not overwrite the temporaries of the expression that contains it"*.
That holds for temporaries. It **does not hold for arguments**, because
`arg_off` keys only on the argument index (`codegen.asm:302-306`) — there is no
call-depth component.

Staging loop (`codegen.asm:957-988`): each argument is evaluated and immediately
stored into `[rbp-(4096+8*i)]`. Register load happens only afterwards
(`codegen.asm:989-1058`). Trace `f(g(1), g(2))` inside one `cg_expr` frame:

1. arg 0: `cg_expr(g(1))` → inner `.call` stages `1` at `[rbp-4096]`, loads `rcx`,
   calls `g`; result returns in `rax`.
2. outer stores `g(1)` into `[rbp-4096]`. ✔
3. arg 1: `cg_expr(g(2))` → inner `.call` stages `2` at `[rbp-4096]` — **this
   overwrites the already-staged arg 0.**
4. outer stores `g(2)` into `[rbp-4104]`.
5. `.regloop` loads `rcx ← [rbp-4096] = 2`, `rdx ← [rbp-4104] = g(2)`.

`f` is called as `f(2, g(2))` instead of `f(g(1), g(2))`. Same for
`max(9, fact(3))` → `max(3, 6)`.

Why 22/22 passes: every nested call in the suite is either the *only* argument
(`tests/run/multi_calls.ast:13-15,20`), or a binop operand
(`tests/run/multi_calls.ast:21`), where the left result is saved to a *temp*, not an
arg slot. `tests/run/functions.ast:26-28` passes only literals. No test has a call
in a non-first argument position.

Why it matters for Stage 3: the same code path must carry by-value aggregates.
Any fix must introduce a call-depth (e.g. `arg_base = ARGBASE + depth*8*ARGBASE_SLOTS`)
or must load each register immediately after evaluating that argument; both change
the shape of `emit_fn`'s prologue (`codegen.asm:1776-1836`) too.

### 2.3 Temp depth is unbounded

`cg_temp` increments per binary nesting level (`codegen.asm:530-532`) and is only
reset at `codegen_run` (`codegen.asm:2032`) — not per function, not per statement.
At depth 447 the offset is `rbp-8184` (inside the frame); at 448 it is `rbp-8192`,
i.e. `[rsp]`, outside the frame; deeper writes descend into the red zone and the
next call's shadow space. Nothing checks the depth. Realistically it needs ~448
nested parentheses to reach, but a struct-shaped operand (N temps per level) makes
the same arithmetic overflow at 1/N the depth.

### 2.4 The frame is a single-pass decision

`emit_fn` writes `sub rsp, FRAME` before knowing anything about the body
(`codegen.asm:1763-1769`, `%define FRAME 8192` at `codegen.asm:25`), which is what
lets the backend emit in one pass (`COMPILER_ARCHITECTURE.md:112-114`). Aggregate
locals must therefore either (a) fit a larger fixed frame — with the stack cost
paid on *every* call and no guard page probing, already a known gap at
`MEMORY_MODEL.md:58-59`, or (b) force a two-pass emit. This is the single largest
structural decision Stage 3 has to make, and it is not currently acknowledged
anywhere in the docs.

---

## 3. Symbol tables and scoping (`compiler/sema.asm`)

### 3.1 Records as they exist

| Record | Size | Fields | Site |
|---|---|---|---|
| local | 48 B | `L_NAME 0, L_NLEN 8, L_TYPE 16, L_SLOT 20, L_FLAGS 24, L_LINE 28, L_NODE 32, L_USED 40` | `sema.asm:29-38` |
| global | 48 B | `G_NAME 0, G_NLEN 8, G_TYPE 16, G_FLAGS 20, G_NODE 24, G_USED 32` | `sema.asm:28,40-45` |
| function | 64 B | `F_NAME 0, F_NLEN 8, F_NODE 16, F_RET 24, F_NPARAM 28, F_PTYPES 32 (4×i32), F_FLAGS 48` | `sema.asm:27,47-53` |

Storage: `sm_locals` is 64 KiB static (`sema.asm:70`), capacity 682 entries at
`LOC_SIZE 48`; functions and globals are arena blocks of exactly 256 entries each
(`sema.asm:451-456`).

### 3.2 What is missing for composite types

Every record stores a **type id as a 32-bit scalar** (`L_TYPE`/`G_TYPE`/`F_RET`/
`F_PTYPES`) and a **slot index**. There is no:

* **size** (bytes) — needed for zeroing, copying, frame budgeting, by-value
  argument passing and return. `NA_SLOT` (`astra.inc:164`) cannot express it.
* **type table / type id space** — `TY_*` are 0-8 (`astra.inc:179-187`). Identity
  of a struct type cannot be expressed; `types_assignable` compares two integers
  and allows only exact equality plus `Int→Float` plus `TY_ERROR` wildcards
  (`sema.asm:978-994`).
* **scope depth** — `L_SLOT` and `L_FLAGS` exist, but no field records which block
  declared the entry. Consequence: `sm_lookup_local` scans the *whole active stack*
  from index 0 (`sema.asm:206-251`, loop bound at `215`), so re-declaring a name in
  an inner block is rejected as `E0105 duplicate declaration` — directly contrary to
  `docs/LANGUAGE_SPEC.md:105` ("variables may be shadowed in inner blocks"). Stage 3
  needs member names resolved per aggregate too, which makes this more urgent.
* **alignment** and **address** ("where does this aggregate live") — the only
  address form in the backend is slot arithmetic.
* **room in the function record.** `F_PTYPES` holds 4 dwords (`sema.asm:52`) and
  `F_FLAGS` follows at `48` inside a 64-byte record, so there are three spare
  dwords. Stage 3 needs a type id *and* a size/pass-mode per parameter.
* **`F_FLAGS` is never written.** `pass1` sets `F_NAME/F_NLEN/F_NODE/F_RET/
  F_PTYPES/F_NPARAM` (`sema.asm:483-512`) and skips `F_FLAGS` entirely, so
  `FL_INLINE`/`FL_ASYNC` set by the parser never reach sema or codegen.

### 3.3 Types sema accepts but cannot lower

* **`AnyType` in a parameter, return type or global is accepted.** The `E0300` check
  lives only in `check_vardecl` (`sema.asm:917-925`). `parse_type_at` happily returns
  `TY_ANY` (`parser.asm:376-377,399-401`), and:
  * a parameter travels through `pass1` unexamined (`sema.asm:499-509`),
  * a return type is stored straight into `F_RET` (`sema.asm:493-494`),
  * a top-level `AnyType g = 1;` is dispatched by `parser.asm:554-555` and registered
    by `pass1` with no check at all (`sema.asm:536-551`).
  `process f(AnyType x) -> AnyType { return x; }` type-checks cleanly (both sides
  `TY_ANY`, `sema.asm:979-980`) and codegen treats the value as an 8-byte integer.
  `AnyType` is documented as requiring runtime tags (`sema.asm:89`,
  `docs/ROADMAP.md:22`).
* **Globals are never type-checked.** `pass2` walks functions only
  (`sema.asm:569-578`); `check_vardecl` is unreachable for a top-level declaration.
  So `global Int g = "hello";` is accepted and then silently emitted as `dq 0`
  (`codegen.asm:1992-2008` — the initialiser is only honoured for
  `N_INTLIT/N_BOOLLIT/N_CHARLIT/N_FLOATLIT`, everything else falls to `.gzero`).
  `global Int g = 2 + 3;` likewise becomes `0`. And `global Float f = 1;` emits
  `dq 1` (`codegen.asm:2002-2005`), which is bit pattern 1 as a double, i.e.
  `4.9e-324`, not `1.0` — only *float literals* happen to work because the parser
  stores raw bits in `NA_A` (`parser.asm:1620-1629`).
* **Float compound assignment is accepted and emitted as garbage.** `check_expr`
  `.assign` (`sema.asm:1319-1360`) validates lvalue/rhs types but never inspects
  `NA_OP`; `docs/LANGUAGE_SPEC.md:141` claims Float compound assignment is `E0300`.
  Codegen's compound path is integer-only (`codegen.asm:805-906`: `t_st_i`,
  `add/sub/imul/and/or/xor/shl/sar`, `emit_divseq`). For `Float f; f += 2.0;` the
  sequence is: rhs bits stored to a temp, `movsd xmm0,[f]` reloads the old value,
  `add rax, rcx` adds two *bit patterns*, and `store_to` writes `xmm0` back
  unchanged — **the statement is a silent no-op**; `f /= 2.0` feeds `emit_divseq`
  garbage and can call `astra_div_zero` (exit 101) on a valid program.
* **Float `++`/`--`** is accepted (`sema.asm:1361-1372`) despite
  `docs/LANGUAGE_SPEC.md:142`, and postfix returns the *new* value
  (`codegen.asm:937-948` has no restore step, unlike the int path at
  `codegen.asm:931-936`).

### 3.4 Silent type holes that swallow errors

* `check_expr` `.member` returns `TY_ERROR` **without emitting a diagnostic** when
  the base is neither a local nor a global (`sema.asm:1133-1142`, `1141`) — the
  comment says "only meaningful at a call site". Because `types_assignable` treats
  `TY_ERROR` as compatible in both directions (`sema.asm:981-984`), `Int x = io.print;`
  compiles with `dg_count == 0`, and codegen has no `N_MEMBER` case, so it falls to
  `.zero` (`codegen.asm:426,1127-1129`) and `x` becomes 0.
* `check_expr` returns `TY_ERROR` for a null node (`sema.asm:1035-1036`) and for
  `N_EMPTY` (`sema.asm:1062-1063`) without counting an error. Correct for parser
  recovery, but it means "type checking failed" and "type checking declined" are
  indistinguishable downstream.
* `cg_expr`'s default arm is `.zero` (`codegen.asm:1127-1129`); `cg_stmt`'s default
  is `.done` (`codegen.asm:1519`). Any new node kind that misses a `cmp` in the
  dispatch chain (`codegen.asm:403-426`, `1500-1519`) is emitted as `xor eax, eax`
  or dropped. **This is the default failure mode for every Stage 3 node kind.**

### 3.5 Two unreachable-or-uncapped table paths

* **`E0200` (too many parameters) is dead code.** In `pass1` the parameter counter
  is incremented only *inside* the `< 4` branch (`sema.asm:502-506`), so `r13d`
  saturates at 4 and the test `cmp r13d, 4 / jbe .p1_counted`
  (`sema.asm:513-514`) always takes the "fine" branch. Effect: `process f(Int a,
  Int b, Int c, Int d, Int e)` is **accepted**, `F_NPARAM` is stored as 4, all five
  params get slots in `check_fn` (`sema.asm:603-631`), codegen's prologue maps the
  5th int param onto `r9` again (`codegen.asm:1804-1806`, fallback arm), and every
  *call* with five arguments is rejected with `E0109` because `F_NPARAM` says 4.
  So neither the declaration nor the call is diagnosed correctly.
* **256-entry tables with no bound check.** `sm_fns`/`sm_globals` are
  `FN_SIZE*256`/`GLOB_SIZE*256` (`sema.asm:451-456`) and both counters are
  incremented unconditionally (`sema.asm:521`, `551`). The 257th global silently
  writes past its table into adjacent arena memory; the 257th function does the same
  to the globals table allocated immediately after it.

---

## 4. `compiler/codegen.asm` — the exact 8-byte sites

| Site | Assumption | Why Stage 3 breaks it |
|---|---|---|
| `store_to` `codegen.asm:320-384` | one 8-byte store; `Float` detected by `NA_TTYPE` | struct copy needs size + `rep movsb`; global branch (`353-381`) hardcodes `mov [rel name], rax` |
| `cg_expr` `.ident` `460-488` | load = `mov rax,[rbp-off]` | aggregate read must yield an *address*, not a value |
| `cg_expr` `.binop` `517-673` | one temp per level, 8 bytes | N temps per operand; `.streq` allocates its own temp *in addition* (`676-711`) — the pattern must not be copied for aggregates |
| `.assign` compound `805-906` | int/`rcx` only | see §3.3 |
| `.call` staging `957-988` | arg index → `arg_off`, no depth | §2.2 |
| `.regloop` `989-1058` | 4 int regs, 4 xmm regs; >3 falls back to `r9`/`xmm3` | by-reference aggregate args and hidden `sret` need `rcx` rearrangement |
| `emit_fn` prologue `1763-1836` | params copied from registers into one slot each | aggregate params need size + copy or pointer deref |
| `emit_fn` param offset `1782` / `1788`, `1813` / `1814` | **`mov [rbp-56], eax` (4 bytes) then `mov rcx, [rbp-56]` (8 bytes)** | upper half is whatever was on the stack; see L10 |
| `zero_var` `1460-1475` | single `mov qword [rbp-off], 0`, no `FL_GLOBAL` check | aggregate zeroing; global nodes have `NA_SLOT == 0` |
| `.vardecl` `1534-1557` | one `cg_expr` + `store_to` | array/struct initialisers |
| `emit_globals` `1957-2018` | `dq <literal>` per global | needs `times N db 0`, alignment, aggregate initialisers; `gname_prefix` (`387`) has no module prefix, so real modules will collide |
| `emit_strings` `1892-1952` | `dq len` + `db bytes` descriptors in `.rdata` | heap strings do not have this header (§7) |
| header externs `codegen.asm:49-58` | fixed extern list | `astra_alloc`/`astra_free`/`astra_panic` are **not** in it; adding a runtime call without editing this list is a link error |
| `strtab` `42`, `str_register` `281-290` | 4096 entries × 32 B, **no bound check** | >4096 literals writes into `globs` (`43`) |
| `cg_breaklab`/`cg_continuelab` `44-45`, `1666-1673`, `1694-1710` | 32-deep loop stacks, no bound check | >32 nested loops corrupts adjacent `.bss` |

Two more codegen-level facts Stage 3 must plan around:

* **Labels are flat and global.** `cg_label` (`codegen.asm:34`) is reset per
  *module* (`2031`), not per function, and `cg_curret` (`38`, `1749-1751`) holds the
  single current return label. Fine for one function at a time; it means a
  generator that emits helper bodies must interleave carefully.
* **`cg_curfn` is written with the wrong thing**: `.binop` stores the *binary node*
  into it (`codegen.asm:519`) and nothing ever reads it. Dead state that looks like
  bookkeeping and is not.

---

## 5. `compiler/diagnostics.asm` — codetab, and how to add a code safely

### 5.1 Layout

`codetab` (`diagnostics.asm:71-105`) is an array of 24-byte entries, scanned
linearly by `diag_lookup` (`diagnostics.asm:243-270`) for `CODE_COUNT` iterations
(`%define CODE_COUNT 17` at `diagnostics.asm:106`):

```
+0  dd code        ; E_* numeric value from astra.inc
+4  dd severity    ; 1 = error, 2 = warning
+8  dq code_str    ; "E0101"
+16 dq title       ; "type mismatch"
```

`diag_header` (`diagnostics.asm:321-355`) reads `[entry+8]` and `[entry+16]`
(`340`, `345`), so the 4+4+8+8 packing is load-bearing.

### 5.2 Adding a code: four files, one silent failure mode

A new diagnostic requires, in lockstep:

1. `%define E_*` in `compiler/astra.inc:189-206`,
2. an entry appended to `codetab` **before** the string table (`diagnostics.asm:71-105`),
3. `CODE_COUNT` bumped (`diagnostics.asm:106`),
4. the code added to `codes` in `compiler/main.asm:112` (the third copy, used by
   `astra explain` — `main.asm:922-936`).

If (2) and (3) disagree, `diag_lookup` returns 0 → `diag_header` returns 0
(`diagnostics.asm:352-355`) → `diag_error` **skips both the message and
`inc qword [dg_count]`** (`diagnostics.asm:510-521`). `analyze()` then sees zero
errors (`main.asm:477-482`), `build()` proceeds to `codegen_run` (`main.asm:811-815`),
and the compiler emits assembly from an AST that sema rejected. The build can still
fail later in NASM — or, worse, succeed with wrong code. If `CODE_COUNT` is set too
*high*, `diag_lookup` walks past the table and treats adjacent `.rdata` as
`{code, sev, ptr, ptr}`, then calls `sb_cstrn` on a garbage pointer.

Recommendation for Stage 3: add a build-time assert that the number of `codetab`
entries equals `CODE_COUNT` (NASM can do this with a `$`-relative label), or derive
`CODE_COUNT` from the table extent.

### 5.3 Size and register assumptions that have bitten before

* Span clamps are silent: the source line is truncated at 400 columns
  (`diagnostics.asm:403-406`) and the caret run at 200 (`diagnostics.asm:426-429`).
  A multi-line expression falls back to the first token's span
  (`parser.asm:324-344` `ast_span_from`, `.simple` arm) — already a known gap
  (`docs/ROADMAP.md:56-58`) and it will be much more visible with struct field
  diagnostics.
* `diag_emit_block` reads the caret count as a *signed* qword and loops
  `dec / jnz` (`diagnostics.asm:421-435`); zero or negative spans are clamped to 1
  only because of the `test/jnz` at `421-425`. Any new caller passing a signed
  negative span skips the clamp and emits ~2^64 carets.
* `diag_error_tok` dereferences `rcx` before checking it
  (`diagnostics.asm:468-477`) — it *does* null-check (`469-470`), but
  `diag_warn_tok` does not (`diagnostics.asm:577-580`): a null token pointer there
  is an immediate fault in the compiler.
* `out` (`diagnostics.asm:162-184`) caches the stdout handle in `dg_stdout` and
  writes the 5th `WriteFile` argument at `[rsp+32]` — correct for the 96-byte frame
  it reserves, but note that `dg_sev` (`diagnostics.asm:48`) is a *global* used to
  pick "error" vs "warning" (`330-337`), i.e. diagnostics are not re-entrant.

---

## 6. Latent bugs found by reading (not by testing)

Ordered by blast radius. Each is currently untested, which is why the suite is green.

**L1 (P0). Nested call in a non-first argument is miscompiled.** §2.2.
`codegen.asm:302-306`, `957-988`, `989-1058`.

**L2 (P0). Top-level `const` gets no storage.** `parser.asm:577-583` (`.const`)
sets only `FL_CONST`; `pass1` registers the declaration as a global anyway
(`sema.asm:536-551`); references load through `[rel astra_g_NAME]`
(`codegen.asm:489-514`); but `emit_globals` emits a slot only when `FL_GLOBAL` is
set (`codegen.asm:1969-1971`). So `const Int MAX = 100;` at top level produces no
label and the emitted `.asm` fails to assemble (`symbol not defined`). The only
const test declares it *inside* a function (`tests/diagnostics/const_reassign.ast:2`).
Plain top-level `Int x = 5;` is unaffected because `parser.asm:591-596` ORs
`FL_GLOBAL`.

**L3 (P0 for Stage 3). Locals/args collision is prevented by one magic number.**
§2.1. `sema.asm:944-946` vs `codegen.asm:26-28`, `311-315`.

**L4 (P1). `E0200` is unreachable; >4 parameters is silently accepted.** §3.5.
`sema.asm:502-519`, `codegen.asm:1804-1806`.

**L5 (P1). Float compound assignment compiles to a no-op / garbage.** §3.3.
`sema.asm:1319-1360`, `codegen.asm:805-906`.

**L6 (P1). Global initialisers are never type-checked or honoured.** §3.3.
`sema.asm:536-551` + `569-578`, `codegen.asm:1992-2008`.

**L7 (P1). A missing `codetab` entry deletes the error instead of reporting it.**
§5.2. `diagnostics.asm:243-270`, `321-355`, `494-524`.

**L8 (P1). `cg_expr`/`cg_stmt` silently absorb unknown node kinds.**
`codegen.asm:426,1127-1129`, `1519`.

**L9 (P1). A member expression on an unknown base yields `TY_ERROR` with no
diagnostic, and `TY_ERROR` is assignment-compatible.** `sema.asm:1141`, `981-984`.

**L10 (P2). 4-byte store / 8-byte read of the parameter slot offset in `emit_fn`.**
`codegen.asm:1782` stores `eax`, `1788` loads a qword (same at `1813`/`1814`).
Today `[rbp-52..rbp-49]` is never written inside `emit_fn`'s frame, so the upper
half happens to be zero and every test passes. The moment anything in that frame
touches those bytes (a struct-aware prologue will), *every parameter* is stored at a
garbage offset. The same 32-bit habit appears in `slot_off`/`temp_off`/`arg_off`,
which return `eax` (`codegen.asm:295-315`) — safe only because callers move `rax`
immediately.

**L11 (P2). `cg_expr`'s scratch slots alias each other across widths.**
`[rbp-40]` is used as a dword (`466`, `537`) and `[rbp-44]` as a *qword*
(`494`), which covers `rbp-44..rbp-37` and overlaps `[rbp-40]`; `[rbp-56]` is a
qword at `495`. Nothing is live across those uses today; it is a trap for anyone
adding one more scratch slot.

**L12 (P2). Defaults that were meant to be unreachable are reachable.**
`int_op`'s comparison scan falls back to `setl` for any non-comparison op
(`codegen.asm:1316-1334`), and `float_op` falls back to `.c_lt` (`codegen.asm:1408`).
Both are guarded by sema today; both would silently emit `<` for a new operator.

**L13 (P2). `for (;;)` reads an uninitialised label slot.** When the condition is
absent, `codegen.asm:1652-1654` jumps straight to `.for_body` without writing
`[rbp-52]` (it is only set at `1657-1658`), yet `1668` stores `[rbp-52]` as the
`break` target and `1691` emits it as the loop-exit label. It happens to be
self-consistent (nothing in that frame writes `[rbp-52]` between the two reads), so
`for (;;) { break; }` works by accident. Any code that reuses `[rbp-52]` on that
path silently re-threads the labels.

**L14 (P3). Callee-saved violations.** `sys_args` uses `rbx` without saving it
(`mem.asm:746`, restored nowhere — the function's exit at `803-810` does not restore
it), and `emit_strings` uses `r13` without saving it (`codegen.asm:1930-1938`,
prologue at `1896-1897` saves only `rbx`/`r12`). Harmless today only because
`comp_main` keeps no live state in callee-saved registers (`main.asm:1178-1191`) and
`build` keeps its state in `[rbp-n]` (`main.asm:806-820`).

**L15 (P3). `astra_panic` prints 2 bytes past its message.**
`runtime/runtime.asm:511-518` passes `rdx = 23` for `"astra: runtime panic\n"`,
which is 21 bytes; the two extra bytes are the start of `rt_divzero`
(`runtime.asm:58-59`).

**L16 (P3). The `eprint*` redirection window opens too early.**
`codegen.asm:1070-1076` emits `astra_set_target(2)` *before* evaluating the
argument, and restores it only after the print (`1120-1126`). Any output produced
while evaluating that argument is redirected, and a nested `eprint` inside the
argument restores the target to stdout before the outer print happens.
`rt_target` is a single global (`runtime.asm:71`, `482-484`), so this state is not
nestable by construction.

**L17 (P3). `FL_TEST` is written into the wrong field.** `parser.asm:570-576` does
`or dword [rax+NA_E], FL_TEST` on the `N_FN` node — `NA_E` is the *resolved callee*
field used by `N_CALL` (`astra.inc:158`, `sema.asm:1396`). No code reads a function
node's `NA_E`, so nothing breaks, but function flags currently live in two different
fields depending on where you look (`NA_FLAGS` for vars
`parser.asm:582,589`, `NA_E` for functions), and `F_FLAGS` is never populated (§3.2).

**L18 (P3). The compiler itself has no recursion guard.** `parse_bin`/`parse_postfix`
(`parser.asm`), `check_expr` (`sema.asm:1027`) and `cg_expr` (`codegen.asm:393`) all
recurse on nesting depth with no counter; the only bound in the whole frontend is
the 20-error cap (`parser.asm:190-191`). Deeply nested source crashes the compiler
instead of diagnosing it. Type names will make nesting cheaper to write.

---

## 7. Memory model: documented vs actual

| Claim | Document | Reality |
|---|---|---|
| Stack frame 8 KiB, 400 local slots | `MEMORY_MODEL.md:12-18` | frame is 8 KiB (`codegen.asm:25`), but 500 slots are allowed (`sema.asm:944-946`) and `MAXSLOT 400` is unreferenced |
| "Nothing is heap allocated by generated code" | `MEMORY_MODEL.md:20-22` | true today; `astra_alloc`/`astra_free` are only reachable from hand-written asm (`codegen.asm:49-58` does not even extern them) |
| `String` = pointer to `{len: i64, bytes...}` in `.rdata`, immutable, stable | `MEMORY_MODEL.md:24-36`, `LANGUAGE_SPEC.md:28` | true for literals: `emit_strings` (`codegen.asm:1892-1952`) emits `dq len` + `db`, and `t_prns` (`codegen.asm:161`) reads `[rax]`/`rax+8`. **No runtime helper constructs such a header.** `astra_alloc` returns a raw zeroed `HeapAlloc` block with no length prefix (`runtime.asm:441-458`), so a heap string built by generated code must be hand-assembled as `{len, bytes}` or the representation must change. There is no `astra_str_new`, `astra_str_concat` or `astra_str_len` in the runtime export list (`runtime.asm:22-36`). |
| "A function call copies at most four arguments into registers; there is no hidden spill area and no copy of aggregates" | `MEMORY_MODEL.md:45-47` | still true, and it is the promise value-semantics structs repeal: a by-value aggregate parameter is a hidden copy (or a hidden pointer plus a copy the callee performs). Decide explicitly before writing codegen. |
| "No hidden allocations" | `MEMORY_MODEL.md:20` | `astra_alloc` returns `0` on OOM (`runtime.asm:441-458`) and **no generated code checks for null**; `astra_free(NULL)` is a tolerated no-op (`runtime.asm:463-468`) but there is no double-free or use-after-free protection, and no size bookkeeping, so `free` cannot validate anything. |
| Ownership "explicit allocation with documented cost" | `MEMORY_MODEL.md:1-6` | no language construct, no destructor, no scope-exit hook (`MEMORY_MODEL.md:60-61`), and no ownership annotation exists in the grammar. Stage 3 has to invent the rule, not implement one. |
| Deep recursion overflows without a diagnostic | `MEMORY_MODEL.md:58-59` | correct, and a larger frame for aggregates makes it happen sooner. |
| Panic path | `README.md:73-74`, `STANDARD_LIBRARY.md:35` | `astra_div_zero` and `astra_panic` both `ExitProcess(101)` (`runtime.asm:490-506`, `511-520`); `astra_panic` is not emitted by any generator path, so it is currently unreachable from Astra source. |

Allocator note for the compiler itself: `arena_alloc` returns `0` on exhaustion
(`mem.asm:155-158`) and returns are unchecked at every call site in `sema.asm`
(`451-456`) and `codegen.asm`; `buff_grow`'s failure is ignored by `buff_putc`
(`mem.asm:217-219`), which then dereferences a null buffer pointer. The arena is a
fixed 128 MiB `VirtualAlloc` (`main.asm:1182`) that never grows.

---

## 8. Ranked risk register

| # | Risk | Sev | Justification |
|---|---|---|---|
| R1 | Argument staging is not nesting-safe; a call in a non-first argument is miscompiled | **P0** | `codegen.asm:302-306`, `957-988`, `989-1058`; doc claim at `COMPILER_ARCHITECTURE.md:116-120` |
| R2 | No size field anywhere on a value/symbol; all addressing is `slot*8` | **P0** | `astra.inc:162-167`, `sema.asm:34`, `codegen.asm:295-315` |
| R3 | Fixed 8 KiB frame emitted before the body is known; aggregate locals cannot be sized without a second pass | **P0** | `codegen.asm:25`, `1763-1769`; `COMPILER_ARCHITECTURE.md:104-114` |
| R4 | The only guard against locals colliding with `ARGBASE` is a magic `500`; `MAXSLOT` is dead | **P0** | `sema.asm:944-946` vs `codegen.asm:26-28`, `311-315` |
| R5 | Diagnostics table fails open: a new code missing from `codetab`/`CODE_COUNT` drops the error *and* the count | **P1** | `diagnostics.asm:71-106`, `243-270`, `494-524`; `main.asm:112`, `477-482` |
| R6 | `cg_expr`/`cg_stmt` default to `rax = 0` / no-op for unknown node kinds | **P1** | `codegen.asm:426`, `1127-1129`, `1519` |
| R7 | Sema accepts types it cannot lower (AnyType in signatures/globals, Float compound assign, Float `++`) | **P1** | `sema.asm:917-925` vs `499-509`, `493-494`, `536-551`, `1319-1372`; `codegen.asm:805-948` |
| R8 | Globals bypass sema entirely: no initialiser check, no const enforcement, no dup check vs locals | **P1** | `sema.asm:536-551`, `569-578`; `codegen.asm:1957-2018` |
| R9 | Top-level `const` emits no storage → assemble/link failure on a valid program | **P1** | `parser.asm:577-583`; `codegen.asm:1969-1971`, `489-514` |
| R10 | `E0200` is unreachable and >4 params is silently accepted with wrong register mapping | **P1** | `sema.asm:502-519`; `codegen.asm:1804-1806` |
| R11 | Silent `TY_ERROR` propagation lets type failures reach codegen with `dg_count == 0` | **P1** | `sema.asm:1141`, `981-984`, `1035-1036` |
| R12 | 4-byte store / 8-byte read of parameter offsets in `emit_fn` | **P2** | `codegen.asm:1782`/`1788`, `1813`/`1814` |
| R13 | Unbounded tables: string table (4096), loop-label stacks (32), temp depth (~448), function/global tables (256) | **P2** | `codegen.asm:42`, `281-290`, `44-45`, `1666-1673`, `530-532`; `sema.asm:451-456`, `521`, `551` |
| R14 | No compiler-side recursion/nesting limit | **P2** | `parser.asm:190-191` is the only bound; `sema.asm:1027`, `codegen.asm:393` recurse |
| R15 | `zero_var`/`store_to` ignore `FL_GLOBAL`; global nodes carry `NA_SLOT == 0` | **P2** | `codegen.asm:1460-1475`, `320-352`; `sema.asm:536-551` |
| R16 | Shadowing is rejected despite the spec, because no scope-depth field exists | **P2** | `sema.asm:31-38`, `206-251`, `907-915`; `LANGUAGE_SPEC.md:105` |
| R17 | Heap strings have no constructor and no header writer; `astra_alloc` returns raw bytes | **P2** | `runtime.asm:441-458`; `codegen.asm:161`; `MEMORY_MODEL.md:24-36` |
| R18 | No null check on any allocation result (generated code or compiler code) | **P2** | `runtime.asm:441-458`; `mem.asm:155-158`, `217`; `sema.asm:451-456` |
| R19 | Callee-saved `rbx`/`r13` clobbered by `sys_args` / `emit_strings` | **P3** | `mem.asm:746`; `codegen.asm:1930-1938` |
| R20 | `astra_panic` over-reads its message by 2 bytes; `eprint` window opens before argument evaluation | **P3** | `runtime.asm:511-518`; `codegen.asm:1070-1076`, `1120-1126` |
| R21 | Documentation drift on the frame layout (three mutually inconsistent descriptions) | **P3** | `codegen.asm:12-13`, `COMPILER_ARCHITECTURE.md:106-110`, `MEMORY_MODEL.md:14-18` |

---

## 9. Gates to clear before Stage 3 code lands

Concrete, in dependency order. Each maps to a risk above.

1. **Pin the value model on paper first.** Decide, explicitly: does a struct value
   live in one slot holding an address (reference-like) or in N consecutive slots
   (value-like)? Every item in §4 changes differently under each answer. R2, R3.
2. **Fix or fence argument staging (R1).** Either add a call depth to `arg_off`, or
   load each argument register immediately after evaluating that argument. Then add
   a regression test `f(g(1), g(2))` with distinct values — the suite has none.
3. **Replace `MAXSLOT`-as-a-comment with a real check.** Emit `E_*` when
   `max_slot_bytes > FRAME_LOCAL_MAX`, and derive the local region bound from one
   constant used by both `sema` and `codegen`. R4.
4. **Make the diagnostics table self-checking** before adding any new code. R5.
5. **Remove the default arms from `cg_expr`/`cg_stmt`** (or turn them into an
   internal `astra_panic`), so an unhandled node kind cannot compile. R6.
6. **Close the sema holes first, cheaply**: reject `TY_ANY` in parameters, returns
   and globals; reject compound assignment and `++`/`--` on non-Int (or implement
   them); type-check global initialisers; OR `FL_GLOBAL` for top-level `const`.
   R7, R8, R9. All are small, localised edits and all currently produce silent
   wrong code.
7. **Add a size field and a scope-depth field** to the local record and a size/pass
   mode to `F_PTYPES`; raise `FN_SIZE` accordingly. R2, R16.
8. **Decide the aggregate ABI** (by-value ≤ N bytes in registers, larger by hidden
   pointer in `rcx`, struct return via `sret`) *before* touching `emit_fn`
   (`codegen.asm:1740-1836`) and `.regloop` (`989-1058`), because both `rcx` uses
   collide. R3, R10.
9. **Give the runtime a string/aggregate constructor** (or freeze the representation
   at `{len, bytes}` and emit a small `astra_str_new`) and add those symbols to
   `codegen.asm:49-58` at the same time. R17.
10. **Extend the three hardcoded type-token lists** in the parser —
    `parse_decl` (`parser.asm:544-555`), `parse_stmt` (`951-962`), `parse_for`
    (`1249-1254`) — with one shared "is this a type start?" predicate, or a struct
    type name in a declaration will be parsed as an expression and produce
    misleading syntax errors.

---

## Appendix — verification notes

* Reads: `compiler/astra.inc`, `parser.asm`, `sema.asm`, `codegen.asm`,
  `diagnostics.asm`, `mem.asm`, `main.asm`, `runtime/runtime.asm`,
  `docs/LANGUAGE_SPEC.md`, `docs/COMPILER_ARCHITECTURE.md`, `docs/MEMORY_MODEL.md`,
  `docs/STANDARD_LIBRARY.md`, `docs/ROADMAP.md`, `README.md`,
  `tests/run/*.ast`, `tests/diagnostics/*.ast`, `tests/run_tests.sh`.
* Line numbers were taken from `git show HEAD:<file>` (commit `f501862`) and
  checked mechanically against the extracted blobs; 110 of 119 spot checks matched
  on the first pass, the remaining nine were re-located and corrected.
* No compiler build, no test execution, no source modification. The 22/22 claim is
  taken from the task statement and `README.md:34`.
* Two findings (R1/L1, R12/L10) are *predictions* from reading, not observations:
  they are marked with the exact instruction sequence that produces the wrong
  result so they can be confirmed with a five-line `.ast` file before any fix is
  designed.
