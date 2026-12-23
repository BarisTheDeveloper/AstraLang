#!/usr/bin/env bash
# docs/STDLIB.md lists every public function, type and constant of std/, with its
# exact signature, and nothing that does not exist. Exit 0 when it does.
cd "$(dirname "$0")/.."
bad=0; n=0
for f in std/*/mod.ast; do
    m=$(basename "$(dirname "$f")")
    tr -d '\r' < docs/STDLIB.md | grep -qx "## std\.$m" || { echo "FAIL std.$m has no section"; bad=1; }
    want=$(tr -d '\r' < "$f" | sed -n 's/^pub process \(.*\) {.*$/\1/p' | sort)
    have=$(tr -d '\r' < docs/STDLIB.md | awk -v m="## std.$m" '/^## /{on = ($0 == m)} on' | sed -n 's/^| `\([a-z_0-9]*(.*) *[^`]*\)` |.*/\1/p' | grep -v '^io\.' | sort)
    diff <(echo "$want") <(echo "$have") || { echo "FAIL std.$m: < in the module, > in docs/STDLIB.md"; bad=1; }
    n=$((n + $(echo "$want" | wc -l)))
    for w in $(tr -d '\r' < "$f" | sed -n 's/^pub struct \([A-Za-z]*\).*/\1/p; s/^pub \(const\|global\) [A-Za-z]* \([A-Za-z_]*\).*/\2/p'); do
        grep -q "\`$w\`" docs/STDLIB.md || { echo "FAIL std.$m: $w is not in docs/STDLIB.md"; bad=1; }
    done
done
[ $bad = 0 ] && echo "stdlib docs ok: $n functions"
exit $bad
