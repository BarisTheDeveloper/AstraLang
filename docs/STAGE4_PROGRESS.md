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

## Stage 4.2: control flow

Start `41cda9e`. `irlower.asm` now builds more than one block. `astra.exe`
still does not contain any of this.

### Variable map

Variable ids (`NA_VID`) are per function (`check_fn` restarts them at 0) and
the map is indexed by them. `lower_fn` clears the whole map first, so no entry
of an earlier or failed function is visible. The Stage 4.1 remark was that
*removing* the clear changes nothing, because every variable is bound before it
is read. No defect; same-process tests below cover it.

### Status

| Item | Status |
|---|---|
| `if`, `if`/`else`, `while`, `break`, `continue`, nested | **Implemented**, tested with actual source |
| "outside a loop" check in the lowering | **Implemented**, tested with altered ASTs only |
| `for`, `&& \|\| !`, standalone blocks, code generation from the IR | **Deferred** |

### Blocks

The builder appends to the newest block only, so blocks are numbered in the
order they are filled and forward targets are patched afterwards with
`ir_patch` (new; it changes only a `BLOCK` operand).

| Source | Blocks, in order |
|---|---|
| `if` | current: `cbr then, merge`; then; merge |
| `if`/`else` | current: `cbr then, else`; then; else; merge |
| `while` | current: `br cond`; cond: `cbr body, exit`; body: `br cond`; exit |

`NA_A` is the condition, `NA_B` the body and `NA_C` the `else`. A condition
must be `Bool` and built from the expressions above.

### Terminators

`return`, `break`, `continue` and the branches close the newest block. A closed
block gets no further instruction: a following statement is
`unreachable-statement`. A branch that ended gets no `br` to the merge; when
both ended, there is no merge block. An open block at the end of a function is
`missing-return`. A `while` always has its exit block, even `while (true)`, so
a function must still end in `return` after it.

### Loop context

`loop_cond`, `loop_breaks` and `loop_depth`; each `while` frame keeps its
parent's values. `continue` branches to the condition block. `break` targets
are not yet known, so they form a chain through their own placeholder operands
and are patched when the exit block is created. `lower_fn` resets all three.
Outside a loop the result is `outside-loop`; sema already rejects such source
(`E0110`), so this is a second line of defence.

### Tests

72 results in the `irlower` section (36 before). The driver now takes several
files, lowers every program twice and requires identical tables, and has a
synthetic mode (`--as-if` turns the last top-level `while` of the first
function into an `if`). `.cmd` files give the arguments for same-process
sequences and synthetic cases.

Two Stage 4.1 fixtures asserted that `if` and `while` are rejected. Their
programs are now the positive cases `if_simple` and `while_empty`, and
`bad_stmt_for` keeps the statement rejection covered.

Ten deliberate breakages, each in a scratch copy, are all caught: swapped
targets (`if`, `while`), no back edge, `continue` to exit, `break` to
condition, instructions after a terminator, merge block always made, and three
forms of stale loop context. The last two of those needed new synthetic cases.

### Cost (i5-13400F, one `irl_lower`, mean of 200)

| Program | Blocks / instructions | Time |
|---|---|---|
| nested arithmetic | 1 / 14 | 1.6 µs |
| nested `if` | 6 / 17 | 1.8 µs |
| nested `while` | 7 / 25 | 3.1 µs |
| 32767 `if`s (the block limit) | 65535 / 131071 | 15 ms |

One `if` more is `builder-limit`.

### Limitations

No check of reachability beyond the statement rule (the exit of `while (true)`
without `break` is a block nothing branches to at run time). Nothing executes
the IR, so tests check its shape, not computed results.

Full unsplit `tests/run_tests.sh` with these changes: 828 passed, 0 failed,
1740 s.

## Stage 4.3: function calls

Start `896c586`. Calls between functions of one module; `astra.exe` is
unchanged and no IR is executed.

### Supported

* `Int`/`Bool` arguments (up to four) and results.
* Calls to earlier, later and the same function, so direct and mutual
  recursion; calls nested in arguments and expressions.
* A call as a statement; its result is unused.

### How

`irl_lower` first declares every function with its signature, in program order,
then lowers the bodies. A call finds its function by name among the program's
functions, lowers the arguments left to right (each once), and emits
`call` with a `FUNC` operand followed by the arguments. Parameter `n` is local
`n` and takes argument `n`.

### Checks

Unknown names, wrong counts and wrong types are rejected by sema (`E0103`,
`E0109`, `E0101`) before lowering. `ir_verify` already checked the target,
argument count and types and the result type of every `call`; the validator was
not changed. A call of a non-`Int`/`Bool` or `Void` function is
`unsupported-type`; a builtin such as `io.println` is rejected.

### Tests

86 results in the `irlower` section (72 before), all from real source except
the four `--as-if` cases of Stage 4.2. The Stage 4.1 fixture that asserted
calls are rejected is now the positive case `call_one`.

### Limitations

No `Void` functions or calls, no builtins, no other argument or result types.
Recursion is only represented; nothing runs the IR.

Full unsplit `tests/run_tests.sh` with these changes: 842 passed, 0 failed,
1865 s.

## Stage 4.4: Void functions and calls

Start `77b13fa`. No change to the IR tables or the validator: `ret` already
allowed no operand in a `Void` function, and a `call` could already have type
`Void`.

* **Functions:** the return type may be `Void`.
* **Return:** `return;` is a `ret` with no operand, only in a `Void` function;
  `return e;` only in an `Int` or `Bool` one.
* **Falling off the end** of a `Void` function returns, as in the language
  today, so an open last block gets a `ret` (positioned at the function). No
  `ret` or merge block is added when every path already returned.
* **Calls:** a `Void` call emits `call:Void` and is allowed only as a
  statement. In a value position it is `unsupported-type`; sema already rejects
  those sources (`E0101`, `E0108`).

Two earlier fixtures asserted that `Void` is rejected (`bad_void`,
`bad_call_void`); they are now the positive cases `void_return` and
`void_call_forward`. The `irlower` section has 100 results (86 before).

Limitations: no builtin calls such as `io.println`, so a `Void` function has
no effect to observe; nothing runs the IR.

All checks of `tests/run_tests.sh`, run as parallel parts (not the unsplit
script): 856 passed, 0 failed, 840 s.

## Stage 4.5: remaining comparison operators

Start `343335a`. No new opcodes and no validator change: for `Int` and `Bool`
the four operators follow exactly from `cmpeq` and `cmplt`.

| Source | IR | Operands |
|---|---|---|
| `a != b` | `t = cmpeq a, b` ; `cmpeq t, false` | `Int` or `Bool`, both the same |
| `a > b` | `cmplt b, a` | `Int` |
| `a >= b` | `t = cmplt a, b` ; `cmpeq t, false` | `Int` |
| `a <= b` | `t = cmplt b, a` ; `cmpeq t, false` | `Int` |

Operands are still evaluated left to right; only the order in which the
comparison names them is swapped. `cmplt` is signed. The result is `Bool`.
A later backend may want to fold the pair into one machine comparison.

No design document named separate opcodes for these operators.

`bad_expr_ne` became the positive case `cmp_ne_int`; `===` (`bad_cmp_seq`) is
the rejected operator now. Not lowered: `=== !==`, comparisons of `Float`,
`Char`, `String` or pointers, `&& || !`, `/ %`, bit operators and unary minus.
The `irlower` section has 114 results (100 before).

All checks of `tests/run_tests.sh`, run as parallel parts (not the unsplit
script): 870 passed, 0 failed, 403 s. A rebuilt `astra.exe` differs from the
one before this stage only in its link timestamp.

## Stage 4.6: logical operators

Start `e5135ad`. No new opcodes and no validator change.

`!a` is `cmpeq a, false`. `&&` and `||` are control flow, never an eager
operation. Each uses a temporary `Bool` local `t`, because a value cannot
cross blocks:

```
here:   a ; store t, a ; cbr a, ...      && : true -> rhs,   false -> merge
                                         || : true -> merge, false -> rhs
rhs:    b ; store t, b ; br merge
merge:  load t
```

So `b` is emitted only in blocks reached from the edge that needs it, and on
the other edge `t` already holds the answer (`false` for `&&`, `true` for
`||`).

The split also affects values computed *before* it: the left operand of an
enclosing operator, and earlier call arguments. They are stored in temporary
locals and reloaded after the merge, so evaluation order does not change.
Constants need no temporary. The temporaries appear in the function's local
list and count against the local limits.

Tests: `logic_*` dumps pin the block structure (the `*_calls` cases show the
right operand only in the `rhs` block); `logic_held_value` and
`logic_held_args` cover the saved values. `bad_cond_and` and `bad_cond_not`
are now the positive cases `logic_cond_and` and `logic_cond_not`. The
`irlower` section has 133 results (114 before).

Limitations: a later backend has to remove the extra loads and stores;
`=== !==`, `/ %`, bit operators, unary minus, `for` and builtins are still not
lowered.

All checks of `tests/run_tests.sh`, run as parallel parts (not the unsplit
script): 889 passed, 0 failed, 270 s. A rebuilt `astra.exe` differs from the
one before this stage only in its link timestamp.

## Stage 4.7: unary minus

Start `fcffe63`. No new opcodes and no validator change.

`-a`, for an `Int`, is `sub Int:0, a`. The operand is lowered once; the zero
is a constant, so it needs no temporary local even when the operand splits
blocks. Nothing is folded: `-5` is also a `sub`.

Arithmetic wraps, as in the language (`docs/LANGUAGE_SPEC.md`): negating the
minimum `Int` gives itself. `-9223372036854775808` stays what the parser makes
it, a unary minus on the literal whose bits are the minimum, so it lowers to
`sub Int:0, <min>`. The test dumper prints constants unsigned, so the minimum
appears there as `Int:9223372036854775808`.

Tests: `neg_*` and `seq_neg` (identifier, literals including `-0`, `-1`, the
maximum and the minimum, nesting, arithmetic, comparisons, arguments, logical
operands) and `bad_neg_*` (`Bool`, `Float`, `!true` negated, `~`).
`bad_expr_unary` is now the positive case `neg_local`. The `irlower` section
has 144 results (133 before). The wrapped values themselves are not executed,
since nothing runs the IR.

Not lowered: `Float` negation, `/ %`, bit operators including `~`, `=== !==`,
`for`, builtins and other types.

All checks of `tests/run_tests.sh`, run as parallel parts (not the unsplit
script): 900 passed, 0 failed, 827 s. A rebuilt `astra.exe` differs from the
one before this stage only in its link timestamp.
