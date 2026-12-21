#!/usr/bin/env bash
# Seed against the compiler written in Astra, run from the repo root:
#   bash tools/bench_selfhost.sh LABEL [compiler]
# For every tests/bench program and two generated large ones: compile time,
# asm and exe size, peak compiler memory, run wall time and CPU time. Runs are
# interleaved (seed, self, seed, self ...) and the median is printed.
# Run it on an idle machine. Peak memory is sampled, so it is a lower bound.
label=${1:?label}; C=${2:-build/self/astrac.exe}
W=build/self/bench_$label; rm -rf $W; mkdir -p $W
ms() { local a b; a=$(date +%s%N); "$@" >/dev/null 2>&1; b=$(date +%s%N); echo $(( (b - a) / 1000000 )); }
med() { printf '%s\n' "$@" | sort -n | sed -n "$(( ($# + 1) / 2 ))p"; }
# prints "peak-working-set-KiB cpu-ms" of one run
probe() { powershell -NoProfile -Command '$p = Start-Process -FilePath $env:P_EXE -ArgumentList $env:P_ARGS -PassThru -NoNewWindow -RedirectStandardOutput $env:P_OUT; $null = $p.Handle; $m = 0; while (-not $p.HasExited) { $p.Refresh(); try { if ($p.PeakWorkingSet64 -gt $m) { $m = $p.PeakWorkingSet64 } } catch {} ; Start-Sleep -Milliseconds 5 }; "{0} {1}" -f [int]($m / 1024), [int]$p.TotalProcessorTime.TotalMilliseconds' | tr -d '\r'; }
{ printf 'process main() {\n    Int a = 1;\n'
  for ((i = 0; i < 4000; i++)); do printf '    a = (a * 31 + %d) %% 1000003;\n' $i; done
  printf '    io.println(a);\n}\n'; } > $W/largefn.ast
{ for ((i = 0; i < 1000; i++)); do printf 'process f%d(Int x) -> Int { Int s = 0; for (Int i = 0; i < x; i++) { s += i * %d; } return s; }\n' $i $((i + 1)); done
  printf 'process main() { io.println(f999(100)); }\n'; } > $W/manyfn.ast
for f in tests/bench/*.ast; do cp $f $W/; done
printf '%-9s %6s %6s %8s %8s %8s %8s %7s %7s %6s %6s %6s %6s\n' program cc_S cc_A asm_S asm_A exe_S exe_A mem_S mem_A run_S run_A cpu_S cpu_A
for f in $W/*.ast; do
    n=$(basename $f .ast)
    cp $f $W/s${label}_$n.ast; cp $f $W/a${label}_$n.ast
    cs=(); ca=()
    for k in 1 2 3; do cs+=($(ms build/astra.exe build $W/s${label}_$n.ast)); ca+=($(ms $C build $W/a${label}_$n.ast)); done
    [ -f build/s${label}_$n.exe ] && [ -f build/a${label}_$n.exe ] || { echo "$n: build failed"; continue; }
    ms_=$(P_EXE="$(cygpath -w build/astra.exe)" P_ARGS="build $W/s${label}_$n.ast" P_OUT="$(cygpath -w $W/probe.out)" probe | cut -d' ' -f1)
    ma=$(P_EXE="$(cygpath -w $C)" P_ARGS="build $W/a${label}_$n.ast" P_OUT="$(cygpath -w $W/probe.out)" probe | cut -d' ' -f1)
    rs=(); ra=(); us=(); ua=()
    for k in 1 2 3 4 5; do rs+=($(ms build/s${label}_$n.exe)); ra+=($(ms build/a${label}_$n.exe)); done
    for k in 1 2 3; do
        us+=($(P_EXE="$(cygpath -w build/s${label}_$n.exe)" P_ARGS=" " P_OUT="$(cygpath -w $W/s.out)" probe | cut -d' ' -f2))
        ua+=($(P_EXE="$(cygpath -w build/a${label}_$n.exe)" P_ARGS=" " P_OUT="$(cygpath -w $W/a.out)" probe | cut -d' ' -f2))
    done
    cmp -s $W/s.out $W/a.out || echo "$n: OUTPUT DIFFERS"
    printf '%-9s %6d %6d %8d %8d %8d %8d %7s %7s %6d %6d %6d %6d\n' $n $(med ${cs[@]}) $(med ${ca[@]}) \
        $(wc -c < build/s${label}_$n.asm) $(wc -c < build/a${label}_$n.asm) $(wc -c < build/s${label}_$n.exe) $(wc -c < build/a${label}_$n.exe) \
        $ms_ $ma $(med ${rs[@]}) $(med ${ra[@]}) $(med ${us[@]}) $(med ${ua[@]})
done
# the compiler compiling itself
cat selfhost/*.ast | tr -d '\r' > $W/self${label}_s.ast; cp $W/self${label}_s.ast $W/self${label}_a.ast
echo "self-compile ms: seed $(ms build/astra.exe build $W/self${label}_s.ast), self $(ms $C build $W/self${label}_a.ast)"
