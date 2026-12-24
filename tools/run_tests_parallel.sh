#!/usr/bin/env bash
# The whole suite of tests/run_tests.sh, split into parts that run side by side.
#   bash tools/run_tests_parallel.sh [JOBS]      (default 6)
# Every part runs in its own copy of the repository under build/par/, because the
# compiler writes to build\ below the current directory, so no two parts share
# an output. The self-hosted parts start once the bootstrap part has finished.
# The totals add up to those of the serial run, except that a checkout whose
# build/par/cli path is longer than 46 characters runs one more CLI case
# (name_200_too_deep, the Windows limit of 259 characters). A part that does not end with its
# "passed: N failed: M" line, or whose exit code disagrees with it, is a failure.
# Logs: build/par/<part>.log and <part>.exit. Exit 0 only when nothing failed.
cd "$(dirname "$0")/.." || exit 1
JOBS=${1:-6}
P=build/par
[ -x build/astra.exe ] || { echo "build/astra.exe missing -- run tools/build_compiler.sh"; exit 1; }
mkdir build/.par-lock 2>/dev/null || { echo "another parallel run holds build/.par-lock (remove it if none is running)"; exit 1; }
trap 'rmdir build/.par-lock' EXIT
rm -rf "$P"; mkdir -p "$P"

SH=4            # shards of the fixture section
first=(self-boot irbackend cli ir limits)
for ((k = 0; k < SH; k++)); do first+=("fixtures-$k"); done
second=(self-exec self-noopt self-stage1 self-diag self-stage1-diag self-stress self-build self-packages self-lsp)

sandbox() { # a copy of the tracked files, with the compiler under test
  mkdir -p "$P/$1/build"
  git ls-files -z --cached --others --exclude-standard | grep -zv '^build/' | xargs -0 cp --parents -t "$P/$1"
  cp build/astra.exe "$P/$1/build/"; cp toolchain.conf "$P/$1/"
  cp runtime/runtime.obj "$P/$1/runtime/"
}
part() {
  local n=$1 sec=$1 shard= t0=$SECONDS
  case $n in fixtures-*) sec=fixtures; shard=${n#fixtures-}/$SH ;; esac
  sandbox "$n"
  case $n in self-boot) ;; self-*) mkdir -p "$P/$n/build/self"; cp "$P"/self-boot/build/self/{stage1,stage3,astrac}.exe "$P/$n/build/self/" ;; esac
  (cd "$P/$n" && SECTIONS=$sec SHARD=$shard bash tests/run_tests.sh) > "$P/$n.log" 2>&1
  echo $? > "$P/$n.exit"
  echo "$n: $(tail -1 "$P/$n.log")  ($((SECONDS - t0)) s)"
}
run() { # the parts named, at most JOBS at a time
  local n
  for n in "$@"; do
    while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
    part "$n" &
  done
}
run "${first[@]}"
while [ ! -f "$P/self-boot.exit" ]; do wait -n || true; done
run "${second[@]}"
wait

pass=0; fail=0
for n in "${first[@]}" "${second[@]}"; do
  grep '^FAIL' "$P/$n.log" | sed "s/^/[$n] /"
  read -r p f < <(sed -n 's/^passed: \([0-9]*\)   failed: \([0-9]*\)\r*$/\1 \2/p' "$P/$n.log" | tail -1)
  rc=$(cat "$P/$n.exit" 2>/dev/null)
  if [ -z "$p" ] || { [ "$f" = 0 ] && [ "$rc" != 0 ]; } || { [ "$f" != 0 ] && [ "$rc" = 0 ]; } || [ $((p + f)) = 0 ]; then
    echo "FAIL [$n] did not complete (exit ${rc:-none})"; fail=$((fail + 1))
  fi
  pass=$((pass + ${p:-0})); fail=$((fail + ${f:-0})); p=; f=
done
echo
echo "passed: $pass   failed: $fail"
[ $fail -eq 0 ]
