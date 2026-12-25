# Semantics audit (Stage 3.6)

Every row below was observed by compiling, assembling, linking and running
programs with the compiler at commit `2b25970`, or by reading the code where a
row says so. The **Observed** column is the original observation at `2b25970`;
the **Class** column is the current state, after commits `1cf3931`, `02a9fc4`,
`3d65718` and `7685929`. "was BUG" means incorrect behaviour at the audit,
"was SM" silent miscompilation (invalid or surprising input becoming wrong
output with no diagnostic).

Current classes: **Correctly implemented**, **Safely rejected** (refused at
compile time, or stopped at run time with a message), **Known and permitted**,
**Not yet investigated**, **Not reproducible**, **Unsupported by current
architecture**. Behaviour that was correct but undocumented at the audit is now
in `LANGUAGE_SPEC.md`.

This milestone does not complete Stage 3 and does not make Astra memory safe.

There is **no constant folding** of operators. The only compile-time evaluation
is the sign fold of a negated literal. `const`/`global` initialisers must be
literals (`E0300`), so compile-time and run-time arithmetic cannot differ
today. If folding is ever added it must reuse the rules below.

## Decided rules (this milestone)

| Area | Rule |
|---|---|
| `+ - *`, unary `-`, `++`, `--`, compound forms | A result that does not fit is a runtime panic: `astra: integer overflow`, exit 101 (since 2026-12-25; before that it wrapped). `std.math` has `wrapping_add`, `wrapping_sub`, `wrapping_mul`. |
| `/` and `%` | Truncating division, `%` takes the sign of the dividend. Divisor 0 is a runtime panic (exit 101). `min / -1` overflows, `min % -1 == 0`, never a hardware fault. |
| `<<` and `>>` (and `<<=` `>>=`) | Valid counts are 0..63. A literal count outside the range is a compile-time error. A variable count outside the range is a runtime panic `astra: shift count out of range`, exit 101. The result is never produced by hardware count masking. `>>` is an **arithmetic** shift. |
| Escapes in string and char literals | `\n \t \r \0 \\ \" \'`. Any other escape is a compile-time error. A `\` always consumes the following byte when the end of a literal is searched. |
| `-0.0` | Printed as `-0.0`. |
| Compiler limits | Each limit has an explicit documented value and a spanned diagnostic where a source position exists. No limit may fail with a crash or a wrong exit status. |
| Compiler CLI | A command line that does not fit the compiler's tables is an error (exit 2), never silently truncated. Output names derive from the real `.ast` suffix only. Paths handed to `nasm` and `link` are quoted. |

## Integer and arithmetic

| Case | Observed | Class |
|---|---|---|
| Literals `-9223372036854775808`, `9223372036854775807` | accepted | Correctly implemented |
| Literal `9223372036854775808` and larger | `E0203` | Safely rejected |
| `-min`, `- -9223372036854775808` | `astra: integer overflow`, exit 101 | Safely rejected |
| `max + 1`, `min - 1`, `max * 2`, `max * max`, `min * -1` | `astra: integer overflow`, exit 101 | Safely rejected |
| `++ -- += -= *= /=` past the limits | `astra: integer overflow`, exit 101 | Safely rejected |
| `-7 % 3`, `7 % -3`, `-7 / 2`, `7 / -2` | -1, 1, -3, -3 | Correctly implemented |
| `min / -1`, `min % -1` | `astra: integer overflow`; 0 (codegen special-cases -1) | Correctly implemented |
| `/ 0`, `% 0`, `/= 0` | `astra: division by zero`, exit 101 | Safely rejected |
| `1 << 0`, `1 << 63` | 1, min | Correctly implemented |
| `1 << 64`, `1 << 65`, `1 >> 64`, `1 <<= 64` | 1, 2, 1, 1 (hardware masking) | Safely rejected (was SM); fixed in `1cf3931`: literal count `E0125`, otherwise a runtime panic |
| `1 << -1`, `5 >> -1`, `min >> 64` | min, 0, min | Safely rejected (was SM); fixed in `1cf3931` |
| `>>` of negatives (`-8 >> 1`) | -4 (`sar`) | Correctly implemented |
| `~0`, `~min` | -1, max | Correctly implemented |
| `%=` | syntax error `E0100` | Safely rejected |
| Mixed `Int`/`Float` binary operators and comparisons | accepted, `Int` widens (`1 == 1.0` is true) | Correctly implemented |
| Local `const` initialiser | an ordinary run-time expression, checked like any other | Correctly implemented |

## Float

| Case | Observed | Class |
|---|---|---|
| `1.0/0.0`, `-1.0/0.0`, `0.0/0.0` | `inf`, `-inf`, `nan` | Correctly implemented |
| NaN `==`, `<`, `>`, `<=`, `>=` | false; `!=` true | Correctly implemented |
| `inf + -inf`, `inf * 0.0` | `nan` | Correctly implemented |
| `-0.0 == 0.0`, `-0.0 < 0.0` | true, false | Correctly implemented |
| Printing `-0.0` | `0.0`, but `1.0 / -0.0` is `-inf` | Correctly implemented (was BUG); fixed in `3d65718` |
| `Float % Float` | `E0101` with the message "expected Float, found Float" | Safely rejected; message fixed in `3d65718` ("operator % is not defined for Float") |
| Float to Int | no conversion, `E0101` | Safely rejected |
| Int to Float of INT64_MAX / MIN | `9.223372e+18` / `-9.223372e+18` | Correctly implemented |
| Denormals, underflow to 0, overflow to inf | correct | Correctly implemented |
| Literals `.5`, `5.`, `1e308`, `1_000`, `0x1F`, `0b101` | `E0100` | Safely rejected |
| Leading zeros `007` | decimal 7 | Correctly implemented |
| Scientific print `1.0e+15`, `1.0e-5` | correct | Correctly implemented |

## Char, Bool, String

| Case | Observed | Class |
|---|---|---|
| `Char ==`, `!=`; `Bool ==`, `!=` | work | Correctly implemented |
| `Char <`, Char vs Int, `Bool` arithmetic, `Bool b = 1` | `E0101` | Safely rejected |
| `Char` literals `''`, `'ab'`, `'é'`, `'\x41'` | `E0002` | Safely rejected |
| Printing `'\0'` | raw NUL byte | Correctly implemented |
| String with embedded NUL | length-prefixed, compares correctly | Correctly implemented |
| `"x\"` (closing quote after a backslash) | closing quote consumed as the escape target: prints `x"` and the string never ends where the source says | Safely rejected (was SM); fixed in `3d65718`: `E0002` |
| `"a\qb"`, `'\q'` | unknown escape accepted, backslash dropped | Safely rejected (was BUG); fixed in `3d65718`: `E0126` |
| Raw newline in a string | `E0002` | Safely rejected |
| 70000-character string literal | accepted | Correctly implemented |

## Arrays and pointers

| Case | Observed | Class |
|---|---|---|
| Literal index out of range (`a[4]`, `a[-1]`) | `E0114` at compile time | Safely rejected |
| Variable index `-1`, `== length`, `INT_MAX`, `INT_MIN` | `astra: index out of bounds`, exit 101 | Correctly implemented |
| Constant expression index (`a[2+2]`) | run-time check, not compile-time | Correctly implemented |
| Multi-dimensional, global, `a[i]++`, `a[i] += 1` | checked | Correctly implemented |
| Null dereference (read and write), `delete null` | exit 101 / ok | Safely rejected |
| Double delete, delete of `&local` | exit 101 | Safely rejected |
| Pointer equality (`&x == &x`, `&a[0] == &a[1]`, `p == null`) | correct | Correctly implemented |
| `null == null`, pointer vs Int, `Ptr[Int]` vs `Ptr[Float]` | `E0122`, `E0115` | Safely rejected |
| Use after `delete` | exit 101 (since 2026-12-25) | Safely rejected |

## Compiler capacity and CLI

| Case | Observed | Class |
|---|---|---|
| Flat chain of N binary operators | 445 terms build and run, 446 to 997 pass sema and fail in codegen with an unspanned `E0203` "expression or call nesting is too deep"; no out-of-bounds write found | Correctly implemented up to the tree depth limit, spanned `E0203` beyond; fixed in `02a9fc4` (997 terms build; a temporary overflow is also spanned, and `check` runs codegen) |
| Right-nested expressions, nested calls | parser limit 200 / call limit 64, spanned `E0203` | Safely rejected |
| Arena (128 MiB, committed up front) | `check` stops with `E0203` at about 1.05 MB of statement-heavy source, exit 1 | Correctly implemented |
| Arena exhaustion in `build` at 62,500 to 85,000 statements | correct message, then **exit 139 (crash)** instead of exit 1; no `.exe`, no corruption | Safely rejected (was BUG); fixed in `02a9fc4`: exit 1. About 60,000 `a = a + 1;` statements (0.72 MB) fit, 65,000 do not |
| Compiler `argv`: `sys_args` stops at 64 tokens | tokens past 64 are dropped silently; a file name or `--release` past slot 64 is lost | Safely rejected (was SM); fixed in `7685929`: more than 64 arguments is exit 2 |
| Output base name | `derive_base` truncates to 200 and always removes the last 4 bytes, so distinct names can map to one `.exe`, and a name without `.ast` loses characters | Safely rejected (was SM); fixed in `7685929`: only `.ast` is stripped, `build`/`run` require it, a base name over 200 bytes is exit 2 |
| `copy_cstr` clamps a path to 1000 bytes | silent (the OS refuses such paths first) | Safely rejected (was BUG); fixed in `7685929`: a path over 1000 bytes is exit 2 |
| File name with a space | `check` works, `build` fails because `nasm`/`link` paths are not quoted | Correctly implemented (was BUG); fixed in `7685929` |
| Non-ASCII file name | ANSI APIs only, name mangled, clean "cannot read source file" | Correctly implemented (was unsupported); fixed after Stage 15 |
| Unknown `--flags` | silently ignored | Known and permitted |
| Astra programs have no `argv` | no runtime argument API exists | Unsupported by current architecture |
| Parser error cap | at 20 errors the parser jumps to end of input, summary says 22, no notice that parsing stopped | Safely rejected (was BUG); fixed in `7685929`: prints "parsing stopped after 20 syntax errors" |
| Sema and lexer errors | uncapped (tested to 200); a limit error such as `E0203` string-literal limit hides the others | Known and permitted |
| Rendering: 100000-character line, 5000-character identifier, CRLF | truncated at about 405 characters, no overflow | Correctly implemented |
| Tabs in a source line | caret line pads with spaces, so carets drift | Correctly implemented (was known and permitted): the caret line repeats the tabs |

## Unresolved items

This table records Stage 3.6. Stages 3.7 and 3.8 changed several rows; the
current list is in `ARCHITECTURE_REVIEW_STAGE3_9.md`.

| Item | Class |
|---|---|
| Pointers to a variable whose block has ended | Correctly implemented since December 2026: the variable lives for as long as it is pointed to (`LIFETIME_ANALYSIS.md`) |
| Unknown `--flags` ignored | Known and permitted |
| The same file name in different directories writes the same `build\<name>.exe` | Known and permitted |
| Non-ASCII file names (ANSI Win32 APIs) | Correctly implemented since Stage 15 (a manifest makes them UTF-8) |
| No program arguments (`argv`) for Astra programs | Unsupported by current architecture |
| Compiler arena of 128 MiB | Safely rejected |
| Tab characters shift the caret | Correctly implemented (`tests/diagnostics/tab_caret.ast`) |
| Sema and lexer errors are uncapped; a limit error hides later ones | Known and permitted |
| Build commands over 8190 bytes (message exists in `mem.asm`) | Not yet investigated |
| Non-ASCII bytes in source beyond the lexer tests | Not yet investigated |
| An invalid standard handle at run time | Not yet investigated |

No item is currently classed Not reproducible.

## Implementation order (completed)

1. Shifts and the documented integer rules (sema, codegen, runtime).
2. Compiler limits: temporaries, arena exit status.
3. Lexer escapes, `-0.0`, operator diagnostic wording.
4. CLI and diagnostic cap.
5. Regression suite and documentation of verified behaviour.

Steps 1 to 4 are commits `1cf3931`, `02a9fc4`, `3d65718`, `7685929`, each with
its tests.
