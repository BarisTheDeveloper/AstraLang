# Fix: duplicate structs and fields are never reported (E0117)

**Scope:** `stage3-wip`, working tree at `4c7c57d` (line numbers below are from this tree).
**Question:** why does `astra check` accept two `struct A` declarations when `E0117` is
registered in `codetab`, and what exactly has to change to make `sm_find_struct` match?
**Status of this document:** diagnosis + specification. No repository file was changed for
it. Every "verified" line below was produced by building the tree in a scratch copy
(`%TEMP%/astra_dbg`) with the proposed patch applied; the real tree was only built and run.

---

## 0. Verdict

| | |
|---|---|
| Why `E0117` never fires | `sm_collect_structs` passes the *name length* to `sm_find_struct` as a **64-bit** load: `mov rdx, [r12+NA_LEN]` (`compiler/sema.asm:733`). `NA_LEN` is an `i32` at `+76` and `NA_SPAN` is an `i32` at `+80`, so the qword load yields `len \| (span << 32)`. The span of an `N_STRUCT` node is the length of the token *after* the closing brace, so the compare against the correctly stored length fails for every entry. `sm_find_struct` therefore returns `-1` unconditionally and the `.dup` branch is dead. |
| Is `sm_find_struct` itself wrong? | **No.** It does the right thing (length check, then `mem_eq` over the text) and preserves `rbx`/`r12`. `mem_eq(a,b,len)` clobbers only `rax/rcx/rdx/r8` and uses no callee-saved register — its ABI is clean. The defect is entirely in the one caller that supplies the length. |
| Why the previous fix missed it | The earlier session fixed the value that is *stored* (`mov eax, [r12+NA_LEN]` → `[rbp-40]`, so table entries hold the correct 8-byte length) but left the value that is *passed* as the search key as a qword load. |
| Second, independent half | Duplicate **field** names have no check at all: `E0117` has exactly one emission site (the duplicate-struct branch). A struct with `Int x;` twice is accepted. |
| Does the same fix repair `sm_field_lookup`? | **Not applicable — `sm_field_lookup` name matching is already correct.** It receives a zero-extended 32-bit length (`mov r8d, [rcx+TK_LEN]` at the only call site, `sema.asm:2049`) and the field entries store zero-extended lengths, so length + `mem_eq` match properly. It has a different defect: it **clobbers `r13`** (`sema.asm:994`) without saving it. |
| Why field *access* is broken | Two causes, neither of them "offset 0": (1) `parse_type_at`'s `.named` path calls `ps_name_id` with `rcx`/`rdx` **swapped** (`compiler/parser.asm:457-461`), so `ps_names` holds `(ptr = length, len = pointer)` and the name map in `sm_resolve_structs` is `-1` for *every* type name — every `TY_NAMED` stays unresolved, so `P p;` fails with `E0111` and `p.x` with `E0113`; (2) with that fixed, struct codegen still fails at the NASM stage (`error: NASM failed`, exit 3) — the scheduled later phase. On this tree member access never reaches offset selection at all, so a "all fields resolve to offset 0" reproduction does not exist here. |
| Recommendation | 1 required one-instruction fix (§5 Fix A), 1 required feature with a prerequisite ABI fix (§5 Fix B/C), 1 recommended diagnostic-location fix (§5 Fix D), 1 next-phase fix for type-name resolution (§5 Fix E). Verified: with A+B+C+D+E the whole suite is green (27 passed = 24 existing + 3 new fixtures) and struct programs pass `check`. |

---

## 1. Reproduction

On this tree, exactly as given:

```bash
printf 'struct A {\n    Int x;\n}\n\nstruct A {\n    Int y;\n}\n\nprocess main() -> Void {\n    io.println(1);\n}\n' > build/dup.ast
./build/astra.exe check build/dup.ast      # ok: build/dup.ast          exit 0   <-- bug
```

Variants, all on the unpatched build:

| source | expected | observed |
|---|---|---|
| `struct Aa {}` + `struct Aa {}` (equal lengths, followed by `main`) | `E0117` | `ok:` exit 0 |
| `struct Point {}` + `struct Point {}` (different length from `Aa`) | `E0117` | `ok:` exit 0 |
| `struct Vec { Int x; Int y; Int x; }` | `E0117` | `ok:` exit 0 — no field check exists |
| `struct Aa {}` + `struct Ab {}` (equal length, different text) | no error | `ok:` exit 0 (correct) |
| duplicate `struct A` as the **last** declaration in the file, no `main` | `E0117` | **`E0117` reported, exit 1** |

That last row is the diagnostic key: when the duplicate struct is the final declaration,
the token after `}` is `EOF`, `ps_cur()` returns 0 in `ast_new`, and `NA_SPAN` is left 0 —
so `len | (0 << 32) == len` and the match succeeds even on the buggy build. The failure
therefore depends on the token *following* the struct, which is exactly what the byte
arithmetic in §2 predicts and why ad-hoc tests of "just two structs" looked fine.

---

## 2. Root cause: a 64-bit read of a 32-bit node field

Node layout (`compiler/astra.inc:159-175`):

```
+0 kind(i32) +4 op +8 a +16 b +24 c +32 d +40 e +48 next
+56 line(i32) +60 col(i32) +64 type(i32) +68 flags(i32)
+72 slot(i32) +76 len(i32) +80 span(i32) +88 tlen   NA_SIZE = 112
```

`len` and `span` are adjacent `i32`s, so `mov r64, [node+NA_LEN]` reads **both**:
`low32 = len`, `high32 = span`.

`compiler/sema.asm`, `sm_collect_structs` (lines 726-735):

```nasm
        mov     rax, [r12+NA_B]
        mov     [rbp-32], rax
        mov     eax, [r12+NA_LEN]        ; <-- 32-bit: the stored length is CORRECT
        mov     [rbp-40], rax
        mov     rcx, [r12+NA_B]
        mov     rdx, [r12+NA_LEN]        ; <-- BUG: 64-bit key = len | (span << 32)
        call    sm_find_struct
        cmp     rax, -1
        jne     .dup
```

`sm_find_struct` compares lengths first (`sema.asm:689-690`):

```nasm
        mov     rax, [r12+8]             ; registered length (qword, zero-extended)
        cmp     rax, [rbp-32]            ; != len | (span<<32)  -> always taken
        jne     .next
```

For `struct Aa { ... } process main()`:

```
registered length       = 0x0000000000000002
search key (qword read) = 0x0000000700000002      ('process' is 7 bytes)
```

The compare never succeeds, the loop falls through to `.none: mov rax, -1`, and the caller
registers the second struct as a new entry. `mem_eq` is never reached, which is also why
the bogus `ps_names` pointers from §4 cannot crash the compiler: the length check
short-circuits first.

Note that `NA_SPAN` on an `N_STRUCT` node is itself wrong (§4, Fix D): `parse_struct`
creates the node with `ast_new` *after* `ps_expect(TT_RBRACE)`, so line/col/span come from
the next token. That is what puts a non-zero span in the high dword here; it also misplaces
the caret (see §6).

### 2.1 Audit: are there other 64-bit reads of 32-bit node fields?

Scan of every `.asm` under `compiler/` for `mov r64, [reg+NA_*]` / `mov [reg+NA_*], r64`
where the field is `i32` (`KIND OP LINE COL TTYPE FLAGS SLOT LEN SPAN`):

| site | instruction | verdict |
|---|---|---|
| `sema.asm:733` | `mov rdx, [r12+NA_LEN]` | **the bug; fix A** |
| `codegen.asm:1687` | `mov rax, [r12+NA_TTYPE]` then `mov [rbp-40], eax` | harmless — the high dword (`NA_FLAGS`) is discarded; still better written `mov eax, …` |
| — | no 64-bit *writes* to any `i32` node field | clean |

`NA_B`/`NA_C`/`NA_A`/`NA_NEXT` are genuine pointers and are correctly read as qwords.

---

## 3. Callee-saved-register audit of the four functions

| function | saves | verdict |
|---|---|---|
| `mem_eq` | nothing (uses `rax rcx rdx r8` only) | clean; `r8=0` returns 1 (empty name matches), which is why the length check must come first |
| `sm_find_struct` | `rbx`, `r12` (`[rbp-8]`,`[rbp-16]`) | clean |
| `sm_struct_at` / `sm_field_at` | nothing (use `rax` only) | clean |
| `sm_collect_structs` | `rbx`, `r12`, `r13` | clobbers **`rdi`** via the stray `mov rdi, [rbp-40]` in the `.dup` branch (`sema.asm:782`). `[rbp-40]` holds a *length* there, not a pointer; the line is a copy of the "reload the live `rdi` after a diagnostic call" idiom used in `check_fn`. Not live today (`sema_pass` keeps nothing in `rdi` across the call), but it must go when `.dup` starts firing. |
| `sm_field_lookup` | `rbx`, `r12` only | **clobbers `r13`** (`sema.asm:994`, `mov r13, rax`) without saving it. Benign today (its only caller, `sm_member`, does not keep state in `r13`), fatal for Fix B, which calls it from `sm_collect_structs` while `r13` holds the current struct entry. |

---

## 4. Why `sm_field_lookup` is not the problem, and what actually breaks field access

`sm_field_lookup(ecx = struct id, rdx = name ptr, r8 = len)` (`sema.asm:975`):

```nasm
        mov     [rbp-24], rdx            ; name ptr
        mov     [rbp-32], r8             ; len (zero-extended 32-bit at the call site)
        mov     ecx, ecx
        call    sm_struct_at
        mov     r12, rax
        mov     ebx, [r12+24]            ; i32 first-field index
        mov     eax, [r12+28]            ; i32 field count
...
        mov     rax, [r13+8]             ; stored field length (zero-extended)
        cmp     rax, [rbp-32]
```

Every read is 32-bit-safe and the stored field lengths are written with
`mov ecx, [rbx+NA_LEN] / mov [rax+8], rcx` (`sema.asm:762-763`), i.e. zero-extended. Name
matching here is correct; it never returns field 0 as a fallback (the miss path is
`.none: xor eax,eax`).

What is broken is everything *upstream* of it:

1. **`ps_name_id` argument order** (`compiler/parser.asm:457-461`):

   ```nasm
   .named:
           mov     rcx, [rbp-8]
           mov     rdx, [rcx+TK_PTR]        ; rdx = text pointer
           mov     ecx, [rcx+TK_LEN]        ; ecx = length, overwrites rcx
           call    ps_name_id               ; ps_name_id(rcx = ptr, edx = len)  <-- reversed
   ```

   `ps_name_id` (`parser.asm:518`) therefore stores `ptr = length` and `len = pointer`
   into `ps_names`. `sm_resolve_structs` step 1 (`sema.asm:806-822`) then searches the struct
   table with `ptr = 1, len = 0x...5f...`, mismatches on length, and writes `-1` into
   `sm_n2s` for every name id. Step 4 never converts a `TY_NAMED`, so:
   * `P p;` → `E0111 unknown type name`
   * `p.x` → `E0113 field access needs a struct value`
   * any struct-typed field of another struct can never be sized.

   Verified: with only this swap corrected (plus Fix A), `check` exits 0 for a struct with
   two `Int` fields and both `p.a` and `p.b` resolve; with the swap reversed, `p.b` is
   "no such field" for every field but the first.

2. Struct codegen. With `check` clean, `build` stops at `error: NASM failed` (exit 3) —
   the scheduled later phase. Because of this, field **offsets** (`sm_resolve_structs`
   step 5, `sema.asm:932-963`) could not be verified end-to-end from outside; the
   assignment loop itself is straightforward 8-byte alignment and reads its `i32`
   cursor/count slots with 32-bit loads.

Latent design risk, worth noting but not required here: `ps_name_id` matches by **token
pointer**, not by text, so each textual occurrence of a type name consumes a slot of the
64-entry `ps_names` table and a `.full` return silently yields id 0 for every further
occurrence (all distinct types would share the first name's resolution). Keying by
length + `mem_eq` removes both the waste and the collision.

---

## 5. The fix

### Fix A — required, one instruction (`compiler/sema.asm`, `sm_collect_structs`)

```diff
         mov     rcx, [r12+NA_B]
-        mov     rdx, [r12+NA_LEN]
+        mov     edx, [r12+NA_LEN]
         call    sm_find_struct
```

`mov edx, …` zero-extends into `rdx`, which is exactly what `sm_find_struct` compares
against the stored qword length. This alone makes the `E0117` struct branch live.

### Fix B — required for the "field" half: reject repeated field names

`E0117`'s text (`diagnostics.asm:119`, `cs_redef_st = "E0117"`,
`ct_redef_st = "duplicate struct or field name"`) promises field duplicates, but only the
struct branch exists. Add the check inside the field-copy loop of `sm_collect_structs`
(`sema.asm:750-770`), where the struct entry is already partially filled (`+24` first
field, `+28` count incremented per field), so `sm_field_lookup` can be reused as-is:

```nasm
        mov     eax, [sm_nfield]
        cmp     eax, MAX_FIELDS
        jae     .fld_done
        cmp     dword [r13+28], 0        ; first field: nothing to compare against
        je      .fld_new
        mov     ecx, [sm_nstruct]        ; the struct being filled
        mov     rdx, [rbx+NA_B]          ; field name ptr
        mov     r8d, [rbx+NA_LEN]        ; field name len (32-bit -> zero-extended)
        call    sm_field_lookup
        test    rax, rax
        jnz     .fld_dup
.fld_new:
        mov     eax, [sm_nfield]
        mov     ecx, eax
        call    sm_field_at
        ...                              ; unchanged copy of name/type/offset
        mov     rbx, [rbx+NA_NEXT]
        jmp     .fld
.fld_dup:
        mov     [rbp-56], rbx
        lea     rcx, [rel t_dup_field]
        call    tail_str
        mov     rcx, [rbp-56]
        mov     edx, E_REDEF_STRUCT
        call    err_node
        mov     rbx, [rbp-56]
        mov     rbx, [rbx+NA_NEXT]       ; skip the duplicate, keep collecting
        jmp     .fld
.fld_done:
```

with a new tail string next to `t_dup_struct` (`sema.asm:106`):

```nasm
t_dup_field:    db "a field with this name already exists", 0
```

`[rbp-56]` is free in `sm_collect_structs` (frame is 96 bytes; `-8…-48` are used).

### Fix C — prerequisite for Fix B (`compiler/sema.asm`, `sm_field_lookup`)

```diff
         mov     [rbp-8], rbx
         mov     [rbp-16], r12
+        mov     [rbp-48], r13
         mov     [rbp-24], rdx
...
 .none:
         xor     eax, eax
 .out:
         mov     rbx, [rbp-8]
         mov     r12, [rbp-16]
+        mov     r13, [rbp-48]
         leave
         ret
```

Without this, Fix B corrupts the collector: after the nested `sm_field_lookup` returns,
`r13` points at a field entry, so `inc dword [r13+28]` increments the wrong record and the
struct's field count stays at 1 — every field after the first becomes unreachable. (That
was observed while validating Fix B: `p.b` → `E0112`, `p.a` fine. With Fix C, all fields
resolve.)

### Fix D — recommended: put the duplicate-struct error on the declaration

`parse_struct` builds the `N_STRUCT` node after consuming `}` (`parser.asm:933-946`), so
`ast_new` copies line/col/span from the token that *follows* the struct; the duplicate is
reported at `9:1` underlining `process` instead of at `5:8` underlining `Aa`. Set the
position from the name token, which `parse_struct` already keeps in `[rbp-32]`:

```nasm
.have_fields:
        mov     ecx, N_STRUCT
        call    ast_new
        mov     [rbp-56], rax
        mov     rcx, [rbp-32]
        mov     rdx, [rcx+TK_PTR]
        mov     [rax+NA_B], rdx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_LEN], edx
        mov     [rax+NA_A], rcx
        mov     edx, [rcx+TK_LINE]       ; <-- add: position the diagnostic on the name
        mov     [rax+NA_LINE], edx
        mov     edx, [rcx+TK_COL]
        mov     [rax+NA_COL], edx
        mov     edx, [rcx+TK_LEN]
        mov     [rax+NA_SPAN], edx
```

(The `N_FIELD` nodes are already correct: `ps_cur()` still points at the field name when
`ast_new` runs, so a duplicate field is reported at the field name — `4:9` below.)

### Fix E — next phase, but it is the reason struct values do not work

`compiler/parser.asm`, `parse_type_at`, `.named` (line 457):

```diff
 .named:
         mov     rcx, [rbp-8]
-        mov     rdx, [rcx+TK_PTR]
-        mov     ecx, [rcx+TK_LEN]
+        mov     edx, [rcx+TK_LEN]
+        mov     rcx, [rcx+TK_PTR]
         call    ps_name_id               ; ps_name_id(rcx = ptr, edx = len)
```

### Fix F — nit in the now-live `.dup` branch

Delete `mov rdi, [rbp-40]` (`sema.asm:782`). `[rbp-40]` is the duplicate's name length
there; the instruction exists only because `diag_*` clobbers `rdi`, and the value it
restores is not a pointer. If `rdi` ever needs preserving here, save it in the prologue
like `rbx`/`r12`/`r13`.

---

## 6. Validation performed (scratch copy, nothing in `compiler/` touched)

| scenario | with A | with A+B+C+D+E |
|---|---|---|
| `struct Aa` + `struct Aa`, then `main` | `E0117` at `9:1` (wrong place) exit 1 | `E0117` at `5:8` under `Aa` exit 1 |
| `struct A` + `struct A` (len 1) | `E0117` exit 1 | `E0117` at `5:8` exit 1 |
| `Point`, `Int2`, `Point` (3 structs) | `E0117` exit 1 | `E0117` at `9:8` exit 1 |
| `struct Vec { Int x; Int y; Int x; }` | not detected | `E0117` at `4:9` "a field with this name already exists" exit 1 |
| `Aa` + `Ab` (equal length, distinct) | `ok:` exit 0 | `ok:` exit 0 |
| `Point` + `Aa` (no collision) | `ok:` exit 0 | `ok:` exit 0 |
| struct with 2 fields, `p.a` and `p.b` used | `E0111`/`E0113` | `check` → `ok:`; `build` → `error: NASM failed` exit 3 (codegen gap) |
| `bash tests/run_tests.sh` | — | **27 passed, 0 failed** (24 existing + 3 new fixtures) |

---

## 7. Regression tests

Three fixtures under `tests/diagnostics/`; the runner (`tests/run_tests.sh`, `diag_one`)
requires `check` to exit **1**, the first line of `.expected_err` to appear in the output,
and then requires `build` to **fail without leaving `build/<name>.exe`**. The first line of
`.expected_err` is the whole assertion by default, so the fixtures below are stable without
Fix D; `.expected_err_full` (optional, exact first 4 lines) additionally pins the location
and therefore requires Fix D, and requires Fix B for the field tail string.

### 7.1 `tests/diagnostics/dup_struct_same_len.ast` (equal-length names)

```astra
struct Aa {
    Int x;
}

struct Aa {
    Int y;
}

process main() -> Void {
    io.println(1);
}
```

`dup_struct_same_len.expected_err`

```
error[E0117]: duplicate struct or field name
```

`dup_struct_same_len.expected_err_full` (optional)

```
error[E0117]: duplicate struct or field name
  --> tests/diagnostics/dup_struct_same_len.ast:5:8
   |
 5 | struct Aa {
```

`check` exit 1; `build` exit ≠ 0, no executable.

### 7.2 `tests/diagnostics/dup_struct_diff_len.ast` (different-length name, duplicate not first)

```astra
struct Point {
    Int x;
}

struct Int2 {
    Int z;
}

struct Point {
    Int y;
}

process main() -> Void {
    io.println(1);
}
```

`dup_struct_diff_len.expected_err`

```
error[E0117]: duplicate struct or field name
```

`dup_struct_diff_len.expected_err_full` (optional)

```
error[E0117]: duplicate struct or field name
  --> tests/diagnostics/dup_struct_diff_len.ast:9:8
   |
 9 | struct Point {
```

`check` exit 1; `build` exit ≠ 0, no executable.

### 7.3 `tests/diagnostics/dup_field_name.ast` (repeated field inside one struct)

```astra
struct Vec {
    Int x;
    Int y;
    Int x;
}

process main() -> Void {
    io.println(1);
}
```

`dup_field_name.expected_err`

```
error[E0117]: duplicate struct or field name
```

`dup_field_name.expected_err_full` (optional; needs Fix B and the `t_dup_field` tail)

```
error[E0117]: duplicate struct or field name
  --> tests/diagnostics/dup_field_name.ast:4:9
   |
 4 |     Int x;
```

`check` exit 1; `build` exit ≠ 0, no executable.

### 7.4 False-positive control (not placeable under `tests/diagnostics/`)

`tests/run`, `tests/runtime`, `tests/warnings` and `tests/diagnostics` are the only wired
sections; `tests/semantic/`, `tests/parser/` and `tests/codegen/` exist but are empty and
are not walked by `run_tests.sh`. A "distinct names must not be reported" fixture has to
either be manual or live in a new, wired check-only section. Until then, keep it manual:

```bash
printf 'struct Aa {\n    Int x;\n}\n\nstruct Ab {\n    Int y;\n}\n\nprocess main() -> Void {\n    io.println(1);\n}\n' > build/nodup.ast
./build/astra.exe check build/nodup.ast      # expected: ok: build/nodup.ast, exit 0
```

This is the case the qword length read used to make impossible to distinguish from a real
duplicate: same length, different text.

---

## 8. Out of scope / still open

* Struct **codegen** (locals of struct type, member load/store) does not produce valid
  NASM: `build` on any struct-using program exits 3. This is why no `tests/run` fixture for
  structs can be added yet, and why field offsets are not covered by a runtime test.
* `ps_names` keyed by token pointer rather than text (§4) — 64-entry table shared by every
  textual occurrence of a type name; overflow silently returns id 0.
* `sm_struct_at`/`sm_field_at` do no bounds check on the id; they are only ever called with
  ids below `sm_nstruct`/`sm_nfield` today, but `ps_names` overflow (above) would feed
  struct ids that break that invariant.