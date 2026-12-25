# Where variables live

A pointer to a variable is good for as long as somebody has it. `return &x;` is allowed, and
so are `global = &x`, `list.push(&x)` and everything else.

A variable is on the stack, and its memory is used again when its block or its function ends.
One whose address may still be in use after that gets memory of its own from the heap instead,
which the collector takes back once nothing points to it any more (`MEMORY_MODEL.md`). Which
of the two it is, the compiler decides. A program cannot see the difference: `delete &x` is
`astra: invalid delete` for both.

Until December 2026 the compiler rejected such programs (`E0120`), and with them many that
were right. `E0120` is left for an `&` in front of something that has no address: a literal, the
result of a call, `new T`, a constant.

## The rule

`x` moves to the heap when `&x`, or a pointer that may be `&x`,

* is returned, or stored in a global variable or through a pointer,
* is passed for a parameter that the function called *keeps*: does one of these with, itself
  or through others that it calls,
* gets into a variable that is declared outside of a loop that `x` is in. Every round has an
  `x` of its own.

`&x` stands for the address of a field or an element of `x` too, and for a method called on `x`,
which gets `&x` as `self`. If a method keeps `self` and is called on the result of a call
(`make().me()`), that result is copied to the heap.

Everything else about a pointer is not followed but decided for the worst case:

* What is stored through a pointer is kept. So what is *read* through a pointer is never the
  address of something on the stack, and nothing needs to be known about it.
* Whoever has the address of a variable can read what is in it: if `&p` is taken and passed on or
  stored, the pointers in `p` are kept.
* A variable, struct or array is one thing; its fields and elements are not told apart.
* The order of statements plays no part.
* A function of the runtime that returns a pointer keeps every pointer it gets.

The worst that a wrong guess costs is one allocation each time the declaration runs.

## How it is computed

For each function: a set of the parameters it keeps, empty at first. For each variable: whether the
pointers in it are kept, and the outermost loop level that they may get to. A walk over the
function finds every place where a value goes somewhere (declaration, assignment, `return`,
argument) and applies the rule to the pointers that may be in the value. It is repeated until
nothing changes, first in the function, then in all of them, since a function may keep
a parameter because one that it calls does. Marks are only ever added, so it ends.

It runs after the type checker and only when there are no errors.

| | Seed | Self-hosted |
|---|---|---|
| analysis | `sm_escape_all`, `sm_flows`, `sm_esc_walk` in `compiler/sema.asm` | `selfhost/45_escape.ast` |
| what a function keeps | `F_KEEP`, bit i is parameter i | `FN_KEEP` |
| a variable on the heap | `sm_heap_fn` rewrites the tree: `T x = e` becomes `Ptr[T] x = new T; *x = e`, every other `x` becomes `*x`. Both code generators see only that | `F_HEAP` on the declaration; `load_place`, `store_place` and `addr_of` in `50_lower.ast` go through the pointer |
| its memory | `astra_hvar` (`runtime/heap.asm`) | the same |

`astra_hvar` is `new` with 16 bytes in front of what it returns, which makes the address one
inside of an object: it keeps the object alive and cannot be deleted.

An object of an incremental build depends on where the variables of its functions are, which can
change with the body of a function in another module. That is part of its key
(`FN_BOXES` in `unit_key`, `selfhost/75_units.ast`).

## Tests

`tests/lifetime/pos` runs programs that keep addresses in every way that was an error before, write
over the stack, and print what the pointers point to. While this was written, random programs
of functions, methods, loops, structs and pointers to pointers were compared, in all modes of
both compilers, with a compiler that keeps every such variable on the heap; a compiler that keeps
none there failed 19 of 20 of them.
