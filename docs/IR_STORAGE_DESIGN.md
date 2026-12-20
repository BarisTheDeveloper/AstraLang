# IR storage (Stage 4.0)

Files: `compiler/ir.inc` (layout, limits, codes), `compiler/ir.asm` (tables and
builder), `compiler/irverify.asm` (validator). They are linked only into the IR
test (`tools/build_ir_test.sh`), **not** into `astra.exe`.

## Ownership

All tables are fixed-size arrays in `.bss`, owned by `ir.asm`. Nothing is
allocated or freed. Function name pointers are borrowed from the caller and
never dereferenced by the IR. Type ids index the compiler's type table
(`type.asm`); the IR has no types of its own. `ir_reset` sets the counts and
status to zero; every append writes all fields of its record, so old contents
cannot leak into a new module.

## Tables

| Table | Record | Entries | Bytes | Limit chosen because |
|---|---|---|---|---|
| functions | 64 | 256 | 16 KB | the compiler's function limit |
| globals | 8 | 256 | 2 KB | the compiler's global limit |
| constants | 16 | 65536 | 1 MB | above any source that fits the 128 MB arena test (about 60k statements) |
| locals | 8 | 65536 (8192 per function) | 512 KB | `MAX_VARS` per function |
| blocks | 16 | 65536 | 1 MB | about one per control statement at the arena limit |
| instructions | 32 | 262144 | 8 MB | about four per statement at the arena limit |
| operands | 8 | 524288 | 4 MB | two per instruction |
| parameters | in the function record | 4 per function | | `E0200` |
| types | (compiler's) | 256 | | `TY_MAX` |

Total about 14.6 MB of address space; pages are only committed when touched.
The instruction, block and constant limits are estimates, not measurements of
lowered programs, and must be revisited when lowering exists.

## Records (offsets in bytes, all fields 32-bit unless said)

* function: name pointer (64-bit) 0, name length 8, return type 12, parameter
  count 16, parameter types 20..35, first local 36, local count 40, first block
  44, block count 48, body state 52
* global: type 0, flags 4 (`IR_GF_CONST`)
* constant: type 0, value 8 (64-bit)
* local: type 0, flags 4
* block: first instruction 0, instruction count 4, owning function 8
* instruction: opcode 0, result type 4, first operand 8, operand count 12,
  line 16, column 20
* operand: kind 0, index 4

`LOCAL` and `BLOCK` operand indices are relative to the function; `VALUE`,
`CONST`, `GLOBAL` and `FUNC` are module-wide.

## Contiguity

A function's locals and blocks, a block's instructions and an instruction's
operands are contiguous runs, in table order. So the builder only appends:

1. `ir_func_new`, `ir_func_param` declare signatures (in any amount, so calls
   may refer forward).
2. `ir_body_begin(f)` opens bodies **in function order** and creates the
   parameter locals.
3. `ir_local_new`, `ir_block_new`, `ir_inst_new`, `ir_operand` append to the
   open body, block and instruction.
4. `ir_patch` is the one change to an existing record: it sets the target of a
   `BLOCK` operand that was emitted before its block existed.

The validator requires the runs to partition each table exactly, so overlap,
gaps and orphan records are rejected in one linear pass without recursion.

## Failure

A builder call that would exceed a limit or is out of order returns -1, changes
nothing, and records the first such code in `ir_status`. `ir_verify` returns
that code before looking at anything else. Every code has a fixed message
(`ir_error_name`). These are internal compiler errors, not `E0xxx` user
diagnostics; mapping them to user diagnostics is part of integration.

## Validator

`ir_verify()` returns 0 or an `IRE_*` code and sets `ir_err_func`,
`ir_err_block` (function-relative), `ir_err_inst` and `ir_err_opnd` (module
indices; -1 when not applicable). It reports the first problem in table order.
It checks table counts against capacity before reading any table, and every
index and run length (by subtraction, so no overflow) before using it.

Rules: each function has a body and at least one block; signature types are
scalar (or `Void` return); parameter locals match the signature; each block is
non-empty and its last instruction, only, is `ret`, `br` or `cbr`; opcodes,
operand counts, operand kinds, indices and types follow the table in
`IR_DESIGN_STAGE4.md`; a `VALUE` operand is an earlier value-producing
instruction of the same block; `store` to a constant global is rejected;
constants are well formed (`Bool` 0/1, `Char` 0..255, pointer 0).

Not checked: reachability, initialisation before load, constancy of locals,
whether a function returns on all paths (every block has a terminator, so
there is no falling off), names, and anything about pointer lifetimes.
