# Memory Model

Astra targets manual memory management. **Garbage collection is not part of the
runtime and is not planned as a mandatory mechanism.** The eventual model is
ownership-style explicit allocation with documented costs; today only the
stack part of that model exists.

## What exists now

### Stack

Every function reserves a fixed 8 KiB frame:

| Region | Address range | Purpose |
|--------|---------------|---------|
| locals | `rbp-8` .. `rbp-3200` | up to 400 slots, 8 bytes each |
| arguments | `rbp-4096` .. `rbp-4128` | staging area for call arguments |
| temporaries | `rbp-4608` .. | expression evaluation, nested by depth |

Nothing is heap allocated by generated code. There are no hidden allocations:
`io.println("...")` writes through `WriteFile` into a static buffer, and string
literals live in `.rdata`.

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

* A function call copies at most four arguments into registers; there is no
  hidden spill area and no copy of aggregates (there are no aggregates yet).
* Assignment of `Int`/`Bool`/`Char` copies 8 bytes. `Float` copies 8 bytes.
  `String` copies a pointer, never the bytes.
* `Int` → `Float` conversion is the only implicit conversion and it is visible
  in the generated assembly as `cvtsi2sd`.

## What does not exist yet

* Heap allocation from source code (`astra_alloc`/`astra_free` exist in the
  runtime and are ABI-stable, but no language construct calls them).
* Arrays, structs, classes, and therefore aggregate copies or ownership rules.
* A borrow checker, lifetimes, or move semantics.
* Stack overflow protection: the 8 KiB frame is not probed, so very deep
  recursion faults instead of producing a diagnostic.
* Any destructor or scope-exit hook.

These are tracked in `ROADMAP.md`. Nothing in this file should be read as a
promise that GC will appear later — the intended direction is explicit
allocation with documented cost, not a tracing collector.
