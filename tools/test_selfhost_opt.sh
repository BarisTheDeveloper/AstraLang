#!/usr/bin/env bash
# Do the optimizations of the compiler written in Astra fire?
#   bash tools/test_selfhost_opt.sh [compiler]    (default build/self/astrac.exe)
# Output equality is tested elsewhere; this looks at the assembly.
cd "$(dirname "$0")/.."
C=${1:-build/self/astrac.exe}
[ -x "$C" ] || { echo "no compiler at $C"; exit 2; }
"$C" build tests/irself/opt_shape.ast >/dev/null 2>&1 || { echo "opt shape: build failed"; exit 1; }
[ "$(build/opt_shape.exe | tr -d '\r')" = 42 ] || { echo "opt shape: wrong output"; exit 1; }
body() { sed -n "/^astra_fn_$1:/,/^astra_fn_\|^section/p" build/opt_shape.asm | tr -d '\r'; }
fail=0
expect() {      # function, pattern, count
    n=$(body $1 | grep -cE "$2")
    [ "$n" = "$3" ] || { echo "FAIL opt $1: '$2' $n times, expected $3"; fail=1; }
}
expect element 'call astra_bounds_fail' 1
expect branches 'set(e|l|le) al' 0
expect constants 'mov rax, 111' 0
expect constants 'shl rax, 4' 1
expect constants 'imul' 0
expect constants 'add rax, 5' 1
# a store overwritten on every path is removed, one some path reads stays
expect crossdead '4242' 0
expect crosslive '4243' 1
# constants that reach a block on every path are used there
expect constloop 'cmp rax, 100' 2
# the loop test is repeated at the bottom: no unconditional jump back
expect constloop 'jmp \.b' 0
expect constloop 'jl \.b2' 1
expect deadbranch '4455' 0
expect mergedsame '30005' 1
expect mergedsame 'imul' 0
expect mergeddiff 'imul' 1
expect mergedsame 'jl ' 0
# locals with disjoint lifetimes share registers: few reads from the frame
# (the old allocator, five registers for the whole function, read 40 and more)
n=$(body sharing | grep -cE 'mov r[a-z0-9]+, \[rbp-')
[ "$n" -le 12 ] || { echo "FAIL opt sharing: $n frame reads, expected at most 12"; fail=1; }
# visibility reaches the output as comments: the same list as the seed's AST
if "$C" build tests/irlower/visibility.ast >/dev/null 2>&1; then
    got=$(tr -d '\r' < build/visibility.asm | sed -n 's/^; \(\(pub\|priv\|prot\) .*\)/\1/p')
    want=$(tr -d '\r' < tests/irlower/visibility.expected | grep -E '^(pub|priv|prot) ')
    [ -n "$want" ] && [ "$got" = "$want" ] || { echo "FAIL visibility: recorded '$got', expected '$want'"; fail=1; }
else echo "FAIL visibility: build failed"; fail=1; fi
# a small frame needs no stack probe, a large one still has it
expect element 'astra_chkstk' 0
expect bigframe 'astra_chkstk' 1
# every function starts on a 16-byte boundary
nf=$(tr -d '\r' < build/opt_shape.asm | grep -cE '^astra_fn_[A-Za-z0-9_]*:$')
na=$(tr -d '\r' < build/opt_shape.asm | grep -B1 -E '^astra_fn_[A-Za-z0-9_]*:$' | grep -c '^align 16$')
[ "$nf" -gt 0 ] && [ "$nf" = "$na" ] || { echo "FAIL align: $na of $nf functions aligned"; fail=1; }
[ $fail = 0 ] && echo "optimization shapes: ok"
exit $fail
