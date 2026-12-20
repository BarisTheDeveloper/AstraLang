#!/bin/bash
# tools/bench.sh LABEL [FLAGS...] -- compile and run every tests/bench program
# with the given astra flags; prints one table row per program (medians).
# Compile phases are taken from the CLI: `check` is the front end, `check --ir`
# adds lowering and code generation, `build` adds nasm and the linker.
# Run from the repo root. Sources are copied to build/bench_<label>_<name>.ast
# so that two labels can run at the same time.
label="$1"; shift
flags="$*"
med() { printf '%s\n' "$@" | sort -n | sed -n "$(( ($# + 1) / 2 ))p"; }
ms() { local a b; a=$(date +%s%N); "$@" >/dev/null 2>&1; b=$(date +%s%N); echo $(( (b - a) / 1000000 )); }
mkdir -p build
gen() {  # large generated programs
  { printf 'process main() {\n    Int a = 1;\n'
    for ((i = 0; i < 4000; i++)); do printf '    a = (a * 31 + %d) %% 1000003;\n' $i; done
    printf '    io.println(a);\n}\n'; } > build/bench_${label}_largefn.ast
  { for ((i = 0; i < 250; i++)); do printf 'process f%d(Int x) -> Int { return x * %d + f%d(x - 1); }\n' $i $((i + 1)) $((i > 0 ? i - 1 : 0)); done | sed 's/f0(x - 1)/x/'
    printf 'process main() { io.println(f249(3)); }\n'; } > build/bench_${label}_manyfn.ast
  { printf 'process main() {\n'
    for ((i = 0; i < 6000; i++)); do printf '    Int v%d = %d;\n    if (v%d %% 3 == 0) { io.println(v%d); }\n' $i $i $i $i; done
    printf '}\n'; } > build/bench_${label}_largesrc.ast
}
gen
printf '%-9s %7s %7s %9s %9s %9s %7s\n' program front codegen nasm+link asm_B exe_B run_ms
for src in tests/bench/*.ast build/bench_${label}_largefn.ast build/bench_${label}_manyfn.ast build/bench_${label}_largesrc.ast; do
  n=$(basename "$src" .ast); n=${n#bench_${label}_}
  [ "$src" = "tests/bench/$n.ast" ] && cp "$src" build/bench_${label}_$n.ast
  f=build/bench_${label}_$n.ast; b=build/bench_${label}_$n
  c1=(); c2=(); c3=(); r=()
  for k in 1 2 3; do [ "$n" = largesrc ] && [ $k -gt 1 ] && break; c1+=($(ms build/astra.exe check $f)); c2+=($(ms build/astra.exe check $flags $f)); c3+=($(ms build/astra.exe build $flags $f)); done
  [ -f $b.exe ] || { echo "$n: BUILD FAILED"; continue; }
  runs=5; [ "$n" = largefn -o "$n" = manyfn -o "$n" = largesrc ] && runs=2
  for ((k = 0; k < runs; k++)); do r+=($(ms $b.exe)); done
  m1=$(med "${c1[@]}"); m2=$(med "${c2[@]}"); m3=$(med "${c3[@]}")
  printf '%-9s %7d %7d %9d %9d %9d %7d\n' $n $m1 $((m2 > m1 ? m2 - m1 : 0)) $((m3 > m2 ? m3 - m2 : 0)) $(wc -c < $b.asm) $(wc -c < $b.exe) $(med "${r[@]}")
done
