# Stage 3 Implementation Contracts — structs, arrays, heap, pointers

Status: **contract, not implementation.** Nothing in this document is implemented
end to end. Parts of it are already landing in the working tree (see §0.2); the
rest is specified here so four people can implement in parallel without guessing.

Read alongside `docs/LANGUAGE_SPEC.md`, `docs/COMPILER_ARCHITECTURE.md`,
`docs/MEMORY_MODEL.md`.

---

## 0. Baseline

### 0.1 What the compiler is today (committed state, `f501862`)

* AST node = 96 bytes; `NA_TTYPE` (dword at **+64**) holds a `TY_*` id.
* Primitives only: `TY_INT 1`, `TY_FLOAT 2`, `TY_BOOL 3`, `TY_STRING 4`,
  `TY_CHAR 5`, `TY_VOID 6`, `TY_ANY 7`, `TY_ERROR 8`.
* Every local is one 8-byte frame slot: `slot_off(slot) = (slot+1)*8`
  (`compiler/codegen.asm:311`), `MAXSLOT 400`, frame `FRAME 8192`,
  `ARGBASE 4096`, `TEMPBASE 4608`.
* Values live in `rax` (Int/Bool/Char/String/pointer-class) or `xmm0` (Float).
  A type is "Float or not Float" — that is the entire type dispatch in the
  backend (`store_to`, `cg_expr .ident`, `emit_fn .param`).
* `parse_type_at` (`compiler/parser.asm:357`) maps seven type keywords to
  `TY_*`; any identifier is rejected with `E0300`; `Name?Arg` is rejected.
* `TT_STRUCT` at declaration position is rejected with `E0300`
  (`parse_decl .unimpl_struct`); `N_MEMBER` parses but `check_expr .member`
  rejects anything that is not the `io` namespace.
* `runtime.asm` exports `astra_alloc`/`astra_free` (raw `HeapAlloc`/
  `HeapFree`, no header, no size bookkeeping). No language construct calls
  them.

### 0.2 What is already in the working tree (uncommitted, in flight)

Observed 2026-12-14 15:13–15:19 while writing this document; files were being
edited concurrently. Recorded so the reader can tell "already done" from "to
do". Re-check with `git diff` before starting.

| Already present | Where |
|---|---|
| `N_STRUCT 26`, `N_FIELD 27`, `N_INDEX 28`, `N_ADDR 29`, `N_DEREF 30`, `N_NEW 31`, `N_DELETE 32` | `astra.inc` |
| `TY_STRUCT 9`, `TY_ARRAY 10`, `TY_PTR 11`, `TY_NAMED 12`, `TY_MAX 256` | `astra.inc` |
| `NA_TLEN 88`, `NA_SIZE 112` (**not** 96 — the task brief is stale) | `astra.inc` |
| `FRAME_LOCAL_MAX 3904` | `astra.inc` |
| `E0111`–`E0117`, `E0201` | `astra.inc` |
| `compiler/type.asm` (32-byte type table, 256 entries) | new file, in `MODULES` |
| locals are byte offsets: `sm_slot_bytes`, `slot_off` = identity | `sema.asm:193`, `codegen.asm:311` |
| `Ptr[T]`, `T[N]` suffixes, `TY_NAMED` objects, `ps_name_id` (64-entry) | `parser.asm` |
| `parse_struct` → `N_STRUCT`/`N_FIELD` | `parser.asm:846` |
| `ty_named`, `ty_fixup_named`, `ty_recount_arrays`, `ty_total` | `type.asm:415..` |

**Missing and blocking (grep for callers — there are none):**

* `ty_init` is never called; the table is all zeros in `.bss`, so every
  `ty_size` returns 0 and `sm_slot_bytes` silently reserves 8 bytes for an
  array. Call it before the parser runs (§3.4).
* No struct table, no field table, no `ty_field_*` API. `N_STRUCT`/`N_FIELD`
  are built by the parser and then ignored by `sema`.
* `ty_fixup_named` / `ty_recount_arrays` are never called, so `TY_NAMED`
  entries never become `TY_STRUCT`.
* No sema handling of `N_MEMBER`/`N_INDEX`/`N_DEREF`/`N_ADDR`/`N_NEW`, no
  codegen at all, no runtime heap header, no `null`/`new`/`delete` keywords.

Consequence: the tree does not currently produce a *correct* program from a
struct declaration; it either errors or silently allocates 8 bytes. Treat
§0.2 as scaffolding, not as a working feature.

### 0.3 Facts verified on this host (not assumed)

Probes were assembled with the repo's `nasm.exe` and linked with the repo's
`link.exe` into the scratch directory (no repo files touched):

* `HeapAlloc` returns memory aligned to **16 bytes** on this x64 host.
  Probe: eight allocations of sizes 1,4,7,…,22; `OR` of `(ptr & 15)` was 0
  (process exit code 0).
* A **double free** through `HeapFree` does **not** return an error. It
  terminates the process with `0xC0000374` (`STATUS_HEAP_CORRUPTION`,
  observed exit code `-1073740940`). Therefore double-free detection must be
  ours; the OS will not report it and `astra_free` cannot be made safe by
  checking a return value.

---

## 1. Types today, and exactly which paths must change

### 1.1 Representation today

A type is one dword: `NA_TTYPE` at node **+64**, or `L_TYPE` at **+16** in a
`sema.asm` local entry, `G_TYPE` at **+16** in a global entry, `F_RET` at
**+24** / `F_PTYPES + 4*i` at **+32** in a function entry. There is no size,
no element type, no structure: `TY_FLOAT` vs "everything else" is the only
distinction the backend makes.

Sizes are implicit: everything is 8 bytes. `slot_off(slot) = (slot+1)*8`.

### 1.2 Type reads, by function (complete list)

| Function | File:line | Reads | Must change for composites |
|---|---|---|---|
| `parse_type_at` | parser.asm:357 | token → `TY_*` | **rewritten** (in flight) |
| `check_fn` (params) | sema.asm:590 | `[node+NA_TTYPE]` → `F_PTYPES`, `L_TYPE` | reject aggregate params |
| `check_vardecl` | sema.asm:896 | `NA_TTYPE`, `types_assignable` | aggregate type + size + zero-init |
| `check_expr .ident` | sema.asm:1086 | `L_TYPE`/`G_TYPE` → `NA_TTYPE` | ok as-is (ids compose) |
| `check_expr .member` | sema.asm:1123 | name only, rejects | **rewritten** to field lookup |
| `check_expr .binop` | sema.asm:1151 | `NA_TTYPE` of both operands | reject aggregates first |
| `check_expr .compare` | sema.asm:1237 | `TY_STRING` special case | aggregate compare → error |
| `check_expr .assign` | sema.asm:1319 | `types_assignable` | composite rules |
| `check_expr .call` | sema.asm:1382 | `F_PTYPES`, `F_RET` | reject aggregate args |
| `check_lvalue` | sema.asm:1554 | ident only | member/index/deref |
| `types_assignable` | sema.asm:978 | equality | `ty_eq` + null rule |
| `type_name` | sema.asm:104 | static strings | composite rendering |
| `store_to` | codegen.asm:320 | `NA_TTYPE == TY_FLOAT` | third path: aggregate copy |
| `cg_expr .ident` | codegen.asm:460 | `FL_GLOBAL`, `NA_SLOT`, `TY_FLOAT` | address for aggregates |
| `cg_expr .binop` | codegen.asm:517 | `TY_STRING`/`TY_FLOAT` of operands | unreachable for aggregates |
| `cg_stmt .vardecl` | codegen.asm:1534 | `NA_C`, `TY_FLOAT` | aggregate init/zero |
| `zero_var` | codegen.asm:1460 | `NA_SLOT` | size-aware zero |
| `emit_fn .param` | codegen.asm:1776 | `NA_SLOT`, `NA_TTYPE` | unchanged (aggregates rejected) |
| `emit_globals` | codegen.asm:1957 | `N_INTLIT` etc. → `dq` | `times N db 0` |
| `slot_off` | codegen.asm:311 | slot → offset | **already identity** |

---

## 2. Target type representation

### 2.1 Type table (`compiler/type.asm`, already written)

32-byte descriptors, `TY_MAX 256`, primitives registered at their own index so
**index == `TY_*`** and every existing `cmp dword [n+NA_TTYPE], TY_INT` keeps
working:

```
+0   kind    i32   TY_UNKNOWN..TY_ERROR, TY_STRUCT 9, TY_ARRAY 10, TY_PTR 11, TY_NAMED 12
+4   elem    i32   element type id (TY_ARRAY, TY_PTR)
+8   len     i32   element count (TY_ARRAY)
+12  size    i32   total bytes (0 for TY_VOID/TY_ANY/TY_ERROR/TY_NAMED)
+16  sid     i32   struct id (TY_STRUCT) or name id (TY_NAMED)
+20  pad     i32
+24  pad     i64
```

Rules:

* **Backward compatibility:** ids 0–8 are the old primitives, unchanged, so no
  existing comparison, `switch`, table or diagnostic needs touching. New ids
  are ≥ 9. `NA_TTYPE`, `L_TYPE`, `G_TYPE`, `F_RET`, `F_PTYPES` keep their
  width (dword) and meaning.
* **Invariant:** every type id a node can store equals its own table index
  (`ty_kind(id)` must read `ty_tab[id]`). This is why `TY_NULL` is inserted at
  **9** and the composites shift to 10–13 (§5.2) rather than being appended
  after `TY_NAMED`. Anything with a fixed id must be registered at that index
  and `TY_PRIM_COUNT` must count it.
* `TY_NAMED` is a **placeholder that is fixed up in place**:
  `ty_fixup_named(nameid, sid, size)` rewrites `kind := TY_STRUCT`,
  `+16 := sid`, `+12 := size`. Because the id does not change, every node that
  already stored that id becomes valid for free. This is why Stage 3 needs
  **no new AST field for a type name** — the name id lives in the type table.
* `ty_array` must be re-run (`ty_recount_arrays`) after fixups, since it
  computed `elem.size * len` while the element size was still 0.
* `ty_eq(a,b)` is *structural* (kind, elem, len, sid), not identity. Use it
  everywhere instead of `==` for composites; keep `==` semantics for ids < 9
  (identical anyway).

### 2.2 AST node fields

`NA_SIZE` is **112** in the live tree (`NA_TLEN 88` was added). Free offsets
below 112: **84–87** and **92–111**.

Contract: **Stage 3 adds no node fields.** The needed state fits:

| Node | Field use |
|---|---|
| `N_STRUCT` | `a` = name text ptr, `NA_LEN` = name len, `NA_TLEN` = name id (parser), `NA_TTYPE` = `TY_NAMED` id, `b` = field list |
| `N_FIELD` | same shape as `N_VARDECL` (`a` token, `b` name text, `NA_LEN`, `NA_TTYPE`), so `node_name` works unchanged |
| `N_MEMBER` | `a` = base expr, `b` = field-name token, `NA_C` = **field byte offset (sema)**, `NA_TTYPE` = field type |
| `N_INDEX` | `a` = base, `b` = index expr, `NA_TTYPE` = element type |
| `N_DEREF` / `N_ADDR` | `a` = operand, `NA_TTYPE` = result type |
| `N_NEW` | `a` = length expr (or 0 for one element), `NA_TTYPE` = `Ptr[T]`, `NA_C` = T |
| `NA_SLOT` | **byte offset from rbp** (established by the in-flight change), for every local including aggregates |

If a future field is genuinely needed, append at `NA_SIZE` (round up to 8),
never into the 84–87 / 92–95 gaps: those are reserved by an in-flight change
and will collide.

---

## 3. Structs

### 3.1 Declaration syntax

```
struct Point {
    Int x;
    Int y;
}
```

* `struct` is a declaration only at top level and inside another `struct`
  body. Inside a `process` body it is `E0117`-adjacent syntax: report `E0100`
  ("struct declarations are not allowed inside a function").
* Fields: `Type name;` — **no** initialiser, no `const`, no visibility
  modifiers.
* Optional trailing `;` after `}` is accepted and ignored.
* **Declare-before-use.** A type name resolves only after its `struct` has
  been parsed. No forward references, no self-reference, no mutual recursion.
  This is a deliberate limitation: it keeps layout computable in one pass.
* Anonymous structs, `{1, 2}` initialiser lists, methods, `override`,
  inheritance: **not supported**, reported with `E0300`.

### 3.2 Layout algorithm (mandatory, single implementation)

Owned by `type.asm`; both the parser (sizes at parse time) and `sema` call it.

```
align = 8                       ; alignof(everything) == 8, see below
off   = 0
for each field in declaration order:
    a  = 8                      ; scalars, pointers: 8
                                ; struct: 8 (all structs are 8-aligned)
                                ; array: 8 (element is 8-aligned)
    off = align_up(off, a)
    field.offset = off
    off = off + ty_size(field.type)
size = align_up(off, 8)
```

Because every primitive (including `Float`, a real `double`) and every pointer
is exactly 8 bytes, **there is never padding between fields**: a struct's size
is the sum of its field sizes, rounded up to 8. State this in the docs, and
assert it in the layout code (`offset == sum of previous sizes`) — if a future
type is not 8 bytes, the assert is where the design gets revisited.

Nested structs are inlined at their field offset (no indirection). Depth ≤ 8.

Limits (compile errors, not silent truncation):

| Limit | Value | Code |
|---|---|---|
| structs per program | 256 (`TY_MAX` − 13) | `E0203` |
| fields per struct | 64 | `E0203` |
| struct size | 4096 bytes | `E0203` |
| struct nesting depth | 8 | `E0203` |
| aggregate local bytes per function | 3904 (`FRAME_LOCAL_MAX`) | `E0201` (exists) |

### 3.3 Zero initialisation

A declaration without an initialiser zeroes the **whole** object:

```
    lea rdi, [rbp-<off>]
    xor eax, eax
    mov ecx, <size>
    rep stosb
```

`zero_var` (`codegen.asm:1460`) grows a size parameter for this; it must keep
the existing single-`qword` shape for scalars so the 22 passing tests keep
byte-identical output. Aggregate globals emit `align 8` + `times <size> db 0`
in `emit_globals`, and `cg_expr .id_global` uses `lea rax, [rel astra_g_x]`
instead of `mov rax, [rel …]` for aggregates.

### 3.4 Copy semantics

* `Point a = b;` and `a = b;` copy `size` bytes:
  `mov rsi, rax; lea rdi, [rbp-<off>]; mov ecx, <size>; rep movsb`.
  Safe because codegen holds no live value in `rsi`/`rdi`/`rcx` across a
  statement; `store_to` reloads its node from `[rbp-8]`.
* **Shallow.** A `String` field copies the descriptor pointer. That is sound
  today only because `String` values are immutable and live in `.rdata`; note
  it in `MEMORY_MODEL.md`.
* No destructors, no move semantics, no copy elision. Every copy is emitted
  literally, so cost is visible in the generated `.asm`.
* Passing/returning a struct by value: **not supported** (`E0202`). A struct
  argument, a struct return type and an array parameter are all rejected.
  This is what keeps the ABI in `rax`/`xmm0` unchanged; revisit only with the
  IR in stage 9.
* `==` / `!=` on structs or arrays: **not supported** (`E0119`). Field-wise
  comparison is written by hand. Ordering operators likewise.
* `io.print(struct)`: `E0119` (otherwise the backend's builtin dispatch falls
  through to `astra_print_int` and prints an address).

### 3.5 Member access

`p.x` is `N_MEMBER`; `sema` resolves the field by name against the struct id
(`ty_sid(ty)`) and stores the **byte offset in `NA_C`** and the field type in
`NA_TTYPE`. Bases allowed: `N_IDENT` (struct local/global), `N_MEMBER`
(nested), `N_INDEX` (array of structs), `N_DEREF` (`ptr.x`, i.e. Rust-style
auto-deref of one level — accept exactly one level, no implicit repeat).

`check_expr .member` currently rejects everything except the `io` namespace
(`sema.asm:1123`). That namespace test exists only to keep `io.println`
working and is duplicated in `.call` (`sema.asm:1449`), which resolves
`io.*` **without** calling `check_expr`. So `.member` can be replaced
outright: the `io` hack stays confined to `.call`.

---

## 4. Fixed-size arrays

### 4.1 Syntax and storage

```
Int[4] xs;              // 32 bytes inline in the frame
Int[2][3] grid;         // 6 Ints, leftmost bracket is outermost
Point[8] pts;           // element = struct, inline
Ptr[Int][4] tab;        // array of pointers
```

* Length is **part of the type**, written as a suffix on the type, so the
  existing `Type name = value;` grammar is untouched: `parse_type_at` consumes
  the suffixes, `parse_var_decl2` then reads the name exactly as today.
* Length must be a positive `TT_INTLIT` (`E0114` covers bad lengths already);
  the value is taken from `TK_VAL` and must fit in 31 bits.
* Storage: **inline**, contiguous, in the frame region allocated by
  `sm_slot_bytes(ty_size(type))`. No heap, no indirection, no decay to
  pointer. `xs` in an expression evaluates to its **address** (see §7.1).
* Heap arrays exist only via `new T[n]` (§6), which yields `Ptr[T]`.

### 4.2 Indexing

`a[i]` → `N_INDEX`. `sema`: base must be `TY_ARRAY` or `TY_PTR` (`E0113`),
index must be `TY_INT` (`E0114`); result type = element type; result is an
lvalue. Constant index (an `N_INTLIT`) is range-checked at compile time
(`E0118`).

Generated shape for an inline array (element size `E`, length `L`, base
address already in temp `[rbp-T]`):

```
    cmp rax, <L>            ; unsigned: a negative index is a huge unsigned
    jb  .Lok<id>
    mov rcx, rax
    mov edx, <L>
    call astra_bounds_fail  ; never returns
.Lok<id>:
    imul rax, <E>           ; shl for E = 1/2/4/8
    mov rcx, [rbp-<T>]      ; or lea rcx,[rbp-off] / lea rcx,[rel astra_g_x]
    add rax, rcx
    mov rax, [rax]          ; load by element type; aggregates keep the address
```

`astra_bounds_fail(rcx = index, rdx = length)` writes
`astra: index out of bounds` to stderr and exits 101 (same shape as
`astra_div_zero`, `runtime.asm:490`).

### 4.3 What is explicitly not supported

* Array literals (`Int[3] a = [1,2,3];`) — `E0300`. A `[` where an expression
  is expected reports `E0300` with the tail "array literals are not supported
  in this build", not the generic `E0100`.
* Array assignment (`a = b;`), array comparison, array return, array
  parameters, slice syntax, `for each` over arrays (that is stage 3+ work and
  stays `E0300`).
* Runtime-sized stack arrays (`Int[n] x;` with `n` a variable): `E0114`.

---

## 5. Pointers

### 5.1 Syntax

```
Ptr[Int] p = null;
Ptr[Point] q = new Point[8];
Int[4] xs;
Ptr[Int] first = &xs[0];
Int v = *p;
```

`Ptr[T]` is chosen over `T*` because `[` `]` are already the generic bracket
in this grammar and `Ptr[Int]` parses in `parse_type_at` with no new
precedence rule (this matches the parser work in flight; do not change it
unilaterally).

### 5.2 Representation

* `TY_PTR`, 8 bytes, value in `rax`, element type in `+4` of the descriptor.
* `null` is a new keyword (`TT_NULL 56`). Node kind: **33** (`N_NEW 31` /
  `N_DELETE 32` are already allocated; 33 is the next free kind).
* `null` needs a type that is assignable only to pointers, so add
  `%define TY_NULL 9` — and **renumber the composites** to `TY_STRUCT 10`,
  `TY_ARRAY 11`, `TY_PTR 12`, `TY_NAMED 13`, with `TY_PRIM_COUNT 10` in
  `type.asm`. The renumbering is required because every type a node can store
  must satisfy `id == ty_tab index` (that is the invariant that lets
  `NA_TTYPE` stay a bare dword); appending `TY_NULL` after the composites
  would give it an index that does not equal its id and `ty_kind(TY_NULL)`
  would read an empty descriptor. All in-flight code uses the symbols, not
  literals, so this is one central edit in `astra.inc` + `type.asm`.
* `&x` → `N_ADDR`; `*p` → `N_DEREF`.

### 5.3 Compatibility rules (`types_assignable`)

Extend, keeping the existing cases first (equal, `TY_ERROR` absorbing,
`Int → Float`):

1. `kind(target) == TY_PTR && kind(source) == TY_NULL` → compatible.
2. Both `TY_PTR` → `ty_eq(elem(target), elem(source))`. **No** covariance, no
   `Ptr[Int] → Ptr[Void]`, no implicit conversion to/from `Int`.
3. Both `TY_ARRAY` or both `TY_STRUCT` → `ty_eq`.
4. `TY_NULL` is assignable **only** to `TY_PTR`; anywhere else `E0122`.
5. Arrays do **not** decay to pointers; `Ptr[Int] p = xs;` is `E0115`
   (`E0101` is wrong here: say "an array does not convert to a pointer; take
   `&xs[0]` instead").

### 5.4 Operations

| Operation | Allowed | Notes |
|---|---|---|
| `&lvalue` | yes | lvalue = local, global, field of an lvalue, array element (`&xs[i]`), `*p` |
| `*p` as rvalue | yes | loads element; aggregates yield address |
| `*p` as lvalue | yes | `*p = v;` |
| `p == q`, `p != q`, `p == null` | yes | Int-class `cmp` |
| `p < q`, pointer ordering | **no** | `E0123` |
| `p + 1`, `p - q`, `p++`, `p += n` | **no** | `E0123` |
| `p[i]` | yes, heap only | runtime-checked, §6.5 |
| `Ptr[Ptr[T]]`, `&p` for a pointer variable | yes | double indirection is a legal *type*; `**p` loads `p` then derefs once, so nesting is explicit |
| casts, `reinterpret`, `Ptr[Int] → Int` | **no** | no cast syntax exists; `E0115`/`E0122` |

**Why no pointer arithmetic:** every pointer access in this build is either
null-checked (`*p`) or bounds-checked (`p[i]`). Arithmetic is the one
operation that would let a program manufacture an address the checks cannot
justify, and there is no `unsafe` block (stage 5 generalises `unsafe`). If it
is ever added, it must be inside an explicit `unsafe` context and documented
as removing both checks.

Deref always guards null:

```
    test rax, rax
    jnz  .Ld<id>
    call astra_null_deref      ; never returns
.Ld<id>:
```

---

## 6. Heap

### 6.1 Surface

```
Ptr[Int] p = new Int[8];   // 8 zeroed Ints; bound = 8
Ptr[Int] one = new Int;    // 1 zeroed Int; bound = 1
delete p;
```

* `new` → `N_NEW`, `delete` → `N_DELETE`, both new keywords
  (`TT_NEW 54`, `TT_DELETE 55`, `TT_NULL 56`; 54–59 are free, `KW_COUNT`
  43 → 46 in `lexer.asm`, and both `kwtab` loops use `KW_COUNT`, so one
  constant covers both).
* `new` takes exactly `BaseType [ count ]` or `BaseType`. `BaseType` is a
  primitive, `Ptr[…]` or a struct name — **not** an array type. `new Int[2][3]`
  is `E0121`. Multi-dimensional heap arrays are out of scope (`E0300`).
* `delete p;` is a statement only. `delete null;` is a no-op (the runtime
  accepts a null pointer). No `delete[]`.
* Freeing is not required: leaking is a documented, untracked cost.

### 6.2 Block layout

32-byte header, payload immediately after it:

```
payload-32  +0   magic   dq 0x504C4841_52545341   ; "ASTRAHLP"
payload-24  +8   bytes   dq payload size in bytes
payload-16  +16  count   dq element count
payload-8   +24  esize   dq element size in bytes
payload     +32  ...     (zeroed)
```

`bytes` and `count`/`esize` are redundant on purpose: `bytes` is the single
source of truth for `HeapFree`, `count`/`esize` drive bounds checks without a
multiplication the caller could get wrong. On free the magic is overwritten
with `0x44454552_46524545` ("FREEFREE") before `HeapFree`, so a second free is
detectable.

Payload alignment: `HeapAlloc` returns 16-byte-aligned blocks on this host
(verified, §0.3) and the header is 32 bytes, so the payload is 16-byte
aligned. Do not shrink the header to a non-multiple of 16 without re-probing.

### 6.3 New runtime entry points (additive; do not change existing ABIs)

```
astra_halloc(rcx = bytes, rdx = count, r8 = esize) -> rax = payload
astra_hfree(rcx = payload)                        -> eax = 1 freed / 0 was null   (panics on bad magic)
astra_heap_check(rcx = payload, rdx = index)      -> rax = element address        (panics if out of range)
astra_bounds_fail(rcx = index, rdx = length)      -> never returns, exit 101
astra_null_deref()                                -> never returns, exit 101
astra_alloc_fail(rcx = bytes)                     -> never returns, exit 101
```

`astra_alloc`/`astra_free` keep their current signatures and semantics (raw
`HeapAlloc`, no header); the language surface does **not** use them. `halloc`
is implemented as: `HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, bytes+32)`,
check null → `astra_alloc_fail`, write header, `lea rax,[block+32]`.

### 6.4 Failure behaviour

* `new` either succeeds or terminates the process with
  `astra: out of memory` on stderr and exit code 101. It never returns null.
  Rationale: there is no `Result` type in this build, and a silently-null
  heap pointer would turn every allocation site into an unchecked null deref.
* Size overflow (`count * esize` wrapping 64 bits) is caught in codegen at run
  time: `imul` with `jo astra_alloc_fail`. Constant sizes are checked in
  `sema` (`E0121`) and never reach the runtime.
* Because `new` is fail-stop, a `Ptr[T]` is only null if the program wrote
  `null`. That keeps `*p`'s null check cheap and meaningful.

### 6.5 Bounds checks on heap pointers

`p[i]` calls `astra_heap_check`, which validates the header magic and
`i < count`, then returns `payload + i*esize`:

```
    mov rcx, [rbp-<T>]      ; payload
    mov rdx, rax            ; index
    call astra_heap_check   ; rax = element address; panics otherwise
    mov rax, [rax]          ; load by element type
```

Fail-closed on a non-heap pointer: indexing a `&x`-derived `Ptr[Int]` panics
with `astra: index on a non-heap pointer` (the magic check fails). This is a
deliberate wart: provenance is not tracked, so the choice is "cheap check that
sometimes refuses a legal-looking program" vs "silent out-of-bounds". Chosen:
refuse. Single objects are reached with `*p`, not `p[0]`.

### 6.6 Explicitly NOT protected

* **Use-after-free**: after `delete`, the payload is untouched and the block
  may be handed back by a later `new`. Reading through a stale pointer is
  undefined and undetected. Document it in `MEMORY_MODEL.md` in exactly those
  words.
* Out-of-bounds through a `*p` deref (only `p[i]` is checked).
* Freeing a stack address: detected by magic (`astra: invalid free`), not by
  range checking.
* Double free is detected **only** if the block is freed via `delete`; a
  second `HeapFree` deeper in the runtime kills the process with
  `0xC0000374` (§0.3), which is why the magic check must happen first.
* Leaks, fragmentation, `realloc`, alignment > 16, arenas, GC: none.

---

## 7. Value/address convention in codegen

### 7.1 The one new convention

`cg_expr` returns:

| Type class | Where |
|---|---|
| Int, Bool, Char, String, Ptr, Null | `rax` (value) |
| Float | `xmm0` |
| **Struct, Array** | `rax` = **address of the object** |

That is the whole ABI extension. Add one helper and route everything through
it:

```
cg_lvalue_addr(rcx = node) -> rax = address
    N_IDENT  : local  -> lea rax,[rbp-<NA_SLOT>]
               global -> lea rax,[rel astra_g_<name>]
    N_MEMBER : cg_lvalue_addr(base) + NA_C
    N_INDEX  : base address + checked index*E
    N_DEREF  : value of operand (already an address)
```

`&x` is `cg_lvalue_addr`; `store_to` for aggregates is
`cg_lvalue_addr(dest)` into `rdi` + `rep movsb` from `rax`; `cg_expr .ident`
for an aggregate is `cg_lvalue_addr`. Without this helper the member/index
address computation gets written four times and will disagree.

### 7.2 Frame budget

Unchanged: `FRAME 8192`, locals `rbp-8 … rbp-3904` (`FRAME_LOCAL_MAX`), args
`rbp-4096…`, temps from `rbp-4608` downward. Sema enforces the 3904 cap with
`E0201`; note that `check_fn` does **not** currently apply that check to
parameters — add it.

Temps grow downward with no cap (`cg_temp`), so more than 448 nested
temporaries already corrupt the frame today. That is pre-existing; Stage 3
must not make it worse — add a compile-time guard in `temp_off`'s callers
(`cg_temp >= 448` → internal error) so aggregate locals (which live *above*
the temp region, in the locals region) can never be reached by overflow.

---

## 8. Diagnostics

`E0111`–`E0117` and `E0201` are already taken by the in-flight work. New
codes, next free numbers:

| Code | `%define` | Title (`codetab`) | Fires when |
|---|---|---|---|
| `E0118` | `E_BOUNDS 118` | index out of bounds | constant index ≥ array length / `< 0` (sema, `N_INTLIT` index) |
| `E0119` | `E_AGGOP 119` | operation not defined for aggregates | `==`, `!=`, `<`, arithmetic, `io.print`, `++` on a struct/array |
| `E0120` | `E_ADDR 120` | cannot take the address of this expression | `&` applied to a literal, a call, or an arithmetic result |
| `E0121` | `E_ALLOC 121` | invalid allocation | `new` without a positive count, `new Int[2][3]`, count that overflows 31 bits |
| `E0122` | `E_NULL 122` | null used where a non-pointer is required | `null` assigned/passed/returned where the target is not `Ptr[…]` |
| `E0123` | `E_PTRARITH 123` | pointer arithmetic is not supported | `+ - ++ -- +=` … on a `Ptr[…]`, and ordering comparisons |
| `E0202` | `E_AGGVAL 202` | unsupported: aggregate by value | struct/array parameter, struct/array return type |
| `E0203` | `E_AGGBIG 203` | unsupported: aggregate exceeds limits | > 64 fields, > 256 structs, size > 4096, nesting > 8 |

Tail texts (mandatory, they are what the tests grep):

* `E0118` → `"the index must be less than the array length"`
* `E0119` → name the operation: `"'==' is not defined for Point"` (rendered via `ty_describe`)
* `E0120` → `"only variables, fields and array elements have an address"`
* `E0121` → `"the count must be a positive Int; multi-dimensional new is not supported"`
* `E0122` → `"null is only assignable to Ptr[T] types"`
* `E0123` → `"use *p or p[i] instead; there is no unsafe block in this build"`
* `E0202` → `"pass Ptr[Point] instead"`
* `E0203` → `"the limit is 64 fields / 4096 bytes"`

Registration checklist for **every** new code (three places, all trivial to
miss):

1. `%define` in `compiler/astra.inc` (error-code block).
2. A 24-byte entry in `codetab` + `%define CODE_COUNT` bump in
   `compiler/diagnostics.asm` (`entry: code i32, sev i32, code_str ptr,
   title ptr`; `CODE_COUNT` is currently 17).
3. The dword list `codes: dd 1,2,3,100,…,300,901,0` in `compiler/main.asm:112`
   — `astra explain` scans it; a code missing here is "no such diagnostic
   code" even though the compiler emits it.
4. `docs/LANGUAGE_SPEC.md` §9 table.

### 8.1 `type_name` must render composites

`type_name(eax) -> rax/rdx` returns `.rdata` strings today. Composite names
(`Point`, `Int[3]`, `Ptr[Point]`) must be built. Contract:

* New `ty_describe(ecx = type, rdx = buf, r8d = cap) -> eax = length` in
  `type.asm`, recursive, NUL-free output.
* `type_name` keeps its signature and returns a pointer into a **single
  shared 256-byte buffer** (`tn_buf`) for composites; primitives keep
  returning static strings. Callers `tail_type` (`sema.asm:340`) consume the
  result immediately, so this is safe today, but the buffer is clobbered by
  the next `type_name` call — document that and never cache the pointer.

---

## 9. Files, functions, and what makes parallel editing unsafe

| File | Functions | Kind | Notes |
|---|---|---|---|
| `compiler/astra.inc` | tokens `TT_NEW 54`/`TT_DELETE 55`/`TT_NULL 56`, `N_NULLLIT 33`, `TY_NULL 13`, `E_*` (8), `FL_*` if needed, externs | **additive** | **hot file, every agent** |
| `compiler/type.asm` | `ty_prims` (+`TY_NULL`), `ty_align`, `ty_describe`, `ty_name_id`, struct table + `ty_struct_new`/`ty_field_add`/`ty_field_find`/`ty_struct_finish`, `ty_size` for `TY_NULL` | additive (new file) | single owner; every other module calls in |
| `compiler/lexer.asm` | `kwtab` + 3 keyword strings + `KW_COUNT 43→46` | additive | |
| `compiler/parser.asm` | `parse_type_at` (done), `parse_struct` (done), `parse_stmt` (`TT_IDENT` lookahead needs a new `ps_peek(n)`; `TT_DELETE`; struct-in-block rejection), `parse_var_decl2`, `parse_postfix` (`[`), `parse_unary` (`&`, `*`, `new`, `null`), `parse_expr` assign-target set, `parse_primary` (`[` → `E0300`) | **invasive** | one owner |
| `compiler/sema.asm` | `sema_run` (pass 0: register structs, `ty_fixup_named`, `ty_recount_arrays`, `ty_init`), `check_fn` (reject agg params, frame check), `check_vardecl`, `check_expr` (`.member` rewrite, `N_INDEX/N_DEREF/N_ADDR/N_NEW/N_NULLLIT`, agg guards before `.binop`/`.compare`), `check_lvalue`, `types_assignable`, `type_name` | **invasive** | one owner |
| `compiler/codegen.asm` | `cg_lvalue_addr` (new), `store_to`, `zero_var`, `cg_expr` (`.ident`, `N_MEMBER/N_INDEX/N_DEREF/N_ADDR/N_NEW/N_NULLLIT`), `cg_stmt` (`.vardecl`, `N_DELETE`), `emit_globals`, `hdr2` externs | **invasive** | one owner |
| `compiler/diagnostics.asm` | 8 × 24-byte `codetab` entries, 8 × `cs_*` + `ct_*` strings, `CODE_COUNT` | **append-only, but a single contiguous array** | conflict magnet |
| `compiler/main.asm` | `codes:` dword list; `analyze` must call `ty_init` before `parse_program` | additive | |
| `runtime/runtime.asm` | `astra_halloc`, `astra_hfree`, `astra_heap_check`, `astra_bounds_fail`, `astra_null_deref`, `astra_alloc_fail` + `global` lines | additive | one owner, ABI-critical |
| `tools/build_compiler.sh` | `MODULES` (done) | additive | shared |
| `docs/*` | `LANGUAGE_SPEC.md`, `MEMORY_MODEL.md`, `STANDARD_LIBRARY.md`, `ROADMAP.md` | additive | |
| `tests/…` | new `.ast` + `.expected`/`.exit`/`.expected_err` | additive | no script change needed |

**Unsafe to edit in parallel (three or more agents writing the same lines):**

1. `compiler/astra.inc` — every agent's first edit. Land *all* Stage 3
   constants in one commit before anyone starts.
2. `compiler/diagnostics.asm` `codetab` — one contiguous array plus a
   `CODE_COUNT` literal; two append-only patches conflict 100% of the time.
   Assign code numbers up front (§8) and land the table once.
3. `compiler/main.asm` `codes:` — same problem, one line.
4. `compiler/parser.asm` / `sema.asm` / `codegen.asm` — each is one owner;
   the pipeline is strictly parser → sema → codegen, so split by file, never
   by feature.
5. `runtime/runtime.asm` — one owner; the header format is the contract.

**The concrete hazard right now:** this analysis was written while three
files were being edited (timestamps 15:13–15:19, `git status` shows
`astra.inc`, `parser.asm`, `sema.asm`, `codegen.asm` all dirty). Anyone
starting work must `git diff` first; §0.2 is already stale by design.

---

## 10. Dependencies, ordering, risk

### 10.1 Required order

```
1  ty_init wired + TY_NULL + ty_align/ty_describe        (unblocks everything)
2  struct table + fields + layout + ty_fixup_named/ty_recount_arrays
3  parse_struct → sema pass 0 registration                (structs usable as types)
4  locals as byte offsets + E0201                         (mostly landed)
5  N_MEMBER (sema + cg_lvalue_addr) + struct copy/zero    (structs usable as values)
6  inline arrays: T[N], N_INDEX, bounds check             (needs 4 + 5)
7  pointers: Ptr[T], null, &, *                           (needs 6 for &xs[i])
8  heap: astra_halloc/hfree + new/delete                  (needs 7)
9  p[i] via astra_heap_check                               (needs 6 + 8)
```

Steps 1–4 must land before 5; nothing else can start before 1.

### 10.2 Riskiest parts, in order

1. **`rax`-as-address for aggregates.** The backend's type dispatch is
   "float or not". Every site that reads `NA_TTYPE` and branches on
   `TY_FLOAT` must now ask "is it an aggregate" first (`ty_is_agg`). Missing
   one produces silently wrong code, not a compile error — the compiler will
   copy 8 bytes of a 24-byte struct and still pass simple tests. Mitigation:
   make `store_to` and `cg_expr .ident` the only two places that decide, and
   route everything through them.
2. **The type table is invisible when it is not initialised.** `ty_size`
   returns 0, `sm_slot_bytes` clamps to 8 (that `cmp eax,8 / jae` floor at
   `sema.asm:199` is what hides the bug), so arrays get 8 bytes and *the
   generated program runs and prints garbage instead of failing*. The
   `ty_init` call in `main.asm:analyze` is load-bearing; add a
   `ty_total()==0 → internal error` assert after `ty_init` and one test whose
   array size is not 8.
3. **`NA_SIZE` drift.** The brief said 96, the tree says 112, and `NA_TLEN`
   at 88 has no documented reader. Any agent that hard-codes 96 (or writes at
   84/92) corrupts nodes silently. Re-read `astra.inc` before editing.
4. **`ty_fixup_named` mutating live ids + `ty_recount_arrays` ordering.** An
   array of a not-yet-fixed-up struct gets size 0 and stays wrong until the
   recount runs. If the recount is skipped, `Int[3]` of a struct reserves 0
   bytes and every later local overlaps it. Correct code shape: fixup **all**
   structs, then recount, then *nothing* may add new array types (parse is
   over by then, so this holds).
5. **Bounds-check arithmetic.** `cmp rax, L / jb` must be unsigned and the
   index must not be sign-extended into a different width. `imul rax, E`
   must be 64-bit.
6. **Header/magic and the 16-byte alignment claim.** Verified for
   `HeapAlloc` on this host only (§0.3). If the runtime ever moves to
   `RtlAllocateHeap`, `VirtualAlloc` or a bump allocator, re-probe before
   relying on it.
7. **`rep movsb` clobbers `rcx/rsi/rdi`.** Safe today (no live value in those
   registers across a statement) but there is no mechanism enforcing it; add a
   comment at the helper, because one future change that keeps a value in
   `rsi` breaks every struct copy in a way that only shows up as corrupt data.
8. **Frame cap.** 3904 bytes of locals is small: two `Int[100]` arrays use
   most of it. Expect `E0201` in real programs; that is the intended failure
   mode, not a bug, and it must be diagnosed rather than silently overlapping
   the argument area.
9. **`io.print(x)` fallthrough.** `cg_expr .builtin` defaults to
   `astra_print_int` for any type it does not recognise
   (`codegen.asm:1093`). If sema does not reject aggregates at the builtin
   call site, a struct prints as a pointer and the test "passes".

### 10.3 Cannot be determined from the sources

* Whether `HeapAlloc` alignment holds on other Windows versions/targets — only
  probed on this host.
* The intended reader of `NA_TLEN` (+88): defined, no user found. Confirm with
  whoever added it before reusing it; if it is dead, the contract's use for
  the struct name id is fine, otherwise pick offset 84.
* Whether `TY_NAMED` was intended to survive into codegen (it cannot: an
  unresolved placeholder has size 0). Assume it never escapes sema, and make
  `sema_run` report `E0111` for any `TY_NAMED` node type still present after
  pass 0.
* The parser's `ps_names`/`ps_nnames` (64 entries, `parser.asm:67`) is private
  to `parser.asm`. Nothing in the current sources lets `sema` map text → name
  id, so the field table must store **text pointer + length** and compare with
  `mem_eq` (§3.5), or `ty_name_id` must move into `type.asm`. Do not assume
  name ids are reachable from `sema` today.

---

## 11. Test matrix (files to add; no changes to `tests/run_tests.sh`)

| Directory | File | Expectation |
|---|---|---|
| `tests/run` | `struct_basic.ast` | field write/read, zero-init, `io.println` per field |
| `tests/run` | `struct_copy.ast` | value semantics: mutate the copy, original unchanged |
| `tests/run` | `struct_nested.ast` | `a.inner.x`, layout offsets |
| `tests/run` | `array_basic.ast` | `Int[4]`, fill, sum |
| `tests/run` | `array_of_struct.ast` | `Point[3]`, `pts[i].x` |
| `tests/run` | `pointer_basic.ast` | `&x`, `*p = v`, read back |
| `tests/run` | `heap_alloc.ast` | `new Int[4]`, fill, print, `delete` |
| `tests/runtime` | `array_bounds.ast` + `.exit` | exit **101**, stderr `astra: index out of bounds` |
| `tests/runtime` | `null_deref.ast` + `.exit` | exit **101**, stderr `astra: null pointer dereference` |
| `tests/runtime` | `double_free.ast` + `.exit` | exit **101**, stderr `astra: invalid free` (not `0xC0000374`) |
| `tests/diagnostics` | `struct_unknown_type.ast` | `error[E0111]` |
| `tests/diagnostics` | `struct_unknown_field.ast` | `error[E0112]` |
| `tests/diagnostics` | `array_const_oob.ast` | `error[E0118]` |
| `tests/diagnostics` | `ptr_arith.ast` | `error[E0123]` |
| `tests/diagnostics` | `struct_param.ast` | `error[E0202]` |

The 22 existing tests must keep passing **byte-identically**; `slot_off`
becoming the identity changes nothing for scalars because sema now reserves 8
bytes per scalar, giving the same `rbp-8`, `rbp-16`, … sequence. Verify by
diffing `build/*.asm` before and after.
