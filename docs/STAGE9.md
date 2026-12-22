# Stage 9: native compiler evolution

Starting commit: `bf3576c31ae9c53afce194b238f7708c322bf1e3`, branch
`stage3-wip`.

## Entry gate (Stage 8.1)

The starting code is the Stage 8.1 result. Its full verification ran in a
fresh clone of `02a020c` (`docs/STAGE8_1_HARDENING.md`, Results): suite
3400 / 0, IR tests, limits, stress, differential runs and bootstrap. Between
`02a020c` and the starting commit only documentation and `.gitignore` changed.

A second run of the gate on `bf3576c` was started and then stopped at the
user's request, during the full suite; only its build step had completed. The
entry gate therefore rests on the earlier run.

## Architecture and risk assessment

Two compilers share one language: the NASM *seed* (about 27 500 lines in
`compiler/` and `runtime/`) and `astrac`, written in Astra (`selfhost/`, about
5 500 lines). Both emit NASM text and link with the NASM runtime.

| Area | Seed | `astrac` | Risk |
|---|---|---|---|
| Lexer, parser | byte scanner, recursive descent | same design | low: fixtures and mutation compare them |
| Types | interned table, 32-byte records | interned table (`20_types.ast`), 1024 entries | low: limits are reported |
| Sema, `E0120` | flow-insensitive | same rules | medium: two copies of every rule; a change goes into both |
| Lowering | typed IR, values stay in their block | same IR | low |
| IR validation | `irverify.asm`, after lowering and optimizing | **none** | high: an optimizer mistake became wrong code silently |
| Optimizer | block-local, `iropt.asm` | folding, constants, unused values only | medium: weak code, little to go wrong |
| Registers | values in stack slots, some locals in registers | scalar locals in `rbx`, `r12`-`r15` | medium: relies on locals whose address is never taken |
| Code generation | NASM text | NASM text | low; `rsi`/`rdi` are not preserved, so no Win64 callbacks |
| Runtime | `kernel32` only, heap blocks tracked in a table | shared, plus `__` builtins | low; use after `delete` is not detected |
| Toolchain | `nasm.exe`, MSVC `link.exe` | the same | both are still required |

Undocumented invariants found in `astrac`, now checked or written down:

* A value is defined before its use and in the same block (checked).
* A branch target is patched before code generation (checked).
* Only a local whose address is never taken may live in a register, be
  forwarded or have a store removed (`find_taken`).
* A function has at most four parameters, the compiler's own helpers included.
* The backend forwards a result in `rax` only to the next instruction, when it
  has exactly one use.

Decisions: add the missing verifier first, then optimize behind it. Leave the
lexer, parser and sema as they are.

## Implemented changes

### IR verifier for `astrac` (`selfhost/65_verify.ast`)

`astrac` had no IR validation: a wrong optimization reached code generation
silently. It now checks every function after lowering and again after
optimization, and stops with `internal: invalid IR <when> in <function>,
instruction <n>: <rule>`. The rules are those of the seed's `irverify.asm`:

* every block is non-empty, contiguous and ends with exactly one terminator,
  last; branch targets exist;
* an operand is a constant, or an earlier, live result of the same block that
  has a value; locals and globals are in range;
* operand and result types of every opcode (arithmetic, comparison, negation,
  conversion, loads and stores, addresses, fields, indexes, null checks,
  copies, zeroing, `new`, `delete`, `print`);
* calls: callee exists, argument count and types, aggregate result local;
* `ret` matches the function's return type; a constant global is never stored.

Tests: `tools/test_selfhost_verify.sh` appends `tests/irself/verify_main.ast`
to the compiler's own sources and builds 55 broken functions, one per rule,
each of which must be rejected with the expected message. It runs in the suite
as `self/ir_verifier_rejects_broken_ir`. Every executable fixture and the
compiler itself pass the verifier, optimized and not.

### Optimizer (`selfhost/60_opt.ast`, `selfhost/70_backend.ast`)

All are block-local and run behind the verifier.

| Change | Why it is safe |
|---|---|
| `x+0 x-0 x\|0 x^0 x<<0 x>>0 x*1 x/1`, `x*0 x&0 -> 0`, `x%1 -> 0` (Int only) | exact for wrapping 64-bit Int; no Float identity is used (`-0.0`, NaN) |
| `b == true -> b`, `!!b -> b` | Bool only |
| branch on `!x` branches on `x` with the targets exchanged | lets `<=`, `>=` and `!=` fuse with the branch |
| a repeated computation reuses the earlier result (window of 64 instructions) | operands are equal; a repeated `/`, `%`, index or null check cannot trap where the first did not; a load is reused only until a store to its local |
| store to a local whose address is never taken, overwritten before any read | the local is not observable; calls and pointers cannot reach it |
| a jump to a block that only jumps goes to the final target; `cbr` with equal targets becomes `br` | control flow only |
| immediate operands (`add rax, 5`), shifts for multiplication by a power of two and for constant shifts in range, division by a constant other than 0 and -1 without the zero and -1 tests | the excluded constants keep the run-time traps and the `Int` minimum rule |

Tests: `tests/irrun/opt_identities`, `opt_stores_branches` (stdout checked on
the AST backend, both IR modes of the seed and both of `astrac`; the expected
files come from the AST backend), and `tools/test_selfhost_opt.sh`, which
checks the assembly of `tests/irself/opt_shape.ast` (one bounds check for
`a[i] = a[i] + 1`, no `sete`/`setl` in a `<=` loop, no store of an overwritten
value, `shl`, immediate `add`, no `imul`); it runs in the suite as
`self/optimizations_apply`.

### Seed: every unused variable is reported

Found by the mutation test (`tools/diff_diag.sh 21000 600`, seeds 21228 and
21594). The seed warned only about the last variable to occupy each frame
slot, so an unused variable in a sibling scope was silently dropped. It now
records use per variable id and warns for all of them, in declaration order.
Existing fixtures are unaffected (288 valid fixtures give the same output in
both compilers). New fixture: `tests/warnings/unused_sibling_scopes` with an
exact-output file (`.expected_warn_full`, a new optional marker).

