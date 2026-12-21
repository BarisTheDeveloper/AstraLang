#!/usr/bin/env bash
# Differential test of diagnostics: damage fixture programs in deterministic
# ways and require the seed and the compiler written in Astra to say the same,
# byte for byte, with the same exit code.
#   bash tools/diff_diag.sh [FIRST_SEED] [COUNT] [compiler]
# A mismatching program is kept in build/diffdiag/fail_<seed>.ast.
cd "$(dirname "$0")/.."
FIRST=${1:-1}; COUNT=${2:-200}; C=${3:-build/self/astrac.exe}
[ -x "$C" ] || { echo "no compiler at $C (run tools/bootstrap.sh)"; exit 2; }
W=build/diffdiag; mkdir -p $W; rm -f $W/fail_*
files=(tests/run/*.ast tests/lifetime/pos/*.ast tests/lifetime/neg/*.ast tests/irrun/*.ast tests/warnings/*.ast)

mutate() { # seed, source file
    tr -d '\r' < "$2" | awk -v seed="$1" '
    function pick(n) { return 1 + int(rand() * n) }
    BEGIN {
        srand(seed)
        nw = split("Int Float Bool Char String Void Ptr[Int] struct process return if else while for break continue const global new delete null true false x y main ( ) { } [ ] ; , . = == + - * / % & && || ! < <= > >= << >> ++ -- += 0 1 4 65 2.5 \"s\" \047c\047 S q9", word, " ")
    }
    { line[NR] = $0 }
    END {
        edits = pick(3)
        for (e = 0; e < edits; e++) {
            i = pick(NR); kind = pick(6); s = line[i]
            n = split(s, t, /[ ]+/)
            if (kind == 1) line[i] = ""
            else if (kind == 2) line[i] = s "\n" s
            else if (kind == 3 && length(s) > 0) { p = pick(length(s)); line[i] = substr(s, 1, p - 1) substr(s, p + 1) }
            else if (kind == 4) { p = pick(length(s) + 1); line[i] = substr(s, 1, p - 1) " " word[pick(nw)] " " substr(s, p) }
            else if (kind == 5 && n > 0) { t[pick(n)] = word[pick(nw)]; line[i] = t[1]; for (k = 2; k <= n; k++) line[i] = line[i] " " t[k] }
            else { j = pick(NR); tmp = line[i]; line[i] = line[j]; line[j] = tmp }
        }
        for (i = 1; i <= NR; i++) print line[i]
    }'
}

same=0; bad=0; errors=0
for ((seed = FIRST; seed < FIRST + COUNT; seed++)); do
    RANDOM=$seed
    src=${files[$((RANDOM % ${#files[@]}))]}
    mutate $seed "$src" > $W/m.ast
    a=$(timeout 60 build/astra.exe check $W/m.ast 2>&1; echo "rc=$?")
    b=$(timeout 60 $C check $W/m.ast 2>&1; echo "rc=$?")
    # a crash or a hang is a failure even when both do it
    case ${a##*rc=}${b##*rc=} in 00|01|10|11) ;; *) bad=$((bad+1)); cp $W/m.ast $W/fail_$seed.ast; echo "CRASH seed $seed (from $src): seed rc=${a##*rc=}, self rc=${b##*rc=}"; continue ;; esac
    if [ "$a" = "$b" ]; then same=$((same+1)); [ "${a##*rc=}" != 0 ] && errors=$((errors+1))
    else bad=$((bad+1)); cp $W/m.ast $W/fail_$seed.ast; echo "DIFF seed $seed (from $src)"; fi
done
echo "same: $same   different: $bad   of the same, rejected: $errors"
[ $bad = 0 ]
