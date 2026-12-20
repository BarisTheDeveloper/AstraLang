# Stage 6 progress: native backend from the typed IR

`astra build|run|check --ir [--release]` compiles through
source -> lexer -> parser -> sema -> typed IR (`irlower`) -> IR validation ->
optional `iropt` -> `irgen` (NASM) -> nasm -> link.exe. The AST backend is
unchanged and stays the default. See `STAGE6_ARCHITECTURE.md`, `STAGE6_ABI.md`,
`STAGE6_RUNTIME.md`, `STAGE6_BACKEND_COVERAGE.md`.

## Phases

| Phase | State | Evidence |
|---|---|---|
| A architecture | done | `STAGE6_ARCHITECTURE.md` |
| B instruction selection | done | `compiler/irgen.asm`, one template per opcode |
| C register allocation | done, correctness first | per-block linear allocation to `rbx r12-r15`, spill slots; `tests/irrun/pressure` |
| D Windows x64 ABI | done | positional register arguments, hidden aggregate result, 32-byte shadow space, probed big frames; `tests/irrun/calls_abi`; `STAGE6_ABI.md` |
| E control flow | done | `flow`, `logic_order` (short-circuit order observed through side effects) |
| F scalar semantics | done | `int_edges`, `float_edges`, `trap_div`, `trap_shift` |
| G memory and aggregates | done | `data_types`, `pointers`, `strings`, `trap_bounds`, `trap_null`, `trap_delete` |
| H globals and constants | done | `data_types` (globals of every type) |
| I runtime | unchanged runtime reused | `STAGE6_RUNTIME.md` |
| J optimisation | folding and dead pure code only, `--release` | same expected files for debug and release; `tests/irrun/opt` |
| K PE and CLI | done | tagged output, no fallback, failed IR build removes the old exe; cli tests `ir_*` |
| L differential | done | every `tests/irrun` program on both backends, stdout, stderr, exit code |
| M execution | done | `tools/run_ir_tests.sh` builds and runs all executable fixtures with `--ir` |

## Limits

| Limit | Value | When exceeded |
|---|---|---|
| Front-end limits | unchanged (`ABI_HARDENING.md`) | `E0xxx` as before |
| IR types | table of 1024 (`TY_CAP`); the front end still stops at 256 | lowering adds at most one pointer type per type |
| Functions / globals | 256 / 256 | `builder-limit` |
| Constants | 524288 | `error: ir backend: builder-limit at line L column C` |
| IR locals per function | 131072 (front-end variables 8192, the rest are temporaries) | same |
| Blocks / instructions / operands | 262144 / 1048576 / 2097152 | same |
| Frame | 32 MiB + 72 KB | `ir backend: frame too large` |
| Generated text | the 128 MiB compiler arena | `E0203` |

Every limit stops with a message and no executable. `tests/irlower/*-limit`
and `type_headroom` cover the table limits (lowered caps via `--capc/--capb/
--capl` reach them from small sources); `cli ir_big_*` covers the user-visible
path with a real 1400-statement source.

## Known limitations

* nasm is superlinear on very large functions: 14 MB of generated text builds
  in 15 s, 27 MB in 59 s, 53 MB in 200 s. `check --ir` of the same source takes
  0.1 s. A `&&` costs about 260 bytes of text.
* Every scalar temporary of the lowering takes an 8-byte frame slot; only
  aggregates (and scalars with disjoint lives) share space.
* Floats are held as bit patterns in general registers and moved through `xmm0`
  and `xmm1` per instruction: correct, not fast.
* Values are allocated per basic block with no eviction, so a long expression
  spills rather than reordering.
* Generated code does not preserve `rsi`/`rdi`/`rbx`... for callers other than
  the runtime (same as the AST backend): a generated function is never a Win64
  callback.
* The IR backend is not the default.

## Benchmark (one program: `fib(35)`, 20 million integer loop iterations over a
1000-element array, 20 million float additions; identical output on all four)

Steady state, five runs after the first (the first run of a new exe is slower
on this machine: 0.9 s to 4 s, virus scanning):

| Build | Compile | Run |
|---|---|---|
| AST backend, debug | ~100 ms | ~250 ms |
| AST backend, `--release` | ~100 ms | ~255 ms |
| IR backend, debug | ~100 ms | ~203 ms |
| IR backend, `--ir --release` | ~100 ms | ~203 ms |

The IR output is about 20 percent faster here; `iropt` changes nothing on this
program because it has no constant operations to fold. One program, one
machine: indicative only.

## Verification

* Unsplit `bash tests/run_tests.sh`, fresh build: **1528 passed, 0 failed**.
* `tools/run_ir_tests.sh` (parallel, 8 shards): 267 passed, 0 failed in debug
  and in release, before the last fixtures were added; the same script runs
  inside the unsplit suite (`== ir backend ==`).
