# Struct memory-safety review — Phase A follow-up

Independent review of struct **memory safety** in the `stage3-wip` tree, after the
two P0 fixes landed in `c33c26c` (signed `jge` in `sm_slot_bytes`, and struct-size
deferral no longer aborting the whole pass).

Nothing in `compiler/`, `tests/`, `runtime/` or `tools/` was modified. The only file
added is this one. All experiments were run with scratch builds in
`%TEMP%\srev\` (`astra_head.exe` = commit `c33c26c`; `astra_new.exe` = the working
tree at review time), so the repo working tree is untouched.

---

## 0. State reviewed (read this first)

The tree **was being edited while this review ran**. `compiler/sema.asm` changed
three times during the session (an uncommitted E0118 / duplicate-field / global-size
change is in flight). Everything below describes the working tree as of these hashes:

| file | md5 | lines |
|---|---|---|
| `compiler/sema.asm` | `babc1fd70d63a5dcf8478b51ac5eef61` | 2498 |
| `compiler/codegen.asm` | `cf0f1ed0046d7551c82463a2feb23c8e` | 2333 |
| `compiler/type.asm` | `4b92f17ec09c5aa7d9d1bfb0a513f9a6` | 546 |
| `compiler/main.asm` | `677310ba2d2e60379ecb4bf2a24fa18b` | 1411 |

Line numbers are from those hashes; every citation also names the enclosing
function so it survives the next edit.

Committed state (`c33c26c`) differs and is weaker: it has **no** `E0118`, **no**
`sm_check_structs`, every global access assembles to `lea rax, [rel astra_g_x], rax`
(`t_closeb` = `"], rax"` was used to close a `rel` operand → NASM error, verified),
and `emit_globals` gives every global exactly 8 bytes. The working tree fixes the
global addressing and sizing and adds the E0118/E0111 struct validation. This review
covers the working tree; where HEAD behaves differently it is called out.

**One-line verdict:** the two Phase A fixes are correct as far as they go, but they
close the `-1` sentinel path only. The *sizing* path is still broken in a way that
produces programs which compile cleanly and smash the stack, and the validation that
just landed cannot see it because the struct involved has a plausible-looking size.

---

## 1. Findings

| # | Severity | Finding | Where |
|---|---|---|---|
| P0-1 | **P0** | A struct field of type `T[n]` (array of a struct type) contributes **0** bytes to the struct's size. The struct is frozen too small, field offsets are then computed with the corrected size, and every member write past the frozen size leaves the reserved slot — through saved `rbp` and the return address. Proven: SEGV. | `type.asm:357-372` (`ty_array`), `sema.asm:902-906` (`.f_concrete`), `sema.asm:922-923` (freeze), `sema.asm:960` (too late), `sema.asm:976-988` (offsets) |
| P0-2 | **P0** | A struct initialised from a **non-lvalue** (a struct-returning call) emits `mov rdi, rax; mov rsi, rax; rep movsb` where `rax` was never loaded → `rep movsb` writes to an arbitrary address. `cg_addr` returns 0 for anything that is not `N_IDENT`/`N_MEMBER` and emits no code. Proven: SEGV, no diagnostic. | `codegen.asm:340-346` (`cg_addr`), `codegen.asm:405-427` (`emit_agg_copy`) |
| P0-3 | **P0** | Struct **parameters** reserve their full size via `sm_slot_bytes` with **no** `FRAME_LOCAL_MAX` check (only `check_vardecl` has it), so a large struct parameter reserves a slot below `rsp`. Only 8 bytes are ever passed, so the rest is uninitialised. Proven: `mov [rbp-8800], rcx` under `sub rsp, 8192`. | `sema.asm:1369-1379` (`check_fn`) vs `sema.asm:1738-1746` (`check_vardecl`) |
| P1-1 | P1 | `zero_var` and `emit_agg_copy` trust the same wrong struct size, so a mis-sized struct is only partly zeroed and copies are silently truncated (no diagnostic either way). | `codegen.asm:1648-1653`, `codegen.asm:415-419` |
| P1-2 | P1 | Aggregate return by value is accepted but returns 8 bytes (`rax` = first field value), and the caller then treats it as an address. No `E0202`. | `codegen.asm` `.ret`/`store_to` path; pushed by `sema` accepting `-> P` |
| P1-3 | P1 | `E0201` is diagnostic-only: `sm_slot_bytes` never fails or clamps, and block scopes never release slot bytes. The frame is safe today only because a diagnostic with severity 1 blocks codegen. | `sema.asm:215-231`, `sema.asm:1422-1441` (`check_block`) |
| P2-1 | P2 | >256 fields and >64 structs are **silently dropped** at collection; a 300-field struct becomes a 256-field struct with no diagnostic at the declaration. | `sema.asm:748`, `sema.asm:783` |
| P2-2 | P2 | Field offsets are stored as qword and read back as dword (`[rax+24]` at `sema.asm:983` vs `sema.asm:2391`), and several `i32` fields are read as qword (`sema.asm:1026`, `sema.asm:880`). With a `-1` size the offset becomes `0x1_0000_0000` and truncates to 0 → field aliasing. | see left |
| P2-3 | P2 | `E0118`'s caret lands on the *next* top-level declaration (struct AST nodes carry no `NA_LINE`/`NA_COL`), so the diagnostic cannot be located. | `sema.asm:1157-1163` |
| P2-4 | P2 | `zero_var` emits one `mov qword` per 8 bytes (256 instructions for a 2 KB struct); `rep movsb` is emitted without `cld`; the copy is forward-only (not overlap-safe if pointers ever alias). | `codegen.asm:1655-1670`, `codegen.asm:426-427` |
| P2-5 | P2 | More than 64 distinct type names silently alias to name id 0 → a field can bind to the *wrong* struct (latent type confusion). | `parser.asm:557-571` (`.full: xor eax,eax`) |

---

## 2. P0-1 — an array-of-struct field is sized as 0

### Mechanism

`ty_array` caches the size at parse time:

```
type.asm:357  ty_array:
type.asm:369          mov     ecx, [rbp-8]      ; elem type index
type.asm:370          call    ty_size
type.asm:371          imul    eax, [rbp-16]     ; * len
```

At parse time the element of `P[2]` is always a `TY_NAMED` entry (there is no other
producer: `ty_struct` at `type.asm:385` has **no callers**), and a `TY_NAMED` entry
has size 0 until `ty_fixup_named` rewrites it. So `ty_array` stores **size 0** for
every array of a struct type, regardless of declaration order.

The struct size fixed point then reads that stale 0 through `.f_concrete`:

```
sema.asm:902  .f_concrete:
sema.asm:904          call    ty_size          ; 0 for P[n]
sema.asm:912          add     r13, rax         ; contributes nothing
sema.asm:923          mov     [r12+16], r13    ; size frozen — never revisited
```

`ty_recount_arrays` repairs the array type at `sema.asm:960`, i.e. **after** the
freeze, and step 5 computes field offsets with the repaired values at
`sema.asm:976-988`. Nothing ever compares the resulting extent against the frozen
size, so `offset + field size` can exceed the struct size that `sm_slot_bytes`
reserved.

`sm_check_structs` (the change that just landed) cannot catch this: the struct **is**
sized (8, not -1), so the recursion branch is skipped and the unknown-type branch
sees a known field type.

### Proof (smallest test)

```astra
#use std.io

struct P { Int a; Int b; }

struct S {
    P[1] xs;
    Int tail;
}

process main() -> Void {
    S s;
    s.tail = 7;
    io.println(1);
}
```

`check` → `ok`. `build` → `built`. Generated code (`build/t13_control.asm`):

```
    sub rsp, 8192
    mov qword [rbp-8], 0        ; zero_var: 8 bytes — S was sized 8
    mov rax, 7
    lea rax, [rbp-8]
    add rax, 16                 ; tail is at offset 16
    mov [rax], rcx              ; -> [rbp+8] = the return address
```

Run → **SIGSEGV, exit 139**. The slot is 8 bytes, the layout needs 24, and the write
lands on the return address. Declaration order does not matter: with `P` declared
*before* `S` the output is byte-for-byte identical (both cases verified).

`Int[3] xs` (primitive array) and `P xs` (non-array struct field) are laid out
correctly (slot 32 / 24, field address inside the slot) — the defect is specific to
`TY_ARRAY` whose element is `TY_NAMED`.

Globals hit the same defect, with data-segment corruption instead of a crash:
`emit_globals` reserves `ty_size` bytes (`codegen.asm:2201-2202`), so a mis-sized
global is 8 bytes while its field write goes to `+16`, over the next `.data` object.
Verified: a following global's last field (set to 111) reads back **7** after writing
`gs.tail`.

### Smallest fix

Two changes, both small:

1. In the fixed point, don't trust `ty_size` for an array of a named type — resolve
   the element first and defer if it is unknown/unsized (mirroring `.defer_field` at
   `sema.asm:932`), or simply recompute `ty_size(elem) * ty_len` from the struct
   table at that instant.
2. Regardless of (1), add the missing invariant after step 5: compute
   `extent = max(offset + round8(field size))` per struct and require
   `extent <= [r12+16]`; report (E0118-class, or a new code) if not. That turns any
   future sizing bug into a compile error instead of a stack smash.

---

## 3. P0-2 — aggregate copy from a non-lvalue copies from/to garbage

`cg_addr` handles only `N_IDENT` and `N_MEMBER`; anything else falls through to

```
codegen.asm:345          xor     eax, eax
codegen.asm:346          jmp     .done
```

— it returns 0 **and emits no instruction**. `emit_agg_copy` never checks and always
assumes an address is in `rax`:

```
codegen.asm:408          call    cg_addr          ; dest
codegen.asm:409          lea     rcx, [rel t_mov_rdi]
codegen.asm:410          call    E                ; "    mov rdi, rax"
codegen.asm:412          call    cg_addr          ; src — emits NOTHING for a call
codegen.asm:413          lea     rcx, [rel t_mov_rsi]
codegen.asm:414          call    E                ; "    mov rsi, rax"
codegen.asm:421-427      mov ecx,<size> / rep movsb
```

### Proof

```astra
struct P { Int a; Int b; }

process mk() -> P {
    P r;
    r.a = 5;
    r.b = 6;
    return r;
}

process main() -> Void {
    P q = mk();
    io.println(q.a);
}
```

`check` → `ok` (struct returns are not rejected). Generated `astra_fn_main`:

```
    mov rdi, rax        ; rax is whatever the caller left there
    mov rsi, rax
    mov ecx, 16
    rep movsb           ; 16 bytes to an arbitrary address
```

Run → **SIGSEGV, exit 139**. (`mk` itself returns `mov rax, [rbp-16]`, i.e. the
*value* of `r.a`, not an address — see P1-2.)

`emit_agg_copy` must either take a node kind it can address, or refuse: check the
result of `cg_addr` (it returns 0 / `NULL` for unsupported nodes — use that) and raise
a diagnostic at sema instead, and/or have sema reject aggregate initialisers whose
RHS is not addressable.

---

## 4. P0-3 — struct parameters bypass the frame limit

Parameter slots are reserved in `check_fn` with exactly the same call as locals:

```
sema.asm:1369          call    ty_size
sema.asm:1370          call    sm_slot_bytes
sema.asm:1372          mov     [rdi+L_SLOT], eax
sema.asm:1373          mov     [r12+NA_SLOT], eax
```

but the `FRAME_LOCAL_MAX` test exists only in `check_vardecl`
(`sema.asm:1738-1746`). `sm_slot_bytes` itself never fails; it just keeps adding to
`sm_nslot` (`sema.asm:229-231`).

### Proof

```astra
struct Big { Int[1100] d; }     // 8800 bytes
global Big gb;
process sink(Big b) -> Void { io.println(1); }
process main() -> Void { sink(gb); io.println(2); }
```

`check` → `ok`, `build` → `built`, `astra_fn_sink` contains

```
    sub rsp, 8192
    mov [rbp-8800], rcx        ; 608 bytes below rsp, outside the frame
```

Runs "fine" only because the stack below `rsp` happens to be mapped; a larger
parameter reaches the guard page (unrecoverable stack overflow), and any call or
interrupt in between clobbers the slot. The same function with a *local* of that type
is correctly rejected with E0201 — the parameter path is the hole.

Note the second half of the problem: only 8 bytes are ever passed (`mov rcx, …`), so
even an in-frame struct parameter is half uninitialised. A struct parameter today
prints garbage: `process sum(P p) { return p.a + p.b; }` with `v.a=3, v.b=4` printed
`3` (and `140718193795860` on an earlier build) because `p.b` reads a slot the caller
never wrote.

Smallest fix: run the same `FRAME_LOCAL_MAX` check in the parameter loop (or move the
check into `sm_slot_bytes` so no caller can forget it), and reject aggregate
parameters with `E0202` until the ABI exists.

---

## 5. Answers to the five questions

### Q1 — Can a `-1` size still reach codegen / `zero_var` / `emit_agg_copy` / an offset computation?

**In the current tree, no for the paths that emit a diagnostic — yes for one path that
doesn't.** `ty_size` is a *dword* load (`type.asm:203-213`, `mov eax, [rdx+12]`), so a
`-1` size comes back as `0xFFFFFFFF` zero-extended into `rax`. Every consumer that
does arithmetic then works on 4 GiB. What stops it today is exactly three **signed**
compares:

| call site | function | how the value is used | signed? |
|---|---|---|---|
| `sema.asm:222-223` | `sm_slot_bytes` | `cmp eax, 8` / `jge .have` → clamps to 8 | **signed** ✔ (the Phase A fix) |
| `codegen.asm:418-419` | `emit_agg_copy` | `test eax, eax` / `jle .done` → skips the copy | **signed** ✔ |
| `codegen.asm:2202-2203` | `emit_globals` | `cmp eax, 8` / `jg .gsized` → falls back to `dq 0` | **signed** ✔ (new) |
| `sema.asm:902-912` | `.f_concrete` (size fixed point) | `add rax,7` / `and rax,-8` / `add r13,rax` | **no compare at all** |
| `sema.asm:984-988` | `.off_field` (field offsets) | `add rax,7` / `and rax,-8` / `add r13,rax` | **no compare at all** |
| `codegen.asm:1650-1658` | `zero_var` | `add eax,7` / `and eax,-8`, then `cmp ebx,eax` / `jae` | unsigned loop bound, but `-1` rounds to **0** → zeroes nothing (fails closed) |
| `type.asm:369-371` | `ty_array` | `imul eax, len` — no check | **none** |
| `type.asm:527-529` | `ty_recount_arrays` | `imul eax, [r12+8]` — no check | **none** |
| `type.asm:493-496` | `ty_fixup_named` | size narrowed to dword and stored into the type table | **none** |

So: `-1` no longer reaches codegen through `sm_slot_bytes`, `zero_var` (rounds to 0,
benign) or `emit_agg_copy` (skips, benign-but-silent). It *does* still reach the
offset arithmetic at `sema.asm:985` for any struct left unsized, where
`0xFFFFFFFF + 7 & ~7` = `0x1_0000_0000`; that value is stored as a qword at
`sema.asm:983` and read back as a dword at `sema.asm:2391`, i.e. **truncated to 0** →
every field aliases offset 0. Reachable only until the error gate fires, because the
programs that produce it are now rejected by E0111/E0118 (P2-2).

The dangerous path is not `-1` at all: it is a **wrong positive size** (P0-1), which
no compare catches and which reaches codegen, `zero_var`, `emit_agg_copy` and the
offset computation identically.

### Q2 — Once an unresolved struct is rejected with E0118, can codegen still run on it?

**No.** Every entry point funnels through `analyze`, which gates on the diagnostic
counter:

* `analyze` returns `dg_count` (nonzero) on any error (`main.asm:482-495`);
* `build` checks it and jumps to `.compile_error` before `codegen_run`
  (`main.asm:812-816` → `.compile_error` at `main.asm:865`);
* `check` does the same (`main.asm:1363-1365`);
* `run` goes through `build` (`main.asm:1340`, `1350`);
* `err_node` → `diag_error` → `inc qword [dg_count]` (`sema.asm:428-450`,
  `diagnostics.asm:583`).

Verified: self-referential (`struct Node { Node next; … }`) and mutually recursive
structs now fail with `E0118` and no `.asm` is produced; an unknown field type
(`Bogus b;`) and an unknown array element (`Unknown[2] xs;`) fail with `E0111`.

Three caveats:

1. The gate is the **only** thing protecting the frame. `sm_slot_bytes` and the
   parameter path still assign slots for the rejected types, so if `E0201`/`E0118`
   were ever routed to `warn_node` (severity 2, `dg_warncount`) instead of
   `err_node`, codegen would emit writes past the slot.
2. `E0118` covers "unsized and reaches itself"; it does **not** cover "sized but
   wrong", which is P0-1.
3. At HEAD `c33c26c` there is no `E0118` at all and no `sm_check_structs`: the
   self-referential struct compiles to an 8-byte slot and `check` prints `ok`.

### Q3 — `emit_agg_copy`

* **Size width** — correct but narrow: `mov [rbp-24], eax` (dword) then
  `mov ecx, [rbp-24]` → `mov ecx, N` (`codegen.asm:420-424`). Both halves are 32-bit
  and `mov ecx` zero-extends into the `rcx` that `rep movsb` consumes, so the width
  matches; the size comes from the **destination** node's type
  (`codegen.asm:415-417`), which is safe only because `types_assignable` already
  forces the same struct id (`sema.asm` `types_assignable`, sid comparison).
* **`rsi`/`rdi` across the emitted code** — yes, preserved. The only code emitted
  between `mov rdi, rax` / `mov rsi, rax` and `rep movsb` is `lea rax, [rbp-N]`,
  `lea rax, [rel astra_g_x]`, `add rax, N` and `mov ecx, N` — nothing touches
  `rdi`/`rsi`. Verified in generated code with a member-chain destination:
  `lea rax,[rbp-48]; add rax,16; mov rdi,rax; lea rax,[rbp-16]; mov rsi,rax;
  mov ecx,16; rep movsb` (runs correctly).
  The real defect here is the opposite one: for a non-lvalue source `cg_addr` emits
  **nothing**, so both registers are loaded from a stale `rax` (P0-2).
* **`src == dst` / overlap** — `s = s` produces `rdi == rsi`; `rep movsb` with equal
  pointers is a byte-wise self-copy and is harmless. Partial overlap is not
  expressible with today's lvalue-only operands (there is no way to name two
  partially overlapping structs without pointers), so it is currently unreachable;
  once pointers or struct returns land, a forward `rep movsb` is not memmove-correct
  and will silently corrupt overlapping copies.
* **DF** — no `cld` is emitted anywhere before `rep movsb`. The compiler never emits
  `std`, and the Win64 ABI requires DF=0 in and out of every function, so DF is clear
  in practice; but the correctness of every struct copy rests on an ABI assumption
  that is one stray `std` away from reversing every copy in the program. Emitting
  `cld` before `rep movsb` costs one instruction and makes it locally provable.
* Sizing failure is silent: `jle .done` skips the copy with no diagnostic, so a
  program with an unresolvable size compiles and no-ops the assignment (`w = v`
  leaves `w` untouched — verified at HEAD where `-1` sizes reach codegen).

### Q4 — `zero_var`, and structs larger than `FRAME_LOCAL_MAX`

* **Exact reserved bytes:** yes, for any type whose size is ≥ 8. `zero_var` rounds
  `ty_size` up to 8 (`codegen.asm:1650-1653`) and `sm_slot_bytes` rounds
  `max(size,8)` up to 8 (`sema.asm:222-227`), so the two agree, and the loop walks
  `[rbp-slot]`, `[rbp-slot+8]`, … which is exactly the reserved region (verified:
  a 40-byte struct → 5 stores at `rbp-40 … rbp-8`; `Int` → 8 stores-bytes for a
  4-byte type, still inside the 8 reserved).
  It agrees **with the wrong size** whenever the size is wrong (P0-1): the 24-byte
  struct above is zeroed for 8 bytes, leaving 16 bytes of stale stack inside the
  object.
* **Larger than `FRAME_LOCAL_MAX` (3904):** for *locals*, `E0201` fires
  (`sema.asm:1738-1746`, unsigned `jbe` against `dword [sm_nslot]`) and, because it
  is severity 1, codegen never runs — verified with a 4800-byte struct (`check` exit
  1, no `.asm`). `sm_slot_bytes` itself does **not** fail: it reserves the requested
  bytes and keeps accumulating (`sema.asm:229-231`), and the per-variable diagnostic
  can fire many times for one function. The only structural safety margin is that
  the emitted frame is `FRAME = 8192` (`codegen.asm:25`) while the limit is 3904,
  so a downgrade of `E0201` to a warning would still be safe up to 8192 bytes and
  unsafe above it. For *parameters* the limit is not checked at all (P0-3) — there
  the 8192 frame is the only bound and it is already exceeded by the 8800-byte case.
* Slot bytes are never released at block exit: `check_block` restores `sm_nlocal`
  (`sema.asm:1441`) but not `sm_nslot`, so three sequential 1500-byte structs
  in three blocks are rejected although only one is live. That is conservative (the
  frame is static), but it means `E0201` is a sum-of-all-declarations budget, not a
  liveness budget — worth a comment so nobody "fixes" it by releasing slots without
  giving codegen slot reuse.
* `zero_var` is never reached for a global: globals live in `.data` and are emitted by
  `emit_globals`; `N_VARDECL` nodes inside a function body are always locals.

### Q5 — Remaining unsigned compares, dword/qword mismatches, i32-read-as-qword

* **Unsigned compares on sizes:** the only remaining ones are loop bounds over
  already-rounded values (`zero_var` `cmp ebx,eax`/`jae` at `codegen.asm:1657-1658`,
  the round counter `cmp dword [rbp-32], MAX_STRUCT+1`/`ja` at `sema.asm:857`). Both
  are correct for their domains. `sm_nslot`'s frame test is
  `cmp dword [sm_nslot], FRAME_LOCAL_MAX` / `jbe` — correct (unsigned), and it
  correctly catches a negative `nslot` because that becomes a huge unsigned value.
* **`sm_nslot` is declared `dq` but only ever read/written as a dword**
  (`sema.asm:61`, `229-231`). Consistent today; a single qword read would pick up
  garbage from the high half. Declare it `dd` (or make every access qword).
* **Field offsets: qword store, dword read.** `sema.asm:983`
  (`mov [rax+24], r13`) stores a 64-bit offset; `sema.asm:2392-2393`
  (`mov edx, [r12+24]` → `mov [rcx+NA_SLOT], edx`) and `cg_addr`'s
  `mov ecx, [rax+NA_SLOT]` read 32 bits. Offsets ≥ 4 GiB truncate — and the only way
  to produce such an offset is the `-1` size path described in Q1, where it truncates
  to 0 and aliases field 0 (observed at HEAD: `n.value` and `n.next` both at offset 0
  for a self-referential struct).
* **`i32` fields read as qword:** `sema.asm:1026` (`mov rax, [r13+8]`, the field-name
  length, stored as a dword at `sema.asm:791`) and `sema.asm:880`
  (`mov rax, [rax+16]`, the field type index, stored as a dword at `sema.asm:793`).
  Both are immediately narrowed (`mov [rbp-48], eax`) or compared against a
  zero-extended value, so they only "work" because the arena happens to be zeroed;
  the qword read of the name length is a real latent mismatch (a non-zero high dword
  would make every field lookup miss and report E0112).
* **`ty_size` is a dword load** (`type.asm:211`) and `ty_fixup_named` narrows the
  struct size to a dword (`type.asm:493-496`), so the `-1` sentinel is really
  `0xFFFFFFFF` in the type table and every unsigned consumer sees 4 GiB. Consider
  making "unresolved" a distinct out-of-band value (or checking `>= 0` explicitly at
  the three sites above) rather than relying on the sentinel surviving a narrowing.

---

## 6. What the Phase A fixes actually cover

| path | before `c33c26c` | now |
|---|---|---|
| `-1` size → slot reserved at `[rbp-0]` | overwrote saved `rbp` | clamped to 8 bytes, no crash ✔ |
| one unsized struct aborting the whole size pass | other structs stayed unsized | deferred per struct, pass continues ✔ |
| unsized struct reaches codegen | silently accepts, emits nothing useful | **rejected** (E0111/E0118, working tree) ✔ |
| wrong *positive* size (array of struct) | stack smash | **still a stack smash** ✗ (P0-1) |
| struct param frame limit | unchecked | **still unchecked** ✗ (P0-3) |
| aggregate copy of a non-lvalue | wild `rep movsb` | **still wild** ✗ (P0-2) |

The `jge` fix is correct, but it treats the symptom (`-1` reaching a rounding
routine). The invariant that would have caught the array-of-struct case — *the layout
computed in step 5 must fit in the size frozen in step 2* — is still missing, and
that is the one check that makes the whole area safe against the next sizing bug.

---

## 7. Fixtures worth adding

Each is a complete `.ast` file; the P0 ones are 10-15 lines.

1. `tests/stage3_struct/diag/array_of_struct_field_size.ast` — P0-1. Either compile
   error (preferred, with the invariant check) or a run test asserting the offsets;
   today it SEGVs.
2. `tests/stage3_struct/run/array_of_struct_field.ast` — P0-1 positive case: same
   struct, `s.tail = 7`, then read a neighbouring local and assert it is unchanged
   (the current code overwrites `[rbp+8]`).
3. `tests/stage3_struct/diag/struct_init_from_call.ast` — P0-2 (`P q = mk();`).
   Expect a diagnostic (E0202-class) rather than a wild `rep movsb`.
4. `tests/stage3_struct/diag/struct_param_frame_limit.ast` — P0-3: an 8800-byte
   struct parameter must be E0201, not `mov [rbp-8800], rcx`.
5. `tests/stage3_struct/diag/global_array_of_struct.ast` — P0-1 in `.data`: two
   globals, write one's high field, assert the other is untouched.
6. `tests/stage3_struct/diag/recursive_caret.ast` — P2-3: assert the E0118 caret is
   on the offending field, not on the next declaration.
7. `tests/stage3_struct/diag/wide_struct.ast` — P2-1: a 300-field struct should be
   rejected (or the limit raised), not silently truncated to 256 fields.

---

## 8. Reproduction

```
# scratch build of the working tree (no repo writes)
nasm -f win64 -I compiler/ -g -w-label-redef-late -o %TEMP%\srev\obj\<m>.obj compiler\<m>.asm
# modules: mem lexer diagnostics type parser sema codegen main, then link with
# /ENTRY:astra_compiler_entry, /SUBSYSTEM:CONSOLE, /NODEFAULTLIB, kernel32.lib

%TEMP%\srev\astra_new.exe check <fixture>.ast
%TEMP%\srev\astra_new.exe build <fixture>.ast   # writes build\<base>.asm
```

Observed for the fixtures in this document (working-tree compiler):

| fixture | check | build | run |
|---|---|---|---|
| array-of-struct field, `P` before `S` | ok | ok | **exit 139 (SEGV)** |
| array-of-struct field, `P` after `S` | ok | ok | **exit 139 (SEGV)** |
| struct field (`P xs`) | ok | ok | exit 0 |
| `Int[3] xs` | ok | ok | exit 0 |
| `P q = mk();` | ok | ok | **exit 139 (SEGV)** |
| `global` struct, well sized | ok | ok | exit 0 (`times 16 db 0`) |
| `global` struct, array field | ok | ok | exit 0, **clobbers the next global** |
| 8800-byte struct parameter | ok | ok | exit 0, write at `[rbp-8800]` |
| 4800-byte struct local | **E0201** | blocked | — |
| self-referential struct | **E0118** (caret misplaced) | blocked | — |
| mutually recursive structs | **E0118 ×2** | blocked | — |
| unknown field type / unknown array element | **E0111** | blocked | — |
| 300-field struct | ok until a high field is used (**E0112**) | — | — |
