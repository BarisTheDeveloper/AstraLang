# Stage 3 progress log

Living record of the struct work: decisions, agent reports, commits.

## Baseline

| Item | State |
|------|-------|
| Branch | `stage3-wip` |
| Commit | `fb01e03` |
| Tests | 30/30 (`bash tests/run_tests.sh`) |

Working: struct declarations, field read/write, non-zero field offsets,
lexer error recovery, duplicate struct detection (E0117), parameter limits
(E0200), fail-closed diagnostics.

Not working: struct value semantics (`P b = a;` rejected), nested structs
(unverified), duplicate field detection, recursive type detection, arrays,
heap, pointers.

## Architecture decisions (Orchestrator)

1. **Shared files are serialised.** `compiler/astra.inc`, `parser.asm`,
   `sema.asm`, `codegen.asm`, `diagnostics.asm`, `main.asm` and
   `tests/run_tests.sh` are edited only by the Orchestrator, one change at a
   time, with the full suite run between changes. Agents investigate and
   specify; they never patch shared files.
2. **Aggregate value convention stays.** For a struct or array, `cg_expr`
   leaves the **address in `rax`**; scalars leave the value in `rax`, Float in
   `xmm0`. Copy is an explicit byte move, never a pointer alias.
3. **Layout.** Every primitive is 8 bytes; struct size is the sum of field
   sizes (each rounded to 8), the whole rounded to 8. Field offsets follow
   declaration order. No packing attributes.
4. **Locals are byte offsets** from `rbp` (`sm_slot_bytes`), 8-aligned, with
   `FRAME_LOCAL_MAX 3904` guarding the argument area at `ARGBASE 4096`.
5. **Diagnostics must stay registered.** Every `E_*` in `astra.inc` needs an
   entry in `codetab`, `cs_*`/`ct_*` strings, `CODE_COUNT` and the `codes:`
   list in `main.asm`. Phase 4 wires an automated guard for this.

## Agent assignments

| Agent | Scope | Output |
|-------|-------|--------|
| 1 | Struct value semantics (compatibility, copy codegen, strategy) | `docs/STRUCT_SEMANTICS.md` |
| 2 | Nested structs (layout, offsets, chains, recursion) | `docs/STRUCT_NESTED.md` |
| 3 | Validation (duplicate fields, unknown/incompatible, spans, recursive types) | `docs/STRUCT_VALIDATION.md` |
| 4 | Independent review of current struct codegen | `docs/REVIEW_STRUCT.md` |
| 5 | Test corpus (today-working + pending + diagnostics) | `tests/stage3_struct/**`, `docs/STRUCT_TESTS.md` |

Agent findings go in the "Agent reports" section below as they land, then are
reconciled — conflicts between agents are resolved by the Orchestrator, not by
averaging them.

## Agent reports

_(pending)_

## Implementation log

_(pending)_

---

# Stage 3.3: typed pointers and heap

Design: `POINTER_DESIGN.md` (replaces sections 5 and 6 of
`STAGE3_CONTRACTS.md`: no auto-deref, no heap arrays, a side table instead of
block headers). Tests went from 74 to 206.

| Commit | Change |
|--------|--------|
| `d8a30ed` | design |
| `2c8b961` | limits and unknown nodes fail instead of passing silently |
| `37b01dd` | heap runtime |
| `f64216d` | `Ptr[T]`, `null`, `&`, `*` |
| `0ee1c28` | `new`, `delete` |
| `5abeea9` | nested-call miscompile, escape and `for` initialiser gaps |

Stage 3 is not complete.

---

# Stage 3.4: function ABI

Design: `FUNCTION_ABI.md`. Tests went from 206 to 311. Three rejection tests
(`struct_param`, `struct_return`, `array_param`) asserted `E0202` for what is
now supported; each was moved to `tests/run` with the same program and a checked
output.

| Commit | Change |
|--------|--------|
| `40a80da` | ABI design |
| `e8ef5a3` | eprint order, Float fall-off, NaN, `'\0'` |
| `aa5eb68` | `Bool` and `Char` equality |
| `4e62273` | struct parameters |
| `6f79030` | struct returns, escape rule |
| `3f8c54d` | array parameters and returns |
| `61c1588` | ABI tests |
| `521ba84` | copy order, escape through `*`, parameter checks |

Stage 3 is not complete.

---

# Stage 3.5-B: pointer lifetime analysis

Design and verified behaviour: `LIFETIME_ANALYSIS.md`. Marks are a word per
variable (LOCAL, OUT, ADDRTAKEN, GLB, PARAM0-3). `E0120` now covers return,
global stores, stores through pointers into outside memory, and calls whose
callee stores a parameter in a global or through another parameter (function
summaries, fixed point over all functions, recursion included). Blocks whose
locals have their address taken keep their frame slots. `tests/lifetime/pos`
(17 run tests) and `tests/lifetime/neg` (31 diagnostic tests) were added.

Known limits: flow-insensitive and per variable (documented false positives);
use of a pointer after its block ends, heap aliasing and use after `delete` are
not detected. This is not memory safety.

Stage 3 is not complete.

---

# Stage 3.5: compiler hardening

Design and classification of what is still open: `ABI_HARDENING.md`. Tests
went to 426 together with the pointer lifetime work above.

| Commit | Change |
|--------|--------|
| `0f2b4d8` | `cld` at both entry points; stack-overflow handler and `astra_chkstk` probing; heap runtime hardened (side table, 1 GiB cap, double/invalid delete); scientific Float format |
| `1d28886` | variable-size frames (32 MiB of locals, 8192 variables), block slot reuse, per-variable escape ids |
| `09fac6c` | `Void`/`AnyType` rejected as value types (`E0121`/`E0300`); recursive array structs (`E0118`); fixed compiler limits report `E0201`/`E0203` |
| `825c4c2` | blocks whose locals have their address taken keep their slots |

The old fixed 8 KiB frame (`FRAME_LOCAL_MAX 3904`, `ARGBASE 4096`, saved `r10`
at `rbp-4000`, 444 temporaries at `TEMPBASE 4608`) in the "Architecture
decisions" list above is historical: see `FUNCTION_ABI.md` (Frame).

Documented, not fixed: shift counts are masked by the hardware, integer
overflow wraps, use after `delete` and stale pointers are not detected,
`rsi`/`rdi` are not preserved by generated code. This is not memory safety.

Stage 3 is not complete.

---

# Stage 3.6: language semantics and edge cases

Audit: `SEMANTICS_AUDIT.md`. The suite should total 553 tests (426 before); the
full run had not finished when this entry was written.

| Commit | Change |
|--------|--------|
| `1359d4a` | semantics audit |
| `1cf3931` | literal shift counts outside 0..63 are `E0125`, others panic; wrapping rules defined |
| `02a9fc4` | flat chains no longer use a temporary per operator; spanned `E0203` for temporaries; `check` runs codegen; arena exhaustion exits 1 |
| `3d65718` | exact escape set (`E0126`); `-0.0` printed; operator messages |
| `7685929` | CLI limits and file names are errors; paths quoted; parser says when it stops |

Stage 3 is not complete. This is not memory safety.

## Stage 3.8: memory safety and final verification

Done by one agent, no subagents. Astra is **not memory safe**.

* **Heap alias lifetime escape** (`a5cdf85`). Before the fix, 11 of the first
  20 probe programs that keep a dead local's address were accepted. Alias
  classes close them and the further cases found while testing the fix
  (`LIFETIME_ANALYSIS.md`). Cost, measured on 8000 pointer variables with 8000
  stores: `check` 241 ms before, 734 ms after.
* **`delete`**: behaviour unchanged, documented and tested. It accepts exactly
  the start address of a live block.
* **Unknown flags**: stay warnings on `build`, `run`, `check`; exit status is
  unchanged by them.
