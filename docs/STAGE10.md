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
