# Stage 3.5 and 3.6 hardening: limits, invariants and what is still open

This file records what the compiler and runtime guarantee after the Stage 3.5
hardening commits (`0f2b4d8`, `1d28886`, `09fac6c`, `825c4c2`) and the Stage
3.6 commits (`1cf3931`, `02a9fc4`, `3d65718`, `7685929`) and, just as
important, what they do **not** guarantee. Every statement was checked either
against the source or with an executable probe; anything not checked is marked
*not verified*.

**Astra is not memory safe, and this file does not claim it is.** Stage 3 is
not complete.

## 1. Invariants now established

| Invariant | Where | Evidence |
|---|---|---|
| The direction flag is clear. `cld` is the first instruction of `astra_entry` (runtime) and `astra_compiler_entry` (`main.asm`); nothing in the code base executes `std`. | `runtime.asm`, `main.asm` | `tests/run/cld_copy_heavy` |
| Frames are sized per function: `align16(L + 8*temporaries + 32)`, defined after the body as `astra_frame_<id>`. | `codegen.asm` `emit_fn` | `tests/run/hard_*` |
| Every prologue is `mov eax, astra_frame_X` / `call astra_chkstk` / `sub rsp, astra_frame_X`. `astra_chkstk` probes each page, clobbering only `rax`, `r11` and flags. | `runtime.asm` | `tests/runtime/stack_overflow_*` |
| Stack overflow prints `astra: stack overflow` and exits 101 (vectored handler; other exceptions are not handled). | `runtime.asm` `astra_veh` | `tests/runtime/stack_overflow_*` |
| `rsp` is 16-byte aligned at every call. | frame sizes are multiples of 16 | generated `.asm` read; all runtime tests |
| Slots of sibling blocks and of per-statement call blocks are reused; a block with an address-taken local keeps its slots. | `sema.asm` | `hard_block_reuse`, `hard_addr_*`, `hard_taint_slot_reuse` |
| Escape marks are keyed by a per-function variable id, not by frame offset. | `sema.asm` `sm_new_vid` | `hard_taint_slot_reuse` |
| Unknown types (`Void`, `AnyType`) are rejected where a value type is required. | `sema.asm` | `tests/diagnostics/type_*` |
| Fixed compiler limits fail with `E0201`/`E0203` and a source span, instead of crashing or silently truncating. | see section 2 | `tests/diagnostics/limit_*`, `frame_*` |

Register rules, the `r10` convention and alignment: `FUNCTION_ABI.md`
(Registers). Heap behaviour: `MEMORY_MODEL.md`.

## 2. Compiler and runtime limits

| Limit | Value | When exceeded | Test |
|---|---|---|---|
| Parameters per function | 16 | `E0200` | `tests/diagnostics` |
| Nested statements, parentheses and prefix operators (`PS_NEST_MAX`) | 200 *units*. An `if`/`while` with a block uses two, so about **100** nested blocks fit and 101 do not (probed). 198 nested parentheses pass, 199 fail. | `E0203` | `limit_if_nest_99`, `limit_while_nest_99`, `limit_paren_199`, `limit_unary_199`, `limit_nesting`, `*_5000` |
| Expression/statement tree depth (`SM_DEPTH_MAX`) | 1000 (a flat chain of about 997 terms) | `E0203` with a span | `generated limit tests` (`flat_*`), `limit_chain_*` |
| Calls nested in one expression | 64 | `E0203` | `limit_nesting` |
| Temporaries per function (`TEMP_MAX`) | 444 pending operands (deeply nested calls, indexes, parenthesised operands). A left-deep chain needs O(1). | `E0203` with a span, exit 1; `check` reports it too | `generated limit tests` (`nest_ok`, `nest_over`) |
| Loop nesting for `break`/`continue` labels | 256 entries (`cg_continuelab`) | not reachable: statement nesting caps loops near 100 (from code reading, *not probed*) | – |
| String literals | 16384 | `E0203` | `limit_strings_16385` |
| Functions | 8192 (the 8193rd is `E0203`; `main` counts) | `E0203` | `limit_functions` |
| Globals | 1024 | `E0203` | `limit_globals` |
| Structs and enums | 1024 | `E0203` | `limit_structs` |
| Struct fields and enum values in total | 8192 | `E0203` | `limit_fields`, `limit_enum_values` |
| Modules (files) of one program | 250, the main file included | `E0203` | `generated limit tests` (`modules_*`) |
| Imports of one program | 4095 | `E0203` | `generated limit tests` (`imports_*`) |
| Distinct type names | 1024 | `E0203` | `limit_type_names` |
| Type table (`TY_MAX`) | 4096 types | `E0203` | `limit_type_table` |
| Size of one type | 16 MiB (`TY_MAX_BYTES`) | `E0203` | `limit_array_size`, `limit_struct_size`, `limit_named_array_*` |
| Array length | 1 .. 65536 literal | `E0114` | – |
| Integer literal | at most `9223372036854775807`; `-9223372036854775808` accepted; `9223372036854775808` alone, after a binary `-`, or in `-( )` is rejected | `E0203` | `limit_int_literal_*` |
| Float literal digits | must fit in 64 bits (`99999999999999999999.5` fails) | `E0203` | `limit_float_digits` |
| Locals of one function (`FRAME_LOCAL_MAX`) | 32 MiB + 8 | `E0201` | `hard_big_frame_ok`, `limit_*` |
| Variables per function (`MAX_VARS`) | 8192 | `E0201` | `limit_locals_8193`, `frame_too_many_vars` |
| Compiler working memory (arena) | 128 MiB; between 60,000 and 65,000 `a = a + 1;` statements | `error[E0203] ... 128 MB working memory`, no source line, exit 1 | `generated limit tests` (`stmts_*`) |
| Program stack | 64 MiB (`/STACK:67108864`) | `astra: stack overflow`, exit 101 | `stack_overflow_*` |
| Live heap bytes | 1 GiB of requested size (table and `HeapAlloc` overhead not counted) | `astra: out of memory`, exit 101 | `heap_oom` |
| Compiler command line given to `cmd.exe /c` (`sys_runbuf`) | 8190 bytes | `error: toolchain command line too long` (tested at the boundary in Stage 3.7) | `cli reliability` |
| Command-line arguments after the program name | 64 | `error: too many arguments (max 64)`, exit 2 | `cli` (`args_*`) |
| Output base name / source path | 200 bytes before `.ast` / that of Windows, 32767 characters | exit 2; `build` and `run` also require `<name>.ast` | `cli` (`name_*`, `path_1000`), `tests/build/long_paths.ast` |
| Syntax errors | 20 | parser stops with a note; type errors are not capped | `cli` (`syntax_*`, `type_*`) |
| Lexer errors | 100 | lexer stops with a note | `source encoding` |
| Identifier length | 1000 bytes | `E0203` | `cli reliability` |

## 3. Classification of remaining limitations

### 3.1 Known and safely rejected

The compiler refuses the program, or the runtime stops it with a message and
exit code 101. No undefined behaviour follows.

* Everything in the limits table that ends in `E0200`, `E0201`, `E0203`, or a
  runtime message.
* `Void` or `AnyType` as a field, global, parameter, return, array element or
  pointee (`E0121` / `E0300`); `Void` locals are a syntax error. A struct that
  contains itself, also through an array (`E0118`).
* Returning, or storing in a global or through an outside pointer, a value that
  may hold the address of a local (`E0120`; conservative, `LIFETIME_ANALYSIS.md`).
  It also rejects some safe programs (marks are per variable and never
  cleared).
* Integer division or modulo by zero, array index out of bounds, null
  dereference, double delete, invalid delete (stack, global, interior or
  never-allocated address), out of memory, stack overflow: message on stderr,
  exit 101.
* Over-long literals, nesting, tables (section 2).
* A shift count outside 0..63: `E0125` for a literal, otherwise
  `astra: shift count out of range`, exit 101.
* An unknown escape (`E0126`).

### 3.2 Known but permitted

The program is accepted and runs; the result may be wrong or undefined.

* **Integer overflow wraps** (the defined rule): `+ - *`, negation and the
  compound forms; `min / -1 == min`, `min % -1 == 0`.
* **Use after `delete` is not detected.** A probe read a stale value
  (`2003582255440`) from freed memory and continued.
* **Stale pointer to a reused heap address** is treated as the new block; a
  `delete` through it frees the new block silently (from reading the runtime;
  not tested).
* **A late double delete may be reported as `invalid delete`** instead of
  `double delete` once more than 32768 deleted addresses have accumulated
  (still fatal).
* **Dangling pointers to locals** whose block has ended are not detected. A
  block that took an address keeps its slots, so the pointer does not alias
  another variable, but reading it still returns whatever the dead block left.
* **`rsi` and `rdi` are not preserved** by generated code (`rep movsb`); a
  generated function must not be used as a Win64 callback.
* **Leaks** are not detected.
* Sources of the same name share `build\<name>.exe`; a second one is refused
  while the first exists. Unknown `--flags` on `build`, `run`, `check` only
  warn.
* A non-`Void` function without a `return` on some path compiles and returns
  zero (`0`, `false`, `null`, `0.0`, zeroed aggregate). Since 2026-12-25 there is a warning, `W0002`.

### 3.3 Not yet investigated

* 8.3 short names, paths over `MAX_PATH`, global arrays over 2 GB, short file
  writes.
* Anything involving threads or signals: the runtime is single-threaded and
  nothing else is claimed.

### 3.4 Impossible to detect with the current architecture

These need information the compiler and runtime do not keep. They are not
planned work; they are the reason Astra cannot be called memory safe.

* **Use after free through any pointer.** Pointers are raw 8-byte addresses
  with no generation or tag, and `HeapFree` returns the memory to the process
  heap.
* **Distinguishing a stale pointer from a pointer to a new block at the same
  address.** The side table is keyed by address only.
* **Out-of-bounds through a pointer.** `&a[i]` yields a plain address; the
  bounds of `a` are not carried with it.
* **Precise lifetime of local addresses.** `E0120` is flow-insensitive and per
  variable; deciding whether a pointer outlives its block exactly needs a
  flow-sensitive points-to analysis over an IR, and there is no IR.
* **Leak detection and double-free detection across table forgetting** without
  keeping every freed address forever (unbounded table).

Non-ASCII file names are supported since Windows 10 1903 (`runtime/unicode.asm`,
`BUILDING.md`); full paths may have more than 259 characters.

## 4. What would change a classification

Moving an item between classes needs a new test that shows it, and a change to
this file in the same commit. Nothing in 3.2 to 3.4 is claimed solved.
