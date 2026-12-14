# Stage 3 test matrix — structs, arrays, heap, pointers

Status: **plan only.** Nothing in `tests/`, `compiler/` or `runtime/` was changed to
produce this document. Every fixture below is a *proposal*: copy the `.ast` file and
the expectation files into the directory named in its heading and the existing runner
will pick it up (see §1 for exactly why).

Written against the stage-2 tree. At the time of writing `build/astra.exe` still
rejects every stage-3 construct (measurements in §2), so this matrix is deliberately
independent of the implementation: it fixes the **observable contract**, and §3 lists
the one thing that cannot be independent — the syntax spellings the fixtures encode.

---

## 0. Reading order

| § | What it answers |
|---|-----------------|
| 1 | How the current runner discovers and judges a test; what a new test must ship; three landmines fixtures silently depend on |
| 2 | What today's compiler does with stage-3 syntax (measured, not assumed) |
| 3 | Syntax assumptions the fixtures encode, and the conversion table if stage 3 picks different spellings |
| 4 | Runtime contract stage 3 must define: panic classes and exit codes |
| 5 | The 26 test cases, with complete sources and expected output |
| 6 | The one layout decision that changes expected numbers (`Bool`/`Char` width) |
| 7 | Every place the runner is insufficient, with the smallest fix |
| 8 | Regression risk in the existing 22 tests, ranked |
| 9 | What "stage 3 done" means as a number |
| A | Stage-3 scaffolding already present in the tree |
| B | Fixture hygiene rules for this codebase |

---

## 1. Audit of the current test infrastructure

### 1.1 Discovery

`tests/run_tests.sh` is a single 148-line bash script. It `cd`s to the repo root,
requires `build/astra.exe`, and then runs four hardcoded loops. There is **no**
recursive walk, no manifest, no test-name filter, and no parallelism. Discovery is
purely "glob one directory for `*.ast`", and a `.ast` file is only *considered* if a
sibling marker file exists:

| Section | Glob | Marker required to be considered | If marker is missing |
|---|---|---|---|
| `tests/run` | `tests/run/*.ast` | `<name>.expected` | file is **silently skipped** |
| `tests/runtime` | `tests/runtime/*.ast` | `<name>.exit` | file is **silently skipped** |
| `tests/warnings` | `tests/warnings/*.ast` | `<name>.expected_warn` | file is **silently skipped** |
| `tests/diagnostics` | `tests/diagnostics/*.ast` | `<name>.expected_err` | file is **silently skipped** |

The glob is non-recursive, so subdirectories under `tests/run/` are invisible.

### 1.2 What is compared

| Section | Command run | Exit code assertion | stdout assertion | stderr assertion |
|---|---|---|---|---|
| `run` | `astra run <f>` | must be **0** (any non-zero = FAIL) | **exact** vs `.expected` | exact vs `.expected_stderr` *only if that file exists*; otherwise stderr is **ignored entirely** |
| `runtime` | `astra run <f>` | **exact** vs `.exit` | exact vs `.expected` *if present* | exact vs `.expected_stderr` *if present* |
| `warnings` | `astra check <f>` | must be **0** | n/a (stdout+stderr merged with `2>&1`) | the **first line** of `.expected_warn` must appear as a literal substring (`grep -qF`) |
| `diagnostics` | `astra check <f>` | must be **1** (exactly) | n/a (merged `2>&1`) | the **first line** of `.expected_err` must appear as a literal substring (`grep -qF`) |

Three details that matter a lot for stage 3:

1. **stdout is line-shifted.** Both `run_one` and `runtime_one` do
   `out="$(printf '%s\n' "$out" | tail -n +2)"` — they throw away the *first line* of
   the program's combined stdout. That line is normally the build banner,
   `built build\<name>.exe`, which `astra run` prints before running anything.
2. **Comparisons are exact strings**, after `$(...)` strips trailing newlines, so a
   `.expected` file may or may not end with a newline. Extra blank lines are a
   mismatch.
3. **Diagnostics go to stdout, not stderr.** `astra check tests/diagnostics/type_mismatch.ast`
   writes the whole error block to **stdout** and leaves stderr empty; the runner hides
   this with `2>&1`. Any fixture or tooling that assumes "errors are on stderr" is wrong
   for this compiler today.

Exit codes used by the compiler itself: `0` = ok, `1` = compile error or bad
invocation, `3` = nasm/link failure (documented in `docs/COMPILER_ARCHITECTURE.md`),
`101` = runtime panic (`astra_div_zero` / `astra_panic`).

### 1.3 What a new test must ship

* `run`: `<name>.ast` **and** `<name>.expected`; optional `<name>.expected_stderr`.
  Program must exit 0. First line of program output is discarded, so the file must
  print at least one line (an empty `.expected` works only if the program prints
  exactly *nothing*, because the shift leaves an empty string rather than a blank line).
* `runtime`: `<name>.ast` **and** `<name>.exit` (decimal, no newline required — it is
  string-compared, so `101` not `101\n`); optional `.expected`, `.expected_stderr`.
* `warnings`: `<name>.ast` + `<name>.expected_warn` where line 1 is the literal text to
  find, e.g. `warning[W0001]: unused variable`.
* `diagnostics`: `<name>.ast` + `<name>.expected_err` where line 1 is the literal text
  to find, e.g. `error[E0101]: type mismatch`.

Names must be **unique per basename across all sections**, because every build writes
`build/<basename>.exe`; `tests/run/foo.ast` and `tests/runtime/foo.ast` would share an
artifact and an `.astra-artifacts.txt` entry.

### 1.4 Landmines: things fixtures depend on without saying so

These are not hypothetical — they are live bugs in the runner's assumptions, and every
stage-3 fixture has to work around them until §7 lands.

**L1 — the `tail -n +2` shift is tied to the banner's existence and position.**
`astra run` prints *warnings before the banner*. Observed:

```
$ build/astra.exe run tests/warnings/unused_var.ast 2>/dev/null
warning[W0001]: unused variable
  --> tests/warnings/unused_var.ast:2:9
   |
 2 |     Int unused = 5;
   |         ^^^^^^ prefix the name with '_' if it is intentional
built build\unused_var.exe
hi
```

The runner strips only the first of those seven lines, so five warning lines plus the
banner are compared against `.expected` and the test fails with a diff that looks
nothing like the bug. Consequence: **any future test whose program has an unused
local cannot pass in `tests/run` or `tests/runtime`.** Stage 3 fixtures must avoid
unused locals (this document uses `_`-prefixed names where a variable is genuinely
unused, since `W0001` is suppressed for those).

**L2 — a missing or misspelled marker file silently disables a test.** `[ -f "$exp" ] && run_one`
means `struct_copy.ast` + `struct_copy.expecteds` (typo) is reported as *nothing*: the
suite stays green and the case is unrun. This is the single easiest way to ship a stage-3
"tested" feature with zero tests.

**L3 — `warnings` and `diagnostics` only match a substring of line 1.** A fixture that
says `error[E0101]: type mismatch` passes even if the compiler emitted that error at the
wrong line and column, emitted it four times, or emitted it alongside twenty cascaded
`E0100`s. For stage 3 — where the whole point of several tests is *where* and *which*
diagnostic fires — this is the weakest link in the harness.

### 1.5 Real output of `bash tests/run_tests.sh --verbose`

Verbatim, on this tree, before any change:

```
== run tests ==
ok   arithmetic
ok   bools
ok   div_neg
ok   eprint
ok   float_neg
ok   floats
ok   functions
ok   hello
ok   loops
ok   multi_calls
ok   nested_expr
ok   recursion
== runtime tests ==
ok   runtime/div_zero
ok   runtime/mod_zero
== warnings ==
ok   warn/unused_var
== diagnostics ==
ok   diag/bad_syntax
ok   diag/break_outside
ok   diag/const_reassign
ok   diag/continue_outside
ok   diag/type_mismatch
ok   diag/undefined_fn
ok   diag/undefined_var

passed: 22   failed: 0
```

22 = 12 `run` + 2 `runtime` + 1 `warnings` + 7 `diagnostics`. Baseline confirmed.

### 1.6 Dead directories

`tests/lexer`, `tests/parser`, `tests/semantic`, `tests/codegen`, `tests/integration`
exist and are **empty**. They are not wired into `run_tests.sh`, so anything placed in
them will never run. `tests/codegen` is the interesting one — see gap G7 in §7, because
the only way to test an alignment-sensitive instruction choice (`movdqu` vs `movdqa`) is
to inspect `build/<name>.asm`, which no section currently does.

---

## 2. What today's compiler does with stage-3 syntax (measured)

Run on a scratch path, not in the repo:

```astra
struct Point { Int x; Int y; }
process main() -> Void { Point p = Point(); p.x = 1; io.println(p.x); }
```
```
error[E0300]: not implemented in this build
  --> ...:2:1
   |
 2 | struct Point {
   | ^^^^^^ structs are not implemented yet (planned: stage 4)
error[E0100]: syntax error
  --> ...:7:11
   |
 7 |     Point p = Point();
   |           ^ expected ';'
error: could not compile ... due to 2 previous errors
```

```astra
Int[4] a = 0;   a[0] = 7;
```
→ `E0100` at the `[` ("expected an identifier"), then a cascade that hits the 20-error
cap and reports "21 previous errors".

```astra
Int* p = &x;    Int y = *x;    Int* q = null;
```
→ `E0100` at the `*` ("expected an identifier") and at the unary `*` / `&`
("expected an expression"). `null` is not a lexer keyword at all.

So today: `struct` is lexed as `TT_STRUCT` and rejected with `E0300` whose note says
*"planned: stage 4"* — which contradicts `docs/ROADMAP.md`, where aggregates are
**stage 3** and classes are stage 4. Worth fixing while the message is fresh, because
`E0300`'s note is the first thing an early user reads.

Also relevant: `io.println` works **without** `#use std.io` (the directive is
decorative for `std.io`), so fixtures do not strictly need it. They include it anyway
to match the existing 22.

---

## 3. Syntax assumptions the fixtures encode

A test plan cannot dodge this: the `.ast` sources have to be spelled *some* way. The
choices below are the smallest extensions consistent with the existing language
(type-first declarations, C-like operators, `TT_LBRACKET`/`TT_STAR`/`TT_AMP`/`TT_DOT`
already exist as tokens). **If stage 3 picks a different spelling, only the fixtures'
declaration lines change** — the assertions and expected output do not.

| # | Assumption | Encoded by the fixtures | If stage 3 differs |
|---|---|---|---|
| A1 | Struct declaration | `struct Name { Type field; ... }`, fields semicolon-terminated, no `;` after `}` | `type Name { }`, or trailing `;` — edit the declaration lines only |
| A2 | Declaration without initialiser zero-fills (spec §3) | `Point p;` is all-zeroes | if a constructor is required, add `Point()`/`Point{0,0}` per site |
| A3 | Fixed array, type-first | `Int[4] a;` | C-style `Int a[4];` — mechanical rewrite of `T[n] name` → `T name[n]` |
| A4 | Pointers | `Int* p;` `&x` `*p` `p + i` (scaled by `sizeof(elem)`) `p == null` | if `null` is not a literal, use `0`; if pointer arithmetic is absent, the two `*(q + 1)` lines in T12/T13 become `q[1]` |
| A5 | Heap | `alloc(Int bytes) -> T*` (16-byte aligned, zeroed, **null on failure**), `free(T*)` (no-op on null) | `astra_alloc`/`astra_free`, `mem.alloc`/`mem.free`, or `new T` / `new T[n]` — see the table under §3.1 |
| A6 | Size introspection | `sizeof(T)` and `sizeof(T[n])` → `Int` | without any size primitive, T6 only (see §6 and gap G8) |
| A7 | Casts | `(Int*)(raw + 1)` | without casts, T15/T16 are unreachable — see §5.6 note and gap G8 |
| A8 | Distinct panic exit codes | `102` index OOB, `103` null deref, `104` allocation failure (see §4) | if all panics stay `101`, T17–T19 still work but can no longer prove *which* panic fired; message text must then be exact (it is — `.expected_stderr` is an exact compare) |

### 3.1 If A5 is spelled differently

The runtime already exports a stable ABI (`docs/STANDARD_LIBRARY.md`):
`astra_alloc(rcx = bytes) -> rax` (16-byte aligned, **zeroed, or 0**) and
`astra_free(rcx = ptr)`. The fixtures assume the language surfaces exactly that pair as
`alloc`/`free`, because it is the smallest possible surface and it makes size explicit
(which the OOM and misalignment cases need). Three plausible alternatives, all
mechanically convertible (`alloc(n)` → `astra_alloc(n)` is a rename; `new Int` needs
`sizeof` internally and cannot express a raw byte count, so T14/T15 would need a
size-taking form anyway).

---

## 4. Runtime contract stage 3 must define

`docs/LANGUAGE_SPEC.md` documents exactly one panic: integer `/` or `%` by zero →
`astra: division by zero` on stderr, exit **101**. Stage 3 adds at least three more
failure modes and they must not collide, or every test in `tests/runtime` becomes a
test of "something went wrong", not "this went wrong".

| Class | Message (stderr, single line) | Exit | Existing? |
|---|---|---|---|
| integer div/mod by zero | `astra: division by zero` | 101 | **yes** — two tests pin it, do not change |
| generic panic | `astra: runtime panic` | 101 | yes (`astra_panic`, 23-byte literal) |
| array index out of bounds | `astra: index out of bounds` | **102** (proposed) | no |
| null pointer dereference | `astra: null pointer dereference` | **103** (proposed) | no |
| allocation failure (if panicking) | `astra: allocation failed` | **104** (proposed) | no |

Cheapest implementation: generalise `astra_panic` to take `(rcx = msg ptr, rdx = len,
r8 = code)` and `ExitProcess(r8)`, keeping the existing zero-arg entry point so
`astra_div_zero` and the current 101 tests are untouched.

**Design note on OOM.** The documented ABI says `astra_alloc` returns **0** on failure,
and that is the better contract to test: it makes allocation failure *handleable* in the
language (`if (p == null) { ... } else { ... }`) instead of fatal. T14 asserts the
null-return contract; T20 asserts the panic variant and should be deleted if the
implementation returns null. You cannot ship both.

**Null dereference** must be *checked* (compare against 0 before the load) rather than
left to the CPU. Unchecked, a null deref exits with the Windows NTSTATUS
`0xC0000005` = **3221225477**, which is indistinguishable from a codegen bug, an
unaligned `movaps` fault, or a bad `free`. A checked deref gives 103 and a message.

---

## 5. The matrix

26 cases. `Deps` refers to §3's assumptions. "Needs" marks cases that are blocked on
language surface that does not exist in any form yet (A6, A7).

### 5.0 Index

| ID | File | Section | Proves | Deps |
|----|------|---------|--------|------|
| T1 | `struct_decl.ast` | run | declaration parses, storage allocated, zero-init of fields | A1 A2 |
| T2 | `struct_field_rw.ast` | run | field read/write for all five value types, field `+=`, field in expression | A1 A2 |
| T3 | `struct_nested.ast` | run | nested struct layout, dotted path, nested member copy | A1 A2 |
| T4 | `struct_copy_value.ast` | run | copy on init, on assignment, on argument passing, on array element assignment — no aliasing | A1–A3 |
| T5 | `struct_return.ast` | run | return by value, 16-byte (rax:rdx) and 24-byte (hidden pointer) structs, identity through param+return | A1 |
| T6 | `struct_size_align.ast` | run | `sizeof` of structs with padding, of primitives, of arrays | A1 A6 |
| T7 | `struct_stride.ast` | run | array-of-struct stride (16- and 24-byte elements) without `sizeof` | A1 A3 |
| T8 | `arr_decl.ast` | run | fixed arrays of Int/Float/Bool, length 1, zero-init | A3 |
| T9 | `arr_index_rw.ast` | run | read/write with literal, variable and computed index; element `+=`; boundary indices 0 and n-1 | A3 |
| T10 | `arr_of_structs.ast` | run | `arr[i].field` read/write, array element struct copy is a value copy | A1 A3 |
| T11 | `agg_globals.ast` | run | `global` struct and `global` array: static storage, zero-init, RIP-relative field/element access | A1 A2 A3 |
| T12 | `heap_alloc.ast` | run | `alloc` returns non-null, zeroed memory; store/load; pointer arithmetic scales by element size | A4 A5 |
| T13 | `heap_free.ast` | run | `free` releases without corrupting neighbouring blocks; `free(null)` is a no-op | A4 A5 |
| T14 | `alloc_fail.ast` | run | OOM returns null and is **handleable** in source | A4 A5 |
| T15 | `struct_with_array.ast` | run | struct field of array type, `h.v[i]` path, `sizeof` of the whole struct | A1 A3 A6 |
| T16 | `misaligned_scalar.ast` | run | odd-address Int/Float/Char load+store does not fault | A4 A5 A7 |
| T17 | `misaligned_struct_copy.ast` | run | 16-byte struct copy at an odd address (must not use `movdqa`/`movaps`) | A4 A5 A7 |
| T18 | `arr_oob_neg.ast` | runtime | negative index → 102, message, no partial garbage | A3 A8 |
| T19 | `arr_oob_high.ast` | runtime | index == length → 102; index == length-1 is legal | A3 A8 |
| T20 | `alloc_fail_panic.ast` | runtime | *(alternative contract)* OOM panics → 104 | A5 A8 |
| T21 | `null_deref.ast` | runtime | null deref → 103, checked not faulted | A4 A8 |
| T22 | `deref_non_ptr.ast` | diagnostics | `*int` rejected at compile time | — |
| T23 | `ptr_type_mismatch.ast` | diagnostics | `Float* = &Int` rejected | — |
| T24 | `struct_unknown_field.ast` | diagnostics | `p.z` rejected | A1 |
| T25 | `array_size_invalid.ast` | diagnostics | `Int[0]` rejected | A3 |
| T26 | `agg_frame_overflow.ast` | diagnostics | oversized stack aggregate is a diagnostic, not a stack overflow | A3 |

Ordering advice: land T1–T5 first (they define the semantics everything else assumes),
then T8/T9/T10, then T7/T15, then T11/T12/T13/T14, then the diagnostics block, and
T6/T16/T17 last because they depend on surface (A6/A7) that stage 3 may not reach.

---

### 5.1 Struct declaration and field access

#### T1 — `struct_decl.ast`

`tests/run/struct_decl.ast`

```astra
#use std.io

// A declaration without an initialiser must zero the whole object (spec §3).
struct Point {
    Int x;
    Int y;
}

process main() -> Void {
    Point p;
    io.println(p.x);
    io.println(p.y);
}
```

`tests/run/struct_decl.expected`

```
0
0
```

exit 0, no `.expected_stderr`.

---

#### T2 — `struct_field_rw.ast`

`tests/run/struct_field_rw.ast`

```astra
#use std.io

// Every value type as a field, written then read back, plus a field used in a
// compound assignment and in an arithmetic expression.
struct Rec {
    Int id;
    Float score;
    Bool active;
    Char grade;
    String name;
}

process main() -> Void {
    Rec r;
    r.id = 42;
    r.score = 1.5;
    r.active = true;
    r.grade = 'B';
    r.name = "astra";

    io.println(r.id);
    io.println(r.score);
    io.println(r.active);
    io.println(r.grade);
    io.println(r.name);

    r.id += 8;
    io.println(r.id);
    io.println(r.score * 2.0);
}
```

`tests/run/struct_field_rw.expected`

```
42
1.5
true
B
astra
50
3.0
```

Why the values matter: `B` proves `Char` is stored as a byte and printed as a char, not
as `66`; `true` proves `Bool` printing did not regress when `Bool` became 1 byte inside
a struct; `3.0` pins the float formatter's integral-with-`.0` rule from inside a
field expression.

---

#### T3 — `struct_nested.ast`

`tests/run/struct_nested.ast`

```astra
#use std.io

struct Inner {
    Int a;
    Int b;
}

struct Outer {
    Inner in;
    Int tag;
}

process main() -> Void {
    Outer o;
    o.in.a = 1;
    o.in.b = 2;
    o.tag = 3;

    io.println(o.in.a);
    io.println(o.in.b);
    io.println(o.tag);
    io.println(o.in.a + o.in.b + o.tag);

    // Copying a nested struct member out must copy, not alias.
    Inner c = o.in;
    c.a = 99;
    io.println(o.in.a);
    io.println(c.a);

    // Writing through a deeply nested path must not disturb siblings.
    o.in.b = 20;
    io.println(o.in.b);
    io.println(o.tag);
}
```

`tests/run/struct_nested.expected`

```
1
2
3
6
1
99
20
3
```

---

#### T4 — `struct_copy_value.ast`

`tests/run/struct_copy_value.ast`

```astra
#use std.io

// Value semantics in all four places a copy can happen: initialisation,
// assignment, argument passing, and array element assignment.
struct Vec2 {
    Int x;
    Int y;
}

process bump(Vec2 v) -> Int {
    v.x = v.x + 100;
    return v.x;
}

process main() -> Void {
    Vec2 a;
    a.x = 1;
    a.y = 2;

    Vec2 b = a;            // copy on init
    b.x = 50;
    io.println(a.x);       // 1
    io.println(b.x);       // 50

    Vec2 c;
    c = a;                 // copy on assignment
    c.y = 7;
    io.println(a.y);       // 2
    io.println(c.y);       // 7

    io.println(bump(a));   // 101
    io.println(a.x);       // 1 -- the callee mutated its own copy

    Vec2[3] arr;
    arr[0] = a;
    arr[1] = arr[0];
    arr[1].x = 9;
    io.println(arr[0].x);  // 1
    io.println(arr[1].x);  // 9
}
```

`tests/run/struct_copy_value.expected`

```
1
50
2
7
101
1
1
9
```

This is the highest-value test in the matrix. Under the Microsoft x64 ABI an aggregate
whose size is not 1/2/4/8 is passed **by reference**, so a naive `process bump(Vec2 v)`
hands the callee the caller's address and `v.x = v.x + 100` corrupts `a`. The
`io.println(a.x)` after the call is what catches it; without that line the test would
pass on a completely broken implementation.

---

#### T5 — `struct_return.ast`

`tests/run/struct_return.ast`

```astra
#use std.io

// Two sizes: 16 bytes (returned in rax:rdx) and 24 bytes (returned through a
// hidden pointer, which the caller must allocate).
struct Pair {
    Int a;
    Int b;
}

struct Triple {
    Int a;
    Int b;
    Int c;
}

process mk_pair(Int n) -> Pair {
    Pair p;
    p.a = n;
    p.b = n * 2;
    return p;
}

process mk_triple(Int n) -> Triple {
    Triple t;
    t.a = n;
    t.b = n + 1;
    t.c = n + 2;
    return t;
}

process sum_pair(Pair p) -> Int {
    return p.a + p.b;
}

process pass_through(Pair p) -> Pair {
    return p;
}

process main() -> Void {
    Pair p = mk_pair(5);
    io.println(p.a);
    io.println(p.b);
    io.println(sum_pair(p));

    Triple t = mk_triple(7);
    io.println(t.a);
    io.println(t.b);
    io.println(t.c);
    io.println(t.a + t.b + t.c);

    Pair q = pass_through(p);
    io.println(q.b - q.a);
}
```

`tests/run/struct_return.expected`

```
5
10
15
7
8
9
24
5
```

`pass_through` is the identity path: param by value in, return by value out, no local
copy in between — the one place a lazy implementation aliases the caller's storage.
Treat this as stretch if return-by-value is not in the first cut; if it is cut,
`struct_return.ast` becomes a `diagnostics` case asserting `E0300`, so the decision is
recorded either way.

---

#### T15 — `struct_with_array.ast`

`tests/run/struct_with_array.ast`

```astra
#use std.io

// An aggregate inside an aggregate: the array must be laid out inline, not as a
// pointer, and the field offset must account for the array's full size.
struct Hist {
    Int[3] v;
    Int n;
}

process main() -> Void {
    Hist h;
    h.v[0] = 1;
    h.v[1] = 2;
    h.v[2] = 3;
    h.n = 3;

    io.println(h.v[0]);
    io.println(h.v[2]);
    io.println(h.n);

    Int i = 0;
    Int total = 0;
    while (i < h.n) {
        total += h.v[i];
        i += 1;
    }
    io.println(total);
    io.println(sizeof(Hist));
}
```

`tests/run/struct_with_array.expected`

```
1
3
3
6
32
```

`sizeof(Hist)` = 3×8 + 8 = 32 under either layout option in §6 (arrays of `Int` are
unaffected by the `Bool`/`Char` width question), which is why one sizeof assertion
survives as a check that `n` sits at offset 24 and not offset 8.

---

### 5.2 Arrays

#### T8 — `arr_decl.ast`

`tests/run/arr_decl.ast`

```astra
#use std.io

process main() -> Void {
    Int[4] a;
    a[0] = 10;
    a[1] = 20;
    a[2] = 30;
    a[3] = 40;
    io.println(a[0]);
    io.println(a[3]);
    io.println(a[0] + a[1] + a[2] + a[3]);
    io.println(a[1] * 2);

    // declaration alone must zero-fill
    Int[2] b;
    io.println(b[0]);
    io.println(b[1]);

    // Float elements are 8 bytes, not 4
    Float[3] f;
    f[1] = 2.5;
    io.println(f[0]);
    io.println(f[1]);
    io.println(f[2]);

    Bool[2] bs;
    io.println(bs[0]);

    // length 1 is the smallest legal size
    Int[1] one;
    one[0] = 5;
    io.println(one[0]);
}
```

`tests/run/arr_decl.expected`

```
10
40
100
40
0
0
0.0
2.5
0.0
false
5
```

`f[0]` printing `0.0` (not `0`) is the assertion that a zeroed `Float` slot is read as
a float and formatted as one.

---

#### T9 — `arr_index_rw.ast`

`tests/run/arr_index_rw.ast`

```astra
#use std.io

process main() -> Void {
    Int[5] a;

    Int i = 0;
    while (i < 5) {
        a[i] = i * i;
        i += 1;
    }
    for (Int j = 0; j < 5; j += 1) {
        io.println(a[j]);
    }

    // element compound assignment
    a[4] += 1;
    io.println(a[4]);

    // variable index, then computed index
    Int k = 3;
    io.println(a[k]);
    a[k] = a[k - 1] + 100;
    io.println(a[3]);
    io.println(a[k * 2 - 5]);

    // Char and Bool element arrays
    Char[3] cs;
    cs[0] = 'a';
    cs[1] = 'b';
    cs[2] = 'c';
    io.println(cs[2]);
    cs[1] = 'z';
    io.println(cs[0]);
    io.println(cs[1]);

    Bool[2] bs;
    bs[0] = true;
    io.println(bs[1]);
}
```

`tests/run/arr_index_rw.expected`

```
0
1
4
9
16
17
9
104
1
c
a
z
false
```

`a[k * 2 - 5]` is `a[1]` = 1: it proves the index expression is evaluated, not just
copied from a variable, and that the multiply/add inside `[]` uses the right precedence.

---

#### T10 — `arr_of_structs.ast`

`tests/run/arr_of_structs.ast`

```astra
#use std.io

struct Item {
    Int id;
    Int qty;
}

process main() -> Void {
    Item[4] xs;
    Int i = 0;
    while (i < 4) {
        xs[i].id = i;
        xs[i].qty = i * 2;
        i += 1;
    }

    for (Int j = 0; j < 4; j += 1) {
        io.println(xs[j].id);
        io.println(xs[j].qty);
    }

    io.println(xs[2].qty);
    xs[3].qty = 100;
    io.println(xs[3].qty);

    // Array element assignment between aggregates is a value copy.
    Item[2] ys;
    ys[0] = xs[1];
    ys[0].qty = 9;
    io.println(xs[1].qty);
    io.println(ys[0].id);
}
```

`tests/run/arr_of_structs.expected`

```
0
0
1
2
2
4
3
6
4
100
2
1
```

#### T7 — `struct_stride.ast`

`tests/run/struct_stride.ast`

```astra
#use std.io

// Stride check that needs no sizeof: neighbouring elements must not overlap,
// for 16-byte and 24-byte element sizes.
struct P {
    Int tag;
    Int val;
}

struct Q {
    Int a;
    Int b;
    Int c;
}

process main() -> Void {
    P[3] a;
    Int i = 0;
    while (i < 3) {
        a[i].tag = i;
        a[i].val = i * 10;
        i += 1;
    }
    io.println(a[0].tag);
    io.println(a[0].val);
    io.println(a[1].tag);
    io.println(a[1].val);
    io.println(a[2].tag);
    io.println(a[2].val);

    a[1].val = 77;
    io.println(a[0].val);
    io.println(a[2].val);

    Q[3] qs;
    qs[0].c = 1;
    qs[1].a = 2;
    qs[2].b = 3;
    io.println(qs[0].c);
    io.println(qs[1].a);
    io.println(qs[2].b);
}
```

`tests/run/struct_stride.expected`

```
0
0
1
10
2
20
0
20
1
2
3
```

This is the test that catches a stride computed as `sizeof(field)` instead of
`sizeof(struct)`: with a 16-byte struct and an 8-byte stride, `a[1].val = 77` lands on
`a[0]`'s second word and `io.println(a[0].val)` prints `77`.

#### T11 — `agg_globals.ast`

`tests/run/agg_globals.ast`

```astra
#use std.io

// Aggregates in static storage: the layout must be resolvable at link time, the
// objects must be zero-initialised without an initialiser, and mutation must go
// through the same .data symbol the printer reads.
struct Cfg {
    Int w;
    Int h;
}

global Cfg cfg;
global Int[8] table;

process bump() -> Void {
    cfg.w += 1;
    table[3] += 2;
}

process main() -> Void {
    io.println(cfg.w);
    io.println(table[3]);

    cfg.w = 4;
    cfg.h = 5;
    table[3] = 10;

    bump();
    bump();

    io.println(cfg.w);
    io.println(cfg.h);
    io.println(table[3]);
    io.println(cfg.w + cfg.h);
}
```

`tests/run/agg_globals.expected`

```
0
0
6
5
14
11
```

`bump()` deliberately has no `return` statement: a `Void` process falling off its end
must stay legal now that the return path also has to deal with aggregate locals. This
fixture needs no `sizeof` — `Int` and `Float` globals are already covered by stage 2, and
the struct/array placement is what is new here.

---

### 5.3 Size and alignment

#### T6 — `struct_size_align.ast` (needs A6 `sizeof`)

`tests/run/struct_size_align.ast`

```astra
#use std.io

// Layout assertions. Numbers below are "Layout A" from §6: Bool and Char are one
// byte, every field sits at its natural offset, the struct is padded to its own
// alignment.
struct S1 { Bool a; Bool b; }        // off 0,1  size 2   align 1
struct S2 { Bool a; Int b; }         // off 0,8  size 16  align 8
struct S3 { Int a; Bool b; Char c; } // off 0,8,9 size 16 align 8
struct S4 { Char c; Int i; Char d; } // off 0,8,16 size 24 align 8
struct S5 { Int x; Int y; Int z; }   // off 0,8,16 size 24 align 8
struct S6 { Float f; Int i; }        // off 0,8  size 16  align 8

process main() -> Void {
    io.println(sizeof(Int));
    io.println(sizeof(Float));
    io.println(sizeof(Bool));
    io.println(sizeof(Char));
    io.println(sizeof(S1));
    io.println(sizeof(S2));
    io.println(sizeof(S3));
    io.println(sizeof(S4));
    io.println(sizeof(S5));
    io.println(sizeof(S6));
    io.println(sizeof(Int[4]));
    io.println(sizeof(S5[2]));
    io.println(sizeof(S1[3]));
}
```

`tests/run/struct_size_align.expected` (Layout A)

```
8
8
1
1
2
16
16
24
24
16
32
48
6
```

For Layout B (8-byte `Bool`/`Char`, which is what `compiler/type.asm` currently
registers) the same file expects:

```
8
8
8
8
16
16
24
24
24
16
32
48
48
```

Pick one *before* writing the expected file, and write the choice into
`docs/LANGUAGE_SPEC.md` §2 — see §6.

---

### 5.4 Heap

#### T12 — `heap_alloc.ast`

`tests/run/heap_alloc.ast`

```astra
#use std.io

process main() -> Void {
    Int* p = alloc(8);
    io.println(p == null);   // false: 8 bytes must succeed
    io.println(*p);          // 0: astra_alloc zeroes the block
    *p = 42;
    io.println(*p);

    // Pointer arithmetic must scale by sizeof(Int); if it scaled by bytes the
    // second store would overwrite the first and *q would stop being 111.
    Int* q = alloc(16);
    *q = 111;
    *(q + 1) = 222;
    io.println(*q);
    io.println(*(q + 1));

    free(q);
    free(p);
    io.println("done");
}
```

`tests/run/heap_alloc.expected`

```
false
0
42
111
222
done
```

#### T13 — `heap_free.ast`

`tests/run/heap_free.ast`

```astra
#use std.io

process main() -> Void {
    Int* a = alloc(8);
    Int* b = alloc(8);
    Int* c = alloc(8);
    *a = 1;
    *b = 2;
    *c = 3;
    io.println(*a + *b + *c);

    // Freeing the middle block must not disturb its neighbours.
    free(b);
    io.println(*a);
    io.println(*c);

    // The freed block may be reused; the survivors must still be intact.
    Int* d = alloc(8);
    *d = 4;
    io.println(*d);
    io.println(*a);
    io.println(*c);

    // free(null) is a documented no-op (runtime checks before HeapFree).
    b = null;
    free(b);

    free(a);
    free(c);
    free(d);
    io.println("done");
}
```

`tests/run/heap_free.expected`

```
6
1
3
4
1
3
done
```

Reading `*a` and `*c` after `free(b)` is a use-after-free *canary*, not a proof: a
heap that corrupts on free usually takes out the adjacent header and the next `alloc`
returns the same block twice. The `*d = 4` / re-read pair is what makes the corruption
visible. Do not add a double-free test — Windows heap behaviour there is
non-deterministic and the runtime would need a check to make it testable, which is out
of scope.

#### T14 — `alloc_fail.ast`

`tests/run/alloc_fail.ast`

```astra
#use std.io

// astra_alloc returns 0 when HeapAlloc fails (STANDARD_LIBRARY.md, stable ABI).
// Requesting INT64_MAX bytes is the only deterministic way to fail without a
// mock allocator: the request is arithmetically impossible to satisfy.
process main() -> Void {
    Int* huge = alloc(9223372036854775807);
    if (huge == null) {
        io.println("alloc failed");
    } else {
        io.println("alloc ok");
        free(huge);
    }

    // The heap must still work after a failed request.
    Int* ok = alloc(16);
    io.println(ok == null);
    free(ok);
    io.println("done");
}
```

`tests/run/alloc_fail.expected`

```
alloc failed
false
done
```

This is the case the brief worried about ("no way to test that an allocation failure is
handled"). It is testable **today**, with no runner change, *provided* OOM returns null
instead of panicking — which is what the runtime ABI already does. If stage 3 chooses
to panic instead, use T20 and delete this one; do not ship both, because they are
mutually exclusive contracts.

#### T20 — `alloc_fail_panic.ast` (alternative contract)

`tests/runtime/alloc_fail_panic.ast`

```astra
#use std.io

process main() -> Void {
    io.println("start");
    Int* p = alloc(9223372036854775807);
    io.println("unreachable");
}
```

`tests/runtime/alloc_fail_panic.expected`

```
start
```
`tests/runtime/alloc_fail_panic.expected_stderr`

```
astra: allocation failed
```
`tests/runtime/alloc_fail_panic.exit`

```
104
```

---

### 5.5 Misaligned access

x86-64 tolerates unaligned scalar loads, so "misaligned" tests are really tests of
*instruction choice*: `mov`/`movq`/`movdqu` are safe at any address, `movdqa`/`movaps`
fault with `0xC0000005` (exit 3221225477) on an address that is not 16-byte aligned.
Stage 3 is the first stage that copies aggregates, and a 16-byte struct copy is exactly
the shape a backend is tempted to emit with `movdqa`.

Both fixtures need a cast (A7) to manufacture an odd address. If stage 3 ships without
casts, they are unreachable — record that as a deliberate gap rather than deleting
them silently, because the alternative (a `packed`/`align(1)` struct attribute) is a
bigger language change than the cast that removes the need for it.

#### T16 — `misaligned_scalar.ast`

`tests/run/misaligned_scalar.ast`

```astra
#use std.io

process main() -> Void {
    Char* raw = alloc(64);

    // offset 1: address % 8 == 1, illegal for any aligned form
    Int* ip = (Int*)(raw + 1);
    *ip = 123456789;
    io.println(*ip);

    // offset 3: address % 16 != 0 -- catches movaps/movdqa on Float
    Float* fp = (Float*)(raw + 3);
    *fp = 2.5;
    io.println(*fp);

    // byte field at a non-zero offset
    Char* cp = raw + 40;
    *cp = 'Q';
    io.println(*cp);

    free(raw);
}
```

`tests/run/misaligned_scalar.expected`

```
123456789
2.5
Q
```

#### T17 — `misaligned_struct_copy.ast`

`tests/run/misaligned_struct_copy.ast`

```astra
#use std.io

struct Pair {
    Int x;
    Int y;
}

process main() -> Void {
    Char* raw = alloc(64);

    // 16-byte struct at an odd address: load and store must be unaligned-safe.
    Pair* src = (Pair*)(raw + 1);
    (*src).x = 11;
    (*src).y = 22;

    Pair c = *src;          // unaligned 16-byte load
    io.println(c.x);
    io.println(c.y);

    (*src).y = 33;
    io.println(c.y);        // 22: the copy is a value copy
    io.println((*src).y);   // 33

    free(raw);
}
```

`tests/run/misaligned_struct_copy.expected`

```
11
22
22
33
```

---

### 5.6 Bounds and null — `tests/runtime`

These three are `runtime` section because they must assert a **non-zero exit code**
(`run` hard-requires 0). All three rely on A8's distinct codes; the messages are exact
(`.expected_stderr` is an exact string compare, not a substring), so even if all codes
stay 101 the *class* is still pinned by the message.

#### T18 — `arr_oob_neg.ast`

`tests/runtime/arr_oob_neg.ast`

```astra
#use std.io

process main() -> Void {
    io.println("start");

    Int[3] a;
    a[0] = 1;
    a[1] = 2;
    a[2] = 3;

    Int idx = 0 - 1;      // variable, so the check cannot be constant-folded away
    io.println(a[idx]);

    io.println("unreachable");
}
```

`tests/runtime/arr_oob_neg.expected`

```
start
```
`tests/runtime/arr_oob_neg.expected_stderr`

```
astra: index out of bounds
```
`tests/runtime/arr_oob_neg.exit`

```
102
```

#### T19 — `arr_oob_high.ast`

`tests/runtime/arr_oob_high.ast`

```astra
#use std.io

process main() -> Void {
    io.println("start");

    Int[3] a;
    a[2] = 9;

    // the last legal index must work in the same program that then fails
    io.println(a[2]);

    Int idx = 3;          // == length
    io.println(a[idx]);

    io.println("unreachable");
}
```

`tests/runtime/arr_oob_high.expected`

```
start
9
```
`tests/runtime/arr_oob_high.expected_stderr`

```
astra: index out of bounds
```
`tests/runtime/arr_oob_high.exit`

```
102
```

The `9` on stdout before the panic is intentional: it proves the check is at the access,
not at function entry, and that stdout written before a panic is flushed.

#### T21 — `null_deref.ast`

`tests/runtime/null_deref.ast`

```astra
#use std.io

process main() -> Void {
    io.println("start");

    Int* p = null;
    io.println(p == null);   // true

    io.println(*p);          // must be a checked panic, not an OS fault

    io.println("unreachable");
}
```

`tests/runtime/null_deref.expected`

```
start
true
```
`tests/runtime/null_deref.expected_stderr`

```
astra: null pointer dereference
```
`tests/runtime/null_deref.exit`

```
103
```

If the implementation leaves the deref unchecked, the real exit code is **3221225477**
(`STATUS_ACCESS_VIOLATION`, `0xC0000005`) and stderr is empty. Recording that number in
the fixture would be a mistake — it makes an OS fault look like a passing contract.

---

### 5.7 Compile-time rejections — `tests/diagnostics`

Every fixture is one error, no cascade, no `W0001` (identifiers are `_`-prefixed on
purpose: warnings are printed to **stdout** interleaved with everything else, and
`L1` shows how easily that corrupts a comparison).

Proposed codes (`E0200` = too many parameters and `E0201` = too many local bytes are
taken; start at `E0202`):

| Code | Meaning |
|---|---|
| `E0202` | cannot dereference a non-pointer |
| `E0203` | pointer type mismatch |
| `E0204` | array index out of bounds (constant index, if constant-folded) |
| `E0205` | array length must be a positive constant |
| `E0206` | no such field |

Any of `E0202`/`E0203` may instead be reported as `E0101 type mismatch`; that is a
defensible choice, but then the `.expected_err` first line changes to
`error[E0101]: type mismatch` and the test no longer distinguishes "wrong type" from
"this is not a pointer at all". Pick one and document it in `LANGUAGE_SPEC.md` §9.

#### T22 — `deref_non_ptr.ast`

`tests/diagnostics/deref_non_ptr.ast`

```astra
process main() -> Void {
    Int _x = 5;
    Int _y = *_x;
}
```

`tests/diagnostics/deref_non_ptr.expected_err`

```
error[E0202]: cannot dereference a non-pointer
```

#### T23 — `ptr_type_mismatch.ast`

`tests/diagnostics/ptr_type_mismatch.ast`

```astra
process main() -> Void {
    Int _i = 5;
    Float* _fp = &_i;
}
```

`tests/diagnostics/ptr_type_mismatch.expected_err`

```
error[E0203]: pointer type mismatch
```

Add the struct variant (`struct P { Int x; }` + `P* p = &_i;`) as a second file if you
want the diagnostic to prove it reports both type names; a single-line message cannot
show that, which is gap G2.

#### T24 — `struct_unknown_field.ast`

`tests/diagnostics/struct_unknown_field.ast`

```astra
struct P {
    Int x;
}

process main() -> Void {
    P _p;
    _p.z = 1;
}
```

`tests/diagnostics/struct_unknown_field.expected_err`

```
error[E0206]: no such field
```

#### T25 — `array_size_invalid.ast`

`tests/diagnostics/array_size_invalid.ast`

```astra
process main() -> Void {
    Int[0] _a;
}
```

`tests/diagnostics/array_size_invalid.expected_err`

```
error[E0205]: array length must be a positive constant
```

Second file worth adding in the same shape (`array_size_nonconst.ast`): `Int n = 4; Int[n] _a;`
must fail with the same code — a fixed-size array whose length is only known at runtime
is the classic stage-3 hole, since the frame is sized before codegen.

#### T26 — `agg_frame_overflow.ast`

`tests/diagnostics/agg_frame_overflow.ast`

```astra
process main() -> Void {
    Int[1000] _a;
}
```

`tests/diagnostics/agg_frame_overflow.expected_err`

```
error[E0201]: too many local bytes
```

Why this is not optional: the locals region is `FRAME_LOCAL_MAX = 3904` bytes
(`compiler/astra.inc`) and `sm_slot_bytes` rounds every aggregate up to a multiple of 8,
so `Int[1000]` is 8000 bytes — 2× the frame. Without this diagnostic the generated
`sub rsp` would either be wrong or silently overlap the argument staging area at
`rbp-4096`, which produces memory corruption that no other test in this matrix would
attribute correctly. Do **not** pin the exact boundary (`Int[488]` = 3904 fits,
`Int[489]` does not): it is an implementation constant that will move when the frame
layout is re-tuned. `Int[1000]` is safely over it either way.

---

### 5.8 Extras worth adding once the 26 are green

| File | Section | Asserts |
|---|---|---|
| `assign_array.ast` | diagnostics | `Int[2] a; Int[2] b; a = b;` — either rejected (C behaviour) or a value copy; decide and test, do not leave undefined |
| `struct_field_dup.ast` | diagnostics | `struct P { Int x; Int x; }` → `E0105` |
| `struct_redecl.ast` | diagnostics | two `struct P` → `E0105`; also `struct Int` clashing with a primitive |
| `array_assign_struct.ast` | run | `xs[0] = xs[1]` where elements are 24 bytes (exercises the non-SSE copy path) |
| `arr_oob_loop.ast` | runtime | `for (i = 0; i <= 3; i += 1)` on `Int[3]` → 102 after exactly 3 prints |
| `arr_oob_const.ast` | diagnostics | literal `a[3]` on `Int[3]` → `E0204`, if the compiler folds constant indices |
| `heap_use_after_free.ast` | — | **cannot be written**: no sanitizer and no allocator introspection on Windows; noted as a permanent blind spot |
| `alloc_zero.ast` | run | `alloc(0)` must not crash and must return something `free` accepts |

---

## 6. The one decision that changes expected numbers

`compiler/type.asm` registers the primitives with sizes `Int 8, Float 8, Bool 8,
String 8, Char 8, Void 0`. If `Bool` and `Char` stay 8 bytes inside an aggregate, then:

* every struct field occupies 8 bytes,
* padding never happens,
* `sizeof(struct {Bool a; Bool b;})` is 16, not 2,
* **and there is no such thing as a misaligned field**, so T16/T17 have nothing to test
  through structs and are only reachable through casts.

C-compatible packing (`Bool`/`Char` = 1 byte, natural alignment, size rounded up to the
largest field alignment) is the recommended choice, because:
it makes `Char[3]` occupy 3 bytes rather than 24, which is the point of an array of
characters; it matches what any user coming from C expects; and it is what makes the
alignment cases in §5.5 meaningful.

Either way the *decision* must be written down in `LANGUAGE_SPEC.md` §2 before the
expected files are committed. A test suite that asserts 2 in one file and 16 in another
is worse than no test at all.

---

## 7. Runner gaps and the smallest fix for each

Ranked by how much pain they cause for stage 3. "Smallest fix" is deliberately
additive wherever possible — nothing here requires rewriting the 148-line script, and
only G6 requires changing anything outside `tests/`.

**G1 — the first stdout line is discarded unconditionally.** *(`tail -n +2`, lines 30
and 63.)* Currently correct only because `astra run` always prints exactly one banner
line first and no warnings. Any stage-3 fixture with an unused local gets a
meaningless diff (L1), and if the banner ever moves to stderr every `run`/`runtime`
test breaks at once.

```bash
# in run_one() and runtime_one(): replace
out="$(printf '%s\n' "$out" | tail -n +2)"
# with (drop the banner specifically, keep everything else)
out="$(printf '%s\n' "$out" | grep -v '^built ')"
```

**G2 — a compile error's line and column cannot be asserted.** `diag_one` greps the
first line of `.expected_err` with `grep -qF`, so `error[E0202]: ...` on line 47 of an
unrelated function passes. Stage 3's new diagnostics are almost all *span* diagnostics
(`*_x` vs `_x`, `[0]` vs the type), and the compiler already emits
`--> file:line:col`, so the assertion is free. Additive fix — new marker file, no
migration of the existing 7:

```bash
# in diag_one(), after `out` and `rc` are known
_exp_full="${src%.ast}.expected_err_full"
if [ -f "$_exp_full" ]; then
  # first error block only: from the first "error[" line up to the next
  # warning[/error: line
  block="$(printf '%s\n' "$out" | awk '/^error\[/{f=1} f&&/^(warning\[|error: )/{exit} f')"
  if [ "$rc" -ne 1 ] || [ "$block" != "$(cat "$_exp_full")" ]; then
    echo "FAIL diag/$name (exact block mismatch)"
    fail=$((fail+1)); return
  fi
fi
```

The `.expected_err_full` file then contains the whole block, including the `-->` line
with `line:col`, the source excerpt and the caret — which is exactly what a
composite-type diagnostic needs to be pinned. Same treatment for `warnings` with
`.expected_warn_full` (currently a warning's location is not asserted either).

**G3 — a test with a missing/misspelled marker file is reported as nothing.** L2. The
loop guards with `[ -f "$exp" ] && run_one ...`, so a typo silently removes the test.
Fix: invert the guard into a hard failure.

```bash
for src in tests/run/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected"
  if [ ! -f "$exp" ]; then
    echo "FAIL $src (missing .expected)"; fail=$((fail+1)); continue
  fi
  run_one "$src" "$exp"
done
```

Same for `.exit`, `.expected_warn`, `.expected_err`.

**G4 — unexpected stderr is ignored.** In `run`, stderr is only examined when
`.expected_stderr` exists, so a program that writes `HeapFree failed` to stderr on
every run still passes. Stage 3 adds error paths whose *only* symptom may be a stray
message on stderr. One-line fix:

```bash
# end of run_one(), after the optional stderr compare
if [ ! -f "$exp_err" ] && [ -n "$err" ]; then
  echo "FAIL $name (unexpected stderr)"; printf '%s\n' "$err" | head -5
  fail=$((fail+1)); return
fi
```

**G5 — distinct panic classes cannot be distinguished.** `astra_panic` and
`astra_div_zero` both exit 101, so a `null_deref` fixture asserting 101 would also pass
if the program panicked for any other reason. This is a runtime/compiler change, not a
runner change (§4): reserve 102/103/104. With them, `.exit` plus the exact
`.expected_stderr` compare pins the class precisely — the `runtime` section is otherwise
the strongest part of the harness.

**G6 — warnings and diagnostics are written to stdout.** The runner hides it with
`2>&1`, but it is why L1 exists and why a warning can corrupt a `run` comparison. Two
`WriteFile` handle swaps in `compiler/diagnostics.asm` (send `dg_*` output to stderr)
fixes it for every future test. Until then, fixtures must avoid warnings — a rule that
belongs in the review checklist, not in someone's head.

**G7 — no way to assert anything about generated code.** `build/<name>.asm` is emitted
and nothing looks at it. `movdqa` vs `movdqu` (T17), `sub rsp` size, or "the aggregate
copy used `rep movsb`" are only observable there. `tests/codegen` already exists and is
empty. Smallest addition — a fifth loop, ~10 lines, using `astra build` then `grep -F`
against a `.expected_asm` file:

```bash
echo "== codegen =="
for src in tests/codegen/*.ast; do
  [ -e "$src" ] || continue
  name="$(basename "$src" .ast)"
  exp="tests/codegen/$name.expected_asm"
  [ -f "$exp" ] || continue
  build/astra.exe clean >/dev/null 2>&1
  if ! build/astra.exe build "$src" >/dev/null 2>&1; then
    echo "FAIL codegen/$name (build failed)"; fail=$((fail+1)); continue
  fi
  if grep -qF "$(head -1 "$exp")" "build/$name.asm"; then
    pass=$((pass+1)); [ $verbose -eq 1 ] && echo "ok   codegen/$name"
  else
    echo "FAIL codegen/$name (asm does not contain expected sequence)"
    fail=$((fail+1))
  fi
done
```

Note the `clean` — artifacts otherwise accumulate across 26+ tests (§G9).

**G8 — the language cannot observe size or address.** T6/T16/T17 need `sizeof` and a
cast; without them, "struct alignment/size" is untestable from source, and the only
remaining probe is array-stride non-overlap (T7). No runner change helps. If `sizeof`
is out of scope for stage 3, say so explicitly in the roadmap and accept T7 as the
only layout coverage — do not leave T6 half-written.

**G9 — artifacts accumulate and names collide.** Every build writes `build/<basename>.exe`
and appends to `build/.astra-artifacts.txt`; two sections sharing a basename share an
artifact, and nothing cleans between tests (`astra clean` exists and is never called by
the runner). Minimum: keep basenames unique across sections (this matrix does), and
consider `astra clean` once before the suite.

**G10 — failure reasons are coarse.** A timeout reports `FAIL name (exit 124)` and a
toolchain failure `(exit 3)`; both look like ordinary failures. Two `case` arms in the
failure paths (`124` → "timeout", `3` → "nasm/link failed") cost 4 lines and save the
next person an hour.

**G11 — a single shared `mktemp` file for stderr** (`tmp_err`) makes the script unsafe
to parallelise, and `tests/run/` and `tests/runtime/` both write `build/<name>.exe`. Not
a problem today; it is the reason "just run it with `xargs -P`" will produce
irreproducible failures later.

---

## 8. Regression risk in the existing 22

Composite types change four things globally: the type table, the frame/slot allocator,
the value-location convention (`rax`/`xmm0`), and the argument staging area. Ranked by
risk, with the failure mode that would *not* be caught by the test itself:

| Rank | Test | Why it is exposed | Would a failure be visible? |
|---|---|---|---|
| 1 | `diagnostics/type_mismatch` | `E0101` is the code every new aggregate check will reuse. If `types_assignable` grows structural/pointer cases, `Int age = "Astra"` must still be rejected *and* still underline column 15 with 7 carets. The runner only checks the first line, so a column regression passes unnoticed here — it would only show in `astra explain` output. | partly — code yes, span no |
| 2 | `run/nested_expr` | Temporaries are allocated by a depth counter from `rbp-4608`; aggregate temporaries (struct copies, array element addressing) will want that region, and a changed depth base or a missed decrement silently clobbers one operand. This test is the only one that nests four deep with mixed Int/Float. | yes, but the diff will look like an arithmetic bug |
| 3 | `run/multi_calls` | Argument slots live at `rbp-4096..rbp-4128`, a fixed 4×8 region. Struct arguments cannot fit that shape (a 16-byte aggregate is passed by reference), so this region will be reworked. `inc(dbl(2)) + dbl(inc(2))` is the case where a wrong staging base breaks two calls in one expression. | yes |
| 4 | `runtime/div_zero` + `runtime/mod_zero` | If panics are unified into one exit path (§4), the message and code 101 must survive. These are the canaries: they are the only tests that assert a specific panic. | yes, loudly |
| 5 | `run/functions` + `run/recursion` | Frame layout and slot assignment. `recursion` depends on the fixed frame being reserved per call; if aggregates make the frame dynamic, deep recursion changes behaviour. `fact(7)`/`fib(10)` also pin that a callee's aggregate locals do not overlap the caller's. | yes |
| 6 | `run/float_neg` + `run/eprint` | Value convention: `Float` in `xmm0`, everything else in `rax`; `eprint` proves `rt_target` is restored. If codegen generalises "value location" to a memory slot for aggregates, `float_neg` is the test that notices (and its comment already warns about `xmm0` being volatile across `WriteFile`). | yes |
| 7 | `run/bools` | `Bool` printed as `true`/`false`. If `Bool` becomes a 1-byte type (§6), the *representation* in `rax` must stay normalised 0/1, or this test prints garbage bytes. | yes |
| 8 | `warnings/unused_var` | Sema now walks struct fields and array elements as declarations. If `W0001` keys on any symbol rather than locals, struct-typed locals or fields will double-report and this test's single-line expectation breaks. | yes |
| 9 | `run/hello` | Smoke test; only exposed to the banner/`tail -n +2` coupling (G1). | yes |
| 10 | `run/arithmetic`, `run/div_neg`, `run/loops`, `run/floats` | Pure scalar paths; only break if the operators or the `idiv` guard are touched. Low risk, high value as a wide net. | yes |

**Silent-pass risks worth stating explicitly:** `diag/*` cannot detect a wrong span
(G2), `run/*` cannot detect unwanted stderr (G4), and no test can detect that a
`build/<name>.asm` regressed in instruction choice (G7). Of the 22, the five
diagnostics tests are the ones most likely to stay green while the behaviour they name
regresses.

---

## 9. Acceptance gate

A defensible "stage 3 done":

* all 22 existing tests still pass (unchanged files),
* T1–T5, T7–T14 green in `run` (core semantics),
* T18, T19, T21 green in `runtime` with the distinct codes from §4,
* T22–T26 green in `diagnostics`,
* T6, T15–T17 green, **or** the reason each is blocked (`sizeof` absent, casts absent,
  `Bool` width decision deferred) written into `ROADMAP.md` §"Known gaps",
* `docs/LANGUAGE_SPEC.md` §2 carries the chosen field layout, §9 carries the new
  diagnostic codes, and `docs/MEMORY_MODEL.md` drops the sentence "no language
  construct calls `astra_alloc`".

That is 20 of 26 mandatory plus 6 conditional — and, importantly, none of it requires
touching the runner. G1, G2, G3 and G4 should land before the *second* batch of stage-3
fixtures, because they are cheap now and the failure mode they prevent (a table of green
tests that assert less than their names claim) is not.

---

## Appendix A — stage-3 scaffolding already in the tree

Not part of the contract, but it explains several choices above and is worth knowing
before writing fixtures:

* `compiler/type.asm` exists (untracked) and implements `ty_init/ty_add/ty_find/ty_kind/
  ty_size/ty_elem/ty_len/ty_sid/ty_eq/ty_is_agg/ty_ptr/ty_array/ty_struct` over a 32-byte
  descriptor, with `TY_MAX 256` entries. It registers `Bool` and `Char` with **size 8**
  — the Layout B option in §6.
* `compiler/astra.inc` already defines `TY_STRUCT 9`, `TY_ARRAY 10`, `TY_PTR 11`,
  `TY_NAMED 12` (a named-type/alias entry, not in the roadmap text), `FRAME_LOCAL_MAX 3904`
  and `E_FRAME 201`.
* `compiler/sema.asm` has `sm_slot_bytes`, which rounds an aggregate's size up to a
  multiple of 8 and accumulates it into `sm_nslot`, then reports `E_FRAME` — the frame
  accounting T26 tests already exists.
* The lexer has `struct` (and `class`, `type`, `each`, `any`) as keywords but **no**
  `null`, `new`, `alloc`, `free`, `sizeof` or `ptr`; `[`, `]`, `*`, `&`, `.` all exist as
  tokens. So delimiters are already there and the remaining work is parser + a few
  keywords/builtins — which is why §3's assumptions are small.

Despite that scaffolding, the shipped `build/astra.exe` still rejects struct, array and
pointer syntax at the parser (§2), so no stage-3 syntax is final.

## Appendix B — fixture hygiene rules for this codebase

1. `#use std.io` at the top even though `io.*` resolves without it: matches the 22.
2. No unused locals — `_`-prefix anything intentionally unused. Warnings go to **stdout**
   (L1) and will corrupt the comparison.
3. Never print a raw pointer or address: ASLR makes it differ per run. Print `p == null`,
   a difference, or a dereferenced value.
4. One deliberate error per `diagnostics` fixture, and no cascades: the runner only looks
   at the first matching line today (G2), and a 20-error cascade makes the intent
   unreadable even after G2 lands.
5. Avoid pinning implementation constants (frame size, slot counts, `E0201`'s exact
   boundary); use values comfortably over the limit.
6. Keep basenames unique across all four sections (G9).
7. Every run fixture must print at least one line: the first line of output is eaten by
   the runner until G1 lands.
8. Expected values must be derived from the spec, not from what the implementation
   happens to print — that is the whole point of writing this before the implementation.
