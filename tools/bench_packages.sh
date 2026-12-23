#!/usr/bin/env bash
# Times of the package manager (docs/STAGE13_BENCH.txt).
#   bash tools/bench_packages.sh [RUNS]
# The packages are made here and stand in for GitHub (tests/run_package_tests.sh
# explains how); `github_*` asks the real one, about a public repository, and is left
# out with NONET=1. Works in build/pk_bench/.
cd "$(dirname "$0")/.." || exit 1
TOP=$PWD; A=$TOP/build/self/astrac.exe; N=${1:-11}; W=$TOP/build/pk_bench
rm -rf "$W"; mkdir -p "$W/hub/o" "$W/app/src"; cd "$W" || exit 1
export ASTRA_HOME; ASTRA_HOME=$(cygpath -w "$W/home")
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.file:///$(cygpath -m "$W/hub")/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"
P=10; F=10; L=20                    # packages, files in each, functions in each file
make() { # make K VERSION: package pK depends on p(K-1)
  local d=$W/make/p$1 i j; mkdir -p "$d/src"
  { printf '[package]\nname = "p%s"\nversion = "%s"\n' "$1" "$2"; [ "$1" -gt 1 ] && printf '[dependencies]\np%s = { git = "o/p%s", version = "1.0.0" }\n' $(($1 - 1)) $(($1 - 1)); } > "$d/astra.toml"
  for ((i = 1; i < F; i++)); do for ((j = 0; j < L; j++)); do printf 'pub process f%s(Int n) -> Int {\n    Int s = %s;\n    for (Int i = 0; i < n; i++) { s += i * %s; }\n    return s;\n}\n' $j $j $i; done > "$d/src/m$i.ast"; done
  { for ((i = 1; i < F; i++)); do echo "#use \"m$i.ast\""; done; [ "$1" -gt 1 ] && echo "#use p$(($1 - 1))"
    echo 'pub process value() -> Int {'; echo '    Int s = 0;'; for ((i = 1; i < F; i++)); do echo "    s += m$i.f$i(5);"; done
    [ "$1" -gt 1 ] && echo "    s += p$(($1 - 1)).value();"; echo '    return s;'; echo '}'; } > "$d/src/lib.ast"
  [ -d "$d/.git" ] || { git -C "$d" init -q; git init -q --bare "$W/hub/o/p$1.git"; }
  git -C "$d" add -A; git -C "$d" -c user.name=b -c user.email=b@invalid commit -qm x; git -C "$d" tag "v$2"; git -C "$d" push -q --tags "$W/hub/o/p$1.git"
}
for ((k = 1; k <= P; k++)); do make $k 1.0.0; done
bump() { # another version of p5, with other code in m1
  local d=$W/make/p5
  sed -i "s/^version = .*/version = \"1.0.$1\"/; s/{ git = \"o\/p4\".*/{ git = \"o\/p4\", version = \"1.0.0\" }/" "$d/astra.toml"
  git -C "$d" add -A; git -C "$d" -c user.name=b -c user.email=b@invalid commit -qm x; git -C "$d" tag "v1.0.$1"; git -C "$d" push -q --tags "$W/hub/o/p5.git"
}
printf '[package]\nname = "app"\n[dependencies]\np%s = { git = "o/p%s", version = "1.0.0" }\n' $P $P > app/astra.toml
printf '#use p%s\nprocess main() { io.println(p%s.value()); }\n' $P $P > app/src/main.ast
mkdir -p none/src; printf '[package]\nname = "app"\n' > none/astra.toml; printf 'process main() { io.println(1); }\n' > none/src/main.ast
mkdir -p glob/src; cp none/astra.toml glob/; printf '#use p%s\nprocess main() { io.println(p%s.value()); }\n' $P $P > glob/src/main.ast
case_() { # case_ NAME FOLDER BEFORE COMMAND...
  local n=$1 d=$2 b=$3 i v= t0 t1; shift 3
  for ((i = 0; i < N; i++)); do
    (cd "$d" && eval "$b") > /dev/null 2>&1
    t0=$(date +%s%N); (cd "$d" && "$@") > "$W/out" 2>&1 || [ "${MAYFAIL:-}" ] || { echo "$n failed"; cat "$W/out"; exit 1; }; t1=$(date +%s%N)
    v+="$(((t1 - t0) / 100000)) "
  done
  printf '%s\n' $v | sort -n | awk -v n="$n" '{a[NR]=$1/10} END {printf "%-36s %9.1f %9.1f %9.1f\n", n, a[int((NR+1)/2)], a[1], a[NR]}'
}
echo "packages: $P in a chain, $F files and $((L * 5 * (F - 1) + 30)) lines each; runs: $N"
printf '%-36s %9s %9s %9s\n' "case (ms)" median min max
case_ process_start app : "$A" version
if [ -z "${NONET:-}" ]; then
  export GIT_CONFIG_COUNT=0
  MAYFAIL=1 case_ github_ask_for_tags none : "$A" add octocat/Hello-World
  MAYFAIL=1 case_ github_download_one_commit none : "$A" add octocat/Hello-World@7fd1a60b01f91b314f59955a4e4d4e80d8edf11d
  export GIT_CONFIG_COUNT=1
fi
case_ install_first_all_downloaded app 'rm -rf packages astra.lock ../home' "$A" install
case_ install_from_lock_downloading app 'rm -rf packages ../home' "$A" install
case_ install_from_lock_and_cache app 'rm -rf packages' "$A" install
case_ install_nothing_to_do app : "$A" install
case_ update_all_asks_for_all_tags app : "$A" update
case_ tree_reads_only_the_lock app : "$A" tree
case_ check_with_packages app : "$A" check
case_ check_without_packages none : "$A" check
case_ build_first_debug app 'rm -rf build' "$A" build
case_ build_first_release app 'rm -rf build' "$A" build --release
case_ build_unchanged_verifies_all app : "$A" build
case_ build_unchanged_no_packages none : "$A" build
for ((k = 1; k <= N; k++)); do
  sed -i "s/Int s = [0-9]*;/Int s = $k;/" make/p5/src/m1.ast; bump $k
done
case_ build_after_one_package_changed app '"$A" build; "$A" add o/p5@v1.0.$((i + 1))' "$A" build
(cd app && "$A" remove p5) > /dev/null 2>&1
case_ global_install_from_cache app 'rm -rf ../home/packages ../home/global.lock' "$A" add o/p$P --global
case_ global_lookup_add glob 'cp ../none/astra.toml .; rm -f astra.lock' "$A" add p$P --from-global
case_ global_build_unchanged glob '"$A" build' "$A" build
echo
echo "cache: $(du -sk "$W/home/cache/archives" | cut -f1) KB in $(ls "$W/home/cache/archives" | wc -l) archives; packages: $(du -sk app/packages | cut -f1) KB"
