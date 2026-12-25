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
| `selfhost/48_inline.ast` | which functions are inlined (Stage 10; so are the files below up to 74, see `docs/STAGE10.md`) |
| `selfhost/60_opt.ast` | block-local folding, dead values, the order of the passes |
| `selfhost/61_rebuild.ast` | writes the IR again after a pass; addresses, scalar replacement |
| `selfhost/62_flow.ast` | liveness, constants and copies across blocks, dead stores |
| `selfhost/63_cse.ast` | dominators, common subexpressions, redundant loads |
| `selfhost/64_loops.ast` | loop optimizations |
| `selfhost/65_verify.ast` | the IR verifier |
| `selfhost/66_calls.ast` | aggregates passed without a copy, live-range splitting |
| `selfhost/70_backend.ast` | IR to NASM text: functions, data, and `--no-opt` code |
| `selfhost/72_float.ast` | Float operands and results |
| `selfhost/73_emit.ast` | code of optimized builds |
| `selfhost/74_regalloc.ast` | registers and frame slots |
| `selfhost/75_units.ast` | one object per module: names, keys (`docs/STAGE12.md`) |
| `selfhost/80_driver.ast` | older command line, `toolchain.conf`, NASM and linker |
| `selfhost/82_toml.ast` | `astra.toml` |
| `selfhost/84_build.ast` | build plan, cache, linking |
| `selfhost/86_cli.ast`, `88_test.ast` | commands for projects and `--file`; `astra test` |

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
(Astra has modules since Stage 11; the sources are still one concatenated file,
and `tools/test_selfhost_modules.sh` also builds them as 20 modules.)
Missing features it works around: no modules at the time, no heap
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

The test suite (`bash tests/run_tests.sh`) now includes this compiler. Current
results, differential coverage and performance figures are in
`docs/STAGE8_1_HARDENING.md`.

## Limits

`astrac` reports the same limits as the seed at the same boundaries: 8192
functions, 1024 globals, 1024 structs and enums, 8192 fields and enum values, 1024 type names, 4096 types,
16384 string literals, 200 levels of nesting, 1000 levels of expression tree,
64 nested calls, 8192 variables in a function, 16 MiB per type, 32 MiB per
frame.

Its own table sizes (262144 tokens and IR instructions per function, 65536
blocks, constants and locals per function, the node tables) stop with `E0203`,
a location and the capacity.

## Known differences from the seed

Diagnostic output is identical on every fixture. `astrac` has no `--ast`,
`explain` or `clean`, does not guard against two sources of the same name
sharing `build\<name>.exe`, does not check file name length or code page, and
reports a path over 259 characters as "cannot read source file". The code it
generates differs from the seed's.
