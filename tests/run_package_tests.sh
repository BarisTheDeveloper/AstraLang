#!/usr/bin/env bash
# Tests of the package manager (docs/PACKAGES.md).
#   bash tests/run_package_tests.sh [astra.exe] [--verbose]
# Nothing here needs a network: Git is told, through its own environment, that
# https://github.com/ is a folder of local repositories. The product has no switch
# for that. Everything happens in build/pk_tmp/. Needs build/self/astrac.exe.
cd "$(dirname "$0")/.." || exit 1
TOP=$PWD
A=$TOP/build/astra.exe
verbose=0
for a in "$@"; do case $a in --verbose) verbose=1 ;; *) A=$(realpath "$a") ;; esac; done
SELF=$TOP/build/self/astrac.exe
[ -x "$A" ] && [ -x "$SELF" ] || { echo "FAIL packages: astra.exe or build/self/astrac.exe is missing"; echo "passed: 0   failed: 1"; exit 1; }
W=$TOP/build/pk_tmp
rm -rf "$W"; mkdir -p "$W/hub" "$W/make"; cd "$W" || exit 1
pass=0; fail=0
export ASTRA_HOME; ASTRA_HOME=$(cygpath -w "$W/home")
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
HUB=file:///$(cygpath -m "$W/hub")/
online() { export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$HUB.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"; }
offline() { export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file:///Z:/no/such/hub/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"; }
online

ok() { pass=$((pass + 1)); [ $verbose = 1 ] && echo "ok   packages/$1"; return 0; }
bad() { fail=$((fail + 1)); echo "FAIL packages/$1"; [ -n "${2:-}" ] && echo "     $2"; sed 's/^/     | /' "$W/out" | head -20; return 0; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want '$3', got '$2'"; fi; }
r() { "$A" "$@" > "$W/out" 2>&1 < /dev/null; rc=$?; }
t() {
  local n=$1 e=$2 s; shift 2
  [ $rc = "$e" ] || { bad "$n" "exit $rc, want $e"; return; }
  for s in "$@"; do grep -qF -- "$s" "$W/out" || { bad "$n" "missing: $s"; return; }; done
  ok "$n"
}
no() { if grep -qF -- "$2" "$W/out"; then bad "$1" "unwanted: $2"; else ok "$1"; fi; }
exists() { if [ -e "$2" ]; then ok "$1"; else bad "$1" "missing file $2"; fi; }
gone() { if [ -e "$2" ]; then bad "$1" "file is there: $2"; else ok "$1"; fi; }
runs() { is "$1" "$(build/debug/app.exe 2>&1 | tr -d '\r' | tr '\n' ' ')" "$2"; }

g() { git -c user.name=test -c user.email=test@invalid -c init.defaultBranch=main -c core.autocrlf=false -c advice.detachedHead=false "$@"; }
# commit OWNER/REPO [TAG] -- what is in make/OWNER/REPO becomes a commit on GitHub
commit() {
  local d=$W/make/$1
  [ -d "$d/.git" ] || { g -C "$d" init -q; mkdir -p "$W/hub/${1%/*}"; g init -q --bare "$W/hub/$1.git"; }
  g -C "$d" add -A; g -C "$d" commit -qm x --allow-empty
  [ -n "${2:-}" ] && g -C "$d" tag "$2"
  g -C "$d" push -q --tags "$W/hub/$1.git" HEAD:refs/heads/main
}
head_of() { git -C "$W/make/$1" rev-parse HEAD; }
# lib OWNER/REPO NAME VERSION VALUE [DEPENDENCY LINES] -- a package with value()
lib() {
  local d=$W/make/$1; mkdir -p "$d/src"
  printf '[package]\nname = "%s"\nversion = "%s"\n' "$2" "$3" > "$d/astra.toml"
  [ -n "${5:-}" ] && printf '[dependencies]\n%b\n' "$5" >> "$d/astra.toml"
  printf 'pub process value() -> Int { return %s; }\n' "$4" > "$d/src/lib.ast"
}
app() { # app NAME [DEPENDENCY LINES]: a project, then the current folder
  cd "$W" || exit 1; rm -rf "$1"; mkdir -p "$1/src"; cd "$1" || exit 1
  printf '[package]\nname = "app"\n' > astra.toml
  [ -n "${2:-}" ] && printf '\n[dependencies]\n%b\n' "$2" >> astra.toml
  printf '#use json\nprocess main() { io.println(json.value()); }\n' > src/main.ast
}
sums() { find "$@" -type f | LC_ALL=C sort | xargs -d '\n' sha256sum; }

# -------------------------------------------------------- the repositories ---
lib acme/json json 1.0.0 100; commit acme/json v1.0.0; J100=$(head_of acme/json)
lib acme/json json 1.2.0 120; printf 'pub process twice(Int n) -> Int { return 2 * n; }\n' > make/acme/json/src/parser.ast
commit acme/json v1.2.0; J120=$(head_of acme/json)
lib acme/json json 1.10.0 1100; commit acme/json v1.10.0; J1100=$(head_of acme/json)
lib acme/json json 2.0.0-beta.1 199; commit acme/json v2.0.0-beta.1
lib acme/json json 2.0.0 200; commit acme/json; J200=$(head_of acme/json); g -C make/acme/json tag -a -m annotated v2.0.0; commit acme/json nightly
lib acme/json json 2.0.1 201; commit acme/json; JMAIN=$(head_of acme/json)
lib acme/Text-Tools text-tools 0.3.0 30 'json = { git = "acme/json", version = "1.0.0" }'
printf '#use json\npub process value() -> Int { return json.value() + 30; }\n' > make/acme/Text-Tools/src/lib.ast; commit acme/Text-Tools 0.3.0
lib acme/web web 1.0.0 0 'text-tools = { git = "acme/text-tools", version = "0.3.0" }\njson = { git = "acme/json", version = "1.2.0" }'
printf '#use text_tools\n#use json\npub process value() -> Int { return text_tools.value() * 10000 + json.value(); }\n' > make/acme/web/src/lib.ast; commit acme/web v1.0.0
lib acme/untagged untagged 0.1.0 7; commit acme/untagged release-one
lib acme/early early 0.1.0 7; commit acme/early v1.0.0-rc.1
mkdir -p make/acme/plain; echo hello > make/acme/plain/readme; commit acme/plain v1.0.0
lib acme/both both 1.0.0 1; commit acme/both same; g -C make/acme/both push -q "$W/hub/acme/both.git" HEAD:refs/heads/same

# ------------------------------------------------------------ command line ---
r add --help; t cli_help 0 "astra add OWNER/REPO" "--global" "astra tree"
r add acme/json; t cli_no_project 2 "no astra.toml"
app c
r add; t cli_add_nothing 2 "needs OWNER/REPOSITORY"
for u in json /json acme/ acme//json acme/json/x https://gitlab.com/acme/json http://github.com/acme/json git@github.com:acme/json.git \
         -acme/json acme_x/json 'acme/js on' 'acme/..' acme/json@ ssh://git@github.com/acme/json; do
  r add "$u"; is "cli_bad_source/$u" $rc 2
done
r add https://user:s3cret@github.com/acme/json; t cli_password_in_url 2 "a source is"; no cli_password_not_shown s3cret
r add acme/json@--upload-pack=x; t cli_option_as_ref 2 "no tag, branch or commit"
r add acme/json@a..b; t cli_bad_ref 2 "no tag, branch or commit"
r add acme/json --fast; t cli_unknown_option 2 "no option --fast"
r add acme/json extra; t cli_extra 2 "unexpected argument"
r remove json; t cli_remove_unknown 2 "no such dependency"
r update json; t cli_update_unknown 2 "no such package"
r tree --global; t cli_tree_global 2 "no option --global"
r list; t cli_list_empty 0 "no packages"
r install; t cli_install_nothing 0 "up to date: 0 packages"
is cli_errors_change_nothing "$(cat astra.toml | wc -l)$(ls)" "2astra.toml
build
src"

# ------------------------------------------------------------ add and build ---
app a
r add acme/json; t add_newest 0 "+ json 2.0.0" "acme/json v2.0.0 ${J200:0:12}" "#use json"
is add_newest_line "$(tail -1 astra.toml)" 'json = { git = "https://github.com/acme/json.git", version = "2.0.0" }'
exists add_files packages/json/src/lib.ast
is add_ignored_by_git "$(cat packages/.gitignore)" '*'
gone add_no_git packages/json/.git
r build; t add_builds 0 "Built"; runs add_runs "200 "
r build; t build_again 0 "Up to date"
r check; t check 0 "ok: "
r list; t list 0 "json 2.0.0  (acme/json v2.0.0 ${J200:0:12})"
r add acme/json; t add_again 0 "nothing to change"
r add acme/json@v1.2.0; t add_tag 0 "json 2.0.0 -> 1.2.0"
is add_tag_line "$(grep -c '^json' astra.toml) $(tail -1 astra.toml)" '1 json = { git = "https://github.com/acme/json.git", tag = "v1.2.0" }'
r build; t add_tag_builds 0 "Built"; runs add_tag_runs "120 "
r add https://github.com/acme/json.git@$J100; t add_commit 0 "${J100:0:12}"
is add_commit_line "$(tail -1 astra.toml)" "json = { git = \"https://github.com/acme/json.git\", rev = \"$J100\" }"
r build; runs add_commit_runs "100 "
r add https://github.com/acme/json@main; t add_branch 0 "acme/json main ${JMAIN:0:12}"
grep -q "commit = \"$JMAIN\"" astra.lock && ok add_branch_locked || bad add_branch_locked
r build; runs add_branch_runs "201 "
r add acme/json@nightly; t add_other_tag 0 "nightly"
before=$(sums astra.toml astra.lock packages)
r add acme/json@v9.9.9; t add_missing_tag 1 "acme/json has no tag or branch v9.9.9"
r add acme/json@${J100:0:10}; t add_short_commit 1 "all of its 40 digits"
r add acme/json@0123456789012345678901234567890123456789; is add_missing_commit $rc 3
r add acme/nothing; t add_missing_repository 3 "no such repository, or it is private"
r add acme/untagged; t add_no_version_tags 1 "no version tags like v1.2.0" "acme/untagged@..."
r add acme/early; t add_only_prerelease 1 "only prereleases"
r add acme/plain; t add_no_package 1 "no astra.toml"
r add acme/both@same; t add_tag_and_branch 1 "a tag and a branch"
is add_errors_change_nothing "$(sums astra.toml astra.lock packages)" "$before"
r add acme/untagged@release-one; t add_tag_that_is_no_version 0 "+ untagged 0.1.0"
r add acme/early@v1.0.0-rc.1; t add_prerelease_by_name 0 "+ early"
r remove untagged; t remove 0 "- untagged"; gone remove_files packages/untagged; no remove_only_that "- early"
r remove early; r remove json; t remove_last 0 "removed json"; gone remove_last_lock astra.lock; gone remove_last_folder packages
is remove_leaves_toml "$(cat astra.toml | tr '\n' '|')" '[package]|name = "app"||[dependencies]|'
r build; t removed_import 1 "src\\main.ast:1:6" "no package 'json'"

app alias; r add acme/json@v1.2.0 --as js; t alias 0 "#use js"
printf '#use js\n#use js.parser\nprocess main() { io.println(parser.twice(js.value())); }\n' > src/main.ast
r build; t alias_builds 0; runs alias_and_second_module "240 "
r add acme/text-tools --as 'a b'; t alias_bad 2 "not a name"
app keep; printf '# top\r\n[package]\r\nname = "app"   # mine\r\n\r\n[dependencies]\r\n# all of them\r\n\r\n[build]\r\nprofile = "debug"\r\n' > astra.toml
r add acme/json@v1.0.0; t keep_text 0
is keep_text_result "$(tr '\r\n' '~|' < astra.toml)" '# top~|[package]~|name = "app"   # mine~|~|[dependencies]~|json = { git = "https://github.com/acme/json.git", tag = "v1.0.0" }~|# all of them~|~|[build]~|profile = "debug"~|'
r remove json; is keep_text_removed "$(tr '\r\n' '~|' < astra.toml)" '# top~|[package]~|name = "app"   # mine~|~|[dependencies]~|# all of them~|~|[build]~|profile = "debug"~|'

# ---------------------------------------------------------------- manifest ---
m() { app m "$2"; r install; t "manifest/$1" "$3" "${@:4}"; }
m forms 'json = { git = "https://github.com/acme/json", tag = "v1.0.0" }' 0 "+ json 1.0.0"
m dotted 'json.git = "acme/json"\njson.tag = "v1.0.0"' 0 "+ json 1.0.0"
m table '\n[dependencies.json]\ngit = "acme/json"\ntag = "v1.0.0"' 0 "+ json 1.0.0"
r remove json; t manifest/table_by_hand 3 "by hand"
m two_sources 'json = { git = "acme/json", path = "../x" }' 1 "one source"
m two_refs 'json = { git = "acme/json", tag = "v1.0.0", branch = "main" }' 1 "only one of"
m no_ref 'json = { git = "acme/json" }' 1 "say which one"
m no_source 'json = { version = "1.0.0" }' 1 "no source"
m only_version 'json = "1.0.0"' 1 "a dependency is {"
m ref_of_path 'json = { path = "../x", tag = "v1" }' 1 "belong to git"
m other_host 'json = { git = "https://example.com/a/b", tag = "v1" }' 1 "a source is"
m bad_rev 'json = { git = "acme/json", rev = "abc" }' 1 "40 hex digits"
m bad_version 'json = { git = "acme/json", version = "1.x" }' 1 "a version is like"
m unknown_field 'json = { git = "acme/json", tag = "v1.0.0", script = "x" }' 1 "no setting 'script'"
m twice 'json = { git = "acme/json", tag = "v1.0.0" }\njson = { git = "acme/json", tag = "v1.0.0" }' 1 "set twice"
m twice_in_two_forms 'json = { git = "acme/json", tag = "v1.0.0" }\n[dependencies.json]\npackage = "json"' 1 "twice"
m same_for_use 'a-b = { git = "acme/json", tag = "v1.0.0" }\na_b = { path = "../x" }' 1 "cannot tell"
m reserved 'std = { git = "acme/json", tag = "v1.0.0" }' 1 "name of the language"
m wrong_name 'jason = { git = "acme/json", tag = "v1.0.0" }' 1 "is called 'json'"
m not_closed 'json = { git = "acme/json"' 1 "expected ','"
m array 'json = ["a"]' 1 "array"

# --------------------------------------------------------------- resolution ---
app tr 'web = { git = "acme/web", version = "1.0.0" }'
printf '#use web\nprocess main() { io.println(web.value()); }\n' > src/main.ast
r build; t build_does_not_install 1 "not installed" "astra install"; gone build_does_not_install_2 packages
r install; t transitive 0 "+ json 1.10.0" "+ text-tools 0.3.0" "+ web 1.0.0" "installed: 3 packages"
r build; t transitive_builds 0; runs transitive_runs "11301100 "
r tree; t tree 0 "    web 1.0.0" "        json 1.10.0" "        text-tools 0.3.0" "            json 1.10.0"
printf '#use json\nprocess main() { io.println(json.value()); }\n' > src/main.ast
r build; t transitive_is_not_direct 1 "no package 'json'"
r add acme/json@v1.0.0; t conflict 1 "no single version suits" "this project wants tag v1.0.0" "web wants version 1.2.0" "text-tools wants version 1.0.0"
r add acme/json@v2.0.0; t conflict_major 1 "no single version suits"
r add acme/json@v1.2.0; t shared_choice 0 "json 1.10.0 -> 1.2.0"
r build; runs shared_choice_runs "120 "
lib other/json json 1.0.0 5; commit other/json v1.0.0
r add other/json --as second; t same_name_twice 1 "two different packages are called json" "acme/json" "other/json"
lib loop/a loop-a 1.0.0 1 'loop-b = { git = "loop/b", branch = "main" }'; commit loop/a v1.0.0
lib loop/b loop-b 1.0.0 1 'loop-a = { git = "loop/a", tag = "v1.0.0" }'; commit loop/b v1.0.0
app lo; r add loop/a; t cycle 1 "depend on each other: loop-a -> loop-b -> loop-a"
lib acme/local local 1.0.0 1 'x = { path = "../x" }'; commit acme/local v1.0.0
app pl; r add acme/local; t path_in_a_package 1 "cannot depend on a path"
lib acme/wrongtag wrongtag 1.0.0 1; commit acme/wrongtag v1.5.0
app wt; r add acme/wrongtag; t tag_and_manifest_differ 0 "tag v1.5.0 has the version 1.0.0"
printf '#use "../../../make/acme/json/src/lib.ast"\npub process value() -> Int { return 1; }\n' > "$W/make/acme/json/src/lib.ast"; commit acme/json leaves
app lv; r add acme/json@leaves; r build; t package_leaves_its_folder 1
sed -i 's|^#use.*|#use "../../../src/own.ast"|' "$W/make/acme/json/src/lib.ast"; echo 'pub process f() { }' > src/own.ast; commit acme/json leaves2
r add acme/json@leaves2; r build; t package_reads_the_project 1 "only import its own files" "packages\\json\\src\\lib.ast:1"

# ------------------------------------------------------------------ the lock ---
app l1 'web = { git = "acme/web", version = "1.0.0" }'; r install
printf '#use web\nprocess main() { io.println(web.value()); }\n' > src/main.ast
app l2 'web = { git = "acme/web", version = "1.0.0" }'; r install
is lock_same_result "$(cat astra.lock)" "$(cat ../l1/astra.lock)"
is lock_sorted "$(grep '^name' astra.lock | tr -d '\n')" 'name = "json"name = "text-tools"name = "web"'
for w in 'format = 1' 'repository = "acme/json"' 'tag = "v1.10.0"' "commit = \"$J1100\"" 'checksum = "' 'dependencies = "json, text-tools"'; do
  grep -qF "$w" astra.lock && ok "lock_has/$w" || bad "lock_has/$w"; done
lib acme/json json 1.11.0 1110; commit acme/json v1.11.0
r install; t install_keeps_versions 0 "up to date: 3 packages"
rm -rf packages; r install; t install_from_lock 0 "installed: 3 packages"; no install_from_lock_same "1.11.0"
r build; is build_keeps_lock "$(cat astra.lock)" "$(cat ../l1/astra.lock)"
r update text-tools; t update_other 0 "up to date"
r update json; t update_one 0 "json 1.10.0 -> 1.11.0"
cd ../l1; r update; t update_all 0 "json 1.10.0 -> 1.11.0"; is update_same_result "$(cat astra.lock)" "$(cat ../l2/astra.lock)"
sed 's/$/\r/' astra.lock > x; mv x astra.lock; r list; t lock_crlf 0 "json 1.11.0"
cp astra.lock good; sed -i 's/1\.11\.0/1.12.0/' astra.lock; r install; t lock_edited 1 "damaged or edited by hand" "astra.lock"
r build; is lock_edited_build $rc 1
head -c 200 good > astra.lock; r build; t lock_cut 1 "damaged"
: > astra.lock; r build; t lock_empty 1 "damaged"
sed 's/^format = 1/format = 2/' good > astra.lock; r build; t lock_newer 3 "newer Astra"
# a lock with a right hash and a wrong name, as an attacker would write it
fake() { sed "$1" good | tr -d '\r' > f1; { echo "format = 1"; echo "integrity = \"$(sed '1,/^integrity/d' f1 | sha256sum | cut -c1-64)\""; sed '1,/^integrity/d' f1; } > astra.lock; }
fake 's/x/x/'; r list; t lock_fake_works 0 "json 1.11.0"
fake 's/^name = "json"/name = "..\\\\..\\\\evil"/'; r install; t lock_name_is_a_path 1 "damaged"
fake 's/^commit = ".*"/commit = "--upload-pack=calc"/'; r install; t lock_commit_is_an_option 1 "damaged"
fake 's/^checksum = "./checksum = "z/'; r install; t lock_bad_checksum 1 "damaged"
fake '/^checksum/s/"[0-9a-f]\{4\}/"0000/'; rm -rf packages; r install; t checksum_mismatch 1 "not those in astra.lock" "locked: 0000"
gone checksum_mismatch_installs_nothing packages/json
cp good astra.lock; r install; t lock_restored 0
sed -i 's/version = "1.0.0"/tag = "v1.0.0"/' astra.toml; r build; t lock_still_fits 0
printf 'untagged = { git = "acme/untagged", branch = "main" }\n' >> astra.toml; r build; t manifest_changed 1 "astra.lock does not match" "this project needs untagged"
r install; t manifest_changed_install 0 "+ untagged"; no manifest_changed_only_new "json"
sed -i '/untagged/d' astra.toml; r build; t manifest_shrunk 1 "nothing needs"
# a branch moves only with update; a tag does not move at all
app br 'untagged = { git = "acme/untagged", branch = "main" }\njson = { git = "acme/json", tag = "nightly" }'; r install
lib acme/untagged untagged 0.2.0 8; commit acme/untagged; g -C "$W/make/acme/json" tag -f nightly > /dev/null 2>&1; g -C "$W/make/acme/json" push -q -f --tags "$W/hub/acme/json.git"
r install; t branch_stays 0 "up to date"
r update; t branch_moves 0 "untagged 0.1.0 -> 0.2.0" "moved its tag nightly"; no moved_tag_stays "~ json"

# ------------------------------------------------------- installed packages ---
app in; r add acme/json@v1.2.0; r build; cp build/debug/app.exe first.exe
echo '// mine' >> packages/json/src/lib.ast; r build; t changed_file 1 "the files differ" "astra install"
r install; t changed_file_restored 0 "replacing files that were changed"; r build; t restored_builds 0 "Up to date"
echo x > packages/json/src/more.ast; r build; t added_file 1 "the files differ"; r install
rm packages/json/astra.toml; r build; t removed_file 1; r install; r build; t removed_file_restored 0
rm -rf packages; r build; t deleted_package 1 "not installed: json"; r install; r build; t deleted_package_restored 0
if cmd //c "mklink /J packages\\json\\link ..\\hub" > /dev/null 2>&1; then
  r build; t link_in_a_package 1; r install; t link_removed 0; exists link_target_untouched ../hub/acme/json.git/HEAD
fi
r add acme/json@v1.0.0; r build -v; t version_change_compiles 0 "compiled: packages" ; runs version_change_runs "100 "
r add acme/json@v1.2.0; r build -v; t version_back 0 "cached:"; runs version_back_runs "120 "
r build --no-cache --output fresh.exe --release; r build --release; cmp -s fresh.exe build/release/app.exe && ok same_as_fresh || bad same_as_fresh
# the objects of a package do not depend on how it is reached
printf 'process main() { io.println(1); }\n' > src/main.ast; r build; t unused_package 0 "Resolved 1 module"

# ------------------------------------------------------------- offline, cache ---
offline
app of; r add acme/json; t offline_add 3; r add acme/json --offline; t offline_flag 3 "--offline"
cp ../l1/astra.toml ../l1/good .; mv good astra.lock; sed -i '/untagged/d; s/tag = /tag = /' astra.toml
r install --offline; t offline_install_from_cache 0 "installed: 3 packages"
r install; t offline_install_again 0 "up to date"
printf '#use web\nprocess main() { io.println(web.value()); }\n' > src/main.ast
r build; t offline_build 0; runs offline_runs "11401110 "
r remove web; t offline_remove 0
C=$W/home/cache/archives
cp ../l1/astra.toml .; sed -i '/untagged/d' astra.toml; tr -d '\r' < ../l1/good > astra.lock
for f in "$C"/*.tar; do LC_ALL=C sed -i 's/pub process/pub procesx/' "$f"; done
r install --offline; t damaged_cache_offline 3 "--offline"
online; r install -v; t damaged_cache 0 "damaged in the cache" "Downloading" "installed: 3 packages"
for f in "$C"/*.tar; do head -c 700 "$f" > x; mv x "$f"; done; rm -rf packages; r install; t cut_cache 0 "Downloading"
for f in "$C"/*.tar; do : > "$f"; done; rm -rf packages; r install; t empty_cache_files 0 "Downloading"
rm -rf packages; r install; no cache_used "Downloading"
app o2; r add acme/json@v1.2.0; r add acme/json@v1.0.0; r add acme/json@v1.2.0; no no_second_download "Downloading"
mkdir -p "$W/home/cache/tmp/repo.git/objects"; echo half > "$W/home/cache/tmp/package.tar"; mkdir -p packages/json.new; echo half > packages/json.new/x
r add acme/json@v2.0.0; t after_interruption 0; is after_interruption_clean "$(ls "$W/home/cache")|$(ls packages)" "archives
index|json"
for d in 0.05 0.15 0.3 0.5; do
  r clean --package-cache; rm -rf packages; "$SELF" install > /dev/null 2>&1 & k=$!; sleep $d; kill -9 $k 2> /dev/null; wait $k 2> /dev/null
  r install; t "killed_after_$d" 0; r check; is "killed_after_${d}_whole" $rc 0
done
r clean --package-cache; t clean_cache 0 "deleted"; r check; t clean_cache_keeps_installed 0
app co 'web = { git = "acme/web", version = "1.0.0" }'
for i in 1 2 3 4; do ("$A" install > c.$i 2>&1; echo $? > c.$i.rc) & done; wait
is concurrent_install "$(cat c.*.rc | tr '\n' ' ')" "0 0 0 0 "

# ------------------------------------------------------------- path packages ---
cd "$W"; mkdir -p libs; lib ../libs/util util 1.0.0 3 'deep = { path = "../deep" }'; lib ../libs/deep deep 1.0.0 4
printf '#use deep\npub process value() -> Int { return deep.value() * 10 + 3; }\n' > libs/util/src/lib.ast
offline
app pa; r add --path ../libs/util; t path_add 0 "+ util 1.0.0  (path ../libs/util)" "+ deep 1.0.0  (path ../libs/deep)"
is path_line "$(tail -1 astra.toml)" 'util = { path = "../libs/util" }'
printf '#use util\nprocess main() { io.println(util.value()); }\n' > src/main.ast
r build; t path_builds 0; runs path_runs "43 "; gone path_not_copied packages
sed -i 's/return 4/return 5/' ../libs/deep/src/lib.ast; r build; t path_change_seen 0 "2 reused, 1 to compile"; runs path_change_runs "53 "
r build; t path_unchanged 0 "Up to date"
echo '# note' >> ../libs/util/astra.toml; r build; is path_comment_in_toml $rc 0
sed -i 's/"1.0.0"/"1.1.0"/' ../libs/util/astra.toml; r build; t path_version_changed 1 "the astra.toml of util changed" "astra install"
r install; t path_version_installed 0 "util 1.0.0 -> 1.1.0"; r build; t path_version_builds 0
cd ..; r build pa; t path_from_outside 0 "Up to date"; cd pa
r add mine --path ../libs/deep; t path_alias 0 "#use mine"; grep -q 'package = "deep"' astra.toml && ok path_alias_line || bad path_alias_line
r add --path ../libs/none; t path_missing 2 "no package there"
r add --path C:/x; t path_absolute 2 "starts at the project"
rm -rf ../libs/deep.x; mv ../libs/deep ../libs/deep.x; r build; t path_folder_gone 1 "there is no folder"; mv ../libs/deep.x ../libs/deep
printf '[package]\nname = "deep"\n[dependencies]\nutil = { path = "../util" }\n' > ../libs/deep/astra.toml; r install; t path_cycle 1 "depend on each other: util -> deep -> util"
printf '[package]\nname = "deep"\n[dependencies]\napp = { path = "../../pa" }\n' > ../libs/deep/astra.toml; r install; t path_cycle_to_project 1 "depend on each other: app"
printf 'nonsense\n' > ../libs/deep/astra.toml; r install; t path_bad_manifest 1 "libs\\deep\\astra.toml:1"
online
app mx; lib ../libs/mixed mixed 1.0.0 1 'json = { git = "acme/json", version = "1.2.0" }'
printf '#use json\npub process value() -> Int { return json.value(); }\n' > ../libs/mixed/src/lib.ast
r add json --path ../libs/mixed; t path_with_remote 0 "+ json" "+ mixed"; r build; t path_with_remote_builds 0; runs path_with_remote_runs "1110 "

# which file is the library
lib ../libs/named named 1.0.0 61; mv ../libs/named/src/lib.ast ../libs/named/src/named.ast
app li; r add json --path ../libs/named; r build; t library_by_name 0; runs library_by_name_runs "61 "
printf '[library]\nentry = "code/x.ast"\n' >> ../libs/named/astra.toml; mkdir ../libs/named/code; echo 'pub process value() -> Int { return 62; }' > ../libs/named/code/x.ast
r build; t library_entry_changed 1 "the astra.toml of named changed"; r install; r build; t library_entry 0; runs library_entry_runs "62 "
sed -i 's|code/x.ast|../x.ast|' ../libs/named/astra.toml; r install; t library_entry_outside 1 "inside the project"
sed -i '/library/d; /entry/d' ../libs/named/astra.toml; mv ../libs/named/src/named.ast ../libs/named/src/other.ast; r install; r build; t library_missing 1 "has no library"

# a library by itself
cd ../libs/mixed; r check; t library_check 1 "astra install"; r install; r check; t library_check_installed 0 "ok: src\\lib.ast"
r build; t library_build 3 "is a library"
mkdir tests; printf '#use "../src/lib.ast"\n#use json\nprocess main() { io.println(lib.value() - json.value()); }\n' > tests/a.ast; echo 0 > tests/a.expected
r test; t library_test 0 "passed: 1   failed: 0"; rm -rf packages; r test; t library_test_not_installed 1 "astra install"
cd "$W"; rm -rf nw; r new nw; cd nw; r add acme/json@v1.2.0; t new_and_add 0; r test; t new_and_add_test 0 "passed: 1"
grep -q packages .gitignore && ok new_ignores_packages || bad new_ignores_packages
r build -f src/main.ast; is file_form_still_works $rc 0
printf '#use json\nprocess main() { }\n' > one.ast; r build -f one.ast; t file_form_has_no_packages 1 "a module is std.name or a file path in quotes"

# ------------------------------------------------------------------- global ---
app gl
r list --global; t global_empty 0 "no global packages"
r add acme/json@v1.2.0 --global; t global_add 0 "+ json 1.2.0" "--from-global"
r add acme/json@v2.0.0 --global; t global_second_version 0; r list --global; t global_both 0 "json 1.2.0" "json 2.0.0"
is global_changes_no_project "$(ls)" "astra.toml
src"
exists global_place "$W/home/packages/json/1.2.0-${J120:0:12}/src/lib.ast"
r build; t global_is_not_implicit 1 "no package 'json'"
r add json --from-global; t global_which 2 "several versions"
r add json@3.0.0 --from-global; t global_use_missing 1 "not installed globally"
r add json@1.2.0 --from-global; t global_use 0 "+ json 1.2.0  (global, acme/json v1.2.0"
is global_line "$(tail -1 astra.toml)" 'json = { global = "1.2.0" }'
r build; t global_builds 0; runs global_runs "120 "; gone global_not_copied packages
r add acme/json@v2.0.0; t local_replaces_global 0; r build; runs local_wins "200 "
r add acme/web --global; t global_transitive 0 "+ web 1.0.0"; J=$(ls "$W/home/packages/json" | tr '\n' ' ')
r remove json@1.2.0 --global; t global_remove 0 "- json 1.2.0"; gone global_remove_gone "$W/home/packages/json/1.2.0-${J120:0:12}"
r list --global; no global_remove_that_one "json 1.2.0"; t global_remove_keeps_other 0 "json 2.0.0" "web 1.0.0"
r add acme/json@v1.11.0 --global; r remove json@1.11.0 --global; t global_remove_shared 0
is global_shared_stays "$(ls "$W/home/packages/json" | grep -c '^1.11.0')" 1
app gw; r add web@1.0.0 --from-global; t global_with_dependencies 0 "+ json 1.11.0  (global" "+ text-tools 0.3.0  (global"
printf '#use web\nprocess main() { io.println(web.value()); }\n' > src/main.ast; r build; runs global_with_dependencies_runs "11401110 "
sed -i '$d' astra.toml; r add web@1.0.0 --from-global; r add acme/json@v1.2.0; t global_and_local_conflict 1 "no single version suits" "the globally installed commit"
r add acme/json@v1.11.0; t global_and_local_same 0; exists global_and_local_copy packages/json/src/lib.ast
r build; t global_and_local_builds 0; runs global_and_local_runs "11401110 "; r remove json; t global_and_local_removed 0; gone global_and_local_gone packages
echo x >> "$W/home/packages/web"/1.0.0-*/src/lib.ast; r build; t global_changed 1 "is not installed or was changed" "acme/web@v1.0.0 --global"
r install --global; t global_repair 0 "installed: 1 global package"; r build; t global_repaired 0
lib acme/web web 1.1.0 9 'json = { git = "acme/json", version = "1.2.0" }'; commit acme/web v1.1.0
r update --global; t global_update 0 "web 1.0.0 -> 1.1.0"; no global_update_exact "json"
r build; t global_moved_on 1 "is not installed or was changed"
r update --global; t global_update_again 0 "up to date"
r remove web --global; r remove json --global; r list --global; t global_all_removed 0 "no global packages"
is global_nothing_left "$(ls "$W/home/packages")" ""
r remove json --global; t global_remove_unknown 2 "not installed globally"
printf 'x' >> "$W/home/global.lock"; r list --global; t global_lock_damaged 1 "damaged" "global.lock"; rm "$W/home/global.lock"

# ------------------------------------------------------------------ security ---
# trees that `git add` refuses are written object by object
evil() { # evil NAME MODE PATH [CONTENT]: a repository with a package and one more entry
  local d=$W/make/evil/$1 b x; rm -rf "$d"; lib "evil/$1" "$1" 1.0.0 1; g -C "$d" init -q; mkdir -p "$W/hub/evil"; g init -q --bare "$W/hub/evil/$1.git"
  g -C "$d" add -A; b=$(printf '%b' "${4:-x}" | g -C "$d" hash-object -w --stdin); [ "$2" = 160000 ] && b=$J100
  x=$({ g -C "$d" ls-tree "$(g -C "$d" write-tree)"; if [[ $3 == */* && $3 != /* ]]; then
      printf '040000 tree %s\t%s\n' "$(printf '%s blob %s\t%s\n' "$2" "$b" "${3#*/}" | g -C "$d" mktree)" "${3%%/*}"; else
      printf '%s %s %s\t%s\n' "$2" "$([ "$2" = 160000 ] && echo commit || echo blob)" "$b" "$3"; fi; } | g -C "$d" mktree --missing)
  x=$(g -C "$d" commit-tree -m x "$x"); g -C "$d" tag v1.0.0 "$x"; g -C "$d" -c push.recurseSubmodules=no push -q --tags "$W/hub/evil/$1.git"
}
app se
e() { evil "$1" "$2" "$3"; r add "evil/$1"; t "security/$1" 1 "evil/$1 is refused" "$4"; gone "security/$1/nothing" "packages/$1"; }
e link 120000 link "it has a link"
e module 160000 sub "it has a submodule"
e dotdot 100644 ../escape.txt "leads out"
e dots 100644 a/.. "leads out"
e gitdir 100644 .git/config "inside .git"
e backslash 100644 '..\up.txt' "not allowed"
e drive 100644 'C:x' "not allowed"
e stream 100644 'a.txt:s' "not allowed"
e device 100644 nul.txt "Windows device"
e dot-end 100644 'name.' "ends in a dot"
e case 100644 ASTRA.TOML "same name"
gone security/no_escape ../escape.txt
# archives that never went through Git's checks: put into the cache by hand
r add acme/json@v1.2.0; SUM=$(sed -n 's/^checksum = "\(.*\)"/\1/p' astra.lock); cp "$C/$SUM.tar" "$W/good.tar"; offline
tarred() { # tarred NAME TEXT: the cached archive is replaced by make.tar
  rm -rf packages; cp "$W/make.tar" "$C/$SUM.tar"; r install --offline; [ $rc != 0 ] && ok "security/tar_$1" || bad "security/tar_$1"
  grep -qE "$2" "$W/out" || bad "security/tar_$1/text" "missing: $2"; gone "security/tar_$1/nothing" packages/json
}
mkdir -p "$W/t/a"; echo x > "$W/t/x"; echo y > "$W/t/a/y"
tar -C "$W/t/a" -P -cf "$W/make.tar" --format=ustar ../x; tarred parent "leads out"
tar -C "$W/t" -cf "$W/make.tar" --format=ustar --transform='s|^x|/abs|' -P x; tarred absolute "absolute"
ln -f "$W/t/x" "$W/t/hard"; tar -C "$W/t" -cf "$W/make.tar" --format=ustar x hard; tarred hard_link "it has a link"
tar -C "$W/t" -cf "$W/make.tar" --format=ustar x a; tarred other_content "offline|not those"
head -c 1000 "$W/good.tar" > "$W/make.tar"; tarred cut "offline"
online; cp "$W/good.tar" "$C/$SUM.tar"; r install; t security/tar_good_again 0
# limits
d=$W/make/acme/big; lib acme/big big 1.0.0 1; head -c 17000000 /dev/zero > "$d/blob"; commit acme/big v1.0.0
r add acme/big; t security/large_file 1 "larger than 16 MiB"
rm "$d/blob"; for i in 1 2 3; do head -c 12000000 /dev/zero > "$d/b$i"; done; commit acme/big v1.0.1; r add acme/big@v1.0.1; t security/large_total 1 "larger than 32 MiB"
rm "$d"/b?; mkdir "$d/many"; (cd "$d/many" && for i in $(seq 1 4100); do : > $i; done); commit acme/big v1.0.2; r add acme/big@v1.0.2; t security/many_files 1 "more than 4096 files"
rm -rf "$d/many"; head -c 75000000 /dev/urandom > "$d/random"; commit acme/big v1.0.3; r add acme/big@v1.0.3; is security/large_download $rc 3
grep -qF "larger than a package may be" "$W/out" && ok security/large_download_text || bad security/large_download_text
rm "$d/random"; printf '[package]\nname = "big"\n# \033[2J\n' > "$d/astra.toml"; commit acme/big v1.0.4; r add acme/big@v1.0.4; t security/control_characters 3 "control characters"
# nothing of a package is run
lib acme/scripts scripts 1.0.0 1; d=$W/make/acme/scripts; printf '*.ast filter=evil\nhidden export-ignore\nnote export-subst ident text eol=crlf\n' > "$d/.gitattributes"
echo here > "$d/hidden"; printf '$Format:%%H$ $Id$\n' > "$d/note"
for f in install.cmd build.sh post-checkout; do printf 'echo ran > "%s"\n' "$W/ran" > "$d/$f"; done; commit acme/scripts v1.0.0
# a filter that the user has set up for other work
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=filter.evil.smudge GIT_CONFIG_VALUE_1="echo ran > '$W/ran'; cat"
r add acme/scripts; t security/scripts_are_files 0; online
exists security/no_hidden_files packages/scripts/hidden; is security/files_as_committed "$(cat packages/scripts/note)" '$Format:%H$ $Id$'
gone security/scripts_not_run "$W/ran"
sed -i 's/$/\nscripts = "x"/' "$d/astra.toml"; commit acme/scripts v1.0.1; r add acme/scripts@v1.0.1; t security/no_script_setting 1 "unknown setting"
# a git.exe in the project is not used
cp "$A" git.exe; r add acme/json@v1.0.0; t security/git_from_path_only 0; rm git.exe
if cmd //c "mklink /J junction ..\\hub" > /dev/null 2>&1; then
  rm -rf packages; mv junction packages; r install; t security/packages_is_a_link 3 "ordinary folder"; exists security/packages_link_target ../hub/acme; cmd //c "rmdir packages"
fi
r add acme/json; is security/no_secrets "$(grep -c '@' astra.toml astra.lock | tr '\n' ' ')" "astra.toml:0 astra.lock:0 "

cd "$W" || exit 1
echo
echo "passed: $pass   failed: $fail"
[ $fail = 0 ]
