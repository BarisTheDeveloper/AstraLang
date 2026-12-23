#!/usr/bin/env bash
# Build times of the build system (docs/STAGE12.md, results: STAGE12_BENCH.txt).
#   bash tools/bench_build.sh [RUNS]      (15; the first round is not counted)
# The program is the compiler's own source split into about 20 modules
# (tools/split_modules.awk). Wall-clock time of the whole command, in ms. The
# cases take turns within a round, so that drift affects all of them.
cd "$(dirname "$0")/.." || exit 1
RUNS=${1:-15}; A=$PWD/build/astra.exe; S=$PWD/build/self/astrac.exe
W=build/benchbuild; rm -rf $W; mkdir -p $W/app/src
awk -v seed=1 -v chunks=20 -v dir=$W/app/src -f tools/split_modules.awk build/self/astrac.ast
printf '[package]\nname = "app"\n[build]\nentry = "src/p.ast"\n' > $W/app/astra.toml
cp -r $W/app/src $W/src; cd $W || exit 1
echo "program: $(cat src/*.ast | wc -l) lines, $(ls src | wc -l) files and $(cat src/*.ast | grep '^#use std' | sort -u | wc -l) library modules named; runs: $RUNS"
t() { # CASE COMMAND...
  local n=$1 a b; shift; a=${EPOCHREALTIME/./}; "$@" > out.txt 2>&1 < /dev/null || { echo "FAILED: $n"; tail -5 out.txt; exit 1; }
  b=${EPOCHREALTIME/./}; [ $round -gt 0 ] && echo $(((b - a) / 100)) >> "t.$n"; return 0; }
rebuilt() { [ $round = 1 ] && echo "$1: $(tr -d '\r' < out.txt | grep '^\[2/4\]\|^Up to')" >> notes.txt; }
restore() { rm -rf app/src; cp -r src app/src; }
leaf=$(ls -S src/m*.ast | sed -n 10p | xargs basename)    # a module of middle size
for ((round = 0; round <= RUNS; round++)); do
  t direct_seed_old_form "$A" build src/p.ast
  t direct_astrac_old_form "$S" build src/p.ast
  t direct_astrac_no_opt "$S" build src/p.ast --no-opt
  for p in debug release; do
    restore; rm -rf app/build
    t ${p}_initial "$S" build app --$p; rebuilt ${p}_initial
    t ${p}_unchanged "$S" build app --$p; rebuilt ${p}_unchanged
    echo "// $round" >> app/src/$leaf
    t ${p}_one_module "$S" build app --$p; rebuilt ${p}_one_module
    echo "pub process added$round(Int n) -> Int { return n; }" >> app/src/m1.ast
    t ${p}_dependency "$S" build app --$p; rebuilt ${p}_dependency
    rm app/build/$p/app.exe
    t ${p}_link_only "$S" build app --$p; rebuilt ${p}_link_only
    t ${p}_no_cache "$S" build app --$p --no-cache
  done
  t release_unchanged_through_astra_exe "$A" build app --release
  rm -rf build/cache; t file_release_initial "$S" build --file src/p.ast --release -o one.exe
  t file_release_unchanged "$S" build --file src/p.ast --release -o one.exe
done
printf '%-40s %9s %9s %9s\n' "case (ms)" median min max
for f in $(ls -tr t.*); do sort -n $f | awk -v n=${f#t.} '{ v[NR] = $1 / 10 } END { m = NR % 2 ? v[(NR + 1) / 2] : (v[NR / 2] + v[NR / 2 + 1]) / 2; printf "%-40s %9.1f %9.1f %9.1f\n", n, m, v[1], v[NR] }'; done
echo; cat notes.txt
echo; echo "size of app/build/cache after a debug and a release build with edits: $(du -sk app/build/cache | cut -f1) KB in $(ls app/build/cache/obj/*.obj | wc -l) objects"
echo; echo "all values, ms x 10:"; for f in $(ls -tr t.*); do echo "${f#t.}: $(tr '\n' ' ' < $f)"; done
