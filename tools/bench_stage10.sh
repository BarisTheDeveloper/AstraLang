#!/usr/bin/env bash
# Stage 10 benchmark: six compiler configurations on the same programs.
#   bash tools/bench_stage10.sh [old-astrac.exe]       (run from the repo root)
# Configurations (one executable per configuration, so none can overwrite another):
#   seed       build/astra.exe build              the NASM compiler, IR backend, optimized
#   seed-noopt build/astra.exe build --no-opt
#   seed-ast   build/astra.exe build --ast        the old AST backend
#   base   the compiler written in Astra as it was at the end of Stage 9 (3fe8130), kept fixed
#   self       build/self/astrac.exe build        the same, now
#   self-noopt build/self/astrac.exe build --no-opt
# Compile time, generated assembly size, executable size and run time are
# separate tables. Every sample is printed; so are the median and the best.
# Runs are interleaved: round 1 of every configuration, then round 2, ...
# Wall times come from `date` around the process, so each has about 5-20 ms of
# process-start overhead. Run it on an idle machine.
OLD=${1:-build/self/astrac_s9.exe}
NEW=build/self/astrac.exe
CREPS=${CREPS:-5}; RREPS=${RREPS:-7}
W=build/self/bench10; rm -rf $W; mkdir -p $W
# the seed refuses to rebuild a name whose recorded source still exists
# (build/<name>.owner), so a previous run's ownership files must go
for c in seed seed-noopt seed-ast base self self-noopt; do rm -f build/${c}_*.owner build/${c}_*.exe build/${c}_*.asm build/${c}_*.obj build/own_$c.*; done
CFG=(seed seed-noopt seed-ast base self self-noopt)
cmd_of() { case $1 in
  seed) echo "build/astra.exe build";; seed-noopt) echo "build/astra.exe build --no-opt";;
  seed-ast) echo "build/astra.exe build --ast";; base) echo "$OLD build";;
  self) echo "$NEW build";; self-noopt) echo "$NEW build --no-opt";; esac; }
now() { date +%s%N; }
med() { printf '%s\n' "$@" | sort -n | sed -n "$(( ($# + 1) / 2 ))p"; }
best() { printf '%s\n' "$@" | sort -n | head -1; }
{ printf 'process main() {\n    Int a = 1;\n'
  for ((i = 0; i < 4000; i++)); do printf '    a = (a * 31 + %d) %% 1000003;\n' $i; done
  printf '    io.println(a);\n}\n'; } > $W/largefn.ast
{ for ((i = 0; i < 1000; i++)); do printf 'process f%d(Int x) -> Int { Int s = 0; for (Int i = 0; i < x; i++) { s += i * %d; } return s; }\n' $i $((i + 1)); done
  printf 'process main() { io.println(f999(100)); }\n'; } > $W/manyfn.ast
cp tests/bench/*.ast $W/
PROGS=$(ls $W/*.ast | xargs -n1 basename | sed 's/\.ast$//')
echo "== compile time (ms): samples, median, best =="
for p in $PROGS; do
  for c in "${CFG[@]}"; do cp $W/$p.ast $W/${c}_$p.ast; done
  for ((r = 0; r < CREPS; r++)); do
    for c in "${CFG[@]}"; do
      a=$(now); $(cmd_of $c) $W/${c}_$p.ast >/dev/null 2>&1; rc=$?; b=$(now)
      [ $rc = 0 ] || echo "BUILD FAILED $c $p"
      eval "T_${c//-/_}_$r=$(( (b - a) / 1000000 ))"
    done
  done
  for c in "${CFG[@]}"; do
    v=(); for ((r = 0; r < CREPS; r++)); do eval "v+=(\$T_${c//-/_}_$r)"; done
    printf '%-9s %-10s samples %-34s median %5d best %5d\n' $p $c "${v[*]}" $(med ${v[@]}) $(best ${v[@]})
  done
done
echo; echo "== generated assembly and executable size (bytes) =="
for p in $PROGS; do for c in "${CFG[@]}"; do
  printf '%-9s %-10s asm %8d exe %8d\n' $p $c $(wc -c < build/${c}_$p.asm) $(wc -c < build/${c}_$p.exe)
done; done
echo; echo "== run time (ms): samples, median, best; output compared with the seed's =="
for p in $PROGS; do
  [ $p = largefn ] || [ $p = manyfn ] || true
  for ((r = 0; r < RREPS; r++)); do
    for c in "${CFG[@]}"; do
      a=$(now); build/${c}_$p.exe > $W/out_${c}_$p.txt 2>&1; b=$(now)
      eval "R_${c//-/_}_$r=$(( (b - a) / 1000000 ))"
    done
  done
  for c in "${CFG[@]}"; do
    v=(); for ((r = 0; r < RREPS; r++)); do eval "v+=(\$R_${c//-/_}_$r)"; done
    same=same; cmp -s $W/out_${c}_$p.txt $W/out_seed_$p.txt || same=OUTPUT-DIFFERS
    printf '%-9s %-10s samples %-40s median %5d best %5d %s\n' $p $c "${v[*]}" $(med ${v[@]}) $(best ${v[@]}) $same
  done
done
echo; echo "== compiling the compiler's own source (ms): samples, median, best =="
cat selfhost/*.ast | tr -d '\r' > $W/own.ast
SREPS=${SREPS:-3}
for c in seed base self self-noopt; do
  for ((r = 0; r < SREPS; r++)); do cp $W/own.ast $W/own_$c.ast; done
done
for ((r = 0; r < SREPS; r++)); do
  for c in seed base self self-noopt; do
    a=$(now); $(cmd_of $c) $W/own_$c.ast >/dev/null 2>&1; rc=$?; b=$(now)
    [ $rc = 0 ] || echo "BUILD FAILED $c own"
    eval "O_${c//-/_}_$r=$(( (b - a) / 1000000 ))"
  done
done
for c in seed base self self-noopt; do
  v=(); for ((r = 0; r < SREPS; r++)); do eval "v+=(\$O_${c//-/_}_$r)"; done
  printf '%-10s samples %-24s median %6d best %6d   asm %8d exe %8d\n' $c "${v[*]}" $(med ${v[@]}) $(best ${v[@]}) $(wc -c < build/own_$c.asm) $(wc -c < build/own_$c.exe)
done
echo; echo "== peak working set of the compiler process on its own source (MB, polled every 10 ms) =="
peak() { powershell -NoProfile -ExecutionPolicy Bypass -File tools/peak_mem.ps1 "$@" | tr -d "\r"; }
for c in seed base self self-noopt; do
  cp $W/own.ast $W/mem_$c.ast
  set -- $(cmd_of $c); exe=$1; shift
  printf '%-10s peak %s MB\n' $c "$(peak "$exe" "$@" $W/mem_$c.ast)"
done
echo; echo "== clean build of the seed (tools/build_compiler.sh), (ms) =="
for r in 1 2 3; do a=$(now); bash tools/build_compiler.sh >/dev/null 2>&1; b=$(now); printf 'run %d: %d ms\n' $r $(( (b - a) / 1000000 )); done
git checkout -q -- runtime/runtime.obj 2>/dev/null
