#!/usr/bin/env bash
# Astra test runner.
#
#   tests/run/*.ast          compile + run; stdout compared with *.expected,
#                            stderr compared with *.expected_stderr when present
#   tests/runtime/*.ast      compile + run; exit code compared with *.exit,
#                            stdout with *.expected, stderr with *.expected_stderr
#   tests/warnings/*.ast     `check` must exit 0 and emit *.expected_warn
#   tests/lifetime/pos|neg   pointer lifetime: run tests / diagnostics
#   tests/modules/run|diag   programs of several files (the others are in lib/):
#                            run tests / diagnostics
#   tests/std/, std/runtime  the standard library: run / runtime tests
#   tests/diagnostics/*.ast  `check` must exit 1 and emit the code in *.expected_err
#
# A .ast file without its marker file is a FAILURE, not a silent skip: a
# typo'd marker must never turn the suite green.
#
# Line endings are normalised (a CRLF checkout must not fail every fixture).
#
# Usage: bash tests/run_tests.sh [--verbose]
# SECTIONS and SHARD select a part of the suite for tools/run_tests_parallel.sh,
# which runs every part and adds the results up; without them everything runs.
#   SECTIONS  of: fixtures limits ir irbackend cli self-boot self-exec
#             self-noopt self-diag self-stage1 self-stage1-diag self-stress
#             self-checks self-build self-packages self-lsp
#   SHARD=k/n every n-th test, or group of tests that belong together, from the k-th
#             (0-based), of the sections fixtures, irbackend, self-exec, self-noopt,
#             self-stage1, self-checks and self-build; the scripts they call read it too
set -u
cd "$(dirname "$0")/.." || exit 1

ASTRA="build/astra.exe"
[ -x "$ASTRA" ] || { echo "build/astra.exe missing -- run tools/build_compiler.sh"; exit 1; }

pass=0
fail=0
verbose=0
[ "${1:-}" = "--verbose" ] && verbose=1

want() { [ -z "${SECTIONS:-}" ] && return 0; case " $SECTIONS " in *" $1 "*) return 0 ;; esac; return 1; }
shard_i=0
mine() { # true for what belongs to this shard
  [ -z "${SHARD:-}" ] && return 0
  shard_i=$((shard_i + 1)); [ $(( (shard_i - 1) % ${SHARD#*/} )) -eq ${SHARD%/*} ]
}

tmp_err="$(mktemp)"
trap 'rm -f "$tmp_err"' EXIT

# strip CR from a string in a variable (portable, no tr quoting traps)
strip_cr() { printf '%s' "$1" | tr -d '\015'; }

note() { [ $verbose -eq 1 ] && echo "ok   $1"; return 0; }

# Fixtures in different directories may share a file name, and build/ refuses to
# hand one source's output to another. The suite builds them one after another,
# so it drops the ownership record of a name before building it.
disown() { rm -f "build/$(basename "$1" .ast).owner"; }

run_one() {
  local src="$1" exp="$2" name out rc err exp_err exp_txt
  name="$(basename "$src" .ast)"
  disown "$src"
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
  disown "$src"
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
    # optional: the whole output, exactly (every error and warning, in order)
    local whole="${src%.ast}.expected_out_full"
    if [ -f "$whole" ] && [ "$(strip_cr "$out")" != "$(strip_cr "$(cat "$whole")")" ]; then
      echo "FAIL diag/$name (output differs from $(basename "$whole"))"
      diff <(strip_cr "$out") <(strip_cr "$(cat "$whole")") | head -10
      fail=$((fail+1)); return
    fi
    pass=$((pass+1)); note "diag/$name"

    # Codegen must never run after a semantic error: `build` has to fail and
    # must not leave an executable behind. This is the regression test for the
    # fail-open diagnostics hole.
    local exe="build/$name.exe"
    rm -f "$exe"
    disown "$src"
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

warn_runs() { # `astra run` of a program with warnings: its output, after "built ..."
  local out rc
  disown "$1"
  out="$(timeout 60 "$ASTRA" run "$1" 2>"$tmp_err")"; rc=$?
  out="$(strip_cr "$(printf '%s\n' "$out" | sed '1,/^built /d')")"
  if [ $rc -ne 0 ] || [ -s "$tmp_err" ] || [ "$out" != "$(strip_cr "$(cat "$2")")" ]; then
    echo "FAIL warn/$(basename "$1" .ast) (run: exit $rc, or other output)"
    diff <(printf '%s\n' "$out") <(strip_cr "$(cat "$2")") | head -10
    return 1
  fi
}

warn_one() {
  local src="$1" exp="$2" name out rc want
  name="$(basename "$src" .ast)"
  want="$(strip_cr "$(head -1 "$exp")")"
  out="$(timeout 60 "$ASTRA" check "$src" 2>&1)"
  rc=$?
  full="${src%.ast}.expected_warn_full"       # optional: the whole output, exactly
  if [ $rc -eq 0 ] && [ -f "$full" ] && [ "$(strip_cr "$out")" != "$(strip_cr "$(cat "$full")")" ]; then
    echo "FAIL warn/$name (output differs from $(basename "$full"))"
    printf '%s\n' "$out" | head -8
    fail=$((fail+1))
  elif [ $rc -eq 0 ] && [ -f "${src%.ast}.expected" ] && ! warn_runs "$src" "${src%.ast}.expected"; then
    fail=$((fail+1))
  elif [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -qF "$want"; then
    pass=$((pass+1)); note "warn/$name"
  else
    echo "FAIL warn/$name (exit $rc, expected '$want')"
    printf '%s\n' "$out" | head -6
    fail=$((fail+1))
  fi
}

if want fixtures; then
echo "== run tests =="
for src in tests/run/*.ast tests/modules/run/*.ast tests/std/*.ast; do
  mine || continue
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected"
  if [ ! -f "$exp" ]; then
    echo "FAIL $(basename "$src" .ast) (missing $(basename "$exp"))"
    fail=$((fail+1)); continue
  fi
  run_one "$src" "$exp"
done

echo "== runtime tests =="
for src in tests/runtime/*.ast tests/std/runtime/*.ast; do
  mine || continue
  [ -e "$src" ] || continue
  if [ ! -f "${src%.ast}.exit" ]; then
    echo "FAIL runtime/$(basename "$src" .ast) (missing .exit marker)"
    fail=$((fail+1)); continue
  fi
  runtime_one "$src"
done

echo "== warnings =="
for src in tests/warnings/*.ast; do
  mine || continue
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_warn"
  if [ ! -f "$exp" ]; then
    echo "FAIL warn/$(basename "$src" .ast) (missing .expected_warn marker)"
    fail=$((fail+1)); continue
  fi
  warn_one "$src" "$exp"
done

echo "== diagnostics =="
for src in tests/diagnostics/*.ast tests/modules/diag/*.ast; do
  mine || continue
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
  mine || continue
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
  mine || continue
  [ -e "$src" ] || continue
  exp="${src%.ast}.expected_err"
  if [ ! -f "$exp" ]; then
    echo "FAIL lifetime/neg/$(basename "$src" .ast) (missing .expected_err marker)"
    fail=$((fail+1)); continue
  fi
  diag_one "$src" "$exp"
done

fi  # fixtures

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
  local name="gen_$1" want="$2" spanned="$3" flag="${4:-}" src out rc
  src="build/$name.ast"; cat > "$src"
  for mode in check build; do
    rm -f "build/$name.exe"
    out="$(timeout 120 "$ASTRA" $mode $flag "$src" 2>&1)"; rc=$?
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

if want limits; then
echo "== generated limit tests =="
# flat left-deep chains need O(1) temporaries; the limit is the 1000-level tree depth
for n in 100 256 444 445 446 512 997; do gen_run "flat_$n" "$((3*n))" < <(gen_flat $n); done
gen_reject flat_998 "compiler limit exceeded" 1 < <(gen_flat 998)
# pending operands (calls x4, indexes x2 ...) are bounded by the 444 frame temporaries
gen_accept nest_ok < <(gen_nest 40 40)
# those temporaries are a limit of the AST backend only; the IR backend has none
gen_reject nest_over_ast "compiler limit exceeded" 1 --ast < <(gen_nest 64 40)
gen_run nest_over "0" < <(gen_nest 64 40)
# arena: ~50k statements fit and run; ~1.1 MB of source exhausts the 128 MB arena
gen_run stmts_50000 "50001" < <(gen_stmts 50000)
gen_reject stmts_100000 "128 MB working memory" 0 < <(gen_stmts 100000)

# modules: a chain of files, each importing the next, and many imports in one
gen_chain() {  # gen_chain N -- N modules besides the main file (which goes to stdout)
  local n=$1 i d=build/gen_chain
  rm -rf "$d"; mkdir -p "$d"
  for ((i = 1; i < n; i++)); do
    printf '#use "m%d.ast"\npub process f%d() -> Int { return 1 + m%d.f%d(); }\n' $((i+1)) $i $((i+1)) $((i+1)) > "$d/m$i.ast"
  done
  printf 'pub process f%d() -> Int { return 1; }\n' "$n" > "$d/m$n.ast"
  printf '#use "gen_chain/m1.ast"\nprocess main() -> Int { io.println(m1.f1()); return 0; }\n'
}
gen_imports() { # gen_imports N -- one module, imported N times
  mkdir -p build/gen_chain; printf 'pub process f() -> Int { return 7; }\n' > build/gen_chain/leaf.ast
  yes '#use "gen_chain/leaf.ast"' | head -n "$1"
  printf 'process main() -> Int { io.println(leaf.f()); return 0; }\n'
}
gen_run modules_249 "249" < <(gen_chain 249)
gen_reject modules_250 "more than 250 modules in one program" 1 < <(gen_chain 250)
gen_run imports_4095 "7" < <(gen_imports 4095)
gen_reject imports_4096 "more than 4095 imports in one program" 1 < <(gen_imports 4096)
rm -rf build/gen_chain

fi  # limits

# ---------------------------------------------------------------------------
# CLI limits and file names. Sources are generated under build/cli_tmp/; every
# output is build/cli_*, and both are removed afterwards.
# ---------------------------------------------------------------------------
# typed IR (not part of astra.exe): build its test driver afresh and count one
# result per case; the whole output must match, so a crash cannot pass
if want ir; then
echo "== ir =="
if bash tools/build_ir_test.sh >"$tmp_err" 2>&1; then
  ir_out="$(timeout 120 build/ir/ir_test.exe)"; ir_rc=$?
  ir_out="$(strip_cr "$ir_out")"
  ir_exp="$(strip_cr "$(cat tests/ir/ir_test.expected)")"
  while read -r ir_status ir_name; do
    [ "$ir_status" = ok ] || continue
    if printf '%s\n' "$ir_out" | grep -qx "ok $ir_name"; then
      pass=$((pass+1)); note "ir/$ir_name"
    else
      echo "FAIL ir/$ir_name"; fail=$((fail+1))
    fi
  done <<< "$ir_exp"
  if [ $ir_rc -ne 0 ] || [ "$ir_out" != "$ir_exp" ]; then
    echo "FAIL ir/output (exit $ir_rc)"; fail=$((fail+1))
    diff <(printf '%s\n' "$ir_out") <(printf '%s\n' "$ir_exp") | head -10
  fi
else
  echo "FAIL ir/build"; head -10 "$tmp_err"; fail=$((fail+1))
fi

echo "== irlower =="
if bash tools/build_irlower_test.sh >"$tmp_err" 2>&1; then
  # one result: run the driver on the given arguments, compare with a file.
  # Exit 2 is accepted only where the expected output ends in frontend-error.
  run_low() {
    local n="$1" exp="$2" out rc want
    shift 2
    if [ ! -f "$exp" ]; then
      echo "FAIL $n (no .expected)"; fail=$((fail+1)); return
    fi
    out="$(timeout 60 build/irlower/lower_test.exe "$@" 2>&1)"; rc=$?
    out="$(strip_cr "$out")"; want="$(strip_cr "$(cat "$exp")")"
    if [ "$out" = "$want" ] && { [ $rc -eq 0 ] || { [ $rc -eq 2 ] && [ "${want##*$'\n'}" = frontend-error ]; }; }; then
      pass=$((pass+1)); note "$n"
    else
      echo "FAIL $n (exit $rc)"; fail=$((fail+1))
      diff <(printf '%s\n' "$out") <(printf '%s\n' "$want") | head -10
    fi
  }
  for src in tests/irlower/*.ast; do
    run_low "irlower/$(basename "$src" .ast)" "${src%.ast}.expected" "$src"
  done
  # the generated source the sequence tests use as the input that fails
  low_gen="build/irlower/gen_locals.ast"
  { printf 'process main() -> Int {\n    Bool b = true;\n'; printf '    Int _v%d;\n' $(seq 8188); printf '    b = b && b;\n%.0s' $(seq 8); printf '    return 0;\n}\n'; } > "$low_gen"
  echo "error builder-limit at 8194:9" > build/irlower/gen_locals.expected
  # the optimiser: its output IR for each pass, validated (lower_test --opt verifies it)
  for src in tests/iropt/*.ast; do
    run_low "iropt/$(basename "$src" .ast)" "${src%.ast}.expected" --opt "$src"
  done
  # several files in one process, or a flag
  for cmd in tests/irlower/*.cmd; do
    run_low "irlower/$(basename "$cmd" .cmd)" "${cmd%.cmd}.expected" $(strip_cr "$(cat "$cmd")")
  done
  # IR table limits reached by real source: 65536 constants, 65536 blocks
  low_gen="build/irlower/gen_consts.ast"
  { printf 'process main() -> Int {\n    Int x = 0;\n'; printf '    x = 1;\n%.0s' $(seq 66000); printf '    return x;\n}\n'; } > "$low_gen"
  echo "error builder-limit at 65537:5" > build/irlower/gen_consts.expected
  run_low irlower/const-limit build/irlower/gen_consts.expected --capc=65536 "$low_gen"
  low_gen="build/irlower/gen_blocks.ast"
  { printf 'process main() -> Int {\n    Int x = 0;\n'; printf '    if (x == 1) { }\n%.0s' $(seq 33000); printf '    return x;\n}\n'; } > "$low_gen"
  echo "error builder-limit at 32770:5" > build/irlower/gen_blocks.expected
  run_low irlower/block-limit build/irlower/gen_blocks.expected --capb=65536 "$low_gen"
  run_low irlower/locals-limit build/irlower/gen_locals.expected --capl=8192 build/irlower/gen_locals.ast
  # the deepest nesting the front end accepts must still lower
  for deep in paren right elif; do
    low_gen="build/irlower/gen_deep_$deep.ast"
    { printf 'process main() -> Int {\n    Int x = 1;\n'
      case $deep in
        paren) printf '    x = '; printf '(%.0s' $(seq 180); printf x; printf ' + x)%.0s' $(seq 180); printf ';\n' ;;
        right) printf '    x = '; printf 'x + (%.0s' $(seq 180); printf x; printf ')%.0s' $(seq 180); printf ';\n' ;;
        elif) printf '    if (x == 1) { }'; printf ' else if (x == 1) { }%.0s' $(seq 180); echo ;;
      esac
      printf '    return 0;\n}\n'; } > "$low_gen"
    if timeout 60 build/irlower/lower_test.exe "$low_gen" >/dev/null 2>&1; then pass=$((pass+1))
    else echo "FAIL irlower/deep-$deep"; fail=$((fail+1)); fi
  done
else
  echo "FAIL irlower/build"; head -10 "$tmp_err"; fail=$((fail+1))
fi

fi  # ir

if want irbackend; then
echo "== ir backend =="
# every executable fixture through `astra build --ir`, debug and release (the
# tests/irrun programs on both backends); tools/run_ir_tests.sh runs them in parallel
for irmode in "" --no-opt --ast; do
  ir_out="$(bash tools/run_ir_tests.sh $irmode 2>&1)"
  printf '%s\n' "$ir_out" | grep '^FAIL' 
  ir_p=$(printf '%s\n' "$ir_out" | sed -n 's/^passed: \([0-9]*\) .*/\1/p')
  ir_f=$(printf '%s\n' "$ir_out" | sed -n 's/.*failed: \([0-9]*\)$/\1/p')
  if [ -z "$ir_p" ] || [ -z "$ir_f" ]; then echo "FAIL ir/runner ($irmode)"; fail=$((fail+1)); else pass=$((pass+ir_p)); fail=$((fail+ir_f)); fi
done

fi  # irbackend

if want cli; then
echo "== cli =="
CLI=build/cli_tmp
cli_clean() { rm -rf "$CLI"; rm -f build/cli_*; }
cli_clean
mkdir -p "$CLI/dir with space"
trap 'rm -f "$tmp_err"; cli_clean' EXIT

hello() { printf 'process main() -> Void { io.println("%s"); }\n' "$2" > "$1"; }
flags() { local i; for ((i=0;i<$1;i++)); do printf -- '--j%d ' "$i"; done; }

# cli NAME WANT_EXIT WANT_SUBSTRING -- args...   (empty substring: exit code only)
cli() {
  local name="cli_$1" code="$2" want="$3" out rc
  shift 4
  out="$(timeout 120 "$ASTRA" "$@" 2>&1)"; rc=$?
  if [ $rc -eq "$code" ] && { [ -z "$want" ] || printf '%s\n' "$out" | grep -qF -- "$want"; }; then
    pass=$((pass+1)); note "cli/$name"
  else
    echo "FAIL cli/$name (exit $rc, expected $code with '$want')"
    printf '%s\n' "$out" | tail -3 | cut -c1-160; fail=$((fail+1))
  fi
}
# cli_true NAME command... -- a passing command is a passing test
cli_true() {
  local name="$1"; shift
  if "$@"; then pass=$((pass+1)); note "cli/$name"
  else echo "FAIL cli/$name"; fail=$((fail+1)); fi
}
absent() { local f; for f in "$@"; do [ ! -e "$f" ] || return 1; done; }
size_of() { wc -c < "$1" | tr -d ' '; }

hello "$CLI/cli_ok.ast" ok
# argument count: at most 64 after the program name
cli args_0 2 "usage:" --
cli args_1 0 "astra 0.1.0" -- version
cli args_typical 0 "ok: " -- check "$CLI/cli_ok.ast"
cli args_64 0 "ok: " -- check $(flags 62) "$CLI/cli_ok.ast"
cli args_65 2 "too many arguments (max 64)" -- check $(flags 63) "$CLI/cli_ok.ast"
cli args_300 2 "too many arguments (max 64)" -- check $(flags 298) "$CLI/cli_ok.ast"
cli args_65_build 2 "too many arguments (max 64)" -- build "$CLI/cli_ok.ast" $(flags 63)
cli_true args_65_nothing_built absent build/cli_ok.exe build/cli_ok.asm build/cli_ok.obj

# a flag in the 64th position is still honoured (release objects carry no debug info)
cli mode_debug 0 "built " -- build "$CLI/cli_ok.ast"
dbg_size="$(size_of build/cli_ok.obj)"
cli mode_release 0 "built " -- build "$CLI/cli_ok.ast" --release
rel_size="$(size_of build/cli_ok.obj)"
cli flag_at_64 0 "built " -- build "$CLI/cli_ok.ast" $(flags 61) --release
cli_true flag_at_64_honoured test "$(size_of build/cli_ok.obj)" = "$rel_size" -a "$rel_size" != "$dbg_size"

# file names with spaces build and run
hello "$CLI/dir with space/cli_sp ace.ast" spaced
cli space_check 0 "ok: " -- check "$CLI/dir with space/cli_sp ace.ast"
cli space_run 0 "spaced" -- run "$CLI/dir with space/cli_sp ace.ast"
cli space_release 0 "spaced" -- run --release "$CLI/dir with space/cli_sp ace.ast"
cli_true space_exe test -f "build/cli_sp ace.exe"

# the IR backend is the default (--ir is accepted too), --ast selects the old
# one; both say which ran, and neither falls back to the other
hello "$CLI/cli_ir.ast" viair
cli ir_build 0 "(ir backend)" -- build --ir "$CLI/cli_ir.ast"
cli_true ir_build_tagged grep -q "generated by the Astra IR backend" build/cli_ir.asm
cli ir_run 0 "viair" -- run --ir "$CLI/cli_ir.ast"
cli ir_run_release 0 "viair" -- run --ir --release "$CLI/cli_ir.ast"
cli ir_check 0 "ok: " -- check --ir "$CLI/cli_ir.ast"
cli ir_default_tagged 0 "(ir backend)" -- build "$CLI/cli_ir.ast"
cli_true ir_default_is_ir sh -c 'grep -q "generated by the Astra IR backend" build/cli_ir.asm'
cli ast_build 0 "(ast backend)" -- build --ast "$CLI/cli_ir.ast"
cli_true ast_not_ir sh -c '! grep -q "generated by the Astra IR backend" build/cli_ir.asm'
cli ast_run 0 "viair" -- run --ast "$CLI/cli_ir.ast"
cli ast_check 0 "ok: " -- check --ast "$CLI/cli_ir.ast"
cli ast_not_for_clean 2 "--ast" -- clean --ast
cli ir_not_for_clean 2 "--ir" -- clean --ir
cli ir_not_for_explain 2 "--ir" -- explain E0101 --ir
# 8188 variables and 8 && temporaries (the old table limit) now run
{ printf 'process main() -> Int {\n    Bool b = true;\n'; printf '    Int _v%d;\n' $(seq 8188); printf '    b = b && b;\n%.0s' $(seq 8); printf '    io.println(b);\n    return 0;\n}\n'; } > "$CLI/cli_ovr.ast"
cli ir_locals_over_old_limit 0 "true" -- run --ir "$CLI/cli_ovr.ast"
# a source the front end accepts but whose function holds more IR locals than
# the IR allows (every && makes one): 1400 statements of 100 of them
hello "$CLI/cli_big.ast" small
cli ir_big_small_ok 0 "built " -- build "$CLI/cli_big.ast"
cli_true ir_big_ast_exe test -f build/cli_big.exe
{ printf 'process main() -> Int {\n    Bool b = true;\n'; line='    b = b'; for _t in $(seq 100); do line="$line && b"; done; for _s in $(seq 1400); do printf '%s;\n' "$line"; done; printf '    return 0;\n}\n'; } > "$CLI/cli_big.ast"
cli ir_big_fails 1 "error: ir backend: builder-limit at line 1313 column 9" -- build --ir "$CLI/cli_big.ast"
cli_true ir_big_no_stale_exe absent build/cli_big.exe
# about 5 MB of generated text: assembled without -g (nasm -g took minutes), runs
{ printf 'process main() -> Int {\n    Bool b = true;\n'; line='    b = b'; for _t in $(seq 100); do line="$line && b"; done; for _s in $(seq 300); do printf '%s;\n' "$line"; done; printf '    io.println(b);\n    return 0;\n}\n'; } > "$CLI/cli_text.ast"
cli ir_text_5mb_run 0 "true" -- run --ir "$CLI/cli_text.ast"
cli_true ir_text_5mb_size test "$(size_of build/cli_text.asm)" -gt 4000000
cli ir_big_check_fails 1 "error: ir backend: builder-limit" -- check --ir "$CLI/cli_big.ast"

# only a trailing .ast is stripped; other names are refused, never merged
hello "$CLI/cli_dot.ast" plain
hello "$CLI/cli_dot.b.ast" dotted
hello "$CLI/cli_dot.ast.ast" doubled
hello "$CLI/cli_up.AST" upper
cli dot_plain 0 "built " -- build "$CLI/cli_dot.ast"
cli dot_b 0 "built " -- build "$CLI/cli_dot.b.ast"
cli dot_doubled 0 "built " -- build "$CLI/cli_dot.ast.ast"
cli_true dot_outputs_distinct test "$(build/cli_dot.exe | strip_cr "$(cat)")$(build/cli_dot.b.exe | strip_cr "$(cat)")$(build/cli_dot.ast.exe | strip_cr "$(cat)")" = plaindotteddoubled
cli upper_ext 0 "upper" -- run "$CLI/cli_up.AST"
hello "$CLI/cli_zz1" one
hello "$CLI/cli_zz2" two
cli noext_build 2 "must be <name>.ast" -- build "$CLI/cli_zz1"
cli noext_run 2 "must be <name>.ast" -- run "$CLI/cli_zz2"
cli noext_check 0 "ok: " -- check "$CLI/cli_zz1"
cli other_ext 2 "must be <name>.ast" -- build "$CLI/cli_zz.txt"
cli bare_ext 2 "must be <name>.ast" -- build "$CLI/.ast"
cli_true noext_nothing_built absent build/cli.exe build/cli_zz1.exe build/cli_zz2.exe

# names too long for an output are errors, not truncations
long200="cli_$(printf '%0196d' 0)"
hello "build/$long200.ast" long200
hello "build/${long200}1.ast" long201
# also where the full path has more than 259 characters (tests/build/long_paths.ast)
cli name_200 0 "long200" -- run "build/$long200.ast"
cli name_201 2 "file name too long" -- build "build/${long200}1.ast"
cp "build/$long200.exe" build/cli_n200.exe      # bash cannot run it at a long path
cli_true name_200_not_overwritten test "$(build/cli_n200.exe | tr -d "\r")" = long200
cli path_1000 1 "cannot read source file" -- check "$(printf '%01001d' 0).ast"

# parser stops after 20 syntax errors and says so; many type errors exit 1
syn() { local i; echo 'process main() -> Void {'; for ((i=0;i<$1;i++)); do echo " Int a$i = ;"; done; echo '}'; }
typ() { local i; echo 'process main() -> Void {'; for ((i=0;i<$1;i++)); do echo " Int _a$i = true;"; done; echo '}'; }
# cli_errs NAME FILE REPORTED NOTICE(1/0)
cli_errs() {
  local name="$1" src="$2" n="$3" notice="$4" mode out rc seen errs
  for mode in check build; do
    out="$(timeout 120 "$ASTRA" $mode "$src" 2>&1)"; rc=$?
    errs="$(printf '%s\n' "$out" | grep -c '^error\[')"
    seen=0; printf '%s\n' "$out" | grep -qF "parsing stopped after 20 syntax errors" && seen=1
    if [ $rc -ne 1 ] || [ "$errs" != "$n" ] || [ $seen -ne "$notice" ] \
       || ! printf '%s\n' "$out" | grep -qF "due to $n previous error" || [ -e "build/$(basename "$src" .ast).exe" ]; then
      echo "FAIL cli/$name ($mode: exit $rc, $errs errors, notice $seen; expected 1, $n, $notice)"
      fail=$((fail+1)); return
    fi
  done
  pass=$((pass+1)); note "cli/$name"
}
for n in 1 19 20 21 100; do syn $n > "$CLI/cli_syn$n.ast"; done
cli_errs syntax_1 "$CLI/cli_syn1.ast" 1 0
cli_errs syntax_19 "$CLI/cli_syn19.ast" 19 0
cli_errs syntax_20 "$CLI/cli_syn20.ast" 20 1
cli_errs syntax_21 "$CLI/cli_syn21.ast" 20 1
cli_errs syntax_100 "$CLI/cli_syn100.ast" 20 1
for n in 256 512; do typ $n > "$CLI/cli_typ$n.ast"; cli_errs type_$n "$CLI/cli_typ$n.ast" $n 0; done

cli_clean

# ---------------------------------------------------------------------------
# CLI reliability (Stage 3.7). Each case runs a copy of the compiler in a fresh
# temporary directory holding only toolchain.conf and runtime.obj -- no build\.
# Only the compiler runs in subshells; all counting stays in this shell.
# ---------------------------------------------------------------------------
echo "== cli reliability =="
FRESH_ROOT="$(mktemp -d)"
trap 'rm -f "$tmp_err"; cli_clean; rm -rf "$FRESH_ROOT"' EXIT

fresh() {   # fresh NAME -- sets FD to a new directory with its own compiler
  FD="$FRESH_ROOT/$1"
  mkdir -p "$FD/runtime"
  cp "$ASTRA" "$FD/astra.exe"
  cp runtime/runtime.obj "$FD/runtime/runtime.obj"
  grep -v '^runtime=' toolchain.conf | tr -d '\015' > "$FD/toolchain.conf"
  printf 'runtime=runtime\\runtime.obj\n' >> "$FD/toolchain.conf"
  printf 'process main() -> Void { io.println("fresh"); }\n' > "$FD/p.ast"
}
# fcli ARGS... -- run the copy inside FD; sets FOUT and FRC
fcli() { FOUT="$(cd "$FD" && timeout 120 ./astra.exe "$@" 2>&1)"; FRC=$?; }
# fwant WANT_EXIT [SUBSTRING] -- checks the last fcli without counting
fwant() {
  [ "$FRC" -eq "$1" ] || return 1
  [ -z "${2:-}" ] || printf '%s\n' "$FOUT" | grep -qF -- "$2"
}
verdict() { # verdict NAME OK(0 = passed)
  if [ "$2" -eq 0 ]; then pass=$((pass+1)); note "cli/$1"
  else
    echo "FAIL cli/$1 (last exit $FRC)"; printf '%s\n' "$FOUT" | tail -3 | cut -c1-160
    fail=$((fail+1))
  fi
}

# (a) build\ is created when missing; a file of that name is reported as such
fresh mkdir_missing
ok=0
fcli run p.ast; fwant 0 fresh || ok=1
[ -f "$FD/build/p.exe" ] || ok=1
verdict build_dir_created $ok
fresh mkdir_file
echo keep > "$FD/build"
ok=0
fcli build p.ast; fwant 3 "cannot create the 'build' directory" || ok=1
printf '%s\n' "$FOUT" | grep -qF "NASM failed" && ok=1
[ "$(cat "$FD/build")" = keep ] || ok=1
verdict build_is_a_file $ok

# (c) clean: CRLF manifest, nothing outside build\, no duplicates, honest result
fresh clean_crlf
ok=0
fcli build p.ast; fwant 0 || ok=1
sed -i 's/$/\r/' "$FD/build/.astra-artifacts.txt"
fcli clean; fwant 0 "cleaned Astra artifacts" || ok=1
absent "$FD/build/p.exe" "$FD/build/p.obj" "$FD/build/p.asm" "$FD/build/.astra-artifacts.txt" || ok=1
verdict clean_crlf_manifest $ok
fresh clean_outside
ok=0
mkdir -p "$FD/build/sub"
echo v > "$FD/victim.txt"; echo v > "$FD/build/sub/deep.txt"; echo v > "$FD/build/own.txt"
printf '%s\n' 'victim.txt' 'build\..\victim.txt' 'build/../victim.txt' "$(cygpath -w "$FD/victim.txt")" \
  'build\sub\deep.txt' 'build\..' 'build\own.txt' > "$FD/build/.astra-artifacts.txt"
fcli clean; fwant 0 "warning: clean skipped" || ok=1
[ -f "$FD/victim.txt" ] && [ -f "$FD/build/sub/deep.txt" ] || ok=1
[ ! -e "$FD/build/own.txt" ] || ok=1
[ "$(printf '%s\n' "$FOUT" | grep -c 'warning: clean skipped')" = 6 ] || ok=1
verdict clean_only_inside_build $ok
fresh clean_dups
ok=0
fcli build p.ast; fwant 0 || ok=1
fcli build p.ast; fwant 0 || ok=1
[ "$(wc -l < "$FD/build/.astra-artifacts.txt" | tr -d ' ')" = 3 ] || ok=1
printf 'process main() -> Void { }\n' > "$FD/r.ast"
fcli build r.ast; fwant 0 || ok=1
fcli build p.ast; fwant 0 || ok=1
[ "$(wc -l < "$FD/build/.astra-artifacts.txt" | tr -d ' ')" = 6 ] || ok=1
verdict manifest_no_duplicates $ok
fresh clean_fail
ok=0
mkdir -p "$FD/build/stuck.exe"          # a directory cannot be deleted as a file
printf 'build\\stuck.exe\n' > "$FD/build/.astra-artifacts.txt"
fcli clean; fwant 1 "could not delete" || ok=1
printf '%s\n' "$FOUT" | grep -qF "cleaned Astra artifacts" && ok=1
[ -f "$FD/build/.astra-artifacts.txt" ] || ok=1
verdict clean_reports_failure $ok

# (d) toolchain.conf saved with a UTF-8 byte order mark
fresh conf_bom
{ printf '\357\273\277'; cat "$FD/toolchain.conf"; } > "$FD/conf.tmp"
mv "$FD/conf.tmp" "$FD/toolchain.conf"
ok=0
fcli run p.ast; fwant 0 fresh || ok=1
verdict toolchain_conf_bom $ok

# (e) explain takes exactly one full code
fresh explain
ok=0
fcli explain E0101; fwant 0 "E0101: " || ok=1
for bad in "" E E01 E010 E01011 e0101; do fcli explain "$bad"; fwant 2 "no such diagnostic code" || ok=1; done
verdict explain_exact $ok

# (f) toolchain command lines: 8190 bytes run, 8191 are refused. The link
# command is padded with one long /LIBPATH entry.
fresh cmd_limit
conf_get() { grep "^$1=" "$FD/toolchain.conf" | cut -d= -f2-; }
link_len() {    # length of the link command for p.ast, without any padding
  local mid=' /NOLOGO /STACK:67108864 /SUBSYSTEM:CONSOLE /ENTRY:astra_entry /NODEFAULTLIB kernel32.lib '
  local link rt obj='"build\p.obj"' out=' /OUT:"build\p.exe"' n e
  local -a dirs
  link="$(conf_get link)"; rt="$(cygpath -w "$FD")\\runtime\\runtime.obj"
  n=$(( ${#link} + 2 + ${#mid} + ${#rt} + 2 + 1 + ${#obj} + ${#out} ))
  IFS=';' read -r -a dirs <<< "$(conf_get libs)"
  for e in "${dirs[@]}"; do n=$(( n + 12 + ${#e} )); done   # ' /LIBPATH:"e"'
  echo "$n"
}
cp "$FD/toolchain.conf" "$FD/conf.orig"
base=$(( $(link_len) + 12 ))
pad_to() {      # pad_to LENGTH -- rewrite libs= so the link command has LENGTH bytes
  local z; z="$(printf '%*s' $(( $1 - base )) '' | tr ' ' Z)"
  sed "s|^libs=.*|&;$z|" "$FD/conf.orig" > "$FD/toolchain.conf"
}
ok=0; pad_to 8189; fcli build p.ast; fwant 0 "built " || ok=1; verdict cmd_len_8189 $ok
ok=0; pad_to 8190; fcli build p.ast; fwant 0 "built " || ok=1; verdict cmd_len_8190 $ok
ok=0; pad_to 8191; fcli build p.ast; fwant 3 "command line too long (max 8190 bytes)" || ok=1; verdict cmd_len_8191 $ok
ok=0; pad_to 12000; fcli build p.ast; fwant 3 "command line too long (max 8190 bytes)" || ok=1; verdict cmd_len_12000 $ok

# (g) token names are printed whole
fresh tokens
printf "x 12 1.5 \"ab\" 'c' ;" > "$FD/t.ast"
ok=0
fcli tokens t.ast; fwant 0 || ok=1
want="$(printf '%s\n' '1:1 identifier x' '1:3 integer literal 12' '1:6 float literal' \
  '1:10 string literal ab' '1:15 char literal' '1:19 punctuation' '1:20 end of file')"
[ "$(printf '%s\n' "$FOUT" | tr -d '\000\015')" = "$want" ] || ok=1
[ "$(cd "$FD" && ./astra.exe tokens t.ast | tr -d '\015' | tr '\000' '@' | grep -c '@')" = 0 ] || ok=1
verdict token_names $ok


# (h) a file name the ANSI code page cannot hold means that file, never one it is
# best-fitted to. s.ast is valid; its look-alike has an error.
fresh non_ansi
printf 'process main() -> Void { io.println("plain"); }\n' > "$FD/s.ast"
sc="$(printf '\305\237')"                     # U+015F, best-fits to "s" in CP1252
smile="$(printf '\360\237\230\200')"          # U+1F600, in no ANSI code page
printf 'process main() -> Void { nope(); }\n' > "$FD/$sc.ast"
printf 'process main() -> Void { nope(); }\n' > "$FD/$smile.ast"
ok=0
for mode in check build run; do
  for n in "$sc" "$smile"; do
    fcli $mode "$n.ast"; fwant 1 "undefined function" || ok=1
    printf '%s\n' "$FOUT" | grep -qF -- "--> $n.ast:1:" || ok=1
    printf '%s\n' "$FOUT" | grep -qE 'ok: s\.ast|built |plain' && ok=1
  done
done
[ ! -e "$FD/build/s.exe" ] && [ ! -e "$FD/build/$sc.exe" ] && [ ! -e "$FD/build/$smile.exe" ] || ok=1
verdict name_not_in_code_page $ok
fresh any_name
ok=0
mkdir "$FD/$sc$smile"
for n in "$sc" "$smile" "a$sc"; do cp "$FD/p.ast" "$FD/$sc$smile/$n.ast"; done
printf 'process main() -> Void { io.println("another"); }\n' > "$FD/$sc$smile/b$sc.ast"
for n in "$sc" "$smile" "a$sc"; do
  fcli run "$sc$smile/$n.ast"; fwant 0 fresh || ok=1
  [ -f "$FD/build/$n.exe" ] || ok=1
done
fcli run "$sc$smile/b$sc.ast"; fwant 0 another || ok=1
fcli run "$sc$smile/a$sc.ast"; fwant 0 fresh || ok=1
fcli clean; fwant 0 || ok=1
[ -z "$(ls "$FD/build" | grep -E '\.(exe|asm|obj)$')" ] || ok=1
verdict any_name $ok
fresh ansi_name
acute="$(printf '\303\251')"                  # U+00E9, part of CP1252 and CP1254
cp "$FD/p.ast" "$FD/$acute.ast"
ok=0
fcli run "$acute.ast"; fwant 0 fresh || ok=1
verdict name_in_code_page $ok

# (i) quotes may cover part of an argument: "my dir"\q.ast is one path
fresh partial_quote
mkdir -p "$FD/my dir"
cp "$FD/p.ast" "$FD/my dir/q.ast"
printf '@echo off\r\n.\\astra.exe check "my dir"\\q.ast\r\n' > "$FD/t.bat"
FOUT="$(cd "$FD" && timeout 120 cmd //c '.\t.bat' 2>&1)"; FRC=$?
ok=0; fwant 0 'ok: my dir\q.ast' || ok=1
verdict partial_quoting $ok

# (j) conflicting modes, unused flags and extra arguments exit 2 and do nothing
fresh flags_bad
cp "$FD/p.ast" "$FD/o.ast"
ok=0
for args in "build --release --ultra p.ast" "build --debug --release p.ast" \
            "run --ultra --debug p.ast" "build p.ast o.ast" "run p.ast o.ast" \
            "check p.ast o.ast" "build -r p.ast" "check -r" "run --release p.ast x"; do
  fcli $args; fwant 2 "error: " || { ok=1; echo "  not refused: $args"; }
done
[ ! -e "$FD/build" ] || ok=1
for args in "check --release p.ast" "check --ultra p.ast" "tokens --release p.ast" \
            "tokens --x p.ast" "version --x" "version x" "help x" "explain E0101 E0102" \
            "tokens p.ast o.ast"; do
  fcli $args; fwant 2 "error: " || { ok=1; echo "  not refused: $args"; }
done
verdict args_refused $ok
fresh flags_good
ok=0
for args in "build --release --release p.ast" "build --debug p.ast" "build --ultra p.ast --ultra" \
            "run --release p.ast" "version" "help" "explain" "explain E0101" "tokens p.ast"; do
  fcli $args; fwant 0 || { ok=1; echo "  refused: $args"; }
done
verdict args_accepted $ok
fresh clean_args
ok=0
fcli build p.ast; fwant 0 || ok=1
for args in "--dry-run" "-n" "p.ast"; do
  fcli clean $args; fwant 2 "error: " || ok=1
done
[ -f "$FD/build/p.exe" ] && [ -f "$FD/build/.astra-artifacts.txt" ] || ok=1
verdict clean_refuses_arguments $ok

# (k) build\<name>.exe belongs to one source file. No owner file is removed here.
fresh collide
mkdir -p "$FD/a" "$FD/b"
printf 'process main() -> Void { io.println("from-a"); }\n' > "$FD/a/x.ast"
printf 'process main() -> Void { io.println("from-b"); }\n' > "$FD/b/x.ast"
ok=0
fcli build a/x.ast; fwant 0 || ok=1
cp "$FD/build/x.exe" "$FD/x.before"; cp "$FD/build/x.asm" "$FD/asm.before"
for mode in build run; do
  fcli $mode b/x.ast; fwant 2 "belongs to another source" || ok=1
  printf '%s\n' "$FOUT" | grep -qF '\a\x.ast' || ok=1
  printf '%s\n' "$FOUT" | grep -qF '\b\x.ast' || ok=1
  printf '%s\n' "$FOUT" | grep -qF 'astra clean' || ok=1
done
cmp -s "$FD/x.before" "$FD/build/x.exe" && cmp -s "$FD/asm.before" "$FD/build/x.asm" || ok=1
verdict output_collision_refused $ok
ok=0
fcli build A/X.ast; fwant 0 || ok=1           # same file, other spelling
fcli build "$(cygpath -w "$FD/a/x.ast")"; fwant 0 || ok=1
fcli check b/x.ast; fwant 0 || ok=1           # check writes nothing
verdict output_same_source $ok
ok=0
fcli clean; fwant 0 "cleaned Astra artifacts" || ok=1
[ ! -e "$FD/build/x.owner" ] || ok=1
fcli build b/x.ast; fwant 0 "built " || ok=1
verdict output_owner_cleaned $ok
ok=0
rm "$FD/b/x.ast"
fcli run a/x.ast; fwant 0 from-a || ok=1
verdict output_takeover_when_gone $ok
ok=0
# one output name per record: an executable that just ran is not relinked (the
# linker can fail to reopen it for a moment)
i=0
for junk in '' '\n' 'garbage' '\000\001\002' 'q.ast' "$(printf '%02000d' 0)"; do
  i=$((i+1))
  printf 'process main() -> Void { io.println("junk%s"); }\n' $i > "$FD/b/j$i.ast"
  printf "$junk" > "$FD/build/j$i.owner"
  fcli run b/j$i.ast; fwant 0 junk$i || ok=1
done
verdict output_owner_corrupt $ok

# (l) identifiers: 1000 bytes work, 1001 are a spanned E0203 in check and build
long_id() { printf '%*s' "$1" '' | tr ' ' a; }
fresh ident_ok
n="$(long_id 999)"
printf 'global Int %sg = 40;\nprocess %sf() -> Int { return 2; }\nprocess main() -> Void { Int %sv = %sg + %sf(); io.println(%sv); }\n' \
  $n $n $n $n $n $n > "$FD/i.ast"
ok=0
fcli check i.ast; fwant 0 "ok: " || ok=1
fcli run i.ast; fwant 0 42 || ok=1
verdict identifier_1000 $ok
for len in 1001 5000; do
  fresh ident_$len
  n="$(long_id $((len-1)))"
  printf 'process %sb() -> Int { return 1; }\nprocess %sc() -> Int { return 2; }\nprocess main() -> Void { io.println(%sb() + %sc()); }\n' \
    $n $n $n $n > "$FD/i.ast"
  ok=0
  for mode in check build; do
    fcli $mode i.ast; fwant 1 "identifier is too long" || ok=1
    printf '%s\n' "$FOUT" | grep -qF -- '--> i.ast:1:9' || ok=1
    printf '%s\n' "$FOUT" | grep -qF 'E0203' || ok=1
  done
  [ ! -e "$FD/build/i.exe" ] || ok=1
  verdict identifier_$len $ok
done

# (m) source encoding and lexer boundaries: exact bytes, generated at test time
echo "== source encoding =="
# src FORMAT -- writes $FD/e.ast from a printf format
src() { printf "$1" > "$FD/e.ast"; }
# errs N -- the last fcli printed exactly N error blocks
errs() { [ "$(printf '%s\n' "$FOUT" | grep -c '^error\[')" = "$1" ]; }
# has_line TEXT -- a whole output line equals TEXT
has_line() { printf '%s\n' "$FOUT" | tr -d '\015' | grep -qxF -- "$1"; }
# both WANT_EXIT SUBSTRING... -- check and build agree; every substring present
both() {
  local code="$1" mode s; shift
  for mode in check build; do
    fcli $mode e.ast; [ "$FRC" -eq "$code" ] || return 1
    for s in "$@"; do printf '%s\n' "$FOUT" | grep -qF -- "$s" || return 1; done
  done
}
# runs EXPECTED -- e.ast builds and prints exactly EXPECTED
runs() {
  fcli run e.ast; [ "$FRC" -eq 0 ] || return 1
  [ "$(printf '%s\n' "$FOUT" | tr -d '\015' | tail -n +2)" = "$1" ]
}

fresh enc_cr
ok=0
src 'process main() -> Void {\n  io.println("A");\n  // note\r  io.println("B");\n}\n'
runs "$(printf 'A\nB')" || ok=1
src 'process main() -> Void {\r  // one\r  io.println("A"); // two\r  io.println("B");\r}\r'
runs "$(printf 'A\nB')" || ok=1
verdict comment_ends_at_cr $ok
ok=0
src 'process main() -> Void {\r  // c\r  Int _x = zz;\r}\r'
both 1 '--> e.ast:3:12' || ok=1
has_line ' 3 |   Int _x = zz;' || ok=1
src 'process main() -> Void {\r\n  // c\r\n  Int _x = zz;\r\n}\r\n'
both 1 '--> e.ast:3:12' || ok=1
src '/* a\r b\r\n c\n */\rprocess main() -> Void {\r  Int _x = zz;\r}\r'
both 1 '--> e.ast:6:12' || ok=1
verdict cr_line_numbers $ok
ok=0
src 'process main() -> Void {\r  io.println("a\r  io.println("b");\r}\r'
both 1 E0002 '--> e.ast:2:14' || ok=1
src 'process main() -> Void {\n  io.println("a\\\r");\n}\n'
both 1 E0002 '--> e.ast:2:14' || ok=1
verdict string_stops_at_cr $ok

fresh enc_comment
ok=0
src '/* never closed\n'
both 1 E0003 '--> e.ast:1:1' || ok=1
src 'process main() -> Void {\n\n\n  Int a = 1;\n\n\n\n  /* oops\n}\n'
both 1 E0003 '--> e.ast:8:3' || ok=1
src 'process main() -> Void { }\r\n\r\n  x /* never\r\nclosed\r\n'
both 1 E0003 '--> e.ast:3:5' || ok=1
errs 1 || ok=1
verdict block_comment_location $ok

fresh enc_char
ok=0
for nl in '\n' '\r' '\r\n'; do
  src "process main() -> Void {\n  Char c = '$nl';\n  io.print(c);\n}\n"
  both 1 E0002 '--> e.ast:2:12' || ok=1
  errs 1 || ok=1
done
src "process main() -> Void {\n  Char c = '\\\\n';\n  io.print(c);\n  Int _y = zz;\n}\n"
both 1 '--> e.ast:4:12' || ok=1
verdict char_raw_newline $ok

fresh enc_bom
ok=0
src '\357\273\277process main() -> Void { io.println("bom"); }\n'
runs bom || ok=1
src '\357\273\277process main() -> Void { Int _x = zz; }\n'
both 1 '--> e.ast:1:35' || ok=1
has_line ' 1 | process main() -> Void { Int _x = zz; }' || ok=1
errs 1 || ok=1
verdict utf8_bom $ok
ok=0
for bom in '\377\376p\000r\000\n\000' '\376\377\000p\000r\000\n' '\377\376'; do
  src "$bom"
  both 1 'must be UTF-8' '--> e.ast:1:1' 'due to 1 previous error' || ok=1
  errs 1 || ok=1
done
verdict utf16_bom $ok

fresh enc_caret
ok=0
src 'process main() -> Void {\r\n\t\tInt _x = zz;\r\n}\r\n'
both 1 '--> e.ast:2:12' || ok=1
has_line "$(printf '   | \t\t         ^^ not found in this scope')" || ok=1
verdict caret_tabs $ok
ok=0
src 'process main() -> Void {\n  /* \303\251\342\202\254\360\237\230\200 */ Int _x = zz;\n}\n'
both 1 '--> e.ast:2:22' || ok=1
has_line '   |                      ^^ not found in this scope' || ok=1
src 'process main() -> Void {\n  Int _x = "\303\251\303\251\303\251";\n}\n'
fcli check e.ast; fwant 1 E0101 || ok=1
printf '%s\n' "$FOUT" | tr -d '\015' | grep -qE '^   \|            \^{5}( |$)' || ok=1
verdict caret_utf8 $ok

# 100 lexer errors stop the compiler, exactly like the parser's 20
fresh enc_flood
reps() { head -c "$1" /dev/zero | tr '\0' "$2"; }
note_text='lexing stopped after 100 errors'
for n in 99 100 101 5000; do
  ok=0
  { echo 'process main() -> Void { }'; reps $n '@'; echo; } > "$FD/e.ast"
  if [ $n -lt 100 ]; then
    both 1 "due to $n previous errors" || ok=1
    errs $n || ok=1
    printf '%s\n' "$FOUT" | grep -qF "$note_text" && ok=1
  else
    both 1 "$note_text" 'due to 100 previous errors' || ok=1
    errs 100 || ok=1
  fi
  verdict lexer_errors_$n $ok
done
ok=0
{ printf 'process main() -> Void { io.println("'; for ((i=0;i<500;i++)); do printf '%s' '\q'; done; printf '"); }\n'; } > "$FD/e.ast"
both 1 "$note_text" 'due to 100 previous errors' || ok=1
errs 100 || ok=1
[ ! -e "$FD/build/e.exe" ] || ok=1
verdict lexer_errors_in_one_literal $ok

echo "== standard input =="
FOUT="$(bash tools/test_std_io.sh "$ASTRA")"; FRC=$?
verdict std_io_input $FRC
# text outside ASCII in a console, whatever its code page
"$ASTRA" build tests/std/input/console_text.ast > /dev/null 2>&1
W="$(pwd -W)"; rm -f build/cli_screen.txt build/cli_screen2.txt
powershell -NoProfile -ExecutionPolicy Bypass -File tests/console.ps1 "$W/build/cli_screen.txt" \
  "$(printf 'Bar\304\261\305\237 \360\237\230\200 \303\251\342\202\254||^|')" "$W/build/console_text.exe" < /dev/null > /dev/null 2>&1
FOUT="$(diff <(tr -d '\r' < tests/std/input/console_text.screen) build/cli_screen.txt 2>&1)"; FRC=$?
verdict console_text $FRC
powershell -NoProfile -ExecutionPolicy Bypass -File tests/console.ps1 "$W/build/cli_screen2.txt" \
  "" "$W/build/astra.exe" "check no_$(printf '\305\237').ast" < /dev/null > /dev/null 2>&1
FOUT="$(cat build/cli_screen2.txt 2>&1)"
[ "$FOUT" = "error: cannot read source file: no_$(printf '\305\237').ast" ]; FRC=$?
verdict console_message $FRC
FOUT="$("$ASTRA" run tests/std/input/std_sys_many.ast 2>&1 | tail -n +2 | tr -d '\r' | tr '\n' ' ')"
[ "$FOUT" = "256 false 256 5 -1 5 " ]; FRC=$?
verdict std_sys_many $FRC
FOUT="$(bash tools/check_stdlib_docs.sh 2>&1)"; FRC=$?
verdict stdlib_docs_match $FRC

# modules: where the standard library and imported files are looked for
echo "== cli modules =="
use_io='#use std.io\nprocess main() -> Void { std.io.println("found"); }\n'
fresh std_missing
printf "$use_io" > "$FD/s.ast"
ok=0
fcli run s.ast; fwant 1 "s.ast:1:6" || ok=1
fwant 1 "the standard library (folder std) is not beside the compiler" || ok=1
fcli run p.ast; fwant 0 fresh || ok=1          # not needed when not imported
verdict std_missing $ok
cp -r std "$FD/std"
ok=0
fcli run s.ast; fwant 0 found || ok=1
sed -i 's/std\.io$/std.nope/' "$FD/s.ast"
fcli check s.ast; fwant 1 "there is no standard module 'std.nope'" || ok=1
verdict std_beside_compiler $ok
# as in the repository: the compiler is below the folder that holds std
for deep in one one/two; do
  fresh "std_up_${deep//\//_}"
  cp -r std "$FD/std"; mkdir -p "$FD/$deep"; mv "$FD/astra.exe" "$FD/toolchain.conf" "$FD/runtime" "$FD/$deep/"
  printf "$use_io" > "$FD/$deep/s.ast"
  ok=0
  FOUT="$(cd "$FD/$deep" && timeout 120 ./astra.exe run s.ast 2>&1)"; FRC=$?
  fwant 0 found || ok=1
  verdict "std_up_${deep//\//_}" $ok
done
fresh import_paths
mkdir -p "$FD/my app/lib" "$FD/lib"
printf '#use "lib/part.ast"\n#use "%s"\nprocess main() -> Void { io.println(part.f() + 100 * full.f()); }\n' "$(cygpath -m "$FD/lib/full.ast")" > "$FD/my app/main.ast"
printf 'pub process f() -> Int { return 1; }\n' > "$FD/my app/lib/part.ast"
printf 'pub process f() -> Int { return 2; }\n' > "$FD/lib/part.ast"    # not this one
printf 'pub process f() -> Int { return 3; }\n' > "$FD/lib/full.ast"
ok=0
fcli run "my app/main.ast"; fwant 0 301 || ok=1
verdict import_relative_absolute_spaces $ok
ok=0
printf 'pub process f() -> Int { return 5; }\n' > "$FD/my app/lib/part.ast"
fcli run "my app/main.ast"; fwant 0 305 || ok=1
rm "$FD/my app/lib/part.ast"
fcli build "my app/main.ast"; fwant 1 "cannot read 'my app/lib/part.ast'" || ok=1
mkdir "$FD/my app/lib/part.ast"                 # a folder is not a module
fcli build "my app/main.ast"; fwant 1 "cannot read 'my app/lib/part.ast'" || ok=1
verdict import_changed_then_missing $ok

# the heap: a limit of its own, which only counts what is still in use, and collections
# at every allocation, which must change nothing
fresh heap_max
cat > "$FD/h.ast" <<'END'
struct Node { Int[100] pad; Ptr[Node] next; String name; }
global Ptr[Node] all;
process main() {
    for (Int i = 0; i < 200000; i++) {          // 160 MB of objects
        Ptr[Node] n = new Node;
        n.name = "node ${i}";
        if (KEEP) { n.next = all; all = n; }
    }
    io.println("end");
}
END
for keep in true false; do
  sed "s/KEEP/$keep/" "$FD/h.ast" > "$FD/$keep.ast"; ok=0
  fcli build $keep.ast; fwant 0 || ok=1
  FOUT="$(cd "$FD" && ASTRA_HEAP_MAX=32 timeout 120 build/$keep.exe 2>&1)"; FRC=$?
  if $keep; then fwant 101 "astra: out of memory" || ok=1; else fwant 0 end || ok=1; fi
  FOUT="$(cd "$FD" && timeout 120 build/$keep.exe 2>&1)"; FRC=$?; fwant 0 end || ok=1
  verdict heap_max_$keep $ok
done
cp -r std "$FD/std"
for f in run/heap_unreachable run/heap_texts std/std_collections std/std_queue_map std/std_string; do
  sed 's/200000/3000/; s/i < 100;/i < 3;/; s/i < 100000/i < 3000/' "tests/$f.ast" > "$FD/e.ast"; ok=0
  fcli build e.ast; fwant 0 || ok=1
  a="$(cd "$FD" && timeout 120 build/e.exe 2>&1)" || ok=1
  b="$(cd "$FD" && ASTRA_HEAP_EVERY=1 timeout 120 build/e.exe 2>&1)" || ok=1
  [ -n "$a" ] && [ "$a" = "$b" ] || ok=1
  verdict "heap_every_${f##*/}" $ok
done

# unknown --flags are ignored with a warning on stderr
fresh enc_flags
printf 'process main() -> Void { io.println("f"); }\n' > "$FD/e.ast"
for flag in --relese --Release --; do
  ok=0
  for mode in check build run; do
    out="$(cd "$FD" && timeout 120 ./astra.exe $mode $flag e.ast 2>"$FD/err")"; rc=$?
    [ $rc -eq 0 ] || ok=1
    [ "$(tr -d '\015' < "$FD/err")" = "warning: unknown flag '$flag' ignored" ] || ok=1
    printf '%s\n' "$out" | grep -qF warning && ok=1
  done
  verdict unknown_flag_warns_${flag#--} $ok
done
ok=0
for args in "check" "build" "build --debug" "build --release" "build --ultra" "run --release"; do
  (cd "$FD" && timeout 120 ./astra.exe $args e.ast >/dev/null 2>"$FD/err") || ok=1
  [ ! -s "$FD/err" ] || ok=1
done
verdict known_flags_silent $ok
# a warning never changes the outcome: failures stay failures, a program keeps
# its own exit status, and every unknown flag is named
printf 'process main() -> Void { nope(); }\n' > "$FD/bad.ast"
ok=0
for mode in check build run; do
  fcli $mode --relese bad.ast
  fwant 1 "warning: unknown flag '--relese' ignored" || ok=1
  fwant 1 'error[E' || ok=1
done
[ ! -e "$FD/build/bad.exe" ] || ok=1
verdict unknown_flag_keeps_compile_error $ok
printf 'process main() -> Void { Int z = 0; io.println(1 / z); }\n' > "$FD/dz.ast"
ok=0
fcli run --release=1 dz.ast
fwant 101 "warning: unknown flag '--release=1' ignored" || ok=1
verdict unknown_flag_keeps_exit_status $ok
ok=0
fcli check --one --two e.ast
fwant 0 "warning: unknown flag '--one' ignored" || ok=1
fwant 0 "warning: unknown flag '--two' ignored" || ok=1
verdict unknown_flags_each_named $ok

# (n) relinking an executable that has just run or is still running
echo "== relink =="
fresh relink_loop
ok=0
for i in 1 2 3 4 5; do
  fcli run p.ast; fwant 0 fresh || { ok=1; break; }
  fcli build p.ast; fwant 0 || { ok=1; break; }
done
verdict relink_after_run $ok
# spin FILE -- a program that stays alive until killed (bounded, in case it is not)
spin() { printf 'process main() -> Void { io.println("ready"); Int i = 0; while (i < 100000000000) { i = i + 1; } io.println(i); }\n' > "$1"; }
fresh relink_busy
spin "$FD/p.ast"
ok=0
fcli build p.ast; fwant 0 || ok=1
"$FD/build/p.exe" >"$FD/out" 2>&1 & spid=$!
disown $spid                               # no "Killed" notice from the shell
# rebuild only once the program is really running: under load it can take
# seconds to start, and until then nothing holds the file
t0=$SECONDS
while ! grep -q ready "$FD/out" 2>/dev/null && [ $((SECONDS - t0)) -lt 30 ]; do sleep 0.2; done
fcli build p.ast; fwant 3 'error: cannot replace build\p.exe' || ok=1
[ -f "$FD/build/p.exe" ] || ok=1
# a failed compile never touches the old executable, running or not
printf 'process main() -> Void { Int _x = zz; }\n' > "$FD/p.ast"
fcli build p.ast; fwant 1 E0102 || ok=1
[ -f "$FD/build/p.exe" ] || ok=1
verdict relink_exe_in_use $ok
# released while the compiler is waiting for it: the build goes through
printf 'process main() -> Void { io.println("again"); }\n' > "$FD/p.ast"
ok=0
( sleep 2; kill -9 $spid ) 2>/dev/null & kpid=$!
fcli run p.ast; fwant 0 again || ok=1
wait $kpid
verdict relink_waits_for_release $ok
# the same for the .asm and the .obj of the build before
ok=0
bash tools/test_held_files.sh build/astra.exe > "$FD/held.log" 2>&1 || { ok=1; FOUT="$(cat "$FD/held.log")"; }
verdict relink_waits_for_held_files $ok

# (o) two builds of the same name at once: one wins, the other is refused; the
# winner's executable holds the winner's program
echo "== concurrent builds =="
fresh concurrent
mkdir -p "$FD/one" "$FD/two"
printf 'process main() -> Void { io.println("one"); }\n' > "$FD/one/c.ast"
printf 'process main() -> Void { io.println("two"); }\n' > "$FD/two/c.ast"
ok=0
for i in 1 2 3 4 5 6 7 8; do
  fcli clean
  (cd "$FD" && timeout 120 ./astra.exe build one/c.ast >o1 2>&1) & p1=$!
  (cd "$FD" && timeout 120 ./astra.exe build two/c.ast >o2 2>&1) & p2=$!
  wait $p1; r1=$?; wait $p2; r2=$?
  case "$r1 $r2" in "0 2") win=one;; "2 0") win=two;; *) ok=1; FRC="$r1 $r2"; FOUT="$(cat "$FD/o1" "$FD/o2")"; break;; esac
  got="$("$FD/build/c.exe" 2>/dev/null | tr -d '\015')"
  if [ "$got" != "$win" ]; then ok=1; FOUT="built $win, executable printed '$got'"; break; fi
done
verdict concurrent_same_name $ok
ok=0
for i in 1 2 3 4 5; do
  fcli clean
  (cd "$FD" && timeout 120 ./astra.exe build one/c.ast >o1 2>&1) & p1=$!
  (cd "$FD" && timeout 120 ./astra.exe build p.ast >o2 2>&1) & p2=$!
  wait $p1 || ok=1; wait $p2 || ok=1
  [ "$(grep -c '[cp]\.exe' "$FD/build/.astra-artifacts.txt")" = 2 ] || ok=1
done
[ ! -e "$FD/build/.astra-lock" ] || ok=1
verdict concurrent_different_names $ok

rm -rf "$FRESH_ROOT"
fi  # cli

# The compiler written in Astra. Its results are counted with the seed's and
# every failure line starts with "FAIL self". SKIP_SELF=1 leaves them out.
# Longer checks that are not part of this suite: tools/diff_test.sh,
# tools/bench_selfhost.sh.
self_suite() {  # label, compiler, parts, flags...
  local label=$1 cc=$2 parts=$3 out p f seen=0; shift 3
  out=$(PARTS="$parts" bash tools/test_selfhost.sh "$cc" "$@" 2>&1); local rc=$?
  while read -r p f; do
    pass=$((pass + p)); fail=$((fail + f)); seen=$((seen + 1))
  done < <(printf '%s\n' "$out" | tr -d '\r' | sed -n \
      -e 's/^executable fixtures: passed \([0-9]*\), failed \([0-9]*\)$/\1 \2/p' \
      -e 's/^diagnostic fixtures: identical to the seed \([0-9]*\), different \([0-9]*\)$/\1 \2/p' \
      -e 's/^limit cases: passed \([0-9]*\), failed \([0-9]*\)$/\1 \2/p')
  printf '%s\n' "$out" | grep -E '^(RUN|BUILD|DIAG|FAIL) ' | sed "s/^/FAIL self[$label] /"
  # a part that did not report is a failure, not a skip
  if [ $seen -ne $(echo $parts | wc -w) ] || { [ $rc -ne 0 ] && ! printf '%s\n' "$out" | grep -qE '^(RUN|BUILD|DIAG|FAIL) '; }; then
    fail=$((fail + 1)); echo "FAIL self[$label] did not complete (exit $rc)"
  else
    note "self[$label]"
  fi
}
if want self-boot || want self-exec || want self-noopt || want self-diag || want self-stage1 || want self-stage1-diag || want self-stress || want self-checks || want self-build || want self-packages || want self-lsp; then
echo "== compiler written in Astra =="
if [ -n "${SKIP_SELF:-}" ]; then
  echo "SKIPPED: SKIP_SELF is set; the compiler written in Astra is not verified"
else
  # without self-boot the compilers must already be in build/self (the parallel runner puts them there)
  if want self-boot; then rm -f build/self/stage1.exe build/self/stage3.exe build/self/astrac.exe; fi
  if ! want self-boot && [ -x build/self/stage1.exe ] && [ -x build/self/stage3.exe ]; then booted=0
  elif want self-boot && bash tools/bootstrap.sh > build/bootstrap.log 2>&1; then
    booted=0; pass=$((pass + 1)); note "self/bootstrap_stage2_equals_stage3"
  else booted=1; fi
  if [ $booted = 0 ]; then
    if want self-checks; then
    if ! mine; then :
    elif bash tools/test_selfhost_verify.sh build/self/stage3.exe > build/verify.log 2>&1; then
      pass=$((pass + 1)); note "self/ir_verifier_rejects_broken_ir"
    else
      fail=$((fail + 1)); echo "FAIL self/ir_verifier_rejects_broken_ir"; tail -20 build/verify.log
    fi
    if ! mine; then :
    elif bash tools/test_selfhost_opt.sh build/self/stage3.exe > build/opt_shape.log 2>&1; then
      pass=$((pass + 1)); note "self/optimizations_apply"
    else
      fail=$((fail + 1)); echo "FAIL self/optimizations_apply"; cat build/opt_shape.log
    fi
    if ! mine; then :
    elif bash tools/test_selfhost_modules.sh build/self/stage3.exe > build/selfmod.log 2>&1; then
      pass=$((pass + 1)); note "self/built_as_many_modules"
    else
      fail=$((fail + 1)); echo "FAIL self/built_as_many_modules"; tail -20 build/selfmod.log
    fi
    if ! mine; then :
    elif bash tools/test_held_files.sh build/self/stage3.exe > build/held.log 2>&1; then
      pass=$((pass + 1)); note "self/waits_for_held_files"
    else
      fail=$((fail + 1)); echo "FAIL self/waits_for_held_files"; cat build/held.log
    fi
    fi
    if want self-build; then
    # projects, --file, astra.toml, the cache: tests/run_build_tests.sh
    bash tests/run_build_tests.sh > build/build_tests.log 2>&1
    grep '^FAIL' build/build_tests.log
    read -r p f < <(sed -n 's/^passed: \([0-9]*\)   failed: \([0-9]*\)\r*$/\1 \2/p' build/build_tests.log | tail -1)
    if [ -z "$p" ]; then fail=$((fail + 1)); echo "FAIL self/build_tests did not complete"; tail -5 build/build_tests.log; fi
    pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
    if ! mine; then :
    elif bash tools/diff_build.sh 1 24 5 > build/diffbuild.log 2>&1; then
      pass=$((pass + 1)); note "self/incremental_builds_equal_fresh_builds"
    else
      fail=$((fail + 1)); echo "FAIL self/incremental_builds_equal_fresh_builds"; tail -20 build/diffbuild.log
    fi
    fi
    if want self-packages; then
    # packages from GitHub (local repositories stand in for it) and from folders
    bash tests/run_package_tests.sh > build/package_tests.log 2>&1
    grep '^FAIL' build/package_tests.log
    read -r p f < <(sed -n 's/^passed: \([0-9]*\)   failed: \([0-9]*\)\r*$/\1 \2/p' build/package_tests.log | tail -1)
    if [ -z "$p" ]; then fail=$((fail + 1)); echo "FAIL self/package_tests did not complete"; tail -5 build/package_tests.log; fi
    pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
    fi
    if want self-lsp; then
    # the language server, `astra fmt` and the VS Code extension
    bash tests/run_lsp_tests.sh > build/lsp_tests.log 2>&1
    grep '^FAIL' build/lsp_tests.log
    read -r p f < <(sed -n 's/^passed: \([0-9]*\)   failed: \([0-9]*\)\r*$/\1 \2/p' build/lsp_tests.log | tail -1)
    if [ -z "$p" ]; then fail=$((fail + 1)); echo "FAIL self/lsp_tests did not complete"; tail -5 build/lsp_tests.log; fi
    pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
    fi
    want self-exec && self_suite stage3 build/self/stage3.exe exec
    want self-diag && self_suite stage3 build/self/stage3.exe "diag limits"
    want self-noopt && self_suite stage3-no-opt build/self/stage3.exe exec --no-opt
    if want self-stress; then
    # no debug info is ever emitted, so --release must not change the code
    mkdir -p build/self/rel
    for f in tests/bench/*.ast; do
      n=$(basename "$f" .ast); cp "$f" build/self/rel/selfrel_$n.ast; ok=0
      build/self/stage3.exe build build/self/rel/selfrel_$n.ast >/dev/null 2>&1 \
        && cp build/selfrel_$n.asm build/self/rel/$n.asm \
        && build/self/stage3.exe build --release build/self/rel/selfrel_$n.ast >/dev/null 2>&1 \
        && cmp -s build/selfrel_$n.asm build/self/rel/$n.asm || ok=1
      if [ $ok = 0 ]; then pass=$((pass + 1)); note "self[release]/$n"; else fail=$((fail + 1)); echo "FAIL self[release]/$n"; fi
    done
    fi
    want self-stage1 && self_suite stage1 build/self/stage1.exe exec
    want self-stage1-diag && self_suite stage1 build/self/stage1.exe diag
    if want self-stress; then
    # large, deep and malformed programs, given to both compilers
    if bash tools/test_stress.sh build/self/stage3.exe > build/stress.log 2>&1; then
      pass=$((pass + 1)); note "self/stress"
    else
      fail=$((fail + 1)); echo "FAIL self/stress"; grep -E "^FAIL|^stress:" build/stress.log
    fi
    fi
  else
    fail=$((fail + 1)); echo "FAIL self/bootstrap_stage2_equals_stage3"; tail -20 build/bootstrap.log
  fi
fi
fi  # self

echo
echo "passed: $pass   failed: $fail"
[ $fail -eq 0 ] || exit 1
