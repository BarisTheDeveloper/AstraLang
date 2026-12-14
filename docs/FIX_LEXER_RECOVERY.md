# Fix: lexer/parser error recovery on malformed input

Diagnosis of the `check` crash/hang on unterminated literals at commit `262f28a`
(branch `stage3-wip`). Read-only investigation; the only change this document
calls for is in `compiler/lexer.asm` (plus optional parser hardening).

## 1. Reproduction

All four shapes were reproduced against the unmodified `build/astra.exe`.
Exit codes are what MSYS bash reports; the raw Windows status is given where it
differs.

| # | Input shape | `.ast` content | Output | Exit |
|---|-------------|----------------|--------|------|
| 1 | unterminated string | `process main() -> Void {` / `    io.println("abc);` / `}` | `error[E0002]: unterminated literal` (caret), then **nothing** — no summary line | `127` (raw `0xC00000FD`, stack overflow), immediately |
| 2 | unterminated char | `process main() -> Void {` / `    x := 'a` / `}` | `E0002`, then `E0100 expected ';'` / `E0100 expected an expression` repeated forever, then a silent spin | `124` (timeout 5s) |
| 3 | unterminated block comment | `process main() -> Void {` / `    /* x` / `}` | `E0003`, one `E0100 expected '}'`, then `error: could not compile ... due to 2 previous errors` | `1` |
| 4 | file ends inside an identifier / number, **no trailing newline** | `process main() -> Void {` / `    abc` (EOF) | two `E0100` (`expected ';'`, `expected '}'`) + summary | `1` |

Reproduce 1 and 2 exactly:

```sh
mkdir -p build/probe
printf 'process main() -> Void {\n    io.println("abc);\n}\n' > build/probe/unterm_str.ast
printf "process main() -> Void {\n    x := 'a\n}\n"           > build/probe/unterm_char.ast
timeout 5 ./build/astra.exe check build/probe/unterm_str.ast ; echo "[exit=$?]"   # 127, no summary
timeout 5 ./build/astra.exe check build/probe/unterm_char.ast; echo "[exit=$?]"   # 124, diagnostic flood
```

Pass the compiler a repo-relative or `C:/...` native path: it is a native
Windows binary, so a bare MSYS `/tmp/...` argument fails with
`error: cannot read source file`.

For shape 1 the raw NTSTATUS is `0xC00000FD` (`STATUS_STACK_OVERFLOW`); for shape
2 the process fills the output buffer and dies with `0xC0000409` after tens of
megabytes of repeated diagnostics, or hangs silently under a timeout.

Shapes 3 and 4 are already correct, which is the key clue: shape 3 reports its
error from `lex_skip` and *then* returns to `lex_all`'s main loop, and shape 4
ends through the normal end-of-input path. Both therefore end with a `TT_EOF`
token. Shapes 1 and 2 do not.

## 2. Root cause

### 2.1 `lex_all` does not always terminate the token stream

`lex_all` (`compiler/lexer.asm:260`) emits `TT_EOF` in exactly one place — the
main loop, when the read position has reached the end of the buffer:

```asm
; lexer.asm:281-296
.main:
        call    lex_skip
        ...
        cmp     rax, [lx_len]
        jb      .have
        mov     ecx, TT_EOF
        xor     edx, edx
        call    lx_emit
        jmp     .done
```

Both unterminated-literal paths bypass that loop and jump straight to `.done`
(`lexer.asm:888`), which only restores registers and returns:

```asm
; lexer.asm:544-550
.str_unterminated:
        mov     ecx, E_STR
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9d, 1
        call    diag_error_at
        jmp     .done            ; <-- returns with NO TT_EOF token

; lexer.asm:594-600
.ch_error:
        ... same shape ...
        jmp     .done            ; <-- returns with NO TT_EOF token
```

So on these two paths the token array ends with whatever token preceded the bad
literal: `TT_LPAREN` for `io.println("abc)`, `TT_ASSIGN` (`:=`) for `x := 'a`.
`lx_ntok` counts real tokens only; there is no terminator.

The block-comment path is different and benign: `.bc_unterminated`
(`lexer.asm:980-985`) returns to `lex_skip`, which returns to `lex_all.main`,
which then sees `pos == len` and emits `TT_EOF`. The bad-character path
(`.bad_char`, `lexer.asm:878-886`) also loops back to `.main`.

### 2.2 Without a terminator, "end of stream" is unreachable for the parser

`ps_type` only reports `TT_EOF` for a **token index beyond the last element**:

```asm
; parser.asm:98-115
ps_type:
        mov     rax, [ps_i]
        mov     rcx, [ps_ntok]
        ...
        dec     rcx
        cmp     rax, rcx
        jbe     .ok                  ; ps_i <= ntok-1 -> real token
        mov     eax, TT_EOF          ; ps_i  > ntok-1 -> EOF
        ret
```

and `ps_adv` refuses to move past the last element:

```asm
; parser.asm:120-127
ps_adv:
        mov     rax, [ps_ntok]
        dec     rax
        cmp     [ps_i], rax
        jae     .done                ; at the last token: no-op
        inc     qword [ps_i]
.done:
        ret
```

Therefore, when the last token is *not* `TT_EOF`, `ps_adv` is a no-op forever and
`ps_type` can never return `TT_EOF`. Every loop whose exit condition is
"`TT_EOF` or a closing token" becomes an infinite loop. That is the whole fault:
`ps_adv`'s clamp is a deliberate guard, but it is only sound if the lexer
guarantees a `TT_EOF` terminator.

### 2.3 What each truncated stream does to the parser

**Last token `TT_LPAREN` (shape 1) — unbounded recursion**

`parse_block` (`parser.asm:1129`) sees `TT_LPAREN`, calls `parse_stmt`, which
falls through to `.expr` (`parser.asm:1320`) and `parse_expr` → `parse_bin` →
`parse_unary` → `parse_postfix` → `parse_primary`. `parse_primary.paren`
(`parser.asm:1909-1916`) is:

```asm
.paren:
        call    ps_adv            ; no-op: already at the last token
        call    parse_expr        ; same TT_LPAREN again
```

Each frame is `sub rsp, 96` in `parse_primary` plus ~128 bytes in each of
`parse_bin`/`parse_postfix`, so the stack grows until `0xC00000FD`. No
diagnostic is printed first because the recursion happens before any `ps_err`.

**Last token `TT_ASSIGN` (shape 2) — infinite diagnostic loop, then a silent spin**

`x` is consumed, then `parse_expr.assign_loop` (`parser.asm:1542`) sees `:=`.
`.assign` builds the node and calls `ps_adv`, which is a no-op at the last
token; the right-hand side parse finds `TT_ASSIGN`, so `parse_primary.bad`
emits `expected an expression`. `parse_stmt.expr` then emits `expected ';'`
from `ps_expect`. `parse_stmt` returns a **non-null** `N_EXPRSTMT` node, so
`parse_block` (`parser.asm:1129-1149`) appends it and loops — and `ps_type` still
returns `TT_ASSIGN`, not `TT_RBRACE` or `TT_EOF`. The same two diagnostics repeat
forever.

The 20-error stop (`parser.asm:222-229`) does not save it:

```asm
        mov     rax, [ps_ntok]
        test    rax, rax
        jz      .under_limit
        dec     rax
        mov     [ps_i], rax          ; lands ON the last token, not past it
```

With a well-formed stream `ps_ntok-1` is the `TT_EOF` token, so the cap works.
With a truncated stream `ps_ntok-1` is `TT_ASSIGN`, so the cap fires and changes
nothing.

Once the target of the assignment is no longer an `N_IDENT`, `parse_expr`
takes the `.assign` error path and calls `ps_sync` (`parser.asm:262-282`), whose
loop is:

```asm
.loop:
        call    ps_type
        cmp     eax, TT_EOF
        je      .done
        cmp     eax, TT_SEMI
        je      .semi
        cmp     eax, TT_RBRACE
        je      .done
        call    ps_adv               ; no-op at the last token
        jmp     .loop
```

`TT_ASSIGN` is none of the three exits and `ps_adv` cannot move, so this spins
**silently** — which is why the transcript stops mid-stream and the process only
ends via the timeout.

**Identifier/number at EOF (shape 4) — works**

The scan loop reaches `pos == len`, falls out to `.id_done`/`.num_int_done`,
emits the token, jumps to `.main`, and `.main` emits `TT_EOF`. This is the
behaviour every other token path already has; only the two literal error exits
skip it.

### 2.4 `lx_errs` is dead code

`lx_errs` is written once, to zero (`lexer.asm:275`), and read once
(`main.asm:471`):

```asm
; main.asm:467-479
        call    diag_reset
        mov     rcx, [src_ptr]
        mov     rdx, [src_len]
        call    lex_all
        cmp     qword [lx_errs], 0
        jne     .fail                ; never taken: lx_errs is never incremented
        ...
        call    parse_program
```

No lexer error path increments it, so `analyze` always proceeds to
`parse_program` even when the lexer already reported a fatal error. That is why
a lexer error turns into a parser fault instead of a clean stop.

## 3. Fix decision

**(a) Make `lx_errs` count real lexer errors — minimal and required.**
Four `inc qword [lx_errs]` after the four `diag_error_at` calls in `lexer.asm`.
`main.asm:471` already gates on this counter, so no driver change is needed: on
any lexer error `analyze` takes `.fail`, prints the summary via `diag_summary`
(`main.asm:488`) and returns 1. Verified: with (a) alone all four shapes exit 1
with a single diagnostic and a summary, and the existing suite still passes.

**(b) Guarantee a `TT_EOF` terminator on every `lex_all` exit — defence in depth.**
Five instructions at a shared `.force_eof` label inside `lex_all`. This makes the
token-array invariant explicit, so a future lexer error path cannot recreate the
hang, and any other caller of `parse_program` is safe. Verified: with (b) alone
the crash and the hang both disappear, but the parser then produces a cascade of
`E0100`s from the truncated function body (5 diagnostics for shape 1, 23 for
shape 2). (b) is therefore *not* a substitute for (a) if the diagnostics are to
stay clean; with both, each shape reports exactly one error.

**(c) Relaxing `ps_adv` at end of stream — not recommended as the fix.**
Letting `ps_adv` step one past the last token changes a deliberate guard, and a
scratch build with that change alone still failed to terminate on these inputs;
it also does not help `ps_sync`, whose exit test is `TT_EOF` itself. Keep
`ps_adv` as is. The useful parser-side hardening is in the 20-error cap (§4.3).

Caveat for whoever applies this: the minimal one-instruction alternative is to
gate `analyze` on `dg_count` instead of `lx_errs` (`cmp qword [dg_count], 0` at
`main.asm:471`), because `diag_reset` zeroes it immediately before `lex_all` and
`dg_count` counts only errors. That also works, but it leaves `lx_errs` as a
permanently dead counter and hides the intent; prefer (a).

## 4. Exact edits

### 4.1 `compiler/lexer.asm` — count errors and always terminate

**Edit 1 — `.str_unterminated` (`lexer.asm:544-550`):**

before
```asm
.str_unterminated:
        mov     ecx, E_STR
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9d, 1
        call    diag_error_at
        jmp     .done
```
after
```asm
.str_unterminated:
        mov     ecx, E_STR
        mov     edx, [lx_tstart_line]
        mov     r8d, [lx_tstart_col]
        mov     r9d, 1
        call    diag_error_at
        inc     qword [lx_errs]
        jmp     .force_eof
```

**Edit 2 — `.ch_error` (`lexer.asm:594-600`):** identical change
(`inc qword [lx_errs]` then `jmp .force_eof`).

**Edit 3 — `.bad_char` (`lexer.asm:878-886`):** add `inc qword [lx_errs]`
immediately after `call diag_error_at`; keep the following
`inc qword [lx_pos]` / `inc dword [lx_col]` / `jmp .main`.

**Edit 4 — `.bc_unterminated` (`lexer.asm:980-985`):** add
`inc qword [lx_errs]` immediately after `call diag_error_at`; the fall-through
into `lex_skip`'s `.done` is correct and needs no other change.

**Edit 5 — new `.force_eof` label inside `lex_all`, immediately before
`lex_all`'s `.done` (`lexer.asm:888`), i.e. after `.bad_char`'s `jmp .main`:**

```asm
; Malformed literal: the rest of the input is unrecoverable, so stop scanning
; here -- but finish through .main so the token array always ends in TT_EOF.
; ps_adv (parser.asm:120) clamps at ps_ntok-1; without a terminator the parser
; can never observe end-of-stream and will spin or recurse instead of failing.
.force_eof:
        mov     rax, [lx_len]
        mov     [lx_pos], rax
        jmp     .main

.done:
        mov     rbx, [rbp-8]
        ...
```

Placement matters: `.force_eof` is a **local** label, so it must live inside
`lex_all` (between `lex_all.main` and `lex_all.done`). Putting it after
`.bc_unterminated` would define `lex_skip.force_eof` and NASM would reject the
`jmp .force_eof` in the literal paths. Jumping to `.main` with `pos = len` reuses
the single existing exit, so the token span stays zero-length and `TT_EOF` is
emitted exactly once.

No change to `compiler/main.asm`: its `lx_errs` gate becomes live.

### 4.2 Behaviour change to note in review

Because `analyze` now stops after any lexer error, cascading parser diagnostics
disappear:

* unterminated block comment: `E0003` only (previously `E0003` + one `E0100`);
* bad character (`E0001`): parsing no longer runs.

No test in `tests/` references `E0001`/`E0002`/`E0003`, so nothing depends on the
old cascade. This is the intended semantics — a lexer error means the token
stream is not trustworthy.

### 4.3 Optional parser hardening (verified compatible, not required)

Make the 20-error stop land past the end instead of on the last token, so it
works even for a hypothetical unterminated stream (`parser.asm:222-229`):

```asm
        ; stop parsing after 20 errors: jump past the last token so ps_type
        ; reports TT_EOF even if the stream somehow lacks a terminator
        mov     rax, [ps_ntok]
        test    rax, rax
        jz      .under_limit
        mov     [ps_i], rax          ; was: dec rax / mov [ps_i], rax
```

On a well-formed stream `ps_i == ps_ntok` still reads as `TT_EOF` (and
`ps_cur`/`ps_type_n` clamp), so behaviour is unchanged; the full suite plus the
new fixtures pass with it.

## 5. Regression tests

New fixtures under `tests/diagnostics/`. Content is byte-exact; the third one
must **not** end with a newline.

`tests/diagnostics/unterminated_string.ast`
```
process main() -> Void {
    io.println("abc);
}
```

`tests/diagnostics/unterminated_char.ast`
```
process main() -> Void {
    x := 'a
}
```

`tests/diagnostics/eof_in_identifier.ast` (no trailing newline)
```
process main() -> Void {
    abc
```

Marker files (the runner compares only the first line with `grep -F`):

| file | `.expected_err` first line |
|------|----------------------------|
| `unterminated_string.expected_err` | `error[E0002]: unterminated literal` |
| `unterminated_char.expected_err`   | `error[E0002]: unterminated literal` |
| `eof_in_identifier.expected_err`   | `error[E0100]: syntax error`   |

Expected result: `check` exits **1**, the marker line is present, the summary
`error: could not compile '<path>' due to 1 previous error` is printed, and no
`build/<name>.exe` is produced.

Do **not** add `*.expected_err_full` for the first two: that check compares the
first four lines exactly, and line 2 embeds the fixture path
(`  --> tests/diagnostics/unterminated_string.ast:2:16`).

### What `tests/run_tests.sh` must assert

`diag_one()` already does the two assertions that actually catch this bug, and
they are the ones to keep:

1. `check` exit code is **exactly 1** (`[ $rc -eq 1 ]`). This is the assertion
   that fails today: MSYS bash reports `127` for the stack overflow and `124` for
   the hang, and both fail `-eq 1`.
2. the output contains the `.expected_err` first line.
3. `build` on the same fixture fails and leaves no `build/<name>.exe`.

Recommended tightenings (small, mechanical):

4. capture `build`'s status and require **exactly 1**, not merely non-zero — as
   written, `if timeout 60 "$ASTRA" build ...; then` treats a crash as success of
   the failure check;
5. require the summary line, e.g.
   `printf '%s\n' "$out" | grep -qF "error: could not compile"` — this is what
   proves execution reached `diag_summary` and the process did not die after
   emitting the diagnostic;
6. bound the number of diagnostics, e.g.
   `[ "$(printf '%s\n' "$out" | grep -c '^error\[')" -le 8 ]` — catches a
   runaway cascade that eventually terminates (the EOF-only variant emits 23
   errors for the char fixture);
7. use `timeout 10` rather than `timeout 60` for diagnostics fixtures so a
   regression costs 10 s, not 60 s.

## 6. Verification performed

Scratch copies of the tree were built with `bash tools/build_compiler.sh`
(the repository itself was not modified):

| build | change | result |
|-------|--------|--------|
| unfixed | — | string: `0xC00000FD`; char: flood + timeout; comment and `abc`-at-EOF: exit 1 |
| (a) only | 4 × `inc qword [lx_errs]` | all four shapes exit 1, one diagnostic + summary; `tests/run_tests.sh` 26/26 |
| (b) only | `.force_eof` | no crash/hang; 5 and 23 cascading `E0100`s for the two shapes |
| (a)+(b) | both | one diagnostic per shape, summary, exit 1; 26/26 |
| (a)+(b)+4.3 | plus 20-error cap tweak | 29/29 with the three new fixtures; `build` exits 1 and produces no `.exe` |
| `ps_adv` relaxed | parser-only | still non-terminating — rejected |

The three new fixtures were also run against the unmodified binary and fail the
runner's `-eq 1` assertion (`127`, `124`, and `1` respectively — the third is a
regression guard for the already-correct path).

## 7. Related notes (not part of the fix)

* `sys_read_file` (`compiler/mem.asm:503-544`) allocates `size + 16` and writes a
  NUL at `buf[size]`. The char scanner reads `[lx_src + lx_pos]` without a bounds
  check (`lexer.asm:556-558`, `583-585`), and `.operator` peeks at `[rsi+1]`
  (`lexer.asm:666`). Those reads only stay in bounds because of that NUL and the
  16-byte slack — do not remove either.
* `E_STR` (`E0002`, "unterminated literal") is used for unterminated char
  literals as well; the wording is correct, so no new diagnostic code is needed.
* The literal scanners never resynchronise past the newline; with (b) the rest of
  the file is simply not tokenised. That is intentional: the error is fatal.
