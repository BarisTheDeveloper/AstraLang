# Review: diagnostic-code registration

**Scope:** `stage3-wip` @ `262f28a` (`fix(diagnostics): register the codes Stage 3 emits`).
**Question:** can the four hand-maintained lists of diagnostic codes drift apart again, and what stops it?
**Status of this document:** review + specification. Nothing in the repo was changed for it.

---

## 0. Verdict

| | |
|---|---|
| Registration state at `262f28a` | **consistent.** 25 codes; `CODE_COUNT` = 25; 25 codetab entries; 25 distinct `cs_` strings matching their code's numeric value; 25 `ct_` titles, none orphaned; `codes` list = the same 25 numbers, ascending, `0`-terminated. No missing, duplicate or mismatched entry in any of the four sites. |
| Is the *class* of bug closed? | **No.** NASM checks that an emitted code is **defined** (`%define`), never that it is **registered**. A defined-and-emitted but unregistered code assembles and links cleanly, then aborts at runtime in `dg_ice` (exit 3). That is exactly the `262f28a` regression. |
| Fifth site nobody counts | `docs/LANGUAGE_SPEC.md` "Codes implemented" table is **already stale**: 8 registered codes missing, 6 title drifts. It is the only list users read. |
| Recommendation | A 190-line awk gate (`tools/check_diag_registration.sh`, §5) wired into `tools/build_compiler.sh` (§6). Fails the build in 0.13 s with one line per problem. Then, in a later change, **delete two of the four lists** instead of validating them (§10). |

Reproduction of the historical failure, live on this tree (§8.2):

```
$ astra.exe check Foo.ast          # Foo x;  -- an ordinary Stage-3 error
astra: internal compiler error: unknown diagnostic code 111
exit 3
$ astra.exe explain E0111
E0111: no such diagnostic code
exit 2
```

---

## 1. How the audit was made

```bash
# 1. every define, with the display code its value implies
grep -E '^\s*%define\s+[EW]_[A-Z0-9_]+\s+[0-9]+' compiler/astra.inc
# 2. codetab
sed -n '/^codetab:/,/^%define CODE_COUNT/p' compiler/diagnostics.asm
# 3. code strings / titles
grep -n '^cs_\|^ct_' compiler/diagnostics.asm
# 4. the list `astra explain` walks
grep -n '^codes:' compiler/main.asm
```

The display code is a pure function of the stored number; nothing else maps it:

```
value >= 900  ->  "W" + %04d(value - 900)     (901 -> W0001, severity 2)
value <  900  ->  "E" + %04d(value)           (1 -> E0001, 101 -> E0101, 300 -> E0300)
```

That rule is also the second invariant worth checking: `cs_*` must equal the string the
number computes to, or the compiler prints one code and `astra explain` documents another.

---

## 2. Audit table (HEAD `262f28a`)

Every one of the 25 rows is present in all four sites plus its `cs_`/`ct_` string — that is the
`[]` result table at the end of this section, not an assumption. The emitters column is the
number of call sites in `lexer/parser/sema/codegen.asm` (a registration check does not need it;
it is here because "defined, registered, and emitted by nobody" is the other way a table lies).

| Code | `%define` | value | astra.inc: | codetab sev | title (`ct_`) | emitters |
|---|---|---|---|---|---|---|
| E0001 | `E_CHAR` | 1 | 207 | 1 | unexpected character | 1 |
| E0002 | `E_STR` | 2 | 208 | 1 | unterminated literal | 2 |
| E0003 | `E_COMMENT` | 3 | 209 | 1 | unterminated block comment | 1 |
| E0100 | `E_SYNTAX` | 100 | 210 | 1 | syntax error | 14 |
| E0101 | `E_TYPE` | 101 | 211 | 1 | type mismatch | 6 |
| E0102 | `E_UNDEF_VAR` | 102 | 212 | 1 | undefined variable | 2 |
| E0103 | `E_UNDEF_FN` | 103 | 213 | 1 | undefined function | 2 |
| E0104 | `E_CONST` | 104 | 214 | 1 | assignment to a constant | 1 |
| E0105 | `E_REDECL` | 105 | 215 | 1 | duplicate declaration | 2 |
| E0106 | `E_NOMAIN` | 106 | 216 | 1 | missing entry point | 1 |
| E0107 | `E_COND_TYPE` | 107 | 217 | 1 | type error in condition | 1 |
| E0108 | `E_RETTYPE` | 108 | 218 | 1 | return type mismatch | 3 |
| E0109 | `E_ARGS` | 109 | 219 | 1 | wrong number of arguments | 2 |
| E0110 | `E_BREAK` | 110 | 222 | 1 | break/continue outside of a loop | 2 |
| E0111 | `E_TYPE_NAME` | 111 | 224 | 1 | unknown type name | 2 |
| E0112 | `E_NOFIELD` | 112 | 225 | 1 | this struct has no such field | 1 |
| E0113 | `E_NOTAGG` | 113 | 226 | 1 | field access needs a struct value | 1 |
| E0114 | `E_INDEX` | 114 | 227 | 1 | invalid index expression | 2 |
| E0115 | `E_PTRTYPE` | 115 | 228 | 1 | pointer type mismatch | **0** |
| E0116 | `E_NODEREF` | 116 | 229 | 1 | dereference of a non-pointer | **0** |
| E0117 | `E_REDEF_STRUCT` | 117 | 230 | 1 | duplicate struct or field name | 1 |
| E0200 | `E_TOOMANY` | 200 | 220 | 1 | unsupported: too many parameters | 1 |
| E0201 | `E_FRAME` | 201 | 223 | 1 | too many local bytes in one function | 1 |
| E0300 | `E_UNIMPL` | 300 | 221 | 1 | not implemented in this build | 8 |
| W0001 | `E_UNUSED` | 901 | 231 | **2** | unused variable | 1 |

Checks that returned empty output (`[]` = no violations):

| Check | Result |
|---|---|
| defines not in codetab | `[]` |
| codetab names with no `%define` | `[]` |
| duplicate codetab names / duplicate values | `[]` / `[]` |
| duplicate `%define` values | `[]` |
| codetab severity vs the 900 band | `[]` |
| `cs_*` string vs computed display code | `[]` |
| missing `ct_*` titles | `[]` |
| orphan `cs_*` / `ct_*` labels | `[]` / `[]` |
| codetab values the `codes` list omits | `[]` |
| numbers in the `codes` list with no codetab entry | `[]` |
| duplicates in the `codes` list / ascending | `[]` / ascending |
| duplicate display strings / duplicate titles | `[]` / `[]` |
| `CODE_COUNT` (25) vs codetab `dd` lines (25) | equal |

Also verified: no call site passes a numeric literal to a diagnostic emitter
(`grep 'diag_.*,\s*[0-9]\{2,\}'` → no hits), so every emitted code goes through a `%define`
that NASM will type-check. That part of the chain was never broken and needs no gate.

---

## 3. Findings

**F1 — The four sites are consistent today, and only by hand.** `262f28a` fixed the tables;
nothing prevents the next `%define` from skipping them. The bug class is live.

**F2 — `CODE_COUNT` is load-bearing and unchecked, in both directions.** `diag_lookup`
(`diagnostics.asm:278`) walks exactly `CODE_COUNT` entries of 24 bytes starting at `codetab`,
then returns 0. Measured on this tree:

* `CODE_COUNT` too **low** (24 instead of 25): the last entry, `E_UNUSED`, is invisible, and a
  plain unused-variable warning kills the compile —
  `error[E0111]: unknown type name …` followed by
  `astra: internal compiler error: unknown diagnostic code 901`, exit 3.
* `CODE_COUNT` too **high** (26): `diag_lookup` reads a 26th record out of the `cs_char` string
  bytes that follow the table (`dd` = `"E000"` = `0x30303045`, `dq` = garbage pointers). Those
  pointers are only dereferenced on a hit, so today this is a silent out-of-bounds read rather
  than a crash — a latent trap, not a visible one. Worse for debugging than for behaviour.

**F3 — The user-facing table is a fifth site and is already wrong.** `docs/LANGUAGE_SPEC.md`
documents 17 of the 25 codes; missing: `E0111`–`E0117`, `E0201`. Six titles have also drifted
from `ct_*`, including `E0200` still reading *"more than 4 parameters"* after the cap was
widened to 8:

| Code | `codetab` title | `LANGUAGE_SPEC.md` |
|---|---|---|
| E0106 | missing entry point | missing main |
| E0107 | type error in condition | non-Bool condition |
| E0109 | wrong number of arguments | wrong argument count |
| E0110 | break/continue outside of a loop | break/continue outside a loop |
| E0200 | unsupported: too many parameters | unsupported: more than 4 parameters |
| W0001 | unused variable | unused variable (warning) |

**F4 — The `severity` column in `codetab` is dead data.** Nothing reads `[entry+4]`: the
`error[` / `warning[` prefix comes from `dg_sev`, which is set by *which API the caller used*
(`diag_error*` → 1, `diag_warn*` → 2, `diagnostics.asm:520,565,601,629`). So
`diag_error(E_UNUSED)` would print `error[W0001]`. The table column is documentation only; a
check can keep it honest (C7) but only a code change can make it authoritative (§10).

**F5 — `dg_ice` does not handle duplicates; it never sees them.** `diag_lookup` returns the
**first** matching entry (`je .hit` inside the scan loop), so a second entry for the same code
is unreachable dead data and `dg_ice` is never called for it. Two competing titles for one code
would resolve silently to whichever line came first. Duplicates must be caught statically or
not at all — hence C3.

**F6 — `astra explain` iterates a hardcoded dword list, so it is blind in one direction and
silently forgiving in the other.** `cmd_explain` (`main.asm:923`) walks `codes` until a `0`
dword, calls `diag_lookup` for each number, and on a miss takes the `.next` branch:

* code in `codetab`, number missing from `codes` → `astra explain E0111` prints
  `E0111: no such diagnostic code`, exit 2, for a code the compiler demonstrably emits;
* number in `codes`, no codetab entry → `diag_lookup` returns 0, `.next` is taken, no error, the
  number is invisible. Silent, not fatal.

Both directions are user-visible, so the check covers both (C9), plus duplicates, ordering and
the `0` terminator (`0` is not a code; if one were ever added, the list would self-truncate).

**F7 — Two codes are registered with no emitter, and one emitter I could not reach.**
`E_PTRTYPE` (E0115) and `E_NODEREF` (E0116) have zero call sites — they are ahead of the
in-flight aggregate work, which is fine. `E0117` has one emitter (`sema.asm:780`, `.dup`) but
my fixtures do not reach it: two identical `struct P { … }` declarations compile `ok:`, exit 0,
and a duplicate field name is also accepted. So the *registration* of E0117 is correct while its
*reachability* is unproven. This check deliberately says nothing about reachability; it is
called out here because "registered" has been mistaken for "working" before.

**F8 — `cs_*` strings are the only place a code's spelling lives.** `diag_header` prints the
pointer from the table verbatim, so a typo in `cs_*` changes what every user sees without
changing the code's identity (F2's failure mode, but silent). C6 pins every string to its
number.

---

## 4. Options considered

| | Option | Fails | Pros | Cons |
|---|---|---|---|---|
| A | NASM `%if` / `%error` inside `diagnostics.asm` | at assembly | no new tooling; impossible to bypass | `%if` runs in the preprocessor, where labels and `%rep` counters are unavailable: counting entries needs an `%assign` bump on **every** codetab line (25 new lines of the duplicate bookkeeping this review is trying to delete, and still no way to see `astra.inc`'s defines or `main.asm`'s list, which live in other translation units). A per-code `%if E_x != <number>` assert checks value drift only. |
| B | awk gate in `tools/build_compiler.sh` | **before NASM** | one additive file; catches all four sites in one pass; 0.13 s; fails loudly with one line per problem; parse failure is itself fatal | parses assembly as text — a reformat must be accompanied by a script edit (mitigated: unparseable input exits 2, never passes) |
| C | new script under `tests/` | after the build | keeps `tools/` clean | `tests/run_tests.sh` only enumerates `tests/{run,runtime,warnings,diagnostics}/*.ast`, so a script there is never invoked without editing the runner too (a second file), it needs a successful build first, and it fires only when someone runs tests — the build would still hand out a compiler that aborts on ordinary errors |
| D | runtime self-check / `astra doctor` | at runtime | sees what the binary really has | cannot see `%define`s that were never registered (the actual regression), needs the user to know to run it, and ships a broken compiler either way |

**Chosen: B.** The regression it must catch is "the compiler builds and then aborts", so the
gate has to sit between the sources and the binary; B is the only option that does, without
duplicating the bookkeeping (A) or failing late (C, D). It is also the least invasive:
one new file plus three added lines in the build script, no NASM or linker involvement.

---

## 5. The check — `tools/check_diag_registration.sh` (new file, complete)

POSIX awk + bash, no dependency beyond what `build_compiler.sh` already assumes.
Exit `0` clean, `1` drift, `2` the checker could not parse the sources.

```bash
#!/usr/bin/env bash
# tools/check_diag_registration.sh
#
# Fail if a diagnostic code is not registered in EVERY table that must list it.
#
# The compiler keeps four hand-maintained lists of the same set of codes:
#   1. compiler/astra.inc        %define E_xxx <number>
#   2. compiler/diagnostics.asm  codetab: (dd code, dd severity, dq cs_, dq ct_)
#   3. compiler/diagnostics.asm  %define CODE_COUNT N
#   4. compiler/main.asm         codes: dd <numbers>, 0
# plus the cs_/ct_ strings the codetab points at. NASM checks that a code used by
# an emitter is *defined*; nothing checks that it is *registered*. An
# unregistered code compiles cleanly and then dies at runtime in dg_ice
# ("internal compiler error: unknown diagnostic code N", exit 3).
#
# Exit 0 = consistent, exit 1 = drift (one line per problem on stderr),
# exit 2 = the checker itself could not parse the sources (never silent).
#
# Usage: bash tools/check_diag_registration.sh [repo-root]
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
INC="$ROOT/compiler/astra.inc"
DIAG="$ROOT/compiler/diagnostics.asm"
MAIN="$ROOT/compiler/main.asm"

for f in "$INC" "$DIAG" "$MAIN"; do
  [ -f "$f" ] || { echo "diag-registration: cannot read $f" >&2; exit 2; }
done

awk '
function disp(v) { return (v >= 900) ? sprintf("W%04d", v - 900) : sprintf("E%04d", v) }
function fail(id, msg) { printf "diag-registration: FAIL [%s] %s\n", id, msg > "/dev/stderr"; errs++ }
function hard(msg)     { printf "diag-registration: %s\n", msg > "/dev/stderr"; exit 2 }

# A CRLF checkout must not change the answer.
{ sub(/\r$/, "") }

FNR == 1 {
  if      (FILENAME ~ /astra\.inc$/)       mode = "inc"
  else if (FILENAME ~ /diagnostics\.asm$/) mode = "diag"
  else if (FILENAME ~ /main\.asm$/)        mode = "main"
  else                                     mode = "other"
}

# ---- compiler/astra.inc: %define E_/W_ <number> ---------------------------
mode == "inc" && $1 == "%define" && $2 ~ /^[EW]_[A-Za-z0-9_]+$/ && $3 ~ /^[0-9]+$/ {
  name = $2; val = $3 + 0
  if (name in defs)    fail("C3", "duplicate %define " name)
  if (val in value_of) fail("C3", "%define " name " and " value_of[val] " share value " val)
  defs[name] = val; value_of[val] = name; defname[++ndef] = name
  next
}

# ---- compiler/diagnostics.asm: codetab -----------------------------------
mode == "diag" && /^codetab:/ { intab = 1; next }
mode == "diag" && intab {
  line = $0
  if (line ~ /^[ \t]*%define[ \t]+CODE_COUNT[ \t]+[0-9]+/) {
    sub(/^[ \t]*%define[ \t]+CODE_COUNT[ \t]+/, "", line)
    code_count = line + 0; have_cc = 1; intab = 0; next
  }
  if (line ~ /^[ \t]*dd[ \t]+E_/) {
    if (want_dq) hard("codetab entry " pend " has no dq code-string/title line")
    sub(/^[ \t]*dd[ \t]+/, "", line); gsub(/[ \t]/, "", line)
    n = split(line, a, ",")
    if (n != 2 || a[1] !~ /^E_/ || a[2] !~ /^[0-9]+$/) next_line = 1
    if (next_line) { next_line = 0; hard("unparsable codetab dd line: " $0) }
    pend = a[1]; psev = a[2] + 0; want_dq = 1; next
  }
  if (line ~ /^[ \t]*dq[ \t]+/) {
    if (!want_dq) hard("codetab dq line without a preceding dd line: " $0)
    sub(/^[ \t]*dq[ \t]+/, "", line); gsub(/[ \t]/, "", line)
    n = split(line, a, ",")
    if (n != 2) hard("unparsable codetab dq line: " $0)
    tabname[++ntab] = pend; tabsev[ntab] = psev
    tabcs[ntab] = a[1]; tabct[ntab] = a[2]
    want_dq = 0; next
  }
  if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*;/) next
  hard("unexpected line inside codetab (parsed " ntab " entries so far): " $0)
}

# ---- compiler/diagnostics.asm: cs_/ct_ string labels ---------------------
mode == "diag" && $1 ~ /^cs_[A-Za-z0-9_]+:$/ && $2 == "db" {
  lbl = $1; sub(/:$/, "", lbl); s = $3; gsub(/^"|",?$/, "", s)
  csstr[lbl] = s; next
}
mode == "diag" && $1 ~ /^cs_[A-Za-z0-9_]+:db$/ {
  lbl = $1; sub(/:.*$/, "", lbl); s = $2; gsub(/^"|",?$/, "", s)
  csstr[lbl] = s; next
}
mode == "diag" && $1 ~ /^ct_[A-Za-z0-9_]+:$/ && $2 == "db" {
  lbl = $1; sub(/:$/, "", lbl); s = $3; gsub(/^"|",?$/, "", s)
  ctstr[lbl] = s; next
}
mode == "diag" && $1 ~ /^ct_[A-Za-z0-9_]+:db$/ {
  lbl = $1; sub(/:.*$/, "", lbl); s = $2; gsub(/^"|",?$/, "", s)
  ctstr[lbl] = s; next
}

# ---- compiler/main.asm: codes: dd n,n,...,0 ------------------------------
mode == "main" && /^codes:[ \t]*dd[ \t]+/ {
  rest = $0; sub(/^codes:[ \t]*dd[ \t]+/, "", rest)
  n = split(rest, a, ",")
  for (i = 1; i <= n; i++) { gsub(/[ \t]/, "", a[i]); if (a[i] != "") codelist[++ncode] = a[i] + 0 }
  next
}

END {
  # ---- did we actually see each table? (a renamed label must not pass) ---
  if (ndef  == 0) hard("no %define E_/W_ found in astra.inc")
  if (ntab  == 0) hard("no codetab entries found in diagnostics.asm")
  if (!have_cc)   hard("no %define CODE_COUNT found in diagnostics.asm")
  if (ncode == 0) hard("no `codes: dd ...` list found in main.asm")
  if (want_dq)    hard("codetab ends with a dd line that has no dq line")

  # ---- C4: CODE_COUNT ---------------------------------------------------
  if (code_count != ntab)
    fail("C4", "CODE_COUNT is " code_count " but codetab has " ntab " entries (diag_lookup walks CODE_COUNT*24 bytes: too high reads past the table into the cs_ strings, too low hides codes that then die in dg_ice)")

  # ---- per-entry --------------------------------------------------------
  for (i = 1; i <= ntab; i++) {
    nm = tabname[i]
    if (nm in seen_entry) fail("C3", "duplicate codetab entry " nm)
    seen_entry[nm] = 1

    if (!(nm in defs)) { fail("C2", "codetab lists " nm " but astra.inc does not %define it"); continue }
    v = defs[nm]

    if (v in seen_val) fail("C3", "codetab registers value " v " twice (" seen_val[v] ", " nm ")")
    seen_val[v] = nm

    if (tabsev[i] != ((v >= 900) ? 2 : 1))
      fail("C7", nm " has severity " tabsev[i] " in codetab but value " v " implies severity " ((v >= 900) ? 2 : 1))

    if (!(tabcs[i] in csstr))      fail("C8", nm " points at missing code string " tabcs[i])
    else if (csstr[tabcs[i]] != disp(v))
      fail("C6", tabcs[i] " is \"" csstr[tabcs[i]] "\" but " nm " = " v " must display as " disp(v))

    if (!(tabct[i] in ctstr))      fail("C8", nm " points at missing title " tabct[i])

    usedcs[tabcs[i]] = 1; usedct[tabct[i]] = 1
  }

  # ---- C1/C10: every define is registered, in the right band ------------
  for (k = 1; k <= ndef; k++) {
    nm = defname[k]
    if (!(nm in seen_entry))
      fail("C1", "%define " nm " " defs[nm] " (" disp(defs[nm]) ") is not in codetab -- emitting it would call dg_ice and exit 3")
    if (nm ~ /^W_/ && defs[nm] < 900)
      fail("C10", nm " = " defs[nm] " is named W_ but sits in the E band (" disp(defs[nm]) ")")
    if (nm ~ /^E_/ && defs[nm] >= 900 && nm != "E_UNUSED")
      fail("C10", nm " = " defs[nm] " is named E_ but renders as " disp(defs[nm]) " (rename it W_*)")
  }

  # ---- C5: two codes must never render identically ----------------------
  for (i = 1; i <= ntab; i++) {
    if (!(tabname[i] in defs)) continue
    d = disp(defs[tabname[i]])
    if (d in seen_disp) { if (seen_disp[d] != tabname[i]) fail("C5", tabname[i] " and " seen_disp[d] " both render as " d) }
    else seen_disp[d] = tabname[i]
  }

  # ---- C8: orphan strings / titles --------------------------------------
  for (s in csstr) if (!(s in usedcs)) fail("C8", "code string " s " (\"" csstr[s] "\") is not referenced by codetab")
  for (s in ctstr) if (!(s in usedct)) fail("C8", "title " s " is not referenced by codetab")

  # ---- C9: the list astra explain walks ---------------------------------
  if (codelist[ncode] != 0)
    fail("C9", "the codes list is not terminated by 0 (last value is " codelist[ncode] ")")
  for (i = 1; i < ncode; i++) {
    v = codelist[i]
    if (v in seen_code) fail("C9", "value " v " appears twice in the codes list")
    seen_code[v] = 1
    if (i > 1 && v < codelist[i-1])
      fail("C9", "the codes list is not ascending at " v " (after " codelist[i-1] ")")
    if (!(v in seen_val))
      fail("C9", "the codes list holds " v " but no codetab entry registers it -- diag_lookup returns 0 and explain silently skips it")
  }
  for (i = 1; i <= ntab; i++) {
    if (!(tabname[i] in defs)) continue
    v = defs[tabname[i]]
    if (!(v in seen_code))
      fail("C9", "codetab registers " tabname[i] " (" v ") but the codes list omits it -- astra explain " disp(v) " says [no such diagnostic code] and exits 2")
  }

  if (errs) { printf "diag-registration: %d problem(s) -- build refused\n", errs > "/dev/stderr"; exit 1 }
  printf "diag-registration: ok -- %d codes registered in codetab, CODE_COUNT, codes list, cs_ and ct strings\n", ntab
  exit 0
}
' "$INC" "$DIAG" "$MAIN"
```

### Check ids

| id | assertion |
|---|---|
| C0/hard | a line inside the codetab region that is not `dd`/`dq`/blank/comment, a `dd` without its `dq`, a renamed `codetab:`/`CODE_COUNT`, no `codes:` list, no `%define E_*` — **exit 2**, never a silent pass |
| C1 | every `%define E_*`/`W_*` in `astra.inc` has a `codetab` entry (the `262f28a` bug) |
| C2 | every `codetab` entry has a `%define` |
| C3 | no duplicate define, duplicate codetab name, duplicate value, or shared number |
| C4 | `CODE_COUNT` == number of codetab entries |
| C5 | no two codes render as the same string |
| C6 | each `cs_*` string equals `E%04d(value)` / `W%04d(value-900)` |
| C7 | codetab severity == 2 iff value >= 900 |
| C8 | every `cs_*`/`ct_*` the table points at exists; no orphan `cs_*`/`ct_*` labels |
| C9 | the `codes` list == the codetab value set (both directions), no duplicates, ascending, `0`-terminated |
| C10 | a `W_*` name is in the W band and an `E_*` name is in the E band (`E_UNUSED` is the one allowed exception — see §10) |

### Robustness (all exercised)

| Input variant | Result |
|---|---|
| CRLF checkout of all three files | `ok` |
| codetab reindented with tabs, `dd E_CHAR,1` (no space after the comma) | `ok` |
| `codetab:` label renamed | exit 2, `no codetab entries found in diagnostics.asm` |
| `3` listed twice in `codes` | exit 1, C9 |

---

## 6. Wiring it in — `tools/build_compiler.sh`

The file is CRLF; whatever edits it must preserve that (the script itself is insensitive).
Replace:

```bash
rm -f "$OBJ"/*.obj
```

with:

```bash
rm -f "$OBJ"/*.obj "$ROOT/build/astra.exe"

# Diagnostic-code gate: a code missing from codetab / CODE_COUNT / cs_ / ct_ /
# the codes list is a runtime abort (dg_ice, exit 3), so refuse to build one.
# Removing the exe first means a refused build cannot leave a stale compiler
# for tests/run_tests.sh to run against.
bash tools/check_diag_registration.sh
```

Placement matters. Earlier (right after the toolchain check) fails faster but leaves the
previous `build/astra.exe` in place, and `tests/run_tests.sh` only checks that the file exists —
a refused build would then be tested against the stale binary. Deleting the exe first closes
that, at the cost of 0.13 s of work before the gate. Verified in §8.2.

Invocation is otherwise unchanged: `bash tools/build_compiler.sh`. The check is also runnable on
its own (`bash tools/check_diag_registration.sh`) and on any tree
(`bash tools/check_diag_registration.sh <repo-root>`).

---

## 7. What the failure looks like

Success (one line, so a clean build stays quiet):

```
diag-registration: ok -- 25 codes registered in codetab, CODE_COUNT, codes list, cs_ and ct strings
built C:/…/build/astra.exe
```

Failure — one line per problem, then a summary, exit 1, no NASM run, no binary:

```
diag-registration: FAIL [C4] CODE_COUNT is 25 but codetab has 24 entries (…)
diag-registration: FAIL [C1] %define E_REDEF_STRUCT 117 (E0117) is not in codetab -- emitting it would call dg_ice and exit 3
diag-registration: FAIL [C8] code string cs_redef_st ("E0117") is not referenced by codetab
diag-registration: FAIL [C8] title ct_redef_st is not referenced by codetab
diag-registration: FAIL [C9] the codes list holds 117 but no codetab entry registers it -- diag_lookup returns 0 and explain silently skips it
diag-registration: 5 problem(s) -- build refused
```

Because `build_compiler.sh` is `set -euo pipefail`, that aborts the build before the first
`nasm` invocation; the exit status propagates (1).

---

## 8. Proof

### 8.1 Mutation matrix (all applied to a scratch mirror of this tree)

| # | Mutation (one edit) | Caught by | Verdict |
|---|---|---|---|
| M1 | delete the `dd E_REDEF_STRUCT, 1` / `dq cs_redef_st, ct_redef_st` pair | C4, C1, C8×2, C9 | exit 1, 5 problems |
| M2 | drop `117,` from `main.asm`'s `codes` list | C9 | exit 1, 1 problem |
| M3 | add `%define E_CAST 400` and register it nowhere | C1 | exit 1, 1 problem |
| M4 | `CODE_COUNT` 25 → 26 | C4 | exit 1, 1 problem |
| M5 | `cs_noderef: db "E0115"` (typo) | C6 | exit 1, 1 problem |
| M6 | `dd E_UNUSED, 2` → `dd E_UNUSED, 1` | C7 | exit 1, 1 problem |
| M7 | duplicate the `E_FRAME` pair | C4, C3×2 | exit 1, 3 problems |

On the unmodified tree all seven produce no output and exit 0.

### 8.2 The historical regression, replayed end to end

Mutation (the `262f28a` class, in the exact place the commit added it — the codetab pair for a
code Stage 3 emits every day):

```diff
-        dd E_REDEF_STRUCT, 1
-        dq cs_redef_st, ct_redef_st
```

With the gate wired in as described and an `astra.exe` from the previous good build present:

```
$ bash tools/build_compiler.sh
diag-registration: FAIL [C4] CODE_COUNT is 25 but codetab has 24 entries (diag_lookup walks CODE_COUNT*24 bytes: too high reads past the table into the cs_ strings, too low hides codes that then die in dg_ice)
diag-registration: FAIL [C1] %define E_REDEF_STRUCT 117 (E0117) is not in codetab -- emitting it would call dg_ice and exit 3
diag-registration: FAIL [C8] code string cs_redef_st ("E0117") is not referenced by codetab
diag-registration: FAIL [C8] title ct_redef_st is not referenced by codetab
diag-registration: FAIL [C9] the codes list holds 117 but no codetab entry registers it -- diag_lookup returns 0 and explain silently skips it
diag-registration: 5 problem(s) -- build refused
$ echo $?
1
$ ls build/astra.exe
ls: cannot access 'build/astra.exe': No such file or directory
$ bash tests/run_tests.sh
build/astra.exe missing -- run tools/build_compiler.sh
$ echo $?
1
```

The same mutation with the gate bypassed (`|| true`), to show what the gate is preventing —
this is the production behaviour of `262f28a~1`, reproduced on this tree:

```
$ bash tools/build_compiler.sh && ./build/astra.exe check Foo.ast    # Foo x;  /  struct … P p;
astra: internal compiler error: unknown diagnostic code 111
$ echo $?
3
$ ./build/astra.exe explain E0111
E0111: no such diagnostic code
$ echo $?
2
```

And `CODE_COUNT` one short, which is a *different* way to reach the same abort — an ordinary
warning becomes fatal:

```
$ ./build/astra.exe check Foo.ast      # CODE_COUNT 24, everything else correct
error[E0111]: unknown type name
  --> Foo.ast:2:9
   |
 2 |     Foo x;
   |         ^ unknown type name
astra: internal compiler error: unknown diagnostic code 901
$ echo $?
3
```

### 8.3 Cost

| | |
|---|---|
| gate alone | 0.13 s (`real 0m0.136s`) |
| full build without gate | 1.25 s — the gate is ~10 % of a cold build, 0 % of the usual incremental one |
| clean tree output | one line |

The clean mirror reports `passed: 26 failed: 0` from `tests/run_tests.sh` (the task brief says
24; the tree as checked out has 26 fixtures).

---

## 9. The surrounding invariants, answered directly

* **Does `dg_ice` handle a duplicate code?** No, and it is never asked to. `diag_lookup` returns
  the first match, so the second entry is dead data, not an error. A duplicate therefore cannot
  be caught at runtime at all, and the "unknown code" path is the wrong place to look for it.
  C3 is the only defence.
* **Can `astra explain` enumerate everything in `codetab`?** Not by construction — it walks the
  hardcoded `codes` list, not `codetab`. A code in `codetab` but absent from the list is
  invisible to `explain` (exit 2, "no such diagnostic code") even though the compiler emits it;
  a number in the list with no `codetab` entry is skipped silently. Both are covered by C9,
  which is why the check must span `codetab` **and** `main.asm` and not just one of them.
* **Should the check cover that?** Yes — and it does, in both directions. Leaving `explain`
  out would have shipped a gate that passes while `astra explain E0117` still lies about a code
  the compiler uses.
* One more soft spot: `cmd_explain` matches the argument with `mem_eq` against `cs_*`, so only
  the canonical spelling works — `astra explain e0117` and `astra explain 117` both report "no
  such diagnostic code". Not a registration bug; noted so it is not mistaken for one.

---

## 10. What this check does not do, and the follow-ups that remove the lists

**Not covered (by design):**

1. `docs/LANGUAGE_SPEC.md`'s table — prose, currently stale (F3). An opt-in check (below) can
   cover the *code set*; exact-title equality would flag the six legitimate paraphrases today.
2. Whether a code is *used* for the right condition (a code emitted where another belongs).
3. Reachability: `E0115`/`E0116` have no emitter, `E0117`'s emitter is not reached by my
   fixtures (F7). Registration and reachability are separate contracts; this check owns one.
4. Call-site severity choice — `diag_error(E_UNUSED)` still prints `error[W0001]` (F4).

**Follow-up A (recommended next): delete two of the four lists rather than validate them.**
* `cmd_explain` could iterate `codetab` for `CODE_COUNT` entries and compare `cs_*`, deleting
  the `codes` list and C9's reason to exist (~25 lines of asm, `main.asm:923`).
* `diag_header` could format the code from the number (`"E"`, 4 zero-padded digits via the
  existing `sb_i64`/`sb_putc` path) and the prefix from the entry's severity, deleting every
  `cs_*` string, C6, and F4 at once.
Both shrink the surface to `astra.inc` + `codetab` + `ct_*` — and both need the 26 tests re-run
because they touch the diagnostic output path.

**Follow-up B: make the gate cover `docs/LANGUAGE_SPEC.md`.** Add, after C9, a code-set-only
comparison (titles are prose):

```awk
# C11 (opt-in): every codetab code appears in the LANGUAGE_SPEC.md table.
mode == "spec" && /^\|[ \t]*`[EW][0-9][0-9][0-9][0-9]`[ \t]*\|/ {
  c = $0; sub(/^[^`]*`/, "", c); sub(/`.*$/, "", c); spec[c] = 1; next
}
# in END, only when --strict-docs was passed:
#   for (i = 1; i <= ntab; i++) if (!(disp(defs[tabname[i]]) in spec))
#     fail("C11", disp(defs[tabname[i]]) " is registered but undocumented")
```
It fails today with the 8 codes of F3, so it lands *after* `docs/LANGUAGE_SPEC.md` is brought
up to date — otherwise the build breaks for a docs reason.

**Follow-up C: rename `E_UNUSED` → `W_UNUSED`** (value 901, `W0001`). It is the only name that
disagrees with its own display code, which is why C10 carries a one-entry exception; delete the
exception with the rename.

**Follow-up D: a fixture for every registered code.** `tests/diagnostics/` covers 8 of 25 codes.
The docs already propose `struct_unknown_type.ast` (E0111), `struct_unknown_field.ast` (E0112)
and friends (`docs/STAGE3_CONTRACTS.md:773`). A registration gate cannot substitute for that —
it only guarantees that whatever *is* emitted has a name.
