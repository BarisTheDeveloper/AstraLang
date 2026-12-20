# Stage 6: runtime used by the IR backend

The IR backend links the same freestanding runtime object as the AST backend
(`runtime/runtime.asm`, entry `astra_entry`). Stage 6 did not change it.
Only `kernel32` is imported (`GetStdHandle`, `WriteFile`, `ExitProcess`,
`GetProcessHeap`, `HeapAlloc`, `HeapFree`, `AddVectoredExceptionHandler`,
`SetThreadStackGuarantee`); there is no CRT.

The runtime follows the Windows x64 convention (arguments in `rcx rdx r8 r9`,
`xmm0`, 32 bytes of shadow space) and preserves `rbx rsi rdi r12`-`r15`, which
is what lets generated code keep values in them across calls.

| Routine | Used for | IR instructions |
|---|---|---|
| `astra_print_int` `_bool` `_char` `_float` `_str` `_nl` | output | `print` |
| `astra_set_target` | stdout (1) or stderr (2) | `print` modes 3 and 4 |
| `astra_str_eq` | byte comparison; an empty string is a null pointer | `cmpeq` on `String` |
| `astra_halloc` | zeroed block; exits 101 when out of memory (1 GiB live cap) | `new` |
| `astra_hfree` | frees; null is ignored; double or invalid delete exits 101 | `delete` |
| `astra_div_zero` | "division by zero", exit 101 | `div`, `mod` |
| `astra_shift_range` | "shift count out of range", exit 101 | `shl`, `shr` |
| `astra_bounds_fail` | "index out of bounds", exit 101 | `index` |
| `astra_null_deref` | "null pointer dereference", exit 101 | `nonnull` |
| `astra_chkstk` | probes a big frame page by page | prologue of frames of 4 KiB or more |

A stack overflow is reported by the runtime's exception handler
("astra: stack overflow", exit 101).

**Allocation failure.** `astra_halloc` never returns null: when the heap
refuses or the live total would pass 1 GiB it prints "astra: out of memory"
and exits 101. The IR backend adds no check of its own, and none is needed.

**Ownership.** A `String` is a pointer to constant data or null; nothing is
copied, counted or freed. `new` and `delete` are the only dynamic memory.
