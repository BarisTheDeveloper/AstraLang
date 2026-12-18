# Memory Model

Astra uses manual memory management. **Garbage collection is not part of the
runtime and is not planned as a mandatory mechanism.** Allocation is explicit:
`new` and `delete`. There are no ownership rules and it is not memory safe.

## What exists now

### Stack

Every function reserves a fixed 8 KiB frame:

| Region | Address range | Purpose |
|--------|---------------|---------|
| locals | `rbp-8` .. `rbp-3904` | byte offsets, 8-aligned |
| saved `r10` | `rbp-4000` | where an aggregate-returning function keeps its result address |
| temporaries | `rbp-4608` .. `rbp-8160` | 444 slots: expression values and staged call arguments |

The frame is probed, and the program reserves 64 MiB of stack. Running out
still crashes without a message. String literals live in `.rdata`; printing
uses a static buffer.

### Heap

`new T` allocates one zeroed, 16-byte aligned object with `HeapAlloc`; `delete`
frees it. The runtime keeps a hash table of blocks, so `delete` never reads
through the pointer it is given. Live requested bytes are capped at 1 GiB; heap
overhead and the table are extra, so many tiny objects use more than that.
After very heavy churn the table forgets old deleted addresses, and a late
double delete is then reported as `astra: invalid delete` (still fatal).
Leaks are not detected. The runtime is single-threaded.

Details and unsafe cases: `POINTER_DESIGN.md`.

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
  site keeps its own copy space, so many calls with big aggregates hit the
  3904-byte limit (`E0201`); pass big data by pointer.
* Assigning a primitive or pointer copies 8 bytes; a `String` copies the
  pointer. Assigning a struct copies all its bytes.
* `Int` -> `Float` is the only numeric conversion (`cvtsi2sd`).
* `new`/`delete` are one runtime call with an average O(1) table operation.
  Each dereference costs one null test.

## What does not exist

* Heap arrays, pointer arithmetic, borrow checking, a lifetime type system
  (a conservative check, `LIFETIME_ANALYSIS.md`, rejects some dangling local
  addresses), move semantics,
  destructors or scope-exit hooks.
