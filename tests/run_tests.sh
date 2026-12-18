#!/usr/bin/env bash
# Astra test runner.
#
#   tests/run/*.ast          compile + run; stdout compared with *.expected,
#                            stderr compared with *.expected_stderr when present
#   tests/runtime/*.ast      compile + run; exit code compared with *.exit,
#                            stdout with *.expected, stderr with *.expected_stderr
#   tests/warnings/*.ast     `check` must exit 0 and emit *.expected_warn
#   tests/lifetime/pos|neg   pointer lifetime: run tests / diagnostics
#   tests/diagnostics/*.ast  `check` must exit 1 and emit the code in *.expected_err
#
# A .ast file without its marker file is a FAILURE, not a silent skip: a
# typo'd marker must never turn the suite green.
#
# Line endings are normalised (a CRLF checkout must not fail every fixture).
#
# Usage: bash tests/run_tests.sh [--verbose]
set -u
cd "$(dirname "$0")/.." || exit 1

ASTRA="build/astra.exe"
[ -x "$ASTRA" ] || { echo "build/astra.exe missing -- run tools/build_compiler.sh"; exit 1; }

pass=0
fail=0
verbose=0
[ "${1:-}" = "--verbose" ] && verbose=1

tmp_err="$(mktemp)"
trap 'rm -f "$tmp_err"' EXIT

# strip CR from a string in a variable (portable, no tr quoting traps)
strip_cr() { printf '%s' "$1" | tr -d '\015'; }

note() { [ $verbose -eq 1 ] && echo "ok   $1"; return 0; }

run_one() {
  local src="$1" exp="$2" name out rc err exp_err exp_txt
  name="$(basename "$src" .ast)"
  out="$(timeout 60 "$ASTRA" run "$src" 2>"$tmp_err")"
  rc=$?
  out="$(strip_cr "$(printf '%s\n' "$out" | tail -n +2)")"
  err="$(strip_cr "$(cat "$tmp_err")")"

  if [ $rc -ne 0 ]; then
    echo "FAIL $name (exit $rc)"
    printf '%s\n' "$out" | head -5
    fail=$((fail+1)); return
  fi
  exp_txt="$(strip_cr "$(cat "$exp")")"
  if [ "$out" != "$exp_txt" ]; then
    echo "FAIL $name (stdout mismatch)"
    diff <(printf '%s\n' "$out") <(printf '%s\n' "$exp_txt") | head -10
    fail=$((fail+1)); return
  fi
  exp_err="${src%.ast}.expected_stderr"
  if [ -f "$exp_err" ]; then
    if [ "$err" != "$(strip_cr "$(cat "$exp_err")")" ]; then
      echo "FAIL $name (stderr mismatch)"
      diff <(printf '%s\n' "$err") <(strip_cr "$(cat "$exp_err")") | head -10
      fail=$((fail+1)); return
    fi
  elif [ -n "$err" ]; then
    # unexpected stderr is a failure, not something we quietly ignore
    echo "FAIL $name (unexpected stderr)"
    printf '%s\n' "$err" | head -5
    fail=$((fail+1)); return
  fi
  pass=$((pass+1)); note "$name"
}

runtime_one() {
  local src="$1" name out rc err want exp_out exp_err
  name="$(basename "$src" .ast)"
  want="$(strip_cr "$(cat "${src%.ast}.exit")")"
  out="$(timeout 60 "$ASTRA" run "$src" 2>"$tmp_err")"
  rc=$?
  out="$(strip_cr "$(printf '%s\n' "$out" | tail -n +2)")"
  err="$(strip_cr "$(cat "$tmp_err")")"

  if [ "$rc" != "$want" ]; then
    echo "FAIL runtime/$name (exit $rc, expected $want)"
    fail=$((fail+1)); return
  fi
  exp_out="${src%.ast}.expected"
  if [ -f "$exp_out" ] && [ "$out" != "$(strip_cr "$(cat "$exp_out")")" ]; then
    echo "FAIL runtime/$name (stdout mismatch)"
    diff <(printf '%s\n' "$out") <(strip_cr "$(cat "$exp_out")") | head -10
    fail=$((fail+1)); return
  fi
  exp_err="${src%.ast}.expected_stderr"
  if [ -f "$exp_err" ] && [ "$err" != "$(strip_cr "$(cat "$exp_err")")" ]; then
    echo "FAIL runtime/$name (stderr mismatch)"
    diff <(printf '%s\n' "$err") <(strip_cr "$(cat "$exp_err")") | head -10
    fail=$((fail+1)); return
  fi
  pass=$((pass+1)); note "runtime/$name"
}

diag_one() {
  local src="$1" exp="$2" name out rc want
  name="$(basename "$src" .ast)"
  want="$(strip_cr "$(head -1 "$exp")")"
  out="$(timeout 60 "$ASTRA" check "$src" 2>&1)"
  rc=$?

  if [ $rc -eq 1 ] && printf '%s\n' "$out" | grep -qF "$want"; then
    # when a full first-error block is recorded, compare it exactly
    local full="${src%.ast}.expected_err_full"
    if [ -f "$full" ]; then
      local got
      got="$(printf '%s\n' "$out" | head -4 | strip_cr "$(cat)")"
      if [ "$got" != "$(strip_cr "$(cat "$full")")" ]; then
        echo "FAIL diag/$name (error block mismatch)"
        diff <(printf '%s\n' "$got") <(strip_cr "$(cat "$full")") | head -10
        fail=$((fail+1)); return
      fi
    fi
    pass=$((pass+1)); note "diag/$name"

    # Codegen must never run after a semantic error: `build` has to fail and
    # must not leave an executable behind. This is the regression test for the
    # fail-open diagnostics hole.
    local exe="build/$name.exe"
    rm -f "$exe"
    if timeout 60 "$ASTRA" build "$src" >/dev/null 2>&1; then
      echo "FAIL diag/$name (build succeeded despite errors)"
      fail=$((fail+1)); return
    fi
    if [ -f "$exe" ]; then
      echo "FAIL diag/$name (executable produced despite errors)"
      rm -f "$exe"
      fail=$((fail+1)); return
    fi
  else
    echo "FAIL diag/$name (exit $rc, expected '$want')"
    printf '%s\n' "$out" | head -6
    fail=$((fail+1))
  fi
}

warn_one() {
  local src="$1" exp="$2" name out rc want
  name="$(basename "$src" .ast)"
  want="$(strip_cr "$(head -1 "$exp")")"
  out="$(timeout 60 "$ASTRA" check "$src" 2>&1)"
  rc=$?
  if [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -qF "$want"; then
    pass=$((pass+1)); note "warn/$name"
  else
    echo "FAIL warn/$name (exit $rc, expected '$want')"
    printf '%s\n' "$out" | head -6
    fail=$((fail+1))
  fi
}

echo "== run tests =="
for src in tests/run/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected"
  if [ ! -f "$exp" ]; then
    echo "FAIL $(basename "$src" .ast) (missing $(basename "$exp"))"
    fail=$((fail+1)); continue
  fi
  run_one "$src" "$exp"
done

echo "== runtime tests =="
for src in tests/runtime/*.ast; do
  [ -e "$src" ] || continue
  if [ ! -f "${src%.ast}.exit" ]; then
    echo "FAIL runtime/$(basename "$src" .ast) (missing .exit marker)"
    fail=$((fail+1)); continue
  fi
  runtime_one "$src"
done

echo "== warnings =="
for src in tests/warnings/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_warn"
  if [ ! -f "$exp" ]; then
    echo "FAIL warn/$(basename "$src" .ast) (missing .expected_warn marker)"
    fail=$((fail+1)); continue
  fi
  warn_one "$src" "$exp"
done

echo "== diagnostics =="
for src in tests/diagnostics/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_err"
  if [ ! -f "$exp" ]; then
    echo "FAIL diag/$(basename "$src" .ast) (missing .expected_err marker)"
    fail=$((fail+1)); continue
  fi
  diag_one "$src" "$exp"
done

echo "== lifetime (positive: build, run, compare) =="
for src in tests/lifetime/pos/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected"
  if [ ! -f "$exp" ]; then
    echo "FAIL lifetime/pos/$(basename "$src" .ast) (missing .expected)"
    fail=$((fail+1)); continue
  fi
  run_one "$src" "$exp"
done

echo "== lifetime (negative: diagnostic, location, exit 1, no exe) =="
for src in tests/lifetime/neg/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_err"
  if [ ! -f "$exp" ]; then
    echo "FAIL lifetime/neg/$(basename "$src" .ast) (missing .expected_err marker)"
    fail=$((fail+1)); continue
  fi
  diag_one "$src" "$exp"
done

# ---------------------------------------------------------------------------
# Generated limit tests: sources are built at test time (never committed) so
# that chains of hundreds of operators and ~1 MB inputs stay out of the repo.
# ---------------------------------------------------------------------------
gen_flat() {   # gen_flat N -> `Int r = a + a + ... + a;` (N terms), a = 3
  local n="$1" e
  e="$(yes a | head -n "$n" | paste -sd+ - | sed 's/+/ + /g')"
  printf '#use std.io\nprocess main() -> Void { Int a = 3; Int r = %s; io.println(r); }\n' "$e"
}
gen_nest() {   # gen_nest CALLS INDEXES -> 64-deep calls inside index chains (4*calls + 2*indexes temps)
  local c="$1" x="$2" e="a" i
  for ((i=0;i<c;i++)); do e="f(a, v[a + $e])"; done
  for ((i=0;i<x;i++)); do e="v[a + $e]"; done
  printf '#use std.io\nprocess f(Int a, Int b) -> Int { return a + b; }\nprocess main() -> Void { Int[4] v; Int a = 0; Int r = %s; io.println(r); }\n' "$e"
}
gen_stmts() {  # gen_stmts N -> N statements `a = a + 1;` (a starts at 1)
  printf '#use std.io\nprocess main() -> Void {\n Int a = 1;\n'
  yes ' a = a + 1;' | head -n "$1"
  printf ' io.println(a);\n}\n'
}

gen_run() {    # gen_run NAME EXPECTED_STDOUT -- source on stdin; must build + run to that output
  local name="gen_$1" want="$2" src out
  src="build/$name.ast"; cat > "$src"
  out="$(timeout 120 "$ASTRA" run "$src" 2>"$tmp_err")"; local rc=$?
  out="$(strip_cr "$(printf '%s\n' "$out" | tail -n +2)")"
  if [ $rc -eq 0 ] && [ "$out" = "$want" ] && [ ! -s "$tmp_err" ]; then
    pass=$((pass+1)); note "gen/$name"
  else
    echo "FAIL gen/$name (exit $rc, got '$out', expected '$want')"; fail=$((fail+1))
  fi
  rm -f "build/$name".*
}

gen_reject() { # gen_reject NAME WANT_SUBSTRING SPANNED(1/0) -- source on stdin; check AND build must reject it
  local name="gen_$1" want="$2" spanned="$3" src out rc
  src="build/$name.ast"; cat > "$src"
  for mode in check build; do
    rm -f "build/$name.exe"
    out="$(timeout 120 "$ASTRA" $mode "$src" 2>&1)"; rc=$?
    if [ $rc -ne 1 ] || ! printf '%s\n' "$out" | grep -qF "$want"; then
      echo "FAIL gen/$name ($mode: exit $rc, expected 1 with '$want')"
      printf '%s\n' "$out" | head -3 | cut -c1-120; fail=$((fail+1)); rm -f "build/$name".*; return
    fi
    if [ "$spanned" = 1 ] && ! printf '%s\n' "$out" | grep -qF -- '-->'; then
      echo "FAIL gen/$name ($mode: diagnostic has no source location)"; fail=$((fail+1)); rm -f "build/$name".*; return
    fi
    if [ -f "build/$name.exe" ]; then
      echo "FAIL gen/$name ($mode left an executable)"; fail=$((fail+1)); rm -f "build/$name".*; return
    fi
  done
  pass=$((pass+1)); note "gen/$name"
  rm -f "build/$name".*
}

gen_accept() { # gen_accept NAME -- source on stdin; check AND build must both succeed
  local name="gen_$1" src rc1 rc2
  src="build/$name.ast"; cat > "$src"
  timeout 120 "$ASTRA" check "$src" >/dev/null 2>&1; rc1=$?
  timeout 120 "$ASTRA" build "$src" >/dev/null 2>&1; rc2=$?
  if [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ]; then pass=$((pass+1)); note "gen/$name"
  else echo "FAIL gen/$name (check exit $rc1, build exit $rc2)"; fail=$((fail+1)); fi
  rm -f "build/$name".*
}

echo "== generated limit tests =="
# flat left-deep chains need O(1) temporaries; the limit is the 1000-level tree depth
for n in 100 256 444 445 446 512 997; do gen_run "flat_$n" "$((3*n))" < <(gen_flat $n); done
gen_reject flat_998 "compiler limit exceeded" 1 < <(gen_flat 998)
# pending operands (calls x4, indexes x2 ...) are bounded by the 444 frame temporaries
gen_accept nest_ok < <(gen_nest 40 40)
gen_reject nest_over "compiler limit exceeded" 1 < <(gen_nest 64 40)
# arena: ~50k statements fit and run; ~1.1 MB of source exhausts the 128 MB arena
gen_run stmts_50000 "50001" < <(gen_stmts 50000)
gen_reject stmts_100000 "128 MB working memory" 0 < <(gen_stmts 100000)

echo
echo "passed: $pass   failed: $fail"
[ $fail -eq 0 ] || exit 1
