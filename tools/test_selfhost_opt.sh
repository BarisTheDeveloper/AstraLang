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
    [[ $n =~ ^($3)$ ]] || { echo "FAIL opt $1: '$2' $n times, expected $3"; fail=1; }
}
expect element 'call astra_bounds_fail' 1
expect branches 'set(e|l|le) al' 0
R='r[a-z0-9]+'                          # any register: which one is the allocator's choice
expect constants '\b111\b' 0
expect constants "shl $R, 4" 1
expect constants 'imul' 0
expect constants "add $R, 5|lea $R, \\[$R\\+5\\]" 1
# a store overwritten on every path is removed, one some path reads stays
expect crossdead '4242' 0
expect crosslive '4243' 1
# constants that reach a block on every path are used there
# the test is at the bottom, once: the one at the entry is known to pass, and
# there is no unconditional jump back
expect constloop "cmp $R, 100" 1
expect constloop 'jmp \.b' 0
expect constloop 'jl \.b[0-9]+' 1
expect deadbranch '4455' 0
expect mergedsame '30005' 1
expect mergedsame 'imul' 0
expect mergeddiff 'imul' 1
expect mergedsame 'jl ' 0
# locals with disjoint lifetimes share registers: few reads from the frame
# (the old allocator, five registers for the whole function, read 40 and more)
n=$(body sharing | grep -cE 'mov r[a-z0-9]+, \[rbp-')
[ "$n" -le 12 ] || { echo "FAIL opt sharing: $n frame reads, expected at most 12"; fail=1; }

# ---- Stage 10: each transformation, and the case it must leave alone ----
"$C" build tests/irself/opt_stage10.ast >/dev/null 2>&1 || { echo "opt stage10: build failed"; exit 1; }
build/opt_stage10.exe | tr -d '\r' | cmp -s - <(tr -d '\r' < tests/irself/opt_stage10.expected) || { echo "FAIL opt stage10: wrong output"; fail=1; }
body() { sed -n "/^astra_fn_$1:/,/^align\|^section/p" build/opt_stage10.asm build/opt_shape.asm | tr -d '\r'; }
CALL='(call|jmp) astra_fn_'
expect inline_yes "$CALL" 0
expect inline_no_loop "$CALL" 1
expect inline_no_rec "$CALL" 1
expect tail_self "$CALL" 0                      # a loop
expect tail_other 'jmp astra_fn_loops' 1
expect tail_other 'call ' 0
expect tail_no_after 'call astra_fn_loops' 1
expect tail_no_address 'call astra_fn_outside' 1        # a pointer into the frame is out
expect tail_no_address 'jmp astra_fn_' 0
expect leaf_yes 'rbp|rsp' 0                     # no frame at all
expect leaf_no 'push rbp' 1
expect split_yes 'rbp|\[r[a-z0-9]+\]' 0         # the struct is never in memory
expect split_no '\[rbp-' '[1-9][0-9]*'
expect copy_small 'rep movsb' 0
expect copy_large 'rep movsb' 1
expect cse_yes 'imul' 2                         # one on each path, none after
expect cse_no 'imul' 2                          # on one path, and again
expect load_yes '\[rel astra_g' 1
expect load_no '\[rel astra_g' 3                # read, written, read again
in_loop() {     # function, pattern, count: from the first block jumped back to
    n=$(body $1 | awk '/^\.b/ { l = $1; sub(":", "", l); at[l] = NR } { t[NR] = $0 }
        $1 ~ /^j/ && ($2 in at) && !top { top = at[$2]; end = NR } END { if (!top) print "no loop"; for (i = top; i <= end; i++) print t[i] }' | grep -cE "$2|no loop")
    [ "$n" = "$3" ] || { echo "FAIL opt $1: '$2' $n times in the loop, expected $3"; fail=1; }
}
in_loop licm_yes 'imul' 0
expect licm_yes 'imul' 1
in_loop licm_no_trap 'idiv' 1                   # it might not have run
expect check_yes 'xbounds' 0
expect check_no 'jae \.xbounds' 1
expect mask_yes 'xbounds' 0
expect mask_no 'jae \.xbounds' 1
expect strength_yes 'imul' 0
expect strength_yes "add $R, 37" 1
expect strength_no 'imul' 1
expect entry_yes 'cmp ' 1
expect entry_no 'cmp ' 2
expect divide_yes 'idiv' 0
expect divide_no 'idiv' 1
expect const_yes '\[rel' 0
expect const_no '\[rel astra_g' 1
expect regs_free 'rbp|rbx|r1[2-5]' 0            # nothing to save: no call to survive
expect range_yes 'rbx|r1[2-5]|\[rbp' 0          # two lives, none over the call
expect range_no 'rbx|r1[2-5]|\[rbp' '[1-9][0-9]*'
expect arg_yes 'rep movsb' 0                    # the callee copies anyway
expect arg_no 'rep movsb' 1                     # another call comes first
expect result_yes 'rep movsb' 0
expect result_no 'rep movsb' 1                  # somebody could be looking
expect xmm_loop 'addsd xmm[0-9]+, xmm[0-9]+' 1
in_loop xmm_loop 'mov[a-z]* .*xmm' 0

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
