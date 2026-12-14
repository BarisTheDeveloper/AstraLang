# Nested struct support in Astra — observed behaviour and fix specification

Status: investigation complete on `stage3-wip` @ `fb01e03`, compiler built with
`bash tools/build_compiler.sh`. Every claim below is backed by a program that was
compiled and run; the exact stdout/exit code is recorded. Test programs were
written outside the repo (scratch dir) so nothing in the tree was touched except
this document.

**Headline: depth-2 and depth-3 nesting already work — the offsets are correct and
`cg_addr` accumulates them correctly. What is broken is the *resolver*, and only
for three shapes: (a) a struct whose field type is declared later, (b) a struct
whose field is an *array* of a struct, (c) self/mutual reference. All three fail
*silently*: the struct size stays `-1`, the local is then given a **zero-byte**
slot at `[rbp-0]` and the program either corrupts the frame or segfaults.
Value-semantics copy and `print(struct)` are unimplemented/mis-reported, not
mis-laid-out.**

---

## 1. What was run, and what actually happened

All programs are `#use std.io` + `process main()`. `run` prints a `built …exe`
line on stdout first (the test harness strips it); exit codes below are the real
process codes, captured without a pipe.

| # | program | actual result |
|---|---|---|
| 1 | the task's program: `struct V{Int x;Int y;} struct P{V pos;Int hp;}` then `p.pos.x=100; p.pos.y=200; p.hp=50;` printed | **`100` `200` `50`, exit 0.** Correct. |
| 2 | depth 3: `struct Q{Int id;P body;Int tail;}` `q.id=1; q.body.pos.x=10; q.body.pos.y=20; q.body.hp=30; q.tail=40` | `1 10 20 30 40`, exit 0. Correct. |
| 3 | depth 3 with a non-zero offset at every level: `C{c0;B b;c1}`, `B{b0;A a;b1}`, `A{a}` | `1 2 3 4 5`, exit 0. Correct (`c.b.a.a` → `add rax,8; add rax,8`). |
| 4 | nested field in every position (first / middle / last / only / twice) | `1`…`13`, exit 0. Correct. |
| 5 | nested `Float` field (`V{fx,y}`, `P{V pos; Float f}`) | `1.5 2 2.5`, exit 0. Correct. |
| 6 | **inner struct declared *after* the outer** (`struct P{V pos;Int hp;} struct V{Int x;Int y;}`) | **`9` `8` `9` then SIGSEGV, exit 139.** Expected `7 8 9`. |
| 7 | three-level forward chain `A{B b} B{C c;Int pad} C{Int x}` (`a.b.c.x=12; a.b.pad=13`) | **`13` `13`, exit 0.** Expected `12 13`. Silent wrong values. |
| 8 | **self-reference** `struct Node{Node next;Int v;}` | accepted (`astra check` → `ok`, exit 0), builds, prints `5`, exit 0 |
| 9 | **unknown field type** `struct A{Bogus b;Int x;}` | accepted, prints `4`, exit 0 (no E0111) |
| 10 | **array of a struct as a field** `struct A{V[2] vs;Int t;}` (`a.t=5`) | prints `5` but the store is at `[rbp-8+32]` = `rbp+24`, i.e. **above the frame**; only 8 of 40 bytes reserved |
| 11 | `q = p;` where both are `P` (identical type) | `error[E0101]: type mismatch … expected unknown, found unknown`, exit 1 |
| 12 | `a = a;` (same variable) | compiles (identity check passes) |
| 13 | `io.println(p.pos)` | builds, prints `413123214584` (an address) — contract wants E0119 |
| 14 | `io.println(p)` | prints `0` (first 8 bytes of the struct as Int) — contract wants E0119 |
| 15 | `global P g;` + `g.pos.x = 1` | **NASM rejects the generated asm** (`lea rax, [rel astra_g_g], rax`), exit 3 |
| 16 | 72 type-name uses then `B b; b.y = 7` | `error[E0112]: no such field` — the 65th+ name id silently aliases name id 0 |
| 17 | 600-field struct | fields past 256 silently dropped → `E0112` on `f599` |
| 18 | 11-level nesting | accepted and **works** (contract limit is 8, `E0203`) |

Finding 1 is the important negative result: **nested member access is not broken
at depth 2.** It is broken only when the resolver fails to size the containing
struct.

---

## 2. Layout vs codegen: which is which

### 2.1 The codegen side is correct

`cg_addr` (`compiler/codegen.asm:332`) handles `N_MEMBER` by recursing on the
base and then adding the node's own field offset:

```
.member:
        mov     rax, [rbp-16]
        mov     rcx, [rax+NA_A]
        call    cg_addr                     ; base address
        ...
        mov     ecx, [rax+NA_SLOT]          ; this level's field offset
        test    ecx, ecx
        jz      .mem_done
        lea     rdx, [rel t_add_rax]        ; "    add rax, "
        ... EI(offset) ; EN
```

Offsets stored in `NA_SLOT` are **relative to the immediate parent struct**
(`sm_member`, `compiler/sema.asm:2061: mov edx, [r12+24]`), so summing them along
the chain is exactly right. The parser builds a left-associative chain
(`compiler/parser.asm:1739-1753`: `N_MEMBER(A=prev, B=field)`), so `a.b.c.x`
recurses three times and emits `lea [rbp-N]`, `add rax,off_b`, `add rax,off_c`,
`add rax,off_x`. Verified in `d3mid`: `c.b.a.a` → `add rax, 8` then `add rax, 8`.

Two codegen defects do exist, but neither is about accumulation:

* `cg_addr .ident .global` (`codegen.asm:361-371`) closes the `lea` with
  `t_closeb`, which is `"] , rax\n"` (`codegen.asm:72`, shared with the *store*
  path where `], rax` is the value operand). Result:
  `lea rax, [rel astra_g_g], rax` → NASM error. So **any member access rooted at
  a global struct is uncompilable** (finding 15). `t_lea_global`
  (`codegen.asm:1287`) needs its own `"]\n"` terminator.
* `cg_addr` returns 0 for an unsupported base kind and `.member` never checks it,
  so an unsupported base silently adds an offset to garbage.

### 2.2 The resolver is where nesting breaks

`sm_resolve_structs` (`compiler/sema.asm:800`) is documented as four phases:

```
1. name id -> struct id                          (808-825)
2/3. fixed point over struct sizes               (827-906)
4. rewrite TY_NAMED -> TY_STRUCT, recount arrays (908-930)
5. field offsets                                 (932-965)
```

**Defect L1 — `.defer` aborts the whole pass, not just the current struct.**
Inside the per-field loop the three "cannot size yet" exits all jump to `.defer`:

```
        cmp     eax, 64
        jae     .defer                     ; 864  name id out of range
        ...
        cmp     rax, -1
        je      .defer                     ; 868  name maps to no struct
        ...
        cmp     qword [rax+16], -1
        je      .defer                     ; 873  nested struct not sized yet
```

and `.defer` sits **after** the round-termination test, fused with
`.rounds_done`:

```
.st_done:
        cmp     dword [rbp-36], 0          ; 903  any progress?
        jne     .round                     ; 904
.defer:
.rounds_done:                              ; 905-906
```

So the first deferred field ends *all* sizing for the remainder of the pass,
including structs later in the list that have nothing to do with it. In finding 7
(`A{B}`, `B{C}`, `C{Int}`) struct `A` is examined first, `B` is unsized, and the
pass ends before the leaf `C` is ever sized — all three keep `size = -1`. The
round cap is therefore dead code: no reverse-order program ever reaches round 2.

**Defect L2 — `-1` stops being `-1`.**
Struct size is a qword (`+16 = -1`, `sema.asm:747`) but the type table stores a
*dword* size. `ty_fixup_named` (`type.asm:495-496`) writes `-1` as `0xFFFFFFFF`,
and `ty_size` returns it zero-extended (`type.asm:211: mov eax, [rdx+12]`), i.e.
`rax = 4294967295`, **not** `-1`. Everything downstream then computes with a
huge positive number:

* offset pass (`sema.asm:954-958`): `ty_size → 0xFFFFFFFF`, `+7` → `0xFFFFFFFF+7`,
  `& -8` → `0x100000000`; `add r13, rax` makes the cursor `0x100000000`, and
  `mov [rax+24], r13` stores the low 32 bits → **0**. Every field after an
  unsized one therefore gets offset **0** and overlaps it. That is exactly
  finding 6 (`p.hp` lands on `p.pos.x`, so reading `p.pos.x` shows `9`).
* local allocation (`sm_slot_bytes`, `sema.asm:211-227`): `cmp eax, 8 / jae .have`
  is an *unsigned* compare, so `0xFFFFFFFF` passes, `add 7` wraps to `6`,
  `and -8` → `0`; `sm_nslot` is unchanged and the function returns the current
  offset. The variable gets **zero bytes** and its address is the *previous*
  allocation boundary — for the first local, `[rbp-0]`, i.e. the saved `rbp`.
  Writes then clobber the frame: finding 6 stores `p.pos.y` over the return
  address and the process dies on `ret` (exit 139, after having printed).
* zero-initialisation (`zero_var`, `codegen.asm:1594-1599`) repeats the same
  arithmetic and emits **no** stores (`mov qword [rbp-0], 0` never appears).

**Defect L3 — field sizes are read from a cache that is filled *after* sizing.**
The size fixed point uses `ty_size` (`sema.asm:878`) on the field type. For an
array field the type table still holds the parse-time size, because
`ty_recount_arrays` only runs in phase 4 (`sema.asm:930`), *after* sizing. An
array's parse-time size is 0 when its element is a named struct
(`ty_array`, `type.asm:369-372` multiplies the element size that is still 0).
So `struct A{V[2] vs;Int t;}` is sized `8`, not `40`; phase 5 later assigns
`t` offset **32** using the *recounted* array size. Size and offsets disagree by
24 bytes and the object is 8 bytes long (finding 10). The struct size is never
recomputed after the recount.

**Defect L4 — no cycle detection, no limits.**
Nothing distinguishes "declared later" from "is myself": the name map for any
already-parsed struct resolves, and a self-reference just defers forever. Because
`.defer` ends the pass silently, `Node{Node next;}` is accepted with `size = -1`
(finding 8) and `astra check` exits 0. Likewise `MAX_STRUCT` (64) and
`MAX_FIELDS` (256) are enforced by *silently stopping* (`sema.asm:737-739`,
`756-758`), there is no depth limit (finding 18), and no size limit — `E0203`
from `docs/STAGE3_CONTRACTS.md` §3.2 is not defined in `astra.inc` at all.

### 2.3 Why copy and print fail (codegen-adjacent, not layout)

* `ps_name_id` (`parser.asm:520-563`) interns type names by **token pointer**
  (`cmp rsi, [rbp-8]`, line 538). Two occurrences of `V` live at different source
  offsets, so each use creates a fresh name id → a fresh `TY_NAMED` entry →
  a **distinct type index per use site**. `ty_named`'s de-duplication
  (`type.asm:428-442`) never fires. Struct types therefore have no stable
  identity: `types_assignable` (`sema.asm:1457`) compares indices, so `q = p`
  fails while `a = a` passes (findings 11, 12). The same fault makes the 65th+
  type-name use alias name id 0 (finding 16, `ps_name_id .full` returns 0).
* `type_name` (`sema.asm:119-170`) has no `TY_STRUCT` case, hence the useless
  "expected unknown, found unknown" message.
* There is no aggregate copy path at all: `codegen.asm:.as_plain` (1004) and
  `.vardecl` (1679) both end in `store_to`, which emits a single 8-byte store.
  (Unreachable today only because sema rejects the assignment first.)
* `io.println(struct)` is not rejected (findings 13, 14): the builtin arg check
  accepts anything assignable to `TY_ANY`, and `cg_expr .member`/`.ident`
  leave an address or a first-field value in `rax`, which `astra_print_int`
  happily prints.

---

## 3. The alignment invariant, stated

Every type this stage can store has size 8 except `Void`/`Any` (size 0) and
aggregates, and **every aggregate size is a multiple of 8**. So:

> **Invariant S.** For a struct `S` with fields `f0 … fn-1` in declaration order:
> `offset(f0) = 0`; `offset(f_{i+1}) = offset(f_i) + size(f_i)`;
> `size(S) = max(8, Σ size(f_i))`. `size(f) = 8` for every primitive, pointer and
> `String`; `size(f) = size(T)` for a struct field and
> `size(T) · len` for an array field. Because both terms are already multiples of
> 8, `align_up(x, 8) == x` on every field and on the total: **there is never
> padding between fields, and `size(S)` is the sum of the field sizes rounded up
> to 8.**

Consequences that the code relies on:

* every field offset and every struct size is a multiple of 8;
* the address of any leaf in a member chain is
  `base(root) + Σ offset(field_i in its *parent*)` — which is precisely what
  `cg_addr` computes, and why it needed no change for nesting;
* a struct's own size is what `sm_slot_bytes`/`zero_var`/`emit_globals` must use
  verbatim; any of them using a different number (a stale cache, `-1`, an
  array's pre-recount size) breaks `Invariant S` silently.

Verified offsets (from the generated `.asm`, all correct):

| nesting | struct | offsets | size |
|---|---|---|---|
| depth 2 | `V{x,y}` | x 0, y 8 | 16 |
| depth 2 | `P{V pos; Int hp}` | pos 0, hp 16 | 24 |
| depth 2 | `A{Int a; V v}` / `B{V v}` / `C{V p; V q}` / `D{Int a; V v; Int b}` | a 0, v 8 / v 0 / p 0, q 16 / a 0, v 8, b 24 | 24 / 16 / 32 / 32 |
| depth 3 | `Q{Int id; P body; Int tail}` | id 0, body 8 (x 8, y 16, hp 24), tail 32 | 40 |
| depth 3 | `C{c0; B b; c1}`, `B{b0; A a; b1}` | c0 0, b 8 (b0 8, a 16, b1 24), c1 32 | 40 |
| depth 11 | 11 × `{S inner; Int tag}` | accumulates 8 per level | 96 |

**Invariant S currently holds for every struct whose fields are all sized.** It
is violated exactly in the three cases of §2.2 — with `size = -1` the invariant
degenerates to "size 0, all offsets 0".

---

## 4. Fix specification

Order matters: 4.1 must land before 4.2/4.3, because the offset pass may only
run on fully sized structs.

### 4.1 Resolver: one ordered pipeline, defer per struct, then prove everything resolved

**(a) `.defer` must skip only the current struct.** In `sm_resolve_structs`,
retarget the three `jmp .defer` at `sema.asm:864, 868, 873` to a new label placed
immediately before `.st_next`, and record *why*:

```
; new locals: [rbp-60] = defer reason (0 none, 1 unknown name, 2 nested unsized)
.st_defer:
        mov     dword [rbp-60], 1          ; or edx from the branch that failed
        jmp     .st_next
```

for the nested case `mov dword [rbp-60], 2` first. Delete the `.defer:` label at
905 so `.st_done` falls through to the new post-check.

**(b) The round cap must be the struct count, not 8** (`sema.asm:831-832`).
A reverse-ordered chain needs one round per level:

```
        cmp     dword [rbp-32], MAX_STRUCT
        ja      .rounds_done
```

**(c) After the fixed point, reject every struct that is still unsized.** Today
this is where the silent `size = -1` escapes. The struct entry is exactly 32
bytes (`ST_SIZE 32`, `sema.asm:654`), so keep a parallel array rather than
changing the layout:

```
section .bss
sm_struct_node: resq MAX_STRUCT            ; declaration node, for diagnostics
```

fill it in `sm_collect_structs` right after `mov r13, rax` (line 742):

```
        mov     rax, [sm_nstruct]
        lea     rdx, [rel sm_struct_node]
        mov     [rdx+rax*8], r12           ; note: before inc [sm_nstruct]
```

then, at `.rounds_done`:

```
.no_progress:
        xor     ebx, ebx
.chk:
        cmp     rbx, [sm_nstruct]
        jae     .chk_done
        mov     ecx, ebx
        call    sm_struct_at
        cmp     qword [rax+16], -1
        jne     .chk_next
        lea     rdx, [rel sm_struct_node]
        mov     rcx, [rdx+rbx*8]           ; the N_STRUCT node
        cmp     byte [rel sm_struct_defer+rbx], 2
        je      .chk_cycle
        mov     edx, E_TYPE_NAME           ; E0111 unknown type name
        call    err_node
        jmp     .chk_next
.chk_cycle:
        mov     edx, E_CYCLE               ; new E0118 (see 4.7)
        call    err_node
.chk_next:
        inc     ebx
        jmp     .chk
.chk_done:
```

`E0111` is what `tests/stage3_struct/diag/self_referential.expected_err` and
`mutual_recursive.expected_err` already pin; a cycle-specific code is better
(the contract's "no self-reference" is a *design* limit, not a typo) — pick one
and make the two fixtures agree, since they live in the sibling suite.

**(d) Enforce the documented limits** (`docs/STAGE3_CONTRACTS.md` §3.2) instead of
silently truncating: `MAX_STRUCT` (line 738), `MAX_FIELDS` (line 757) and a new
`FRAME`-style size check must `err_node(..., E_TOOBIG)`; nesting depth ≤ 8 needs
either a recursive depth counter during sizing (with `sm_type_size` in 4.2 it is
cheap: pass depth in `edx`, fail the field at `edx > 8`) or a post-pass DFS.

### 4.2 `sm_type_size` — authoritative size for layout, no cache

The layout pass must not read a cache that phase 4 has not filled yet (§2.2 L3).
Add a sema-local recursive sizer (it needs the struct table, so it cannot live in
`type.asm`):

```
; sm_type_size(ecx = type index) -> rax = bytes, or -1 when unsized
sm_type_size:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 64
        mov     [rbp-8], ecx
        mov     [rbp-24], rbx
        call    ty_kind
        cmp     eax, TY_ARRAY
        je      .arr
        cmp     eax, TY_STRUCT
        je      .st
        mov     ecx, [rbp-8]
        call    ty_size                    ; primitive / pointer: cached value is final
        mov     eax, eax                   ; zero-extend to rax
        jmp     .out
.st:
        mov     ecx, [rbp-8]
        call    ty_sid
        call    sm_struct_at
        mov     rax, [rax+16]              ; authoritative, qword, may be -1
        jmp     .out
.arr:
        mov     ecx, [rbp-8]
        call    ty_elem
        mov     ecx, eax
        call    sm_type_size
        cmp     rax, -1
        je      .out
        mov     rbx, rax
        mov     ecx, [rbp-8]
        call    ty_len
        imul    rax, rbx                   ; elem size * length
.out:
        mov     rbx, [rbp-24]
        leave
        ret
```

Field type must already be `TY_STRUCT` when this runs, so **run the
`TY_NAMED → TY_STRUCT` rewrite before the size fixed point**, with size 0, and run
a size refresh afterwards:

1. map name ids (unchanged, 808-825)
2. **early** `ty_fixup_named(nameid, sid, 0)` sweep — establishes kind + sid only
3. size fixed point using `sm_type_size` for *every* field (drop the
   `TY_NAMED`/`ty_size` split at 856-879; `sm_type_size` covers both, and treat
   `-1` as `.st_defer` reason 2)
4. post-check (4.1c)
5. `ty_recount_arrays` (930) — arrays now get their real sizes for codegen
6. new size refresh: for each struct `ty_set_struct_size(sid, size)` writes
   `[ty_tab entry+12] = size` for every `TY_STRUCT` entry with that sid, so
   `ty_size` is authoritative for `zero_var`, `sm_slot_bytes` and copy after
   resolution. (`ty_fixup_named` cannot be reused — it only rewrites entries
   whose kind is still `TY_NAMED`, `type.asm:487`.)

### 4.3 Offset pass: use `sm_type_size`, never `ty_size`, and assert

`.off_loop` (`sema.asm:945-961`) becomes:

```
        mov     ecx, [rbp-40]
        call    sm_field_at
        mov     [rbp-64], rax
        add     r13, 7
        and     r13, -8
        mov     [rax+24], r13              ; offset (dword: struct max is 4096)
        mov     ecx, [rax+16]
        call    sm_type_size
        cmp     rax, -1
        je      .layout_bug                ; unreachable after 4.1c
        add     rax, 7
        and     rax, -8
        add     r13, rax
```

and at `.off_next` assert `Invariant S`: `size == align_up(last_offset + last_size, 8)`
(a mismatch is an internal error, not a user error — emit the compiler's
`internal error` path, not an `E*` code). This is the assert the contract asks
for and the one that would have caught L2/L3 on day one.

### 4.4 `sm_slot_bytes` / `zero_var`: refuse an unsized object

Neither may ever see `0xFFFFFFFF` again, but they must fail loudly rather than
allocate zero bytes:

```
; sm_slot_bytes, before the align-up (sema.asm:215)
        cmp     eax, 8
        jae     .have
        mov     eax, 8
.have:
        cmp     eax, FRAME_LOCAL_MAX
        ja      .too_big                   ; E0201 already exists and is reported
                                           ; by the caller at sema.asm:1437
```

and `zero_var` (`codegen.asm:1594-1599`) must assert `size != 0xFFFFFFFF` and
`size >= 8`; with 4.2 in place `ty_size` is final by then.

### 4.5 Nested member chains in `cg_addr`

**The accumulation logic needs no change** — it is correct at any depth (§2.1).
Two repairs:

1. close the global `lea` correctly: add `t_lea_close: db "]", 10, 0` and use it
   at `codegen.asm:368` instead of `t_closeb`, so the emitted line is
   `lea rax, [rel astra_g_<name>]`;
2. make `.member` fail closed:

```
        mov     rcx, [rax+NA_A]
        call    cg_addr
        test    rax, rax                   ; returns 0 for an unsupported base
        jz      .bad_base
        ...
.bad_base:
        ; sema should already have rejected this (E0113); emit nothing
```

Also document in the `cg_addr` header that `NA_SLOT` on `N_MEMBER` is a
*parent-relative* byte offset, not a frame slot, and that the return value is a
status flag, not an address.

### 4.6 Nested copying (value semantics) — only after the type-identity fix

Three pieces, in this order:

**(a) Stable struct type identity.** `ps_name_id` must intern by text
(`parser.asm:538`):

```
        mov     rsi, [r12+rax]             ; entry name ptr
        mov     rdi, [rbp-8]
        ; compare length first: [r12+rax+8] vs [rbp-16]
        ; then mem_eq(rsi, rdi, len)
```

With one id per spelling, `ty_named` de-duplicates (`type.asm:428`) and
`types_assignable` identity works. Add a `TY_STRUCT` case to `type_name`
(`sema.asm:119`) so E0101 prints the struct's name (struct entry `+0/+8`).

**(b) Aggregates evaluate to an address.** `cg_expr .ident` (`codegen.asm:578`)
must `lea` for aggregates instead of loading 8 bytes — same shape as the global
path the contract already specifies for `.id_global`:

```
        mov     ecx, [rax+NA_TTYPE]
        call    ty_is_agg
        test    eax, eax
        jz      .id_local_scalar
        lea     rcx, [rel t_lea_local]     ; "    lea rax, [rbp-"
        call    E
        mov     ecx, [rbp-40]
        call    EI
        lea     rcx, [rel t_close_bracket] ; new: "]", 10, 0
        call    E
```

(`t_closeb` is `"], rax"` and must not be used here — see 4.5.)

**(c) Byte copy in `store_to`** (`codegen.asm:397`), which covers both `a = b`
(`.as_plain`, 1004) and `Int x = …` style declarations (`.vardecl`, 1672):

```
store_to:
        push    rbp
        mov     rbp, rsp
        sub     rsp, 96
        mov     [rbp-8], rcx
        mov     [rbp-48], r13              ; new: r13 is now used
        mov     r13, rax                   ; src address, BEFORE eax is reused
        mov     eax, [rcx+NA_TTYPE]
        mov     [rbp-16], eax
        mov     ecx, eax
        call    ty_is_agg
        test    eax, eax
        jnz     .mem_copy
        mov     r13, [rbp-48]              ; restore on the scalar paths
        ...                                ; existing scalar code unchanged
.mem_copy:
        ; spill the src address (cg_addr does not preserve rax)
        mov     eax, [cg_temp]
        mov     [rbp-56], eax
        inc     qword [cg_temp]
        lea     rcx, [rel t_st_i]          ; "    mov [rbp-"
        call    E
        mov     ecx, [rbp-56]
        call    temp_off                   ; offset = TEMPBASE + i*8
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_st_end]        ; "], rax"
        call    E                          ; mov [rbp-T], rax   (src address)
        mov     rcx, [rbp-8]
        call    cg_addr                    ; rax = dest address
        lea     rcx, [rel t_mov_rdi_rax]   ; new: "    mov rdi, rax"
        call    E
        lea     rcx, [rel t_ld_rcx_t]      ; "    mov rcx, [rbp-"
        call    E
        mov     ecx, [rbp-56]
        call    temp_off
        mov     rcx, rax
        call    EI
        lea     rcx, [rel t_ld_end]        ; "]"  -> rcx = src address
        call    E
        lea     rcx, [rel t_mov_rsi_rcx]   ; new: "    mov rsi, rcx"
        call    E
        lea     rcx, [rel t_mov_ecx_i]     ; new: "    mov ecx, "
        call    E
        mov     eax, [rbp-16]
        mov     ecx, eax
        call    ty_size                    ; final after 4.2
        mov     rcx, rax
        call    EI
        call    EN
        lea     rcx, [rel t_rep_movsb]     ; new: "    rep movsb"
        call    E
        dec     qword [cg_temp]
        jmp     .done
```

Emitted shape for `struct P{V pos;Int hp}` `p.pos = v` (24-byte `P`, 16-byte `V`):

```
    mov [rbp-4608], rax        ; v's address
    lea rax, [rbp-24]          ; p's base
    mov rdi, rax
    mov rcx, [rbp-4608]
    mov rsi, rcx
    mov ecx, 16
    rep movsb
```

`rsi`/`rdi`/`rcx` are free at statement boundaries (contract §3.4), and the
source is re-loaded from the frame temp, so nothing depends on `cg_addr`
preserving a register. Nested assignment (`p.pos = v`) works because `cg_addr`
already handles the dest chain; whole-struct assignment (`q = p`) works because
`cg_expr .ident` now yields an address (4.6b). Deep copies stay shallow, as
documented: a `String` field copies the descriptor, which is sound only while
`String` is immutable in `.rdata`.

### 4.7 Global aggregate storage and diagnostics registration

* `emit_globals` (`codegen.asm:2102`) writes `dq <literal>` for every global, so
  a 24-byte global struct gets 8 bytes. For aggregates the contract wants
  `align 8` + `times <size> db 0` (and `lea`, not a literal, when an initialiser
  exists — which sema should reject with E0300 for aggregates).
* Register any new code in `compiler/diagnostics.asm` (`cs_*`/`ct_*` pair, table
  entry `dd code / dq cs / dq ct`, bump `CODE_COUNT 25`) — the table is the only
  source of the printed text. Free codes today: `E0118`, `E0119`, `E0203`,
  `E0204`. Expected additions: `E0118 struct type contains itself`,
  `E0119 aggregate used as a scalar` (covers `print(struct)` and `==`),
  `E0203 struct too large / too many fields / too deeply nested`.
* `io.println(p)` / `io.println(p.pos)` must hit E0119 in the builtin arg check
  in `check_call`/`.call_member` rather than falling through to
  `astra_print_int` (findings 13, 14).

---

## 5. Tests to add

Fixtures follow `tests/run_tests.sh`: `tests/run/<name>.ast` + `<name>.expected`
(stdout, without the `built …` line), and `tests/diagnostics/<name>.ast` +
`<name>.expected_err` (first error line, and `astra build` must fail **and leave
no exe**). A sibling suite already exists at `tests/stage3_struct/{run,diag,pending}`
with `self_referential`, `mutual_recursive`, `copy_*`; **extend it, do not
duplicate or renumber its files.**

### Layout / codegen (run tests, all must pass on the fixed compiler)

| fixture | program | expected stdout |
|---|---|---|
| `struct_nested_depth2` | the task's program verbatim | `100` `200` `50` |
| `struct_nested_depth2_positions` | `A{Int a;V v}`, `B{V v}`, `C{V p;V q}`, `D{Int a;V v;Int b}` | `1…13` |
| `struct_nested_depth3` | `Q{Int id;P body;Int tail}` with all five fields written then read | `1` `10` `20` `30` `40` |
| `struct_nested_depth3_mid` | `C{c0;B b;c1}` / `B{b0;A a;b1}` / `A{a}` | `1` `2` `3` `4` `5` |
| `struct_nested_zero_init` | declare `P p;` and print `p.pos.x`, `p.pos.y`, `p.hp` with no stores | `0` `0` `0` |
| `struct_nested_float` | `P{V pos;Float f}` with `1.5`, `2`, `2.5` | `1.5` `2` `2.5` |
| `struct_nested_array_field` | `struct A{V[2] vs;Int t;}` `a.t=5` — pins `size == 40`, `t` @ 32; add a sentinel local declared **after** `a` and print it to catch the `rbp+24` overrun | `5` `777` |
| `struct_nested_global` | `global P g;` + `g.pos.x=1; g.pos.y=2; g.hp=3` | `1` `2` `3` |
| `struct_nested_deep` | 11 levels (`S0`…`S10`) leaf write/read | `99` `98` `10` |

### Diagnostics (must fail with the stated code)

| fixture | program | code |
|---|---|---|
| `diag/forward_ref_inner` | `struct P{V pos;Int hp;}` **before** `struct V{…}` — pins declare-before-use | `E0111` |
| `diag/self_referential` | `struct Node{Node next;Int v;}` (exists) | `E0111` (or the new `E0118`, keep both fixtures in sync) |
| `diag/mutual_recursive` | `A{B b;Int x}` / `B{A a;Int y}` (exists) | `E0111` |
| `diag/unknown_struct_type` as a **field** | `struct A{Bogus b;Int x;}` | `E0111` |
| `diag/struct_nested_too_deep` | 9 levels of nesting | `E0203` |
| `diag/struct_too_many_fields` | 65 fields in one struct | `E0203` |
| `diag/struct_too_big` | 64 fields of a 64-field struct (`size` 32768) | `E0203` |
| `diag/print_struct` | `io.println(p)` and `io.println(p.pos)` | `E0119` |
| `diag/struct_field_scalar_mismatch` | `p.pos = 3;` | `E0101` (and the message must name the struct, not "unknown") |

### Value semantics — only when §4.6 lands (keep in `pending/` until then)

| fixture | program | expected |
|---|---|---|
| `struct_copy_nested_depth2` | `V v; v.x=11; v.y=22; P p; p.hp=33; p.z=44; p.pos = v;` then print all four | `11` `22` `33` `44` |
| `struct_copy_nested_depth3` | `q = p` where `Q` holds `P` holds `V`; then mutate `p` and re-print `q` | original values (deep-enough copy) |
| `struct_copy_independence` | copy, mutate source field, print both | dest unchanged |
| `struct_copy_init` | `V v = p.pos;` declaration-with-initialiser copy | copied values |

Every one of these is currently **red**: `p.pos = v` gives
`E0101 … expected unknown, found unknown`, `q = p` likewise, and the two layout
fixtures `struct_nested_depth2` / `_positions` are the only ones that pass today
(the forward-reference and self-reference fixtures are red as designed, and
`struct_nested_array_field` / `_global` fail outright).

### Regression note

`tests/run/struct_fields.ast` (flat fields) and the 15 pre-existing run tests must
stay byte-identical: the copy path in 4.6 only adds a branch taken for
`ty_is_agg`, and 4.2/4.3 must not change any offset that is already correct — the
depth-2 asm quoted in §1 is the reference output to diff against
(`lea rax, [rbp-24]`, `add rax, 8`, `add rax, 16`, three `mov qword [rbp-X], 0`).

---

## 6. Suggested landing order

1. 4.1a/b (defer per struct + round cap) — turns findings 6/7 from silent
   corruption into either correct output or a diagnostic; no other file changes.
2. 4.1c/4.1d + 4.7 codes — makes the red diag fixtures green and turns the three
   "silent `size = -1`" holes into E0111/E0203.
3. 4.2 + 4.3 + 4.4 — correct sizes for array fields, the `Invariant S` assert,
   `sm_slot_bytes`/`zero_var` guards (fixes finding 10).
4. 4.5 — global member chains (finding 15) and fail-closed `cg_addr`.
5. 4.6 — requires the type-identity fix; unlock `pending/` copy fixtures.
6. 4.7 `emit_globals` for aggregates; `print(struct)` rejection.

Steps 1-4 are layout-only and cannot regress the passing flat-field tests; step 5
is the only one that touches expression codegen.
