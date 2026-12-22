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
