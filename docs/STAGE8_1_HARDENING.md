# Stage 8.1: hardening the self-hosted compiler

Starting point: commit `86def78`, branch `stage3-wip`, the end of Stage 8
(`docs/STAGE8_SELF_HOSTING.md`). The NASM compiler (the *seed*) and the compiler
written in Astra (`astrac`) both remain.

## Limitations at the start

* `astrac` was not part of the test suite.
* 31 of 330 diagnostic fixtures printed different output.
* Its own table limits stopped with no source location.
* No register allocator: generated code ran up to 2.4 times slower than the
  seed's, and a 4000-statement function gave a 411 KB executable.
* Zeroed globals were written byte by byte into the image, so compiling the
  compiler took about 213 s and produced 67 MB.
* Never tried on a clean checkout.

## What changed

**Diagnostics.** `astrac` prints the same output and exit code as the seed, byte
for byte, on every diagnostic fixture. Finding the remaining differences by
mutation also found defects in the seed, now fixed:

* `x = 1 = 2;` crashed it with an access violation.
* A `const` without a name crashed it.
* `name return ...;` was parsed as a `return`, silently dropping `name`.
* An undeclared type produced follow-on errors after `E0111`.

and two index-out-of-bounds panics in the escape analysis of `astrac`.

**Limits.** `astrac`'s internal table limits report `E0203` with a location and
the capacity (`tools/test_selfhost_limits.sh`).

**Generated code.** `astrac` keeps scalar locals whose address is never taken in
`rbx` and `r12`-`r15`, weighted by loop depth, propagates constants and copies
within a block, and chains float operations through `xmm0`.

**Zeroed globals** go to `.bss` in the seed (both backends).

**Relinking.** Windows can hold an executable that has just run; `astrac` now
waits up to 5 s for it, as the seed did, instead of failing with `LNK1104`.

**Long paths.** A full source path over 259 characters was reported as "max
1000 bytes". The seed now names the Windows limit. The 200-byte name test failed
in a deeply nested clone for this reason; it now uses the longest name that fits
and also asserts the refusal. `astrac` reports "cannot read source file" there.

**Clean checkouts.** `toolchain.conf` was tracked with one machine's absolute
paths; it and `build/.astra-artifacts.txt` are no longer tracked.

## Test infrastructure

`bash tests/run_tests.sh` ends with a section for `astrac`: bootstrap
(stage2 == stage3), executable, diagnostic and limit fixtures with stage3, the
executable fixtures again with `--no-opt`, identical assembly with and without
`--release`, executable and diagnostic fixtures with stage1, and the stress
programs. `SKIP_SELF=1` leaves it out and says so.

| Script | Content |
|---|---|
| `tools/test_selfhost.sh` | fixtures with a chosen `astrac`; `PARTS="exec diag limits"` |
| `tools/test_stress.sh` | large, deep and malformed programs, both compilers |
| `tools/diff_test.sh` | random valid programs, all backends, stdout/stderr/exit separately |
| `tools/diff_diag.sh` | mutated fixtures, diagnostics of both compilers |

A seed number always produces the same program. `diff_diag.sh` treats a crash or
a hang as a failure even when both compilers do it.

## Limit audit

Both compilers enforce the language limits listed in
`docs/STAGE8_SELF_HOSTING.md`. The stress programs check that 64 structs work
and 65 are refused, that deep nesting and 9000 locals are refused, that 1000
functions and 1000 globals work, and that 100 million levels of recursion stop
with `astra: stack overflow`.

## Stress

`tools/test_stress.sh`: 1000 functions, 1000 globals, a 6000-statement function,
3000 locals, 64 structs, 128 K array elements, 2000 string literals, a
20 000-byte literal, expression depth 120, block depth 80, 40 live loop values,
recursion 100 000 deep, a million `new`/`delete` pairs, 5000 nested parentheses
and blocks, a 100 000-term sum, unterminated comments and strings, an empty
file, and eight files of random tokens. No crash and no hang.

## Results

Final verification, 2026-12-21, in a fresh clone of commit `02a020c` (no
`toolchain.conf`, path 70 characters long). Only documentation changed after it.

| Check | Result |
|---|---|
| Build from the clean clone | ok, 36 diagnostic codes registered |
| Full test suite, one unsplit run, self-hosted section included | 3400 passed, 0 failed (about an hour) |
| IR execution tests: default, `--no-opt`, `--release` | 293 passed, 0 failed each |
| IR execution tests: `--ast` | 266 passed, 0 failed |
| Self-hosted limit cases | 10 passed, 0 failed |
| Stress, both compilers | 62 passed, 0 failed |
| Random programs, seed against self-hosted, seeds 9000-9199 | 200 same, 0 mismatched (28 ended in a trap in both) |
| Mutated programs, diagnostics compared, seeds 5001-6000 | 1000 same, 0 different (899 rejected by both) |
| Bootstrap | stage2 and stage3 identical, `.asm` and `.exe` |

Earlier random runs: seeds 6000-6199, 3000-3149 and 5000-5023 had no
mismatch. Mutation seeds 1-250 and 1001-2000 first found 11 differences,
two of them crashes of the self-hosted compiler; all were fixed. Equal results
on random input do not prove that the two compilers agree on every program.

## Performance

`tools/bench_selfhost.sh`, Intel i5-13400F, Windows 11. Each figure is a median
(3 compiles, 5 runs), seed and `astrac` interleaved. The machine was not idle
(about 25% CPU load from other programs), so treat differences under about 10%
as noise. "Before" is `astrac` built at `86def78`; both versions compile the
same programs.

Run time of the generated program, milliseconds (process start is about 60 ms
of each):

| program | seed | before | after |
|---|---|---|---|
| arith | 516 | 523 | 528 |
| array | 235 | 325 | 287 |
| branch | 572 | 638 | 606 |
| calls | 133 | 142 | 118 |
| float | 422 | 737 | 622 |
| loop | 93 | 113 | 104 |
| ptr | 156 | 166 | 160 |
| recur | 237 | 254 | 243 |
| string | 178 | 227 | 177 |
| struct | 274 | 377 | 370 |

Compile time and output size:

| | seed | before | after |
|---|---|---|---|
| 4000-statement function, build ms | 113 | 655 | 182 |
| the same, executable bytes | 7 168 | 411 136 | 59 392 |
| 1000 functions, build ms | 391 | 375 | 372 |
| the same, executable bytes | 125 952 | 166 912 | 164 352 |
| the compiler's own source, build ms | about 6 600 | about 500 | about 530 |

Peak working set of the compiler process (sampled, without `nasm` and `link`)
stayed between 5 and 21 MiB for both compilers.

Generated code is still slower than the seed's for float loops (1.5 times) and
struct copies (1.35 times).

## Reproducing the build

Versions used: NASM 3.02 (tracked in `tools/nasm`), MSVC linker 14.52.37029.0,
Windows SDK 10.0.26100.0 libraries, Python 3.12.10 (toolchain discovery only),
GNU bash 5.3 (scripts).

```bash
python tools/setup_toolchain.py   # writes toolchain.conf
bash tools/build_compiler.sh      # build/astra.exe
bash tools/bootstrap.sh           # build/self/astrac.exe, stage2 == stage3
bash tests/run_tests.sh
```

Layout: `build/astra.exe` (seed), `build/self/astrac.ast` (the concatenated
sources), `build/self/stage{1,2,3}.exe`, `build/self/astrac.exe` (stage3).
Each compiler finds `toolchain.conf` next to its executable or in the current
folder; no environment variable is required. `ASTRA` and `SKIP_SELF` are
honoured by the test runner. Bootstrap output is reproducible because the
linker runs with `/Brepro`.

## Remaining limitations

* Both compilers need `nasm.exe` and `link.exe`; the runtime is NASM.
* `astrac` has no `--ast`, `explain` or `clean`, no guard against two sources of
  the same name sharing `build\<name>.exe`, and no file name or code page check.
* Full paths are limited to 259 characters (Windows ANSI file APIs); no longer since
  Stage 15.
* The register allocator covers scalar locals only. No common subexpression or
  dead store elimination, no inlining, no frame slot reuse.
* The random program generator does not produce every construct: it has no
  `const`, `global` arrays of structs, multi-dimensional arrays of pointers or
  escape-analysis errors. Those are covered by fixtures and mutation only.
* Mutation testing compares the two compilers. A wrong diagnostic that both
  print is not detected by it.
* One machine and one toolchain installation were used.
