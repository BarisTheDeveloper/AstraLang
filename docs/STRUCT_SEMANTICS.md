# Struct value semantics in Astra — implementation contract

Status: **contract, validated by a prototype.** Nothing in this document is in the
tree (`stage3-wip` @ `fb01e03`, 30/30 tests). Every claim below was reproduced by
building a throwaway copy of `compiler/` in a scratch directory
(`%LOCALAPPDATA%\Temp\sv\proto`, repo untouched) with exactly the edits in §7
applied; with those edits the suite is **42/42** (30 committed tests + 12 new,
§8). The generated code quoted in §3.5 is copy-pasted from that build.

Read alongside `docs/STAGE3_CONTRACTS.md` §3.4 (the aggregate contract this
implements), `docs/STRUCT_NESTED.md` (nested addressing, already working) and
`docs/STRUCT_TESTS.md` (the fixture plan, of which the `pending/struct_copy_*`
fixtures are the specification for this feature).

---

## 0. Summary

| # | Change | File | Effect |
|---|---|---|---|
| 1 | `.agg` branch in `types_assignable` | `compiler/sema.asm` | two `TY_STRUCT` type ids are compatible iff `ty_sid` matches |
| 2 | `.ident` yields the **address** for aggregates | `compiler/codegen.asm` | `a` in a value position is `&a`, per the aggregate convention |
| 3 | `.agg` copy path in `store_to` | `compiler/codegen.asm` | `mov rsi,rax; <addr>; mov rdi,rax; mov ecx,n; rep movsb` |
| 4 | `N_VARDECL` accepted by `cg_addr` | `compiler/codegen.asm` | `P b = a;` has a destination address |
| 5 | Reject aggregate **params / returns** | `compiler/sema.asm` | `E0202` instead of silent garbage |
| 6 | Reject **global** aggregates | `compiler/sema.asm` | `E0300` instead of the NASM error today |
| 7 | Reject `+=` on aggregates | `compiler/sema.asm` | `E0119`; the new hole this feature opens |
| 8 | Register `E0119`, `E0202` | `astra.inc`, `diagnostics.asm`, `main.asm` | 4 places, §6 |
| 9 | `type_name` renders struct names | `compiler/sema.asm` | `expected P, found Q` instead of `unknown, unknown` |

Semantics: **a struct assignment is a shallow copy of `ty_size(type)` bytes.**
The two instances then share nothing (except interned `String` descriptors, §9.2).

---

## 1. Reproduction and root cause

### 1.1 What fails today

```astra
#use std.io

struct P { Int x; Int y; }

process main() -> Void {
    P a;
    a.x = 1;
    a.y = 2;
    P b = a;          // error[E0101]: type mismatch
    io.println(b.x);  //              expected unknown, found unknown
}
```

Confirmed on `fb01e03`, `check` exit 1. Three more shapes fail identically, and
they fail for the **same** reason:

| Shape | Today |
|---|---|
| `P b = a;` (decl with init) | `E0101` |
| `b = a;` (assignment statement) | `E0101` |
| `take(a)` where `take(P v)` | `E0101` |
| `return p;` from `-> P` | `E0108` at the return, `E0101` at the call |

Note what *does* work: `a.x = 1`, `a.y = 2`, `p.inner = q.inner`, and nested
reads. Those all go through `sm_member`/`cg_addr`, which only use the **struct
id** and the field offset — never the type id.

### 1.2 The root cause is the type *id*, not the struct

`types_assignable` (`compiler/sema.asm:1457`) is an identity test plus one
widening rule:

```asm
        cmp     ecx, edx          ; same type id?
        je      .yes
        ...
        cmp     ecx, TY_FLOAT     ; Int -> Float
```

Two names for the *same* struct do not get the same type id. The chain is:

1. `parse_type_at` .named (`parser.asm:457`) calls `ps_name_id(tok_ptr, tok_len)`
   then `ty_named(name_id)`.
2. `ps_name_id` (`parser.asm:518`) dedupes **by pointer equality** of
   `TK_PTR` (`cmp rsi, [rbp-8]`, `parser.asm:538`), and every identifier token
   points at its own offset in the source buffer (the lexer does not intern
   identifiers, `lexer.asm:217`). So *every occurrence* of `P` gets a new
   name id.
3. `ty_named` (`type.asm:415`) therefore creates a **separate** `TY_NAMED`
   entry per occurrence.
4. `ty_fixup_named` (`type.asm:469`) rewrites each of those entries to
   `TY_STRUCT` with the same `structid` and size — but they remain **distinct
   type indexes** (e.g. 9 and 10).

So `P a;` and `P b = a;` carry different `NA_TTYPE` values that describe the
same struct. `cmp ecx, edx` cannot see that.

Consequence for the implementer: **do not** "fix" this by deduping
`ty_named`/`ps_name_id`. That is a separate (worthwhile) cleanup; the
compatibility rule must be right regardless, because a `TY_STRUCT` entry can
also be reached by two different routes later (forward declarations, imported
types). Compare on `ty_sid`.

---

## 2. When is struct type A assignable to struct type B

### 2.1 The rule

Let `k(T) = ty_kind(T)`, `S(T) = ty_sid(T)`.

```
assignable(A, B)  :=  A == B                                  (unchanged: identity,
                                                               Int→Float widening)
                   or (k(A) == TY_STRUCT  and  k(B) == TY_STRUCT  and  S(A) == S(B))
```

Concretely:

| Case | Assignable | Why |
|---|---|---|
| `P` from `P` (same source spelling, different occurrence) | **yes** | same `sid` — this is the bug being fixed |
| `P` from `Q`, identical field list and size | **no** | different `sid`; Astra is nominally typed. A size-based `memcpy` would accept this by accident, which is why `copy_mismatched_structs` pins it |
| `P` from `Int`, `Int` from `P` | no | not both structs |
| `P` before struct resolution (`TY_NAMED`) | no | `ty_kind` is `TY_NAMED`; `check_vardecl` already rejects unresolved names with `E0111` first (§2.3) |
| `P` from `Ptr[P]` | no | `TY_PTR` is scalar; deref is out of scope |
| `Int[3]` from `Int[3]` | yes, **already** | `ty_array` dedupes through `ty_find`, so both spellings share one type id and hit `cmp ecx, edx`. No array branch is needed |
| `Int[3]` from `Int[4]` | no | different ids, and the new branch only matches `TY_STRUCT` |

Structural equality is explicitly **not** part of the rule. `ty_eq`
(`type.asm:254`) already does a structural comparison and must not be used
here: it would make `P` and `Q` interchangeable, and the two would still not
have matching sizes once field padding drifts.

### 2.2 The exact edit

`compiler/sema.asm`, function `types_assignable` (line 1457). **Before**
(relevant tail of the function):

```asm
        cmp     ecx, TY_FLOAT
        jne     .no
        cmp     edx, TY_INT
        jne     .no
.yes:
        mov     eax, 1
        ret
.no:
        xor     eax, eax
        ret
```

**After** — `jne .no` becomes `jne .agg`, and the `.agg` block is inserted
before `.yes:`:

```asm
        cmp     ecx, TY_FLOAT
        jne     .agg
        cmp     edx, TY_INT
        jne     .no
.agg:
        ; aggregates: same struct id is the whole compatibility rule
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        mov     [rbp-16], edx
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     [rbp-24], eax
        mov     ecx, [rbp-16]
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .no_f
        mov     ecx, [rbp-16]
        call    ty_sid
        cmp     eax, [rbp-24]
        jne     .no_f
        mov     eax, 1
        leave
        ret
.no_f:
        xor     eax, eax
        leave
        ret
.yes:
```

Notes:

* `types_assignable` was a leaf; the two `call`s make a frame mandatory, and
  the new exits are `leave; ret` (keep the two original `.yes` / `.no` exits as
  plain `ret`, they never pushed).
* `ty_kind` / `ty_sid` clobber `eax`, `ecx`, `rdx` — hence the save of both
  arguments in the frame. (`ecx` happens to survive `ty_kind` today; do not
  rely on it.)
* **`ecx` is the argument register everywhere in this compiler.** Every call to
  `ty_*` destroys it. Every site in §5 reloads the node pointer from its frame
  slot after such a call; forgetting this is the single most common crash in
  this code base (it cost one debugging cycle while writing this contract).
* `TY_STRUCT` (`9` in `astra.inc`) is a **kind** constant. Never compare a type
  id against it: `cmp eax, TY_STRUCT` is only correct after `ty_kind`. A type id
  of `9` is a perfectly ordinary struct type index.

### 2.3 What must keep failing (and now fails nicer)

`type_name` (`sema.asm:119`) has no `TY_STRUCT` case and returns `"unknown"`,
which is why every struct mismatch today reads `expected unknown, found
unknown`. Replace it with a wrapper (§7, step 6): the existing body becomes
`type_name_prim`, and `type_name` resolves `TY_STRUCT` through the struct table.
Result (verified): `expected P, found Q`.

Do **not** put the struct check first as `cmp eax, TY_STRUCT` — that matches a
type *id* of 9, i.e. exactly one struct type, and produces a diagnostic that is
right for the first struct in the file and wrong for every other one. Call
`ty_kind` first.

---

## 3. Codegen

### 3.1 The aggregate convention, restated

| Type class | `cg_expr` leaves |
|---|---|
| Int / Bool / Char / String / Ptr | the **value** in `rax` |
| Float | the **value** in `xmm0` |
| **Struct / Array** | the **address** in `rax` |

`cg_expr .member` already honours this (`codegen.asm:524`: after `cg_addr` it
returns early for `TY_STRUCT`/`TY_ARRAY`). `cg_expr .ident` does **not** — that
is edit #2. After the change:

```asm
.ident:
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_is_agg
        test    eax, eax
        jz      .id_scalar
        mov     rcx, [rbp-32]
        call    cg_addr                     ; aggregate: leave the ADDRESS in rax
        jmp     .done
.id_scalar:
        mov     rax, [rbp-32]
        mov     ecx, [rax+NA_FLAGS]         ; ...unchanged local/global value load
```

`ty_is_agg` (`type.asm:313`) is the predicate to use everywhere (it covers
`TY_STRUCT` **and** `TY_ARRAY`); do not hand-roll `ty_kind == TY_STRUCT` in the
backend, or arrays silently diverge.

### 3.2 The copy primitive — `store_to` .agg

`store_to(rcx = node)` is the only place a value is written to a variable, and
it is what both `P b = a;` (`cg_stmt .vardecl`, `codegen.asm:1679`) and
`b = a;` (`cg_expr .assign → .as_plain`, `codegen.asm:1004`) call. Add, at the
top of `store_to` (after `mov [rbp-16], eax`):

```asm
        mov     ecx, [rbp-16]
        call    ty_is_agg
        test    eax, eax
        jnz     .agg
        mov     rcx, [rbp-8]                ; rcx was the node; ty_is_agg ate it
        cmp     dword [rcx+NA_KIND], N_MEMBER
```

and the `.agg` block itself, placed **after** `.gend_f` and before `.done`
(see the fall-through trap below):

```asm
.agg:
        ; rax = source address (aggregate convention). rsi/rdi/rcx are scratch:
        ; the backend never keeps anything in them across statements.
        lea     rcx, [rel t_mov_rsi_rax]
        call    E
        mov     rcx, [rbp-8]
        call    cg_addr                     ; rax = destination address
        lea     rcx, [rel t_mov_rdi_rax]
        call    E
        mov     rax, [rbp-8]
        mov     ecx, [rax+NA_TTYPE]
        call    ty_size
        test    eax, eax
        jz      .done                       ; a 0-byte aggregate copies nothing
        mov     [rbp-56], eax
        lea     rcx, [rel t_mov_ecx_n]
        call    E
        mov     ecx, [rbp-56]               ; 32-bit load clears the high half
        call    EI
        call    EN
        lea     rcx, [rel t_rep_movsb]
        call    E
        jmp     .done
```

`E` writes a NUL-terminated emitter string, `EI` an integer, `EN` a newline;
`[rbp-56]` is free in `store_to`'s 80-byte frame.

**Trap:** `.global` falls through to `.done` today, so appending any block after
`.gend_f` requires an explicit `jmp .done` at the end of the global path.
Without it every scalar global store also executes the copy sequence.

**Trap:** the four new emitter strings must be added to the `.data` block next
to `t_mov_rcx` (`codegen.asm:104`); `section .rdata / gname_prefix` sits
between `store_to` and `cg_expr` — do not delete it while inserting `.agg`
(this happened once during prototyping and only failed at link time).

**Trap (frame-slot width):** `EI` takes a **64-bit** `rcx`. `mov [rbp-56], eax`
followed by `mov rcx, [rbp-56]` emits a size with four bytes of uninitialised
stack above it — the prototype printed `mov rcx, 420906795024` and segfaulted in
`rep movsb`. Load with `mov ecx, [rbp-56]` or store with `mov qword [rbp-56], rax`.

### 3.3 `cg_addr` must accept `N_VARDECL`

`P b = a;` passes the **declaration node** to `store_to`, and `stage3-wip`'s
`cg_addr` only knows `N_MEMBER` and `N_IDENT` — it returns `rax = 0` and emits
**nothing** for a declaration, so the destination address silently stayed in
`rax` from the source side and the prototype first generated
`lea rax,[rbp-16] / mov rsi,rax / mov rdi,rax` (src == dst).

`N_VARDECL` and `N_IDENT` carry the same fields here — `NA_SLOT` is the rbp
offset (`slot_off` is the identity, `codegen.asm:323`) and `NA_B`/`NA_LEN` hold
the name for the global path — so the fix is two lines, in `cg_addr`
(`codegen.asm:341`):

```asm
        cmp     eax, N_IDENT
        je      .ident
        cmp     eax, N_VARDECL              ; a declaration is an lvalue too
        je      .ident
```

This is preferable to duplicating the `lea` logic in `store_to`: one place
computes addresses, and member chains keep working for free.

### 3.4 The four forms

All four are the **same** four emitted instructions; only the destination
address computation differs (and that lives in `cg_addr`).

**(a) `P b = a;`** — `cg_stmt .vardecl` → `cg_expr(a)` → `store_to(decl b)`:

```
    lea rax, [rbp-16]        ; cg_expr .ident: source ADDRESS (new)
    mov rsi, rax             ; keep it; the destination address reuses rax
    lea rax, [rbp-32]        ; cg_addr(N_VARDECL b)  (new N_VARDECL case)
    mov rdi, rax
    mov ecx, 16              ; ty_size(P) = 16
    rep movsb
```

**(b) `b = a;`** — identical, except `cg_addr` dispatches on `N_IDENT`.
There is no separate code path; that is why both spellings must be tested.

**(c) struct-valued expression (call returning a struct)** — **unsupported,
rejected in sema** (`E0202`, §5.2). Do not try to support it here: the value
would have to come back in registers or through a caller-provided slot, and
`store_to .agg` would copy from whatever `rax` happens to hold. A prototype run
before the guard printed a plausible-looking `5` from a **dangling stack
address** (`P q = make();` returned `&p` into a dead frame). Silent success is
the worst possible outcome; the guard is mandatory.

**(d) `p.inner = q.inner;`** — identical, with `cg_addr(N_MEMBER)` producing
`lea rax,[rbp-N]; add rax,off` (offset accumulation already works, see
`STRUCT_NESTED.md`). Example, `Outer{Inner in; Int tag}`, `o3.in = o.in`:

```
    lea rax, [rbp-24]        ; &o, then +8 is folded into cg_addr's recursion
    add rax, 0               ; (offset 0 fields emit no add at all)
    mov rsi, rax
    lea rax, [rbp-48]
    mov rdi, rax
    mov ecx, 16
    rep movsb
```

`zero_var` needs **no change**: `P b;` already zeroes `ty_size` rounded up to 8
bytes, which is exactly the slot `sm_slot_bytes` reserved.

### 3.5 Interaction with `rax` and with `store_to`

* At `.agg` entry `rax` **is** the source address. Do not reload it from the
  node, and do not let anything between `cg_expr` and `store_to` run — the
  existing callers (`cg_stmt .vardecl`, `cg_expr .as_plain`) emit nothing in
  between, so this holds.
* `mov rsi, rax` **before** `cg_addr`, because `cg_addr` overwrites `rax`.
  `cg_addr` emits only `lea`/`add`, never touches `rsi`/`rdi`/`rcx`, so `rsi`
  survives; no `push`/`pop` and no frame temporary is needed (which also means
  no interaction with `cg_temp` or the `TEMPBASE` region — see
  `STAGE3_CONTRACTS.md` §7).
* `rep movsb` leaves `rax = destination address`, which is exactly the aggregate
  convention, so the **value of an assignment expression is the destination**.
  That makes chained assignment work with no extra code:
  `V d; d = c = v;` → `cg_expr(c = v)` leaves `&c`, then `store_to(d)` copies
  from `&c`. Verified (`struct_copy_three_fields`, last two lines).
* Scalar paths are untouched: `.mem` (value → `[rax]`), `.mem_f` (`xmm0`),
  `.local`/`.local_f`, `.global`/`.global_f` all keep working, and `.as_store`'s
  `Int → Float` widening is unaffected because a struct never reaches it.

---

## 4. Copy strategy

### 4.1 Decision: one `rep movsb`, no unrolled loop

The size is a compile-time constant, so either encoding is correct. Choose
`rep movsb`:

* **One code path** for 8, 16, 24, 40, 256 bytes and for any future
  `size % 8 != 0` aggregate. An unrolled loop needs a second shape for the
  remainder and a second shape for the threshold — three paths, three chances
  to be wrong.
* **Two emitted instructions** (`mov ecx, N` + `rep movsb`, 7 bytes) versus 32
  `mov`s for a 256-byte struct. The emitter is string-based, so each extra
  instruction is also compile-time cost and `b2_*` traffic.
* **Correctness does not depend on alignment** (§4.4). An unrolled `mov rax,
  [rsi+k]` loop does.
* Copies are rare in this language (no struct literals, no struct arrays, no
  by-value calls yet). There is no measured workload in which the startup cost
  matters.

Rough cost, for the record — **estimates, not measurements**: `rep movsb` has
~30–45 cycles of startup on Intel ERMSB then moves ~32 B/cycle; an unrolled
`mov r64` loop runs ~8 B/cycle on this machine class. Crossover is around 64–96
bytes.

| size | `rep movsb` (2 insns) | unrolled qwords | verdict |
|---|---|---|---|
| 8 | ~35 cycles | 2 insns | `rep` loses ~30 cycles, once per copy |
| 16 | ~35 | 4 insns | `rep` loses ~28 |
| 24 | ~38 | 6 insns | `rep` loses ~25 |
| 40 | ~42 | 10 insns | `rep` loses ~18 |
| 64 | ~50 | 16 insns | parity |
| 128 | ~55 | 32 insns | `rep` wins |
| 256 | ~60 | 64 insns (≈150 B of code) | `rep` wins clearly |

If a benchmark ever shows struct copies matter, the drop-in upgrade is: keep
`.agg`, and for `size <= 64` emit `mov r11, [rsi+k]` / `mov [rdi+k], r11` pairs
(`r11` is free — no emitted instruction in the backend uses `r10`/`r11`), then a
byte tail loop for `size % 8`. Do not do this before there is a measurement;
it triples the surface area of the one new code path.

### 4.2 DF must be assumed clear

`rep movsb` copies **forward** while `DF = 0` and backward while `DF = 1`.
Verified for this toolchain:

* No `std` anywhere: `grep -rnE '\bstd\b' compiler/*.asm runtime/*.asm` → no
  hits; `cld` is not needed and is not emitted either.
* The compiler already depends on this itself: `rep movsb` at
  `lexer.asm:244`, `main.asm:177/682/698`, `mem.asm:189/254/651` and
  `rep stosq` at `type.asm:76`.
* Generated programs link `/NODEFAULTLIB` (no CRT to set or clear flags,
  `main.asm:105`) and execute no inlined asm, so `DF` can only be 0.
* The Windows x64 ABI requires `DF = 0` on function entry and exit, so any
  future call into `runtime/` cannot smuggle it in.

Therefore the copy sequence must **not** emit `cld` (it would be dead weight)
and must not assume `DF = 1`. If an inline-asm feature ever lands, this
assumption becomes part of *its* contract.

### 4.3 Size, alignment, and the zero/huge guard

* Size source: `ty_size(NA_TTYPE of the destination)`. Both sides are the same
  struct (§2), so source and destination sizes agree by construction. Never use
  the source node's size — the destination is what is being written.
* Sizes are always multiples of 8 and at least 8: `sm_resolve_structs` sums
  `align8(field_size)` and forces a minimum of 8 (`sema.asm:890-896`), field
  offsets are `align8` (`sema.asm:951`), and `ty_array` = `elem_size * len`.
  `rep movsb` does not care, so the code needs no remainder handling; a future
  `size % 8` aggregate will still copy correctly.
* Alignment: every aggregate local is 8-byte aligned (`sm_slot_bytes`,
  `sema.asm:211`, rounds to 8; `rbp` is 16-aligned after the prologue), every
  field offset is a multiple of 8, and `rep movsb` has no alignment
  requirement. Nothing to assert at runtime.
* **Count safety.** `rep movsb` with `rcx = 0` performs zero iterations (the
  repeat prefix tests the count first) — a 0-byte copy is a no-op, not a 2^64
  sweep. The dangerous input is a *garbage or negative* count, because a
  32-bit `-1` sign-extended into `rcx` sweeps 2^64 bytes. Two rules:
  1. emit the count with **`mov ecx, N`** (32-bit, zero-extending). Do not use
     `mov rcx, N` — it is the sign-extending encoding and it is what makes a
     bogus size catastrophic instead of harmless.
  2. keep the compile-time `test eax, eax / jz .done` skip. `ty_size` returns 0
     for an out-of-range or unresolved type index; skipping keeps the emitted
     code honest even if `ty_is_agg` and `ty_size` ever disagree.
* Overlap: source and destination are distinct frame objects (or distinct
  fields), so forward copy is always correct. `a = a;` (identical address) is
  also correct under a forward copy — every byte reads what it just wrote.
  Self-assignment stays legal and needs no special case; there is no aliasing
  construct in the language that could produce a partial overlap today.

### 4.4 No new frame slots

The sequence uses no temporary and no stack push, so:
`FRAME_LOCAL_MAX` (3904) accounting is unchanged, `cg_temp` is untouched, and a
copy can never push the frame over what sema validated.

---

## 5. Guard rails (this is the part that is easy to skip)

Enabling struct assignability opens **four** holes that `E0101` was closing by
accident. All four must be closed in the same change; three of them currently
produce **silent garbage or a compiler crash**, not an error.

### 5.1 Aggregate parameters → `E0202`

`check_fn`'s parameter loop (`sema.asm:1046`, before `call ty_kind`):

```asm
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        call    ty_is_agg
        test    eax, eax
        jz      .parm_scalar
        mov     ecx, [r12+NA_TTYPE]
        call    tail_agg
        mov     rcx, r12
        mov     edx, E_AGGVAL
        call    err_node
        mov     rdi, [rbp-40]
.parm_scalar:
```

Without it, `take(a)` compiles and prints a pointer as an `Int`
(verified: `258500327616`). The caller-side argument store is `mov [rbp-arg],
rax` (`codegen.asm:1090`) — 8 bytes of an address into an 8-byte slot — and the
callee re-loads it as the first field.

### 5.2 Aggregate return types → `E0202`

`check_fn` entry (`sema.asm:1023`, right after `mov [sm_curfn], rcx`):

```asm
        mov     eax, [rcx+NA_D]
        mov     [rbp-56], eax
        mov     ecx, eax
        call    ty_is_agg
        test    eax, eax
        jz      .ret_ok
        mov     ecx, [rbp-56]
        call    tail_agg
        mov     rcx, [rbp-32]
        mov     edx, E_AGGVAL
        call    err_node
.ret_ok:
        mov     rcx, [rbp-32]               ; ty_is_agg clobbered rcx
```

The `mov rcx, [rbp-32]` is load-bearing: `check_fn` uses `rcx` for the fn node
a few lines later (`mov r12, [rcx+NA_B]`), and without the reload every function
with parameters crashes the compiler. (Also note `[rbp-56]` is otherwise unused
in `check_fn`'s 160-byte frame — verified.)

Rejecting at the *declaration* is enough: no call can then have aggregate type.
Do not try to reject at the `return` statement: `E0108` there would still let
`P q = make();` type-check as an unknown-typed call.

### 5.3 Global aggregates → `E0300`

`sema_run` `.p1_glob` (`sema.asm:599`), before the global record is filled in:

```asm
.p1_glob:
        mov     eax, [r12+NA_TTYPE]
        mov     ecx, eax
        call    ty_is_agg
        test    eax, eax
        jz      .p1_glob_reg
        lea     rcx, [rel t_agg_global]
        call    tail_str
        mov     rcx, r12
        mov     edx, E_UNIMPL
        call    err_node
.p1_glob_reg:
```

Two independent reasons `global P g;` must not reach codegen:

1. `emit_globals` (`codegen.asm:2102`) emits exactly one `dq <value>` per
   global — 8 bytes for a 16-byte struct.
2. `cg_addr`'s `.global` path (`codegen.asm:361`) ends with `t_closeb`
   (`"], rax"`), the *store* trailer, so it emits
   `lea rax, [rel astra_g_g], rax` — invalid asm, NASM exits 3. This is a
   pre-existing bug that only struct globals can reach.

Fixing globals properly is a follow-up (§9.4); `E0300` keeps the failure loud.

### 5.4 Compound assignment on aggregates → `E0119`

`check_expr .assign` (`sema.asm:1793`), immediately after the `FL_CONST` check,
before the RHS is checked:

```asm
.as_no_const:
        ; `+=` and friends read-modify-write a value; a struct has no value
        cmp     dword [r12+NA_OP], TT_ASSIGN
        je      .as_rhs
        mov     ecx, [rbp-40]
        call    ty_is_agg
        test    eax, eax
        jz      .as_rhs
        lea     rcx, [rel t_compound]
        call    tail_str
        mov     rcx, [r12+NA_A]
        mov     edx, E_AGGOP
        call    err_node
        mov     rdi, [rbp-40]
        jmp     .as_err
.as_rhs:
```

Without it, `a += b;` passes sema (same `sid` now!) and codegen runs the
integer read-modify-write on two **addresses** — verified SIGSEGV, exit 139.
`++`/`--` is already safe (`check_expr .incdec` requires `TY_INT`/`TY_FLOAT`).

`E0119` (`E_AGGOP`) is the code `STAGE3_CONTRACTS.md` §8 reserves for exactly
this class; do not invent `E0101` here.

---

## 6. Diagnostics registration

`E0119` and `E0202` are **new codes**. `STAGE3_CONTRACTS.md` §8 lists four
places and all four are mandatory — a code missing from `main.asm`'s list is
"no such diagnostic code" in `astra explain` even though the compiler emits it.

1. `compiler/astra.inc` — **keep the file's CRLF line endings**:

```asm
%define E_AGGOP         119  ; E0119 (operation not defined for aggregates)
%define E_AGGVAL        202  ; E0202 (unsupported: aggregate by value)
```

2. `compiler/diagnostics.asm` — two 24-byte `codetab` entries (after
   `E_REDEF_STRUCT`), `%define CODE_COUNT 25` → `27`, and four strings:

```asm
        dd E_AGGOP,     1
        dq cs_aggop,    ct_aggop
        dd E_AGGVAL,    1
        dq cs_aggval,   ct_aggval
...
cs_aggop:     db "E0119", 0
cs_aggval:    db "E0202", 0
...
ct_aggop:     db "operation not defined for aggregates", 0
ct_aggval:    db "unsupported: aggregate by value", 0
```

3. `compiler/main.asm:113` — `codes` (keep it sorted, `astra explain` scans it):

```asm
codes:  dd 1,2,3,100,...,117,119,200,201,202,300,901,0
```

4. `docs/LANGUAGE_SPEC.md` §9 table — add both rows.

`E0300` and `E0101` already exist; §5.3/§8 reuse them.

Tail texts are what the fixtures grep, so they are part of the contract:

* `E0202` → `" pass Ptr[Point] instead"` — built from the type name by the new
  `tail_agg` helper (§7 step 5), not a fixed string.
* `E0119` (compound assign) → `"compound assignment needs a numeric target"`.
* `E0300` (global aggregate) → `"global struct variables are not supported in
  this build"`.

---

## 7. Exact edit list

Apply in this order; steps 1–4 are additive and safe to land first, but the
feature only works after step 9, and it is only *safe* after step 5–8.

**1. `compiler/codegen.asm` — emitter strings** (after `t_mov_rcx`, line 104):

```asm
t_mov_rsi_rax: db "    mov rsi, rax", 10, 0
t_mov_rdi_rax: db "    mov rdi, rax", 10, 0
t_mov_ecx_n:   db "    mov ecx, ", 0
t_rep_movsb:   db "    rep movsb", 10, 0
```

**2. `compiler/codegen.asm` — `cg_addr`** (line 341): add the two
`N_VARDECL`/`.ident` lines from §3.3.

**3. `compiler/codegen.asm` — `cg_expr .ident`** (line 578): prepend the
`ty_is_agg` / `cg_addr` block from §3.1, label the old body `.id_scalar:`.

**4. `compiler/codegen.asm` — `store_to`**: the `ty_is_agg` test + `mov rcx,
[rbp-8]` at the top (§3.2), `jmp .done` at the end of the `.global` path, and
the `.agg` block immediately before `.done:`.

**5. `compiler/sema.asm` — data + `tail_agg` helper**: three strings near
`t_not_struct` (line 109) and the helper before `tail_str` (line 406):

```asm
tx_pass_ptr:    db " pass Ptr[", 0
tx_ptr_end:     db "] instead", 0
t_agg_global:   db "global struct variables are not supported in this build", 0
t_compound:     db "compound assignment needs a numeric target", 0
```

```asm
; ---------------------------------------------------------------------------
; tail_agg(ecx = aggregate type) -> dg_tail " pass Ptr[<name>] instead"
; ---------------------------------------------------------------------------
tail_agg:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 48
        mov     [rbp-8], ecx
        call    b2_reset
        lea     rcx, [rel tx_pass_ptr]
        call    b2_cstr
        mov     eax, [rbp-8]
        call    type_name
        mov     rcx, rax
        call    b2_puts
        lea     rcx, [rel tx_ptr_end]
        call    b2_cstr
        mov     rcx, [b2_ptr]
        mov     rdx, [b2_len]
        call    diag_set_tail
        leave
        ret
```

(`b2_puts(rcx = ptr, rdx = len)` — `type_name` returns both, so no `strlen`.)

**6. `compiler/sema.asm` — `type_name`** (line 119): wrap it (§2.3):

```asm
type_name:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        mov     [rbp-8], eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_STRUCT
        jne     .prim
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     rdx, [rax+8]
        mov     rax, [rax]
        leave
        ret
.prim:
        mov     eax, [rbp-8]
        leave
        jmp     type_name_prim

type_name_prim:
        <existing body, unchanged>
```

`sm_struct_at` returns the entry with the name at `+0` / length at `+8`
(`sema.asm:659`, layout comment at `sema.asm:650`).

**7. `compiler/sema.asm` — `types_assignable`** (§2.2).

**8. `compiler/sema.asm` — the three rejections** (§5.1, §5.2, §5.3) and the
compound-assignment guard (§5.4).

**9. Diagnostics registration** (§6), then `bash tools/build_compiler.sh`.

Nothing else changes. In particular **do not** touch `zero_var`, `ty_size`,
`sm_slot_bytes`, `emit_fn`'s parameter stores, or `parse_type_at`.

---

## 8. Tests

### 8.1 Move the five already-written fixtures

`tests/stage3_struct/pending/` holds five fixtures written for exactly this
feature; their `.expected` files were hand-derived by the author and are
**correct** — verified byte-for-byte against the prototype, so they move to
`tests/run/` **without editing either file**:

| from `tests/stage3_struct/pending/` | to | covers |
|---|---|---|
| `struct_copy_init.ast/.expected` | `tests/run/` | decl-with-init, source unchanged, `b.x + b.y` |
| `struct_copy_assign.ast/.expected` | `tests/run/` | plain assignment statement |
| `struct_copy_independence.ast/.expected` | `tests/run/` | **the** value-semantics test: mutate copy, then original, both directions |
| `struct_copy_nested_depth2.ast/.expected` | `tests/run/` | struct field copy at depth 2 |
| `struct_copy_nested_depth3.ast/.expected` | `tests/run/` | depth 3, **40 bytes** copied (`Top` = `Mid` + `foot`), first/last plain fields checked |

Strip the `// PENDING — blocker:` header comment from the `.ast` files as part
of the move (the assertions below are unchanged by that).

### 8.2 Add two run fixtures

`tests/run/struct_copy_three_fields.ast` (3 fields, 24 bytes, both spellings,
independence both directions):

```astra
struct V {
    Int x;
    Int y;
    Int z;
}

process main() -> Void {
    V a;
    a.x = 1;
    a.y = 2;
    a.z = 3;

    V b = a;
    b.z = 300;

    io.println(a.x);   // 1
    io.println(a.y);   // 2
    io.println(a.z);   // 3
    io.println(b.x);   // 1
    io.println(b.y);   // 2
    io.println(b.z);   // 300

    V c;
    c = a;
    a.y = 20;
    io.println(c.y);   // 2
    io.println(a.y);   // 20
}
```

`tests/run/struct_copy_wide.ast` (flat 40 bytes, five fields — fails if the copy
truncates at 8/16/32 bytes or stops at two registers):

```astra
struct Big {
    Int a;
    Int b;
    Int c;
    Int d;
    Int e;
}

process main() -> Void {
    Big g;
    g.a = 101;
    g.b = 102;
    g.c = 103;
    g.d = 104;
    g.e = 105;

    Big g2 = g;
    g2.a = 1;
    g2.e = 9;

    io.println(g.a);    // 101
    io.println(g.b);    // 102
    io.println(g.c);    // 103
    io.println(g.d);    // 104
    io.println(g.e);    // 105
    io.println(g2.a);   // 1
    io.println(g2.b);   // 102
    io.println(g2.c);   // 103
    io.println(g2.d);   // 104
    io.println(g2.e);   // 9
}
```

(Sizes: `V` = 24 B, `Big` = 40 B, `struct_copy_nested_depth3`'s `Top` = 40 B,
`struct_copy_nested_depth2`'s `Outer` = 16 B. Every `.expected` above was
produced by the prototype and diffed against the comments.)

### 8.3 Diagnostics fixtures

| fixture | expected first line |
|---|---|
| `tests/diagnostics/struct_copy_mismatch.*` ← copy of `tests/stage3_struct/diag/copy_mismatched_structs.*` | `error[E0101]: type mismatch` |
| `tests/diagnostics/struct_param.ast` (`take(P v)`, `take(a)`) | `error[E0202]: unsupported: aggregate by value` |
| `tests/diagnostics/struct_return.ast` (`-> P`, `return p`, `P q = make();`) | `error[E0202]: unsupported: aggregate by value` |
| `tests/diagnostics/struct_global.ast` (`global P g; g.x = 1`) | `error[E0300]: not implemented in this build` |
| `tests/diagnostics/struct_compound.ast` (`a += b;`) | `error[E0119]: operation not defined for aggregates` |

The runner also asserts that `build` fails and leaves no `.exe`, so
`struct_return` is the fixture that pins "no dangling-struct copy at
codegen time".

### 8.4 Why these tests would catch the plausible mistakes

| mistake | caught by |
|---|---|
| copy aliases instead of moving bytes (implemented as pointer reuse) | `struct_copy_independence` (mutates both sides) |
| copy only 8 bytes (single `mov`) | `struct_copy_three_fields` (field 3), all nested fixtures, `struct_copy_wide` |
| copy only 16 bytes / stops after `rsi`+`rdi` | `struct_copy_nested_depth3` (40 B), `struct_copy_wide` (40 B) |
| destination address never computed (`N_VARDECL` gap in `cg_addr`) | every decl-with-init fixture — src == dst makes the copy a no-op, so `b.x` reads `a.x`'s pre-mutation value; `struct_copy_init` fails |
| size taken from the source node / from a stale register | `struct_copy_wide` last field, `struct_copy_nested_depth3` `foot` |
| assignability by layout instead of `sid` | `struct_copy_mismatch` |
| `+=` left reachable | `struct_compound` (was a SIGSEGV) |
| struct params/returns left reachable | `struct_param` / `struct_return` (was garbage, then a dangling read) |

---

## 9. Out of scope (deliberately)

**9.1 By-value parameters and returns.** Needs an ABI (callee-side copy from a
caller slot, or a hidden destination pointer in `rdi`) plus a decision about
`E0202`'s tail. `E0202` marks the boundary; `pending/struct_param.ast` and
`pending/struct_return.ast` already hold the target semantics and should stay in
`pending/` until then.

**9.2 `String` fields copy as handles.** A `String` local/field is an 8-byte
pointer to a descriptor (`cg_expr .strlit` + `t_prns`: `[rax]` = length,
`[rax+8]` = bytes). A struct copy therefore copies the *pointer*; both structs
see the same descriptor. That is unobservable today (descriptors are interned
literals and nothing mutates them), but it is a shallow copy: document it in
`LANGUAGE_SPEC` rather than pretending it is deep.

**9.3 `==`, `io.print(struct)`, arithmetic on structs** remain `E0101` (they
should be `E0119` per `STAGE3_CONTRACTS.md` §8) and `io.println(a)` now prints
the *address* rather than the first field, because `cg_expr .ident` changed.
Both are the same follow-up: an aggregate guard at the top of `check_expr`
`.binop` and in the builtin argument check, using `E_AGGOP`.

**9.4 Global aggregates.** `emit_globals` must emit `size` bytes (e.g.
`times N db 0` or `dq` × N/8) and `cg_addr`'s `.global` path must end with
`t_leaend` (`"]"`, already defined at `codegen.asm:67`) instead of `t_closeb`.
Until then `E0300` (§5.3).

**9.5 Arrays.** `ty_is_agg` covers `TY_ARRAY`, so whole-array copy
(`Int[3] b = a;`) already works through this same code path — verified — but
there is no index expression in the parser, so nothing observable can be done
with it. `E0118`/`N_INDEX` are a separate task.

**9.6 Deduping type names.** `ps_name_id`'s pointer comparison (§1.2) allocates
one type-table entry per *occurrence* of a type name. Harmless for
`types_assignable` after §2, but it burns `TY_MAX` (256) entries and it is why
the pre-fix diagnostics were unreadable. A separate cleanup (compare
`(ptr,len)` by content) is worth doing, but it must not be a prerequisite for
this feature.

---

## 10. Verification log (prototype, scratch copy, repo untouched)

| check | result |
|---|---|
| Repro on `fb01e03` | `error[E0101]`, `expected unknown, found unknown`, `check` exit 1 |
| All 9 edits applied, `bash tools/build_compiler.sh` | builds clean, no NASM warnings |
| `tests/run/struct_copy_*.ast` (5 moved + 2 new) | pass, output == the hand-derived `.expected` |
| `tests/diagnostics/struct_{param,return,global,compound,mismatch}` | `E0202`, `E0202`, `E0300`, `E0119`, `E0101` resp. |
| full suite `bash tests/run_tests.sh` | **42/42** (30 committed + 12 new) |
| `astra explain E0119` / `E0202` | `operation not defined for aggregates` / `unsupported: aggregate by value` |
| sema half only (`types_assignable` without codegen) | compiles, prints `11 / 0` for `t1`-style program: `b = a;` stores `&a` (`mov [rbp-32], rax`). **The codegen half is mandatory**; there is no partial credit here |
| `q = make()` before the `E0202` guard | printed `5` from a dangling stack address |
| `take(a)` before the `E0202` guard | printed `258500327616` |
| `a += b;` before the `E0119` guard | `check` ok, generated program SIGSEGV |
| `global P g;` before the `E0300` guard | NASM: `invalid combination of opcode and operands`, exit 3 |
| DF | no `std` in `compiler/` or `runtime/`; no CRT (`/NODEFAULTLIB`) |

---

## 11. Reviewer checklist

1. `types_assignable` compares `ty_sid`, not ids, and only after `ty_kind == TY_STRUCT`.
2. `cg_expr .ident` returns an address for aggregates **and** `.member` still does.
3. `store_to` decides aggregate-vs-scalar **before** any register is assumed, and reloads `rcx` from `[rbp-8]` after `ty_is_agg`.
4. `.global`'s fall-through into `.agg` is cut with `jmp .done`.
5. The emitted count is `mov ecx, N` (not `mov rcx, N`).
6. `cg_addr` handles `N_VARDECL`; no duplicated `lea` logic elsewhere.
7. `zero_var`, `emit_fn` param stores, `slot_off`, `ty_size` untouched.
8. `E0202` (`E_AGGVAL 202`) and `E0119` (`E_AGGOP 119`) registered in all four places, `CODE_COUNT` bumped to 27.
9. `type_name` calls `ty_kind` first — it does not compare the type id against `TY_STRUCT`.
10. Both spellings of copy are covered by fixtures, plus `struct_compound`, `struct_param`, `struct_return`, `struct_global`, `struct_copy_mismatch`.
11. Suite green from a clean build, and `git diff` touches only the six compiler files (§7) plus fixtures.
