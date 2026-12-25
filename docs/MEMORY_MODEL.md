# Memory Model

Memory comes from `new` and from the functions that make texts. It is freed when nothing
points to it any more, by a collector in the runtime (`runtime/heap.asm`). `delete` is
allowed and never needed: it ends an object now, and says so if the object is used after
that. There are no ownership rules.

## What exists now

### Stack

Every function has its own frame, sized at compile time (see `FUNCTION_ABI.md`
for the full layout):

| Region | Address range | Purpose |
|--------|---------------|---------|
| saved `r10` | `rbp-8` | where an aggregate-returning function keeps its result address |
| locals | `rbp-8` .. `rbp-L` | parameters, variables, call blocks, snapshots; byte offsets, 8-aligned; `L` = 16-aligned total |
| temporaries | below the locals | 8 bytes each, at most 444 per function (`TEMP_MAX`, spanned `E0203`) |
| shadow space | `rsp` .. `rsp+31` | for the callee |

* Locals of one function: at most 32 MiB (`FRAME_LOCAL_MAX`) and 8192
  variables (`MAX_VARS`); beyond that `E0201`. The program's stack is 64 MiB.
* The prologue calls `astra_chkstk`, which touches every 4 KiB page of the new
  frame in order. Running out of stack prints `astra: stack overflow` on
  stderr and exits with code 101 (`tests/runtime/stack_overflow_*`).
* Sibling blocks reuse frame space; a block in which an address is taken keeps
  its slots (`FUNCTION_ABI.md`).

String literals live in `.rdata`; printing uses a static buffer.

### Heap

`new T` makes one **zeroed**, 16-byte aligned object.

| Event | Result |
|---|---|
| nothing points to an object or a text any more | its memory is used again, at the next collection |
| no memory is left even after a collection | `astra: out of memory`, exit 101 (`new` never returns null) |
| `delete null` | does nothing |
| `delete` of an object | it ends; every other pointer to it, or into it, is stale |
| `delete` of an object already deleted | `astra: double delete`, exit 101 |
| `delete` of a stack or global address, of a later field or element, of anything `new` never returned | `astra: invalid delete`, exit 101 |
| `delete` of the address of a first field or element (offset 0) | ends the whole object: it is its start |
| reading or writing through a stale pointer | `astra: use after delete`, exit 101 |
| null dereference | `astra: null pointer dereference`, exit 101 |

* **Room.** The heap has 1 TB of addresses and takes memory from Windows as it needs it,
  so the end is that of the computer (memory and page file). `ASTRA_HEAP_MAX=512` in the
  environment of a program stops it at 512 MiB, with `astra: out of memory`.
* **Pages.** The heap is divided into pages of 64 KiB. A page holds objects of one of 36
  sizes from 16 bytes to 32 KiB; what is larger has pages of its own, and gives them back
  to Windows from 1 MiB on.
* **The shadow.** For each 16 bytes of the address space there is one byte, at
  `astra_shadow + address/16`: above 0 when they may be used, 0 for null and for the inside
  of what was deleted, 0xFF for the start of a deleted object. Every `*p`, `p.x` and method
  call on a pointer looks there first: four instructions that do not jump. Windows
  provides only those parts of the shadow that are looked at.
* **A stale pointer is always found**, as an object that was deleted is not used again while
  anything points to it. So `q = new T` never gets the address that an old `p` still has.
* **Collections.** The first comes after 4 MiB have been given out, the next ones after as
  much as was still in use the last time, at least 4 MiB: the work stays in proportion to
  what a program allocates. The collector takes every word on the stack, in the registers, in global
  variables and in reached objects for a possible pointer, also into the middle of an
  object. An `Int` that looks like an address can therefore keep an object longer than
  needed; it never frees one too early. Texts are not searched, they hold no pointers.
* **What it does not see**: a pointer that is hidden, for example written to a file and read
  back, or kept only by a function of Windows.
* `ASTRA_HEAP_EVERY=1` makes a program collect at every allocation. It is there for tests:
  it finds what a change to a compiler or the runtime would let the collector miss.
* The runtime is single-threaded, and the program stands still during a collection.
* All runtime errors go to stderr and exit with code 101; there is no
  unwinding.

Details and unsafe cases: `POINTER_DESIGN.md`. Classification of everything
that is still not caught: `ABI_HARDENING.md`.

### Strings

A `String` value is a pointer to an immutable descriptor emitted into
`.rdata`:

```
astra_str_0:
    dq <byte length>
    db <bytes...>
```

The pointer is stable for the lifetime of the process. Strings are not copied
implicitly, and no allocation occurs when passing one to `io.print*`.

### Globals

`global Int counter = 5;` reserves a slot in `.data` initialised with the
literal value. Globals are addressed with RIP-relative operands.

## Costs you can see

* A function call passes at most four arguments, all in registers.
* A struct or array argument is copied once into the caller's frame; a returned
  one is written to a caller temporary and copied again to its target. Each call
  site has its own copy space until its statement ends, so many big-aggregate
  calls in one statement add up against the frame limit (`E0201`); pass big
  data by pointer.
* Assigning a primitive or pointer copies 8 bytes; a `String` copies the
  pointer. Assigning a struct copies all its bytes.
* `Int` -> `Float` is the only numeric conversion (`cvtsi2sd`).
* `new` and `delete` are one runtime call each. Each dereference costs one look at the
  shadow, unless the compiler knows that the same pointer was looked at before and nothing
  can have been deleted since.

## What does not exist

* Heap arrays, pointer arithmetic, borrow checking, a lifetime type system
  (a conservative check, `LIFETIME_ANALYSIS.md`, rejects some dangling local
  addresses), move semantics,
  destructors or scope-exit hooks.
