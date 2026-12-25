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
  if (line ~ /^[ \t]*dd[ \t]+[EW]_/) {
    if (want_dq) hard("codetab entry " pend " has no dq code-string/title line")
    sub(/^[ \t]*dd[ \t]+/, "", line); gsub(/[ \t]/, "", line)
    n = split(line, a, ",")
    if (n != 2 || a[1] !~ /^[EW]_/ || a[2] !~ /^[0-9]+$/) next_line = 1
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
