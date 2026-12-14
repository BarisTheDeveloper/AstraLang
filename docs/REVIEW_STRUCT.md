# Struct implementation review — `stage3-wip` @ `fb01e03`

Independent review of the struct implementation **as it stands now**: declarations,
name resolution, field access and field offsets. Value semantics and nested-struct
*copy* semantics are **not implemented** (see §5) — this review confirms that and
documents exactly which seams the next change will have to close.

Nothing in `compiler/`, `tests/` or `runtime/` was modified. The only file added is
this one. Two experiment builds were made in `%TEMP%` (`astraprobe/`, `astrabuild/`)
from copies of the sources; the repo working tree is untouched.

---

## 1. Method

Read: `compiler/type.asm`, `compiler/sema.asm`, `compiler/codegen.asm`,
`compiler/astra.inc`, `compiler/parser.asm` (+ `main.asm` for the build pipeline).
Compiled fixtures with a scratch build of the same sources and read the generated
`.asm`; ran the generated exes to confirm runtime behaviour.

Baseline reproduced: `tools/build_compiler.sh` fails in the current checkout only
because a stale `build/astra.exe` is still running (`LNK1104: cannot open file
'...\build\astra.exe'`) — not a code problem. The scratch build links identically.

---

## 2. What works (verified, not assumed)

### 2.1 Generated code for 2-, 3- and nested-field structs

`tests/run/struct_fields.ast` (Point = 2 fields, Triple = 3 fields):

| struct | field | offset | struct size | local slot (rbp-offset) | `zero_var` words |
|---|---|---|---|---|---|
| `Point {Int x; Int y;}` | `x` | 0 | 16 | `[rbp-16]` | 2 (`rbp-16`, `rbp-8`) |
| | `y` | 8 | | | |
| `Triple {Int a,b,c;}` | `a` | 0 | 24 | `[rbp-40]` | 3 (`rbp-40/32/24`) |
| | `b` | 8 | | | |
| | `c` | 16 | | | |
| `Line {Point a; Point b; Int tag;}` | `a` | 0 | 40 | `[rbp-40]` | 5 |
| | `b` | 16 | | | |
| | `tag` | 32 | | | |

Offsets come from `sm_resolve_structs` (sema.asm:932-965) and are identical to the
"align 8, add roundup(size)" walk used for the struct size (sema.asm:849-897), so
`last_offset + 8 == size` holds for every resolvable field type. Every field access
is a single 8-byte `mov`/`movsd` at `[base+off]` (codegen.asm:372-387, 525-543) and
never reaches past `base+size`. **No out-of-object access for resolvable types** —
the exceptions are size-0 field types and unresolved struct sizes (§4, P0-1 / P2-8).

Struct slots are cumulative and 8-byte aligned: `Point` at `rbp-16`, `Triple` at
`rbp-40` (= 16+24), `Line` at `rbp-40` — no overlap between struct locals.

### 2.2 Register discipline

I machine-audited every function in `codegen.asm`, `sema.asm`, `type.asm`,
`parser.asm`, `main.asm`, `lexer.asm`, `mem.asm`, `diagnostics.asm` for
rbx/r12-r15 writes vs. save+restore, and every function for `[rbp-N]` accesses
past its own `sub rsp, N`.

* All `[rbp-N]` accesses are inside each function's own frame (0 violations over
  all 8 modules).
* All rbx/r12-r15 writers save+restore **except** `emit_strings` (see P2-5).
* `sm_field_lookup` (sema.asm:975-1018) — the recent r13 fix is **correct and
  complete**: `mov [rbp-48], r13` at 981, `mov r13, [rbp-48]` at 1016; `[rbp-48]`
  is inside the 64-byte frame and does not collide with the dword counter at
  `[rbp-40]`. `rbx`/`r12` are saved at `[rbp-8]`/`[rbp-16]` and restored on the
  single exit.
* `cg_addr` (codegen.asm:332-392): `sub rsp, 96`, node at `[rbp-16]`, `r12` at
  `[rbp-8]`. **`[rbp-8]` is sufficient despite recursion** — each recursive call
  gets its own `rbp`, so each level has its own `[rbp-8]`. Note the save/restore of
  `r12` is dead code: `cg_addr` never writes `r12` (its only r12 write is the
  restore). Harmless; it stops being harmless the moment `r12` is used as a
  temporary, and it is *not* a guarantee for `rbx/r13-r15` (it uses none of them).
* `sm_collect_structs`, `sm_resolve_structs`, `sm_member`, `check_vardecl`,
  `check_lvalue`, `check_block`, `check_fn`, `zero_var`, `store_to`, `cg_expr`,
  `cg_stmt` all save/restore rbx/r12/r13 correctly (verified per-function).

### 2.3 `zero_var` arithmetic

`zero_var` (codegen.asm:1588-1620) zeroes `roundup8(ty_size(T))` bytes starting at
`[rbp-NA_SLOT]` and walking *down*: `slot-0, slot-8, …`. That is exactly the byte
range reserved by `sm_slot_bytes` (sema.asm:211-227: `max(8, size)` rounded up to
8, returned as the new cumulative offset). For every resolvable type the two agree,
so **`zero_var` cannot overwrite the neighbouring slot today** (verified in the
generated text for 16/24/40-byte objects and for a 2048-byte object).

It has no frame knowledge (§4 P2-1, P2-3): it would happily emit stores past
`FRAME 8192` if codegen ever ran with `sm_nslot > 3904`. That case is currently
unreachable because the E0201 diagnostic is fatal (build aborts before codegen —
verified: two 2048-byte struct locals → `E0201`, no `.asm` produced).

### 2.4 Frame guard

`cmp dword [sm_nslot], FRAME_LOCAL_MAX` (sema.asm:1437) + `jbe` correctly bounds
locals to `[rbp-8] .. [rbp-3904]`, i.e. 192 bytes of clearance to `ARGBASE 4096`.
Verified with 256-field structs (2048 B each): the second one errors and no code is
generated.

---

## 3. Stack layout arithmetic (item 3 and item 6, computed)

Single prologue `push rbp / mov rbp,rsp / sub rsp, 8192` (codegen.asm:87, 1909-1911);
`rsp` never moves again inside a function.

| region | formula | source |
|---|---|---|
| locals | `[rbp-8] .. [rbp-3904]` | astra.inc:204, sema.asm:211-227, 1437 |
| call args | `[rbp - (4096 + 8·a + 32·(d-1))]`, `a ≤ 3` (max 4 params, E0200) | codegen.asm:302-318 |
| temporaries | `[rbp - (4608 + 8·i)]` | codegen.asm:296-300 |

* Locals → args gap: **192 bytes (24 slots)**. A struct local cannot reach the
  argument area while the E0201 check is enforced.
* Worst case if that check is ever bypassed (`sm_slot_bytes` itself enforces
  nothing): a 2048-byte struct declared after 2048 bytes of locals lands at
  `[rbp-4096]` — exactly arg slot 0 of the innermost call — and is silently
  overwritten when that call is staged.
* Args vs temps: args reach `TEMPBASE 4608` at **d = 17** nested call levels
  (`4096 + 24 + 32·16 = 4608`). Deeply nested calls then overwrite `temp 0`.
* Below `rsp`: `temp i ≥ 448` and `arg depth ≥ 129` address below `rbp-8192`.
  Windows x64 has **no red zone**, so those bytes belong to whatever the next
  `call` pushes. Both are unchecked.
* `MAXSLOT 400` (codegen.asm:28) is dead. The header comment at codegen.asm:11-15 is
  stale (says "locals … rbp-3200" and "temporaries `[rbp-4096-8*k]`"; the real
  numbers are 3904 and 4608).

---

## 4. Findings

### P0-1 — A struct whose size cannot be resolved gets a **0-byte slot**, and its
### fields are written over `[rbp]` / the neighbouring local (silent corruption, no diagnostic)

`sm_resolve_structs` stores `size = -1` for "unknown" (sema.asm:747, 841) and, if a
field's type never resolves, takes `.defer` (sema.asm:863-873, 905) **with no
diagnostic**. Step 4 then materialises that `-1` into the type table:
`sm_struct_at + 16 → ty_fixup_named` (sema.asm:918-925) → `ty_fixup_named` writes it
verbatim (type.asm:492-496).

Downstream:

* `check_vardecl` sees `ty_kind == TY_STRUCT` (the `TY_NAMED` guard at
  sema.asm:1415-1423 no longer fires) → no error;
* `sm_slot_bytes(-1)` (sema.asm:211-227) → `cmp eax,8 / jae` is an **unsigned**
  compare, so `0xFFFFFFFF ≥ 8`, then `+7` wraps to `6`, then `& -8` → **0 bytes
  reserved**, slot = current `sm_nslot` unchanged;
* `cg_addr` then emits `lea rax, [rbp-<slot>]` (codegen.asm:350-354) — for the first
  local in a function that is literally `lea rax, [rbp-0]`, i.e. the **saved rbp**.

Reachable from two ordinary-looking programs (both compile with exit 0, and
`astra check` prints `ok:`):

```astra
struct Node { Int v; Node next; }        // self-reference: parse_type_at accepts any
process main() -> Void {                 // IDENT as a type name (parser.asm:457-467)
    Int k;
    Node n;
    k = 5;
    n.v = 7;
    io.println(k);                       // prints 7  (n.v wrote k's slot)
}
```

```astra
struct S { Foo f; Int y; }               // Foo is never declared → deferred, size -1
process main() -> Void { S s; s.y = 1; } // s.y writes [rbp-0] == saved rbp
```

Observed generated code for the second case: `lea rax, [rbp-0] / mov [rax], rcx`.
Observed run for the first: `7` / `7` where `5` / `7` is correct.

Fix direction (not applied): `sm_resolve_structs` must report E0111 for any struct
still `-1` after the fixed point, and `ty_fixup_named` must refuse to write a
negative size; `sm_slot_bytes` should treat size ≤ 0 / size < 0 as a hard error
rather than folding it to 0 (the `jae` is unsigned).

### P0-2 — Global structs are allocated **8 bytes** in `.data`

`emit_globals` (codegen.asm:2102-2163) emits `label: dq 0` for every global
(codegen.asm:2151-2153) with no regard for `G_TYPE`/`ty_size`. A `global Point g;`
gets one quad, so `g.y` (offset 8) writes into the *next* global / past `.data`.

Currently masked by P1-1 (the address path emits invalid NASM, so the program never
links). The moment that one-token fix lands, this becomes live `.data` corruption —
the two must be fixed together. Emit `resb`/`times 8*ceil(size/8) db 0` (or `dq 0` ×
n) sized by `ty_size(G_TYPE)`, and give `S` the struct size, not 8.

### P1-1 — Global struct lvalues emit invalid assembly (`lea rax, [rel x], rax`)

`cg_addr`'s `.global` branch (codegen.asm:361-371) emits `t_lea_global`
("`lea rax, [rel astra_g_`"), the name, then **`t_closeb`**, which is
`"], rax"` (codegen.asm:72) — the *store* suffix, not the load suffix. Output for
`g.x = 5`:

```
    lea rax, [rel astra_g_g], rax        ; nasm: error: invalid combination of opcode and operands
```

So *any* field write/read through a global struct fails the build (`NASM failed`,
exit 3). Scalars are unaffected (they use `t_store_g`/`t_load_g`). Needs a dedicated
`t_lea_globalend: db "]", 10, 0`.

### P1-2 — Every **use** of a struct type name creates a *distinct* type index, so a
### struct is not assignable to itself

`ty_named` dedupes only by the parser's name id (type.asm:415-463), and
`ps_name_id` keys on the **token text pointer** (`cmp rsi, [rbp-8]`,
parser.asm:538), which differs per occurrence. Each `Point x;` therefore gets its
own `TY_NAMED` entry → its own `TY_STRUCT` index after fixup, with identical
fields/offsets/size.

`types_assignable` compares raw indexes only (sema.asm:1457-1459) and never
consults the structural `ty_eq` (type.asm:254-308). Result:

```astra
struct Point { Int x; Int y; }
process main() -> void {
    Point p; Point q;
    p = p;              // accepted
    p = q;              // error[E0101]: type mismatch   <-- valid program rejected
}
```

Confirmed the cause by building a scratch copy whose `types_assignable` falls back to
`ty_eq`: `p = q` then compiles. Fix: canonicalise named types (dedupe `TY_NAMED` by
name *text*, e.g. via `mem_eq`), or make `types_assignable` use `ty_eq`.

### P1-3 — There is **no struct copy**; the only thing preventing silent 8-byte
### truncation is the broken type check from P1-2

Same scratch build (type check relaxed, nothing else changed), `q = p` for the
16-byte `Point` generates:

```
    mov rax, [rbp-16]      ; first 8 bytes of p
    mov [rbp-32], rax      ; into q — second field never copied
```

`cg_expr` `.ident` loads one quad for every type (codegen.asm:578-596) and
`store_to` stores one quad (codegen.asm:397-431). So the sequence "fix P1-2" →
"silently truncated structs" is one commit away. The copy path must be added *with*
P1-2, not after it. Same seam: an initialiser on a struct local
(`cg_stmt .vardecl`, codegen.asm:1679-1702) would go through `store_to` and write 8
bytes.

### P1-4 — A struct with more than `MAX_FIELDS` (256) fields silently empties the
### field table for **every later struct**

`sm_collect_structs` stops copying fields at `sm_nfield == 256`
(sema.asm:656-657, 756-758) but keeps `sm_nfield` at 256, so the *next* struct
records `first = 256` and its own field loop immediately bails → **0 fields**. All
subsequent structs in the translation unit become fieldless and every field access
on them fails:

```astra
struct Big  { Int f0; … Int f255; }   // exactly 256 fields
struct Point { Int x; Int y; }
… p.x = 1;   // error[E0112]: this struct has no such field
```

(Observed with a 500-field struct: the 256 limit is hit and `b.f499` reports
"no such field", not "too many fields".) `MAX_STRUCT` (64) is at least diagnosed, but
only indirectly, as `E0111 unknown type name` for a declared struct.

### P1-5 — Struct values are silently reinterpreted as integers at builtin call sites

`io.println` accepts any type. With `struct Line { Point a; Int tag; }`:

```astra
io.println(l.a);   // prints 873503455000 — the ADDRESS of l.a
io.println(l);     // prints 1 — the contents of the first field
```

`cg_expr .member` deliberately leaves the address in `rax` for `TY_STRUCT`/
`TY_ARRAY` (codegen.asm:533-536) and `cg_expr .ident` loads one quad. No diagnostic
in either case. Any `print`-like builtin that accepts a struct-typed argument
produces garbage that looks plausible.

### P1-6 — 64-name cliff: `ps_name_id` returns id **0** when the name table is full

`ps_name_id` (parser.asm:520-563) caps at 64 names and, when full, does
`xor eax, eax` (parser.asm:557-558) — silently returning the id of the *first*
type name rather than reporting an error. Consequences at ~64 distinct named types
(observed with 65 struct declarations + uses):

* a declared struct is reported as `E0111 unknown type name`, and
* a field access on another struct fails with `E0112 this struct has no such field`
  for a field that *does* exist in the declared struct — consistent with the local
  having been typed as a different (aliased) struct.

The cliff is silent aliasing, not a clean "too many type names" error, and it also
explains why repeated uses past the limit stop consuming `TY_MAX` slots.

### P2 findings

1. **`zero_var` knows nothing about the slot reservation.** It re-derives byte
   count from `ty_size` at codegen time (codegen.asm:1594-1599) while the slot was
   sized at sema time. Equal for every resolvable type, but the coupling is
   unguarded, and the size-0 case is asymmetric: `sm_slot_bytes` always reserves ≥ 8
   bytes, `zero_var` emits **zero** stores, so such a local is left uninitialised
   (garbage) instead of zeroed. It also *unrolls* one `mov qword` per 8 bytes — a
   3904-byte struct costs 488 instructions (codegen.asm:1601-1616).
2. **Byte slots are never released at block exit.** `check_block` restores
   `sm_nlocal` (sema.asm:1128, 1138-1140) but not `sm_nslot`; `check_for` does the
   same (sema.asm:1263, 1295). Six consecutive blocks each declaring an 800-byte
   struct → `E0201` although never more than 800 bytes are live (verified). This is
   the one place where the *count*-based `sm_track_max` (sema.asm:229-239) and the
   *byte*-based slots interact: the high-water mark of `sm_nlocal` is a valid proxy
   for the warning scan **only because slots are never recycled**. If slots are
   recycled to fix this leak, `sm_maxlocal` must become byte- or slot-generation
   based, otherwise the unused-variable scan will read entries whose storage has
   been handed to a later variable.
3. **E0201 is a diagnostic, not an invariant.** `sm_slot_bytes` keeps allocating
   past `FRAME_LOCAL_MAX` and the check is emitted once per offending declaration
   (sema.asm:1437-1444) — a function with 250 struct locals produces ~20 identical
   errors (observed). Any future slot-allocating path that forgets the check (or a
   decision to downgrade E0201 to a warning) puts struct locals straight into the
   argument/temporary area.
4. **`emit_strings` clobbers callee-saved `r13`** — `xor r13,r13` /
   `inc r13` / `[rax+r13]` at codegen.asm:2074-2082, and the epilogue
   (codegen.asm:2092-2096) restores only `rbx` and `r12`. Benign today only because
   no caller keeps a value in `r13` across `codegen_run`.
5. **Stack alignment at emit-helper calls.** `E`/`EI`/`EN`/`emit_lab`…
   (codegen.asm:184-208, 220-234) do `sub rsp, 40` then `push rcx` then `call`, so
   `rsp ≡ 8 (mod 16)` at the call site and every `b2_*` callee is entered
   misaligned. Harmless only because `mem.asm` uses no xmm/aligned SSE today; it
   will fault the day a callee saves xmm with `movaps`.
6. **Dead reads of uninitialised stack:** `mov rdi, [rbp-40]` in `sm_member`
   (sema.asm:2070, 2079) and `check_lvalue` (sema.asm:2147) — `[rbp-40]` is never
   written in those frames. Value lands in `rdi` and is discarded, so this is
   cosmetic, but it is the pattern a future reader will copy.
7. **`cg_addr` fails open.** Unsupported lvalue kinds return `rax = 0` with no
   diagnostic (codegen.asm:343-344), so any future aggregate-valued expression
   (struct-returning call, index expression) becomes a store through address 0
   instead of a compile error. Add an error path before value semantics land.
8. **`type_name` has no case for `TY_STRUCT`/`TY_ARRAY`/`TY_PTR`**
   (sema.asm:119-138) → every struct-related `E0101`/`E0108` prints "unknown":
   `expected unknown, found unknown` for `p = q` (verified).
9. **Zero-size field types are accepted and alias the next field.** `struct S { Void
   v; Int x; }` gives `v` and `x` both offset 0 (verified) — same hazard for a
   `TY_ERROR` field (type-table full) and for a deferred `TY_NAMED` field. Reject
   fields whose `ty_size == 0` in `sm_collect_structs`/`sm_resolve_structs`, and
   reject `Void` as a field type in `parse_struct`.
10. **Duplicate field names are not detected.** `struct S { Int x; Int x; }` builds;
    `s.x` resolves to the first, the second wastes 8 bytes (verified).
    `sm_collect_structs` (sema.asm:751-772) never compares field names, although
    `E_REDEF_STRUCT` exists.

---

## 5. Value semantics: not implemented (confirmed)

| construct | status |
|---|---|
| `Point p; Point q; q = p;` | **rejected** `E0101` (cause P1-2, not intent) — no copy emitted |
| struct as argument | **rejected** `E0101`, same cause |
| struct as return value | rejected by the same `types_assignable` path |
| struct initialiser (`Point p = …;`) | no struct literal exists; the initialiser path would use `store_to` → 8-byte store (P1-3) |
| nested struct member read/write (`l.a.x`) | **works** (address chaining in `cg_addr`) |
| passing a struct to `print` | **accepted**, prints address or first field (P1-5) |

So no struct value ever crosses a copy today — but the protection is accidental (a
type-equality bug), and removing that bug alone produces silent 8-byte copies.

---

## 6. What a copy will collide with (item 6 checklist)

* **Overlapping src/dst.** The only alias that can arise today is whole-variable
  self-assignment (`p = p`, which *is* accepted — verified). `rep movsb`/a byte loop
  handles `dst == src`; any "load into a temp then store" scheme is fine too, but a
  scheme that assumes a fixed `size` and moves forward is only safe while nothing
  can produce a *partially* overlapping pair (impossible until pointers/arrays
  exist — note both are already `TY_PTR`/`TY_ARRAY` in the type table).
* **DF.** There is no `cld` anywhere in the compiler or runtime (`grep` is empty),
  and no `rep movs*`. Generated code inherits DF=0 from the Windows ABI. Emit an
  explicit `cld` when the first `rep movsb` copy is introduced rather than relying
  on the caller.
* **Red zone.** None on Win64. The fixed frame keeps `rsp = rbp-8192` for the whole
  function, so locals/args/temps are above `rsp` and safe; the only escapes are
  `temp ≥ 448` and `arg depth ≥ 129` (§3).
* **xmm alignment.** All emitted floating-point traffic is `movsd`/`movq`
  (codegen.asm:95, 101, 153-154 and the `t_movq_*` pair), which is
  alignment-agnostic — safe. Struct
  offsets and sizes are multiples of **8, not 16**, so a copy that uses `movdqa`/
  `movaps`, or that assumes a 16-byte-aligned object, will fault on the second
  element of any struct array. If vectorised copies are ever wanted, either keep to
  `movdqu`/`movups` or change `sm_slot_bytes`/field alignment to 16.

---

## 7. Checked and clean (don't re-review these)

* `sm_field_lookup` r13 save/restore (the recent fix) — correct.
* Every helper's `[rbp-N]` use stays inside its own `sub rsp, N` (0 violations).
* `sm_resolve_structs` field-offset walk == struct-size walk (offsets are dense, no
  gaps beyond the intended 8-byte alignment).
* `zero_var` byte range == slot reservation for every resolvable type.
* No struct local can overlap the argument area or the temporaries **while E0201 is
  enforced**.
* `ty_recount_arrays` (type.asm:510-539) correctly re-derives array sizes after
  named types are fixed up.
* Nested struct (`struct-in-struct`) member access and zeroing work end to end.
