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

### Self-hosted compiler: diagnostics that differed from the seed

The 600-case mutation test (`tools/diff_diag.sh 21000 600`) found four kinds
of difference. All are fixed and have fixtures that record the exact output
(`.expected_out_full`, an optional marker of the negative-fixture runners):

| Seeds | Difference | Fix | Fixture |
|---|---|---|---|
| 21228, 21594 | seed dropped unused-variable warnings of sibling scopes | seed (above) | `tests/warnings/unused_sibling_scopes` |
| 21041, 21140 | `astrac` skipped a call to an undefined function in the escape analysis and missed an `E0120` | no function record: the value carries the marks of all arguments, the first four are aliased, arguments are still walked (as `sema.asm` does) | `tests/lifetime/neg/lifetime_undefined_call_marks_{a,b}` |
| 21438 | a value returned from a Void function was reported at `return`, the seed reports it at the expression | `40_sema.ast` | `tests/diagnostics/return_value_in_void` |
| 21542 | after `Ptr[` with a bad element type `astrac` stopped reading the `[N]` suffixes | `30_parser.ast` | `tests/diagnostics/ptr_bad_element_then_array` |

Each `astrac` fixture was checked to fail on the compiler from before the fix.

## Register allocation and generated code

No change to which locals live in registers (scalars whose address is never
taken, `rbx`, `r12`-`r15`, five at most, weighted by loop depth). What changed
is the code around them: immediate operands instead of `mov rcx, n`, shifts
for powers of two, no zero and `-1` tests for constant divisors, compare
fused with the branch also for `<=`, `>=`, `!=`. Float locals still live in
general registers and move through `xmm0`; struct copies still use
`rep movsb`. These two remain the slow cases against the seed.

An experiment that aligned every function to 16 bytes was measured and
dropped: it changed nothing measurable.

## Runtime and memory

Audited, not changed (`runtime/runtime.asm`): heap blocks are recorded by
address, so a double or invalid `delete` is reported without reading through
the pointer; `halloc` never returns null; `chkstk` probes page by page; the
stack-overflow handler exits 101; printing writes in full. One new program,
`tests/irrun/mem_interactions`, combines zeroed globals and heap blocks,
copies onto themselves, copies through pointers and between elements, and
aggregate arguments and results; the AST backend, both modes of the seed and
both modes of `astrac` print the same. No language-level semantics changed.

## Benchmarks

Raw, unedited output: `docs/STAGE9_BENCH.txt` (every sample, the median and
the best). Script: `tools/bench_stage9.sh`.

Conditions: Intel i5-13400F (16 threads), Windows 11, 2026-12-22 about 09:30.
CPU load 1-2 % before and 1-4 % after (nothing else was running). Compile
time: 5 repetitions; run time: 7; compiling the compiler: 3. The six
configurations are interleaved (round 1 of each, then round 2, ...). Times are
wall-clock around the process, so each includes 5-20 ms of process start;
programs under 100 ms are dominated by it. Medians are reported; no figure is
from a single run. Compiler build time, compile time, assembly size,
executable size and run time are separate tables. The benchmarked `astrac` is
byte-identical to the one built from the final sources.

Configurations: `seed` (IR backend, optimized), `seed-noopt`, `seed-ast`,
`self-old` (`astrac` at the start of Stage 9, `bf3576c`), `self` (now),
`self-noopt`.

Run time of the generated program, median ms:

| program | seed | seed-noopt | seed-ast | self-old | self | self-noopt |
|---|---|---|---|---|---|---|
| arith | 447 | 440 | 444 | 440 | 441 | 445 |
| array | 191 | 252 | 254 | 237 | **183** | 374 |
| branch | 507 | 510 | 555 | 541 | 522 | 565 |
| calls | 99 | 103 | 113 | 88 | 89 | 122 |
| float | 368 | 445 | 834 | 549 | 550 | 661 |
| loop | 60 | 66 | 100 | 70 | 67 | 144 |
| ptr | 124 | 120 | 132 | 124 | 121 | 131 |
| recur | 192 | 188 | 231 | 195 | **212** | 216 |
| string | 170 | 172 | 210 | 172 | 173 | 233 |
| struct | 237 | 237 | 262 | 315 | 316 | 344 |

What it shows, `self` against `self-old`: `array` 23 % faster (repeated bounds
checks and index computations are gone) and `branch` 3.5 % faster; `arith`,
`calls`, `float`, `string`, `struct`, `ptr` and `loop` unchanged within the
noise (a few ms). **`recur` is about 9 % slower** (every sample of the new
compiler, 211-217 ms, is above every sample of the old one, 193-206 ms). The
new assembly has fewer instructions. (Erratum, found in Stage 10: the sentence
here used to say that 16-byte function alignment did not change it. The
measurement behind it had `recur` at 211 ms aligned against 231 ms unaligned,
so it did change it; the cause is code placement, see `docs/STAGE10.md`.) It is a regression of this stage and is
listed under limitations. Against the seed, `self` is still 1.5 times slower
on `float` and 1.33 times on `struct`, and about equal or faster elsewhere.

Compile time, median ms (the small programs are all 72-99 ms and are start-up
bound; the seed and `astrac` differ by under 15 ms there):

| program | seed | seed-noopt | seed-ast | self-old | self | self-noopt |
|---|---|---|---|---|---|---|
| largefn (4000 statements) | 92 | 320 | 5616 | 147 | 97 | 768 |
| manyfn (1000 functions) | 352 | 370 | 1409 | 320 | 309 | 460 |
| the compiler's own source | 7514 | | | 494 | 443 | 589 |

Generated size (assembly bytes / executable bytes): `largefn`, the 4000
statement function, is 879 / 7 168 with `self` against 148 486 / 59 392 with
`self-old` (the seed: 915 / 7 168), because overwritten stores are removed and
the constant chain folds away. `manyfn`: executable 164 352 -> 147 968 bytes
(seed 125 952). The compiler's own source: assembly 1 076 988 -> 1 023 075,
executable 263 168 -> 242 688 bytes.

All outputs were compared with the seed's: no difference.

## Final verification

Starting commit `bf3576c`. After the last code commit (`080555d`; the later
commits change only documents and the benchmark script):

* fresh `bash tools/build_compiler.sh`: built, exit 0
* complete, unsplit `bash tests/run_tests.sh` (log `build/final_suite.log`,
  read in full): **passed 3446, failed 0**. It includes the bootstrap
  (stage2 == stage3), the self-hosted compiler over the fixtures, the verifier
  test (55 cases) and the optimizer-shape test. The `Killed` line in the log
  is the `relink_waits_for_release` test killing its own program on purpose.
* `tools/diff_diag.sh 21000 600`: 600 identical, 0 different (520 rejected).
* `SELF=build/self/astrac.exe EXT=1 tools/diff_test.sh 20000 400`: 400 same,
  0 mismatched (68 ended in a trap), five configurations (`--ast`, IR,
  IR `--no-opt`, `astrac`, `astrac --no-opt`).
* generated programs checked: the new statement kinds occur in 216, 195 and
  196 of the 400 programs (287, 261 and 262 statements).
* Not rerun after the last change: `tools/run_ir_tests.sh`, `tools/test_stress.sh`
  and `tools/bench.sh` as separate scripts (their fixtures and stress cases are
  part of the suite). The first run of the full suite in this stage lost its
  output to a filter and is not counted.

## Limitations

* `astrac`'s optimizer works inside one basic block: no loop-invariant code
  motion, no cross-block value reuse, no inlining.
* Float locals are not kept in `xmm` registers (`float` benchmark 1.5x slower
  than the seed); struct copies use `rep movsb` (`struct` 1.33x).
* `recur` is about 9 % slower with the new `astrac` than at the start of the
  stage; the cause is not understood (fewer instructions, alignment ruled out).
* The random generator does not cover every construct; mutation testing
  compares the two compilers with each other, so an error they share is not
  found by it.
* Both compilers still need `nasm.exe` and `link.exe`; one machine and one
  toolchain were measured; benchmark times include process start.
* The full suite takes about an hour because it runs serially.

## Deferred

* Parallel test runner (asked for after this stage; not started).
* Float registers, cheaper struct copies, cross-block optimization.
* Stage 10 was not started.
