# Stage 8: the Astra compiler written in Astra

## Status

The compiler in `selfhost/` is written in Astra. The NASM compiler (the
*seed*) builds it, it then builds itself, and the second and third generations
are identical, byte for byte, in both assembly and executable.

What is **not** self-hosted: the runtime (`runtime/runtime.asm`) is still NASM,
and both compilers call the external `nasm.exe` and `link.exe`. The seed is
needed only to create the first `astrac.exe` on a machine that has none.

## Layout

The sources are concatenated in name order into one program
(`build/self/astrac.ast`), because Astra has no modules. Line numbers in
diagnostics about the compiler itself refer to that file.

| File | Content |
|---|---|
| `selfhost/00_base.ast` | runtime host services, diagnostics |
| `selfhost/10_lexer.ast` | tokens, literals, name and string tables |
| `selfhost/20_types.ast` | type table and layout |
| `selfhost/30_parser.ast` | recursive descent parser, AST |
| `selfhost/40_sema.ast` | names, types, limits, frame accounting |
| `selfhost/45_escape.ast` | the `E0120` lifetime analysis |
| `selfhost/50_lower.ast` | AST to typed IR (same operations and evaluation order as the seed) |
| `selfhost/60_opt.ast` | block-local constant folding and dead value removal |
| `selfhost/70_backend.ast` | IR to NASM text |
| `selfhost/80_driver.ast` | command line, `toolchain.conf`, NASM and linker |

## Build and use

```bash
python tools/setup_toolchain.py    # once
bash tools/build_compiler.sh       # the seed, build/astra.exe
bash tools/bootstrap.sh            # -> build/self/astrac.exe
build/self/astrac.exe run tests/run/extern_host.ast
```

`astrac <build|run|check|tokens|version> <file.ast> [--no-opt]`. Run it from
the folder that should receive `build\<name>.exe`. It finds `toolchain.conf`
next to its own executable, one or two folders up, or in the current folder.
There is no `--ast` backend in `astrac`; that option belongs to the seed.

## Language and runtime additions

One addition: a function declared without a body whose name starts with `__`
is supplied by the runtime (`process __read(String path) -> String;`). It gives
a program arguments, files, string access, string builders and process
execution. See `docs/LANGUAGE_SPEC.md` §4a. The seed's function limit rose from
256 to 2048 and its global limit from 256 to 1024.

## Feature coverage

The compiler needed nothing else from the language: structs, fixed arrays,
pointers, `global` tables, `String`, recursion and the functions above.
Missing features it works around: no modules (one concatenated file), no heap
arrays (fixed global tables), at most 4 parameters (structs), no methods.

## Bootstrap procedure

`tools/bootstrap.sh`:

1. seed builds the sources -> `stage1.exe`
2. `stage1.exe` builds the sources -> `stage2.exe`
3. `stage2.exe` builds the sources -> `stage3.exe`
4. `cmp` of stage2 and stage3, assembly and executable.

Reproducibility: the backend derives every name and label from the source
alone, and the linker runs with `/Brepro`, which removes the time stamp. Without
`/Brepro` the executables differed in the PE header while the assembly already
matched. stage1 differs from stage2 as expected: the seed generates different
code from the same sources.

## Verification

Measured on one Windows 11 machine, December 2026. "stage1" is the compiler
as built by the seed, "final" the one the bootstrap produces (stage3, identical
to stage2).

| Check | Result |
|---|---|
| Seed test suite, fresh build, unsplit (`tests/run_tests.sh`) | 1842 passed, 0 failed |
| Seed executable fixtures: default, `--release`, `--no-opt` (`tools/run_ir_tests.sh`) | 288/288 each |
| Seed executable fixtures, `--ast` | 263/263 |
| Executable fixtures built by stage1 and by final | 263/263 each |
| The same built by final with `--no-opt` | 263/263 |
| Diagnostic fixtures: first code and exit code equal to the seed's, stage1 | 330/330 |
| Diagnostic fixtures: output identical byte for byte, stage1 and final | 299/330 |
| Random programs, seeds 2000-2079 with `EXT=1`, stage1 and final | 80 each, no mismatch, 24 end in a trap |
| Random programs, seeds 1-60, final | no mismatch |

```bash
bash tools/test_selfhost.sh                      # fixtures and diagnostics
bash tools/test_selfhost.sh --no-opt
SELF=build/self/astrac.exe bash tools/diff_test.sh 1 60
SELF=build/self/astrac.exe EXT=1 bash tools/diff_test.sh 2000 80
```

The random programs compare the seed's `--ast`, IR and IR `--no-opt` builds
with the Astra compiler, optimized and not. `EXT=1` adds strings, heap structs,
aggregate arguments and results, and runtime traps. These scripts are not part
of `tests/run_tests.sh`.

Until this stage `diff_test.sh` recorded the exit code of `tr`, not of the
program, so exit codes were not compared. The runs above are made with the fix.

## Performance

Medians in milliseconds; "seed" is `build/astra.exe`. Programs: `tests/bench`.

| | seed | astrac |
|---|---|---|
| startup (`version`) | 153 | 151 |
| `check`, any benchmark | about 150 | about 150 |
| `build`, small programs | 242-275 | 236-253 |
| `build`, the compiler's own source | about 213 000 | about 9 400 |
| `build`, 4000-statement function | 257 | 1265 |
| `build`, 6000 variables | 612 | 2402 |
| run time of generated code | baseline | 0.9x to 2.4x the seed's (worst: float loops) |

* Times near 150 ms are mostly process start in Git Bash.
* The seed's time on a large source is spent in `nasm`, which `astrac` runs
  with `-O1`.
* `astrac` keeps every value in a stack slot and has no register allocator, so
  its code is larger and slower than the seed's. The two large generated
  programs above give 411 KB and 895 KB executables against 7 KB and 85 KB.
  They were measured before zeroed globals moved to `.bss`, which changes the
  compiler's own size (67 MB to 226 KB), not these two.
* Peak working set compiling the compiler: seed about 19 MiB, `astrac` about
  14 MiB (the compiler process only, without `nasm` and `link`).
* There is no per-phase timer. `tokens` and `check` give the front end.

## Limits

`astrac` reports the same limits as the seed at the same boundaries: 2048
functions, 1024 globals, 64 structs, 256 fields, 64 type names, 256 types,
4096 string literals, 200 levels of nesting, 1000 levels of expression tree,
64 nested calls, 8192 variables in a function, 16 MiB per type, 32 MiB per
frame.

Its own table sizes (262144 tokens and IR instructions per function, 65536
blocks, constants and locals per function, 4 MiB-class node tables) stop with
`E0203` and no location.

## Known differences from the seed

31 diagnostic fixtures differ, none in acceptance or first error code:

* `astrac` sometimes goes on to report follow-on errors where the seed stops
  after the first.
* Caret positions differ for unary operators, some `new` errors, shift counts
  and one unused-variable warning.
* Some 16 MiB limit errors name no line.

`astrac` has no `--ast`, `explain` or `clean`, does not guard against two
sources of the same name sharing `build\<name>.exe`, and does not check file
name length or code page.

## Not verified

* A clean machine: all runs used one toolchain installation.
* Stress beyond the generated limit programs above.
