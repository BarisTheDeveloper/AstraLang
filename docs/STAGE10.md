# Stage 10: Advanced optimization and compiler performance

Status: **in progress.**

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

## Optimizer and code generator work (self-hosted compiler)

All of it is in `selfhost/` (the seed's IR backend is unchanged) and only runs
with the optimizer on; `--no-opt` keeps the old, simple paths.

### Data-flow foundation (`62_flow.ast`)

* CFG successors from the terminator of each block (`BR`: one, `CBR`: two).
* Per block bit sets over the *tracked* locals (not address-taken, not
  aggregates): `USE`, `DEF`, `IN`, `OUT`; backward liveness solved by
  iterating to a fixed point (monotone: sets only grow, so it ends).
* Forward constant lattice per block entry and local: unreached / constant /
  unknown; meet keeps a constant only if every reaching path stores the same
  one; results iterate to a fixed point (states move only 0 -> 1 -> 2).
* Budget: `blocks x words` must fit the tables, else the analysis is skipped
  for that function. That loses an optimization, never correctness.
* Invariants relied on: values never cross blocks (only locals do);
  address-taken locals are never tracked, so a store through a pointer or a
  call cannot change a tracked local; unreachable blocks never contribute.

### Optimizations built on it (`60_opt.ast`)

* Global dead-store elimination: a store to a tracked local that is not live
  out of any later path is removed (loop-carried values stay live through the
  back edge). A store whose value has a side effect keeps the effect.
* Constant propagation across blocks: constants that reach a block along every
  path seed its local folding; loads become constants, arithmetic and compares
  fold, and a branch on a known condition becomes a jump (then jump threading
  removes the dead path). Division and shifts are never folded where they
  could trap, as before.
* Tests: `tests/irself/opt_shape.ast` + `tools/test_selfhost_opt.sh` assert
  the generated shape (they fail on the previous compiler), and
  `tests/irrun/flow_dead_stores`, `flow_constants` run the cases that must
  *not* be optimized (loop-carried, read on one path, changed in the loop,
  read after a call, parameters, merged-different).

### Register allocation (`74_regalloc.ast`)

Linear scan over live intervals replaces "the five heaviest locals own a
register for the whole function". Intervals come from liveness (loop heads and
latches included) plus the last use of loads read straight from a register;
spill choice is by loop-depth-weighted use count; a register is only used if
its locals pay for the save and restore. General registers (rbx, r12-r15) and
xmm6..xmm15 are allocated by the same routine. Result: eight sequential
loops with their own local went from 47 frame reads to 7. The compiler still
reaches a bootstrap fixed point.

### Float code generation (`72_float.ast`)

Float locals live in xmm6..xmm15 (callee-saved, saved in the prologue and
restored before every return), temporaries within a block in xmm2..xmm5 when no
call (which clobbers them) lies between definition and last use; operands are
read in place (`addsd xmm0, [mem]`), constants come from a per-function pool,
compares branch directly. NaN is handled through the parity flag; the
fixture `tests/irrun/float_regs` covers every compare form with NaN, inf and
-0.0, more float locals than registers, floats across calls and recursion.
An interleaved side measurement during development gave 571 ms before and
482 ms after for locals and operands in registers. It is not the Stage 9
baseline: that is 549 ms (`float`, `base`, table above), measured by
`tools/bench_stage10.sh`. The result that counts is the final run of that
script; temporaries were only timed under load and are not claimed.

### Control flow in the emitter

Branches to the next block are omitted, conditional branches to it inverted
(including float compares), and a short loop test is emitted again at the back
edge so a loop executes one conditional branch per iteration. A block
emitted twice is correct because labels belong to the layout position, not the
body. `tests/irrun/loop_rotation`.

## Verification (compiler of commit 9045ea9)

| Check | Result |
|---|---|
| Full suite, serial, one process (`tests/run_tests.sh`) | 3490 passed, 0 failed, exit 0 (53 min) |
| Bootstrap: seed -> stage1 -> stage2 -> stage3 | stage2 and stage3 identical, assembly and executable |
| Differential, seeds 30000-30399, `EXT=1`: seed `--ast`, IR, IR `--no-opt`, self-hosted, self-hosted `--no-opt` | 400 same, 0 mismatched, exit 0; 64 programs ended in a trap (output and exit code equal) |
| Diagnostics, 600 mutated programs, seed against self-hosted | 600 identical, exit 0; 532 rejected |
| `tools/run_ir_tests.sh --release` (seed; not part of the suite) | 310 passed, 0 failed |
| `tools/test_stress.sh` | 62 passed, 0 failed |

3490 = 3446 of Stage 9 + 44 results from the new fixtures. The stage3 compiler
is compiled by itself with every optimization on, so float registers, data
flow, register allocation, branch layout and loop rotation are all exercised
by the bootstrap; `tools/test_selfhost_opt.sh` checks their generated shape.

### Defects found by the verification

* Diagnostics seed 21145: for `Nope[2][3] x = 4;` the seed reports E0300 and
  E0111, the self-hosted compiler reported only E0111. It predates this stage.
  Fixed; `tests/diagnostics/array_unknown_elem_init`.

### False alarms, and their cause

* A differential run in which every seed "differed", and four isolated
  output differences (`loop_rotation`, `string`, `struct`, `alloc`), came from
  two copies of the same command writing the same executables: a command that
  had timed out was still running. The log of the second copy shows the same
  random differences. Alone, the 400 seeds have no mismatch and the four
  programs gave the same output in 12 of 12 rebuilds each.
* `tools/diff_diag.sh` takes the compiler as its third argument, not from
  `SELF=`; one run therefore tested an older compiler and was repeated.

### Running the suite in parallel

`tools/run_tests_parallel.sh [JOBS]` runs the same tests in 15 parts, each in its
own copy of the repository. `SECTIONS` and `SHARD` in `tests/run_tests.sh` select
a part; without them that script runs everything, as before.
Measured with 6 jobs on a busy machine: 3490 passed, 0 failed, exit 0, 23 minutes
(serial: 53). A failure of one part, or a part that does not report, fails the run.

## Final benchmark

`tools/bench_stage10.sh`, same method as the baseline; raw output in
`docs/STAGE10_BENCH.txt`. Median ms of 7 interleaved runs, all outputs equal
to the seed's. Base is the Stage 9 compiler, timed again in the same run because
the machine was about 6 % slower than for the baseline.

| | seed | base (Stage 9) | self (now) | self/base | self/seed |
|---|---|---|---|---|---|
| float | 392 | 582 | 355 | **0.61** | 0.91 |
| recur | 212 | 240 | 192 | **0.80** | 0.91 |
| array | 208 | 198 | 185 | **0.93** | 0.89 |
| loop | 72 | 76 | 72 | 0.95 | 1.00 |
| calls | 113 | 99 | 96 | 0.97 | 0.85 |
| branch | 550 | 569 | 557 | 0.98 | 1.01 |
| arith | 484 | 488 | 482 | 0.99 | 1.00 |
| ptr | 137 | 145 | 144 | 0.99 | 1.05 |
| struct | 246 | 335 | 342 | 1.02 | 1.39 |
| string | 181 | 187 | 192 | 1.03 | 1.06 |
| alloc | 52 | 59 | 52 | 0.88 (noise) | 1.00 |
| geometric mean | | | | **0.914** | 0.997 |

* Real gains: `float` (39 % less time), `recur` (20 %), `array` (7 %). The other
  differences are 5 % or less, within what placement and noise can do, and are
  not claimed. `alloc` is noise as well: its best runs are 50 and 51 ms.
  Without it the mean is 0.917.
* No benchmark is measurably slower. `struct` did not improve and is the
  largest remaining gap to the seed (1.39).
* Compile time: the 11 small programs equal; many small functions (`manyfn`)
  347 -> 379 ms, 9 % slower, the price of the new analyses; one large function
  105 -> 97 ms; the compiler's own source 541 -> 547 ms (seed: 10852 ms).
* Peak memory on its own source 13.9 -> 14.6 MB. Its assembly is 2.5 % and its
  executable 3.7 % smaller than what the Stage 9 compiler makes of the same source.

## Status

* Implemented and tested: everything under "Optimizer and code generator work",
  function alignment, no stack probe for small frames.
* Measured: the final benchmark above.
* **Not implemented**: loop-invariant code motion, induction-variable strength
  reduction, common subexpressions across blocks, dominator tree, live-interval
  splitting, tail calls, inlining, aggregate (struct copy) optimization,
  compile-time profiling of the compiler.

### Known limitations

* A function whose blocks x locals exceed the data-flow tables is compiled
  without the cross-block passes.
* Loop rotation repeats short loop tests, which costs code size.
* Programs of many small functions compile about 9 % slower than in Stage 9.
* All of it is in the self-hosted compiler; the seed's code generator is unchanged.
