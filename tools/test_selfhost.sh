#!/usr/bin/env bash
# Test a compiler written in Astra against the fixtures and the seed.
#   bash tools/test_selfhost.sh [compiler] [--no-opt]
# (default compiler: build/self/astrac.exe, made by tools/bootstrap.sh)
# 1. every executable fixture is built by the compiler and run: stdout, stderr
#    and exit code must match;
# 2. every diagnostic fixture is checked by it and by build/astra.exe: the
#    first error or warning code and the exit code must be the same. How many
#    outputs are identical byte for byte is reported, not required.
cd "$(dirname "$0")/.."
C=build/self/astrac.exe
if [ -n "$1" ] && [ "${1#-}" = "$1" ]; then C=$1; shift; fi
[ -x "$C" ] || { echo "no compiler at $C (run tools/bootstrap.sh)"; exit 2; }
W=build/self/test; mkdir -p $W
pass=0; fail=0
for f in tests/run/*.ast tests/lifetime/pos/*.ast tests/runtime/*.ast tests/irrun/*.ast tests/warnings/*.ast; do
    [ -f $f ] || continue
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
echo "executable fixtures: passed $pass, failed $fail"

codes=0; badcodes=0; same=0
first() { printf '%s\n' "$1" | grep -m1 -o '^[a-z]*\[[EW][0-9]*\]'; }
for f in tests/diagnostics/*.ast tests/lifetime/neg/*.ast tests/warnings/*.ast; do
    [ -f $f ] || continue
    a=$(build/astra.exe check $f 2>&1; echo "rc=$?")
    b=$(timeout 60 $C check $f 2>&1; echo "rc=$?")
    [ "$a" = "$b" ] && same=$((same+1))
    if [ "$(first "$a")" = "$(first "$b")" ] && [ "${a##*rc=}" = "${b##*rc=}" ]; then codes=$((codes+1))
    else badcodes=$((badcodes+1)); echo "DIAG $f: seed $(first "$a"), self $(first "$b")"; fi
done
echo "diagnostic fixtures: same code $codes, different $badcodes, identical output $same"
[ $fail = 0 ] && [ $badcodes = 0 ]
