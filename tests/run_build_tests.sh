#!/usr/bin/env bash
# Tests of the project build system (docs/STAGE12.md): command line, astra.toml,
# incremental builds, cache, run/test/clean/new, safety.
#   bash tests/run_build_tests.sh [astra.exe] [--verbose]
# Everything happens in build/bs_tmp/. Needs build/self/astrac.exe.
# Every incremental result is also compared, byte for byte, with what a build
# without the cache makes of the same sources.
# SHARD=k/n takes every n-th unit, from the k-th (0-based): the blocks that begin with
# `if unit`, which need nothing from each other, and each program at "behave alike".
cd "$(dirname "$0")/.." || exit 1
TOP=$PWD
A=$TOP/build/astra.exe
verbose=0
for a in "$@"; do case $a in --verbose) verbose=1 ;; *) A=$(realpath "$a") ;; esac; done
SELF=$TOP/build/self/astrac.exe
[ -x "$A" ] && [ -x "$SELF" ] || { echo "FAIL build: astra.exe or build/self/astrac.exe is missing"; echo "passed: 0   failed: 1"; exit 1; }
W=$TOP/build/bs_tmp
rm -rf "$W"; mkdir -p "$W"; cd "$W" || exit 1
pass=0; fail=0
unit_i=0
unit() { [ -z "${SHARD:-}" ] && return 0; unit_i=$((unit_i + 1)); [ $(( (unit_i - 1) % ${SHARD#*/} )) -eq ${SHARD%/*} ]; }

ok() { pass=$((pass + 1)); [ $verbose = 1 ] && echo "ok   build/$1"; return 0; }
bad() { fail=$((fail + 1)); echo "FAIL build/$1"; [ -n "${2:-}" ] && echo "     $2"; sed 's/^/     | /' "$W/out" | head -20; return 0; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want '$3', got '$2'"; fi; }
# run the compiler; stdout+stderr in $W/out, the exit code in $rc
r() { "$A" "$@" > "$W/out" 2>&1 < /dev/null; rc=$?; }
# t NAME EXIT TEXT... -- the last r ended with EXIT and printed every TEXT
t() {
  local n=$1 e=$2 s; shift 2
  [ $rc = "$e" ] || { bad "$n" "exit $rc, want $e"; return; }
  for s in "$@"; do grep -qF -- "$s" "$W/out" || { bad "$n" "missing: $s"; return; }; done
  ok "$n"
}
no() { if grep -qF -- "$2" "$W/out"; then bad "$1" "unwanted: $2"; else ok "$1"; fi; }
exists() { if [ -e "$2" ]; then ok "$1"; else bad "$1" "missing file $2"; fi; }
gone() { if [ -e "$2" ]; then bad "$1" "file is there: $2"; else ok "$1"; fi; }

# a program of four modules: main -> mid -> leaf, main -> other
project() {
  rm -rf "$1"; mkdir -p "$1/src"
  printf '[package]\nname = "app"\n' > "$1/astra.toml"
  printf '#use std.io\n#use "mid.ast"\n#use "other.ast"\nprocess main() -> Int {\n    io.println(mid.text(20));\n    io.println(other.value());\n    return 0;\n}\n' > "$1/src/main.ast"
  printf '#use "leaf.ast"\nglobal Int calls = 0;\npub process text(Int n) -> Int {\n    calls += 1;\n    for (Int i = 0; i < 2; i++) { n += leaf.twice(n); }\n    return n + calls;\n}\n' > "$1/src/mid.ast"
  printf 'pub process twice(Int n) -> Int {\n    return n * 2;\n}\npub process unused(Int n) -> Int {\n    Int s = 0;\n    for (Int i = 0; i < n; i++) { s += i; }\n    return s;\n}\n' > "$1/src/leaf.ast"
  printf 'pub global Int start = 5;\npub process value() -> Int {\n    Int s = start;\n    for (Int i = 0; i < 3; i++) { s += i; }\n    return s;\n}\n' > "$1/src/other.ast"
}
# same NAME DIR [OPTIONS] -- the executable is the one a build without cache makes
same() {
  local n=$1 d=$2; shift 2
  local p=debug; case " $* " in *" --release "*) p=release ;; esac
  "$A" build "$d" "$@" --no-cache --output "$W/fresh.exe" > "$W/out" 2>&1 || { bad "$n" "the build without cache failed"; return; }
  if [ $p = debug ]; then   # the name of the .pdb and an id of it are in the file
    local a b; a=$("$d/build/$p/app.exe"; echo $?); b=$("$W/fresh.exe"; echo $?)
    is "$n" "$a" "$b"
  elif cmp -s "$d/build/$p/app.exe" "$W/fresh.exe"; then ok "$n"
  else bad "$n" "differs from a build without cache"; fi
}
compiled() { is "$1" "$(sed -n 's/^\[2\/4\] Cache: \([0-9]*\) reused, \([0-9]*\) to compile\r*$/\1+\2/p' "$W/out")" "$2"; }

# what every unit may use
printf 'process main() -> Int {\n    io.println("one");\n    return 0;\n}\n' > one.ast
mkdir empty

# ---------------------------------------------------------- command line ---
if unit; then
project p
r build --help; t cli_build_help 0 "--file" "--output" "--release" "--no-cache"
r --help; t cli_help 0 "astra build" "astra new"
r build; t cli_no_project 2 "astra.toml"
r build nothere; t cli_no_folder 2 "no folder nothere"
r build empty; t cli_folder_without_toml 2 "no astra.toml in empty"
r build p p; t cli_two_projects 2 "unexpected argument"
r build p -f one.ast; t cli_project_and_file 2 "exclude each other"
r build -f one.ast p; t cli_file_and_project 2 "exclude each other"
r build -f; t cli_file_missing_value 2 "-f needs"
r build --file --release; t cli_file_value_is_option 2 "--file needs"
r build p -o; t cli_output_missing_value 2 "-o needs"
r build -f one.ast -f one.ast; t cli_file_twice 2 "twice"
r build p -o a.exe -o b.exe; t cli_output_twice 2 "twice"
r build p --debug --release; t cli_profiles_conflict 2 "exclude each other"
r build p -g -r; t cli_short_profiles_conflict 2 "exclude each other"
r build p --fast; t cli_unknown_option 2 "no option --fast"
r build p -x; t cli_unknown_short 2 "no option -x"
r build -f none.ast; t cli_file_not_there 2 "no file none.ast"
r build -f p; t cli_file_is_folder 2 "NAME.ast"
r build -f p/astra.toml; t cli_file_not_ast 2 "NAME.ast"
r build p -o x.txt; t cli_output_not_exe 2 ".exe"
mkdir dir.exe; r build p -o dir.exe; t cli_output_is_folder 3 "is a folder"
r build p -- x; t cli_rest_only_for_run 2 "only \`run\`"
r check p --release; t cli_check_has_no_profile 2 "no option --release"
r build one.ast -r; t cli_old_form_keeps_its_options 2 "error: "
r build ""; t cli_empty_name 2 "error: "

r build -f one.ast; t file_build 0 "Built build\\one.exe"
is file_runs "$(build/one.exe)" "one"
r build -f one.ast; t file_up_to_date 0 "Up to date"
r build --file=one.ast; t cli_no_equals_form 2 "error: "
r build -f one.ast -o out/deep.exe; t file_output 3 "cannot create"
r build -f one.ast -o named.exe -r; t file_output_release 0 "Built named.exe"
is file_output_runs "$(./named.exe)" "one"
r build one.ast; t file_old_form_shares_name 0 "built build"
mkdir twin; cp one.ast twin/one.ast
r build -f twin/one.ast; t file_other_owner 2 "belongs to another source"
r build -f twin/one.ast -o twin.exe; t file_other_owner_output 0 "Built twin.exe"
r build -f p/src/main.ast; t file_with_modules 0 "Resolved 5 modules"
is file_with_modules_runs "$(build/main.exe | tr -d '\r' | tr '\n' ' ')" "181 8 "
r run -f one.ast; t file_run 0 "one"
r check -f one.ast; t file_check 0 "ok: one.ast"
r clean; t file_clean 0 "cleaned"
gone file_clean_exe build/one.exe
exists file_clean_keeps_output named.exe
exists file_clean_keeps_source one.ast

fi
# ---------------------------------------------------------- configuration ---
if unit; then
mkdir -p cfg/src; printf 'process main() { io.println("main"); }\n' > cfg/src/main.ast
printf 'process main() { io.println("other"); }\n' > cfg/src/other.ast
for f in "$TOP"/tests/build/config/good/*.toml; do
  n=$(basename "$f" .toml); cp "$f" cfg/astra.toml
  (cd cfg && "$A" build > "$W/out" 2>&1 < /dev/null); rc=$?
  mapfile -t want < <(tr -d '\r' < "${f%.toml}.expected")
  t "config/good/$n" 0 "${want[@]}"
done
rm -rf cfg/build
for f in "$TOP"/tests/build/config/bad/*.toml; do
  n=$(basename "$f" .toml); cp "$f" cfg/astra.toml
  (cd cfg && "$A" build > "$W/out" 2>&1 < /dev/null); rc=$?
  mapfile -t want < <(tr -d '\r' < "${f%.toml}.expected_err")
  t "config/bad/$n" 1 "${want[@]}"
done
gone config_errors_build_nothing cfg/build
rm cfg/src/main.ast; printf '[package]\nname = "app"\n' > cfg/astra.toml
r build cfg; t config_no_default_entry 1 "there is no src/main.ast"
rm cfg/astra.toml; mkdir cfg/astra.toml; r build cfg; t config_is_folder 2 "no astra.toml"

fi
# ------------------------------------------------------------ incremental ---
for o in "" --release; do
  unit || continue
  k=inc${o#-}; prof=debug; [ -n "$o" ] && prof=release
  project p
  r build p $o; t $k/first 0 "[4/4] Linking"; compiled $k/first_compiles_all 0+5
  same $k/first_same p $o
  r build p $o; t $k/unchanged 0 "Up to date"; no $k/unchanged_does_nothing "[1/4]"
  touch p/src/*.ast; r build p $o; t $k/time_stamps_do_not_count 0 "Up to date"
  echo '// a comment' >> p/src/leaf.ast
  r build p $o; t $k/comment 0; compiled $k/comment_only_its_module 4+1
  same $k/comment_same p $o
  sed -i 's/n \* 2/n * 3/' p/src/leaf.ast
  r build p $o; t $k/leaf 0
  # optimized, `twice` may be copied into mid, and with it into main
  if [ -n "$o" ]; then compiled $k/leaf_and_all_above_it 2+3; else compiled $k/leaf_only 4+1; fi
  same $k/leaf_same p $o
  sed -i 's/i < 3/i < 4/' p/src/other.ast
  r build p $o; t $k/body 0; compiled $k/body_only_its_module 4+1; same $k/body_same p $o
  sed -i 's/start = 5/start = 6/' p/src/other.ast
  r build p $o; t $k/global 0; same $k/global_same p $o
  sed -i 's/pub process value()/pub process value(Int k)/; s/s = start/s = start + k/' p/src/other.ast
  r build p $o; t $k/signature_error 1 "p\\src\\main.ast:6" "error["
  exists $k/failed_build_keeps_the_last p/build/$prof/app.exe
  r build p $o; t $k/signature_error_again 1 "p\\src\\main.ast:6"
  sed -i 's/other.value()/other.value(1)/' p/src/main.ast
  r build p $o; t $k/signature 0; compiled $k/signature_and_importer 3+2; same $k/signature_same p $o
  printf 'pub process f() -> Int { return 9; }\n' > p/src/more.ast
  sed -i 's/^#use "other.ast"/&\n#use "more.ast"/; s/return 0;/io.println(more.f());\n    return 0;/' p/src/main.ast
  r build p $o; t $k/added_module 0 "Resolved 6 modules"; compiled $k/added_module_count 4+2; same $k/added_same p $o
  sed -i '/more/d' p/src/main.ast; rm p/src/more.ast
  r build p $o; t $k/removed_module 0 "Resolved 5 modules"; compiled $k/removed_module_reuses 5+0; same $k/removed_same p $o
  rm p/build/$prof/app.exe
  r build p $o; t $k/deleted_output 0 "Nothing to compile"; same $k/deleted_output_same p $o
  echo x >> p/build/$prof/app.exe
  r build p $o; t $k/changed_output 0 "Nothing to compile"
  rm p/build/cache/obj/*; rm p/build/$prof/app.exe
  r build p $o; t $k/deleted_objects 0; compiled $k/deleted_objects_count 0+5
  # damage: other bytes, cut short, no note, empty note
  echo 'pub process g() { }' >> p/src/other.ast
  for f in p/build/cache/obj/*.obj; do echo damage >> $f; done
  r build p $o -v; t $k/damaged_objects 0 "damaged cache entry"; compiled $k/damaged_objects_count 0+5; same $k/damaged_same p $o
  echo '//' >> p/src/other.ast; for f in p/build/cache/obj/*.obj; do : > $f; done
  r build p $o; t $k/empty_objects 0; compiled $k/empty_objects_count 0+5
  echo '//' >> p/src/other.ast; for f in p/build/cache/obj/*.ok; do : > $f; done
  r build p $o; t $k/empty_notes 0; compiled $k/empty_notes_count 0+5
  echo '//' >> p/src/other.ast; rm p/build/cache/obj/*.ok
  r build p $o; t $k/missing_notes 0; compiled $k/missing_notes_count 0+5; same $k/missing_notes_same p $o
  for f in p/build/cache/state/*.txt; do sed -i 's/made ./made x/' $f; done
  r build p $o; t $k/damaged_state 0 "Nothing to compile"
  for f in p/build/cache/state/*.txt; do : > $f; done
  r build p $o; t $k/empty_state 0 "Nothing to compile"
done

if unit; then
project p
r build p; r build p --release; t profile_change 0; compiled profile_change_compiles 0+5
r build p; t profile_back 0 "Up to date"
printf '[package]\nname = "app"\n[build.debug]\noptimize = true\n' > p/astra.toml
r build p; t option_change 0; compiled option_change_compiles 0+5
printf '[package]\nname = "app"\n[build]\nprofile = "release"\n' > p/astra.toml
r build p; t profile_from_toml 0 "app 0.1.0, release" "Up to date"
r build p --debug; t option_beats_toml 0 "app 0.1.0, debug"
printf '[package]\nname = "app"\n[build]\noutput = "renamed"\n' > p/astra.toml
r build p; t output_renamed 0 "Nothing to compile" "renamed.exe"
r build p --no-cache; t no_cache 0 "Cache not used" "Compiling 5 modules"; no no_cache_not_fresh "Up to date"
project q; r build q --no-cache; is no_cache_fills_nothing "$(ls q/build/cache/obj q/build/cache/state | grep -c '\.')" 0

# the body of a method concerns only its module; how it is called, those that import it
project p
printf 'pub struct Box {\n    Int n;\n    pub process add(self, Int k) {\n        for (Int i = 0; i < k; i++) { self.n += 1; }\n    }\n    process hidden(self) { }\n}\npub process add() { }\n' > p/src/leaf.ast
printf '#use "leaf.ast"\npub process text(Int n) -> Int {\n    leaf.Box b;\n    b.add(n);\n    return b.n;\n}\n' > p/src/mid.ast
r build p; t methods 0; r run p; t methods_run 0 "20"
sed -i 's/+= 1;/+= 2;/' p/src/leaf.ast
r build p; t method_body 0; compiled method_body_only_its_module 4+1; same method_body_same p; r run p; t method_body_run 0 "40"
sed -i 's/self, Int k/self, Int k, Int more/' p/src/leaf.ast
r build p; t method_parameter 1 "p\\src\\mid.ast:4" "wrong number of arguments"
sed -i 's/b.add(n)/b.add(n, 1)/' p/src/mid.ast
r build p; t method_parameter_fixed 0; compiled method_parameter_and_all_above 2+3; same method_parameter_same p
sed -i 's/pub process add(self/process add(self/' p/src/leaf.ast
r build p; t method_private 1 "p\\src\\mid.ast:4" "private declaration"

# the code of a generic is in the modules that use it: they change with its body
printf '// 1\npub struct Box[T] { T v; pub process get(self) -> T { return self.v; } }\npub process pick[T](T a, T b) -> T { return a; }\npub process plain() -> Int { return 1; }\n' > p/src/leaf.ast
printf '#use "leaf.ast"\npub process text(Int n) -> Int {\n    leaf.Box[Int] b;\n    b.v = leaf.pick[Int](n, 7);\n    return b.get();\n}\n' > p/src/mid.ast
r build p; t generic 0; r run p; t generic_run 0 "20"
sed -i 's/return a; }/return b; }/' p/src/leaf.ast
r build p; t generic_body 0; same generic_body_same p; r run p; t generic_body_run 0 "7"
sed -i 's/return self.v; }/return self.v + self.v; }/' p/src/leaf.ast
r build p; t generic_method_body 0; same generic_method_body_same p; r run p; t generic_method_body_run 0 "14"
sed -i 's/return self.v + self.v; }/return self.nothing; }/' p/src/leaf.ast
r build p; t generic_body_error 1 "p\\src\\leaf.ast:2" "this struct has no such field"
sed -i 's/return self.nothing; }/return self.v; }/' p/src/leaf.ast
sed -i 's/b.v = leaf.pick.*/b.v = n; leaf.Box[String] c; c.v = "x"; io.println(c.get());/' p/src/mid.ast
r build p; t generic_new_types 0; same generic_new_types_same p; r run p; t generic_new_types_run 0 "x" "20"
# the same project from another folder, and moved
project p; r build p
(cd p && "$A" build > "$W/out" 2>&1); rc=$?; t from_inside 0 "Up to date"
(cd p/src && "$A" build .. > "$W/out" 2>&1); rc=$?; t from_below 0 "Up to date"
r build p --release; rm -rf moved; mv p moved
r build moved --release; t moved_project 0; compiled moved_project_reuses 5+0

fi
# a compiler with other bytes: nothing it did not make itself is used
if unit; then
mkdir -p other/build/self; cp -r "$TOP/std" "$TOP/runtime" "$TOP/toolchain.conf" other/
cp "$A" other/build/astra.exe; cp "$SELF" other/build/self/astrac.exe; echo x >> other/build/self/astrac.exe
project p; r build p
other/build/astra.exe build p > out 2>&1 < /dev/null; rc=$?; t other_compiler 0; compiled other_compiler_compiles 0+5
# (a program that just ended may still be held for a moment)
for i in 1 2 3 4 5 6 7 8 9 10; do cp "$SELF" other/build/self/astrac.exe 2> /dev/null && break; sleep 0.5; done
if cmp -s "$SELF" other/build/self/astrac.exe; then ok same_compiler_copied; else bad same_compiler_copied "cannot copy"; fi
other/build/astra.exe build p > out 2>&1 < /dev/null; rc=$?; t same_compiler_elsewhere 0
compiled same_compiler_elsewhere_count 4+1    # io has another path, which a debugger is told
echo '// changed' >> other/std/io/mod.ast
other/build/astra.exe build p --release > out 2>&1 < /dev/null; sed -i '$d' other/std/io/mod.ast
other/build/astra.exe build p --release > out 2>&1 < /dev/null; rc=$?; t library_change 0; compiled library_change_count 4+1
echo x >> other/runtime/runtime.obj
other/build/astra.exe build p --release > out 2>&1 < /dev/null; rc=$?; compiled runtime_change_compiles 0+5
rm other/build/self/astrac.exe
other/build/astra.exe build p > out 2>&1 < /dev/null; rc=$?; t without_astrac 3 "bootstrap.sh"
other/build/astra.exe build one.ast > out 2>&1 < /dev/null; rc=$?; t without_astrac_old_form 0

fi
# folders and files outside the ANSI code page, which NASM cannot open
if unit; then
U="d$(printf '\305\237\360\237\230\200')"
G="$(printf '\304\237')"
project "$U"; mkdir "$U/src/$G"; sed 's/leaf.ast/..\/leaf.ast/' "$U/src/mid.ast" > "$U/src/$G/mid.ast"; rm "$U/src/mid.ast"
sed -i "s/mid.ast/$G\/mid.ast/" "$U/src/main.ast"
r build "$U"; t any_folder 0 "Built"; compiled any_folder_compiles 0+5
r build "$U"; t any_folder_again 0 "Up to date"
same any_folder_same "$U"
r build "$U" --release; t any_folder_release 0
same any_folder_release_same "$U" --release
(cd "$U/src" && "$A" run > "$W/out" 2>&1 < /dev/null); rc=$?; t any_folder_inside 0
mkdir -p "$U/c/build/self"; cp -r "$TOP/std" "$TOP/runtime" "$TOP/toolchain.conf" "$U/c/"
cp "$A" "$U/c/build/astra.exe"; cp "$SELF" "$U/c/build/self/astrac.exe"
"$U/c/build/astra.exe" run "$U" > "$W/out" 2>&1 < /dev/null; rc=$?; t any_folder_compiler 0
"$U/c/build/astra.exe" run one.ast > "$W/out" 2>&1 < /dev/null; rc=$?; t any_folder_compiler_file 0 "one"
r clean "$U"; t any_folder_clean 0; gone any_folder_cleaned "$U/build/debug/app.exe"
fi
# whether a function keeps the pointer it gets decides where the variable of its caller lives:
# a change to its body alone compiles the caller again
if unit; then
rm -rf kp; mkdir -p kp/src
printf '[package]\nname = "app"\n' > kp/astra.toml
printf '#use std.io\n#use "store.ast"\nprocess set(Int n) { store.put(&n); }\nprocess wipe(Int n) -> Int { Int[256] a; for (Int i = 0; i < 256; i++) { a[i] = i; } return a[n]; }\nprocess main() -> Int { set(41); wipe(3); io.println(store.get()); return 0; }\n' > kp/src/main.ast
printf 'global Int v;\npub process put(Ptr[Int] p) {\n    v = *p;\n}\npub process get() -> Int {\n    return v;\n}\n' > kp/src/store.ast
for o in "" --release; do
  k=keeps${o#--}
  sed -i 's/^global .*/global Int v;/; s/v = .*/v = *p;/; s/return .*/return v;/' kp/src/store.ast
  r run kp $o --no-cache; t $k/copies 0 41; r build kp $o; t $k/built 0
  sed -i 's/^global .*/global Ptr[Int] v;/; s/v = .*/v = p;/; s/return .*/return *v;/' kp/src/store.ast
  r build kp $o; t $k/changed 0; compiled $k/caller_too 1+2; same $k/same kp $o
  r run kp $o; t $k/runs 0 41
done
fi
# warnings come back each time, also when nothing changed
if unit; then
project p; printf 'process main() {\n    Int unused = 1;\n    io.println("w");\n}\n' > p/src/main.ast
r build p; t warning 0 "unused variable" "with 1 warning"
r build p; t warning_again 0 "unused variable" "Nothing to compile"

# --------------------------------------------------------- module errors ---
project p; printf '#use "main.ast"\npub process twice(Int n) -> Int { return n; }\n' > p/src/leaf.ast
r build p; t circular_import 1 "p\\src\\leaf.ast:1"
project p; sed -i 's/leaf.ast/lost.ast/' p/src/mid.ast
r build p; t missing_module 1 "p\\src\\mid.ast:1"
project p; r build p; rm p/src/leaf.ast; r build p; t deleted_module 1 "p\\src\\mid.ast:1"

fi
# -------------------------------------------------------------------- run ---
if unit; then
project p
cat > p/src/main.ast <<'EOF'
process __argc() -> Int;
process __argv(Int i) -> String;
process main() -> Int {
    for (Int i = 1; i < __argc(); i++) { io.println(__argv(i)); }
    io.eprintln("to stderr");
    return __argc() + 40;
}
EOF
r run p; t run_exit_code 41 "to stderr"
"$A" run p -- one "two words" --release -v '' last > out 2> err < /dev/null; rc=$?
is run_exit_code_args $rc 47
is run_args "$(tr -d '\r' < out | tr '\n' '|')" "one|two words|--release|-v||last|"
is run_stderr "$(tr -d '\r' < err)" "to stderr"
"$A" run p --release -v -- x > out 2> err < /dev/null
is run_stdout_is_the_programs "$(tr -d '\r' < out)" "x"
sed -i 's/40/zz/' p/src/main.ast; r run p; t run_with_error 1 "undefined variable"; no run_not_the_old_program "to stderr"
printf 'process main() -> Int { Int[3] a; Int i = 3; a[i] = 1; return a[0]; }\n' > p/src/main.ast
r run p; e1=$rc; r run p --release; is run_panic_same_code $e1 $rc

fi
# ------------------------------------------------------------------- test ---
if unit; then
rm -rf n; r new n; t new 0 "created n"
r build n; t new_builds 0
r run n; t new_runs 0 "Hello, Astra!"
r test n; t new_tests 0 "passed: 1   failed: 0"
r new n; t new_twice 2 "exists already"
r new 1n; t new_bad_name 2 "a name has letters"
r new nul; t new_device 2 "a name has letters"
r new; t new_without_name 2 "needs a name"
mkdir n/tests/lib n/tests/sub
printf 'pub process helper() -> Int { return 3; }\n' > n/tests/lib/helper.ast
printf '#use "lib/helper.ast"\nprocess main() -> Int { io.eprintln("e"); return helper.helper(); }\n' > n/tests/code.ast
printf '3\n' > n/tests/code.exit; printf 'e\n' > n/tests/code.expected_stderr
printf 'process main() { Int x = "a"; }\n' > n/tests/sub/wrong.ast; printf 'E0101\n' > n/tests/sub/wrong.expected_err
printf 'process main() { Int x = 1; }\n' > n/tests/warn.ast; printf 'unused variable\n' > n/tests/warn.expected_warn
r test n; t test_kinds 0 "passed: 4   failed: 0"
r test n --release; t test_release 0 "passed: 4   failed: 0"
(cd n && "$A" test > "$W/out" 2>&1); rc=$?; t test_from_inside 0 "passed: 4   failed: 0"
printf 'process main() { }\n' > n/tests/nothing.ast; r test n; t test_without_marker 1 "FAIL nothing" "failed: 1"
printf 'x\n' > n/tests/nothing.expected; r test n; t test_wrong_output 1 "different output"
rm n/tests/nothing.expected; printf '5\n' > n/tests/nothing.exit; r test n; t test_wrong_exit 1 "exit code 0, expected 5"
rm n/tests/nothing.exit; printf 'E0101\n' > n/tests/nothing.expected_err; r test n; t test_should_not_compile 1 "should not compile"
printf 'E0102\n' > n/tests/sub/wrong.expected_err; r test n; t test_other_error 1 "FAIL sub/wrong"
rm -r n/tests; r test n; t test_none 0 "no tests"
is test_leaves_nothing "$(ls n/build)" "cache
debug"

fi
# ------------------------------------------------------------------ clean ---
if unit; then
project p; r build p; r build p --release
mkdir -p p/build/debug/mine; echo keep > p/build/mine.txt; echo keep > p/build/debug/mine/a.exe
echo keep > p/build/cache/obj/mine.obj; echo keep > p/build/debug/notes.exe
r clean p --cache; t clean_cache 0; exists clean_cache_keeps_program p/build/debug/app.exe
is clean_cache_empties "$(ls p/build/cache/obj)" mine.obj
r clean p --release; t clean_release 0 "cleaned 1 file"; gone clean_release_gone p/build/release; exists clean_release_keeps_debug p/build/debug/app.exe
r clean p; t clean_all 0; gone clean_all_program p/build/debug/app.exe; gone clean_all_pdb p/build/debug/app.pdb
is clean_keeps_user_files "$(cat p/build/mine.txt p/build/debug/mine/a.exe p/build/cache/obj/mine.obj p/build/debug/notes.exe | wc -l)" 4
is clean_keeps_sources "$(ls p/src | wc -l)" 4
project p; r build p; r clean p; gone clean_removes_empty_build p/build
r clean p; t clean_again 0 "nothing to clean"
r clean empty; t clean_no_project 2 "no astra.toml"
project p; r build p -o "$W/mine.exe"; r clean p; exists clean_keeps_output_elsewhere mine.exe

fi
# --------------------------------------------- debug and release behave alike ---
# programs of several files and of the library, built both ways
cd "$TOP" || exit 1
for f in tests/modules/run/*.ast tests/std/*.ast tests/std/runtime/*.ast tests/runtime/*.ast; do
  unit || continue
  n=$(basename "$f" .ast); want=0; [ -f "${f%.ast}.exit" ] && want=$(tr -d '\r\n ' < "${f%.ast}.exit")
  for o in --debug --release; do
    x="$W/$n$o.exe"
    "$A" build --file "$f" --output "$x" $o > "$W/out" 2>&1 < /dev/null || { bad "both/$n$o" "does not build"; continue; }
    "$x" > "$W/o$o" 2> "$W/e$o" < /dev/null; echo $? > "$W/c$o"
    is "both/$n$o" "$(cat "$W/c$o")" $((want & 255))
    if [ -f "${f%.ast}.expected" ]; then
      if [ "$(tr -d '\r' < "$W/o$o")" = "$(tr -d '\r' < "${f%.ast}.expected")" ]; then ok "both/$n$o/output"; else bad "both/$n$o/output" "different output"; fi
    fi
  done
  if cmp -s "$W/o--debug" "$W/o--release" && cmp -s "$W/e--debug" "$W/e--release" && cmp -s "$W/c--debug" "$W/c--release"
  then ok "both/$n/same"; else bad "both/$n/same" "debug and release differ"; fi
  rm -f "$W/$n"--*
done
cd "$W" || exit 1

# ----------------------------------------------------------------- safety ---
# a build folder that is a junction to somewhere else
if unit; then
project p; mkdir -p outside; echo keep > outside/file
if cmd //c "mklink /J p\\build outside" > /dev/null 2>&1; then
  r build p; t junction_build 3 "leads out of the project"
  r clean p; t junction_clean 3 "leads out of the project"
  is junction_untouched "$(ls outside)" file
  cmd //c "rmdir p\\build"
fi
fi
# a build that was killed: half a file under tmp, nothing in the cache
if unit; then
project p; mkdir -p p/build/cache/tmp; echo half > p/build/cache/tmp/0123456789abcdef0123456789abcdef.obj
r build p; t interrupted 0; is interrupted_tmp_empty "$(ls p/build/cache/tmp)" ""
project p; r build p; cp p/build/debug/app.exe last.exe
echo '//' >> p/src/leaf.ast
for d in 0.02 0.05 0.08 0.12; do
  "$SELF" build p > /dev/null 2>&1 & k=$!; sleep $d; kill -9 $k 2>/dev/null; wait $k 2>/dev/null
  is "killed_after_$d" "$(p/build/debug/app.exe | tr -d '\r' | tr '\n' ' ')" "181 8 "
done
r build p; t after_kill 0; same after_kill_same p
fi
# a running program cannot be replaced, and survives
if unit; then
project p; printf 'process __sleep(Int ms);\nprocess main() { __sleep(9000); }\n' > p/src/main.ast; r build p
p/build/debug/app.exe & k=$!; sleep 0.3; printf 'process main() { io.println("new"); }\n' > p/src/main.ast
r build p; t running_program 3 "is it running"; exists running_program_kept p/build/debug/app.exe
wait $k; r build p; t running_program_later 0; is running_program_new "$(p/build/debug/app.exe | tr -d '\r')" new
fi
# at the same time: one waits for the other
if unit; then
project p; rm -f c.*
for i in 1 2 3 4 5 6; do ("$A" build p $([ $((i % 2)) = 0 ] && echo --release) > c.$i 2>&1; echo $? > c.$i.rc) & done; wait
is concurrent_builds "$(cat c.*.rc | tr '\n' ' ')" "0 0 0 0 0 0 "
is concurrent_result "$(p/build/debug/app.exe | tr -d '\r' | tr '\n' ' ')$(p/build/release/app.exe | tr -d '\r' | tr '\n' ' ')" "181 8 181 8 "
same concurrent_same p --release
fi
# spaces, and a long list of modules
if unit; then
mkdir "with space"; project "with space/my app"; r build "with space/my app"; t path_with_spaces 0
is path_with_spaces_runs "$("with space/my app/build/debug/app.exe" | wc -l)" 2
rm -rf big; mkdir -p big/src; printf '[package]\nname = "app"\n' > big/astra.toml
{ for i in $(seq 1 200); do echo "#use \"m$i.ast\""; done; echo 'process main() -> Int {'; echo '    Int s = 0;'; for i in $(seq 1 200); do echo "    s += m$i.f();"; done; echo '    io.println(s);'; echo '    return 0;'; echo '}'; } > big/src/main.ast
for i in $(seq 1 200); do echo "pub process f() -> Int { return $i; }" > big/src/m$i.ast; done
r build big; t many_modules 0 "Resolved 201 modules"; is many_modules_run "$(big/build/debug/app.exe | tr -d '\r')" 20100
echo '//' >> big/src/m7.ast; r build big; compiled many_modules_one_changed 200+1
fi
# sources, projects and programs at paths of more than 400 characters
if unit; then
r build "$TOP/tests/build/long_paths.ast"; t long_paths_built 0
"$W/build/long_paths.exe" "$(cygpath -w "$TOP/build/astra.exe")" "$(cygpath -w "$SELF")" 2>&1 < /dev/null | tr -d '\r' > "$W/out"
is long_paths "$(diff "$W/out" <(tr -d '\r' < "$TOP/tests/build/long_paths.expected") | head -5)" ""
fi

echo
echo "passed: $pass   failed: $fail"
[ $fail = 0 ]
