# Lifetime analysis (Stage 3.5-B, alias classes added in 3.8)

A conservative, flow-insensitive check that rejects programs in which the
address of a local may outlive its frame. It is **not memory safety**: raw
pointers stay raw, and the limits below are real. Code: `compiler/sema.asm`,
`sm_escape_all`, `sm_escape_fn` and the `sm_taint_*` routines. It runs once
after every function body has been type-checked, so `E0120` is reported after
all type errors. Pointer, heap and `delete` checks remain runtime checks (see
`POINTER_DESIGN.md`).

# Implemented model

## Marks

One word per variable id (`sm_taint[MAX_VARS]`, indexed by `NA_VID`; ids are
unique per declaration). Marks are computed to a fixed point per function and
only ever grow.

| Bit | Value | Name | Meaning |
|---|---|---|---|
| 0 | 1 | LOCAL | may hold, or lead to, the address of a local of this frame |
| 1 | 2 | OUT | may point into memory that outlives the frame: a pointer parameter, a global pointer, `&global`, or something read through those |
| 2 | 4 | ADDRTAKEN | a local with pointers in its type whose address is taken somewhere |
| 3 | 8 | GLB | OUT because it came from a global |
| 4-7 | 16..128 | PARAM0-3 | may hold the value of parameter *i*, *i*+4, *i*+8 ... (for summaries) |
| 9-12 | 512..4096 | READ0-3 | may hold what was read through that parameter |
| 13-16 | 8192..65536 | LEADS0-3 | may lead to memory that holds the value of that parameter |

A mark describes the target of a pointer, not the pointer variable's own
lifetime. `null`, `new` results and `&heap` carry no mark. Marks are per whole
variable, never per field or element, and are never cleared.

Only types that contain a pointer (`sm_has_ptr`) carry marks. A by-value
parameter is a local, so `&a` of one is a source; a pointer parameter is
OUT.

## Rules (E0120)

1. **Return.** A LOCAL value in a returned expression whose type holds a
   pointer is rejected.
2. **Global store.** A LOCAL value stored into a place rooted in a global
   (`gp = &x`, `gh.p = &x`, `gh = h` with `h` marked) is rejected.
3. **Store through an OUT pointer.** A LOCAL value stored through a pointer
   that is OUT (a parameter, a global pointer, or anything read through one)
   is rejected.
4. **Store through a LOCAL pointer.** A LOCAL value stored through a pointer
   that points to a local marks every ADDRTAKEN pointer-bearing local (it is
   unknown which one was written) and the pointer's root variable. If the pointer is `&x`
   itself, as in `x.push(&y)`, only the class of `x` is marked.
5. **Store through a heap handle.** A store through a heap pointer marks every
   variable in the handle's *alias class* (below), so returning or storing any
   of them is rejected. The store itself is accepted unless the class contains
   something in memory that outlives the frame (a parameter or a value kept in
   a global): then it is rejected at the store.
6. **Calls.** A call result is marked by its arguments when the result type
   holds a pointer. Function summaries (below) make a call that passes a LOCAL
   value into a parameter the callee stores in a global, or through another
   parameter, an `E0120` at the call.
7. **Copies keep marks.** Assignment, struct copy and array copy of a marked
   value mark the target.

Propagation covers variable initialisers, plain `=` and call arguments;
compound assignments are not propagated.

## Alias classes

Two locals are put in one class (a union-find, per function) when a value that
holds pointers passes from one to the other: by initialiser or `=`, by a store
into a variable's field or element, by a store through a pointer (container and
content), through `&`, members, indexes and `*`, through a call result (the
arguments the callee's summary says can flow to it), and through a callee that
stores one argument into another or links two of them. Rules 4 and 5 apply to
the whole class. Classes ignore statement order and fields, and are never split.

## Function summaries

Per function: leaks a parameter to a global, stores a parameter into another
parameter's referent (STOREOUT), which parameters flow to the result and
whether the result is an OUT value (RETOUT). The alias classes add to them:
which parameters may reach a common object, parameters and globals that can
reach the returned object, and parameters whose object is also held by a
global. Since Stage 15 a summary tells a parameter from what is read through it: which of the
two flows to the result, which parameters' contents are stored through which others
(`*d = *s`), and which contents get into a global (`F_SUM3`, `FN_SUM3`). So
`list.push(p)` puts `p` into `list`, and `list[0]` gives back something out of `list`, not its
address. A function of the runtime that returns a pointer hands on its pointer parameters. They are computed to a fixed point
over **all** functions, recursion and mutual recursion included, then one
reporting pass runs per function. Every call is known (no function pointers).
Summaries are per parameter, not per field.

## Messages

All are `E0120` ("invalid address-of"), at the offending value, with the label
`the address of a local would outlive it` followed by one of:

| Suffix | Rule |
|---|---|
| `: it is returned` | 1 |
| `: it is stored in a global` | 2 |
| `: it is stored through a pointer into outside memory` | 3 |
| `: the callee stores it in a global` | 6 |
| `: the callee stores it through a pointer` | 6 |

## Frame slot reuse

A block (or `for` scope) normally releases its slots at the end. It **keeps**
them if the address of any local declared in it, or in a block nested in it,
is taken (`sm_scope_kept`). A pointer to such a block local then points at
stale storage that no other variable reuses. Blocks without `&` still reuse
slots. Using a pointer after its block ends is not diagnosed.

## Limits and classification

| Class | Cases |
|---|---|
| Safely rejected | return of `&x`, of a copy, a field, an element, a struct holding it, or a call result built from it; store into a global, directly or via an alias; store through a pointer parameter, a global pointer, or a pointer-to-pointer; callee that stores a parameter into a global or through another parameter (chains and recursion included); handle to a heap object holding a local address, once returned or stored |
| Accepted and supported | pointers to globals and heap; returning pointer parameters or their referents; a local address stored in a local or passed down to a callee that does not keep it; `&x` stored through a local pointer used only in the frame; heap structures that never hold local addresses |
| Conservatively rejected (false positives) | `h.p = &x; h.p = null; return h;` (marks never cleared); `&p` of a local heap pointer marks `pp`, so `*pp` is treated as local; `t = h; t = new H; (*t).p = &x; return h;` (classes are never split); `(*o).in = h; (*o).other = &x; return h;` (no per-field precision) |
| Not detected | a pointer used after its block ends; use after `delete`; a runtime choice among pointer parameters (`t = a; if (c) { t = b; } *t = &x;` is rejected only because both are OUT); initialisers of globals are not walked |
| Not yet investigated | interaction with future constructs (heap arrays, classes); very large functions near `MAX_VARS`; behaviour when a function table entry is a duplicate declaration (it has no summary) |

Other limits: flow-insensitive (every statement is treated as if it may have
run before every other).

A summary has room for four parameters. With more of them, parameters 0, 4, 8 ... are
one group, 1, 5, 9 ... the next, and what holds for one of a group is taken to hold
for all of it. That finds everything it found before, and with more than four
parameters it may reject a call that is safe; an argument without a pointer is
never counted. Two parameters of one group that a store links are remembered in bits
4 to 7 of the first summary (`tests/lifetime/neg/many_*`).

## Verified examples

Header: `struct H { Ptr[Int] p; Int n; }`, `global Ptr[Int] gp;`
`global H gh;`; `x` is a local `Int`. Each row was compiled with
`build/astra.exe check`.

| Body | Result |
|---|---|
| `return &x;` | E0120, it is returned |
| `H h; h.p = &x; return h;` | E0120 |
| `H h; h.p = &x; h.p = null; return h;` | E0120 (false positive) |
| `gp = &x;` | E0120, stored in a global |
| `Ptr[Ptr[Int]] pp = new Ptr[Int]; *pp = &x; return *pp;` | E0120 (handle marked) |
| `Ptr[H] ph = new H; (*ph).p = &x; gp = (*ph).p;` | E0120 |
| `Ptr[H] ph = new H; (*ph).p = &x; return ph;` | E0120 |
| `f(Ptr[Ptr[Int]] pp) { *pp = &x; }` | E0120, through a pointer |
| `fill(&gp, &x)`, `fill` does `*d = s` | E0120, the callee stores it through a pointer |
| `getptr(&p)` returning `*pp` | accepted since Stage 15: `p` itself holds no local address |
| `Ptr[H] ph = new H; (*ph).p = &x; delete ph;` | accepted |
| `Ptr[Int] p = null; { Int y = 2; p = &y; } Int z = 5; return *p;` | accepted (use after block not detected) |

The alias cases found in Stage 3.7 (`t = id(h); (*t).p = &x; return h;` and
`q = &(*h).p; *q = &x; return h;`, and the plain copy `t = h`) are rejected
since Stage 3.8 (`tests/lifetime/neg/lifetime_a*`, `lifetime_b*`). The classes
are tested on those paths; this is not a proof that every alias path is
covered.

## Tests

`tests/lifetime/pos` (29 run tests) and `tests/lifetime/neg` (76 diagnostic
tests) are run by `tests/run_tests.sh`, together with the earlier `hard_addr_*`
and escape fixtures. `lifetime/pos/list_of_pointers` and `diagnostics/escape_list_*` hold the
87 cases with lists of pointers.
