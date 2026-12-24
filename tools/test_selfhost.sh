#!/usr/bin/env bash
# Test a compiler written in Astra against the fixtures and the seed.
#   bash tools/test_selfhost.sh [compiler] [flags for its builds]
# PARTS selects what runs (default "exec diag limits"); SHARD=k/n takes every n-th
# test of exec, from the k-th (0-based).
# (default compiler: build/self/astrac.exe, made by tools/bootstrap.sh)
# 1. every executable fixture is built by the compiler and run: stdout, stderr
#    and exit code must match;
# 2. every diagnostic fixture is checked by it and by build/astra.exe: the
#    whole output and the exit code must be identical byte for byte;
# 3. the compiler's own capacity limits (tools/test_selfhost_limits.sh).
cd "$(dirname "$0")/.."
C=build/self/astrac.exe
if [ -n "$1" ] && [ "${1#-}" = "$1" ]; then C=$1; shift; fi
[ -x "$C" ] || { echo "no compiler at $C (run tools/bootstrap.sh)"; exit 2; }
W=build/self/test; mkdir -p $W
PARTS=${PARTS:-exec diag limits}
part() { case " $PARTS " in *" $1 "*) return 0 ;; esac; return 1; }
pass=0; fail=0; differ=0
shard_i=0
mine() { [ -z "${SHARD:-}" ] && return 0; shard_i=$((shard_i + 1)); [ $(( (shard_i - 1) % ${SHARD#*/} )) -eq ${SHARD%/*} ]; }
if part exec; then
for f in tests/run/*.ast tests/modules/run/*.ast tests/std/*.ast tests/std/runtime/*.ast tests/lifetime/pos/*.ast tests/runtime/*.ast tests/irrun/*.ast tests/warnings/*.ast; do
    [ -f $f ] || continue
    mine || continue
    b=${f%.ast}; name=$(basename $b)
    rm -f build/$name.exe
    if ! timeout 120 $C build $f "$@" > $W/build.log 2>&1; then
        echo "BUILD $f: $(head -3 $W/build.log | tr '\n' ' ')"; fail=$((fail+1)); continue
    fi
    got=$(set -o pipefail; timeout 60 build/$name.exe 2>$W/stderr </dev/null | tr -d '\r'); rc=$?
    want_rc=0; [ -f $b.exit ] && want_rc=$(tr -d '\r\n ' < $b.exit)
    want_err=; [ -f $b.expected_stderr ] && want_err=$(tr -d '\r' < $b.expected_stderr)
    ok=1
    [ -f $b.expected ] && [ "$got" != "$(tr -d '\r' < $b.expected)" ] && ok=0
    [ "$rc" = "$want_rc" ] || ok=0
    [ "$(tr -d '\r' < $W/stderr)" = "$want_err" ] || ok=0
    if [ $ok = 1 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "RUN $f: exit $rc, expected $want_rc"; fi
done
# an executable that just ran can be rebuilt at once
if mine; then
f=tests/run/$(ls tests/run | grep -m1 '\.ast$'); ok=1
for i in 1 2 3 4 5; do
    $C run $f "$@" >/dev/null 2>&1 || ok=0
    $C build $f "$@" >/dev/null 2>&1 || ok=0
done
if [ $ok = 1 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "RUN relink after run: a rebuild failed"; fi
fi
if ! mine; then :
elif bash tools/test_std_io.sh $C "$@"; then pass=$((pass+1)); else fail=$((fail+1)); echo "RUN standard input"; fi
echo "executable fixtures: passed $pass, failed $fail"
fi

if part diag; then
same=0
for f in tests/diagnostics/*.ast tests/modules/diag/*.ast tests/lifetime/neg/*.ast tests/warnings/*.ast; do
    [ -f $f ] || continue
    a=$(build/astra.exe check $f 2>&1; echo "rc=$?")
    b=$(timeout 60 $C check $f 2>&1; echo "rc=$?")
    if [ "$a" = "$b" ]; then same=$((same+1))
    else differ=$((differ+1)); echo "DIAG $f differs from the seed"; fi
done
echo "diagnostic fixtures: identical to the seed $same, different $differ"
fi
if part limits; then bash tools/test_selfhost_limits.sh $C || fail=$((fail+1)); fi
[ $fail = 0 ] && [ $differ = 0 ]
