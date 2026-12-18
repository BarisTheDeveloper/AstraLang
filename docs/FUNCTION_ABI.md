# Function ABI (Stage 3.4)

Implemented in Stage 3.4 and covered by the `abi_*` tests. The convention is
internal to Astra: it resembles Microsoft x64 but is not compatible with it.

## Parameters

At most **4** parameters (`E0200`). No arguments are passed on the stack.

| Type | Class | Passed as |
|---|---|---|
| `Int`, `Bool`, `Char`, `String`, `Ptr[T]` | integer | value |
| `Float` | float | value |
| struct, array | integer | address of the caller's private copy |

Integer arguments use `rcx, rdx, r8, r9`; float arguments use `xmm0..xmm3`.
Each class is counted separately, **not** by position as in Win64:
`f(Float a, Int b)` passes `a` in `xmm0` and `b` in `rcx`.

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
stores the old `s`. That local counts against the 3904 bytes.

A function that falls off its end returns zero: `0`, `false`, `null`, Float
`0.0`, or a zero-filled aggregate. An empty `String` is the zero value.

## Aggregates

Structs and arrays are values. An array is stored inline, elements in order,
row by row, with no length or header; the length is part of the type.

Inside generated code, the value of an aggregate expression is its **address**
in `rax`. A copy is an explicit byte copy of the type's size (`rep movsb`),
never a pointer alias.

Arrays may be initialised or assigned from a **call result** only, as in
`Int[4] a = make();` or `a = change(a);`. `a = b` between two arrays stays
an error (`E0119`).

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

Every function has a fixed 8192-byte frame. `rsp` is 16-byte aligned at every
call and frame objects are 8-byte aligned. The existing prologue probes suffice.

| Range | Use |
|---|---|
| `rbp-8` .. `rbp-3904` | locals, parameter slots, call blocks |
| `rbp-4000` | saved `r10` |
| `rbp-4608` .. `rbp-8160` | 444 temporaries (`TEMP_MAX`), 8 bytes each |
| `rbp-8192` .. `rbp-8161` | shadow space (`rsp` = `rbp-8192`) |

`TEMP_MAX` drops from 448 to 444 so temporaries stay out of the shadow space.

## Registers

Only `rbp` and `rsp` are preserved across a call. Live values are kept in the
frame, so generated code needs no register saves. `rsi` and `rdi` are clobbered
by aggregate copies and are not preserved; this is fine between Astra functions
but would not be for a Win64 callback. The direction flag is assumed clear.

## Nesting and recursion

Calls may be nested 64 deep in one expression (`E0203`). Each pending call
holds four temporaries. Separate call sites have separate blocks, so
`f(make(), make())` and nested calls do not overwrite each other. Blocks and
temporaries are per frame, so recursion is safe. The 64 MiB stack gives about
8000 frames; overflow still crashes without a message.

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
3904 bytes (`E0201`). Call blocks are not reused, so many call sites add up.
Pass larger data by pointer.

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
