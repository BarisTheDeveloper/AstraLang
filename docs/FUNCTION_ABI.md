# Function ABI (Stage 3.4, frame and registers updated in Stage 3.5)

Implemented in Stage 3.4 and covered by the `abi_*` tests. The convention is
internal to Astra: it resembles Microsoft x64 but is not compatible with it.

## Parameters

At most **16** parameters (`E0200`). The first four of a class arrive in
registers, the others on the stack.

| Type | Class | Passed as |
|---|---|---|
| `Int`, `Bool`, `Char`, `String`, `Ptr[T]` | integer | value |
| `Float` | float | value |
| struct, array | integer | address of the caller's private copy |

Integer arguments use `rcx, rdx, r8, r9`; float arguments use `xmm0..xmm3`.
Each class is counted separately, **not** by position as in Win64:
`f(Float a, Int b)` passes `a` in `xmm0` and `b` in `rcx`.

Parameter `i`, counted from 0 over all of them, that found no register left is
at `[rsp+8*i]` of the caller, which is above the shadow space, and at
`[rbp+16+8*i]` of the function called. The caller's frame has room for the
longest list it passes; nothing is pushed.

(The other two backends count by position, as Win64 does: parameters 0 to 3 are in
registers, `i` from 4 on is in the same place as here. The hidden result address
takes the first position in the IR backend of the seed, and `r10` in the
self-hosted compiler.)

Arguments are evaluated left to right. Each is saved (a scalar in a temporary,
an aggregate as a full copy) before the next is evaluated, so in
`f(x, change_x())` the callee sees the old `x`. Registers are loaded only after
all arguments are evaluated. `Int` arguments to `Float` parameters are widened.

## Returns

| Return type | Where |
|---|---|
| integer class, including `Ptr[T]` | `rax` |
| `Float` | `xmm0` |
| struct, array | memory whose address the caller passes in `r10` |

`r10` is not an argument register, so the parameters are not shifted.

The destination is always a fresh temporary in the caller, never the variable
being assigned. So `a = f(a)`, `*p = f(*p)` and `g = f(g)` (with `f` reading
the global `g`) are safe. The caller copies the temporary to its target after
the call returns. There is no copy elision.

An assignment of a struct or array evaluates the source first. If evaluating the
target could change the source (it contains a call, an assignment or `++`), the
source bytes are first copied into a frame local, so `arr[bump(&s)] = s;`
stores the old `s`. That local lives until the end of the statement.

A function that falls off its end (warning `W0002`) returns zero: `0`, `false`, `null`, Float
`0.0`, or a zero-filled aggregate. An empty `String` is the zero value.

## Aggregates

Structs and arrays are values. An array is stored inline, elements in order,
row by row, with no length or header; the length is part of the type.

Inside generated code, the value of an aggregate expression is its **address**
in `rax`. A copy is an explicit byte copy of the type's size (`rep movsb`),
never a pointer alias.

Arrays and structs may be initialised and assigned from any value of their
type: a variable, field, element, `*p`, a call result, a list of values or
another assignment (`a = b = c`; its value is its target).

A field or element of a returned value can be read (`make().x`, `make()[0]`)
but not assigned, incremented or addressed with `&`.

## Call sequence

Each call that has aggregate arguments or an aggregate result owns one block of
locals, reserved at compile time:

```
[result temporary][argument copy 1][argument copy 2]...     each 8-aligned
```

1. For each argument, in order: evaluate it. For an aggregate, copy it from
   `rax` into its place in the block, and use the copy's address as the value.
   Store the value in the argument's temporary.
2. Load the argument registers from the temporaries.
3. For an aggregate result, `lea r10, [result temporary]`.
4. `call`.
5. For an aggregate result, `lea rax, [result temporary]`.

The callee:
1. Saves `r10` in its frame before doing anything else.
2. Stores each incoming register in the parameter's slot. An aggregate
   parameter's slot holds 8 bytes: the address of the copy.
3. `return e;` copies `e` to the saved destination and jumps to the epilogue.

## Frame

Frames are **variable-size**, one size per function, fixed at compile time.
`rsp` is 16-byte aligned at every call and frame objects are 8-byte aligned.
Let `L` be the bytes of locals, rounded up to 16 (includes the 8-byte `r10`
save); `T` the number of temporaries the body used.

| Range | Use |
|---|---|
| `rbp-8` | saved `r10` (reserved in every frame; written only by a function that returns a struct or array) |
| `rbp-8` .. `rbp-L` | parameter slots, locals, call blocks, snapshots |
| `rbp-L-8*(i+1)` | temporary `i`, 8 bytes each |
| `rsp` .. `rsp+A-1` | shadow space and the arguments passed on the stack; `A` = 8 * the longest argument list, at least 32; `rsp` = `rbp - align16(L + 8*T + A)` |

The prologue is

```
push rbp
mov  rbp, rsp
mov  eax, astra_frame_<id>      ; frame size, defined after the body with equ
call astra_chkstk
sub  rsp, astra_frame_<id>
```

`astra_chkstk` (runtime) touches every 4 KiB page below `rsp` in order, so the
stack guard page is hit one page at a time even for a frame of many MiB. It
clobbers only `rax`, `r11` and the flags and leaves `rsp` unchanged.

Limits (all verified by `tests/diagnostics/frame_*`, `limit_*`, `tests/run/hard_*`):

| Limit | Value | Result |
|---|---|---|
| locals of one function (`FRAME_LOCAL_MAX`) | `0x2000008` = 32 MiB + the `r10` save | `E0201` |
| variables declared in one function (`MAX_VARS`) | 8192 | `E0201` |
| temporaries per function (`TEMP_MAX`) | 444 | spanned `E0203` "expression needs more than 444 temporary values at once", from `check` and `build`; a left-deep operator chain holds O(1) temporaries |
| stack reserve | 64 MiB (`/STACK:67108864`) | `astra: stack overflow`, exit 101 |

**Slot reuse.** Locals of a block are released when the block ends, so sibling
blocks share frame space and the frame is sized by the deepest path, not the
sum. A declaration keeps its variable; the call blocks and snapshots of any
other statement are released when that statement ends. Exception: a block in
which the address of a local is taken (or that nests one) keeps its slots, so
a stale pointer to such a local never aliases another variable. Such arrays in
sibling blocks add up against the 32 MiB limit. Escape marks are keyed by a
per-function variable id, not by frame offset, so reuse cannot confuse them.

**Stack overflow.** Running out of the 64 MiB stack raises
`EXCEPTION_STACK_OVERFLOW`. The runtime installs a vectored handler (after
`SetThreadStackGuarantee` reserves 32 KiB) that writes `astra: stack overflow`
to stderr and exits with code 101. Other exceptions are passed on unchanged.
Tests: `tests/runtime/stack_overflow_{recursion,nested_frames,huge_frames}`.
Probe: a one-parameter recursive function completed 100000 calls deep and
overflowed at 1000000.

## Registers

Verified by reading `codegen.asm` (the text it emits) and `runtime.asm`.

* **Generated code** keeps no live value in a register across a call. It
  writes `rax`, `rcx`, `rdx`, `r8`, `r9`, `r10`, `r11` (only inside
  `astra_chkstk`), `rsi`, `rdi`, `xmm0`..`xmm3` and the flags. It never uses
  `rbx` or `r12`..`r15`. `rbp` is the frame pointer and `rsp` is restored by
  `leave`; those two are the only registers an Astra function preserves.
* `rsi` and `rdi` are **not preserved** by generated code (aggregate copies
  use `rep movsb` / `rep stosb` with `rsi`/`rdi`/`rcx`). Between Astra
  functions this is harmless because nothing keeps a value in them across a
  call, but it breaks the Win64 rule that they are callee-saved, so a generated
  function must never be called as a Win64 callback. Documented defect.
* **Runtime helpers** are called with the Win64 convention (arguments in
  `rcx rdx r8 r9`, 32 bytes of shadow space, `rsp` 16-byte aligned). The
  helpers that use `rbx`, `rsi` or `rdi` save and restore them
  (`astra_print_int`, `astra_print_float`, `astra_str_eq`, the table rebuild in
  the heap). Helpers that end the process (`astra_bounds_fail`,
  `astra_div_zero`, `astra_null_deref`, the heap error paths) pass a message
  pointer in `rsi` and never return, so they preserve nothing.
  `astra_chkstk` clobbers only `rax`, `r11` and the flags.
* **Stack alignment.** After `push rbp; mov rbp, rsp` the stack is 16-byte
  aligned and every frame size is a multiple of 16, so `rsp` is aligned at
  every call. `astra_main` (the wrapper the runtime calls) reserves 40 bytes
  around its call to the program's `main`.
* **`r10`** carries the destination address of a struct or array result into
  the callee. It is loaded just before the call and saved by the callee at
  `[rbp-8]` as its first action; nothing relies on it after that.
* **Direction flag.** `cld` is the first instruction of the runtime entry
  (`astra_entry`) and of the compiler entry (`astra_compiler_entry`); the code
  base never executes `std`, so every `rep movsb` / `rep stosb` runs forward.
  (This replaces the earlier note that `cld` was missing.) The flag is not
  restored by anything because nothing changes it. Code reached from outside
  (a Win64 callback) is not covered by this guarantee.

## Nesting and recursion

Calls may be nested 64 deep in one expression (`E0203`). Each pending call
holds four temporaries. Separate call sites have separate blocks, so
`f(make(), make())` and nested calls do not overwrite each other. Blocks and
temporaries are per frame, so recursion is safe. Depth of recursion is bounded
only by the 64 MiB stack and the size of each function's frame; overflow ends
the program with `astra: stack overflow` and exit code 101 (see Frame).

## Ownership and lifetime

An aggregate parameter's copy belongs to the callee for the duration of the
call. It may change it; the caller's original is unaffected. The address of a
parameter, like that of any local, is invalid after the function returns.

Pointers are copied as 8-byte values, including pointers inside aggregates.
Copying is shallow. Passing or returning a pointer transfers no ownership;
`delete` remains the programmer's job.

### Escape rule (`E0120`)

A value that may hold a local's address cannot be returned, stored in a global,
or stored through a pointer into memory that outlives the frame (a pointer
parameter or global pointer). Passing such a value to a parameter the callee
stores in a global or through another parameter is rejected at the call, using
per-function summaries computed over the whole program (recursion included).
The check is flow-insensitive and per variable; by-value parameters count as
locals. Full model: `LIFETIME_ANALYSIS.md`.

It rejects some safe code: marks are never cleared, so
`h.p = &x; h.p = null; return h;` is an error. Not detected: use of a pointer
after its block ends, heap aliasing and use after `delete`. This is not memory
safety.

Block scopes release their frame slots at the end, except a block in which the
address of a local is taken (or that nests one): it keeps its slots, so a stale
pointer to such a local never aliases another variable.

## Errors and limits

By-value copies, result temporaries and parameter slots all count against the
function's locals (32 MiB, `E0201`). Each call site owns its own copy space,
but it is released when its statement ends, so only the call sites of one
statement add up (an earlier version kept them for the whole function, against
a 3904-byte limit; that is gone). Pass larger data by pointer anyway: every
argument copy is a `rep movsb`.

`main` takes no parameters (`E0109`) and returns no aggregate (`E0202`). Duplicate
parameter names are `E0105`; `Void` parameters are `E0121`.

## Why this design

| | Caller copies (chosen) | By reference, callee copies |
|---|---|---|
| Argument value | taken when evaluated | taken at callee entry, after later arguments ran |
| Copies per argument | one | one |
| Copy storage | caller's frame | callee's frame |

The second is wrong for `f(x, change_x())`. A result address in `rcx` (Win64
style) would shift the parameters and push the fourth onto the stack.
