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

## Stage 4.1: scalar lowering from the AST

Start `f0b4711`. `compiler/irlower.asm` turns an analysed AST into typed IR.
`astra.exe` does not contain it and still compiles from the AST.

### Status

| Item | Status |
|---|---|
| Lowering of the subset below | **Implemented**, tested with actual source |
| Synthetic (hand-built) AST tests | none |
| Code generation from the IR, use by the compiler | **Deferred** |
| Calls, control flow, other operators and types | **Deferred** |

### Contract

`irl_lower(program)` takes a tree that passed `sema_run` with no errors and
only reads it. It returns `LOW_OK` after `ir_verify` accepted the module, or a
code (`compiler/irlower.inc`) with line and column. On failure the module is
left empty with `ir_status` set, so it cannot verify. It stops at the first
problem.

### Supported source

* Top level: functions only; up to four `Int`/`Bool` parameters; return type
  `Int` or `Bool`.
* Body: a straight line of initialised `Int`/`Bool` declarations (`const`
  too), `local = expr;`, and a final `return expr;`.
* Expressions: integer and boolean literals, locals and parameters, `+ - *`
  and `<` on `Int`, `==` on two `Int` or two `Bool`.

### Mapping

| AST | IR |
|---|---|
| `N_FN` | function with one block, in program order |
| parameter, `N_VARDECL` | local, found again through `NA_VID` (parameters first) |
| `N_INTLIT`, `N_BOOLLIT` | a new constant each, no sharing |
| `N_IDENT` | `load` |
| `N_BINOP` | left operand, right operand, then `add sub mul cmpeq cmplt` |
| declaration, `N_ASSIGN` | value, then `store` |
| `N_RETURN` | `ret` |

Type ids are the compiler's own. Every instruction carries the line and column
of its node. Left is evaluated before right, as in `codegen.asm`.

### Rejected

| Code | Examples |
|---|---|
| `unsupported-item` | global, struct |
| `unsupported-type` | `Float`, `Char`, `String`, pointers, aggregates, `Void` return |
| `unsupported-statement` | `if`, `while`, `for`, nested block, `+=`, declaration without initialiser |
| `unsupported-expression` | call, `/ %`, `!= > <= >=`, unary operators, assignment used as a value, global read |
| `missing-return`, `unreachable-statement` | no final `return`; anything after it |
| `builder-limit` | more than 65536 constants |

`verify-failed` and `internal` mark a defect in the lowering; no source is
known to produce them.

### Tests

`tools/build_irlower_test.sh` links the real lexer, parser and sema with the IR
and `tests/irlower/lower_test.asm`. Each `tests/irlower/*.ast` is lowered and
the printed IR (or rejection) compared with its `.expected`. The driver also
fails if the AST bytes change, if a lowered module does not verify, or if a
rejected one does. One generated source reaches the constant limit: 36 results.

Breaking the lowering on purpose (operand order, opcode, a removed check,
positions) was caught in every case tried except one: not clearing the
variable map between functions has no visible effect, because every variable
is bound before it is read.

### Next

`if` and `while`: more than one block, using `br` and `cbr`.

Full unsplit `tests/run_tests.sh` with these changes: 792 passed, 0 failed
(756 earlier results from unchanged fixtures, 36 new), 1194 s.
