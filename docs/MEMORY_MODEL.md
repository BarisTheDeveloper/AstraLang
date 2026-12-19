# Memory Model

Astra uses manual memory management. **Garbage collection is not part of the
runtime and is not planned as a mandatory mechanism.** Allocation is explicit:
`new` and `delete`. There are no ownership rules and it is not memory safe.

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

`new T` allocates one **zeroed** (`HeapAlloc` with `HEAP_ZERO_MEMORY`),
16-byte aligned object from the process heap; `delete` frees it with
`HeapFree`. The runtime keeps a side hash table (address, requested size) of
every block, so `delete` never reads through the pointer it is given.

| Event | Result |
|---|---|
| `new T` over the cap, or allocation fails | `astra: out of memory`, exit 101 (never returns null) |
| `delete null` | does nothing |
| `delete` of a live block's start | frees it |
| `delete` of a block already deleted | `astra: double delete`, exit 101 |
| `delete` of a stack/global address, an interior address at a non-zero offset (a later field or element) or any address the heap never returned | `astra: invalid delete`, exit 101 |
| `delete` of the address of a first field or element (offset 0) | frees the whole block: it is the block's start |
| other copies of the pointer after `delete` | unchanged: same address, not null, dangling |
| reading or writing through a pointer after `delete` | **not detected**; the memory is the process heap's again (a probe printed a garbage value) |
| null dereference | `astra: null pointer dereference`, exit 101 |

* **The rule:** `delete` takes any pointer whose value is the start address of
  a live block. Its static type is not considered, so `&(*p).firstField` (also
  nested, or element 0 of a leading array) deletes all of `*p`. The runtime
  records no types and cannot tell these apart.
* The 1 GiB cap counts the **requested bytes of live blocks** only. `HeapAlloc`
  overhead and the table itself are extra, so many tiny objects use more than
  1 GiB of address space.
* The table keeps deleted addresses so a second delete can be named a
  double delete. At a table rebuild, if more than 32768 deleted entries have
  accumulated, all of them are dropped; a late double delete of such an
  address is then `astra: invalid delete` (still fatal). A million
  `new`/`delete` pairs run in bounded table space (`heap_churn_million`);
  200000 live blocks work (`heap_live_200k`).
* If the heap hands out a freed address again, the table treats the address as
  the new block, so a stale pointer to the old block is indistinguishable from
  a pointer to the new one (from reading `rt_hfind`/`astra_halloc`; not tested).
  That includes deleting through the stale pointer.
* Leaks are not detected. The runtime is single-threaded.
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
* `new`/`delete` are one runtime call with an average O(1) table operation.
  Each dereference costs one null test.

## What does not exist

* Heap arrays, pointer arithmetic, borrow checking, a lifetime type system
  (a conservative check, `LIFETIME_ANALYSIS.md`, rejects some dangling local
  addresses), move semantics,
  destructors or scope-exit hooks.
