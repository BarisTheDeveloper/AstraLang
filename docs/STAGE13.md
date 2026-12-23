# Stage 13: packages from GitHub

Starting HEAD `43c879079299754f3ca354522a1448c38e6ad3bd` (verified: branch
`stage3-wip`, equal to `origin/stage3-wip`, no changed tracked files).
How to use it: `docs/PACKAGES.md`. This file is about how it works.

## Checklist

| Part | State | Where |
|---|---|---|
| Audit: imports, build, runtime, Git | done | "What existed" |
| Dependencies in `astra.toml` | done | `selfhost/82_toml.ast`, `90_deps.ast` |
| SHA-256 | done | `selfhost/89_sha256.ast` |
| GitHub through Git, archive checks, cache | done | `selfhost/91_archive.ast` |
| Resolver, `astra.lock` | done | `selfhost/92_resolve.ast` |
| Imports of packages | done | `selfhost/25_modules.ast` (`import_package`) |
| Commands, global packages | done | `selfhost/93_packages.ast` |
| Tests | done | `tests/run_package_tests.sh` |
| Benchmarks | done | `docs/STAGE13_BENCH.txt` |
| `astra search` | left out | `docs/PACKAGES.md`, "Commands" |

## What existed

* `#use` knew files and `std.name`. A module was known by its full path, and had one
  name in front of the dot for the whole program.
* The build read `astra.toml` and refused `[dependencies]` as an unknown table, and
  inline tables. `install`, `remove`, `update` and `list` said "not implemented".
* The runtime could run a program with a time limit, but could not read the
  environment, limit what a program writes, or stop the programs it started.

The test `config/bad/unknown_table` used `[dependencies]` as its unknown table. That is
a known table now, so the test has `[dependency]`; what it checks is the same.

## Decisions

**Git does the transport.** `git.exe` brings HTTPS, proxies, certificates and the logins
of private repositories. Writing TLS or calling a web API would have added a second way
to handle secrets. No GitHub API is used, so there is no API rate limit and no token.
Git is looked for in `PATH` only, by full path, never in the current folder. These run:

```
git ls-remote --heads --tags https://github.com/OWNER/REPO.git
git init -q --bare --template= DIR
git fetch -q --depth 1 --no-tags --no-recurse-submodules URL COMMIT
git cat-file -t COMMIT
git ls-tree -r -l -z --full-tree COMMIT
git archive --format=tar -o FILE COMMIT
```

with plain HTTP, hooks, prompts, line-end conversion and the user's attributes switched
off. `DIR/info/attributes` overrules the `.gitattributes` of the package, which could
otherwise start a filter of the user, or leave out or change files. Nothing is checked out.

**Content is identified by SHA-256 of its files**, not of the archive: tar headers may
change with the version of Git, files may not.

**The compiler unpacks.** `read_tar` looks at every header before a file is written.

**A build never resolves.** `load_packages` (LOCKED) only follows `astra.lock`. The two
modes share `walk()`, so what a build accepts is what `install` made.

## Resolver

`choose_all()` repeats `walk()`: from the project breadth first over all dependencies,
each GitHub repository once. For a repository, `choose()` takes, in this order,

1. the commit that belongs to a global package, if one brings it in,
2. the choice in `astra.lock`, if it fits every wish and is not being updated,
3. what a `rev`, `tag` or `branch` names,
4. the highest version tag that fits every `version`.

The wishes are those of the round before, because a later package can add one. When two
rounds ask for the same, the result is stable, and every wish is compared with it; one
that is not met is a conflict. The walk goes in the order of the files and of the lock,
so the result does not depend on anything else. It does not go back to older versions of
packages in between. After 40 rounds it gives up with an error.

## Build integration

* `load_packages()` runs inside the build lock, before anything else. It hashes all
  installed files, so an edit in `packages\` is noticed at once.
* A module of a package is called `NAME:src/lib.ast` in object names and keys, wherever
  it is installed. The key of a module covers what its imports stand for (`hash_imports`):
  with packages, the text `#use json` does not say it.
* Which packages a build used is part of the "Up to date" record, not of the keys: a new
  package does not compile the old ones again.
* An import has its own name for a module. The old rule stays where only upper and lower
  case differ.

## Runtime

`runtime/runtime.asm`: `__getenv`, `__setenv`, `__attributes` (to find links),
`__unprotect` (Git writes read-only files), `__write_limit`. `__run_to` starts its
program in a job object, so that a time or size limit stops everything it started; result
-3 is the size limit. `__lock` holds up to four locks (project and user folder).

## Tests

`tests/run_package_tests.sh` (section `self-packages` of the suite) makes repositories in
`build/pk_tmp/hub` and tells Git through its own environment variables
(`url.<folder>.insteadOf`) that they are `https://github.com/`. The program has no switch
for tests. Trees that Git would refuse to make are written object by object.

Asked of the real GitHub by hand, 2026-12-23: tags of `octocat/Hello-World`, a download by
branch and by commit (then refused: no `astra.toml`), a repository that does not exist, one
with too many files (`git/git`). A complete installation from github.com was **not** run:
there was no public repository with an Astra package to install. It differs from the tests
only in the address that Git talks to.

## Benchmarks

Ten packages in a chain, 10 files and 930 lines each. Medians of 11 runs in ms, whole
commands; range and conditions in `docs/STAGE13_BENCH.txt`.

| Case | ms |
|---|---|
| an empty command, for comparison | 67 |
| tags of a repository on github.com | 799 |
| one commit from github.com | 990 |
| install, everything downloaded (local repositories) | 4044 |
| the same with a lock | 3238 |
| install from the cache | 240 |
| install, nothing to do | 126 |
| build, release, first | 2769 |
| build, nothing changed, all packages verified | 121 |
| build, nothing changed, project without packages | 81 |
| build after one package got another version | 574 |

A package costs about 0.3 s of Git processes (six per package) besides the network.

These were measured before `info/attributes` (above) was added: one small file more per
download.

## Results

Run on the code of commit `263a02e` (what follows it is documents and
`tools/bench_packages.sh`):

| Check | Result |
|---|---|
| fresh build, then `bash tests/run_tests.sh` (serial, whole suite) | 5118 passed, 0 failed, exit 0 (58 minutes) |
| of these, packages (section `self-packages`) | 328 |
| `bash tools/run_tests_parallel.sh`, before that | 5117 passed, 1 failed: `cli/relink_waits_for_held_files`, which waits for a held file, while a second suite ran on the same machine; passed in the serial run |
| `bash tools/bootstrap.sh` | exit 0, stage2 and stage3 identical |
| `bash tools/test_selfhost_modules.sh`, `test_selfhost_opt.sh` | ok, exit 0 |
| `JOBS=8 bash tools/diff_build.sh 1 80 6` | 422 same executables, 138 same errors, 0 different |
| `tools/diff_test.sh 41000 80` with `MODULES=1 OPT=1` and the self-hosted compiler | 80 same, 0 different |
| `MODULES=1 bash tools/diff_diag.sh` | 200 same, 0 different |
| damaged input at random (before `info/attributes`): 1500 manifests, 1500 lock files, 1501 archives | no crash, no hang, nothing written outside |

## Limitations

Those for users are in `docs/PACKAGES.md`. Besides:

* The resolver can report a conflict that an older version of a package in between would
  avoid.
* `astra.toml` and `astra.lock` are replaced one after the other. If the computer stops in
  between, the next build says that they do not match, and `astra install` repairs it.
* `__write_limit` counts everything Git writes, pipes included, so the download itself is
  stopped somewhere between 64 and 256 MiB.
* `astra check` holds no lock: an `install` at the same moment can make it fail.
* The hash that names cache entries (`cache\index`) is not cryptographic; what it leads to
  is checked with SHA-256.
