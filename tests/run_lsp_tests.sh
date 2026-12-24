#!/usr/bin/env bash
# The language server, the formatter and the VS Code extension (docs/LSP.md).
#   bash tests/run_lsp_tests.sh [--verbose]
# Builds build/self/astra-lsp.exe with build/self/astrac.exe first. Needs Node.js, no
# packages and no network. Output is in build/lsp_tmp/ and build/vscode_tmp/.
cd "$(dirname "$0")/.." || exit 1
pass=0
fail=0
ok() { pass=$((pass + 1)); [ -n "$verbose" ] && echo "ok   $1"; return 0; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
verbose=; [ "${1:-}" = "--verbose" ] && verbose=--verbose
finish() { echo "passed: $pass   failed: $fail"; [ $fail -eq 0 ]; exit; }

command -v node >/dev/null || { bad "lsp/node: Node.js is needed for these tests"; finish; }
mkdir -p build
if bash tools/build_lsp.sh > build/lsp_build.log 2>&1; then
  if grep -q '^warning' build/lsp_build.log; then bad lsp/builds_without_warnings; cat build/lsp_build.log; else ok lsp/builds_without_warnings; fi
else bad lsp/builds; tail -20 build/lsp_build.log; finish; fi

group() { # NAME COMMAND...: its lines and its totals count here
  local name=$1 p f; shift
  "$@" $verbose > "build/lsp_$name.log" 2>&1
  local rc=$?
  grep -A3 '^FAIL' "build/lsp_$name.log" | sed "s/^FAIL /FAIL $name: /"
  [ -n "$verbose" ] && grep '^ok' "build/lsp_$name.log"
  read -r p f < <(sed -n 's/^passed: \([0-9]*\)   failed: \([0-9]*\)\r*$/\1 \2/p' "build/lsp_$name.log" | tail -1)
  if [ -z "$p" ] || { [ "$f" = 0 ] && [ $rc != 0 ]; }; then bad "$name: did not complete"; tail -5 "build/lsp_$name.log"; fi
  pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0}))
}
group server node tests/lsp/run.js
# again, with every text moved on every edit and freed memory overwritten
ASTRA_LSP_TIDY=1 ROUNDS=150 group server_strict node tests/lsp/run.js
# the diagnostics of every fixture are those of `astra check`
if node tests/lsp/compare.js > build/lsp_compare.log 2>&1; then ok lsp/diagnostics_equal_the_compiler; else bad lsp/diagnostics_equal_the_compiler; tail -20 build/lsp_compare.log; fi
group vscode node editors/vscode/test/run.js
finish
