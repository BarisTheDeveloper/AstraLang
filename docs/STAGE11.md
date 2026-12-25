# Stage 11: modules and the standard library

Status: complete. Final HEAD: the commit that contains this line (see
"Results"). Starting HEAD `5d4f53be195d8ecf76917c54c753bdae746e1ee7`
(verified: branch `stage3-wip`, equal to `origin/stage3-wip`, clean tree).

## Syntax audit (what existed before this stage)

* Functions are `process name(Type a) -> Type`; declarations are type first. No
  `fn`, no `let`, no `export`.
* `#use name`, `#use name.name` and `#use "text"` parsed; every one of them was
  ignored. No aliases, no longer paths, no `;`.
* `io.print`, `io.println`, `io.eprint`, `io.eprintln` are part of the language:
  one name accepts five types, which no function can (there is no overloading).
  They work with or without `#use std.io`. `std.io.println(...)` was `E0103`.
* `x.f(...)` was always an error: there are no methods.
* `pub`, `priv`, `prot` were parsed, checked for duplicates and recorded.
  `docs/GLOBALS_AND_VISIBILITY.md` had already decided: no modifier = private.
* `namespace` and `module` blocks are reserved words, `E0300`. They stay so.

## Architecture

A module is one source file. The front end has one more part between the lexer
and the parser (`selfhost/25_modules.ast`, `compiler/module.asm`):

```
root file -> read, lex -> scan its declarations and #use lines
                             -> each import: resolve, load the same way (once)
          -> parse every module on its own -> one list of declarations
          -> semantic analysis (names resolved per module) -> IR -> code
```

* **Identity.** A standard module is its name. A file is its final path as
  Windows reports it for the open file, so `a.ast`, `./A.AST` and `x/../a.ast`
  are one module, loaded and compiled once.
* **Loading** is separate from everything after it: the importing file's tokens are
  searched for `#use`, and each import is read, lexed and searched the same way,
  depth first. All loading errors are reported before parsing starts; an error in
  the characters of a file (`E0001`-`E0003`) stops at once.
* **Module table**: path, source, tokens, imports, importer. The names of all
  structs are collected from the tokens before parsing and all functions and
  globals before any body is checked, so the order of files, imports and
  declarations cannot matter.
* **Names.** A declaration `f` of an imported module is called `f@N` inside the
  compiler and in the assembly (`@` cannot be in a source name), `N` being the
  number of the module; the root module's names are unchanged. Later passes see
  one program with distinct names and do not know about modules.
* **Positions** carry the module, so a diagnostic shows the right file.
* **Binding.** Right before an expression is checked, when the variables in scope
  are known, each name in it is replaced by the name of the declaration it means.
  A program of one file skips this step.
* **Linking.** All modules become one assembly file, so the runtime is linked once
  and nothing depends on the linker to find a missing or doubled name. A runtime
  function that several modules declare is one symbol. The self-hosted compiler
  leaves out imported functions, globals and strings that nothing reachable from
  the main file needs; the seed emits everything.

## Rules

1. `#use std.x` finds `std/x/mod.ast` beside the compiler or up to two folders
   above it. `#use "path/file.ast"` is relative to the folder of the file that
   says it, never to the current folder.
2. An imported name is reached as `module.name`: the last part of the standard
   name or the file's base name (`math.abs`, `locallib.f`). For standard modules the
   full name works too (`std.math.abs`).
3. A plain name means: a local variable, else a declaration of the same module,
   else a public one of a directly imported module. If two imported modules have
   it, using it is an error; importing both is not.
4. A variable hides a module of the same name in `name.field`. In front of a call
   (`name.f(...)`) it is always the module: there are no methods.
5. Only `pub` declarations can be used by another module. No modifier means
   private, as `priv` and (until there are classes) `prot` do. A private name is
   reported as such also when it is written without its module.
6. A public function, variable or struct of an imported module may not mention a
   private struct of that module. The main file is not checked: nobody imports it.
7. Imports are not passed on: a module sees only what it imports itself.
8. Circular imports are an error that names the whole circle. Literal-only
   initialisers would make some of them harmless, but a circle always ties the
   files together, and forbidding it now can be relaxed later, not the reverse.
9. `main` of the root file is the entry point. A `main` in an imported file is an
   ordinary private function.

A `#use` of a module that does not exist was ignored before and is an error now.

## Diagnostics

| Code | Label |
|---|---|
| `E0127` | `cannot read '...'`, `a module path names an .ast file`, `a module is std.name or a file path in quotes`, `there is no standard module 'std.x'`, `the standard library (folder std) is not beside the compiler` |
| `E0128` | `'f' is declared without 'pub' at FILE:LINE`, `a public declaration uses the private struct 'P'` |
| `E0129` | `circular import: a.ast:1 -> b.ast:3 -> a.ast`; every number is the line of a `#use` |
| `E0130` | `'f' is public in both 'std.math' and 'lib/a.ast'` |
| `E0102`, `E0103`, `E0111` | `module 'geo' has no variable / function / type 'x'` |

Every circle is reported once, at the `#use` that closes it. Both compilers print
the same text for everything, byte for byte.

## Standard library

`docs/STDLIB.md`: `std.io`, `std.string`, `std.math`, `std.convert`, `std.memory`,
`std.collections`, `std.fs`; 129 functions, all in Astra on top of the runtime
functions listed there. The compilers do not know the modules. What the language
cannot express was left out, not imitated: no generic containers (one version per
element type), no overloads (`max`, `maxf`), no error type (results say so).

## Bugs found and fixed on the way

* Self-hosted: Floats were passed to and returned from runtime functions in
  general registers. No runtime function had a Float before `std.math`.
  (`tests/std/std_math_float`, `std_convert`)
* Self-hosted: after one circular import the next module that loaded stopped the
  compiler. (`tests/modules/diag/mod_ring_two`)
* Both, from before this stage, found by damaging modules at random: a call of a
  function with an unknown result type was reported again by the seed; a recursive
  struct declared twice was reported at the first declaration both times by the
  self-hosted compiler. (`tests/diagnostics/unknown_type_twice`)
* Seed, from before this stage: an array of a struct with a broken field was also
  reported as larger than 16 MiB. (`tests/diagnostics/array_of_broken_struct`)
* Self-hosted: a public function declared twice was checked for private structs
  twice. (`tests/modules/diag/mod_exposes_twice`)

## Tests

| What | Where |
|---|---|
| programs of several files | `tests/modules/run`, `tests/modules/diag` (whole output compared), `tests/modules/lib` |
| library, every public function | `tests/std`, `tests/std/runtime`, `tools/test_std_io.sh` |
| STDLIB.md against the modules | `tools/check_stdlib_docs.sh` |
| where files and `std/` are found, limits | `tests/run_tests.sh`, "cli modules" and "generated limit tests" |
| random programs split into modules against the single file, five ways of building each | `MODULES=1 tools/diff_test.sh`, `tools/split_modules.awk` |
| damaged modules, both compilers | `MODULES=1 tools/diff_diag.sh` |
| the compiler as 20 modules, built by both compilers and by itself | `tools/test_selfhost_modules.sh` |

`string_to_float` is checked against more than 100 numbers with known bits, among them
halfway cases, denormals and 900 digits.

## Results

On the last code commit of the stage, `8daf48a`, unless noted:

| Check | Result |
|---|---|
| fresh build, then `bash tests/run_tests.sh` (serial, whole suite) | 3998 passed, 0 failed, exit 0 (42 minutes) |
| `bash tools/bootstrap.sh` | stage2 and stage3 identical (assembly and executable) |
| `bash tools/test_selfhost_modules.sh` | the compiler as 20 modules reproduces itself |
| `MODULES=1 tools/diff_test.sh 1000 200`, plain, `EXT=1`, `OPT=1` | 600 programs, 0 mismatches, 139 of them ended in a trap |
| `tools/diff_test.sh`, one file, 120 plain, 120 `EXT=1`, 200 `OPT=1` | 440 programs, 0 mismatches |
| `tools/diff_diag.sh 40000 2000` | 2000 damaged programs, 0 differences |
| `MODULES=1 tools/diff_diag.sh 41000 2500` | 2500 damaged programs, 0 differences |
| `tools/test_selfhost_limits.sh` | 10 passed, 0 failed |

The two `diff_test.sh` rows and the limits ran just before `8daf48a`, which only
changes what is reported for programs that are rejected anyway.

## Limitations

* 250 modules and 4095 imports in one program; a file has at most 16777215 lines
  (the seed packs the module into the line). All other limits are for the whole
  program, not per module: 64 structs, 1024 fields, 2048 functions, 1024 globals.
* Every build compiles every module: there are no compiled interfaces or caches.
* No renaming of an import and no re-export (`pub #use`, `E0100`). Two files with
  the same base name can both be imported, but what both make public can then not
  be used.
* Struct fields have no visibility.
* The end of an import path must be `.ast` in small letters. Paths are bytes in
  the ANSI code page. Two hard links to a file are two modules.
* The library: see the notes in `docs/STDLIB.md`. `Float` output is not exact.

## Deferred

Import aliases, re-exports, visibility of fields; generics, which the collections
wait for; `std.time`, `std.process` and others; trigonometric functions; listing
directories; packages and projects (Stages 12 and 13).
