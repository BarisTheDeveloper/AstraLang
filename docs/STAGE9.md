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
