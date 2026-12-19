# Typed IR design (Stage 4.0)

Status words used here: **Designed** (written down), **Implemented** (code
exists), **Tested** (a test executes it), **Integrated** (used by
`astra.exe`), **Deferred**. Nothing in the IR is Integrated: the AST pipeline
alone compiles programs.

## 1. The AST as it is

One 112-byte node per construct (`astra.inc`, `NA_*`), arena allocated, linked
to siblings by `NA_NEXT`. Children are `NA_A` .. `NA_E`; their meaning depends
on the kind (`N_PROGRAM` .. `N_NULL`, 33 kinds).

* Expressions: literals, `N_IDENT`, `N_BINOP`, `N_UNOP`, `N_ASSIGN` (including
  compound forms), `N_INCDEC`, `N_CALL` (including the `io.print*` builtins),
  `N_MEMBER`, `N_INDEX`, `N_ADDR`, `N_DEREF`, `N_NEW`, `N_NULL`.
* Statements: `N_BLOCK`, `N_VARDECL`, `N_EXPRSTMT`, `N_RETURN`, `N_IF`,
  `N_WHILE`, `N_FOR`, `N_BREAK`, `N_CONTINUE`, `N_DELETE`, `N_EMPTY`.
* Control flow is the tree itself. There are no blocks or edges; code
  generation makes labels as it walks, with a 256-entry stack for
  `break`/`continue`.

## 2. Semantic analysis flow

`sema_run`: tree depth check (1000) → struct collection, layout and recursion
check → pass 1 (function and global tables, `main`) → `check_fn` per function
(scopes, types, slots) → `sm_escape_all` (the `E0120` analysis, over the
annotated tree, iterating function summaries). The first errors are collected
and `codegen_run` is not called if any exist. `check` runs code generation too,
so codegen limits (`E0203` temporaries) are user-visible diagnostics.

## 3. What code generation depends on

It walks the annotated AST again and reads:

| Annotation | Meaning |
|---|---|
| `NA_TTYPE` | type id of an expression or declaration |
| `NA_SLOT` | **by node kind**: a local's frame offset; a field's byte offset; a call's block for aggregate copies and result; an assignment's snapshot block |
| `NA_FLAGS` | `FL_CONST`, `FL_GLOBAL`, `FL_BYREF` (slot holds an address), `FL_TOFLOAT` (widen an `Int`), `FL_POSTFIX` |
| `NA_E` on a call | the sema function entry |
| `NA_OP` on a call | builtin id 1..4 for `io.print*` |
| `NA_FRAME` on a function | bytes of locals |
| `NA_A` on an identifier | token pointer; `NA_B` name text |

It also calls `ty_kind`, `ty_size` and `ty_len`. Sema rewrites the tree in a few
places (negated and widened global initializers become literals).

Code generation itself decides: evaluation order, temporaries, the call
convention, string literal numbering, and **every runtime check** (bounds, null,
division by zero and by -1, shift range). Those checks appear nowhere in the
AST.

## 4. Facts held in global tables

| Table | Contents | Lifetime |
|---|---|---|
| type table (`type.asm`, 256 × 32 B) | kind, element, length, size, struct id | whole compile |
| `sm_fns` (256) | name, return type, 4 parameter types, `E0120` summaries | whole compile |
| `sm_globals` (256) | name, type, flags, node | whole compile |
| `sm_structs` (64), `sm_fields` (256) | layout, field offsets | whole compile |
| `sm_locals` (8192) | live scope entries | one function; overwritten |
| `sm_taint`, `sm_alias*` | lifetime marks per variable id | one function |
| `strtab` (4096, codegen) | string literals | code generation |

Names are pointers into the source text or token array.

## 5. What an IR must preserve

* Types as type-table ids; struct and array layout by reference to that table.
* Evaluation order: left to right for operands and arguments; in assignment
  the right side first, then the target's index, once.
* Aggregate value semantics: a copy is taken when the value is evaluated.
* Which operations trap, and how (division, shift range, bounds, null).
* Address identity: a local whose address is taken keeps its storage.
* The source position of anything that can produce a diagnostic.
* Function signatures, global constness and initial values, string literals.

## 6. What can be recomputed

Frame offsets and size, temporary numbering, call-block sizes, label numbers,
the `break`/`continue` stack (already lowered to block targets), whether a
call needs widening (made explicit as `I2F`), and unused-variable state.
`E0120` marks are **not** recomputed from the IR: the analysis stays on the AST.

## 7. Limitations of the current architecture

* No place to put a whole-function analysis other than the tree.
* One field, `NA_SLOT`, carries unrelated facts.
* Semantics such as runtime checks exist only as emitted text.
* The scope table is destroyed per function, so a later pass cannot ask what a
  local was except through its node.

## 8. The IR

### Shape

A module holds functions, globals and constants. A function holds typed local
slots and basic blocks. A block is a run of instructions ending in exactly one
terminator. An instruction has an opcode, a result type (`Void` if none) and a
run of operands. Everything is referred to by index (`IR_STORAGE_DESIGN.md`).

### Values

| Operand kind | Meaning |
|---|---|
| `CONST` | entry in the constant table |
| `VALUE` | result of an **earlier instruction in the same block** |
| `LOCAL` | local slot of the function (as a place) |
| `GLOBAL` | global (as a place) |
| `BLOCK` | block of the same function (branch target) |
| `FUNC` | function (callee) |

Parameters are the first `nparams` locals. A function's result is the operand
of `ret`.

### SSA: not now

Temporaries are defined once (an instruction's result is named by its index)
and are only visible inside their block; anything that crosses a block edge
goes through a local with `load`/`store`.

* For: no phi nodes, no dominator computation; "defined before use" is an index
  comparison; lowering from the AST is direct, and matches how code generation
  already keeps variables in memory.
* Against: data-flow optimisation across blocks must first promote locals
  (a later "mem2reg" pass), and `&&`/`||` results need a temporary local.

Full SSA can be added later without changing the storage: block parameters or
a `phi` opcode, plus a dominance check in the verifier. It is **Deferred**.

### Instructions

| Opcode | Operands | Result | Status |
|---|---|---|---|
| `ret` | value, or none for `Void` | - | Implemented, Tested |
| `br` | block | - | Implemented, Tested |
| `cbr` | `Bool`, block, block | - | Implemented, Tested |
| `add` `sub` `mul` | two `Int` or two `Float` | same | Implemented, Tested |
| `cmpeq` | two of one scalar type | `Bool` | Implemented, Tested |
| `cmplt` | two `Int` or two `Float` | `Bool` | Implemented, Tested |
| `load` | place | its type | Implemented, Tested |
| `store` | place, value | - | Implemented, Tested |
| `call` | function, arguments | return type | Implemented, Tested |
| `div` `rem` (trap on 0; -1 negates) | two `Int` / two `Float` for `div` | same | Designed |
| `shl` `shr` (trap outside 0..63) | two `Int` | `Int` | Designed |
| `and` `or` `xor` `bnot` `neg` `not` | | | Designed |
| `cmpne` `cmple` `cmpgt` `cmpge` | | `Bool` | Designed |
| `i2f` | `Int` | `Float` | Designed |
| `addr` | local or global | `Ptr[T]` | Designed |
| `field` | address, field number | field address | Designed |
| `index` (trap out of bounds) | array address, `Int` | element address | Designed |
| `nullcheck` (trap) | pointer | same pointer | Designed |
| `copy` | destination address, source address | - | Designed |
| `new` `delete` | | | Designed |
| `print` | value, stream, newline | - | Designed |

Short-circuit `&&`/`||`, `if`, `while`, `for`, `break` and `continue` lower to
`br`/`cbr` between blocks; there are no structured control instructions.
Compound assignment and `++`/`--` lower to load, operate, store on one address.

### Restrictions of the Stage 4.0 implementation

Values, parameters and returns are scalar (`Int`, `Float`, `Bool`, `Char`,
`String`, `Ptr`). Locals and globals may have any complete type but
`load`/`store` accept only scalar ones. `String` constants are **Deferred**
(the IR has no string table yet).
