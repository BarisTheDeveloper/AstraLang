# Stage 12: projects, incremental builds and the command line

Starting HEAD `5d28aeda0f576114a207e3c28c0d9dd3fea64e6a` (verified: branch
`stage3-wip`, equal to `origin/stage3-wip`, no changed tracked files).
Final HEAD: the commit that contains this line (see "Results").

## Checklist

| Part | State | Where |
|---|---|---|
| Audit of the driver, module loader, cache-relevant inputs | done | "What existed" |
| Command line, both modes | done | `selfhost/86_cli.ast`, `compiler/main.asm` (`try_project`) |
| `astra.toml` | done | `selfhost/82_toml.ast` |
| Profiles | done | "Profiles" |
| One object per module | done | `selfhost/75_units.ast` |
| Plan, cache, link, reports | done | `selfhost/84_build.ast` |
| `run`, `test`, `clean`, `new`, `check` | done | `selfhost/86_cli.ast`, `88_test.ast` |
| Tests | done | `tests/run_build_tests.sh`, `tools/diff_build.sh` |
| Benchmarks | done | `docs/STAGE12_BENCH.txt` |

## What existed

* `astra build file.ast` compiled the whole program, all modules, into one
  assembly file every time and wrote `build\<name>.exe` below the current folder.
* The seed (`build/astra.exe`, NASM) read the command line. `--debug`, `--release`
  and `--ultra` only chose debug information; `--no-opt` turned the optimizer off.
  `-r`, `-g`, `-f`, `-o` were refused as unknown flags.
* Modules were loaded once, circles were reported, positions carried the module.
  Names in the assembly held the module's load number, so they changed with the
  order of imports: objects of single modules could not have been reused.
* There was no cache and no project file.

## Command line

```
astra new NAME
astra build [PROJECT] [options]
astra run   [PROJECT] [options] [-- ARGUMENTS]
astra check [PROJECT]
astra test  [PROJECT] [options]
astra clean [PROJECT] [--debug | --release | --cache]

astra build --file FILE.ast [--output PROGRAM.exe] [options]
astra run   --file FILE.ast [options] [-- ARGUMENTS]
astra check --file FILE.ast
```

| Option | Commands | Meaning |
|---|---|---|
| `-f`, `--file FILE.ast` | build run check | this source and what it imports, not a project |
| `-o`, `--output FILE.exe` | build run | name of the executable; its folder must exist or be one level to create |
| `-g`, `--debug` | build run test clean | profile debug |
| `-r`, `--release` | build run test clean | profile release |
| `-v`, `--verbose` | all | what happens to every module |
| `--no-cache` | build run test | compile everything; neither read nor fill the cache |
| `--cache` | clean | only the cache |
| `-h`, `--help` | all | the options |
| `--` | run | everything after it goes to the program, unchanged |

PROJECT is a folder with `astra.toml`; without it the current folder. A project and
`--file` exclude each other. Options may come before or after the project. An
option given twice with a value, both profiles, an unknown option, a missing value
and a path that does not exist are errors (exit 2).

**The older form** `astra build file.ast` is unchanged, including its flags
(`--debug --release --ultra --ast --ir --no-opt`), the warning for other `--flags`
and the refusal of single-dash flags. How the two are told apart:

1. the first argument that is no option is `<name>.ast` (and no folder): older form;
2. it is another existing file, or a missing name with a dot in it: older form,
   which refuses it;
3. there is none, no `--file`, `--output` or `--help`, and no `astra.toml` here:
   older form, which builds `main.ast` or `src\main.ast`;
4. otherwise (a folder, a plain name, one of these options, or a project here):
   the new form.

`-r` and `-g` were free (refused) before, so nothing changed its meaning.

The new form is part of the compiler written in Astra; `astra.exe` starts
`build\self\astrac.exe` with the same command line and returns its exit code. It
needs `bash tools/bootstrap.sh` once and says so when it is missing.

Exit codes: 0 done; 1 errors in the program or in `astra.toml`, or failed tests;
2 wrong command line; 3 a tool, a file or the lock. `run` ends with the program's
exit code.

## astra.toml

```toml
[package]
name = "my_app"              # required
version = "0.1.0"

[build]
entry = "src/main.ast"
output = "my_app"
profile = "debug"

[build.debug]
optimize = false

[build.release]
optimize = true
```

| Key | Default | Rule |
|---|---|---|
| `package.name` | required | letters, digits, `-`, `_`; starts with a letter; at most 64; no Windows device name |
| `package.version` | `"0.1.0"` | `X.Y.Z`, then optionally `-...` or `+...`; shown, not used otherwise |
| `build.entry` | `"src/main.ast"` | an `.ast` file inside the project |
| `build.output` | the name | a file name without a folder; `.exe` may be left out |
| `build.profile` | `"debug"` | `"debug"` or `"release"`; `--debug`/`--release` win |
| `build.debug.optimize` | `false` | run the optimizer |
| `build.release.optimize` | `true` | run the optimizer |
| `format.indent` | `4` | 1 to 16; for `astra fmt` and editors (`docs/LSP.md`), not used by a build |
| `format.max_blank_lines` | `1` | 0 to 10; the same |

There is no optimization level because the optimizer has none: it is on or off.
The file is TOML; what a project file does not need (arrays, inline tables, lists
of tables, dates, floats, texts of several lines) is refused by name. Unknown keys
and tables, repeated ones and wrong types are errors with file, line and column.
All errors are reported, then nothing is built.

## Project structure

```
my_app/
    astra.toml
    src/main.ast  ...
    tests/        ...            optional
    build/
        debug/my_app.exe, my_app.pdb
        release/my_app.exe
        cache/obj, cache/state, cache/tmp
```

`astra.lock` is reserved for later dependencies; nothing reads or writes it.
With `--file` the folder is `build\` below the current one and the program is
`build\<name>.exe` (the rule that two sources may not share it still holds).

## Pipeline

```
arguments -> project or file -> astra.toml -> plan (source, output, profile)
  -> lock -> nothing changed? done
  -> load modules, parse, check (the ordinary front end, whole program)
  -> key of every module -> cache -> compile what is missing -> link -> record
```

| Step | Where | Tested by |
|---|---|---|
| arguments | `read_options`, `is_project_command` | `cli_*` |
| project discovery, plan | `open_project`, `plan` | `cli_*`, `from_*` |
| configuration | `82_toml.ast` | `tests/build/config/` |
| sources, modules, dependency graph | `25_modules.ast` (Stage 11) | `tests/modules/` |
| keys | `unit_key`, `interface_hash` | `inc*`, `tools/diff_build.sh` |
| cache | `cached`, `compile_unit`, `trim_cache` | `inc*/damaged_*` |
| code of one module | `generate_unit` | `both/*` |
| link, outputs | `link_program`, `save_state` | `inc*`, `running_*` |

Both modes run the same code from "plan" on.

**The front end always sees the whole program** when anything changed. It takes
about 15 ms for 10,000 lines, where NASM takes about a second, and so every
error is found and reported as in a full build, also one that a change in one
module causes in another. What is saved is code generation and assembly.

## Incremental builds

An object is found by its key, a hash of everything it depends on:

* the bytes of the compiler, of `nasm.exe` and of `runtime.obj`; `toolchain.conf`;
* profile, optimizer on or off, line information on or off (then also the full path
  of the source, which is written into the object);
* the module's path within the project and its text;
* for every module it imports, directly or not, the path and the **interface hash**;
* which of its functions and globals the program needs (the others are left out);
* which variables of these functions are on the heap (`LIFETIME_ANALYSIS.md`): that depends on
  what the functions they call do with a pointer.

The interface hash covers the tokens of a module without the bodies of functions
that are only ever called. When optimizing, bodies small enough to be inlined count.
So comments, layout and most bodies change one object; a signature, a struct, a
global or an inlinable body changes the module and all that import it.

Contents are compared, never time stamps. The version of the standard library needs
no special care: its modules are modules, hashed like the others. The bytes of the
compiler are used and not its version number, which does not change with every
change of the code generator.

When nothing changed at all, `cache\state` tells so before anything is parsed: it
records the hash of every source and of the executable. A build with warnings is
parsed again each time, to repeat them.

Names in the assembly are `f@<16 hex digits>` for imported modules, a hash of the
module's path within the project (checked for being distinct in every build), so they do
not depend on the order of imports.

## Cache

* `cache\obj\<key>.obj` with `<key>.ok`, which holds the hash of the object. An
  object without a right `.ok` is compiled again (`-v` says so).
* `cache\state\<id>.txt` ends with a hash of itself; a damaged one is ignored.
* Files are written under `cache\tmp` and renamed when complete. A build that is
  killed leaves only files in `tmp`, which the next build deletes. The executable
  too is linked in `tmp` and then replaces the old one: **a failed build keeps
  the last good executable**.
* Above 1000 objects, those the current build does not use are deleted.
* Hashes are two 64-bit values side by side. They detect changes and damage, not
  somebody who constructs two files to collide.
* One build at a time per `build\` folder (`build\.astra-lock`): others wait up
  to 60 seconds, then exit 3.

## Profiles

| | debug | release |
|---|---|---|
| optimizer | off | on |
| source lines for a debugger (`.pdb`) | yes | no |
| array, division, shift, null checks | yes | yes |

Both behave the same; the tests compare output, standard error and exit code. With
`optimize = true` the debug profile has no line information, because the
optimizer does not keep it. A module of more than 512 KB of assembly is assembled
without it, as in the older form: NASM needs minutes for more.

## run, test, clean, new

* **run** builds, then runs. Progress is not shown (with `-v` it goes to standard
  error), so standard output is only the program's. Compile errors still appear.
* **test** builds and runs every source in `tests\` and its folders except those
  named `lib`, by the rules of the compiler's own suite: `x.expected` (standard
  output), `x.expected_stderr`, `x.exit` (exit code, else 0), `x.expected_err` (must
  not compile and must report this), `x.expected_warn`. A test without any of these
  fails. Tests share the project's cache. A program may run for 60 seconds.
* **clean** deletes the recorded executables, the cache's own files and folders
  that are empty then. Other files in `build\` stay, and so does an `--output`
  outside of it. `--debug`, `--release`, `--cache` select a part.
* **new** makes `astra.toml`, `src\main.ast`, `src\greeting.ast`, a test and
  `.gitignore`. It never writes into an existing folder.

## Safety

* The entry must be inside the project, also after following links; a `build`
  folder that is a link out of the project is refused by build, test and clean.
* `clean` deletes only names that a build makes.
* A running executable cannot be replaced: exit 3, and it stays.

## Examples

```
> astra new hello
created hello
> astra build hello
hello 0.1.0, debug
[1/4] Resolved 4 modules
[2/4] Cache: 0 reused, 4 to compile
[3/4] Compiling 4 modules
[4/4] Linking hello\build\debug\hello.exe
Built hello\build\debug\hello.exe in 0.20 s
> astra build hello
hello 0.1.0, debug
Up to date: hello\build\debug\hello.exe
> astra run hello --release -- one "two words"
Hello, Astra!
> astra test hello
Testing hello 0.1.0, debug
passed: 1   failed: 0
> astra clean hello --cache
> astra build --file tools\gen.ast -o gen.exe -r
> astra run -f tools\gen.ast -- input.txt
> cd hello
> astra build --verbose
> astra check
```

## Benchmarks

The compiler's own source, 11,660 lines, as 21 files; with the library 25 modules.
Medians of 11 runs in ms, whole commands; raw values, machine and range in
`docs/STAGE12_BENCH.txt`; made by `bash tools/bench_build.sh 11`.

| Case | debug | release |
|---|---|---|
| first build | 4754 | 2621 |
| nothing changed | 40 | 40 |
| one module changed (a comment) | 444 | 299 |
| a function added to a module that 19 others depend on | 4599 | 2465 |
| executable deleted, link only | 237 | 150 |
| `--no-cache` | 4589 | 2497 |
| `--file`, first / unchanged | | 2588 / 43 |

For comparison, the whole program as one assembly file (`astrac build p.ast`):
1524 optimized, 2455 with `--no-opt`; the seed needs 90472.

* **A first build is slower than the older form** (2.6 s against 1.5 s): NASM starts
  25 times, and every object is hashed and stored. Debug adds line information.
* After a change to one module the build takes about a fifth of the older form's time.
* `astra.exe` in front of the compiler costs about 20 ms.
* Most of every full build is NASM. Running several at once is the obvious next step
  and was left out of this stage.
* The cache held 3.6 MB in 46 objects after both profiles and two edits. The compiler
  process peaks at 30 MB (7 MB when nothing changed).

## Limitations

* One module changed still means linking the whole program.
* Modules are compiled one after the other.
* The key of a module covers all modules it imports, also indirectly, when the
  change cannot reach it. That costs a compilation, never a wrong result.
* The new form needs the compiler written in Astra and has no `--ast` backend.
* Warnings switch the quick "Up to date" check off.
* `astra test` runs one test after the other.
* `--output` in a folder that is missing with its parent is an error.
* At most
  64 arguments, those after `--` included.
* Two builds of different projects with the same `--output` are not kept apart.

## Results

Tests run on the code of commit `9f6fcaf` (later commits change documents only):

| Check | Result |
|---|---|
| fresh build, then `bash tests/run_tests.sh` (serial, whole suite) | 4790 passed, 0 failed, exit 0 (65 minutes) |
| of these, the build system (section `self-build`) | 792 |
| `bash tools/bootstrap.sh` | stage2 and stage3 identical |
| `bash tools/diff_build.sh 1 80 6` (before the last change to the choice of the command form) | 422 same executables, 138 same errors, 0 different |
| assembly of the older form, against the compiler of the starting HEAD | 492 of 492 files identical |
| `tools/diff_test.sh 31000 80` with `MODULES=1 OPT=1` and the self-hosted compiler | 80 same, 0 different |
| `MODULES=1 bash tools/diff_diag.sh` | 200 same, 0 different |

## Deferred

Packages, `astra.lock`, downloads, registries; parallel compilation and tests;
a cache shared by projects; formatter, language server, debugger.
