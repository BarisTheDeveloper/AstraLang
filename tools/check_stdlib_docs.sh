#!/usr/bin/env bash
# docs/STDLIB.md lists every public function, method, type and constant of std/, with its
# exact signature, and nothing that does not exist. Exit 0 when it does. The methods of
# a struct are in a table that starts with its name, without `self`: `List[T].push(T value)`.
cd "$(dirname "$0")/.."
bad=0; n=0
for f in std/*/mod.ast; do
    m=$(basename "$(dirname "$f")")
    tr -d '\r' < docs/STDLIB.md | grep -qx "## std\.$m" || { echo "FAIL std.$m has no section"; bad=1; }
    want=$(tr -d '\r' < "$f" | awk '
        /^(pub )?struct /{ owner = ($1 == "pub"); s = $0; sub(/^(pub )?struct /, "", s); sub(/ *\{.*/, "", s); if (/\}$/) owner = 0 }
        /^}/{ owner = 0 }
        /^pub process /{ s0 = $0; sub(/^pub process /, "", s0); sub(/ \{.*$/, "", s0); print s0 }
        owner && /^    pub process /{ s0 = $0; sub(/^ *pub process /, "", s0); sub(/ \{.*$/, "", s0); sub(/\(self(, )?/, "(", s0); print s "." s0 }' | sort)
    have=$(tr -d '\r' < docs/STDLIB.md | awk -v m="## std.$m" '
        /^## /{ on = ($0 == m) }
        !/^\|/{ owner = ""; row = 0; next }
        on {
            row++; cell = $0; sub(/^\| */, "", cell); sub(/ \|.*/, "", cell)
            if (row == 1 && cell ~ /^`[A-Z][A-Za-z]*(\[[A-Z, ]*\])?`$/) { owner = cell; gsub(/`/, "", owner); owner = owner "."; next }
            n = split(cell, part, "`")
            for (i = 2; i <= n; i += 2) if (part[i] ~ /^[a-z_0-9]+(\[[A-Za-z, ]*\])?\(/) print owner part[i]
        }' | sort)
    diff <(echo "$want") <(echo "$have") || { echo "FAIL std.$m: < in the module, > in docs/STDLIB.md"; bad=1; }
    n=$((n + $(echo "$want" | wc -l)))
    for w in $(tr -d '\r' < "$f" | sed -n 's/^pub struct \([A-Za-z]*\(\[[A-Z, ]*\]\)\{0,1\}\).*/\1/p; s/^pub \(const\|global\) [A-Za-z]* \([A-Za-z_]*\).*/\2/p'); do
        grep -qF "\`$w\`" docs/STDLIB.md || { echo "FAIL std.$m: $w is not in docs/STDLIB.md"; bad=1; }
    done
done
[ $bad = 0 ] && echo "stdlib docs ok: $n functions"
exit $bad
