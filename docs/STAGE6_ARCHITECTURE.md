# Stage 6: architecture of the IR backend

## Pipeline

```
source -> lexer -> parser -> sema -> irl_lower -> ir_verify
       -> irgen_run (iropt, irframe) -> NASM text -> nasm.exe -> link.exe -> PE
```

The AST backend (`codegen.asm`) is unchanged and remains the default. `--ir`
on `build`, `run` and `check` selects the IR backend. There is no fallback: if
lowering or generation fails, the command reports why, exits 1 and leaves no
executable. Output names, the build lock, the owner record, the manifest,
`nasm.exe`, `link.exe` and the runtime object are shared with the AST backend.

`astra build --ir` prints `built build\x.exe (ir backend)`, the assembly file
starts with a comment naming the backend, and the executable contains the
string `astra-backend: ir`.

## Modules

| File | Role |
|---|---|
| `irlower.asm`, `irlexpr.asm` | AST to IR |
| `ir.asm`, `irverify.asm` | tables and validation |
| `irgen.asm` | all instruction selection, register allocation, calls, data |
| `irframe.asm` | where each local lives in the frame |
| `iropt.asm` | optional folding and dead-code removal |

## Instruction selection

One function, `gen`, translates one IR instruction from templates. Each
instruction loads its operands into fixed scratch registers, operates, and
stores the result. Constants are immediates, so the fixed-register
instructions (`idiv`, shifts by `cl`, `rep movsb`) never conflict with an
allocated value.

## Values and register allocation

An IR value is defined once and used only inside its block, so allocation is
per block with exact lifetimes and no interference graph.

1. Record the last instruction that reads each value.
2. Walk the block. At each instruction, first release the places of operands
   read there for the last time, then give the result a place: a free register
   of `rbx r12 r13 r14 r15`, else a free spill slot, else a new one.

A result is written only after all operands are read, so it may take a place
an operand just left. A value never moves, so there is no reload logic. There
is no limit on live values short of the instruction table.

The registers are callee-saved, so calls need no spilling. The choice is not
optimal: a long-lived value keeps its register even if shorter ones would
profit more.

Locals stay in memory and are never held in registers across instructions.

## Frame layout of locals

Each local gets 8-byte-aligned space. Scalars have a slot each. Structs and
arrays share space when their live ranges do not overlap, which covers sibling
blocks and call temporaries. A live range runs from the first to the last
instruction naming the local or using a pointer derived from it, extended over
any loop the local is live into. A local whose address is stored, passed to a
call or returned keeps its space for the whole function.

## Calls and prologue

See `STAGE6_ABI.md`.

## Control flow

Each IR block becomes a label `.bN` local to its function. `br` is `jmp`
(omitted when optimising and the target follows), `cbr` is `test`/`jnz`/`jmp`.
`&&` and `||` are already blocks in the IR, so evaluation order and
short-circuiting come from lowering. All returns jump to one epilogue.

## Data

| What | Where |
|---|---|
| globals with an initialiser or not | `.data`, one `astra_gN` per global, 8-byte aligned |
| String constants | `.rdata`, `{qword length, bytes, 0}` |
| Float and integer constants | immediates |

A `String` value is a pointer to such a block; 0 means empty, as in the other
backend. An aggregate value is its address.

## Runtime and errors

The same freestanding runtime (`STAGE6_RUNTIME.md`). Division by zero, shift
range, array bounds, null dereference, bad delete and exhaustion are run-time
traps that exit 101. Compile-time failures of this backend are
`error: ir backend: <reason> at line L column C`.

## Optimisation

Off by default; `--release` or `--ultra` with `--ir` turns it on. See
`iropt.asm`: folding of integer arithmetic and comparisons on constants,
removal of unused pure instructions, and no `jmp` to the following block. The
IR tables are not modified.

## The type table

The front end may still create at most 256 types (`TY_MAX`). The table now
holds 1024 (`TY_CAP`), and lowering raises the limit to that before it adds the
pointer types that addresses need. At most one such type is added per type the
front end made, so lowering can no longer run out.
