# Stage 10: Advanced optimization and compiler performance

Status: **complete** (limits at the end). The first part of this file is the record
of the first half of the stage; the completion work started from `718b4e2` and is
described from "Optimizer and code generator" on.

## Verified starting point

* Branch `stage3-wip`, starting HEAD `3fe8130`
  ("docs: Stage 9 final verification, limitations, deferred work"), the
  expected Stage 9 head. Working tree clean (only untracked scratch under
  `build/`). 11 commits ahead of `origin/stage3-wip`; nothing is pushed in
  this stage.
* Inputs read: `docs/STAGE9.md`, `docs/STAGE9_BENCH.txt`.

## Stage 9 entry verification (executed on 3fe8130)

The standalone checks, not the main suite:

| Check | Result |
|---|---|
| `bash tools/run_ir_tests.sh` | passed 300, failed 0 |
| `bash tools/run_ir_tests.sh --no-opt` | passed 300, failed 0 |
| `bash tools/run_ir_tests.sh --release` | passed 300, failed 0 |
| `bash tools/run_ir_tests.sh --ast` | passed 270, failed 0 |
| `bash tools/test_stress.sh` | passed 62, failed 0 |

Logs: `build/s10_ir_tests.log`, `build/s10_ir_tests_modes.log`,
`build/s10_stress.log` (scratch, not tracked). The Stage 9 full suite result
(3446/0) is in `docs/STAGE9.md`; it was not rerun for the entry gate because
nothing but documents changed after it.

Notes on the CLI used by these checks: `build/astra.exe build|run|check <file.ast>`
uses the IR backend with the optimizer by default; `--no-opt` skips the
optimizer, `--ast` selects the original backend that generates NASM straight
from the syntax tree. There is no project mode: one source file per build.

## Baselines (before any Stage 10 change)

Raw output: `docs/STAGE10_BENCH.txt`; script `tools/bench_stage10.sh`
(Stage 9 methodology, unchanged: interleaved rounds of every configuration,
compile 5 / run 7 / compile-the-compiler 3 repetitions, medians, process
wall-clock). Added in this stage: the `alloc` benchmark (`new`/`delete`
churn), peak working set of the compiler (`tools/peak_mem.ps1`, polled every
10 ms, so a lower bound) and clean build time of the seed. CPU load 1-5 %.
The `base` column is the Stage 9 `astrac` (`3fe8130`), kept fixed so later runs
compare against it; at the baseline `self` is the same executable, so the
difference between the two columns is the noise floor (about 2 %, at most
4 ms in the table below).

**A discarded run.** The first baseline had 183 failed builds: the seed refuses
to rebuild a name whose `build/<name>.owner` still points at an existing
source, and the Stage 9 benchmark sources were still there. Those seed
columns were timings of refusals and its run times came from stale
executables. The script now deletes the ownership files and old outputs
first; the whole baseline was rerun and has no failures and no output
differences. (The Stage 9 numbers were not affected: that run started clean.)

Run time of the generated program, median ms:

| program | seed | seed-noopt | seed-ast | base | self | self-noopt |
|---|---|---|---|---|---|---|
| alloc | 44 | 42 | 45 | 44 | 45 | 45 |
| arith | 440 | 442 | 442 | 442 | 440 | 445 |
| array | 191 | 252 | 252 | 179 | 177 | 372 |
| branch | 513 | 520 | 566 | 531 | 531 | 578 |
| calls | 99 | 104 | 111 | 89 | 88 | 124 |
| float | 366 | 444 | 830 | 549 | 549 | 657 |
| loop | 61 | 66 | 99 | 64 | 64 | 141 |
| ptr | 119 | 117 | 120 | 125 | 121 | 131 |
| recur | 193 | 189 | 237 | 216 | 220 | 217 |
| string | 169 | 177 | 211 | 175 | 174 | 235 |
| struct | 234 | 238 | 261 | 316 | 314 | 344 |

Compiler: the compiler's own source takes 7590 ms (seed) and 444-446 ms
(`astrac`, optimized; 594 ms with `--no-opt`); peak working set 19.3 MB (seed),
13.1 MB (`astrac`); clean build of the seed 1.32 s (3 runs). Generated
assembly of the compiler's own source: 1 014 828 bytes (seed), 1 023 075
(`astrac`), 1 494 700 (`astrac --no-opt`); executables 212 480, 242 688,
347 136 bytes.

What the baseline says: the gaps to close against the seed are `float` (549 vs
366 ms), `struct` (314 vs 234) and `recur` (220 vs 193; the Stage 9
regression is still there, 216-220 against 192-199 for the seed).

## The Stage 9 recursion regression: investigated and explained

Stage 9 measured `recur` about 9 % slower with the self-hosted compiler
(195 -> 212 ms) and recorded the cause as unknown, adding that 16-byte
alignment had made no difference. **That second statement was wrong**: its own
numbers were 211 ms aligned against 231 ms unaligned (corrected in
`docs/STAGE9.md`).

Method. Every experiment below uses `build/rexp/mk.sh` (scratch), which
assembles and links exactly as the driver does (`nasm -O1 -f win64`, the
program object before the runtime object, `/Brepro`); its output was checked
byte-identical to the driver's executable. Programs are timed interleaved,
21 (or 15) runs each, median and best reported.

1. *Reproduce.* Executables built by the real drivers: Stage 9 start
   (`bf3576c`) 208 ms, Stage 9 end 224 ms, seed 203 ms. (My first attempts used
   a different link order and nasm level, which moved the code and made the gap
   disappear: a first sign that placement matters.)
2. *Which function.* `fib(38)` alone: 315 ms vs 332 ms. `ack` alone: no
   difference.
3. *Instruction differences* in `fib`: immediates instead of `mov rcx, n`,
   and frame slots two offsets lower. Fewer instructions, same dependency
   chains (the argument still goes through a stack slot).
4. *Placement experiment.* The same assembly with `align N` before every
   function, `fib(38)`, median ms:

   | | no align | align 16 | align 32 | align 64 |
   |---|---|---|---|---|
   | Stage 9 start | 317 | 316 | 362 | 307 |
   | Stage 9 end | 335 | 318 | 346 | 308 |

   With identical placement the two versions run equally fast; the new code
   is never slower. Alignment 32 is the worst for both, 64 the best, so the
   effect is not monotonic and not a property of the instructions.
5. *Conclusion.* The regression is code placement (where the loop and call
   targets of `fib` fall relative to fetch and cache-line boundaries), not
   instruction selection. The small size changes of the Stage 9 optimizer moved
   `fib` to a worse place. The exact micro-architectural mechanism was not
   identified (no performance counters were used); the evidence is the
   controlled placement experiment above.
6. *Change made.* Every generated function starts on a 16-byte boundary
   (`align 16`), the usual compiler practice. Measured on all 11 benchmarks,
   Stage 9 end vs aligned, median ms: `recur` 226 -> 202, `string` 149 -> 140,
   all others equal within noise (alloc 45/48, arith 450/453, array 185/184,
   branch 543/542, calls 90/90, float 567/568, loop 67/69, ptr 136/134,
   struct 329/331); no benchmark is slower. Test: `tools/test_selfhost_opt.sh`
   checks that every function label is preceded by `align 16` (the Stage 9
   compiler fails that check).

Consequence for the rest of the stage: small differences (about 5 %) in
call-heavy code can be placement, not code quality. A speed-up or slow-down in
such a benchmark is only claimed when it is larger than that or confirmed by
an aligned control.

## Optimizer and code generator (self-hosted compiler)

All of it is in `selfhost/` (the seed's IR backend is unchanged) and only runs
with the optimizer on; `--no-opt` keeps the old, simple paths (its output for
the compiler's own source did not change by a byte when the emitters were
separated).

### Architecture

The IR of a function is a list of blocks. A value never leaves its block; only
locals cross blocks. So every pass that carries a value from one block to
another does it with a new local (a *temporary*), and register allocation is
allocation of locals.

A pass decides, and marks; `rebuild()` (`61_rebuild.ast`) then writes the
function again. The marks are: replace the instruction by a load of a
temporary, save its result in one, use its operand instead, move it into a
preheader, add a step after it. `rebuild()` also makes preheaders, joins a
block to its only predecessor, drops unreachable code and splits aggregates.
The IR verifier (`65_verify.ast`) runs after lowering and after the last pass, in
every build.

| Order | Pass | File |
|---|---|---|
| 0 | inlining; self tail calls become loops; conditions as control flow; global constants | `48_inline.ast`, `50_lower.ast` |
| 1 | block-local folding, copy and constant propagation across blocks, jump threading | `60_opt.ast`, `62_flow.ast` |
| 2 | addresses become a place or pointer plus a distance; aggregates are split into scalars | `61_rebuild.ast` |
| 3 | dead stores, to a fixed point | `62_flow.ast` |
| 4 | common subexpressions and redundant loads across blocks (two rounds) | `63_cse.ast` |
| 5 | loops: ranges, bounds checks, strength reduction, entry tests, invariants | `64_loops.ast` |
| 6 | aggregate arguments and results without a copy; live-range splitting | `66_calls.ast` |
| 7 | values used more than once get a local | `73_emit.ast` |
| 8 | register and frame slot allocation | `74_regalloc.ast` |
| 9 | emission | `73_emit.ast`, `72_float.ast`, `70_backend.ast` |

### Data flow (`62_flow.ast`)

* Liveness of the *tracked* locals (scalars whose address is never taken):
  backward, bit sets, iterated to a fixed point.
* Constants and copies per block entry: unreached / this operand / unknown;
  the meet keeps an operand only if every reaching path agrees. States only
  move one way, so the iteration ends. A copy `x = y` ends when either is
  stored.
* Reaching definitions are not kept as sets of their own. The two questions
  asked of them ("which operand reaches here on all paths", "does the value of
  this store leave its block") are answered by the two analyses above.
* Budget: `blocks x words` must fit the tables, else the analysis is skipped
  for that function. That loses an optimization, never correctness.

### Common subexpressions and loads (`63_cse.ast`)

Expressions are numbered by operator, type and operands. Per block: which are
computed and still valid at its end, and which are ended in it; forward
availability (intersection over the predecessors) to a fixed point. An
occurrence that is available on every path reads a temporary that the earlier
ones save. An expression ends when a local it reads is stored, or, for a load,
when something may write that memory:

* memory is told apart by *root*: a local, a global, or an unknown pointer;
* a local that no pointer was ever stored or passed on for can only be written by
  name; everything else may be written through any pointer and by any call;
* a store also makes the stored value available to a later load of the place.

Division, checks and dereferences are only reused, never computed earlier.
Dominators (`compute_dominators`) are used by the loop passes.

### Loops (`64_loops.ast`)

* Natural loops from back edges whose target dominates their source; nesting
  by containment. A loop with two entries is not touched.
* Invariants move to a preheader, outermost loop first. **An operation that can
  trap** (division by something not known to be safe, a checked index, a
  dereference, a shift by an unknown count) is moved only from the loop header,
  before anything the program could observe. The entry test is part of the
  loop, so a loop that runs zero times still executes what its header held, and
  only that. Traps keep their order. Where a product or a pointer check could leave the
  first block of the body, `guard_loops` puts a copy of the test in front of the loop; the
  body then is the header and certain to run.
* Induction variables: one store per iteration, constant step, known start;
  their range follows from the loop test. It must not be able to overflow. Sums and
  products that fit for that reason lose their overflow check (`drop_checks`,
  `iv_step_fits`); only such products become additions.
  With it: bounds checks that cannot fail are dropped, the entry test is
  dropped when the first iteration is certain, products with a constant become
  additions. A masked index (`a[i & 15]`) needs no check anywhere.
* Float expressions are moved but never reassociated.

### Calls

* **Inlining** (`48_inline.ast`) at lowering. Candidates have no loop, take no
  address, are not recursive (directly or in a circle), not external. Cost: 6 or
  less always; up to 30 if cost times the number of calls in the program is at
  most 150; 600 per calling function; depth 4. Arguments are evaluated once,
  in order, into locals of the caller. Diagnostics are produced before
  lowering and cannot change.
* **Tail calls**: to itself, a loop; to another function, `leave` and `jmp`. Not
  when a pointer into the frame may exist, an aggregate is passed or returned.
* **Leaf functions** that need no memory have no frame.
* **Aggregates**: the caller's copy of an argument is left out when nothing can
  change the original before the call (the callee copies first thing). A result
  goes straight to its variable if nobody can see that variable.

### Aggregates and memory

* A struct or array of up to 128 bytes that is only used by field or constant
  index is split into scalars.
* Copies of up to 96 bytes are 8-byte moves (wider loads after narrower stores
  would stall), larger ones `rep movsb`.
* Loads and stores use the address directly: `[rbp-n]`, `[rel g+n]`, `[reg+n]`,
  `[reg+reg*8]`.
* Locals in memory share frame slots by live interval. A local whose address was
  taken keeps its slot to itself.

### Register allocation (`74_regalloc.ast`)

Linear scan over live intervals, weights by loop depth, the lightest interval
is evicted. General registers: `rbx`, `r12`-`r15` survive calls and cost a save;
`rsi`, `rdi`, `r8`-`r11` are free but only for an interval without a call or
anything else that uses them. A copy of a local that ends there takes its
register (coalescing). Live ranges are split where a variable gets a new value
that stays inside a block. Joins need no moves because a local has one place in
the whole function. `rax`, `rcx`, `rdx` are scratch. Stack alignment and shadow
space are as in `docs/FUNCTION_ABI.md`.

### Float code (`72_float.ast`)

Locals in `xmm6`-`xmm15`, temporaries in `xmm2`-`xmm5` while no call intervenes;
operands are read in place, results computed in the register of the local they
go to; constants come from a per-function pool; compares branch directly. NaN
is handled through the parity flag.

### Arithmetic and branches

* Division and remainder by a constant: a multiplication (or shifts); checked
  against `idiv` for 14 divisors on 4 million values during development, and
  permanently in `tests/irrun/s10_divide`.
* Loops test at the bottom; branches to the next block are left out.
* Every function starts on a 16-byte boundary.

### Tests

* `tests/irrun/s10_*.ast`: what must not change, for every group above
  (evaluation order, aliasing, zero-trip loops, order of traps, overflow, NaN,
  recursion, structs, register pressure). The expected output comes from the
  seed's AST backend; all backends run them.
* `tests/irself/opt_stage10.ast` with `tools/test_selfhost_opt.sh`: for each
  transformation one function where it must happen and one where it must not,
  checked in the assembly. The compiler before this work fails 20 of them.
* `tests/irself/verify_main.ast`: 63 broken functions the verifier must reject.
* `tools/diff_test.sh` with `OPT=1`: random programs aimed at these passes.

## Compile time

Phases of the self-hosted compiler, measured with a patched copy that stops
after each phase (9 runs each, median, ms; idle machine):

| | own source | a small program |
|---|---|---|
| process start | 52 | 55 |
| lexer, parser, checks, lowering | 31 | 0 (noise) |
| optimizer | 95 | 5 |
| registers and emission | 29 | (noise) |
| NASM | 1039 | 17 |
| link.exe | 49 | 32 |

NASM is about 80 % of a large build, and its time goes by the number of lines:
other layouts of the same lines (`near`, white space, string format) changed at
most 5 %, `-O0` and `-Ox` are far slower than the `-O1` in use. So the way to a
faster build is less assembly:

* the optimizations above, frames without unused room, labels only where needed;
* string literals with the same text share one copy, two lines each;
* own source: 1 958 669 -> 1 378 415 bytes of assembly, 1515 -> 1168 ms;
* many small functions (`manyfn`): 601 -> 366 ms. The 9 % that Stage 10 had lost
  there are more than regained;
* small programs: no measurable difference (process start, NASM and the linker);
* functions at the token limit of the compiler (up to 19 800 statements): six of
  the eight shapes tried build in about half the time, one unchanged, one 1.3 times slower
  (28 000 calls of one inlinable function). Everything that compiled before
  still does.

## Benchmark

`tools/bench_stage10.sh`; raw output in `docs/STAGE10_BENCH.txt` (last two
sections). Interleaved runs, ms, median (best) of 7. Every output equals the
seed's. The machine was idle at the start (load 2-7 %), but the medians are noisy
(two modes, roughly 1 : 1.7), so the best run is given too and a gain is claimed only
where both agree.

| program | seed | seed `--no-opt` | seed `--ast` | Stage 9 | now | now `--no-opt` | now / Stage 9, median | now / Stage 9, best | before / now, best (second run) |
|---|---|---|---|---|---|---|---|---|---|
| alloc | 70 (55) | 66 (59) | 73 (59) | 67 (53) | 65 (55) | 65 (53) | 0.97 | 1.04 | 57 / 56 |
| arith | 760 (466) | 954 (478) | 570 (464) | 1023 (478) | 269 (256) | 961 (477) | 0.26 | 0.54 | 474 / 259 |
| array | 394 (292) | 574 (274) | 547 (301) | 412 (360) | 211 (168) | 776 (388) | 0.51 | 0.47 | 189 / 172 |
| branch | 838 (527) | 543 (532) | 854 (587) | 886 (554) | 340 (330) | 857 (577) | 0.38 | 0.60 | 621 / 342 |
| calls | 167 (120) | 128 (120) | 138 (137) | 113 (106) | 55 (43) | 155 (145) | 0.49 | 0.41 | 102 / 52 |
| float | 405 (394) | 492 (474) | 1507 (879) | 588 (582) | 394 (358) | 1217 (697) | 0.67 | 0.62 | 354 / 362 |
| loop | 86 (79) | 92 (81) | 131 (115) | 96 (88) | 110 (70) | 168 (154) | 1.15 | 0.80 | 79 / 71 |
| ptr | 157 (149) | 269 (144) | 219 (141) | 160 (146) | 152 (144) | 158 (153) | 0.95 | 0.99 | 146 / 140 |
| recur | 232 (218) | 291 (218) | 277 (259) | 270 (234) | 187 (174) | 241 (228) | 0.69 | 0.74 | 192 / 183 |
| string | 346 (194) | 207 (195) | 246 (235) | 385 (195) | 101 (94) | 239 (238) | 0.26 | 0.48 | 193 / 98 |
| struct | 264 (243) | 289 (259) | 303 (291) | 345 (335) | 54 (48) | 484 (374) | 0.16 | 0.14 | 349 / 45 |
| geometric mean | | | | | | | 0.50 | 0.56 | |

* Claimed against Stage 9: `struct`, `arith`, `string`, `calls`, `array`,
  `branch`, `float`, `recur`.
* Not claimed: `alloc`, `ptr` (bound by the heap and by memory latency), `loop` (median
  slower, best faster; 15 more interleaved runs against 718b4e2: 88 -> 75 ms),
  `largefn` and `manyfn` as programs (they mostly measure process start).
* No benchmark is measurably slower than in Stage 9 or than before this work.
* The seed is unchanged; its numbers differ from the first baseline because the
  machine was slower on this day, which is why every column is timed in one run.

| compiling the compiler's own source | seed | Stage 9 | now | now `--no-opt` |
|---|---|---|---|---|
| time, ms (median of 3) | 55514 | 1515 | 1168 | 1978 |
| assembly, bytes | 1 957 052 | 1 958 669 | 1 378 415 | 2 782 711 |
| executable, bytes | 398 336 | 456 192 | 338 432 | 633 856 |
| peak memory, MB | 33.1 | 18.6 | 21.0 | 21.0 |

Clean build of the seed: 2.2-2.4 s. (The source is larger than at the first
baseline.) Peak memory rose by 2.4 MB, the tables of the new passes.

## Verification

Compilers of `b0a3d42`, from a fresh build.

| Check | Result |
|---|---|
| Full suite, serial, one process (`tests/run_tests.sh`) | 3665 passed, 0 failed, exit 0 (49 min) |
| Bootstrap | stage2 and stage3 identical |
| `tools/run_ir_tests.sh`, also `--no-opt`, `--release` | 338 passed, 0 failed, exit 0, each |
| `tools/run_ir_tests.sh --ast` | 290 passed, 0 failed, exit 0 |
| `tools/test_stress.sh`, seed and self-hosted | 62 passed, 0 failed, exit 0, each |
| Diagnostics, 600 mutated programs from 41000, seed against self-hosted | 600 identical, exit 0; 514 rejected |
| Random programs, `EXT=1`, 70000-70399 | 400 same, 0 mismatched, exit 0; 79 ended in a trap |
| Random programs, `OPT=1`, 8000-8399 | 400 same, 0 mismatched, exit 0; 203 ended in a trap |
| Random programs, 40000-40199 | 200 same, 0 mismatched, exit 0 |

The random programs compare the seed (`--ast`, IR, IR `--no-opt`) and the self-hosted
compiler (with and without `--no-opt`): output and exit code. Everything but the
serial suite ran at the same time in a separate copy of the repository. A further
900 `OPT=1` programs (5000-5899) had no mismatch on a build from shortly before.
3665 = 3559 before this work + 106 results from new tests.

One parallel run before the last fixes ended 3656 passed, 1 failed (the limit test
below), and one random run was thrown away: `tools/bootstrap.sh` had deleted
`build/astra.exe` under it.

### Defects found while this was written

* Invariant motion could read a value moved to the same preheader before it was
  computed. Found by `tools/diff_test.sh` with `EXT=1` (seeds 60119, 60155, 60188);
  fixed, `tests/irrun/s10_hoist_order`.
* The register allocator did not count a call at the very first position of a
  live interval. Found by reading; no program is known to show it.
* A test of the call-argument limit no longer reached it, because its empty
  function was inlined. The function now has a loop; what is required is unchanged.

### The seed build that failed once

On 2026-12-22 one `build --ir --no-opt` of random seed 40124 failed and never
again (315 repetitions). Its message was lost, so the cause **is not proven**.
What was shown: both compilers failed when another process, such as a virus
scanner, held `build\x.asm` or `build\x.obj` of the previous build for a moment;
only the `.exe` was waited for. Both now wait up to 5 s for all three
(`tools/test_held_files.sh`, part of the suite). If it was something else, it can
come back; `tools/diff_test.sh` now reports the error text.

### The parallel runner

`tools/run_tests_parallel.sh` runs the same tests in parts, each in its own copy
of the repository. A part must end with its totals, and they must agree with its
exit code. During this work it reported a real failure (the limit test above) with
exit 1. The final result is from the serial run all the same.

## Globals and visibility

No change in this stage. `global`, `pub` and `priv` behave as
`docs/GLOBALS_AND_VISIBILITY.md` says: visibility is parsed, checked and recorded,
not enforced, because there are no modules. Its fixtures are part of the suite.

## Status

**Complete**, with these limits:

* All of it is in the self-hosted compiler. The seed keeps its Stage 9 code
  generator.
* A live interval is one range without holes. A range is split only where a
  value stays inside a block; there is no splitting around calls.
* `xmm` locals are always callee-saved registers, so a small float function pays
  for saving them. Float calls pass arguments as before (`docs/FUNCTION_ABI.md`).
* A load through a pointer is not folded into the instruction that uses it.
* Not inlined: functions with loops, with addresses taken, recursive ones, and those
  over the cost limits. No inlining across a function pointer (there are none).
* Tail calls are not made when an aggregate is passed or returned or a pointer into
  the frame may exist.
* Strength reduction and range analysis need a constant step and, for ranges, a
  constant start and bound. No unrolling, no vectorization.
* Alias information is per variable, not per field or element; nothing is known
  about what a callee writes.
* Functions beyond the table sizes are compiled without the pass concerned.

Deferred, none of it needed for correctness: a second allocation pass for split
intervals, caller-saved `xmm` locals, summaries of what functions write, the same
optimizer for the seed, and replacing NASM, which is most of the compile time.
