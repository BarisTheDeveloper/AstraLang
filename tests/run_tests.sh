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

echo
echo "passed: $pass   failed: $fail"
[ $fail -eq 0 ] || exit 1
