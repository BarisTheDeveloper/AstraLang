# Stage 6: instruction coverage of the IR backend

Every opcode of `ir.inc` has a native implementation in `compiler/irgen.asm`.
"Native test" means a program in `tests/run`, `tests/runtime`,
`tests/lifetime/pos` or `tests/irrun` that is built with `--ir`, executed, and
compared with the expected output and exit code, in debug and in release mode.
"Validation" means a case in `tests/ir` (malformed-IR rejection) or
`tests/irlower`. Scratch registers: `rax rcx rdx` unless noted; values are in
`rbx r12-r15` or a frame slot.

Status: **runtime-tested** for every row unless stated.

| Opcode | Operands | Result | Native implementation | Memory | Runtime | Native tests (examples) |
|---|---|---|---|---|---|---|
| `ret` | [value] | - | value in `rax` / `xmm0`; aggregate copied to the result address (`rsi rdi rcx`); jump to epilogue | copy | - | all; `calls_abi` |
| `br` | block | - | `jmp` (none to the next block when optimising) | - | - | `flow` |
| `cbr` | Bool, block, block | - | `test`/`jnz`/`jmp`; a folded constant becomes `jmp` | - | - | `flow`, `opt` |
| `add sub mul` | Int or Float | same | `add sub imul`; `addsd subsd mulsd` | - | - | `int_edges`, `float_edges` |
| `div` `mod` | Int or Float (`div`) | same | zero test, `-1` test (negate), `cqo`/`idiv` (`rdx`); `divsd` | - | `astra_div_zero` | `int_edges`, `trap_div` |
| `and or xor` | Int | Int | `and or xor` | - | - | `int_edges` |
| `shl shr` | Int, Int | Int | `cmp rcx,63`, `shl`/`sar` by `cl` | - | `astra_shift_range` | `int_edges`, `trap_shift` |
| `cmpeq` | any scalar | Bool | `cmp`+`sete`; Float `comisd`+`sete`+`setnp`; String `astra_str_eq` | - | `astra_str_eq` | `float_edges`, `strings` |
| `cmplt` `cmple` | Int or Float | Bool | `setl` `setle`; Float `comisd` swapped + `seta` `setae` (NaN false) | - | - | `int_edges`, `float_edges` |
| `neg` | Float | Float | `btc rax, 63` | - | - | `float_edges` |
| `itof` | Int | Float | `cvtsi2sd` | - | - | `float_edges` |
| `load` | local or global | scalar | `mov rax,[rbp-N]` / `[rel astra_gN]` | read | - | all |
| `store` | place, value | - | `mov [place], rax` | write | - | all |
| `addr` | local or global | `Ptr[T]` | `lea` | - | - | `pointers` |
| `field` | ptr, offset | `Ptr[F]` | `add rax, offset` | - | - | `data_types`, `pointers` |
| `index` | ptr to array, Int | `Ptr[E]` | unsigned `cmp` with the length, `imul` by element size, `add` | - | `astra_bounds_fail` | `data_types`, `trap_bounds` |
| `nonnull` | ptr | ptr | `test`/`jnz` | - | `astra_null_deref` | `pointers`, `trap_null` |
| `ldind` | ptr | scalar | `mov rax,[rax]` | read | - | `pointers` |
| `stind` | ptr, value | - | `mov [rax], rcx` | write | - | `pointers` |
| `copy` | dst, src | - | `rep movsb` (`rsi rdi rcx`) | read, write | - | `data_types`, `calls_abi` |
| `zero` | ptr | - | `rep stosb` (`rdi rcx rax`) | write | - | `flow`, `data_types` |
| `new` | - | `Ptr[T]` | `call astra_halloc` | heap | `astra_halloc` | `pointers` |
| `delete` | ptr | - | `call astra_hfree` | heap | `astra_hfree` | `pointers`, `trap_delete` |
| `call` | func, [result local], args | value or - | Windows x64, see `STAGE6_ABI.md` | stack | - | `calls_abi` |
| `print` | mode, [value] | - | per type `astra_print_*`; modes 3 and 4 switch to stderr and back | - | print routines | `data_types`, `strings` |

## Types

| IR type | Native representation |
|---|---|
| `Int` | 64-bit, two's complement, wraps |
| `Bool` | 0 or 1 in a qword |
| `Char` | a byte value in a qword |
| `Float` | IEEE double; held as its bits in a general register, `xmm0`/`xmm1` only inside an instruction |
| `String` | pointer to `{qword length, bytes}`, or 0 for empty |
| `Ptr[T]` | 64-bit address; 0 is null |
| struct, array | inline bytes; an expression is its address |

## Not covered

Nothing in the IR is unsupported. Limits that stop a frontend-valid program
are listed in `STAGE6_PROGRESS.md`.
