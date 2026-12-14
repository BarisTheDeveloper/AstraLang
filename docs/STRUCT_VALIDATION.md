# Struct validation diagnostics

Status: **specification**. Nothing in §3 is implemented in this tree; F1, F2 and F4 were
prototyped out-of-tree to validate the sequences (see §8).
Baseline: branch `stage3-wip`, commit `fb01e03`, `bash tools/build_compiler.sh`
Scope: duplicate fields, unknown fields, aggregate assignment, recursive types, diagnostic spans.

Every number below (exit code, line:column, span, "exe produced") was measured against the
baseline build, not predicted. Reproduce any row with `build/astra.exe check <file>` /
`build/astra.exe build <file>` from the repo root.

---

## 1. What the compiler does today

`struct`/field handling lives in these places:

| what | where |
|---|---|
| `parse_struct` builds `N_STRUCT` / `N_FIELD` | `compiler/parser.asm:871-960` |
| `sm_collect_structs` fills the struct/field tables | `compiler/sema.asm:712-790` |
| `sm_resolve_structs` sizes structs, rewrites `TY_NAMED`, assigns offsets | `compiler/sema.asm:794-970` |
| `sm_member` resolves `a.b` | `compiler/sema.asm:2026-2090` |
| `types_assignable` | `compiler/sema.asm:1457-1477` |
| `type_name` (used only by `tail_type`) | `compiler/sema.asm:119-160` |

### 1.1 Measured behaviour matrix

| # | case | `check` rc | `build` rc | code | reported at (span) | exe |
|---|---|---|---|---|---|---|
| 1 | duplicate struct name | 1 | 1 | `E0117` | **9:1** (7 = `process`) — wrong token | no |
| 2 | duplicate field name | **0** | **0** | none | — | **yes** |
| 3 | unknown field `p.nope` | 1 | 1 | `E0112` | 7:7 (4 = `nope`) — correct | no |
| 4 | scalar → struct field `p.x = "text"` | 1 | 1 | `E0101` | 7:11 (6 = `"text"`) — correct | no |
| 5 | struct copy, same type | 1 | 1 | `E0101` | 8:9 — `expected unknown, found unknown` | no |
| 6 | struct copy, different types | 1 | 1 | `E0101` | 12:9 — `expected unknown, found unknown` | no |
| 7 | struct → `Int` | 1 | 1 | `E0101` | 8:9 — `expected Int, found unknown` | no |
| 8 | unknown struct type in a field decl | **0** | **0** | none | — | **yes** |
| 9 | unknown type in a var decl | 1 | 1 | `E0111` | 2:10 (1 = `v`) | no |
| 10 | unknown type inside an array decl `Nope[2] arr` | **0** | **0** | none | — | **yes** |
| 11 | self-referential `struct A { A a; }` | **0** | **0** | none | — | **yes**, runs |
| 12 | self-referential, field used | **0** | **0** | none | — | **yes**, writes `[rbp-0]` |
| 13 | mutual recursion A↔B | **0** | **0** | none | — | **yes** |
| 14 | recursive struct + later struct used | **0** | **0** | none | — | **yes**, **segfaults** (rc 139) |
| 15 | forward reference (`Outer` uses later `Inner`) | **0** | **0** | none | — | **yes**, prints `3 3` instead of `5 3` |
| 16 | `Ptr[Self]` (must stay legal) | 0 | 0 | none | — | yes |

Nothing hangs. The fixed point in `sm_resolve_structs` is bounded (`cmp dword [rbp-32], 8`,
`sema.asm:831`), and in practice it exits after the *first* deferral — see 2.5. Every row that
should be an error today exits 0 and produces an executable, so all of this is fail-open.

Rows 14 and 15 are the expensive ones: they are not "missing diagnostics", they are silent
wrong code, and 14 corrupts the saved frame pointer.

What the fixes turn these rows into (details in §3): 1 → `E0117` at `5:8`; 2 → `E0117` at
`3:9`; 5 → `E0300` (not implemented) instead of `E0101`; 6 → `E0101` with real type names;
8, 10 → `E0111`; 11-14 → `E0118`; 15, 16 → stay legal (`15` starts printing `5 3`).

---

## 2. Root causes

### 2.1 `N_STRUCT` captures the token *after* `}` (rows 1)

`parse_struct` calls `ast_new` at `parser.asm:935-937`, i.e. after
`ps_expect(TT_RBRACE)` has advanced past `}`. `ast_new` (`parser.asm:287-313`) copies
`TK_LINE`/`TK_COL`/`TK_SLEN` from `ps_cur()` onto the node, and `err_node`
(`sema.asm:421`) reports `NA_LINE`/`NA_COL`/`NA_SPAN` — so every `N_STRUCT`-anchored
diagnostic points at whatever token follows the closing brace. The name token is already in
`[rbp-32]` and is already stored in `NA_A`/`NA_B`/`NA_LEN`, but its position is not.

`N_FIELD` is fine: `ast_new` for `N_FIELD` (`parser.asm:903-906`) runs while `ps_cur()` is
still the field-name token, so field-anchored diagnostics already land correctly.

### 2.2 One `TY_NAMED` entry per *occurrence* of a type name (rows 5, 6)

`ps_name_id` (`parser.asm:520-563`) compares name pointers only:

```asm
        cmp     rsi, [rbp-8]        ; pointer compare, no text compare
        jne     .next
```

Identifiers point straight into the source buffer (`lexer.asm:323-360`, `TK_PTR` =
`lx_src + pos`), so `A` on line 3 and `A` on line 12 are different pointers → two name ids →
`ty_named` (`type.asm:415`) sees no match and allocates a second `TY_NAMED` entry. Both are
later rewritten to `TY_STRUCT` with the same struct id, but they stay **two distinct type
indices** (measured: `9` and `10`). `types_assignable` only does `cmp ecx, edx`, so two
variables of the same struct are "different types": `A a; A b; a = b;` is rejected (while
`a = a`, one node, one index, is accepted).

`ps_names` holds 64 entries (`parser.asm` `MAX`/`cmp eax, 64`); past that `ps_name_id` returns
0, so the name table also silently aliases after 64 type-name occurrences.

### 2.3 `type_name` cannot name an aggregate (rows 5-7)

`type_name` (`sema.asm:119`) switches on the raw type **index**:

```asm
        cmp     eax, TY_INT
        je      .int
        ...
        lea     rax, [rel tn_unknown]     ; everything else
        mov     rdx, 7
```

`TY_STRUCT` is `9` and `TY_ARRAY` is `10`, so any composite index `>= 9` falls through to
`"unknown"`, and a *type index* is not a *kind* anyway (`ty_kind` is the accessor). Hence
`expected unknown, found unknown`. This is the whole of the message bug: `types_assignable`
returning 0 for two structurally identical structs is 2.2, the unreadable message is here.

### 2.4 No duplicate-field check exists

`sm_collect_structs` (`sema.asm:747-773`) copies every `N_FIELD` into the flat field table
without comparing names against the fields already stored for the same struct. Measured
effect: the duplicate is materialised as a second slot (struct grows 8 → 16 bytes, second `x`
at offset 8) while every lookup binds to the first `x` at offset 0 — a silent ABI bug, not
just a missing error.

### 2.5 `.defer` aborts the entire fixed point (rows 8, 14, 15)

```asm
864:            jae     .defer                     ; name id out of range
868:            je      .defer                     ; unknown type name
873:            je      .defer                     ; nested struct not sized yet
...
902:    .st_done:
903:            cmp     dword [rbp-36], 0
904:            jne     .round
905:    .defer:
906:    .rounds_done:
```

`.defer` falls through into `.rounds_done`, so **one** not-yet-resolvable struct ends the
loop for every struct after it in the same sweep and skips all further rounds. Any
declaration-order forward reference is therefore never sized (row 15: `Outer` before `Inner`
prints `3 3` instead of `5 3`), and `[rbp-32]`'s 8-round cap is anyway too small for a
dependency chain longer than 8.

### 2.6 `size == -1` reaches codegen and wraps to 0 bytes (row 14)

`sm_slot_bytes` (`sema.asm:211-227`) uses an *unsigned* compare:

```asm
        cmp     eax, 8
        jae     .have          ; size -1 (0xFFFFFFFF) passes this test
        mov     eax, 8
.have:
        add     eax, 7
        and     eax, -8        ; -1 + 7 = 6, & -8  ->  0
```

So an unsized struct local gets `L_SLOT = 0` and codegen emits `lea rax, [rbp-0]` — an 8-byte
store on top of the saved frame pointer. Row 14 segfaults on `leave`. Evidence (generated
`.asm`, `main`):

```asm
    lea rax, [rbp-0]
    mov [rax], rcx        ; o.p
    ...
    lea rax, [rbp-0]
    add rax, 8            ; o.q overlaps the caller's frame
```

### 2.7 Nothing checks field types or struct sizes after resolution

`sm_resolve_structs` reports no diagnostic at all; `ty_fixup_named` silently skips names that
do not map to a struct, leaving `TY_NAMED` behind, and the size stays `-1`. `check_vardecl`
does test `TY_NAMED` (`sema.asm:1421`), but only on the *top-level* type of a declaration,
so `Nope[2] arr` (kind `TY_ARRAY`) slips through (row 10) and struct fields are never checked
at all (row 8).

---

## 3. Required fixes

Order matters: **F2 → F1 → F3 → F4.0 → F4**. F2 must land before F4 (the `E0118` caret is the
`N_STRUCT` name token), and F4.0 must land before F4 (it removes the false "unresolved" state
that F4's detection reads).

### F1 — duplicate field names (rows 2)

Detect in `sm_collect_structs`, inside the `.fld` loop, *before* the field is written. The
struct id of the struct currently being collected is `[sm_nstruct]` (it is only incremented
at `.fld_done`), and the entry `r13` already has `+24` = first field index and `+28` = number
of fields stored so far, which is exactly what `sm_field_lookup` reads — so an earlier
`sm_field_lookup` finds duplicates among the fields already accepted and nothing else.

`sm_collect_structs` frame (`sub rsp, 96`) has `-32`, `-40` in use; the insert uses no new
slot. `sm_field_lookup` preserves `rbx`, `r12`, `r13`, and `rbx` is the current field node.

```asm
.fld:
        test    rbx, rbx
        jz      .fld_done
        ; --- F1: duplicate field name? (fields already stored for this struct)
        mov     ecx, dword [sm_nstruct]
        mov     rdx, [rbx+NA_B]
        mov     r8d, [rbx+NA_LEN]
        call    sm_field_lookup
        test    rax, rax
        jz      .fld_store
        lea     rcx, [rel t_dup_field]
        call    tail_str
        mov     rcx, rbx                  ; N_FIELD node -> caret on the duplicate name
        mov     edx, E_REDEF_STRUCT
        call    err_node
        jmp     .fld_next                 ; do not store it: keep offsets/count clean
.fld_store:
        mov     eax, [sm_nfield]
        cmp     eax, MAX_FIELDS
        jae     .fld_done
        ...                               ; existing body, unchanged
.fld_next:
        mov     rbx, [rbx+NA_NEXT]
        jmp     .fld
```

New tail string next to `t_dup_struct` (`sema.asm:104`):

```asm
t_dup_field:    db "a field with this name already exists", 0
```

Notes:

* Reuse `E0117` — the registered title is already `duplicate struct or field name`
  (`ct_redef_st`), so no new code is needed; only the tail differs from the struct case.
* Skipping the store (rather than erroring and storing anyway) keeps `+28` field count,
  offsets and struct size consistent while the error unwinds; codegen never runs on it.
* Also delete the stray `mov rdi, [rbp-40]` at the end of the existing `.dup:` block
  (`sema.asm:782`) — a leftover from the `err_node` idiom that loads the struct-name *length*
  into `rdi` and then drops it. Harmless today, actively misleading next to new code.

### F2 — spans: `N_STRUCT` takes the name token's line/col/span (row 1)

In `parse_struct`, immediately after `mov [rbp-56], rax` (`parser.asm:938`):

```asm
        mov     ecx, N_STRUCT
        call    ast_new
        mov     [rbp-56], rax
        ; --- F2: anchor the node on the struct name, not on the token after '}'
        mov     rcx, [rbp-32]             ; struct-name token
        mov     edx, [rcx+TK_LINE]
        mov     [rax+NA_LINE], edx
        mov     edx, [rcx+TK_COL]
        mov     [rax+NA_COL], edx
        mov     edx, [rcx+TK_SLEN]        ; TK_SLEN (+40) is the token text length
        mov     [rax+NA_SPAN], edx
        mov     rcx, [rbp-32]             ; existing: NA_B / NA_LEN / NA_A
        mov     rdx, [rcx+TK_PTR]
        ...
```

Why here and not in `ast_new`: `ast_new` is the correct generic behaviour (it snapshots
`ps_cur`), and `N_FIELD`/`N_VARDECL`/`N_FN` rely on it. Only `parse_struct` builds its node
*after* consuming the closing brace, so the correction belongs to that call site. The insert
only touches `rcx`/`edx`, so `rax` (the node) is still live for the `NA_B`/`NA_LEN`/`NA_A`
stores that follow.

`TK_LINE`/`TK_COL`/`TK_SLEN` are `+4`/`+8`/`+40` (`astra.inc:113-120`); `NA_LINE`/`NA_COL`/
`NA_SPAN` are `+56`/`+60`/`+80`. Effect: row 1 moves from `9:1` (span 7) to `5:8` (span 1).
No other diagnostic changes, because no other node kind is affected.

### F3 — aggregate assignment: name the types, never lie about the copy

Aggregates have **no by-value ABI** in this backend: `store_to` writes one 64-bit word
(`codegen.asm:1004-1024`), arguments are staged as one word each (`codegen.asm:1078-1107`),
and aggregate expressions evaluate to an *address* (`.member`, `codegen.asm:526-536`). So a
struct copy would store the source address into the first word of the target, silently. The
goal of F3 is therefore **honest diagnostics, not new semantics**: identical structs must
stop being described as `unknown`, and a copy must be rejected as *not implemented*, not
silently miscompiled.

**F3.1 `types_assignable` uses structural equality.** `ty_eq` already exists
(`type.asm:254-317`: compares kind, elem, len, sid) and is currently unused. Replace the
index-equality test (`sema.asm:1457-1477`, which is a leaf today and needs a frame):

```asm
types_assignable:                 ; ecx = target, edx = source -> eax 1/0
        cmp     ecx, TY_ERROR
        je      .yes
        cmp     edx, TY_ERROR
        je      .yes
        cmp     ecx, edx
        je      .yes
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        mov     [rbp-4], ecx
        mov     [rbp-8], edx
        call    ty_eq                 ; ecx/edx still hold target/source
        test    eax, eax
        jnz     .yes_f
        mov     ecx, [rbp-4]          ; Float <- Int is the one implicit widening
        call    ty_kind
        cmp     eax, TY_FLOAT
        jne     .no_f
        mov     ecx, [rbp-8]
        call    ty_kind
        cmp     eax, TY_INT
        jne     .no_f
.yes_f:
        mov     eax, 1
        leave
        ret
.no_f:
        xor     eax, eax
        leave
        ret
.yes:
        mov     eax, 1
        ret
```

Semantics `types_assignable` must implement:

| target | source | assignable |
|---|---|---|
| same type (by `ty_eq`) | | yes |
| `Float` | `Int` | yes |
| `Int` | `Float` | no |
| any | `TY_ERROR` | yes (suppress cascades) |
| struct `A` | struct `A` (any occurrence/alias) | **yes** — *"same type"*, which is what makes the message honest |
| struct `A` | struct `B` | no |
| struct `A` | `Int`/`String`/… | no |
| `Int` | struct `A` | no |
| `Ptr[T]` | `Ptr[U]` | no (see F3.4) |

`ty_eq` compares `sid`, so two entries for the same struct compare equal without touching the
name table; that is what kills `expected unknown, found unknown` for rows 5 and 6.

"yes" here means *type-compatible*, not *implemented*. F3.3 turns type-compatible aggregates
into `E0300` instead of letting them reach codegen.

**F3.2 `type_name` reports the real type.** It switches on the raw type *index*, which only
matches the *kind* for primitives. Keep the existing printer as a leaf and put a dispatcher in
front of it (rename the current body to `type_name_prim`; `global type_name` stays on the
dispatcher):

```asm
type_name:                          ; eax = type index -> rax ptr, rdx len
        push    rbp
        mov     rbp, rsp
        sub     rsp, 32
        mov     [rbp-8], eax
        mov     ecx, eax
        call    ty_kind
        cmp     eax, TY_STRUCT
        je      .agg
        cmp     eax, TY_NAMED        ; unresolved name: still worth naming
        je      .agg
        cmp     eax, TY_PTR
        je      .ptr
        cmp     eax, TY_ARRAY
        je      .arr
        mov     eax, [rbp-8]         ; primitives: existing printer, unchanged
        leave
        jmp     type_name_prim
.agg:                                ; struct name lives in the struct table
        mov     ecx, [rbp-8]
        call    ty_sid
        mov     ecx, eax
        call    sm_struct_at
        mov     rdx, [rax+8]         ; +8 name length
        mov     rax, [rax]           ; +0 name pointer
        leave
        ret
.ptr:
        lea     rax, [rel tn_ptr]    ; db "Ptr", 0
        mov     rdx, 3
        leave
        ret
.arr:
        lea     rax, [rel tn_array]  ; db "Array", 0
        mov     rdx, 5
        leave
        ret
```

`type_name` is a leaf today, hence the frame; `jmp type_name_prim` after `leave` keeps the
primitive path a tail call.
`TY_PTR`/`TY_ARRAY` may return static `"Ptr"` / `"Array"` (7/5); a full `Ptr[Int]` rendering
needs a `b2`-based writer and is out of scope — but note that after F3.2 a pointer mismatch
prints `expected Ptr, found Ptr`, which is why F3.4 keeps pointers out of `E0101` for now.

Resulting tails (this is the acceptance text; measured against the four call sites below):

| source line | code | tail |
|---|---|---|
| `a = b;` structs `A`/`B` | `E0101` | `  expected A, found B` |
| `Int i; A a; i = a;` | `E0101` | `  expected Int, found A` |
| `p.x = "text";` (Int field) | `E0101` | `  expected Int, found String` |
| `o.i = 5;` (struct field `Inner`) | `E0101` | `  expected Inner, found Int` |
| `A a; A b; a = b;` | **`E0300`** | `assigning struct 'A' by value is not implemented (planned: stage 4)` |
| `process take(A a)` called as `take(v)` | **`E0300`** | `passing struct 'A' by value is not implemented (planned: stage 4)` |
| `process make() -> A` + `return v;` | **`E0300`** | `returning struct 'A' by value is not implemented (planned: stage 4)` |

**F3.3 one three-way helper for the four assignment sites.** Every site currently does
`types_assignable` → `tail_type` → `err_node(…, E0101|E0108)`. Four sites:
initialiser (`sema.asm:1390-1400`), plain assignment (`sema.asm:1802-1815`), return
(`sema.asm:1208-1216`, `E0108`), argument (`sema.asm:1878-1888`). Replace the tail/error
sequence with one call so the decision is made once:

```
sm_check_assign(ecx = target, edx = source, r8 = value node, r9d = mismatch code) -> eax 1/0
    if types_assignable(target, source):                 return 1
    if ty_is_agg(target) and ty_eq(target, source):       # legal type, no implementation
        tail_unimpl_agg(target, r9d)                      # names the struct + the context
        err_node(r8, E_UNIMPL)                            # E0300
        return 0
    tail_type(target, source)
    err_node(r8, r9d)                                     # E0101 / E0108 as today
    return 0
```

* `mismatch code` stays `E0101` for assignment/initialiser/argument and `E0108` for `return`
  — do not collapse those, existing fixtures (`type_mismatch.ast`, return tests) depend on it.
* `tail_unimpl_agg` builds the string with `b2`: `"assigning struct '"` / `"passing struct '"` /
  `"returning struct '"` + the struct name (`type_name` after F3.2) + `"' by value is not
  implemented (planned: stage 4)"`. Selecting the verb from `r9d` is not enough (return uses
  `E0108`), so pass the verb (or a small selector) as a fifth argument.
* `E0300`'s registered title is `not implemented in this build`, and `t_anytype` already uses
  `E0300` for "AnyType needs runtime type info (planned: stage 3)", so this is the
  established pattern for "legal language feature, no backend yet".
* Rejecting at the *argument* site is sufficient for a single-file compiler: a struct-typed
  parameter can only be miscompiled if it is called. Rejecting at the declaration too
  (`FL_PARAM` node, `E0300`) is cheap and makes the contract local to the signature.

Do **not** ship F3.1 without F3.3: it converts "always rejected" into a wrong 8-byte store,
and `process make() -> A` / `return v;` (`E0108` today) into a truncated `rax` return.
Measured with F3.1+F3.2 applied but F3.3 not:

```astra
struct A { Int x; Int y; }
...
    A a; a.x = 1; a.y = 2;
    A b;
    b = a;
    io.println(b.x);   // 1
    io.println(b.y);   // 0   <- should be 2; check exited 0
```

codegen emits `mov rax, [rbp-16]` / `mov [rbp-32], rax` — one 8-byte word, so only `x` is
copied. That is the failure mode F3.3 exists to prevent.

**F3.4 `E0101` vs `E0115`.** `E0115` is registered as `pointer type mismatch` and is
**emitted nowhere** (`grep E_PTRTYPE` → zero uses; only `astra.inc:228` and the two
`diagnostics.asm` strings). It is dead today and must not be reused for aggregates — its
title would be a lie in every message. Aggregate incompatibility is `E0101` (`type mismatch`),
aggregate *copy* is `E0300`. Leave `E0115` for pointers, to be wired up when `type_name` can
render `Ptr[T]` (follow-up, not part of this fix).

**F3.5 (recommended, not required) intern `ps_name_id`.** Pointer-only comparison also caps
the type table and the 64-entry `ps_names` at "one entry per mention". Fall back to a text
compare before allocating:

```asm
.next:
        ; same text, different token buffer?
        mov     rax, rbx
        shl     rax, 4
        mov     rcx, [r12+rax+8]      ; stored len
        cmp     rcx, [rbp-16]
        jne     .next2
        mov     rcx, [r12+rax]        ; stored ptr
        mov     rdx, [rbp-8]
        mov     r8,  [rbp-16]
        call    mem_eq
        test    eax, eax
        jnz     .hit
```

Not required for correctness once F3.1 lands, but it makes type equality-by-index true again,
shrinks the type table, and keeps `E0101` cheap. Do not ship F3.5 *instead of* F3.1.

### F4 — recursive structs (`E0118`) and unresolved field types (`E0111`)

**F4.0 first fix the resolver, or the detection is a lie.** Two edits in
`sm_resolve_structs`:

1. `.defer` must skip **one struct**, not the sweep. Retarget the three branch sites
   (`sema.asm:864`, `868`, `873`) at the *existing* `.st_next` label (the one used by
   "already sized") and delete the `.defer:` label at `905` so nothing falls through into
   `.rounds_done`. The "progress" flag `[rbp-36]` keeps its meaning: set only when a struct
   was actually sized, so the round loop still stops on a true fixed point. (A `[rbp-60]`
   "this struct was deferred" marker is optional; nothing needs it.)
2. Raise the round cap from 8 to `MAX_STRUCT + 1`, `sema.asm:831-832`. Each productive round
   sizes at least one struct, so `nstruct` rounds always suffice; a chain of 9 forward
   references must not be mistaken for a cycle.

After F4.0, `size == -1` has exactly two meanings: *a field type name is unknown* or *the
struct is on a dependency cycle*. That is what makes detection sound (and row 15 stops
miscompiling).

**F4.1 a new post-resolution pass.** Call it in `sema_run` right after
`call sm_resolve_structs` (`sema.asm:510`), before pass 1/pass 2, because local slots and
field offsets both depend on sizes:

```asm
        mov     rcx, [rbp-32]
        mov     rcx, [rcx+NA_A]
        call    sm_collect_structs
        call    sm_resolve_structs
        mov     rcx, [rbp-32]             ; new
        mov     rcx, [rcx+NA_A]           ; new
        call    sm_check_structs          ; new
```

AST-based (not table-based) on purpose: the caret needs a node, and the field table stores
only name/type/offset. `sm_check_structs(rcx = first declaration)`:

```
for each decl d in program:
  if d.kind != N_STRUCT: continue
  sid = sm_find_struct(d.NA_B, d.NA_LEN)
  for each field f in d.NA_C:
      if ty_has_unknown(f.NA_TTYPE):            # F4.2
          tail_unknown_type(f.NA_TTYPE)         # "unknown type name 'Nope'"
          err_node(f, E_TYPE_NAME)              # E0111, caret on the field name
  if struct_entry(sid).size == -1:
      if ty_reaches(field types of sid, sid, depth=0):   # F4.3
          tail_str(t_rec_struct)
          err_node(d, E_RECURSIVE)              # E0118, caret on the struct name
```

`sm_find_struct` cannot fail here — `sm_collect_structs` registered every `N_STRUCT`, and a
duplicate name already errored with `E0117`.

**F4.2 unknown names, looking through arrays.** `check_vardecl` only tests the top-level
kind (`sema.asm:1421`), which is why row 10 passes. One recursive helper serves both call
sites:

```
ty_has_unknown(ecx = type index, r8d = depth) -> eax
    kind = ty_kind(ecx)
    if kind == TY_NAMED:  return 1                  # fixup could not map this name
    if kind == TY_ARRAY:  return ty_has_unknown(ty_elem(ecx), depth+1)  # depth < 64
    return 0
```

Use it for struct fields (new) and, as a follow-up, for `check_vardecl`/params so
`Nope[2] arr` reports `E0111` too. `TY_NAMED` can only survive `sm_resolve_structs` for a
name that maps to no struct, so it is a precise signal.

**F4.3 cycle detection.** A struct is recursive when it can reach itself through fields that
are stored *inline*. Walk types, not names:

```
ty_reaches(ecx = type index, edx = target sid, r8d = depth) -> eax
    if depth > MAX_STRUCT: return 0                 # defensive
    kind = ty_kind(ecx)
    if kind == TY_ARRAY:
        return ty_reaches(ty_elem(ecx), edx, depth+1)   # arrays are inline
    if kind != TY_STRUCT:
        return 0                                        # TY_PTR stops here: legal
    sid = ty_sid(ecx)
    if sid == target: return 1
    for each field of struct sid:
        if ty_reaches(field.type, target, depth+1): return 1
    return 0
```

Cost is O(nstruct² · fields) with nstruct ≤ 64; the depth bound makes termination
independent of the graph. `Ptr[A]` must stay legal and does: `TY_PTR` is not followed.
Arrays of the enclosing type (`A[2] a`) are recursion and do trigger.

Implementation notes that bit the prototype (both trivial to avoid up front):

* type ids are 32-bit arguments: keep them in dword slots (`mov [rbp-8], ecx`) and reload with
  `mov ecx, [rbp-8]` before each `ty_*`/`sm_*` call; never round-trip them through a qword slot,
  where the upper half of `rcx` (garbage at a call boundary) comes back too.
* `sm_ty_reaches` recurses through `call`, so it must push/pop `rbx` and `r12` itself; the
  field cursor (`ebx`) and the struct entry (`r12`) are clobbered by the inner calls.

Mutual recursion reports **one error per struct on the cycle** (A and B both reach
themselves) — acceptable and consistent with how `rustc` treats the cycle members; a single
fixture for the direct case is enough for the suite.

**F4.4 registration.** `E0118` is free. Five edits, with `E0117` as the anchor:

1. `compiler/astra.inc`, next to `E_REDEF_STRUCT` (line 230):
   ```asm
   %define E_RECURSIVE     118  ; E0118 (recursive struct type)
   ```
2. `compiler/diagnostics.asm`, `codetab` after the `E_REDEF_STRUCT` pair (lines 119-120):
   ```asm
           dd E_RECURSIVE, 1
           dq cs_recursive, ct_recursive
   ```
3. `compiler/diagnostics.asm`, the string block (lines 149-150):
   ```asm
   cs_recursive: db "E0118", 0
   ct_recursive: db "recursive struct type", 0
   ```
4. `compiler/diagnostics.asm`, `%define CODE_COUNT 25` → `26` (line 125). **Mandatory**:
   `diag_lookup` is a linear scan bounded by `CODE_COUNT` (`diagnostics.asm:287`), so a
   missing bump turns every `E0118` into `dg_ice` — "internal compiler error", exit 3.
5. `compiler/main.asm`, `codes:` (line 112): insert `118` between `117` and `200`, which is
   what makes `astra explain E0118` work. Today it prints
   `E0118: no such diagnostic code` and exits 2.

Why not reuse `E0111` for recursion: `E0111` means the name does not denote any type; a
recursive type is a *known* type that cannot be laid out. Merging them hides real cycles
behind a "did you misspell the struct?" message and makes the two tests indistinguishable.

New sema strings:

```asm
t_rec_struct:    db "this struct would contain itself", 0
t_dup_field:     db "a field with this name already exists", 0   ; F1
```

`tail_unknown_type(ecx = type index)` builds `"unknown type name 'X'"` into `b2` from
`ps_names[ty_sid(type)]` (`b2_reset` → `b2_cstr` prefix → `b2_puts` name → `b2_putc` `'` →
`diag_set_tail`); `t_unknown_type` stays for the var-decl path if you prefer not to touch it.

### F5 — hardening: never let a negative size reach a frame

Even with F4.0-F4.3 in place, `sm_slot_bytes` should not depend on that:

```asm
        cmp     eax, 8
        jge     .have          ; was: jae  (unsigned; -1 passed as 0xFFFFFFFF)
        mov     eax, 8
```

Two-character change; it is what turns row 14 from "segfault" into "8-byte local" if any
future pass ever hands it an unresolved size. Also worth an assert-style diagnostic in
codegen (`E0300`-family) if a `TY_STRUCT` with size `-1` is ever lowered.

---

## 4. Diagnostic contract

Caret column is 1-based; the underlined span is the token's text length.

| code | first line (verbatim) | tail | anchor token | example |
|---|---|---|---|---|
| `E0117` | `error[E0117]: duplicate struct or field name` | `a struct with this name already exists` | second `struct` **name** | `5:8`, span 1 |
| `E0117` | `error[E0117]: duplicate struct or field name` | `a field with this name already exists` | duplicate **field name** | `3:9`, span 1 |
| `E0111` | `error[E0111]: unknown type name` | `unknown type name 'Nope'` | declared name (field or variable) | `2:10`, span 1 |
| `E0112` | `error[E0112]: this struct has no such field` | `this struct has no such field` | member name | `7:7`, span 4 |
| `E0101` | `error[E0101]: type mismatch` | `  expected A, found B` | the value / initialiser | `12:9`, span 1 |
| `E0300` | `error[E0300]: not implemented in this build` | `assigning struct 'A' by value is not implemented (planned: stage 4)` | the value / initialiser | `9:9`, span 1 |
| `E0118` | `error[E0118]: recursive struct type` | `this struct would contain itself` | the struct **name** | `1:8`, span 1 |

Notes:

* `E0112`'s tail repeats its header. Left as is deliberately (an existing fixture greps the
  header, and the tail is not asserted anywhere); a nicer tail would be
  `no field named 'nope'` — follow-up.
* `E0111` keeps pointing at the declared *name*, not the type token. That matches the
  existing var-decl behaviour (row 9: `2:10`, under `v`) and needs no parser change; moving
  it under the type would require storing the type token on `N_VARDECL`/`N_FIELD`
  (`NA_E` is free) and using `diag_error_tok`. Not required, and it would churn every
  existing `E0111` location.
* `E0101` keeps anchoring on the value (`[r12+NA_B]` for assignments, `[r12+NA_C]` for
  initialisers) — already correct in both paths (`sema.asm:1826`, `sema.asm:1398`).

---

## 5. Fixtures (`tests/diagnostics/`)

Each fixture must exit **1** with the code on the first line, and `astra build` must **not**
leave `build/<name>.exe` — that second half is already enforced by `diag_one`
(`tests/run_tests.sh:120-133`).

### 5.1 `dup_field.ast`

```astra
struct P {
    Int x;
    Int x;
}

process main() -> Void {
    io.println(1);
}
```

`dup_field.expected_err`:

```
error[E0117]: duplicate struct or field name
```

assert `3:9`, span 1 (the second `x`). Today: `check` exits **0** and `build` succeeds.

### 5.2 `unknown_field.ast`

```astra
struct P {
    Int x;
}

process main() -> Void {
    P p;
    p.nope = 1;
}
```

`unknown_field.expected_err`:

```
error[E0112]: this struct has no such field
```

assert `7:7`, span 4 (`nope`). Already correct today; the fixture locks the span in.

### 5.3 `scalar_to_struct_field.ast`

```astra
struct P {
    Int x;
}

process main() -> Void {
    P p;
    p.x = "text";
}
```

`scalar_to_struct_field.expected_err`:

```
error[E0101]: type mismatch
```

assert `7:11`, span 6 (`"text"`), caret tail `  expected Int, found String`. Already correct.

### 5.4 `struct_to_struct.ast`

```astra
struct A {
    Int x;
}

struct B {
    Int y;
}

process main() -> Void {
    A a;
    B b;
    a = b;
}
```

`struct_to_struct.expected_err`:

```
error[E0101]: type mismatch
```

assert `12:9`, span 1 (`b`), caret tail `  expected A, found B`. Today the same code fires
but the tail is `  expected unknown, found unknown` (F3.1/F3.2), so this fixture is what
pins the message fix.

### 5.5 `self_ref.ast`

```astra
struct A {
    A a;
}

process main() -> Void {
    io.println(1);
}
```

`self_ref.expected_err`:

```
error[E0118]: recursive struct type
```

assert `1:8`, span 1 (`A`), caret tail `this struct would contain itself`. Today: `check`
exits **0**, `build` produces a working `self_ref.exe`. Needs F4.0 before F4.3 — and note
this fixture also proves F2, because the anchor is the `N_STRUCT` name token.

### 5.6 Three extra fixtures worth having (not requested, cheap)

* `self_ref_mutual.ast` — `A { B b; } B { A a; }` → **two** `E0118`s (`1:8` and `5:8`) once
  the cycle walk runs; assert on the first line only, `1:8`.
* `struct_copy_same.ast` — the fixture that proves F3.3 (without it the copy is either
  "expected unknown, found unknown" or, worse, a silent 8-byte store):

  ```astra
  struct A {
      Int x;
      Int y;
  }

  process main() -> Void {
      A a;
      A b;
      a = b;
  }
  ```

  → `error[E0300]: not implemented in this build` at `9:9`, span 1 (`b`), tail
  `assigning struct 'A' by value is not implemented (planned: stage 4)`.
* `fwd_ref_ok.ast` (belongs in `tests/run/`, not diagnostics) — `Outer` using a later
  `Inner`, asserting stdout `5\n3\n`. It is the regression test for F4.0: today it prints
  `3\n3\n`.

### 5.7 Asserting span and tail

`diag_one` compares `head -4` of the output, which stops at the source line — it can assert
line:column but **not** the span or the tail. Since no `*.expected_err_full` file exists in
the tree today, change one line in `tests/run_tests.sh` (`head -4`, line 111) to `head -5`
and ship the caret line in the `_full` files. Regenerate the spacing from actual output; the
caret sits at the gutter (`   |`) plus `column` spaces.

Blocks, with `head -5` (the `dup_field`, `unknown_field`, `scalar_to_struct_field` and
`self_ref` blocks below were copied from the prototype's real output; `struct_to_struct`'s
tail is the F3.2 target):

```
error[E0112]: this struct has no such field
  --> tests/diagnostics/unknown_field.ast:7:7
   |
 7 |     p.nope = 1;
   |       ^^^^ this struct has no such field
```

```
error[E0101]: type mismatch
  --> tests/diagnostics/scalar_to_struct_field.ast:7:11
   |
 7 |     p.x = "text";
   |           ^^^^^^  expected Int, found String
```

```
error[E0117]: duplicate struct or field name
  --> tests/diagnostics/dup_field.ast:3:9
   |
 3 |     Int x;
   |         ^ a field with this name already exists
```

```
error[E0101]: type mismatch
  --> tests/diagnostics/struct_to_struct.ast:12:9
   |
 12 |     a = b;
   |         ^  expected A, found B
```

```
error[E0118]: recursive struct type
  --> tests/diagnostics/self_ref.ast:1:8
   |
 1 | struct A {
   |        ^ this struct would contain itself
```

Existing `dup_struct.ast` should get a `_full` at `5:8` (source line ` 5 | struct A {`) —
today it would record `9:1` / `process`, which is precisely the bug in F2. The current
`dup_struct.expected_err` keeps passing either way because only the code line is grepped.

---

## 6. Verification

```bash
bash tools/build_compiler.sh
bash tests/run_tests.sh              # all existing fixtures must stay green
build/astra.exe explain E0118        # "E0118: recursive struct type", exit 0
build/astra.exe explain E0117        # unchanged
```

Per-case manual checks:

| fixture | check rc | build rc | exe |
|---|---|---|---|
| dup_field | 1 | 1 | absent |
| unknown_field | 1 | 1 | absent |
| scalar_to_struct_field | 1 | 1 | absent |
| struct_to_struct | 1 | 1 | absent |
| self_ref | 1 | 1 | absent |
| `Ptr[Self]` (must stay legal) | 0 | 0 | present |
| `A a; A b; a = b;` (same struct) | 1 (`E0300`) | 1 | absent |
| `process take(A a)` + `take(v)` | 1 (`E0300`) | 1 | absent |
| `process make() -> A` + `return v;` | 1 (`E0300`) | 1 | absent |
| forward reference (F4.0 regression) | 0 | 0 | prints `5` then `3` |
| recursive struct + later struct used (F4/F5 regression) | 1 (`E0118`) | 1 | absent, no segfault |

---

## 7. Out of scope / follow-ups

* Aggregate **copy** (the real fix that would let `a = b` work): a `rep movsb`-style copy in
  `store_to` plus a by-value convention for parameters/returns. Until then F3.3 keeps them
  as `E0300`, which is why the diagnostic work does not need any codegen change.
* `E0115` (`pointer type mismatch`) is registered but emitted nowhere;
  `Ptr[Int] = Ptr[Char]` currently reports `E0101` with `expected unknown, found unknown`.
  Wiring it up needs a `b2`-based `type_name` that can render `Ptr[T]`.
* `E0112`'s tail duplicates its header (see §4).
* `ps_name_id` interning (F3.5) also fixes the 64-entry `ps_names` ceiling.
* Struct-typed parameters and returns **do** parse (`process take(A a)`, `process make() -> A`)
  but have no ABI, so they are rejected by F3.3 for now; see the aggregate-copy follow-up.
* `sm_collect_structs` stops silently at `MAX_STRUCT` (`sema.asm:738`) instead of erroring —
  a program with 65 structs loses the tail without a diagnostic.

---

## 8. Prototype verification

F1, F2, F4.0-F4.4 (and F3.1/F3.2 in isolation) were implemented in a throw-away copy of the
tree outside the repo and rebuilt, so the instruction sequences above are not untested prose.
Result of that prototype:

| check | result |
|---|---|
| `dup_struct.ast` | `E0117` at `5:8`, span 1, caret under `A` (was `9:1`) |
| `dup_field.ast` | `E0117` at `3:9`, span 1, tail `a field with this name already exists` |
| `self_ref.ast` | `E0118` at `1:8`, span 1, tail `this struct would contain itself` |
| mutual recursion | two `E0118`s (`1:8`, `5:8`) |
| `struct B { Nope n; }` | `E0111` at `2:10` (field name), tail `unknown type name 'Nope'` |
| `Ptr[Self]` | still legal, still compiles |
| forward reference | now prints `5` then `3` (was `3` then `3`) |
| recursive struct + later struct used | `E0118`, build rc 1, no exe, no segfault |
| `astra explain E0118` | `E0118: recursive struct type`, exit 0 |
| `bash tests/run_tests.sh` | 30 passed, 0 failed (no regressions) |
| F3.1+F3.2 only | `a = b` (A vs B) → `E0101` at `12:9`, `expected A, found B`; `i = a` → `expected Int, found A`; `Ptr[Int] = Ptr[Char]` → `expected Ptr, found Ptr` |
| F3.1+F3.2 only, no F3.3 | 2-field struct copy prints `1` then `0` with `check` rc 0 (see F3.3) |

Not prototyped: F3.3's `sm_check_assign` (the `E0300` tails), F3.5, F5. `E0300` is already
emitted for `AnyType` through the same `tail_str` + `err_node` path, so only the wording and
the call-site plumbing are new.
