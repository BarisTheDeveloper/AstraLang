#!/usr/bin/env bash
# A build must survive that the files of the previous one are held by another
# process for a moment (a virus scanner, for one).
#   bash tools/test_held_files.sh [compiler]     (default build/astra.exe)
cd "$(dirname "$0")/.."
C=${1:-build/astra.exe}
W=build/held; rm -rf $W; mkdir -p $W
rm -f build/heldfile.*
printf 'process main() { io.println("held"); }\n' > $W/heldfile.ast
# opens PATH shared with nobody, says so in PATH.held, lets go after 1.5 s
cat > $W/hold.ps1 <<'PS'
param($path)
$f = [IO.File]::Open($path, 'OpenOrCreate', 'Read', 'None')
Set-Content "$path.held" 1
Start-Sleep -Milliseconds 1500
$f.Close()
PS
fail=0
for x in asm obj exe; do
    "$C" build $W/heldfile.ast > $W/log 2>&1 || { echo "FAIL held $x: the first build failed"; cat $W/log; exit 1; }
    powershell -NoProfile -ExecutionPolicy Bypass -File $W/hold.ps1 "$(pwd -W)/build/heldfile.$x" & hp=$!
    t0=$SECONDS
    while [ ! -f build/heldfile.$x.held ] && [ $((SECONDS - t0)) -lt 60 ]; do sleep 0.05; done
    [ -f build/heldfile.$x.held ] || { echo "FAIL held $x: the file was never held"; fail=1; }
    "$C" build $W/heldfile.ast > $W/log 2>&1; rc=$?
    [ $rc = 0 ] && [ "$(build/heldfile.exe | tr -d '\r')" = held ] || { echo "FAIL held $x: exit $rc: $(tr -d '\r' < $W/log | tr '\n' ' ')"; fail=1; }
    wait $hp
    rm -f build/heldfile.$x.held
done
rm -rf $W build/heldfile.*
[ $fail = 0 ] && echo "held files: ok"
exit $fail
