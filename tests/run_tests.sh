#!/usr/bin/env bash
# Astra test runner.
#
#   tests/run/*.ast          compile + run; stdout compared with *.expected,
#                            stderr compared with *.expected_stderr when present
#   tests/runtime/*.ast      compile + run; exit code compared with *.exit,
#                            stdout with *.expected, stderr with *.expected_stderr
#   tests/diagnostics/*.ast  `check` must fail with the code named in
#                            *.expected_err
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

run_one() {
  local src="$1" exp="$2" name out rc err exp_err
  name="$(basename "$src" .ast)"
  out="$(timeout 60 "$ASTRA" run "$src" 2>"$tmp_err")"
  rc=$?
  out="$(printf '%s\n' "$out" | tail -n +2)"
  err="$(cat "$tmp_err")"

  if [ $rc -ne 0 ]; then
    echo "FAIL $name (exit $rc)"
    printf '%s\n' "$out" | head -5
    fail=$((fail+1))
    return
  fi
  if [ "$out" != "$(cat "$exp")" ]; then
    echo "FAIL $name (stdout mismatch)"
    diff <(printf '%s\n' "$out") "$exp" | head -10
    fail=$((fail+1))
    return
  fi
  exp_err="${src%.ast}.expected_stderr"
  if [ -f "$exp_err" ] && [ "$err" != "$(cat "$exp_err")" ]; then
    echo "FAIL $name (stderr mismatch)"
    diff <(printf '%s\n' "$err") "$exp_err" | head -10
    fail=$((fail+1))
    return
  fi
  pass=$((pass+1))
  [ $verbose -eq 1 ] && echo "ok   $name"
}

runtime_one() {
  local src="$1" name out rc err want exp_out exp_err
  name="$(basename "$src" .ast)"
  want="$(cat "${src%.ast}.exit")"
  out="$(timeout 60 "$ASTRA" run "$src" 2>"$tmp_err")"
  rc=$?
  out="$(printf '%s\n' "$out" | tail -n +2)"
  err="$(cat "$tmp_err")"

  if [ "$rc" != "$want" ]; then
    echo "FAIL runtime/$name (exit $rc, expected $want)"
    fail=$((fail+1))
    return
  fi
  exp_out="${src%.ast}.expected"
  if [ -f "$exp_out" ] && [ "$out" != "$(cat "$exp_out")" ]; then
    echo "FAIL runtime/$name (stdout mismatch)"
    diff <(printf '%s\n' "$out") "$exp_out" | head -10
    fail=$((fail+1))
    return
  fi
  exp_err="${src%.ast}.expected_stderr"
  if [ -f "$exp_err" ] && [ "$err" != "$(cat "$exp_err")" ]; then
    echo "FAIL runtime/$name (stderr mismatch)"
    diff <(printf '%s\n' "$err") "$exp_err" | head -10
    fail=$((fail+1))
    return
  fi
  pass=$((pass+1))
  [ $verbose -eq 1 ] && echo "ok   runtime/$name"
}

diag_one() {
  local src="$1" exp="$2" name out rc want
  name="$(basename "$src" .ast)"
  want="$(head -1 "$exp")"
  out="$(timeout 60 "$ASTRA" check "$src" 2>&1)"
  rc=$?
  if [ $rc -eq 1 ] && printf '%s\n' "$out" | grep -qF "$want"; then
    pass=$((pass+1))
    [ $verbose -eq 1 ] && echo "ok   diag/$name"
  else
    echo "FAIL diag/$name (exit $rc, expected $want)"
    printf '%s\n' "$out" | head -6
    fail=$((fail+1))
  fi
}

echo "== run tests =="
for src in tests/run/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected"
  [ -f "$exp" ] && run_one "$src" "$exp"
done

echo "== runtime tests =="
for src in tests/runtime/*.ast; do
  [ -e "$src" ] || continue
  [ -f "${src%.ast}.exit" ] && runtime_one "$src"
done

echo "== warnings =="
for src in tests/warnings/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_warn"
  [ -f "$exp" ] || continue
  name="$(basename "$src" .ast)"
  want="$(head -1 "$exp")"
  out="$(timeout 60 "$ASTRA" check "$src" 2>&1)"
  rc=$?
  if [ $rc -eq 0 ] && printf '%s
' "$out" | grep -qF "$want"; then
    pass=$((pass+1))
    [ $verbose -eq 1 ] && echo "ok   warn/$name"
  else
    echo "FAIL warn/$name (exit $rc, expected $want)"
    printf '%s
' "$out" | head -6
    fail=$((fail+1))
  fi
done

echo "== diagnostics =="
for src in tests/diagnostics/*.ast; do
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_err"
  [ -f "$exp" ] && diag_one "$src" "$exp"
done

rm -f "$tmp_err"
echo
echo "passed: $pass   failed: $fail"
[ $fail -eq 0 ] || exit 1
