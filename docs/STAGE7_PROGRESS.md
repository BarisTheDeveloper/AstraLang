# Stage 7: progress and status

Done: nasm scalability, IR-to-IR optimiser (`STAGE7_OPTIMIZATION.md`),
registers and frames (`STAGE7_REGISTER_ALLOCATION.md`), differential testing,
and the IR backend as the default.

## Selecting a backend

`build`, `run` and `check` use the IR backend. `--ast` selects the old AST
backend, `--ir` is still accepted, `--no-opt` turns the IR optimiser off. The
build message ends in `(ir backend)` or `(ast backend)`. There is no fallback.

## Limits of the IR backend

| Limit | Value | Kind | Behaviour when exceeded |
|---|---|---|---|
| frame | 32 MiB | architectural (stack probe) | `E0201` |
| functions, globals | 256 | frontend table size | diagnostic |
| IR instructions, operands, blocks, constants, locals | 1 048 576 / 2 097 152 / 262 144 / 524 288 / 524 288 | fixed tables | `builder-limit` with a source location |
| frontend working memory | 128 MiB | fixed arena | diagnostic |
| scalar slot sharing | functions of up to 1024 locals | keeps a quadratic fit small | no sharing, nothing rejected |
| expression depth | 1000 | frontend | `E0203` |

The AST backend's 444 pending temporaries (`E0203`) do not exist in the IR
backend; both behaviours are tested. The tables are static, so they cost
address space in the compiler whether used or not.

## Not done

* Cross-block propagation, loop-invariant code motion, inlining.
* Float locals in registers.
* Eviction or spill-slot choice in the temporary allocator.
* The `-g` size rule is applied to the IR backend's text only; the AST backend
  still assembles large text with debug information.
