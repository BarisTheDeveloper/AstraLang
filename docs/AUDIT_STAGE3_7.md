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
