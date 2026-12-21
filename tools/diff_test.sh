#!/usr/bin/env bash
# Differential test: generate random programs and require the AST backend, the
# IR backend and the IR backend with --no-opt to print the same, and to exit
# with the same code.
#   bash tools/diff_test.sh [FIRST_SEED] [COUNT]
# A seed always gives the same program; a mismatching program is kept in
# build/difftest/fail_<seed>.ast.
cd "$(dirname "$0")/.."
ROOT="$(pwd -W 2>/dev/null || pwd)"
ASTRA="$ROOT/build/astra.exe"
FIRST=${1:-1}
COUNT=${2:-120}
WORKERS=4
W="$ROOT/build/difftest"
mkdir -p "$W"; rm -rf "$W"/w? "$W"/fail_* "$W"/result_*

r() { R=$((RANDOM % $1)); }

# int_expr DEPTH -> E. Divisors are never zero, shift counts stay in range and
# array indexes in bounds, so a program fails only if a backend is wrong.
int_expr() {
  local d=$1 a b
  if [ $d -le 0 ]; then
    r 8
    case $R in
      0) r 200; E="$((R - 100))" ;;
      1) r 5; E="g$R" ;;
      2) r 4; E="arr[$R]" ;;
      3) r 4; E="s.f$R" ;;
      *) r 6; E="v$R" ;;
    esac
    case $E in g[0-9]*) E="g$((${E#g} % 2))" ;; s.f*) E="s.f$((${E#s.f} % 2))" ;; esac
    return
  fi
  r 14
  case $R in
    0) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a + $E)" ;;
    1) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a - $E)" ;;
    2) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a * $E)" ;;
    3) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a / ($E % 7 + 8))" ;;
    4) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a % ($E % 9 + 10))" ;;
    5) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a & $E)" ;;
    6) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a | $E)" ;;
    7) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a ^ $E)" ;;
    8) int_expr $((d-1)); a=$E; r 64; E="($a << $R)" ;;
    9) int_expr $((d-1)); a=$E; r 64; E="($a >> $R)" ;;
    10) int_expr $((d-1)); E="(0 - $E)" ;;
    11) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="mix($a, $E)" ;;
    12) int_expr $((d-1)); E="arr[($E % 4 + 4) % 4]" ;;
    13) int_expr 0; a=$E; int_expr $((d-1)); E="($a + $E * $a)" ;;
  esac
}
bool_expr() {
  local d=$1 a op
  r 6; op=$R
  if [ $d -le 0 ] || [ $op -le 2 ]; then
    int_expr 1; a=$E; int_expr 1
    r 6
    case $R in 0) E="$a == $E" ;; 1) E="$a != $E" ;; 2) E="$a < $E" ;; 3) E="$a <= $E" ;; 4) E="$a > $E" ;; 5) E="$a >= $E" ;; esac
  elif [ $op = 3 ]; then bool_expr $((d-1)); a=$E; bool_expr $((d-1)); E="($a && $E)"
  elif [ $op = 4 ]; then bool_expr $((d-1)); a=$E; bool_expr $((d-1)); E="($a || $E)"
  else bool_expr $((d-1)); E="!($E)"; fi
}
float_expr() {
  local d=$1 a
  if [ $d -le 0 ]; then
    r 5
    case $R in 0) E="x0" ;; 1) E="x1" ;; 2) E="x2" ;; 3) r 40; E="$((R)).25" ;; 4) E="0.0" ;; esac
    return
  fi
  r 4
  case $R in
    0) float_expr $((d-1)); a=$E; float_expr $((d-1)); E="($a + $E)" ;;
    1) float_expr $((d-1)); a=$E; float_expr $((d-1)); E="($a - $E)" ;;
    2) float_expr $((d-1)); a=$E; float_expr $((d-1)); E="($a * $E)" ;;
    3) float_expr $((d-1)); a=$E; float_expr $((d-1)); E="($a / $E)" ;;
  esac
}
stmt() {
  local d=$1 pad=$2 n
  r 12
  case $R in
    0|1|2) r 6; n=$R; int_expr 3; OUT+="${pad}v$n = $E;"$'\n' ;;
    3) r 2; n=$R; int_expr 2; OUT+="${pad}g$n += $E;"$'\n' ;;
    4) r 4; n=$R; int_expr 2; OUT+="${pad}arr[$n] = $E;"$'\n' ;;
    5) r 2; n=$R; int_expr 2; OUT+="${pad}s.f$n = $E;"$'\n' ;;
    6) r 3; n=$R; float_expr 2; OUT+="${pad}x$n = $E;"$'\n' ;;
    7) if [ $d -gt 0 ]; then
         bool_expr 2; OUT+="${pad}if ($E) {"$'\n'; stmt $((d-1)) "$pad    "; stmt $((d-1)) "$pad    "
         OUT+="${pad}} else {"$'\n'; stmt $((d-1)) "$pad    "; OUT+="${pad}}"$'\n'
       else int_expr 2; OUT+="${pad}io.println($E);"$'\n'; fi ;;
    8) if [ $d -gt 0 ]; then
         LOOP=$((LOOP+1)); n=$LOOP; r 5
         OUT+="${pad}for (Int i$n = 0; i$n < $((R+2)); i$n++) {"$'\n'
         stmt $((d-1)) "$pad    "; stmt $((d-1)) "$pad    "
         r 3; if [ $R = 0 ]; then bool_expr 1; OUT+="$pad    if ($E) { continue; }"$'\n'; fi
         stmt $((d-1)) "$pad    "
         OUT+="${pad}}"$'\n'
       fi ;;
    9) r 6; n=$R; OUT+="${pad}{ Ptr[Int] p = &v$n; *p = *p + 3; io.println(*p); }"$'\n' ;;
    10) r 6; n=$R; bool_expr 2; OUT+="${pad}{ Bool c = $E; if (c) { v$n++; } io.println(c); }"$'\n' ;;
    11) float_expr 2; local a=$E; float_expr 2; OUT+="${pad}io.println($a < $E); io.println($a == $E);"$'\n' ;;
  esac
}
program() {
  local i
  RANDOM=$1; LOOP=0
  OUT='#use std.io
struct S { Int f0; Int f1; }
global Int g0 = 3;
global Int g1 = -7;
process mix(Int a, Int b) -> Int { g0 += 1; return (a ^ (b << 1)) - g0; }
process main() {
    Int v0 = 1; Int v1 = -2; Int v2 = 300; Int v3 = 4000000000; Int v4 = 0; Int v5 = -9;
    Float x0 = 1.5; Float x1 = -0.25; Float x2 = 100.0;
    Int[4] arr; arr[0] = 5; arr[1] = -6; arr[2] = 7; arr[3] = 8;
    S s; s.f0 = 11; s.f1 = -12;
'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do stmt 2 "    "; done
  OUT+='    io.println(v0); io.println(v1); io.println(v2); io.println(v3); io.println(v4); io.println(v5);
    io.println(x0); io.println(x1); io.println(x2); io.println(g0); io.println(g1);
    io.println(arr[0] + arr[1] * 3 + arr[2] * 5 + arr[3] * 7); io.println(s.f0); io.println(s.f1);
}'
}

worker() {
  local k=$1 seed src be flag rc ref ran=0 bad=0
  mkdir -p "$W/w$k/build"; cd "$W/w$k" || exit 1
  for ((seed = FIRST + k; seed < FIRST + COUNT; seed += WORKERS)); do
    program $seed
    src="p.ast"; printf '%s\n' "$OUT" > "$src"
    ref=""
    for be in --ast "--ir" "--ir --no-opt"; do
      if ! timeout 120 "$ASTRA" build $be "$src" > build.log 2>&1; then
        echo "FAIL seed $seed: build $be: $(head -3 build.log | tr '\n' ' ')"; bad=$((bad+1)); cp "$src" "$W/fail_$seed.ast"; continue 2
      fi
      got="$(timeout 60 build/p.exe 2>&1 </dev/null | tr -d '\r')"; rc=$?
      got="$rc|$got"
      if [ -z "$ref" ]; then ref="$got"
      elif [ "$got" != "$ref" ]; then
        echo "FAIL seed $seed: $be differs from --ast"; bad=$((bad+1)); cp "$src" "$W/fail_$seed.ast"; continue 2
      fi
    done
    ran=$((ran+1))
  done
  echo "$ran $bad" > "$W/result_$k"
}

for ((k = 0; k < WORKERS; k++)); do worker $k & done
wait
cat "$W"/result_* | awk '{ ok += $1; bad += $2 } END { print "same: " ok "   mismatched: " bad }'
