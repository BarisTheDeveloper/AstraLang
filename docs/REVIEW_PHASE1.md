# Phase 1 diagnostic-integrity fix — independent review

**Reviewed:** HEAD `e60f3fb` ("fix(diagnostics): fail closed on unknown codes; enforce the
4-parameter limit") on top of `aecf6fa`, branch `stage3-wip`.
**Method:** read every diagnostic-emitting path, then built and ran the suite and ~12 ad-hoc
programs against `build/astra.exe`. Nothing in the repo was edited except this file.
Line numbers are this commit's.

**Baseline reproduced:**

```
$ bash tools/build_compiler.sh
built C:/Users/baris/Desktop/AstraLang/build/astra.exe          (exit 0)

$ bash tests/run_tests.sh --verbose
ok arg_nesting / arithmetic / bools / div_neg / eprint / float_neg / floats /
   functions / hello / loops / multi_calls / nested_expr / recursion
ok runtime/div_zero, runtime/mod_zero
ok warn/unused_var
ok diag/bad_syntax, break_outside, const_reassign, continue_outside,
   too_many_params, type_mismatch, undefined_fn, undefined_var
passed: 24   failed: 0
```

## 0. Verdict on the four claims

| # | Claim | Verdict |
|---|---|---|
| 1 | `diag_header` never returns 0 | **True** (`diagnostics.asm:355-360`). |
| 1b | "so `dg_count` is always incremented for every reported error" | **False.** Three error messages bypass the counter entirely; all return non-zero directly, so codegen stays gated — the invariant is stronger than the code. See P3-1. |
| 2 | E0200 reachable, `sm_paramcount` counted per function, cap widened to 8 | **Mostly true** (verified: 5..8 params now report exactly one E0200 and no call-site E0101). But the widened cap is **outside `F_PTYPES`'s field** (P1-3) and the cascade is only *moved* — at 9+ params it comes back as a bogus E0101 (P1-1). |
| 3 | `.expected_err_full` "compares the whole first error block" | **False.** It compares 4 lines of a 5-line block, and no fixture uses it. P1-2. |
| 3b | CRLF normalised; missing marker = FAIL; unexpected stderr = FAIL; build must fail and leave no exe | **True**, all four verified (stale-exe false-failure specifically disproved, see P2-3). |
| 4 | `too_many_params.ast` expects E0200 | **True**, but the fixture pins only the first line, so the cascade the fix was supposed to remove is untested. P2-7. |

The direction of the fix is right. The problem is that "fail closed" was implemented as
"abort the compiler" *before* the table was brought up to date, so six codes the compiler
already emits now kill it (P0-1), and the fail-closed path is only reached from a parser that
can still hang (P0-2).

---

## P0-1 — six codes the compiler emits are absent from `codetab`; every one is now a fatal ICE

`codetab` (`diagnostics.asm:74-108`) registers **17** codes: `1,2,3,100,101,102,103,104,105,
106,107,108,109,110,200,300,901` (`CODE_COUNT 17`, `diagnostics.asm:109`). `astra.inc:223-230`
defines eight more that sema/parser actually emit, and which are missing from the table:

| code | name | emitted at |
|---|---|---|
| 111 | `E_TYPE_NAME` | `sema.asm:1054`, `sema.asm:1404` |
| 112 | `E_NOFIELD` | `sema.asm:2041` |
| 113 | `E_NOTAGG` | `sema.asm:2033` |
| 114 | `E_INDEX` | `parser.asm:485`, `parser.asm:495` |
| 117 | `E_REDEF_STRUCT` | `sema.asm:776` |
| 201 | `E_FRAME` | `sema.asm:1424` |

(115/116 are defined but unused — dead constants, harmless. 112 `E_NOFIELD` is currently
*dominated* in practice: a struct-typed local reports 111 at `sema.asm:1404` before any field
lookup can reach `sema.asm:2041`, so 112 is latent rather than observed.)

`main.asm:112` (`codes`, the `astra explain` list) agrees with `codetab` exactly, so the two
lists are consistent with each other and inconsistent with the code that emits:
`astra explain E0200` → `E0200: unsupported: too many parameters`, but
`astra explain E0111` → `E0111: no such diagnostic code` (exit 2).

**Observed** (`build/astra.exe`, exit codes read via `subprocess`, not bash):

| source | output | exit |
|---|---|---|
| `Foo x = 1;` | `error[E0101] … expected unknown, found Int` then `astra: internal compiler error: unknown diagnostic code 111` | **3** |
| `struct P{…} struct P{…} P p;` | `astra: internal compiler error: unknown diagnostic code 111` (**no context at all**) | **3** |
| 600 local `Int`s | `astra: internal compiler error: unknown diagnostic code 201` (1 line) | **3** |
| `Int x = 1; x.foo` | `… code 113` | **3** |

Two things make this a P0 rather than a cosmetic gap:

1. `E0111` is on the *ordinary* Stage-3 surface: any struct-typed local (`P p;`) or unknown
   type name reaches `sema.asm:1404` first, so a whole class of legitimate user errors is a
   compiler crash with exit 3 and no file:line.
2. Because `diag_error` does `sb_reset` *before* `diag_header` (`diagnostics.asm:534,570`) and
   `dg_ice` exits inside the header, the ICE **discards the context of the diagnostic that
   triggered it** — the `E_FRAME`/`E_REDEF_STRUCT` cases print a bare one-line message with no
   location, and any earlier errors already counted are never summarised (`diag_summary` is
   skipped on this path).

The invariant "`dg_count` is incremented for every reported error" is therefore maintained
only for codes that exist; for the other six the process dies before the counter is reached.

**Smallest test that proves it:** `tests/diagnostics/unknown_type.ast` =

```astra
process main() -> Void {
    Foo x = 1;
}
```

with `.expected_err` = `error[E0111]: unknown type name`. Today `diag_one` fails on
`exit 3, expected '…'`.

**Fix direction (for the parent, not applied):** add the six codes to `codetab` **and** to
`main.asm:112`, or (better, and what the baseline review already recommended) derive the table
extent from `$` arithmetic so a missing entry is a build-time error, not a runtime ICE. An
`E_*` added to `astra.inc` but not to `codetab` is exactly the failure mode that R5/L7
described; the Phase 1 change turns it from silent to fatal but does not close it.

---

## P0-2 — a lexer error never stops the parse: the `lx_errs` gate is dead, so the parser runs on a truncated token stream and hangs

Chain:

* `lex_all` zeroes `lx_errs` (`lexer.asm:275`) and **never increments it** — that is the only
  occurrence of the symbol in `lexer.asm`.
* `analyze` tests it right after lexing: `cmp qword [lx_errs], 0 / jne .fail`
  (`main.asm:471-472`). Dead branch.
* The lexer's string/char-literal error paths `jmp .done` (`lexer.asm:544-550`, `594-600`) and
  thereby skip the `TT_EOF` sentinel that only the normal end-of-input path emits
  (`lexer.asm:291-296`).
* The parser relies on that sentinel: `ps_adv` refuses to advance past the final token
  (`parser.asm:120-131`) and `ps_type` reports `TT_EOF` past the end (`parser.asm:98-118`), so
  a recovery loop that expects to consume EOF never terminates.
* (The `E_CHAR` path is *not* affected: it reports and jumps back to `.main`, `lexer.asm:878-884`,
  which is why `@` in the source produces a clean exit 1.)

**Observed at HEAD** (each `astra check`, 20 s timeout):

| source | result |
|---|---|
| `io.println("abc);` + `}` | **hang** (infinite loop; killed at 20 s) after printing E0002 |
| `Int x = "abc;` + `}` | **hang** |
| `Char c = 'a;` + `}` | **hang** |
| `io.println("abc);` at EOF | exit **0xC00000FD** (STATUS_STACK_OVERFLOW) after printing E0002 |
| `/* unterminated` | exit 1, full block + summary (this path returns through the normal skip) |

`astra tokens` on the same files exits 0, so the fault is in `parse_program`, not the lexer.

This is a direct counter-example to the phase-gating story the commit claims to have fixed:
E0001/E0002/E0003 all increment `dg_count` via `diag_error_at`, and yet the compiler does not
reach `diag_summary`, does not return an error count, and does not terminate. The build is
still *not* run (so no wrong code), but "analyze returns an error" is false in the strongest
sense: it never returns.

There is also **no fixture for E0001/E0002/E0003 at all**, which is why this is invisible.

**Smallest test:** `tests/diagnostics/unterminated_string.ast` = the 2-line program above with
`.expected_err` = `error[E0002]: unterminated literal`. Today the fixture dies on the runner's
`timeout 60` (exit 124) instead of producing a diagnostic.

**Fix direction:** increment `lx_errs` next to each `diag_error_at` call in the lexer (or
replace `main.asm:471` with `cmp qword [dg_count], 0`), and emit `TT_EOF` on the error paths
before `jmp .done`.

---

## P1-1 — 9+ parameters: `F_PTYPES` is read out of range and yields a nondeterministic extra E0101

`sema.asm:554-565` counts every parameter (`inc dword [sm_paramcount]`) but records a type only
while `r13d < 8`; `F_NPARAM` is written from the *count* (`566-569`). The argument check in
`check_expr` guards on `F_NPARAM`, not on the recorded capacity:

```
sema.asm:1844   cmp     r13d, [rdx+F_NPARAM]
sema.asm:1845   jae     .argc_next
sema.asm:1846   mov     ecx, [rdx+F_PTYPES+r13*4]      ; r13 = 8 -> entry+64
```

`entry+64` is the **next function record's `F_NAME`** (`FN_SIZE 64`, `F_PTYPES 32`); on the
256th entry it is memory past the 256-entry arena block.

**Observed:** 9-parameter function called with 9 arguments →

```
error[E0200]: unsupported: too many parameters        (correct)
error[E0101]: type mismatch  … expected unknown, found Int   at the 9th argument  (bogus)
rc=1
```

The pointer's low dword can equally alias a real type id, in which case the spurious error
disappears or a *correct* argument is rejected — i.e. the diagnostics for a 9-parameter function
are nondeterministic.

The commit's stated goal ("avoid a cascading bogus E0101 on parameter 5") is met for 5..8
(verified: 5 params + 5 args → E0200 only) and broken again at 9. Nothing rejects the
declaration before pass 2 continues.

**Smallest test:** 9-param fixture (in the probe set) asserting exactly one diagnostic.

**Fix direction:** either clamp the argument check to the recorded capacity
(`cmp r13d, 8 / jae .argc_next` in addition to the `F_NPARAM` test) or stop at the first
`count > 4` in pass 1 and don't publish `F_NPARAM` > 4 at all.

---

## P1-2 — `.expected_err_full` cannot match a real block and is used by no fixture

`run_tests.sh:108-117`:

```
got="$(printf '%s\n' "$out" | head -4 | strip_cr "$(cat)")"
```

1. A rendered block is **five** lines — header, `  --> file:l:c`, `   |`, ` N | source`,
   `   | ^^^ tail`. `head -4` drops the caret line, which is the only part that carries the
   column and the tail text. A correctly recorded 5-line `.expected_err_full` therefore always
   mismatches, and the fields the mechanism exists to pin can never be compared.
2. `strip_cr "$(cat)"` is not "read stdin into strip_cr": `strip_cr` (`run_tests.sh:32`) only
   prints `$1`. It works only because the `$(cat)` command substitution inherits the pipe and
   consumes it. Same output, accidental mechanism.

Verified with the real E0101 block from `Foo x = 1;`: produced `got` = first 4 lines, differs
from the full block. `grep -l expected_err_full tests/` → nothing, so the branch has never run.

**Smallest test:** write `tests/diagnostics/too_many_params.expected_err_full` with the five
lines the compiler prints today → `diag_one` FAILs on a correct compiler.

**Fix direction:** `head -5` (or a configurable window), and `got="$(printf '%s\n' "$out" |
head -5 | tr -d '\015')"`.

---

## P1-3 — the 8-slot write is inside the *record* but outside `F_PTYPES`; claim (c) is false

`FN_SIZE 64`, `F_PTYPES 32`, `F_FLAGS 48` (`sema.asm:27,52,53`): `F_PTYPES` is **16 bytes**
(4 × i32). `mov [rdx+F_PTYPES+r13*4], eax` (`sema.asm:561`) with `r13 = 4..7` writes
`+48, +52, +56, +60` — `F_FLAGS` and the three spare dwords.

No out-of-record write, and `F_FLAGS` is currently **never written and never read** anywhere
(grep: definition only, in the whole tree), so nothing breaks today. But:

* the claim "widening the cap to 8 is within `F_PTYPES` bounds" is wrong — it is 8 type ids in
  a 4-id field, tolerated only because the record happens to be 64 bytes;
* any future consumer of `F_FLAGS` (the baseline review §3.2 already asks for one) will read a
  type id on any function with 5+ parameters;
* `FN_SIZE` is the only thing keeping this from being memory corruption, and it is unrelated to
  the field.

**Smallest check:** assert `FN_SIZE - F_PTYPES >= 8*4` (comment/`%if`) or give `F_PTYPES`
explicit room and move `F_FLAGS` — a one-line `%if` would have caught the discrepancy.

---

## P2-1 — warnings are counted but never summarised

`diag_warn_at` increments `dg_warncount` (`diagnostics.asm:583`), `diag_warn_tok` likewise
(`612`) — a **separate** counter from `dg_count`, so a warning cannot fail the build: claim (a)
holds, verified (`check tests/warnings/unused_var.ast` → warning block, `ok:`, exit 0).

But `diag_summary` is called only from `analyze`'s `.fail` (`main.asm:488`), which requires
`dg_count > 0`. The `.warns` branch (`diagnostics.asm:649-671`, `msg_warn_sum` etc.) is
therefore **unreachable**: a warnings-only compile prints `ok: <file>` and never
"N warnings emitted". `dg_warncount` is maintained for a message nobody can see.

**Smallest test:** none needed — `check` the existing warning fixture and observe no summary
line. Add one assertion to `warn_one` if the summary is wanted.

---

## P2-2 — an empty marker file turns a fixture into a no-op assertion

`diag_one` uses `want="$(head -1 "$exp")"` (`run_tests.sh:102`) and
`grep -qF "$want"` (`106`); `warn_one` does the same (`144,147`). With a zero-byte
`.expected_err`, `want=""` and `grep -qF ""` matches **any** output, so any exit-1 run passes.
An accidentally truncated marker file silently becomes "some error happened".

**Smallest test:** `: > tests/diagnostics/type_mismatch.expected_err` → suite still 24/24
while asserting nothing. Guard: `[ -s "$exp" ] || FAIL`.

---

## P2-3 — the new build/no-exe assertion accepts any non-zero exit (but does not false-fail)

`run_tests.sh:125`: `if timeout 60 "$ASTRA" build "$src" >/dev/null 2>&1; then FAIL`. Any
non-zero "passes" the assertion, including the P0-1 ICE (exit 3), a crash, or `timeout` itself
not running. The claimed invariant ("build FAILS") is only asserted negatively; nothing requires
exit 1 or a diagnostic on stdout. To pin it: `rc=$?; [ "$rc" -eq 1 ] || FAIL "build exit $rc"`.

The two things the claim does get right, verified:

* every diagnostics fixture does reach the build check (the block is inside the pass branch, so
  the fixtures that reach it are exactly the ones that already produced the expected code);
* **a stale exe cannot cause a false failure**: `rm -f "$exe"` (`124`) runs first. I created a
  dummy `build/type_mismatch.exe`, ran the suite → 24/24 and the dummy was gone. `astra build`
  on `too_many_params.ast` exits 1 and writes no `build/too_many_params.exe`.

One residual: if the build *succeeds* (the regression this tests for), the runner returns
before cleaning up and leaves `build/<name>.exe` behind — harmless because `rm -f` runs first
next time.

---

## P2-4 — a whole section can disappear without failing the suite

Every loop is `for src in tests/<dir>/*.ast; do [ -e "$src" ] || continue`
(`run_tests.sh:157-158, 168-169, 178-179, 189-190`). A renamed or empty directory skips the
section entirely and the summary still says `passed: N failed: 0`. Nothing asserts a
per-section minimum (or that `pass` covered the four sections), so an entire class of tests can
be lost silently — the same "green while testing nothing" failure mode the marker-file rule was
added to prevent.

---

## P2-5 — `codetab`'s severity column is dead; severity is global state

The `dd 1`/`dd 2` at entry `+4` (`diagnostics.asm:75-108`) is never read. `diag_header` chooses
`error[` vs `warning[` from the **global** `dg_sev` (`333-337`), which each caller sets
(`488, 533, 569, 597`). Consequences:

* `diag_error(E_UNUSED)` would print `error[W0001]`; nothing cross-checks severity.
* An unregistered **warning** code is now a fatal ICE too (the lookup precedes the severity
  decision), so adding `W0002` without a table entry crashes rather than warns.

---

## P2-6 — the "never returns 0" invariant is enforced by non-return, not by the contract

`diagnostics.asm:355-360`: `.none:` is `mov ecx,[rbp-8] / call dg_ice` with **no `leave`/`ret`**,
and `dg_ice` (`365-381`) ends at `ExitProcess` with no `ret`. The four call sites still carry
`test eax,eax / jz` guards (`492-493`, `537-538`, `573-574`, `601-602`) that are now dead code.
If `dg_ice` is ever made recoverable (count the error and continue — the natural next step when
you want "unknown code is a diagnostic, not a crash"), all four silently revert to the old
fail-open behaviour. And at `.none` the `diag_error`/`diag_error_tok` frame *and* `dg_ice`'s
frame are never unwound, so any such return walks a bogus `rbp` into `diag_emit_block`.

Answering (b) directly: `dg_ice` is reachable from every failure path *of `diag_header`* (the
only gateway, called from all four emitters), cannot recurse (`sb_*` → `buff_*` in
`mem.asm:383-446` and `diag_write` → `out` never call back into diagnostics), clobbers only
`sb` (deliberate) and leaves `dg_count`/`dg_tail_*`/`dg_sev` untouched, and `ExitProcess` is
correctly declared (`diagnostics.asm:19`) and links (observed exit 3). Its defects are the two
above: no unwind, and it destroys the context of the diagnostic that triggered it.

---

## P2-7 — E0200 still cascades at the call site; no test pins the error count

A 5-parameter function called with **four** arguments:

```
error[E0200]: unsupported: too many parameters          (parameter list)
error[E0109]: wrong number of arguments                 (call site)
due to 2 previous errors
```

The commit says the declaration "now reports E0200 once, at the parameter list"; it does, but
the function is still registered with `F_NPARAM=5` (`sema.asm:577` is before `.p1_counted`), so
pass 2 keeps checking calls to a function that was already rejected. `too_many_params.ast`
happens to call with five arguments, so the cascade is invisible, and `diag_one` checks only
"output contains line 1" — nothing asserts 1 error rather than 3. A `.expected_err_full` (once
P1-2 is fixed) plus an "exactly one `error[`" assertion would pin it.

---

## P3 — smaller findings

1. **Three error messages bypass `dg_count`** (claim 1b): `error: cannot read source file:`
   (`main.asm:497`, `1070`), `error: NASM failed` (`854`), `error: linker failed` (`860`). All
   return non-zero directly, so codegen stays gated; the stated invariant is simply not the one
   the code relies on.
2. **The ICE goes to stdout, not stderr.** `out` opens `GetStdHandle(-11)`
   (`diagnostics.asm:175`), so `astra build x.ast >log` hides the ICE and `2>` captures nothing
   (verified: stderr was empty for every diagnostic, including the ICE).
3. **Exit 3 is overloaded**: NASM failure (`main.asm:856`), link failure (`862`) and
   `cmd_tokens`' no-file path (`1077`) all use 3 as well, so "exit 3 = ICE" is not assertable.
4. **`sm_paramcount` is reset only on the new-function path** (`sema.asm:553`); a duplicate
   declaration takes `.p1_fn` → `.p1_next` (`529-535`) leaving the previous function's value in
   the global. Harmless today only because the only read (`568`) is preceded by the reset.
5. **The suite dirties tracked files.** `tools/build_compiler.sh` rewrites `runtime/runtime.obj`
   (a committed binary — `git status` is dirty after any build), and every `astra build` appends
   to `build/.astra-artifacts.txt` (`main.asm:104`). No CI can assert a clean tree.
   (Both were restored to HEAD after this review.)
6. **`run_one` drops the first stdout line** (`tail -n +2`, `run_tests.sh:41`) because
   `astra run` prints `built build\x.exe` first. Every `.expected` file silently depends on that
   build line existing; nothing tests the convention.
7. **`pass` is incremented before the build/no-exe assertion** (`run_tests.sh:118`), so a
   failure there reports `passed: 24 failed: 1` for 8 diagnostics fixtures.
8. **`analyze`'s `.fail` fallback `mov eax,1`** (`main.asm:492`) is unreachable: with the lexer
   never setting `lx_errs` and the header never returning 0, `.fail` implies `dg_count > 0`.

---

## Answers to the specific questions

**(a) Can a code reach `diag_error` and bypass `dg_count`?** Not inside `diagnostics.asm`:
`diag_error` (`547`) and `diag_error_tok` (`512`) increment after `diag_header`, which now either
succeeds or exits. `diag_warn_at`/`diag_warn_tok` use `dg_warncount` (`583`, `612`), a separate
counter, so warnings cannot fail the build — verified. The real bypasses are at the edges: the
six unregistered codes (P0-1, exit before the counter), the three `out_c` messages (P3-1), and
`diag_note`/`diag_summary` (not errors). And the phase gating around the counter is broken for
lexer errors (P0-2): `dg_count` is incremented but `analyze` never returns.

**(b) `dg_ice`.** Reachable from every `diag_header` failure (the single gateway); no recursion
(`sb_*`/`diag_write` never call diagnostics); `ExitProcess` declared at `diagnostics.asm:19` and
linked (observed exit 3); clobbers only `sb`; two defects — no unwind/no `ret` (P2-6) and it
discards the triggering diagnostic's context.

**(c) The sema parameter fix.** `sm_paramcount` is zeroed before the loop for every function that
reaches `.p1_fn_new`, including zero-parameter ones (verified: a 4-param function followed by a
0-param function compiles and runs). A duplicate declaration doesn't reset it but never reads it
(P3-4). `F_NPARAM` agrees with `check_fn`'s uncapped loop for ≤8 params (`check_fn` has no cap:
`sema.asm:1030-1071`), which is fine because codegen is never reached after E0200 — `build`
gates on `analyze` (`main.asm:813-816`) and `emit_fn` maps params 5..N onto `r9`/`xmm3` only as
an unreachable fallback (`codegen.asm:1950-1952`, `1975-1977`). But: the 8-slot write leaves
`F_PTYPES` (P1-3) and `F_NPARAM > 8` is still indexed by the argument loop (P1-1).

**(d) Can the runner produce a false PASS?** Yes, four ways: empty marker file (P2-2), any
non-zero build exit accepted (P2-3), a whole section skipped if its glob is empty (P2-4), and
`grep -qF` on line 1 only, so an extra/cascading error is never noticed (P2-7, and the E0200
cascade is live today). `.expected_err_full` cannot be bypassed because it cannot match at all
(P1-2), and it is never used. A stale `build/<name>.exe` cannot cause a false failure (verified
— `rm -f` precedes the build).

**(e) Real output** — see the box at the top: build exit 0, suite 24/24 with `--verbose`.

---

## Reproduction set (ad-hoc, not added to the repo)

All probes live outside the tree; the four worth turning into fixtures are:

```
tests/diagnostics/unknown_type.ast        process main() -> Void { Foo x = 1; }        -> P0-1 (rc 3)
tests/diagnostics/unterminated_string.ast process main() -> Void { io.println("abc); }  -> P0-2 (hang)
nine_params.ast                           9 params, called with 9 args                 -> P1-1 (bogus E0101)
too_many_params.expected_err_full         5-line block                                 -> P1-2 (always fails)
```
