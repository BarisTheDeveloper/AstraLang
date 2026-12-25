# Split a generated single-file program into modules that mean the same.
#   awk -v seed=N -v dir=OUTDIR -f tools/split_modules.awk program.ast
# Writes OUTDIR/p.ast (main) and OUTDIR/m1.ast ... Every top-level declaration
# goes into some module after those it needs; declarations that need each other
# stay together. Everything is pub; about half of the uses say `m2.name`.
# Every module also has a private `state` and `same`, so names repeat.
# Expects what tools/diff_test.sh generates: declarations start in column 1.
# With -v chunks=K it is for a large program (tools/test_selfhost_modules.sh):
# K modules of about the same size in the order of the dependencies, and only
# calls are written with the module in front; every module has the imports of the source.
# A name that an imported module of std/ has too always gets its module in front.
function pick(n) { return int(rand() * n) }
# the names (declared here) that text t uses, outside of strings and not after a dot
function uses(t, i,    s, w, c) {
    s = t; gsub(/"([^"\\]|\\.)*"/, "\"\"", s); gsub(/\/\/[^\n]*/, "", s)
    while (match(s, /[A-Za-z_][A-Za-z_0-9]*/)) {
        w = substr(s, RSTART, RLENGTH); c = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""
        if (c != "." && (w in id) && id[w] != i && !((i, id[w]) in need)) { need[i, id[w]] = 1; to[i, deg[i]++] = id[w] }
        s = " " substr(s, RSTART + RLENGTH)
        if (c == "") continue
    }
}
function qualified(t, m,    out, w, c, q) {
    out = ""
    while (match(t, /"([^"\\]|\\.)*"|\/\/[^\n]*|[A-Za-z_][A-Za-z_0-9]*/)) {
        w = substr(t, RSTART, RLENGTH); out = out substr(t, 1, RSTART - 1)
        c = substr(out, length(out), 1)
        if (c != "." && (w in id) && where[id[w]] != m) { used[m, where[id[w]]] = 1; if ((pick(2) || (w in taken)) && (!chunks || substr(t, RSTART + RLENGTH, 1) == "(")) out = out "m" where[id[w]] "." }
        out = out w; t = substr(t, RSTART + RLENGTH)
    }
    return out t
}
/^#use/ {
    lib = lib $0 "\n"; file = $2; sub(/\r$/, "", file)
    if (sub(/^std\./, "std/", file)) {
        file = file "/mod.ast"
        while ((getline line < file) > 0) if (line ~ /^pub process /) { split(line, part, /[ (\[]/); taken[part[3]] = 1 }
        close(file)
    }
    next
}
/^(struct|enum|global|const|process) / {
    n++; text[n] = $0
    if ($1 == "global" || $1 == "const") { name = $3 } else { name = $2 }
    sub(/[^A-Za-z_0-9].*/, "", name)
    id[name] = n; open = ($0 !~ /[};]$/); if (name == "main") main = n
    next
}
n > 0 { text[n] = text[n] "\n" $0 }
# Tarjan: the circles, each after everything it needs
function visit(v,    k, w, x) {
    num[v] = low[v] = ++clock; stack[++top] = v; on[v] = 1
    for (k = 0; k < deg[v]; k++) {
        w = to[v, k]
        if (!(w in num)) { visit(w); if (low[w] < low[v]) low[v] = low[w] }
        else if (on[w] && num[w] < low[v]) low[v] = num[w]
    }
    if (low[v] == num[v]) {
        if (placed >= m * n / chunks && v != main) m++
        do { x = stack[top--]; on[x] = 0; where[x] = m; placed++ } while (x != v)
    }
}
END {
    srand(seed)
    for (i = 1; i <= n; i++) uses(text[i], i)
    m = 1
    if (chunks) for (i = 1; i <= n; i++) if (!(i in num) && i != main) visit(i)
    if (!chunks) for (k = 1; k <= n; k++) for (i = 1; i <= n; i++) if ((i, k) in need) for (j = 1; j <= n; j++) if ((k, j) in need) need[i, j] = 1
    mods = 2 + pick(4); left = chunks ? 0 : n; per = int(n / mods) + 1
    while (left > 1) {                  # main is last
        # what can come now: everything it needs is placed or in its own circle
        nc = 0
        for (i = 1; i <= n; i++) {
            if (i == main || (i in where)) continue
            ok = 1
            for (j = 1; j <= n; j++) if (((i, j) in need) && !(j in where) && !((j, i) in need)) ok = 0
            if (ok) cand[nc++] = i
        }
        i = cand[pick(nc)]
        for (j = 1; j <= n; j++) if (j == i || (((i, j) in need) && ((j, i) in need))) { if (!(j in where)) { where[j] = m; left--; count++ } }
        if (count >= per && left > 1) { m++; count = 0 }
    }
    where[main] = 0; delete used
    for (k = 0; k <= m; k++) {
        body = ""
        for (i = 1; i <= n; i++) if (where[i] == k && text[i] ~ /^struct/) gsub(/\n    process /, "\n    pub process ", text[i])
        for (i = 1; i <= n; i++) if (where[i] == k) body = body (i == main ? "" : "pub ") qualified(text[i], k) "\n"
        head = chunks ? lib : "#use std.io\n"; nu = 0
        for (j = 1; j <= m; j++) if ((k, j) in used) u[nu++] = j
        while (nu > 0) { i = pick(nu); head = head "#use \"" (pick(3) ? "" : "./") "m" u[i] ".ast\"\n"; u[i] = u[--nu] }
        if (pick(2)) tail = "global Int state = " k ";\nprocess same() -> Int { state += 1; return state; }\n"; else tail = ""
        printf "%s%s%s", head, body, tail > (dir "/" (k == 0 ? "p" : "m" k) ".ast")
    }
}
