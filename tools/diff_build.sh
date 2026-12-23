#!/usr/bin/env bash
# Differential test of incremental builds: random programs of several files are
# edited at random and built again with the cache; each time the executable must
# be, byte for byte, the one that a build without the cache makes, and a source
# that does not compile must give the same messages.
#   bash tools/diff_build.sh [FIRST_SEED] [COUNT] [EDITS]      (1 40 6)
#   SELF=...   the compiler written in Astra (build/self/astrac.exe)
# The programs are those of tools/diff_test.sh with OPT=1 (odd seeds) and EXT=1.
# Every third project is built without the optimizer. What fails is kept in
# build/diffbuild/fail_<seed>.
cd "$(dirname "$0")/.."
ROOT="$(pwd -W 2>/dev/null || pwd)"
FIRST=${1:-1}; COUNT=${2:-40}; EDITS=${3:-6}; WORKERS=${JOBS:-4}
C=${SELF:-build/self/astrac.exe}; case $C in /*|?:*) ;; *) C="$ROOT/$C" ;; esac
eval "$(sed -n '/^r() {/,/^worker() {/p' tools/diff_test.sh | sed '$d')"
W="$ROOT/build/diffbuild"; rm -rf "$W"; mkdir -p "$W"

edit_file() { # one random edit of file $1
  local n k; n=$(wc -l < "$1"); r $n; k=$((R + 1)); r 8
  case $R in
    0) echo "// note $k" >> "$1" ;;
    1) sed -i "${k}d" "$1" ;;                                 # often an error
    2) sed -i "${k}p" "$1" ;;
    3) sed -i "${k}s/^/\n/" "$1" ;;                           # only moves lines
    *) awk -v from=$k -v v=$((k % 9 + 1)) '                   # another number
         { if (!done && NR >= from && $0 !~ /^(#use|struct|global Int\[|.*Int\[)/ && match($0, /[^A-Za-z_0-9.\[][0-9]+/)) {
             $0 = substr($0, 1, RSTART) v substr($0, RSTART + RLENGTH); done = 1 } print }' "$1" > "$1.new" && mv "$1.new" "$1" ;;
  esac
}
messages() { grep -v '^\[./4\]\|^Built\|^app \|^Up to date' "$1"; }

worker() {
  local k=$1 seed e f files good=0 errors=0 bad=0 reused=0 a b
  mkdir -p "$W/w$k"; cd "$W/w$k" || exit 1
  for ((seed = FIRST + k; seed < FIRST + COUNT; seed += WORKERS)); do
    if [ $((seed % 2)) = 1 ]; then opt_program $seed; else EXT=1; program $seed; fi
    rm -rf p; mkdir -p p/src; printf '%s\n' "$OUT" > one.ast
    awk -v seed=$seed -v dir=p/src -f "$ROOT/tools/split_modules.awk" one.ast
    printf '[package]\nname = "app"\n[build]\nentry = "src/p.ast"\nprofile = "release"\n[build.release]\noptimize = %s\n' $([ $((seed % 3)) = 0 ] && echo false || echo true) > p/astra.toml
    cp -r p/src before
    for ((e = 0; e <= EDITS; e++)); do
      if [ $e -gt 0 ]; then
        r 6
        if [ $R = 0 ]; then rm -rf p/src; cp -r before p/src      # back to an earlier state
        else files=(p/src/*.ast); r ${#files[@]}; edit_file "${files[$R]}"; fi
      fi
      "$C" build p > inc.txt 2>&1 < /dev/null; a=$?
      "$C" build p --no-cache -o fresh.exe > new.txt 2>&1 < /dev/null; b=$?
      if [ $a != $b ] || { [ $a = 0 ] && ! cmp -s p/build/release/app.exe fresh.exe; } || { [ $a != 0 ] && [ "$(messages inc.txt)" != "$(messages new.txt)" ]; } || [ $a -gt 1 ]; then
        echo "FAIL seed $seed edit $e: exit $a and $b"; bad=$((bad + 1)); rm -rf "$W/fail_$seed"; cp -r . "$W/fail_$seed"; break
      fi
      if [ $a = 0 ]; then good=$((good + 1)); else errors=$((errors + 1)); fi
      reused=$((reused + $(sed -n 's/^\[2\/4\] Cache: \([0-9]*\) .*/\1/p' inc.txt | grep . || echo 0)))
    done
    rm -rf before
  done
  echo "$good $errors $bad $reused" > "$W/result_$k"
}
for ((k = 0; k < WORKERS; k++)); do worker $k & done
wait
cat "$W"/result_* | awk '{ g += $1; e += $2; b += $3; u += $4 } END { print "same executable: " g "   same errors: " e "   different: " b "   objects reused: " u; exit b != 0 || g == 0 || u == 0 || NR != '$WORKERS' }'
