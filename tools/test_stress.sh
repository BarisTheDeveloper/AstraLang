#!/usr/bin/env bash
# Stress test: generated programs that are large, deep or malformed, given to
# both compilers.
#   bash tools/test_stress.sh [self-compiler]
# Default compilers: build/astra.exe (seed) and build/self/astrac.exe.
#
#   runs NAME EXPECTED   both build the program, and it prints EXPECTED
#   traps NAME TEXT      both build it; it exits 101 and TEXT is on stderr
#   refused NAME         each either rejects it with exit 1 and a message
#   survives NAME        any answer except a crash or a hang (exit 0 or 1)
#
# Limits differ in places between the two compilers, so `refused` does not
# require the same message. Sources are kept in build/stress/.
cd "$(dirname "$0")/.."
SEED=build/astra.exe
SELF=${1:-build/self/astrac.exe}
W=build/stress
rm -rf $W; mkdir -p $W
pass=0; fail=0
ok()  { pass=$((pass+1)); }
bad() { fail=$((fail+1)); echo "FAIL stress/$1"; }
text() { tr -d '\r'; }

# build_both NAME: 0 when both compilers produced an executable
build_one() {   # build_one COMPILER NAME TAG
    cp $W/$2.ast $W/$2_$3.ast
    rm -f build/$2_$3.exe build/$2_$3.owner
    timeout 300 $1 build $W/$2_$3.ast > $W/$2_$3.log 2>&1
}
runs() {
    local t
    for t in seed self; do
        local c=$SEED; [ $t = self ] && c=$SELF
        if ! build_one $c $1 $t; then bad "$1 ($t: build failed: $(grep -m1 error $W/$1_$t.log))"; continue; fi
        local out rc
        out=$(timeout 120 build/$1_$t.exe 2>&1 | text); rc=${PIPESTATUS[0]}
        if [ "$out" = "$2" ]; then ok; else bad "$1 ($t: printed '$(echo "$out" | head -c 80)', wanted '$2')"; fi
    done
}
traps() {
    local t
    for t in seed self; do
        local c=$SEED; [ $t = self ] && c=$SELF
        if ! build_one $c $1 $t; then bad "$1 ($t: build failed)"; continue; fi
        timeout 120 build/$1_$t.exe > /dev/null 2> $W/$1_$t.err; local rc=$?
        if [ $rc = 101 ] && grep -qF "$2" $W/$1_$t.err; then ok; else bad "$1 ($t: exit $rc)"; fi
    done
}
refused() {
    local t
    for t in seed self; do
        local c=$SEED; [ $t = self ] && c=$SELF
        timeout 120 $c check $W/$1.ast > $W/$1_$t.log 2>&1; local rc=$?
        if [ $rc = 1 ] && grep -q "error" $W/$1_$t.log; then ok; else bad "$1 ($t: exit $rc)"; fi
    done
}
survives() {
    local t
    for t in seed self; do
        local c=$SEED; [ $t = self ] && c=$SELF
        timeout 120 $c check $W/$1.ast > $W/$1_$t.log 2>&1; local rc=$?
        if [ $rc = 0 ] || [ $rc = 1 ]; then ok; else bad "$1 ($t: exit $rc)"; fi
    done
}
rep() { local i; for ((i = 0; i < $2; i++)); do printf '%s' "$1"; done; }

# --- size -------------------------------------------------------------------
{ for ((i = 0; i < 1000; i++)); do echo "process f$i(Int x) -> Int { return x + 1; }"; done
  echo 'process main() {'; echo '    Int s = 0;'
  for ((i = 0; i < 1000; i++)); do echo "    s = f$i(s);"; done
  echo '    io.println(s);'; echo '}'; } > $W/many_functions.ast
runs many_functions 1000

{ for ((i = 0; i < 1000; i++)); do echo "global Int g$i = $i;"; done
  echo 'process main() {'; echo '    Int s = 0;'
  for ((i = 0; i < 1000; i++)); do echo "    s += g$i;"; done
  echo '    io.println(s);'; echo '}'; } > $W/many_globals.ast
runs many_globals 499500

{ echo 'process main() {'; echo '    Int s = 0;'
  for ((i = 0; i < 6000; i++)); do echo "    s += $((i % 7));"; done
  echo '    io.println(s);'; echo '}'; } > $W/long_function.ast
runs long_function 17997

{ echo 'process main() {'
  for ((i = 0; i < 3000; i++)); do echo "    Int v$i = $i;"; done
  printf '    Int s = 0;\n'
  for ((i = 0; i < 3000; i++)); do echo "    s += v$i;"; done
  echo '    io.println(s);'; echo '}'; } > $W/many_locals.ast
runs many_locals 4498500

# 1024 structs is the documented limit of both compilers
structs() {     # structs COUNT
    for ((i = 0; i < $1; i++)); do echo "struct S$i { Int a; Int[$((i % 5 + 1))] b; Float c; }"; done
    echo 'process main() {'; echo '    Int s = 0;'
    for ((i = 0; i < $1; i++)); do echo "    S$i x$i; x$i.a = $i; x$i.b[$((i % 5))] = 1; s += x$i.a + x$i.b[$((i % 5))];"; done
    echo '    io.println(s);'; echo '}'
}
structs 1024 > $W/many_structs.ast
runs many_structs 524800
structs 1025 > $W/structs_1025.ast
refused structs_1025

{ echo 'global Int[65536] g;'
  echo 'process main() {'
  echo '    Int[256][256] a;'
  echo '    for (Int i = 0; i < 65536; i++) { g[i] = i; a[i / 256][i % 256] = 1; }'
  echo '    Int s = 0;'
  echo '    for (Int i = 0; i < 65536; i++) { s += g[i] + a[i / 256][i % 256]; }'
  echo '    io.println(s);'; echo '}'; } > $W/large_arrays.ast
runs large_arrays 2147516416

{ printf 'process main() {\n    String s = "'; rep x 20000; printf '";\n'
  for ((i = 0; i < 2000; i++)); do echo "    String t$i = \"literal number $i\";"; done
  printf '    String last = t1999;\n    for (Int i = 0; i < 1; i++) { '
  for ((i = 0; i < 1999; i++)); do printf '_u(t%d); ' $i; done
  printf '}\n    io.println(last);\n}\nprocess _u(String x) { }\n'; } > $W/many_strings.ast
runs many_strings 'literal number 1999'

# --- depth ------------------------------------------------------------------
{ printf 'process main() {\n    Int x = 1;\n    io.println('; rep '(x + ' 120; printf 'x'; rep ')' 120; printf ');\n}\n'; } > $W/deep_expression.ast
runs deep_expression 121

{ echo 'process main() {'; echo '    Int x = 0;'
  for ((i = 0; i < 80; i++)); do echo "    if (x >= 0) { x += 1;"; done
  rep '    }
' 80
  echo '    io.println(x);'; echo '}'; } > $W/deep_blocks.ast
runs deep_blocks 80

# many values live at once, inside loops
{ echo 'process main() {'
  for ((i = 0; i < 40; i++)); do echo "    Int r$i = $i;"; done
  echo '    for (Int n = 0; n < 1000; n++) {'
  for ((i = 0; i < 40; i++)); do echo "        r$i += r$(((i + 1) % 40)) % 3;"; done
  echo '    }'
  printf '    io.println(r0'; for ((i = 1; i < 40; i++)); do printf ' + r%d' $i; done
  printf ');\n}\n'; } > $W/register_pressure.ast
# the expected value comes from the seed's AST backend
cp $W/register_pressure.ast $W/register_pressure_ref.ast
rm -f build/register_pressure_ref.exe build/register_pressure_ref.owner
$SEED build $W/register_pressure_ref.ast --ast > $W/ref.log 2>&1
runs register_pressure "$(build/register_pressure_ref.exe | text)"

# --- run time ---------------------------------------------------------------
cat > $W/recursion_100k.ast <<'EOF'
process down(Int n) -> Int { if (n == 0) { return 0; } return 1 + down(n - 1); }
process main() { io.println(down(100000)); }
EOF
runs recursion_100k 100000
sed 's/down(100000)/down(100000000)/; s/process down/process down/' $W/recursion_100k.ast > $W/recursion_overflow.ast
traps recursion_overflow 'stack overflow'

cat > $W/many_allocations.ast <<'EOF'
struct Cell { Int v; Int[8] pad; }
process main() {
    Int s = 0;
    for (Int i = 0; i < 1000000; i++) {
        Ptr[Cell] p = new Cell;
        (*p).v = i % 10;
        s += (*p).v;
        delete p;
    }
    io.println(s);
}
EOF
runs many_allocations 4500000

# --- past a limit, and malformed input --------------------------------------
{ printf 'process main() {\n    Int x = '; rep '(' 5000; printf '1'; rep ')' 5000; printf ';\n}\n'; } > $W/paren_5000.ast
refused paren_5000
{ echo 'process main() {'; rep '{' 5000; rep '}' 5000; echo; echo '}'; } > $W/blocks_5000.ast
refused blocks_5000
{ printf 'process main() {\n    Int x = 1'; rep ' + 1' 100000; printf ';\n}\n'; } > $W/chain_100000.ast
survives chain_100000
{ printf 'process main() {\n'; for ((i = 0; i < 9000; i++)); do echo "    Int _v$i = 0;"; done; echo '}'; } > $W/locals_9000.ast
refused locals_9000
printf 'process main() { /* never closed\n' > $W/open_comment.ast
refused open_comment
printf 'process main() { io.println("never closed); }\n' > $W/open_string.ast
refused open_string
: > $W/empty.ast
refused empty
{ printf 'process main() {\n'; rep '}' 3000; } > $W/closers.ast
refused closers
{ printf 'struct A { '; for ((i = 0; i < 5000; i++)); do printf 'Int f%d; ' $i; done; printf '}\nprocess main() { }\n'; } > $W/fields_5000.ast
survives fields_5000
# fixed pseudo-random printable bytes and token soup
for seed in 1 2 3 4 5 6 7 8; do
    RANDOM=$seed
    words=('process' 'main' '(' ')' '{' '}' '[' ']' ';' ',' '=' '+' '-' '*' '&' '.' 'Int' 'Ptr' 'struct' 'if' 'else' 'for' 'while' 'return' 'new' 'delete' 'null' 'x' '1' '1.5' '"s"' "'c'" 'io' 'println' 'const' 'global' '->' '==' '&&' '<<=' '@' '#' '$' '`' '//' '/*' '*/' '"' "'")
    { for ((i = 0; i < 1500; i++)); do
          printf '%s ' "${words[$((RANDOM % ${#words[@]}))]}"
          [ $((RANDOM % 9)) = 0 ] && echo
      done; } > $W/soup_$seed.ast
    survives soup_$seed
done

echo "stress: passed $pass   failed $fail"
[ $fail = 0 ]
