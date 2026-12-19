# Stage 3.9: final architecture review

Start `d700dae`, branch `stage3-wip`. One agent, no subagents. "Probed" means a
program was compiled, and where it applies run, and its result observed.
This review does not prove the compiler correct.

## Verdict

**Ready for Stage 4 with documented limitations.** Astra is **not memory safe**.

## Compiler stages

| Stage | Evidence | Result |
|---|---|---|
| Lexer | literal limits, EOF inside string/comment/block, NUL byte, empty file | each rejected with a located or limit diagnostic; no crash |
| Parser | precedence, associativity, assignment chains, 500 nested parentheses and blocks, 100000 unary operators, 5000-deep type, 3000-branch `else if`, garbage | correct values; limits are `E0203` |
| Semantics | duplicate functions, globals, parameters, fields, structs; recursive structs; `main` forms; `Void`/`AnyType` | rejected as documented. A non-`Void` function without `return` returns zero with no diagnostic. Inner blocks cannot shadow a local (`E0105`); the spec said they could |
| Code generation | mixed argument classes, nested calls, evaluation order, by-value aggregates, compound assignment with side effects, `min / -1`, NaN, 160 KB frame, 60-deep call chain, string comparison | correct output |
| Output | linker failure, missing NASM, compile error after a good build, `clean` after a run (10 times) | correct exit codes; a failed link leaves no executable; `run` never ran an old one |

## ABI

The generated assembly of every program in `tests/run`, `tests/runtime` and
`tests/lifetime/pos` (236) and the runtime were rewritten to trap, before every
`call`, on `rsp & 15 != 0` or a set direction flag, then assembled, linked and
run: 236 behaved as expected, 0 trapped (6190 call sites in generated code). A
deliberately misaligned control trapped. Generated code never names `rbx` or
`r12`-`r15`; it uses `rsi`/`rdi` without saving them (known: it must not be
used as a Win64 callback). Shadow space and the `r10` result convention were
checked only through program behaviour.

## Runtime

Stack overflow, heap cap (`out of memory` after about 1 GiB), `delete`
validation and closed or broken standard handles behaved as documented. Strings
are immutable literals in `.rdata`: there is **no** string allocation or
reference counting. `astra_alloc` and `astra_free` are exported but not called
by generated code.

## Pointers and lifetimes

The Stage 3.8 alias classes were attacked with 21 further shapes (assignments in
conditions, arguments and initialisers, call results as store targets,
aggregate stores through pointers, mutual recursion). No accepted dead-local
escape was found, and the analysis walks every node kind that has children.
The limits in `LIFETIME_ANALYSIS.md` stand.

## Build system

* **Fixed (`855703c`): concurrent builds.** Two same-named sources built at once
  from one directory gave, in 30 rounds, one success holding the other source's
  program and two rounds with a success and no executable. `build` and `clean`
  now hold `build\.astra-lock`; after the fix 30 of 30 rounds were one success
  and one refusal.
* A source reached through a junction or a `subst` drive is refused as a
  different source (safe direction). Relative, absolute and differently cased
  paths are accepted as the same one.
* Unknown-flag, mode-conflict, argument-count, command-length and missing-`build\`
  behaviour is covered by the existing `cli` tests.

## Remaining issues

| Item | Class |
|---|---|
| Use after `delete`, stale pointers | Unsupported by current architecture |
| Flow- and field-sensitive alias analysis | Unsupported by current architecture |
| Telling a first field from its block in `delete` | Unsupported by current architecture |
| Some safe alias patterns rejected | Known and permitted |
| Missing `return` returns zero | Known and permitted (a diagnostic is a good next task) |
| Inner-block shadowing rejected | Safely rejected (decide whether the language wants it) |
| Unknown `--` flags only warn | Known and permitted |
| `rsi`/`rdi` not preserved | Known and permitted |
| Fixed tables: 256 functions, 256 globals, 64 structs, 64 type names | Safely rejected; likely to bind when classes arrive |
| No IR; semantics and code generation walk the AST directly | Architecture limit: weigh before Stage 4 |
| `run` releases the lock before starting the program; a concurrent build of the **same** source can make it fail to start | Known and permitted |
| If the lock file cannot be created for another reason (for example a directory of that name), `build` waits 60 s and blames another process | Known and permitted; not probed |
| 8.3 short names, paths over `MAX_PATH`, global arrays over 2 GB, short file writes | Not investigated |
