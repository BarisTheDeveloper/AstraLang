# Stage 7: final verification

Code state: `b1dbf92` (only documentation changed after it). 2026-12-21.

| Check | Command | Result |
|---|---|---|
| fresh build, full suite, unsplit | `bash tools/build_compiler.sh && bash tests/run_tests.sh` | 1837 passed, 0 failed (38 min) |
| IR sweep, release | `bash tools/run_ir_tests.sh --release` | 287 passed, 0 failed |
| IR sweep, default / `--no-opt` / `--ast` | part of the full suite | passed |
| differential, random programs | `bash tools/diff_test.sh` | seeds 1-16, 100-279, 1000-1079, 2000-2079: no mismatch |

The sweeps and the suite ran on the machine under load from other programs.

The differential generator covers integer, float and bool expressions, branches,
loops with `continue`, calls, arrays, structs, globals and pointers to locals.
It does not generate strings, `new`/`delete`, aggregate parameters or returns,
or trapping programs; those rest on the fixtures.

Stress: generated programs of 4000 statements, 250 functions and 6000 blocks
(`tools/bench.sh`), 5 MB of generated text, deep recursion and the generated
limit tests in the suite.

Test changes made for the new default are listed in the message of `c2627df`.
