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
#   OPT=1                       other programs: several functions with loops,
#                               invariants, inlinable and tail calls, small and
#                               large structs, aliasing pointers, repeated
#                               expressions across branches, guarded traps
#   MODULES=1                   (with any of these) every program is also split
#                               into several files (tools/split_modules.awk): all
#                               backends must give what the single file gives
# stdout, stderr and the exit code are compared separately.
cd "$(dirname "$0")/.."
ROOT="$(pwd -W 2>/dev/null || pwd)"
ASTRA="$ROOT/build/astra.exe"
FIRST=${1:-1}
COUNT=${2:-120}
WORKERS=${JOBS:-4}                # JOBS=8: more at once
[ -n "$SELF" ] && case $SELF in /*|?:*) ;; *) SELF="$ROOT/$SELF" ;; esac
W="$ROOT/build/difftest"
mkdir -p "$W"; rm -rf "$W"/w[0-9]* "$W"/fail_* "$W"/result_*

r() { R=$((RANDOM % $1)); }
# Int arithmetic that overflows ends a program. In two programs of three Q keeps what is
# multiplied, shifted and stored small, so that most of them run to their end.
Q=" % 1000003"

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
    2) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a$Q * ($E$Q))" ;;
    3) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a / ($E % 7 + 8))" ;;
    4) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a % ($E % 9 + 10))" ;;
    5) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a & $E)" ;;
    6) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a | $E)" ;;
    7) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="($a ^ $E)" ;;
    8) int_expr $((d-1)); a=$E; if [ -n "$Q" ]; then r 40; else r 64; fi; E="($a$Q << $R)" ;;
    9) int_expr $((d-1)); a=$E; r 64; E="($a >> $R)" ;;
    10) int_expr $((d-1)); E="(0 - $E)" ;;
    11) int_expr $((d-1)); a=$E; int_expr $((d-1)); E="mix($a, $E)" ;;
    12) int_expr $((d-1)); E="arr[($E % 4 + 4) % 4]" ;;
    13) int_expr 0; a=$E; int_expr $((d-1)); E="($a + $E$Q * ($a$Q))" ;;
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
    0|1|2) r 6; n=$R; int_expr 3; OUT+="${pad}v$n = $E$Q;"$'\n' ;;
    3) r 2; n=$R; int_expr 2; OUT+="${pad}g$n += $E$Q;"$'\n' ;;
    4) r 4; n=$R; int_expr 2; OUT+="${pad}arr[$n] = $E$Q;"$'\n' ;;
    5) r 2; n=$R; int_expr 2; OUT+="${pad}s.f$n = $E$Q;"$'\n' ;;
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
  r 17
  case $R in
    15) int_expr 2; OUT+="    io.println(s.up($E), s.text() + s.next(s).text(), g1);"$'\n' ;;
    16) int_expr 1; OUT+="    { Ptr[S] h = new S; h.f0 = $E; h.f1 = h.up(2); s = h.next(s).next(*h); io.println(h.text(), \"\${s.text()}\"); T a; a.in = s; a.in.up(3); a.list[1] = a.in.next(*h).up(1); io.println(a.in.f0, a.list[1]); delete h; }"$'\n' ;;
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
    10) int_expr 1; m=$E; m="($m$Q)"; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do m="($m * 3 - (v1 + $n))"; done; OUT+="    io.println($m);"$'\n' ;;
    # shapes the optimizer rewrites: immediates and identities ...
    12) r 6; n=$R; int_expr 2; m=$E$Q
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
  RANDOM=$1; LOOP=0; Q=" % 1000003"; [ $(($1 % 3)) = 0 ] && Q=
  OUT='#use std.io
struct S { Int f0; Int f1;
    process up(self, Int k) -> Int { self.f0 += k; g1 ^= self.f1; return self.f0; }
    process text(self) -> String { return "<${self.f0}, ${self.f1}>"; }
    process next(self, S o) -> S { S r = self; r.f1 = o.up(r.f0); return r; }
}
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
process rec(Int n, Int acc) -> Int { if (n <= 0) { return acc; } return rec(n - 1, (acc * 31 + n)MASK) ^ n; }
process tick(Bool b) -> Bool { g0 += 1000; io.eprintln(g0); return b; }
process pick(Int k) -> String { if (k % 2 == 0) { return "even"; } return "odd"; }
process bump(S s, Int k) -> S { s.f0 += k; s.f1 ^= s.f0; return s; }
process poke(Ptr[Int] p, Int k) { *p = *p + k; }
process total(Int[4] a) -> Int { Int t = 0; for (Int i = 0; i < 4; i++) { t = t * 31 + a[i]; } return t; }
process twist(Int[4] a, Int k) -> Int[4] { Int[4] b; for (Int i = 0; i < 4; i++) { b[i] = a[3 - i] + k; a[i] = 0; } return b; }'
    OUT="${OUT/MASK/$Q}"
  fi
}

# ---- OPT=1 ----
# ov -> E, a variable, field or element that is in scope (I: the loop counters)
ov() {
  local k
  r $((15 + ${#I[@]} * 4))
  case $R in
    0) E=a ;; 1) E=b ;; 2) E=c ;; 3) E=d ;; 4) E=ga ;; 5) E=p.a ;; 6) E=p.b ;; 7) E=q.p.a ;; 8) E="q.l[1]" ;;
    9) r 60; E="$((R - 20))" ;; 10) E="gp.b" ;; 11) E="l[(a & 7)]" ;; 12) E="gl[3]" ;; 13) E="big.big[5]" ;; 14) E="q.l[2]" ;;
    *) k=$(((R - 15) % ${#I[@]})); E=${I[$k]} ;;
  esac
}
oe() {
  local d=$1 x
  if [ $d -le 0 ]; then ov; return; fi
  r 30
  case $R in
    0|1|2) oe $((d-1)); x=$E; oe $((d-1)); E="($x + $E)" ;;
    3|4) oe $((d-1)); x=$E; oe $((d-1)); E="($x - $E)" ;;
    5) oe $((d-1)); x=$E; oe $((d-1)); E="($x$Q * ($E$Q))" ;;
    6) ov; x=$E; r 12; E="($x * $((R + 1)))" ;;
    7) oe $((d-1)); x=$E; r 30; E="($x / $((R + 1)))" ;;
    8) oe $((d-1)); x=$E; r 30; E="($x % $((R + 1)))" ;;
    9) oe $((d-1)); x=$E; oe $((d-1)); E="($x ^ $E)" ;;
    10) oe $((d-1)); x=$E; r 10; E="(($x >> $R) & 1023)" ;;
    11) oe $((d-1)); E="sq($E$Q)" ;;
    12) oe $((d-1)); x=$E; ov; E="low($x, $E)" ;;
    13) oe $((d-1)); E="side($E)" ;;
    14) oe $((d-1)); E="l[$E & 7]" ;;
    15) oe $((d-1)); E="gl[$E & 7]" ;;
    16) E="addp(p)" ;;
    17) oe $((d-1)); x=$E; ov; E="addp(mkp($x, $E))" ;;
    18) oe $((d-1)); E="down($E & 15, a)" ;;
    19) oe $((d-1)); x=$E; ov; E="($x / (($E & 7) + 1))" ;;
    20) E="$SAME" ;;
    21) E="ptr(z)" ;;
    22) E="(b * 8 + c)" ;;
    23) oe $((d-1)); x=$E; ov; E="($x$Q << ($E & 15))" ;;
    24) E="addp(q.p)" ;;
    25) E="p.tot()" ;;
    26) oe $((d-1)); x=$E; ov; E="P.at($x, $E).tot()" ;;
    27) oe $((d-1)); E="q.p.plus(p).plus(gp).up($E)" ;;
    28) oe $((d-1)); E="big.at($E).up(3)" ;;
    29) ov; E="gp.up($E)" ;;
  esac
}
oc() {
  local x n
  oe 1; x=$E; ov
  r 6; n=$R
  case $n in 0) E="$x == $E" ;; 1) E="$x != $E" ;; 2) E="$x < $E" ;; 3) E="$x <= $E" ;; 4) E="$x > $E" ;; 5) E="$x >= $E" ;; esac
  r 5
  case $R in
    0) x=$E; ov; E="($x) && $E > 3" ;; 1) x=$E; ov; E="($x) || odd($E & 15)" ;; 2) E="!($E)" ;;
  esac
}
fe() {
  local x n
  if [ $1 -le 0 ]; then r 4; case $R in 0) E=f ;; 1) E=q.f ;; 2) E=1.5 ;; 3) E=gf ;; esac; return; fi
  fe $(($1-1)); x=$E; fe $(($1-1)); r 5; n=$R
  case $n in 0) E="($x + $E)" ;; 1) E="($x - $E)" ;; 2) E="($x * $E)" ;; 3) E="half($x)" ;; 4) E="($x / ($E + 0.5))" ;; esac
}
os() {
  local d=$1 pad=$2 n x k
  r 41
  case $R in
    0|1|2) r 4; n=$R; oe 2; k=(a b c d); OUT+="$pad${k[$n]} = $E$Q;"$'\n' ;;
    3) oe 1; OUT+="${pad}ga += $E$Q;"$'\n' ;;
    4) oe 1; x=$E; oe 2; OUT+="${pad}l[$x & 7] = $E$Q;"$'\n' ;;
    5) oe 1; x=$E; oe 1; OUT+="${pad}gl[$x & 7] += $E$Q;"$'\n' ;;
    6) oe 2; OUT+="${pad}p.a = $E$Q;"$'\n' ;;
    7) oe 1; OUT+="${pad}p = mkp(p.b, $E$Q);"$'\n' ;;
    8) OUT+="${pad}q.p = p; p.a += 1;"$'\n' ;;
    9) OUT+="${pad}{ P t = p; p = q.p; q.p = t; }"$'\n' ;;
    10) oe 1; OUT+="${pad}*z = $E$Q;"$'\n' ;;
    11) oe 1; OUT+="${pad}upd(&p, $E$Q);"$'\n' ;;
    12) r 5; case $R in 0) E="&c" ;; 1) E="&l[2]" ;; 2) E="&gp.b" ;; 3) E="&ga" ;; 4) E="&p.b" ;; esac; OUT+="${pad}z = $E;"$'\n' ;;
    13) oe 1; OUT+="${pad}big = grow(big, $E);"$'\n' ;;
    14) OUT+="${pad}{ B k = big; k.big[5] += 1; big.big[6] = k.big[5]; gp = k.p; }"$'\n' ;;
    15) fe 2; OUT+="${pad}f = $E;"$'\n' ;;
    16) fe 1; OUT+="${pad}q.f = $E; gf = q.f + f;"$'\n' ;;
    17) OUT+="${pad}{ Int t = a; a = b; b = t; }"$'\n' ;;
    18) OUT+="${pad}q.l[0] = q.l[1] + q.l[2]; q.l[1] = $SAME; q.l[2] = $SAME;"$'\n' ;;
    19) OUT+="${pad}{ Q u = q; u.p.b ^= 5; q = u; }"$'\n' ;;
    20) oe 1; OUT+="${pad}if (b > 1000000) { d = gl[$E]; } "$'\n' ;;
    21) oc; x=$E; oe 1; OUT+="${pad}if ($x) { io.println($E); }"$'\n' ;;
    22) oc; OUT+="${pad}if ($E) { return $SAME; }"$'\n' ;;
    23|24|25)
      if [ $d -gt 0 ]; then
        oc; OUT+="${pad}if ($E) {"$'\n'; os $((d-1)) "$pad    "; os $((d-1)) "$pad    "
        OUT+="${pad}} else {"$'\n'; os $((d-1)) "$pad    "; OUT+="${pad}}"$'\n'
      fi ;;
    34)
      if [ $d -gt 0 ]; then
        oe 1; x="$E & 7"; r 3; [ $R = 0 ] && x="($x) - 2"
        OUT+="${pad}switch ($x) {"$'\n'
        r 4; n=$R; [ $n = 0 ] && { OUT+="$pad    default:"$'\n'; os $((d-1)) "$pad        "; }
        OUT+="$pad    case 0, 3:"$'\n'; os $((d-1)) "$pad        "; os $((d-1)) "$pad        "
        OUT+="$pad    case -1:"$'\n'"$pad    case FIVE:"$'\n'; os $((d-1)) "$pad        "
        r 2; [ $R = 0 ] && { oe 1; OUT+="$pad    case 6: Int t = $E; c ^= t; case 7: Int t = b; d += t * 3;"$'\n'; }
        [ $n = 1 ] && { OUT+="$pad    default:"$'\n'; os $((d-1)) "$pad        "; }
        OUT+="$pad}"$'\n'
      fi ;;
    35)
      if [ $d -gt 0 ]; then
        oe 1; r 3; case $R in 0) x="hue($E)" ;; 1) x=gh ;; 2) x="hues[$E & 1]" ;; esac
        OUT+="${pad}switch ($x) {"$'\n'
        r 3; n=$R
        OUT+="$pad    case Red:"$'\n'; os $((d-1)) "$pad        "
        if [ $n = 0 ]; then OUT+="$pad    default:"$'\n'; os $((d-1)) "$pad        "
        elif [ $n = 1 ]; then OUT+="$pad    case Hue.Blue, Green:"$'\n'; os $((d-1)) "$pad        "
        else OUT+="$pad    case Blue:"$'\n'; os $((d-1)) "$pad        "; oe 1; OUT+="$pad    case Green: gh = hue($E); a += gh;"$'\n'; fi
        OUT+="$pad}"$'\n'
      fi ;;
    37) oe 1; x=$E; r 5
        case $R in 0) n=p ;; 1) n=q.p ;; 2) n=gp ;; 3) n=big.p ;; 4) n="big.at(a)" ;; esac
        OUT+="$pad$n.mv($x);"$'\n' ;;
    38) oe 1; x=$E; ov; OUT+="${pad}p = q.p.plus(P.at($x, $E)); q.p.swap(); q.p = p.self_or(gp, b);"$'\n' ;;
    39) oe 1; x=$E; r 2; case $R in 0) n=q.p ;; 1) n=gp ;; esac
        OUT+="${pad}{ Ptr[P] w = &$n; w.mv($x); w.a++; w.b -= w.up(1); d += w.a * 3 + $n.b; *w = w.plus(p); }"$'\n' ;;
    40) oe 1; OUT+="${pad}{ P[3] ps; ps[1].mv($E); ps[b & 1].swap(); ps[2] = ps[1].plus(ps[0]); c += ps[2].tot(); }"$'\n' ;;
    36) oe 1; x=$E; ov
        OUT+="${pad}{ Hue h = hue($x); hues[1] = gh; gh = h; io.println(h, \"\${hues[1]}\" + gh, h == Hue.Blue, word($E)); Int n = h; c += n + word_no(word(n)); }"$'\n' ;;
    *)
      if [ $d -gt 0 ]; then
        LOOP=$((LOOP+1)); n=i$LOOP; r 11
        case $R in
          0|1) r 9; x="for (Int $n = 0; $n < $R; $n++)" ;;
          2) x="for (Int $n = 7; $n >= 0; $n--)" ;;
          3) x="for (Int $n = 0; $n < (b & 7); $n++)" ;;
          4) r 3; x="for (Int $n = 1; $n <= 9; $n += $((R + 1)))" ;;
          5) x="for (Int $n = a & 3; $n != 6; $n++)" ;;
          6) x="for (Int $n = c & 7; $n > 1; $n -= 2)" ;;
          7) x="for (Int $n = 0; $n < 8 && l[$n] != 5; $n++)" ;;
          8) x="for (Int $n = 0; $n < 0; $n++)" ;;
          9) x="for (Int $n = 0; $n < 8; $n += 1)" ;;
          10) x="Int $n = 0; while ($n < 6)" ;;
        esac
        OUT+="$pad$x {"$'\n'
        [ $R = 10 ] && OUT+="$pad    $n += 1;"$'\n'
        I+=("$n")
        r 8
        case $R in
          0) OUT+="$pad    l[$n & 7] = (l[$n & 7] * 3 + b$Q * (d$Q))$Q;"$'\n' ;;
          1) case $x in *"< "[0-8]";"*|*"= 7;"*) OUT+="$pad    c += l[$n]; gl[$n] = b * 5 + $n;"$'\n' ;; esac ;;
          2) OUT+="$pad    d += gl[($n + 1) & 7] / ((b & 3) + 1) + 12 * $n;"$'\n' ;;
          3) OUT+="$pad    if ((d & 3) != 0) { d += a / (d & 3); }"$'\n' ;;
          4) OUT+="$pad    q.l[$n % 3] += $n; f = f + $n;"$'\n' ;;
        esac
        os $((d-1)) "$pad    "; os $((d-1)) "$pad    "
        r 5; if [ $R = 0 ]; then oc; OUT+="$pad    if ($E) { continue; }"$'\n'; fi
        if [ $R = 1 ]; then oc; OUT+="$pad    if ($E) { break; }"$'\n'; fi
        os $((d-1)) "$pad    "
        OUT+="$pad}"$'\n'
        unset "I[$((${#I[@]} - 1))]"
      fi ;;
  esac
}
opt_program() {
  local n i calls=
  RANDOM=$1; LOOP=0; I=(); Q=" % 1000003"; [ $(($1 % 3)) = 0 ] && Q=
  OUT='#use std.io
struct P { Int a; Int b;
    process at(Int a, Int b) -> P { P r; r.a = a; r.b = b; return r; }
    process tot(self) -> Int { return self.a * 5 - self.b; }
    process up(self, Int k) -> Int { self.a += k; return self.a ^ self.b; }
    process mv(self, Int k) { self.a += k; self.b = self.up(1) + FIVE; }
    process swap(self) { P t = self; self.a = t.b; self.b = t.a; }
    process plus(self, P o) -> P { o.a += self.a; o.b -= self.b; return o; }
    process self_or(self, P o, Int k) -> P { if ((k & 1) == 1) { return o; } return self; }
}
struct Q { P p; Float f; Int[3] l; }
struct B { Int[20] big; P p;
    process at(self, Int k) -> Ptr[P] { self.big[k & 15] += 1; return &self.p; }
}
enum Hue { Red, Green = 4, Blue }
const Int FIVE = 5;
global Hue gh = Hue.Green;
global Hue[2] hues = [Hue.Blue, Hue.Red];
global Int ga = 3;
global Float gf = 0.75;
global Int[8] gl;
global P gp;
process sq(Int x) -> Int { return x * x; }
process hue(Int x) -> Hue { switch (x & 3) { case 0: return Hue.Red; case 1, 2: return Hue.Green; } return Hue.Blue; }
process word(Int x) -> String { switch (x & 3) { case 0: return "zero"; case 1: return "one"; default: return "more"; } }
process word_no(String s) -> Int { switch (s) { case "one": return 1; case "zero": return 0; default: return 2; } }
process low(Int x, Int y) -> Int { if (x < y) { return x; } return y; }
process side(Int x) -> Int { ga += 1; return x + ga; }
process addp(P s) -> Int { s.a += 2; return s.a * 3 - s.b; }
process mkp(Int x, Int y) -> P { P r; r.a = x; r.b = y; return r; }
process upd(Ptr[P] s, Int k) { (*s).a = (*s).b + k; (*s).b = (*s).a - 1; }
process ptr(Ptr[Int] s) -> Int { Int o = *s; *s = o + 1; return o; }
process half(Float x) -> Float { if (x > 100.0) { return x / 2.0; } return x * 0.5 + 1.0; }
process down(Int n, Int acc) -> Int { if (n <= 0) { return acc; } return down(n - 1, acc * 3 + n); }
process odd(Int n) -> Bool { if (n == 0) { return false; } return even(n - 1); }
process even(Int n) -> Bool { if (n == 0) { return true; } return odd(n - 1); }
process grow(B s, Int k) -> B { s.big[5] += k; s.p.a = s.big[5] - s.big[6]; s.big[k & 15] += 1; return s; }
'
  for n in 0 1 2 3 4; do
    OUT+="process f$n(Int a, Int b) -> Int {"$'\n''    Int c = a + 1; Int d = b - a; Float f = 0.5; P p; p.a = a; p.b = 7; Q q; q.p = p; B big; big.big[6] = b;
    Int[8] l; l[1] = b; l[6] = 5; Ptr[Int] z = &c;'$'\n'
    SAME=c; oe 1; SAME=$E; case $SAME in *side*|*ptr*) SAME="(a * 7 + l[2])" ;; esac
    for i in 1 2 3 4 5 6 7; do os 2 "    "; done
    OUT+='    io.println(a ^ b); io.println(c); io.println(d); io.println(f); io.println(p.a); io.println(p.b); io.println(q.p.a + q.p.b * 3); io.println(q.f);
    io.println(q.l[0] + q.l[1] * 3 + q.l[2] * 5); io.println(big.big[5] + big.big[6] * 3 + big.p.a * 5 + gp.a - gp.b); io.println(ga);
    { Int t = 0; for (Int i = 0; i < 8; i++) { t = t * 31 + l[i] + gl[i] * 7; } io.println(t); }'$'\n'
    r 3; i=$R; oe 1
    if [ $n -gt 0 ] && [ $i != 0 ]; then OUT+="    return f$((n - 1))($E & 63, b + 1);"$'\n}\n'; else OUT+="    return $E;"$'\n}\n'; fi
    r 200; calls+="    io.println(f$n(0, 0)); io.println(f$n(5, $R)); io.println(f$n(-3, 1));"$'\n'
  done
  r 6
  case $R in
    0) calls+='    for (Int i = 0; i < 12; i++) { io.println(i); io.println(gl[i]); }'$'\n' ;;
    1) calls+='    for (Int i = 3; i >= 0; i--) { io.println(i); ga = 100 / i; }'$'\n' ;;
    2) calls+='    { Ptr[P] n = null; if (ga == 77777) { n = &gp; } for (Int i = 0; i < 3; i++) { io.println(i); io.println((*n).b); } }'$'\n' ;;
  esac
  OUT+="process main() {"$'\n'"$calls}"
}

worker() {
  local k=$1 seed src be flag rc ref ran=0 bad=0 traps=0
  mkdir -p "$W/w$k/build"; cd "$W/w$k" || exit 1
  for ((seed = FIRST + k; seed < FIRST + COUNT; seed += WORKERS)); do
    if [ -n "$OPT" ]; then opt_program $seed; else program $seed; fi
    src="p.ast"; printf '%s\n' "$OUT" > "$src"
    ref=""; one=
    if [ -n "$MODULES" ]; then
      one=one.ast; cp p.ast one.ast; rm -rf mods; mkdir mods
      awk -v seed=$seed -v dir=mods -f "$ROOT/tools/split_modules.awk" one.ast
      src=mods/p.ast
    fi
    for be in ${one:+single} --ast "--ir" "--ir --no-opt" ${SELF:+self "self --no-opt"}; do
      case $be in self*) cc="$SELF"; fl=${be#self} ;; single) cc="$ASTRA"; fl=--ast ;; *) cc="$ASTRA"; fl=$be ;; esac
      in=$src; exe=p; [ "$be" = single ] && { in=$one; exe=one; }
      rm -f build/$exe.exe
      timeout 120 "$cc" build $fl "$in" > build.log 2>&1; rc=$?
      if [ $rc != 0 ]; then       # the error, not the warnings before it (124: timed out)
        echo "FAIL seed $seed: build $be: exit $rc: $(grep -iE 'error|fail|cannot' build.log | head -3 | tr -d '\r' | tr '\n' ' ')"; cp build.log "$W/fail_$seed.log"; bad=$((bad+1)); cp "$in" "$W/fail_$seed.ast"; [ -n "$one" ] && cp -r mods "$W/fail_$seed"; continue 2
      fi
      got="$(set -o pipefail; timeout 60 build/$exe.exe 2>err.txt </dev/null | tr -d '\r')"; rc=$?
      got="$rc|$got|$(tr -d '\r' < err.txt)"
      if [ -z "$ref" ]; then ref="$got"
      elif [ "$got" != "$ref" ]; then
        echo "FAIL seed $seed: $be differs from ${one:-the first}"; bad=$((bad+1)); cp "$src" "$W/fail_$seed.ast"; [ -n "$one" ] && { cp "$one" "$W/fail_$seed.ast"; cp -r mods "$W/fail_$seed"; }; continue 2
      fi
    done
    ran=$((ran+1)); [ "${ref%%|*}" != 0 ] && traps=$((traps+1))
  done
  echo "$ran $bad $traps" > "$W/result_$k"
}

for ((k = 0; k < WORKERS; k++)); do worker $k & done
wait
cat "$W"/result_* | awk '{ ok += $1; bad += $2; tr += $3 } END { print "same: " ok "   mismatched: " bad "   of the same, ended in a trap: " tr+0; exit bad != 0 || NR != '$WORKERS' }'
