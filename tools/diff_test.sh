#!/usr/bin/env bash
# Differential test: generate random programs and require the AST backend, the
# IR backend and the IR backend with --no-opt to print the same, and to exit
# with the same code.
#   bash tools/diff_test.sh [FIRST_SEED] [COUNT]
# A seed always gives the same program; a mismatching program is kept in
# build/difftest/fail_<seed>.ast.
#   SELF=build/self/astrac.exe  also compare the compiler written in Astra,
#                               optimized and with --no-opt
#   EXT=1                       longer programs: strings, heap, aggregate
#                               arguments and results, recursion, short-circuit
#                               side effects, nested struct copies, deep
#                               expressions, float edge values, runtime traps
# stdout, stderr and the exit code are compared separately.
cd "$(dirname "$0")/.."
ROOT="$(pwd -W 2>/dev/null || pwd)"
ASTRA="$ROOT/build/astra.exe"
FIRST=${1:-1}
COUNT=${2:-120}
WORKERS=4
[ -n "$SELF" ] && case $SELF in /*|?:*) ;; *) SELF="$ROOT/$SELF" ;; esac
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
# the EXT statements and the trap a program may end with
ext_stmt() {
  local n m
  r 15
  case $R in
    0) r 2; n=$R; r 4; m=$R; int_expr 1
       case $m in 0) OUT+="    t$n = \"alpha\";"$'\n' ;; 1) OUT+="    t$n = \"\";"$'\n' ;;
                  2) OUT+="    t$n = t$((1-n));"$'\n' ;; 3) OUT+="    t$n = pick($E);"$'\n' ;; esac
       OUT+="    io.println(t$n); io.println(t0 == t1); io.println(t$n != \"alpha\");"$'\n' ;;
    1) int_expr 2; OUT+="    s = bump(s, $E); io.println(s.f0); io.println(s.f1);"$'\n' ;;
    2) int_expr 2; OUT+="    { Ptr[S] h = new S; (*h).f0 = $E; io.println((*h).f1); (*h).f1 = 4; s = bump(*h, 2); *h = s; io.println((*h).f0); delete h; }"$'\n' ;;
    3) r 6; n=$R; int_expr 2; OUT+="    poke(&v$n, $E); io.println(v$n);"$'\n' ;;
    4) int_expr 1; OUT+="    { Int[4] c = twist(arr, $E); io.println(total(arr)); io.println(total(c)); arr = twist(c, 1); }"$'\n' ;;
    5) int_expr 2; OUT+="    { Char ch = 'k'; if (($E) % 2 == 0) { ch = 'm'; } io.println(ch); io.println(ch == 'm'); }"$'\n' ;;
    6) r 2; n=$R; int_expr 2; OUT+="    { S[3] many; many[2] = s; many[1] = bump(many[2], $E); g$n = many[1].f0; io.println(many[1].f1); }"$'\n' ;;
    7) int_expr 1; OUT+="    io.println(rec((($E) % 40 + 40) % 40, 1));"$'\n' ;;
    8) bool_expr 1; local a=$E; bool_expr 1; r 2
       if [ $R = 0 ]; then n="&&"; else n="||"; fi
       OUT+="    { Bool c = (tick($a)) $n (tick($E)); io.println(c); io.println(g0); }"$'\n' ;;
    9) int_expr 2; OUT+="    { T a; a.in = s; a.list[1] = $E; T b = a; b.in.f0 += 1; b.list[1] -= 1; io.println(a.in.f0 - b.in.f0); io.println(a.list[1] - b.list[1]); Ptr[T] q = new T; *q = b; (*q).in = bump(b.in, 1); io.println((*q).in.f1); io.println(b.in.f1); delete q; }"$'\n' ;;
    10) int_expr 1; m=$E; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do m="($m * 3 - (v1 + $n))"; done; OUT+="    io.println($m);"$'\n' ;;
    # shapes the optimizer rewrites: immediates and identities ...
    12) r 6; n=$R; int_expr 2; m=$E
        local k
        for k in "+ 0" "- 0" "* 1" "* 0" "* 8" "* 7" "/ 1" "% 1" "/ 7" "% 7" "| 0" "& 0" "^ 0" "<< 3" ">> 3" "+ 2147483647" "- 2147483647" "* 1073741824"; do
            OUT+="    io.println(($m) $k);"$'\n'; done
        OUT+="    io.println(0 - v$n); io.println(v$n <= 5); io.println(v$n >= -3); io.println(v$n != 0);"$'\n' ;;
    # ... repeated computations and overwritten stores ...
    13) r 6; n=$R; int_expr 2; m=$E; r 4; local i=$R
        OUT+="    { Int w = 1; w = v$n; Int old = w; w = $m; io.println(old + w); Ptr[Int] p = &old; old = 5; *p = *p + w; old = old + 0; io.println(old); arr[$i] = arr[$i] + arr[$i]; io.println(($m) - ($m)); io.println(arr[$i] * arr[$i]); g0 = w; w = g0; g0 += 1; io.println(g0 - w); }"$'\n' ;;
    # ... and negated conditions in loops
    14) r 9; n=$R; bool_expr 1; m=$E
        OUT+="    { Int c = 0; while (c <= $n) { if (!($m)) { c += 1; continue; } if (c != 3) { c += 1; } else { c += 2; } } io.println(c); for (Int j = $n; j >= 0; j--) { if (!!(j >= 2)) { c += j; } } io.println(c); }"$'\n' ;;
    11) r 3; n=$R; float_expr 2; OUT+="    { Float big = $E / 0.0; Float nan = 0.0 / 0.0; io.println(big); io.println(-big); io.println(nan == nan); io.println(x$n < nan); io.println(x$n / (x$n - x$n)); io.println(-0.0); io.eprintln(x$n); }"$'\n' ;;
  esac
}
ext_trap() {
  r 9
  case $R in
    0) OUT+='    { Int k = v2 % 9; io.println(arr[k]); }'$'\n' ;;
    1) OUT+='    io.println(v3 / (v0 % 3));'$'\n' ;;
    2) OUT+='    { Ptr[Int] z = null; if (v1 % 2 == 0) { z = &v1; } io.println(*z); }'$'\n' ;;
    3) OUT+='    io.println(v3 << (v2 % 80));'$'\n' ;;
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
  if [ -n "$EXT" ]; then
    OUT+='    String t0 = "x"; String t1;'$'\n'
    for i in 1 2 3 4 5 6 7 8 9 10; do ext_stmt; stmt 1 "    "; done
    ext_trap
  fi
  OUT+='    io.println(v0); io.println(v1); io.println(v2); io.println(v3); io.println(v4); io.println(v5);
    io.println(x0); io.println(x1); io.println(x2); io.println(g0); io.println(g1);
    io.println(arr[0] + arr[1] * 3 + arr[2] * 5 + arr[3] * 7); io.println(s.f0); io.println(s.f1);
}'
  if [ -n "$EXT" ]; then
    OUT+='
struct T { S in; Int[3] list; }
process rec(Int n, Int acc) -> Int { if (n <= 0) { return acc; } return rec(n - 1, acc * 31 + n) ^ n; }
process tick(Bool b) -> Bool { g0 += 1000; io.eprintln(g0); return b; }
process pick(Int k) -> String { if (k % 2 == 0) { return "even"; } return "odd"; }
process bump(S s, Int k) -> S { s.f0 += k; s.f1 ^= s.f0; return s; }
process poke(Ptr[Int] p, Int k) { *p = *p + k; }
process total(Int[4] a) -> Int { Int t = 0; for (Int i = 0; i < 4; i++) { t = t * 31 + a[i]; } return t; }
process twist(Int[4] a, Int k) -> Int[4] { Int[4] b; for (Int i = 0; i < 4; i++) { b[i] = a[3 - i] + k; a[i] = 0; } return b; }'
  fi
}

worker() {
  local k=$1 seed src be flag rc ref ran=0 bad=0 traps=0
  mkdir -p "$W/w$k/build"; cd "$W/w$k" || exit 1
  for ((seed = FIRST + k; seed < FIRST + COUNT; seed += WORKERS)); do
    program $seed
    src="p.ast"; printf '%s\n' "$OUT" > "$src"
    ref=""
    for be in --ast "--ir" "--ir --no-opt" ${SELF:+self "self --no-opt"}; do
      case $be in self*) cc="$SELF"; fl=${be#self} ;; *) cc="$ASTRA"; fl=$be ;; esac
      rm -f build/p.exe
      timeout 120 "$cc" build $fl "$src" > build.log 2>&1; rc=$?
      if [ $rc != 0 ]; then       # the error, not the warnings before it (124: timed out)
        echo "FAIL seed $seed: build $be: exit $rc: $(grep -iE 'error|fail|cannot' build.log | head -3 | tr -d '\r' | tr '\n' ' ')"; cp build.log "$W/fail_$seed.log"; bad=$((bad+1)); cp "$src" "$W/fail_$seed.ast"; continue 2
      fi
      got="$(set -o pipefail; timeout 60 build/p.exe 2>err.txt </dev/null | tr -d '\r')"; rc=$?
      got="$rc|$got|$(tr -d '\r' < err.txt)"
      if [ -z "$ref" ]; then ref="$got"
      elif [ "$got" != "$ref" ]; then
        echo "FAIL seed $seed: $be differs from --ast"; bad=$((bad+1)); cp "$src" "$W/fail_$seed.ast"; continue 2
      fi
    done
    ran=$((ran+1)); [ "${ref%%|*}" != 0 ] && traps=$((traps+1))
  done
  echo "$ran $bad $traps" > "$W/result_$k"
}

for ((k = 0; k < WORKERS; k++)); do worker $k & done
wait
cat "$W"/result_* | awk '{ ok += $1; bad += $2; tr += $3 } END { print "same: " ok "   mismatched: " bad "   of the same, ended in a trap: " tr+0; exit bad != 0 || NR != '$WORKERS' }'
