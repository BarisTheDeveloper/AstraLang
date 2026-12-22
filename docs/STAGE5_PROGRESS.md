# Stage 5: complete AST-to-IR lowering

Every construct the front end (parser + sema) accepts now lowers into IR that
`ir_verify` accepts, except where a fixed table limit is reached (see
Limitations). The IR is still **not** part of `astra.exe`, is not executed and
generates no code. `docs/STAGE4_PROGRESS.md` is the history before this stage.

**How correctness was established.** Each lowering test compares the dumped IR
with an expected file, and the dumps were read against what `codegen.asm` does.
The validator checks types, references and block structure. Nothing runs the
IR, so no runtime behaviour of it is tested.

## Modules

| File | Role |
|---|---|
| `compiler/ir.inc`, `ir.asm` | records, limits, opcodes, builder |
| `compiler/irverify.asm` | validator |
| `compiler/irlower.asm` | program, globals, functions, statements, blocks |
| `compiler/irlexpr.asm` | expressions and addresses (new) |

## Coverage matrix

All rows are "implemented and tested by IR dump" unless noted. Fixtures are in
`tests/irlower/`.

### Expressions

| Source | AST | IR | Fixtures |
|---|---|---|---|
| Int, Bool, Char, Float, String literals | `INTLIT` `BOOLLIT` `CHARLIT` `FLOATLIT` `STRLIT` | constants | `char_string`, `float_ops` |
| `null` | `NULL` | zero constant of the wanted `Ptr` type | `pointers` |
| locals, parameters, globals | `IDENT` | `load`; `addr` for a struct or array | `globals`, `structs` |
| `+ - * /` | `BINOP` | `add sub mul div`, Int or Float | `add`, `float_ops` |
| `% & \| ^ << >>` | `BINOP` | `mod and or xor shl shr` (Int) | `bit_ops` |
| `== != === !==` | `BINOP` | `cmpeq`, negated by `cmpeq false` | `cmp_flow`, `char_string` |
| `< > <= >=` Int | `BINOP` | `cmplt` with swap and negation | `cmp_flow` |
| `< > <= >=` Float | `BINOP` | `cmplt`, `cmple` with swap (no negation: NaN) | `float_ops` |
| mixed Int/Float | `BINOP` | `itof` on the Int side | `float_ops` |
| `&& \|\|` | `BINOP` | blocks and a temporary local | `logic_*`, `hold_across_logic` |
| `!` `~` `-` | `UNOP` | `cmpeq false`, `xor -1`, `sub 0,a` (Int), `neg` (Float) | `bit_ops`, `neg_arith`, `float_ops` |
| `a = b` | `ASSIGN` | `store` / `stind`; `copy` for aggregates | `assign_values`, `snapshot` |
| `a op= b` | `ASSIGN` | right side, then target address once | `bit_ops`, `arrays` |
| `++ --` | `INCDEC` | load, add/sub 1, store; postfix steps back | `bit_ops`, `pointers` |
| user calls | `CALL` | `call`, forward and mutual recursion | `recursion`, `structs` |
| `io.print println eprint eprintln` | `CALL` | `print` | `char_string`, `globals` |
| `s.f` | `MEMBER` | `field` + `ldind` | `structs` |
| `a[i]` | `INDEX` | `index` (bounds trap) + `ldind` | `arrays` |
| `&lv` | `ADDR` | the address | `pointers` |
| `*p` | `DEREF` | `nonnull` + `ldind` / `stind` | `pointers` |
| `new T` | `NEW` | `new` | `pointers` |
| conversions | (implicit only) | Int to Float: `itof` | `float_ops` |

### Statements

| Source | IR | Fixtures |
|---|---|---|
| declaration, with or without initialiser | `store`, or `zero` for aggregates | `assign_values`, `structs` |
| expression statement | the expression, value unused | `par_expr_assign` |
| `return`, `return e` | `ret`; an aggregate returns an address | `structs`, `void_*` |
| `if` / `else` | `cbr`, merge block only if reachable | `if_*` |
| `while`, `for` (every part optional), `break`, `continue` | blocks; `continue` in `for` goes to the step | `while_*`, `for_forms` |
| nested blocks | inline | `par_stmt_block` |
| `delete p` | `delete`; `delete null` emits nothing | `pointers` |
| code after `return` / `break` / `continue` | lowered into its own block | `par_unreachable`, `par_after_*` |
| end of a function without `return` | returns zero, as the backend does | `par_noreturn*` |

### Declarations and types

| Source | IR |
|---|---|
| `Int Float Bool String Char Void`, `Ptr[T]`, structs, arrays | the compiler's own type ids |
| globals, `const`, literal initialisers | global table with constant initialiser |
| struct declarations | types only; no IR |
| functions, up to 4 parameters of any type | signature and body |
| `#use` | parsed by the front end, nothing to lower |
| `priv` / `pub` / `prot` | no effect on the IR; recorded in the AST (`GLOBALS_AND_VISIBILITY.md`) |

### Not accepted by the front end, so not lowered

Non-`Bool` conditions; `&&`, `||`, `!` on non-`Bool`; arithmetic or ordering on
`Bool`, `Char`, `String` or pointers; `%` on Float; comparing structs; printing
a pointer, struct or `Void`; assigning a whole array from anything but a call;
`return f();` in a `Void` function when `f` is `Void`; `null == null`.

## Instruction reference (added in Stage 5)

`ret br cbr add sub mul cmpeq cmplt load store call` are from Stage 4; `add sub
mul cmplt` now also take Float, and `cmpeq` any scalar (String compares bytes).

| Opcode | Operands | Result | Rule and meaning |
|---|---|---|---|
| `div` | a, b | type of a | Int or Float, same type. Int traps on zero; `MIN / -1 = MIN` |
| `mod and or xor` | a, b | Int | Int only. `mod` traps on zero; `x % -1 = 0` |
| `shl shr` | a, b | Int | Int only. Count outside 0..63 traps; `shr` is arithmetic |
| `cmple` | a, b | Bool | Int or Float; false when unordered |
| `neg` | a | Float | flips the sign |
| `itof` | a | Float | a is Int |
| `addr` | local or global | `Ptr[T]` | T is the place's type |
| `field` | ptr, Int constant | `Ptr[F]` | pointee a struct; offset + size of F within it |
| `index` | ptr, Int | `Ptr[E]` | pointee an array of E; traps out of bounds |
| `nonnull` | ptr | same type | traps on null |
| `ldind` | ptr | pointee | scalar pointee |
| `stind` | ptr, value | Void | value has the pointee type |
| `copy` | dst, src | Void | pointers to one struct or array type |
| `zero` | ptr | Void | pointer to a struct or array |
| `new` | | `Ptr[T]` | zeroed heap block |
| `delete` | ptr | Void | frees |
| `print` | mode 1..4, [value] | Void | print, println, eprint, eprintln |

Calls: an aggregate argument is a local of the parameter's type that the callee
copies; a call returning an aggregate has type `Void` and takes the receiving
local as its second operand. `ret` in such a function takes a `Ptr` to it.
Parameter and return types may be structs or arrays.

## Validator coverage

`tests/ir` has 142 cases. Each new opcode has an accepted use in
`every_new_operation` (or the aggregate-call and string cases) and rejection
cases for wrong operand types, result types, operand kinds and indices; string
constants and global initialisers are checked too. The validator does not know
struct field tables: for `field` it checks only that the field lies inside the
struct.

## Semantics carried over from the backend

* Left operand before right; arguments left to right.
* `a = b` evaluates `b`, then the address of `a`. `a op= b` evaluates `b`, then
  the address of `a` once.
* An aggregate argument is copied when it is evaluated, so a later argument
  cannot change it.
* An aggregate assignment copies the source aside first when sema asks
  (`NA_SLOT`), because evaluating the destination could change it.

## Limitations

* **Type table (256 entries).** Addresses need pointer types the source never
  wrote, so a program with very many distinct array or struct types that the
  compiler accepts can stop here with `builder-limit`
  (`bad_type_table`).
* **Locals per function (8192).** Temporaries of the lowering count against it.
* **Other tables** (constants 65536, blocks 65536, instructions 262144,
  operands 524288): a controlled `builder-limit`. Constants are not shared, so
  each literal use takes an entry.
* Values are local to one block; a value needed after a split goes through a
  temporary local. There is no SSA and no optimisation, and temporaries are
  not reused.
* Trap messages are not represented: trapping is part of the opcode's meaning.
* Nesting depth is bounded by the front end (`E0203` below 200 levels).

## Observed, not changed

The parser gives an expression statement the line and column of the token
*after* it. Stage 4 recorded that position on assignment stores; they now carry
the assignment's own, so some expected lines changed.

## Test results

Whole suite, one unsplit run of `bash tests/run_tests.sh` after a fresh compiler
build: **971 passed, 0 failed** (32 minutes). The baseline before this stage was
900. `astra.exe` is built from the same sources as before this stage.
