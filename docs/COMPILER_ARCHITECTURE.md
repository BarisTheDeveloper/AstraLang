# Compiler Architecture

The compiler is written **entirely in NASM x86-64 assembly** and links against
`kernel32` only. It is a normal AOT compiler: it reads `.ast` source, checks
it, emits NASM source, then drives `nasm.exe` and MSVC `link.exe`.

```
 source.ast
     |
     v
 [ lexer.asm ]  -----> flat token array (arena)
     |
     v
 [ parser.asm ] -----> AST nodes (arena)
     |
     v
 [ sema.asm ]   -----> type-checked, annotated AST + symbol tables
     |
     v
 [ codegen.asm ] ----> NASM text (x86-64, Windows ABI)
     |
     v
  nasm.exe  --->  .obj  --->  link.exe + runtime.obj  --->  .exe
```

There is **no IR and no optimizer yet**. The backend consumes the annotated
AST directly. That is a deliberate ordering choice (see `ROADMAP.md`), not an
oversight: the IR is scheduled with the optimizer pass in stage 9.

## Modules

| File | Responsibility |
|------|----------------|
| `compiler/astra.inc` | token ids, node kinds, field offsets, error codes, shared externs |
| `compiler/mem.asm` | bump arena over `VirtualAlloc`, growable text buffers, Win32 file/process layer, `mem_eq` |
| `compiler/lexer.asm` | source → tokens; keyword table; numeric/string/char literals; operators |
| `compiler/parser.asm` | recursive-descent parser; precedence climbing (10 levels) for expressions; error recovery |
| `compiler/sema.asm` | function/global tables, scoped locals, slot assignment, type checking, AST annotation |
| `compiler/codegen.asm` | AST → NASM text; frame layout; ABI; string/global sections |
| `compiler/diagnostics.asm` | Rust-style error rendering with source excerpt and carets |
| `compiler/main.asm` | CLI, toolchain config, build/run/check/clean/explain/tokens |

Each module owns its own globals (prefixed `lx_`, `ps_`, `sm_`, `cg_`, `dg_`)
and exposes them through `astra.inc`.

## Data structures

### Tokens (56 bytes)

```
+0  type (i32)      +8  line (i32)     +16 text ptr (qword)
+4  (pad/op)        +12 length (i32)   +24 value (qword)
+32 float bits      +40 source length  +48 source ptr
```

`TK_PTR/TK_LEN` describe the *payload* (decoded string bytes, identifier text),
while `TK_SPTR/TK_SLEN` describe the *source span* used for diagnostics. This
separation is what lets a string literal print correctly while its error caret
still covers the quoted source text.

### AST nodes (112 bytes)

```
+0  kind (i32)      +4  operator (i32)
+8  a   +16 b   +24 c   +32 d   +40 e     (child pointers / values)
+48 next sibling
+56 line (i32)      +60 column (i32)
+64 type (i32)      +68 flags (i32)
+72 slot (i32)      +76 name length (i32)
+80 source span (i32)
+88 type name length
+96 variable id (i32)        +100 frame bytes (functions)
```

`NA_SPAN` records the width of the token (or expression) that produced the
node, so diagnostics can underline exactly the offending text. Compound
expressions get the span of their textual extent (`3 + 4`, not just `4`).

Field meaning is per kind. Two conventions matter:

* **Names.** `N_IDENT` and `N_VARDECL` keep the *token pointer* in `a` (for
  span/line data) and the *name text pointer* in `b`, with the length in
  `+76`. `N_FN` keeps name text in `a` and length in `+76`, because its other
  fields are used by the signature. `node_name` in `sema.asm` resolves both.
* **Functions.** `a`=name text, `b`=parameter list, `c`=body, `d`=return type.
* **Calls.** `a`=callee, `b`=argument list, `e`=resolved function entry;
  `operator` holds a builtin id (1 print, 2 println, 3 eprint, 4 eprintln).

Nodes are allocated from the arena and linked through `next`; there is no
freeing, which is fine for a batch compiler.

## Frontend notes

* The lexer uses one rule everywhere: scan to the end of the token, advance
  `pos`/`col`, then emit. `lx_emit` derives the span from the recorded start
  offset, so line/column can never drift from the text.
* Expression parsing is table-driven precedence climbing: `leveltab` holds ten
  null-terminated token lists, `parse_bin(level)` recurses upward.
* Error recovery is line-oriented: on failure the parser reports, then skips to
  the next `;` or `}`, and gives up entirely after 20 syntax errors, saying so.
* `check` runs code generation and discards the output, so it reports every
  limit `build` would.
* `sema` assigns every local a frame slot (`slot` field) so the backend never
  performs a name lookup.

## Backend notes

Each generated function has a **frame sized for that function** (see
`docs/FUNCTION_ABI.md` and `docs/ABI_HARDENING.md` for the exact layout):

```
[rbp-8]                  saved r10 (aggregate result address)
[rbp-16 .. rbp-L]        locals, call blocks and snapshots (L = 16-aligned)
[rbp-(L+8) .. ]         expression temporaries (nested by depth)
```

The frame size is computed by sema and emitted as `astra_frame_<id> equ N`;
the prologue calls `astra_chkstk` to probe the pages before `sub rsp`, which
keeps `rsp` 16-byte aligned at every call. Locals are limited to 32 MiB.

Temporary slots are allocated by incrementing a depth counter before
evaluating a binary operator's operands and decrementing afterwards, so nested
expressions cannot clobber each other. A temporary is claimed only after the
left operand has been evaluated, so a left-deep chain needs O(1) of them. Argument slots live in their own region
for the same reason, and each nesting level of a call gets its own 32-byte
band (`cg_argdepth`), so an argument expression that calls a function cannot
overwrite the arguments already staged for the enclosing call — this is what
makes `f(g(1), g(2))` correct rather than `f(2, g(2))`.

Value locations:

| Type | Where |
|------|-------|
| Int, Bool, Char, String | `rax` |
| Float | `xmm0` |

Integer division never emits a bare `idiv`. The backend emits a three-way
guard — zero divisor jumps to `astra_div_zero`, a divisor of `-1` becomes a
negation, anything else runs `cqo`/`idiv` — so no input can reach a hardware
trap. Output routing is a runtime global (`rt_target`), which is how
`io.eprint*` reaches stderr without duplicating the formatters.

## Invoking the toolchain

`astra.exe` reads `toolchain.conf` (generated by `tools/setup_toolchain.py`)
from its own directory, or from the parent directory if that fails:

```
nasm=<absolute path to nasm.exe>
link=<absolute path to link.exe>
libs=<um/x64>;<ucrt/x64>;<msvc/lib/x64>
runtime=runtime\runtime.obj
```

Commands are executed with `CreateProcessA` through `cmd.exe /c`. The compiler
quotes the paths it passes, so names with spaces work; a command over 8190
bytes is refused. Exit codes are checked after each step; a failing
`nasm` or `link` stops the build with exit code 3 and the tool's own output
already on screen.

`build` and `clean` hold `build\.astra-lock` while they work, so two processes
in one directory take turns (waiting at most 60 s).

Artifacts are written to `build/` and recorded in
`build/.astra-artifacts.txt`, which is what `astra clean` consumes. User files
are never touched by `clean`.

## Typed IR (not integrated)

Stage 4.0 added a typed intermediate representation beside the pipeline:
`compiler/ir.inc`, `ir.asm` (fixed tables, append-only builder) and
`irverify.asm` (validator). **`astra.exe` does not link or use them**; programs
are still compiled from the AST. Only the IR test uses them
(`tools/build_ir_test.sh`). Design: `IR_DESIGN_STAGE4.md`, storage and limits:
`IR_STORAGE_DESIGN.md`, status: `STAGE4_PROGRESS.md`.

## What the compiler does not do yet

* No use of the IR, no data-flow analysis, no optimization: every expression is emitted
  literally.
* No dead-code elimination, constant folding, or register allocation beyond
  "value in rax/xmm0".
* No incremental compilation; every build re-lexes and re-parses everything.
* Diagnostics are not sorted; syntax errors are capped (20) and lexer errors
  (100).
