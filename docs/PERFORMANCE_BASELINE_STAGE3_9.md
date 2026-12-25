# Performance baseline (Stage 3.9)

Measured 2026-12-19 on a 13th Gen Intel Core i5-13400F (16 logical CPUs),
Windows 11, NASM and MSVC `link.exe`, at commit `855703c`. Each time is the
median of 5 runs; memory is the peak working set of the `astra.exe` process
(children not included). Sources are generated, not committed.

| # | Source | Lines | `check` | `build` | NASM alone | Peak | `.asm` |
|---|---|---|---|---|---|---|---|
| 1 | small | 5 | 13 ms | 96 ms | 22 ms | 5 MB | 1 KB |
| 2 | medium (50 functions) | 103 | 15 ms | 233 ms | 159 ms | 6 MB | 96 KB |
| 3 | large (250 functions, 5000 locals) | 5503 | 591 ms | 5.8 s | 5.2 s | 31 MB | 1.8 MB |
| 4 | pointer-heavy (4000 pointer variables) | 2005 | 294 ms | 2.4 s | 2.1 s | 26 MB | 1.0 MB |
| 5 | struct-heavy (32 structs, 3000 values) | 1535 | 131 ms | 1.3 s | 1.1 s | 21 MB | 1.2 MB |
| 6 | deep expressions | 83 | 80 ms | 3.8 s | 3.7 s | 55 MB | 4.3 MB |
| 7 | one function, 8001 pointer variables | 8005 | 1.08 s | 7.8 s | 6.7 s | 47 MB | 2.0 MB |

Code generation is not timed separately: `check` runs it.

## Findings

* **NASM dominates `build`** on everything but the smallest file (68% to 97%
  of the time).
* **Stage 3.8 alias scan.** Against the Stage 3.7 compiler (`66b5564`), source 7
  checks in 1.08 s against 205 ms, source 4 in 294 ms against 72 ms. Both grow
  roughly with the square of the variable count. A compiler with the class scan
  (`sm_alias_marks`) stubbed out checked source 7 in 0.33 s against 1.17 s, so
  the scan is the cost. Sources without many pointers are not slower.
* **NASM options.** The driver uses NASM's default optimisation. `-O1` took
  2.1 s instead of 5.2 s on source 3 but made no difference to source 7.
  *Changed on 2026-12-25:* the seed passes `-O1`, as the self-hosted compiler does.
  Building the compiler written in Astra (3.4 MB of assembly) went from 75 s to 2.2 s
  and `tools/bootstrap.sh` takes 7 s; its object is 2.8 % larger. The programs in
  `tests/bench` run as fast as before within the noise of 6 %.

## Decisions

Nothing was optimised. The scan affects only functions with thousands of
pointer variables, is at most about a seventh of their build time, and is part
of a safety check. Candidates for a later milestone, each needing its own
measurement: cache marks per alias class; study NASM's options.

The full unsplit test suite takes about a quarter of an hour.
