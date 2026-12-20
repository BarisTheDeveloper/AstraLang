# Stage 6: calling convention of the IR backend

The IR backend (`--ir`) uses the Windows x64 convention for calls between
generated functions. The AST backend keeps its own internal convention
(`docs/FUNCTION_ABI.md`). The two are never mixed: one executable is built by
one backend, and both call the runtime through Windows x64.

## Argument positions

Position, not type, chooses the register.

| Position | Integer class (`Int Bool Char String Ptr`) | `Float` |
|---|---|---|
| 0 | `rcx` | `xmm0` |
| 1 | `rdx` | `xmm1` |
| 2 | `r8` | `xmm2` |
| 3 | `r9` | `xmm3` |
| 4 | `[rsp+32]` at the call | `[rsp+32]` |

A struct or array argument is the address of a copy the caller made when it
evaluated the argument. The callee copies it again into its own local.

A struct or array result is written to memory whose address the caller passes
in position 0, which shifts the parameters by one. The callee returns that
address in `rax`. With four parameters the last one goes on the stack: that is
the only case with a stack argument, since a function has at most four.

`Float` results are in `xmm0`, everything else in `rax`.

**One difference from the Microsoft convention:** it would pass a struct of
1, 2, 4 or 8 bytes in a register. Astra passes every aggregate by address. This
matters only for calling foreign code, which the language cannot do.

## Stack

At every `call`, `rsp` is 16-byte aligned and 32 bytes of shadow space (48
reserved) are free below any stack argument. The callee stores its register
arguments in that shadow space before moving them into locals.

A frame of 4096 bytes or more is probed page by page with `astra_chkstk`
before `rsp` moves.

```
[rbp+48]           position 4
[rbp+16 .. +47]    register homes (shadow space)
[rbp+8]            return address
[rbp]              caller's rbp
[rbp-8 .. -40]     saved rbx r12 r13 r14 r15 (only those the function uses)
[rbp-48, -56]      saved rsi, rdi
[rbp-64]           address for an aggregate result
below              locals, then spill slots, then 48 bytes for calls
```

## Registers

| Registers | Use |
|---|---|
| `rbx r12 r13 r14 r15` | values; saved by the function that uses them |
| `rsi rdi` | byte copies and fills; always saved and restored |
| `rax rcx rdx r8 r9 r10 r11 xmm0 xmm1` | scratch within one IR instruction, and arguments |
| `rbp rsp` | frame |

Because every value that survives a call is in a callee-saved register or the
frame, nothing is saved around call sites.

`xmm6`-`xmm15` are never used. The direction flag is clear (set once at entry,
never changed).

## Entry

`astra_main` reserves 40 bytes and calls `astra_fn_main`; its `rax` is the exit
code. A `return;` or falling off the end of a `Void` function sets it to 0.

## Tests

`tests/irrun/calls_abi.ast`: four integer arguments, mixed integer and `Float`
positions, four `Float`s, nested calls as arguments, aggregate results with a
stack argument (integer and `Float`), aggregate parameters changed by the callee, mutual
and deep recursion.
