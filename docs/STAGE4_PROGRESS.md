# Stage 4 progress

## Stage 4.0: typed IR foundation

Start `3af1682`. The AST pipeline is unchanged and remains the only way Astra
programs are compiled.

| Item | Designed | Implemented | Tested | Integrated |
|---|---|---|---|---|
| IR data model (`IR_DESIGN_STAGE4.md`) | yes | partly | | no |
| Fixed tables and builder (`ir.asm`) | yes | yes | yes | no |
| Validator (`irverify.asm`) | yes | yes | yes | no |
| `ret br cbr add sub mul cmpeq cmplt load store call` | yes | yes | yes | no |
| Other opcodes, `String` constants, aggregate values | yes | **Deferred** | | |
| Lowering from the AST, code generation from the IR | outline | **Deferred** | | |
| SSA, optimisation | | **Deferred** | | |

### Tests

`tests/ir/ir_test.asm`: 88 cases built by hand (valid modules, each rejection,
corrupted tables, every capacity boundary, reset). `tests/run_tests.sh` builds
it afresh and counts one result per case: 668 existing + 88 = 756 (parallel run
at `67fa623`: 756 passed, 0 failed). The 668 earlier results come from the same
fixtures as before; none was edited.

Checks done once, not part of the suite:

* 12 deliberate breaks of the validator and builder (a rule removed or a limit
  off by one) were each caught by at least one case.
* 3,000,000 randomly corrupted copies of a valid module: no crash, every result
  a defined code.

### Measurements

Intel Core i5-13400F, Windows 11.

| What | Value |
|---|---|
| Full suite before Stage 4.0 (668, unsplit) | 1131 s |
| Compiler build (`build_compiler.sh`, 3 runs) | 1.09 to 1.16 s; IR not part of it |
| IR test build / run | 0.6 s / under 1 s |
| `ir_reset` | about 2 ns |
| `ir_verify`, 10-instruction module | about 0.17 µs |
| `ir_verify`, 262144 instructions (largest) | 2.7 to 3.5 ms |
| Appending 262143 instructions with operands | 2.3 ms |
| Table storage (`.bss`, committed only when touched) | about 14.6 MB |

`astra.exe` contains no IR code, so normal builds are unaffected.

### Deferred, in suggested order (none started)

1. Lowering of a scalar-only subset from the AST, checked by `ir_verify`,
   without replacing code generation.
2. Trapping opcodes (`div`, `rem`, shifts, `index`, `nullcheck`) and a string
   table.
3. Aggregates and pointers (`addr`, `field`, `copy`, `new`, `delete`).
4. A textual IR dump for tests.
5. Code generation from the IR, compared against the existing backend.

### Known limitations

* The instruction, block and constant limits are estimates.
* The validator does not check reachability, initialisation before load,
  assignment to constant locals, or pointer lifetimes.
* IR failures are internal codes, not user diagnostics.
