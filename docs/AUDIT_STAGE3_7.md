# Stage 3.7: compiler reliability and independent audit

Baseline: branch `stage3-wip`, HEAD `d8c7a1a`, 553/553 tests.
No new language features, no speculative rewrites, no pushing. Existing tests are
not weakened or deleted.

## Plan

1. **Independent audits, read-only.** Nobody edits the repository or rebuilds the
   compiler while auditing. Every reported defect needs a program or command that
   reproduces it and the observed output. Claims from reading code alone are
   labelled as such and are not fixed until reproduced.
2. **Triage.** The orchestrator re-runs each reproducer before accepting it.
3. **Fix one defect at a time**, one owner of compiler files at a time, each with
   a regression test, a fresh build and a full native PE run before its commit.
4. **Document** only behaviour that was observed.
5. **Report**, then stop. Stage 3 stays open.

## Audit areas

| Area | Questions |
|---|---|
| Architecture and codegen | evaluation order, temporaries after the 3.6 change, aggregate copies, call staging, frame sizes, branch targets, compound assignment through pointers and indexes |
| ABI and registers | callee-saved registers in compiler and runtime, `rsp` alignment at every call, shadow space, direction flag, `rsi`/`rdi` in generated code |
| Runtime, heap, lifetime | heap table integrity, `delete` checks, stack overflow handler, `E0120` holes and false positives |
| Toolchain command line | the 8190-byte boundary: at, below and above it; exit status; partial outputs |
| Source encoding | non-ASCII bytes in comments, strings, chars, identifiers; BOM; UTF-16; NUL and control bytes; diagnostics columns |
| Standard handles | closed, redirected, broken-pipe and read-only stdout/stderr, in the compiler and in compiled programs |
| Output naming | two sources mapping to one `build\<name>.exe`; letter case; reserved device names |
| `check` versus `build` | any program accepted by one and rejected by the other |
| CLI flags | unknown, repeated and conflicting flags |

## Standing limitations tracked through this stage

Astra is **not memory safe**. These are tracked and are not expected to be solved
here: use after `delete`, dangling heap aliases, and the incomplete
(flow-insensitive, per-variable) pointer lifetime analysis.

## Results

Five read-only audits, then fixes one group at a time. No miscompilation was
found by the codegen audit, and the ABI audit found no register or alignment
defect that affects behaviour.

### Fixed

| Commit | Defect |
|---|---|
| `5c88561` | missing `build\` was not created; `clean` ignored a CRLF manifest and could delete files outside `build\`; BOM in `toolchain.conf`; `explain` prefix match; 8190-byte command boundary |
| `78f1c64` | `E0120` missed a local stored through a heap handle obtained from a call or assignment |
| `e96ca79` | a non-ANSI file name compiled a different file; same-named sources overwrote each other's executable; long identifiers passed `check` and failed `build`; `clean --dry-run` deleted |
| `1321839` | rebuilding a just-run executable failed about 3% of the time (`LNK1104`) |
| `6442e8b` | a lone CR let a `//` comment swallow the next statement; wrong `E0003` and char literal locations; UTF-8 BOM rejected; unbounded lexer errors; misaligned carets; unknown flags silent |

Tests went from 553 to 610, all passing on a fresh build. No existing test was
removed or edited; the runner now drops `build\<name>.owner` before building a
fixture, because two fixture names occur in two directories.

### Unresolved

| Item | Evidence |
|---|---|
| Use after `delete`, reused addresses | documented; not detected |
| Saved heap aliases defeat `E0120` | reproduced: `t = id(h); (*t).p = &x` and `q = &(*h).p; *q = &x` are accepted and print a dead local |
| Lifetime analysis is flow-insensitive and per variable | by design; false positives documented |
| `delete` of a first field or element frees the whole block | reproduced; now documented |
| Unknown `--` flags on `build`, `run`, `check` only warn | refusing them needs the existing 64-argument tests changed |
| Caret line shifts left for line numbers of 10 or more | observed; fixing it changes `.expected_err_full` output |
| One source reached by two paths (junction, `subst`, 8.3) is probably refused as a different source | not tested |
| `clean` does not wait for a just-run executable | from reading the code |
| `parse_import` stores `rcx` for `rax` in an unused field; `dg_limit_at` misaligned tail jump (unreachable); unchecked byte counts in file I/O; global arrays over 2 GB; concurrent builds | from reading the code |

## Stage 3.8 follow-up

| Item above | State |
|---|---|
| Saved heap aliases defeat `E0120` | fixed and verified (`a5cdf85`); the gap also covered plain copies, containers and callee-made links. See `LIFETIME_ANALYSIS.md` for what remains |
| `delete` of a first field or element | known and permitted; rule stated in `MEMORY_MODEL.md` and tested |
| Unknown `--` flags only warn | kept as the policy; exit status tests added |
