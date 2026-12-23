#!/usr/bin/env bash
# Capacity limits of the compiler written in Astra. Every case is generated
# twice where it can be: just inside the capacity (must compile) and past it
# (must end with E0203 naming the capacity, at a source position, leaving no
# executable).
#   bash tools/test_selfhost_limits.sh [compiler]
cd "$(dirname "$0")/.."
C=${1:-build/self/astrac.exe}
[ -x "$C" ] || { echo "no compiler at $C (run tools/bootstrap.sh)"; exit 2; }
W=build/self/limits; mkdir -p $W
pass=0; fail=0
rep() { awk -v n="$1" -v s="$2" 'BEGIN { for (i = 0; i < n; i++) print s }'; }
inside() { # name, command
    out=$(timeout 300 $C $2 $W/$1.ast 2>&1); rc=$?
    if [ $rc = 0 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $1: rc=$rc $(echo "$out" | head -3)"; fi
}
past() { # name, text the diagnostic must contain
    rm -f build/$1.exe
    out=$(timeout 300 $C build $W/$1.ast 2>&1); rc=$?
    if [ $rc = 1 ] && [ ! -e build/$1.exe ] && echo "$out" | grep -q 'error\[E0203\]' \
        && echo "$out" | grep -qF -- "$2" && echo "$out" | grep -q -- "--> $W/$1.ast:[0-9]"; then pass=$((pass+1))
    else fail=$((fail+1)); echo "FAIL $1: rc=$rc $(echo "$out" | head -6 | cut -c1-120)"; fi
}

# tokens: 262144 (checked while lexing, so the text need not parse)
{ rep 262200 ';'; } > $W/lim_tokens.ast;           past lim_tokens "capacity 262144"
# distinct names: 49152
awk 'BEGIN { for (i = 0; i < 49200; i++) print "n" i }' > $W/lim_names.ast; past lim_names "capacity 49152"
# string literals in the lexer: 32768
rep 32800 '"s"' > $W/lim_lexstr.ast;               past lim_lexstr "capacity 32768"
# identifier length: 1000 bytes
long() { printf 'a%.0s' $(seq $1); }
printf 'process main() {\n    Int %s = 1;\n}\n' "$(long 1000)" > $W/lim_ident_ok.ast; inside lim_ident_ok check
printf 'process main() {\n    Int %s = 1;\n}\n' "$(long 1001)" > $W/lim_ident.ast;    past lim_ident "max 1000 bytes"
# basic blocks of one function: 65536 (an `if` makes two)
ifs() { echo 'process main() {'; echo '    Bool b = false;'; rep $1 '    if (b) { }'; echo '}'; }
ifs 30000 > $W/lim_blocks_ok.ast;                  inside lim_blocks_ok build
ifs 33000 > $W/lim_blocks.ast;                     past lim_blocks "capacity 65536"
# call arguments of one function: 65536
# (the loop keeps f from being inlined: then there would be no calls)
calls() { echo 'process f(Int a, Int b, Int c, Int d) { while (a > d) { a -= 1; } }'; echo 'process main() {'; echo '    Int x = 1;'; rep $1 '    f(x, x, x, x);'; echo '}'; }
calls 16000 > $W/lim_args_ok.ast;                  inside lim_args_ok build
calls 16500 > $W/lim_args.ast;                     past lim_args "capacity 65536 call arguments"
# constants: per function, so two functions with 40000 each compile
consts() { awk -v f="$1" -v n="$2" 'BEGIN { for (j = 0; j < f; j++) { print "process f" j "() {"; print "    Int x = 0;"; for (i = 0; i < n; i++) print "    x = " (j * n + i + 2) ";"; print "}" } print "process main() { }" }'; }
consts 2 25000 > $W/lim_consts_ok.ast;             inside lim_consts_ok build

echo "limit cases: passed $pass, failed $fail"
[ $fail = 0 ]
