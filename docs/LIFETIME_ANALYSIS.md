# Lifetime analysis (Stage 3.5-B)

Part 1 describes what the compiler does today. Every row of the example table
was compiled with `build/astra.exe check` and the result is the observed one.
Part 2 is a proposal and is not implemented.

# Part 1: the current analysis (implemented)

Code: `compiler/sema.asm`, `sm_check_escape` and the routines it calls. It runs
once per function, right after the body is type-checked (`check_function`,
before the unused-variable warnings). Nothing else in sema or codegen knows
about it. Pointer, heap and `delete` checks are runtime checks (see
`POINTER_DESIGN.md`).

## What a mark is

* One byte per variable in `sm_taint[MAX_VARS]` (MAX_VARS = 8192), indexed by
  the variable's `NA_VID`. Ids are unique per declaration, so sibling blocks do
  not share a mark.
* Meaning of 1: "this variable may hold the address of a local of this
  function". It says nothing about which local, how long that local lives, or
  which part of the variable holds it.
* Granularity is the whole variable. A mark on a struct or array variable covers
  every field and element; there is no per-field mark.
* Marks are only ever added, never cleared (flow-insensitive). Assigning `null`
  or a heap pointer afterwards does not remove one.
* Parameters are ordinary variables. A by-value parameter is a local, so `&a`
  of one is a source. A pointer parameter starts unmarked: whatever it points at
  is assumed to outlive the call.
* Globals are never marked and never sources (`FL_GLOBAL` is tested in
  `sm_taint_of`).

## Sources

Only one thing creates taint from nothing: `&place` where the root of the place
(after stripping `.field` and `[i]`, and seeing through `*&x`) is a non-global
identifier. This includes by-value parameters. `&g` (global), `new T` and `null`
are not sources.

`&(*p).f` is not a source of its own: `sm_taint_of` asks whether `p` is tainted
and uses that answer ("points where `p` does").

## sm_taint_of(expr): does this expression possibly hold a local's address?

First gate: unless the node is `&` or an assignment expression, the answer is
no if the expression's type contains no pointer (`sm_has_ptr`: a `Ptr`, or an
array or struct that holds one, searched to depth 64). Then by node kind:

| Node | Result |
|---|---|
| `&place` | 1 if the place roots in a local identifier; if it roots in `*p`, `taint_of(p)`; else 0 |
| identifier, local | its mark; global: 0 |
| `a.f`, `a[i]` | `taint_of(a)` (the index is ignored) |
| `*e` | `taint_of(e)`; `*&x` is read as `x` |
| `f(args)` | 1 if any argument is tainted (result type must contain a pointer) |
| `x = e` as expression | `taint_of(e)` |
| `new`, `null`, literals, operators | 0 |

Calls look at the arguments only. The callee is not inspected, so a callee that
returns `new Int` or a global still taints its result when handed `&x`.

## Propagation

`sm_taint_walk` walks every statement and expression and is run to a fixed
point (`sm_taint_changed`), then once more with `sm_taint_report = 1`. Only
two kinds of node propagate:

* Variable declaration with an initialiser: if `taint_of(init)`, mark the
  variable. A declaration without initialiser is never marked here.
* `place = value` (plain `=` only; compound assignments are ignored): if
  `taint_of(value)`, take `sm_taint_root(place)`.
  - root is a local identifier: mark that whole variable (`h.p = &x` marks `h`,
    `a[0] = &x` marks `a`).
  - root is a global identifier: this is a sink (below).
  - root is `*p` (a store through a pointer): ignored.

Loops, branches and nesting are walked but not modelled; every statement is
treated as if it may have run before every other one.

## Sinks and reporting

There are exactly two:

1. `return e`: if the function's declared return type contains a pointer
   (`sm_ret_has_ptr`) and `taint_of(e)`, report at `e`.
2. `place = value` where the place roots in a global identifier and
   `taint_of(value)`: report at `value`. This includes `gh.p = &x` and
   `gh = h` with `h` marked.

Reporting is `sm_escape_report`: code `E0120` (`E_ADDR`, title "invalid
address-of", shared with the `&` misuse errors), label "the address of a local
would outlive it", with the span of the offending value expression (the
returned expression or the right-hand side), not the `&x` that began the chain.
Reports only happen in the final pass, so each sink reports at most once. The
function is not otherwise affected; this is a plain error.

## What is not tracked

* Stores through pointers: `*pp = &x`, `(*ph).p = &x`, and a callee doing so
  (`fill(&gp, &x)`).
* A callee that stores a parameter somewhere that outlives the call.
* Block lifetime. A local's address escaping its block but staying inside the
  function is accepted.
* Heap object lifetime, `delete` (use-after-delete is a runtime matter), and
  pointers to heap memory that point to stack memory.
* Pointer variable vs target: the check cannot say "this pointer is local but
  its target is global/heap", or the reverse. `&p` of a local pointer taints
  `pp`, so `*pp` is treated as holding a stack address even if `p` is a heap
  pointer.
* Initialisers of globals (constants/`null` only in practice) are not walked.

## Verified examples

Header for all: `struct H { Ptr[Int] p; Int n; }`, `global Int g;`
`global Ptr[Int] gp;`, `global H gh;`. `x` is a local `Int`. "E0120" is reported
at the returned or assigned value.

| Body | Result | Why |
|---|---|---|
| `return &x;` | E0120 | direct source into return |
| `Ptr[Int] p = &x; return p;` | E0120 | initialiser marks `p` |
| `p = &x; gp = p;` | E0120 | assignment marks `p`; global sink |
| `gp = &x;` | E0120 | global sink |
| `gh.p = &x;` | E0120 | place roots in global `gh` |
| `H h; h.p = &x; return h;` | E0120 | field store marks `h` |
| `H h; h.p = &x; return h.p;` | E0120 | member of marked var |
| `H h; h.p = &x; gp = h.p;` | E0120 | same, to a global |
| `H h; h.p = &x; gh = h;` | E0120 | marked struct copied to global |
| `W w; w.h.p = &x; return w;` | E0120 | nested field, whole var marked |
| `Ptr[Int][2] a; a[0] = &x; return a[1];` | E0120 | different element, same mark |
| `Ptr[Int] a = id(&x); return a;` (`id` returns its arg) | E0120 | call result tainted by argument |
| `return id(&x);` | E0120 | same, direct |
| `return fresh(&x);` (`fresh` ignores its arg, returns `new Int`) | E0120 | false positive: callee not inspected |
| `return mk(&x);` (`mk` puts arg in an `H`) | E0120 | struct result contains pointer |
| `f(Int a) -> Ptr[Int] { return &a; }` | E0120 | by-value parameter is a local |
| `Ptr[Int] p = &x; p = null; return p;` | E0120 | false positive: marks never cleared |
| `H h; h.p = &x; h.p = null; return h;` | E0120 | false positive (documented) |
| `Ptr[Int] p = new Int; if (..) { p = &x; } return p;` | E0120 | any path counts |
| `Ptr[Int] p; for (..) { p = &x; } gp = p;` | E0120 | loop body is walked |
| `Ptr[Int] p = &*&x; return p;` | E0120 | `*&x` is read as `x` |
| `Ptr[Int] p = new Int; Ptr[Ptr[Int]] pp = &p; return *pp;` | E0120 | false positive: `&p` taints `pp`, deref propagates |
| `Ptr[Ptr[Int]] ..; return &p;` where `p` is a local | E0120 | `&p` is a source |
| `return &g;` | accepted | global is not a source |
| `Ptr[Int] p = new Int; return p;` | accepted | heap is not a source |
| `f(Ptr[Int] a) -> Ptr[Int] { return a; }` | accepted | pointer parameter is unmarked |
| `f(Ptr[H] ph) { return &(*ph).n; }` | accepted | roots in a parameter pointer |
| `f(H h) -> Ptr[Int] { return h.p; }` | accepted | by-value param pointer field unmarked |
| `f(H h) -> Ptr[Int] { return &h.n; }` | E0120 | address of a field of a by-value parameter |
| `return id(&x)` where `id` returns `Int` | accepted | result type has no pointer |
| `H h; h.p = &x; return *h.p;` | accepted | `Int` result has no pointer |
| `H h; h.p = &x; return h.n;` | accepted | `Int` result has no pointer |
| `Ptr[Ptr[Int]] pp = new Ptr[Int]; *pp = &x; gp = *pp;` | accepted (unsound) | store through pointer ignored; `pp` unmarked |
| `*pp = &x;` with `pp` a parameter | accepted (unsound) | store through pointer |
| `fill(&gp, &x)`, `fill` does `*d = s` | accepted (unsound) | callee store not tracked |
| `(*ph).p = &x;` | accepted (unsound) | store through pointer |
| `Ptr[Int] p = &x; *p = 2;` | accepted | no sink |
| `Ptr[Int] p = null; { Int y = 2; p = &y; } return *p;` | accepted (unsound) | block lifetime not modelled |
| `global Ptr[Int] gq; gq = &x;` | E0120 | declared global with initialiser still a global sink |

## Properties worth knowing before changing it

* False negatives all come from one design choice: a store whose root is `*p`
  is dropped, because the analysis has no notion of where `p` points.
* False positives all come from per-variable, never-cleared marks, and from
  treating a call as "any pointer argument may flow to the result".
* Taint is a single bit that conflates "address of a stack local", "address of
  something that holds a stack address" (via `&p` and deref), and "a struct that
  somewhere contains one". The bit cannot be used for a richer rule as is.
* The return gate uses the function's declared return type, but the global-sink
  gate does not, so `gh = h` is checked even though nothing is returned.
* Taint data is a flat byte array reset for each function; there is no
  inter-procedural summary.

# Part 2: the model being implemented (Stage 3.5-B)

Approved design. Sections marked **implemented** are filled in as each step
lands; anything not marked is still a plan. This is a conservative, flow-
insensitive analysis. It is not memory safety: raw pointers stay raw.

## What a mark means

Each local variable id carries a small bit set, computed to a fixed point per
function (marks only grow):

| Bit | Name | Meaning |
|---|---|---|
| 0 | LOCAL | may hold, or lead to, the address of a local of this frame |
| 1 | OUT | may hold a pointer into memory that outlives the frame: a pointer parameter, a global pointer, `&global`, or something read through those |
| 2 | ADDRTAKEN | a local with pointers in its type whose address is taken somewhere |
| 4-7 | PARAM0-3 | may hold the value of parameter *i* (used by function summaries) |

`null`, `new` results and `&heap` carry no mark. A pointer variable's own
lifetime and its target's lifetime are different things: the mark describes the
target.

## Where a pointer may go

| Value | Local var / field / element | Return value | Global | Heap object | Through a pointer parameter or global pointer |
|---|---|---|---|---|---|
| address of a local (LOCAL) | yes, marks the variable | **E0120** | **E0120** | accepted (unsound), marks the pointer variable | **E0120** |
| OUT value (param referent, global) | yes | yes | yes | yes | yes |
| heap / null | yes | yes | yes | yes | yes |

## Rules

1. Sinks reject LOCAL: `return`, a store whose place is rooted in a global, and
   a store through a pointer that is OUT (a parameter, a global pointer, or
   anything read through one). Memory reachable from those outlives the frame.
2. A store of a LOCAL value through a pointer that points to a local (LOCAL)
   marks every ADDRTAKEN variable and the pointer's own root variable, since it
   cannot be known which local was written. Over-approximate, never under.
3. A store through a heap pointer held in a local marks that local, so
   returning or storing the pointer is rejected. Other aliases of the same heap
   object are not followed (unsound, documented).
4. Marks are per whole variable, not per field or element. `h.p = &x;
   h.p = null; return h;` is rejected (documented false positive). Clearing marks
   on a later `null` is unsound for loops, branches and aliases and is not done.
5. Calls: a call's result is marked by its arguments when the result type holds
   a pointer. Function summaries add: if a callee stores parameter *i* into a
   global or through another pointer parameter (transitively, fixed point over
   the whole program, recursion included), then passing a LOCAL value for that
   parameter is E0120 at the call, and a store into another argument's referent
   marks that argument's root variable. There are no function pointers, so every
   call is known.
6. The mark byte must not lose information on a copy: assignment, struct copy
   and array copy of a marked value mark the target.

## Diagnostics

E0120 ("invalid address-of" title) at the offending value, with one message per
sink. No new code.

## Deliberately not detected

* A pointer to a block-scoped local used after its block ends. Slots of finished
  blocks are reused, so this reads another variable's data.
* Use after `delete`, and aliases of heap objects.
* A store whose target depends on a runtime choice among pointer parameters
  (`t = a; if (c) { t = b; } *t = &x;` is rejected only because both are OUT).
* A callee that retains a pointer in memory the caller later reads through a
  separate route, unless each store individually reaches a global or a
  parameter's referent.
* Per-field precision (see rule 4).

## Implementation steps

1. Marks become a word; add OUT and ADDRTAKEN; rules 1-4 and 6 (**not yet
   implemented**).
2. Function summaries (rule 5) (**not yet implemented**).
