# Typed pointers and heap memory (Stage 3.3)

This is the design the implementation follows. Where it differs from
`STAGE3_CONTRACTS.md` sections 5 and 6, this document wins.

## Scope

`Ptr[T]`, `null`, `&`, `*`, `new T`, `delete p;`. One object per allocation.
Not in scope: heap arrays (`new T[n]`), `p[i]` on a pointer, `p.x` / `p->x`,
pointer arithmetic, garbage collection, struct or array parameters.

## Types

`Ptr[T]` is a `TY_PTR` entry in the type table: size 8, alignment 8, element
type `T`. Entries are deduplicated by element, so two mentions of `Ptr[Int]`
are the same type and `Ptr[Ptr[Int]]` works. `T` may be a primitive, a struct
(declared before or after use), an array type or another pointer. `Ptr[Void]`,
`Ptr[AnyType]` and pointers to unknown names are rejected.

`null` has its own type, which converts to any `Ptr[T]` and to nothing else.

Pointee types must match exactly: `Ptr[Int]` never converts to `Ptr[Float]`,
and there are no conversions between pointers and `Int`.

## Syntax

```astra
Ptr[Int] p = null;
p = &value;
*p = 100;
Int result = *p;
Ptr[Int] q = new Int;
(*node).next = null;
delete q;
```

`&` and `*` are prefix operators; postfix binds tighter, so `*p.x` means
`*(p.x)`. A field through a pointer is `(*p).x`, or `p.x` since stage 15. `null`, `new` and `delete`
become keywords.

## Operations

| Operation | Rule |
|---|---|
| `==` `!=` `===` `!==` | both sides the same pointer type, or one `null`; compares addresses |
| `<` `+` `-` `++` `+=` ... on a pointer | rejected (`E0123`) |
| `io.print` of a pointer or `null` | rejected (`E0119`) |

`&` accepts a variable, a field, an array element or `*p`, and chains of them.
It rejects temporaries and call results, and anything rooted in a `const`
(there are no pointers-to-const). A `const` pointer may still write through:
`const` covers the pointer, not the pointee.

`*e` needs `e : Ptr[T]` and yields an assignable `T`. Every dereference checks
for null before any field or index offset is added. Struct values copy as they
do elsewhere: `S a = *p;`, `*p = a;`.

In an assignment the right-hand side is evaluated first, then the target. In
`*f() += 1`, `f` is called once.

## Heap

`new T` allocates `sizeof(T)` bytes, zeroed, 16-byte aligned, and yields a
`Ptr[T]` that is never null. `T` is a primitive (not `Void`/`AnyType`), a
pointer or a struct.

**Allocation failure is a runtime error**: `astra: out of memory` on stderr,
exit 101. There is no limit but the memory of the computer; `ASTRA_HEAP_MAX` sets one
(`MEMORY_MODEL.md`).

`delete p;`:

| `p` is | Result |
|---|---|
| `null` | nothing happens |
| the address returned by `new`, not deleted | the object ends |
| already deleted | `astra: double delete`, exit 101 |
| a stack, global or garbage address, or an interior one at a non-zero offset | `astra: invalid delete`, exit 101 |
| the address of a first field or element (offset 0) | the whole object ends |

`delete` leaves `p` unchanged.

### Implementation

`runtime/heap.asm`, described in `MEMORY_MODEL.md`: objects of one size share a page, one
byte for each 16 bytes of memory says whether they may be used, and a collector frees what
nothing points to. `delete` looks at that byte and never reads memory through its operand,
so a bad pointer cannot fault. A dereference looks at it too.

## Limits enforced at compile time

Full type table, more than 64 type names or structs, more than 256 fields and
types over 16 MiB are errors, as are more than 256 functions or globals, calls
nested more than 64 deep and expressions that need too many temporaries. A declaration cannot be the unbraced body of
`if`, `while` or `for` (its storage would be skipped, leaving garbage).

## What is NOT safe

This is not memory safety. These are the programmer's responsibility:

* **Dangling stack pointers.** `E0120` rejects a value that may hold a local's
  address when it is returned, stored in a global, stored through a pointer
  into outside memory, or handed to a callee that stores it there
  (`LIFETIME_ANALYSIS.md`). It is conservative, flow-insensitive and per
  variable, so it also rejects some safe code. Not detected: use of a pointer
  after its block ends (the slot stays unshared when the block's address is
  taken, but the pointer is still stale).
* **First member.** `delete &(*p).first` is `delete p`.
* The runtime is single-threaded.
