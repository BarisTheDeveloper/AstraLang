#!/usr/bin/env bash
# The whole suite of tests/run_tests.sh, split into parts that run side by side.
#   bash tools/run_tests_parallel.sh [JOBS]      (default: one per processor thread)
# JOBS=2 or so leaves the machine usable; every part keeps to one worker of its own
# (the random builds in self-build to at most four).
# Every part runs in its own copy of the repository under build/par/, because the
# compiler writes to build\ below the current directory, so no two parts share
# an output. A long section is divided: `self-exec-1` is its shard 1 (SHARD in
# tests/run_tests.sh). The self-hosted parts start once the bootstrap has finished.
# The totals add up to those of the serial run, except that a checkout whose
# build/par/cli path is longer than 46 characters runs one more CLI case
# (name_200_too_deep, the Windows limit of 259 characters). A part that does not end with its
# "passed: N failed: M" line, or whose exit code disagrees with it, is a failure.
# Logs: build/par/<part>.log and <part>.exit. Exit 0 only when nothing failed.
cd "$(dirname "$0")/.." || exit 1
JOBS=${1:-$(nproc)}
[[ $JOBS =~ ^[1-9][0-9]*$ ]] || { echo "usage: bash tools/run_tests_parallel.sh [JOBS]"; exit 2; }
P=build/par
[ -x build/astra.exe ] || { echo "build/astra.exe missing -- run tools/build_compiler.sh"; exit 1; }
stale=$(find compiler runtime/runtime.asm \( -name '*.asm' -o -name '*.inc' \) -newer build/astra.exe | head -1)
[ -z "$stale" ] || { echo "build/astra.exe is older than $stale -- run tools/build_compiler.sh"; exit 1; }
mkdir build/.par-lock 2>/dev/null || { echo "another parallel run holds build/.par-lock (remove it if none is running)"; exit 1; }
trap 'rmdir build/.par-lock' EXIT
rm -rf "$P"; mkdir -p "$P"

# the parts of a section: its name, or name-0 name-1 ... when it is divided
declare -A shards=([fixtures]=8 [irbackend]=8 [self-exec]=4 [self-noopt]=4 [self-stage1]=4 [self-build]=8 [self-checks]=4)
parts_of() { local n k; for n in "$@"; do if [ -n "${shards[$n]:-}" ]; then for ((k = 0; k < shards[$n]; k++)); do echo "$n-$k"; done; else echo "$n"; fi; done; }
# in the order in which they start: what takes long comes first
first=(self-boot $(parts_of cli irbackend fixtures ir limits))
second=($(parts_of self-packages self-checks self-build self-lsp self-noopt self-exec self-stage1 self-diag self-stage1-diag self-stress))

# a copy of the tracked files, with the compiler under test. It is made once and copied
# as a folder for every part, which takes a sixth of the time.
mkdir -p "$P/.base/build"
git ls-files -z --cached --others --exclude-standard | grep -zv '^build/' | xargs -0 cp --parents -t "$P/.base" || exit 1
cp build/astra.exe "$P/.base/build/"; cp toolchain.conf "$P/.base/"; cp runtime/runtime.obj "$P/.base/runtime/"
part() {
  local n=$1 sec=$1 shard= t0=$SECONDS
  if [[ $n =~ -[0-9]+$ ]]; then sec=${n%-*}; shard=${n##*-}/${shards[$sec]}; fi
  cp -r "$P/.base" "$P/$n"
  # what others wait for, or what takes longest, goes before the rest
  case $n in self-boot|self-checks-2|self-packages) ;; *) renice -n 5 -p $BASHPID > /dev/null 2>&1 ;; esac
  case $n in self-boot) ;; self-*) mkdir -p "$P/$n/build/self"; cp "$P"/self-boot/build/self/{stage1.exe,stage3.exe,astrac.exe,astrac.ast} "$P/$n/build/self/" ;; esac
  (cd "$P/$n" && SECTIONS=$sec SHARD=$shard WORKERS=1 JOBS=$((JOBS < 4 ? JOBS : 4)) bash tests/run_tests.sh) > "$P/$n.log" 2>&1
  echo $? > "$P/$n.exit"
  echo "$n: $(tail -1 "$P/$n.log")  ($((SECONDS - t0)) s)"
}
a=0; b=0
while [ $a -lt ${#first[@]} ] || [ $b -lt ${#second[@]} ]; do
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
  # what needs the bootstrap is on the longer way to the end
  if [ -f "$P/self-boot.exit" ] && [ $b -lt ${#second[@]} ]; then part "${second[b]}" & b=$((b + 1))
  elif [ $a -lt ${#first[@]} ]; then part "${first[a]}" & a=$((a + 1))
  else wait -n; fi
done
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
