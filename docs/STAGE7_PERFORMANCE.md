# Stage 7: performance

Measured on 2026-12-21 on the development machine while it was about 90% busy
with other programs. Wall-clock times varied by up to 40% between runs there, so
run time is given as **process CPU time, best of 7**, with the variants
interleaved (resolution 15.6 ms). Treat differences under about 20% as noise.
`ast` is `--ast`, `ir` the default, `noopt` is `--no-opt`.

| program | ast ms | ir ms | noopt ms |
|---|---|---|---|
| arith | 641 | 531 | 594 |
| array | 438 | 297 | 406 |
| branch | 703 | 578 | 641 |
| calls | 156 | 94 | 94 |
| float | 1125 | 453 | 688 |
| loop | 125 | 63 | 63 |
| ptr | 156 | 156 | 109 |
| recur | 297 | 234 | 219 |
| string | 281 | 250 | 250 |
| struct | 219 | 250 | 234 |

`struct` is still slower than the AST backend (aggregate results and arguments
are copied through temporaries). `ptr` is dominated by memory access and swings
from run to run.

## Generated text and build time

Sizes are exact. Times are `nasm` plus `link`, wall clock, under load.

| program | ast asm bytes | ir asm bytes | noopt asm bytes | ast ms | ir ms | noopt ms |
|---|---|---|---|---|---|---|
| largefn (4000 statements) | 2 097 849 | 915 | 623 876 | 7900 | 50 | 1097 |
| manyfn (250 functions) | 155 208 | 123 347 | 132 847 | 174 | 247 | 488 |
| largesrc (6000 blocks) | 3 877 061 | 304 873 | 1 928 882 | 40194 | 263 | 1827 |

`largefn` is all constants, so the optimiser folds it away; compare `noopt`.
These three rows were measured before the last two float changes, which do not
touch integer code.

The Stage 6 baseline (`STAGE7_BASELINE.md`) was taken on a quieter machine;
its absolute run times cannot be compared with the table above. Re-run
`tools/bench.sh` on an idle machine for a like-for-like comparison.

## Where the gains came from

* `nasm -g` was the cause of the slow assembly of large programs; it is skipped
  above 512 KiB of text.
* Registers for hot locals and temporaries, direct two-address instructions and
  fused compare-branch.
* Float: values stay in SSE registers, and `cvtsi2sd` no longer depends on the
  previous contents of `xmm0`.
