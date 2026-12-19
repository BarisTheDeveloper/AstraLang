# Lifetime analysis (Stage 3.5-B)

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
| 4-7 | 16..128 | PARAM0-3 | may hold the value of parameter *i* (for summaries) |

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
   unknown which one was written) and the pointer's root variable.
5. **Store through a heap handle.** A store through a heap pointer held in a
   local marks that local's root variable, so returning or storing that handle
   is rejected. The store itself is accepted. When the handle comes from a
   call result or an assignment expression, the variables it can have come
   from are marked (the arguments that flow to the result, and both sides of
   the assignment).
6. **Calls.** A call result is marked by its arguments when the result type
   holds a pointer. Function summaries (below) make a call that passes a LOCAL
   value into a parameter the callee stores in a global, or through another
   parameter, an `E0120` at the call.
7. **Copies keep marks.** Assignment, struct copy and array copy of a marked
   value mark the target.

Propagation covers variable initialisers, plain `=` and call arguments;
compound assignments are not propagated.

## Function summaries

Per function: leaks a parameter to a global, stores a parameter into another
parameter's referent (STOREOUT), which parameters flow to the result and
whether the result is an OUT value (RETOUT). They are computed to a fixed point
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
| Conservatively rejected (false positives) | `h.p = &x; h.p = null; return h;` (marks never cleared); a value read through a parameter carries that parameter's mark, so `getptr(&p)` where `getptr(Ptr[Ptr[Int]] pp)` returns `*pp` is rejected; `&p` of a local heap pointer marks `pp`, so `*pp` is treated as local |
| Not detected | a pointer used after its block ends; use after `delete`, double aliasing of heap objects, a local address stored into a heap object that stays reachable through another alias (`t = id(h); (*t).p = &x; return h;` and `q = &(*h).p; *q = &x; return h;` are accepted and read a dead frame); a runtime choice among pointer parameters (`t = a; if (c) { t = b; } *t = &x;` is rejected only because both are OUT); per-field precision; initialisers of globals are not walked |
| Not yet investigated | interaction with future constructs (heap arrays, classes); very large functions near `MAX_VARS`; behaviour when a function table entry is a duplicate declaration (it has no summary) |

Other limits: flow-insensitive (every statement is treated as if it may have
run before every other); parameters beyond four are `E0200`.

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
| `getptr(&p)` returning `*pp` | E0120 (conservative) |
| `Ptr[H] ph = new H; (*ph).p = &x; delete ph;` | accepted |
| `Ptr[Int] p = null; { Int y = 2; p = &y; } Int z = 5; return *p;` | accepted (use after block not detected) |

## Tests

`tests/lifetime/pos` (18 run tests) and `tests/lifetime/neg` (39 diagnostic
tests) are run by `tests/run_tests.sh`, together with the earlier `hard_addr_*`
and escape fixtures.
