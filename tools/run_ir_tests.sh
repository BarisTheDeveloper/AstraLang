#!/usr/bin/env bash
# Run the executable fixtures through the IR backend (astra build --ir) and
# compare stdout, stderr and the exit code with what the fixture expects.
#   bash tools/run_ir_tests.sh [--release|--no-opt|--ast] [--verbose]
# tests/irrun programs run on the AST backend too, so the two are compared.
# SHARD=k/n takes every n-th fixture, from the k-th (0-based).
# Eight workers (or WORKERS=n, at most 10), each in its own directory under build/irshard, because astra
# writes to build\ relative to the current directory and holds a lock there.
# Prints "FAIL <name>" lines and a final "passed: N failed: M".
cd "$(dirname "$0")/.."
ROOT="$(pwd -W 2>/dev/null || pwd)"
ASTRA="$ROOT/build/astra.exe"
MODE_FLAG=""; MODE_NAME=debug
for a in "$@"; do [ "$a" = "--release" ] && { MODE_FLAG="--release"; MODE_NAME=release; }; [ "$a" = "--no-opt" ] && { MODE_FLAG="--no-opt"; MODE_NAME=noopt; }; [ "$a" = "--ast" ] && { MODE_FLAG=""; MODE_NAME=ast; }; done
W="$ROOT/build/irshard-$MODE_NAME"
rm -rf "$W"; mkdir -p "$W"
ls "$ROOT"/tests/run/*.ast "$ROOT"/tests/modules/run/*.ast "$ROOT"/tests/std/*.ast "$ROOT"/tests/std/runtime/*.ast "$ROOT"/tests/runtime/*.ast "$ROOT"/tests/lifetime/pos/*.ast \
   "$ROOT"/tests/warnings/*.ast "$ROOT"/tests/irrun/*.ast > "$W/all.txt"
awk -v k="${SHARD:-0/1}" 'BEGIN { split(k, s, "/") } (NR - 1) % s[2] == s[1]' "$W/all.txt" > "$W/list.txt"
WORKERS=${WORKERS:-8}

worker() {
  i=$1; cd "$W/$i" || exit 1
  awk -v i="$i" -v n=$WORKERS 'NR%n==i' "$W/list.txt" | while read -r f; do
    b=$(basename "${f%.ast}")
    backends="ir"; case $f in */tests/irrun/*) backends="ast ir";; esac
    [ $MODE_NAME = ast ] && backends="ast"
    for be in $backends; do
      flag="--ast"; [ $be = ir ] && flag="--ir $MODE_FLAG"
      out=$(timeout 120 "$ASTRA" build $flag "$(cygpath -w "$f")" 2>&1 </dev/null) \
        || { echo "FAIL ir/$MODE_NAME/$be/$b (build: $(echo "$out" | head -2 | tr '\n' ' '))"; continue; }
      timeout 60 "build/$b.exe" >out.txt 2>err.txt </dev/null; rc=$?; got=$(tr -d "\r" < out.txt)
      want=0; [ -f "${f%.ast}.exit" ] && want=$(tr -d '\r' < "${f%.ast}.exit")
      ok=1
      case $f in */tests/warnings/*) ;; *) [ "$rc" = "$want" ] || ok=0;; esac
      if [ -f "${f%.ast}.expected" ]; then
        [ "$got" = "$(tr -d '\r' < "${f%.ast}.expected")" ] || ok=0
      fi
      if [ -f "${f%.ast}.expected_stderr" ]; then
        [ "$(tr -d '\r' < err.txt)" = "$(tr -d '\r' < "${f%.ast}.expected_stderr")" ] || ok=0
      else
        case $f in */tests/run/*|*/tests/modules/run/*|*/tests/std/[!r]*|*/tests/irrun/*) [ -s err.txt ] && ok=0;; esac
      fi
      if [ $ok = 1 ]; then echo "PASS"; else echo "FAIL ir/$MODE_NAME/$be/$b (rc=$rc want=$want)"; fi
    done
  done > "$W/$i.out"
}
for i in $(seq 0 $((WORKERS-1))); do mkdir -p "$W/$i"; worker $i & done
wait
cat "$W"/?.out | grep -v '^PASS$'
echo "passed: $(cat "$W"/?.out | grep -c '^PASS$')   failed: $(cat "$W"/?.out | grep -c '^FAIL')"
