# Semantics audit (Stage 3.6)

Every row below was observed by compiling, assembling, linking and running
programs with the compiler at commit `2b25970`, or by reading the code where a
row says so. Classes: **C+D** correct and documented, **C-U** correct but
undocumented, **BUG** incorrect behaviour, **SM** silent miscompilation (invalid
or surprising input becomes wrong output with no diagnostic), **NI** not
investigated or not reproducible.

There is **no constant folding** of operators. The only compile-time evaluation
is the sign fold of a negated literal. `const`/`global` initialisers must be
literals (`E0300`), so compile-time and run-time arithmetic cannot differ
today. If folding is ever added it must reuse the rules below.

## Decided rules (this milestone)

| Area | Rule |
|---|---|
| `+ - *`, unary `-`, `++`, `--`, compound forms | **Two's-complement wrapping**, defined and CPU independent. `-min == min`, `max + 1 == min`. Not checked, because checking needs `jo` after every operation. |
| `/` and `%` | Truncating division, `%` takes the sign of the dividend. Divisor 0 is a runtime panic (exit 101). `min / -1 == min` (the wrapped result) and `min % -1 == 0`, never a hardware fault. |
| `<<` and `>>` (and `<<=` `>>=`) | Valid counts are 0..63. A literal count outside the range is a compile-time error. A variable count outside the range is a runtime panic `astra: shift count out of range`, exit 101. The result is never produced by hardware count masking. `>>` is an **arithmetic** shift. |
| Escapes in string and char literals | `\n \t \r \0 \\ \" \'`. Any other escape is a compile-time error. A `\` always consumes the following byte when the end of a literal is searched. |
| `-0.0` | Printed as `-0.0`. |
| Compiler limits | Each limit has an explicit documented value and a spanned diagnostic where a source position exists. No limit may fail with a crash or a wrong exit status. |
| Compiler CLI | A command line that does not fit the compiler's tables is an error (exit 2), never silently truncated. Output names derive from the real `.ast` suffix only. Paths handed to `nasm` and `link` are quoted. |

## Integer and arithmetic

| Case | Observed | Class |
|---|---|---|
| Literals `-9223372036854775808`, `9223372036854775807` | accepted | C+D |
| Literal `9223372036854775808` and larger | `E0203` | C+D |
| `-min`, `- -9223372036854775808` | min (wraps) | C+D, rule now explicit |
| `max + 1`, `min - 1`, `max * 2`, `max * max`, `min * -1` | min, max, -2, 1, min | C+D, rule now explicit |
| `++ -- += -= *=` at the limits | wrap | C+D |
| `-7 % 3`, `7 % -3`, `-7 / 2`, `7 / -2` | -1, 1, -3, -3 | C+D |
| `min / -1`, `min % -1` | min, 0, no fault (codegen special-cases -1) | C-U |
| `/ 0`, `% 0`, `/= 0` | `astra: division by zero`, exit 101 | C+D |
| `1 << 0`, `1 << 63` | 1, min | correct |
| `1 << 64`, `1 << 65`, `1 >> 64`, `1 <<= 64` | 1, 2, 1, 1 (hardware masking) | **SM** |
| `1 << -1`, `5 >> -1`, `min >> 64` | min, 0, min | **SM** |
| `>>` of negatives (`-8 >> 1`) | -4 (`sar`) | C-U |
| `~0`, `~min` | -1, max | C-U |
| `%=` | syntax error `E0100` | C-U |
| Mixed `Int`/`Float` binary operators and comparisons | accepted, `Int` widens (`1 == 1.0` is true) | C-U; the old spec text "mixed types are E0101" was wrong for operators |
| Local `const` initialiser | an ordinary run-time expression, wraps like any other | C-U |

## Float

| Case | Observed | Class |
|---|---|---|
| `1.0/0.0`, `-1.0/0.0`, `0.0/0.0` | `inf`, `-inf`, `nan` | C+D |
| NaN `==`, `<`, `>`, `<=`, `>=` | false; `!=` true | C-U |
| `inf + -inf`, `inf * 0.0` | `nan` | C-U |
| `-0.0 == 0.0`, `-0.0 < 0.0` | true, false | C-U |
| Printing `-0.0` | `0.0`, but `1.0 / -0.0` is `-inf` | **BUG** (sign lost in the printer) |
| `Float % Float` | `E0101` with the message "expected Float, found Float" | safely rejected, **misleading text** |
| Float to Int | no conversion, `E0101` | safely rejected |
| Int to Float of INT64_MAX / MIN | `9.223372e+18` / `-9.223372e+18` | C-U |
| Denormals, underflow to 0, overflow to inf | correct | C-U |
| Literals `.5`, `5.`, `1e308`, `1_000`, `0x1F`, `0b101` | `E0100` | safely rejected |
| Leading zeros `007` | decimal 7 | C-U |
| Scientific print `1.0e+15`, `1.0e-5` | correct | C+D |

## Char, Bool, String

| Case | Observed | Class |
|---|---|---|
| `Char ==`, `!=`; `Bool ==`, `!=` | work | C+D |
| `Char <`, Char vs Int, `Bool` arithmetic, `Bool b = 1` | `E0101` | safely rejected |
| `Char` literals `''`, `'ab'`, `'é'`, `'\x41'` | `E0002` | safely rejected |
| Printing `'\0'` | raw NUL byte | C-U |
| String with embedded NUL | length-prefixed, compares correctly | C-U |
| `"x\"` (closing quote after a backslash) | closing quote consumed as the escape target: prints `x"` and the string never ends where the source says | **SM** (lexer `.str_scan` ignores the backslash) |
| `"a\qb"`, `'\q'` | unknown escape accepted, backslash dropped | **BUG** |
| Raw newline in a string | `E0002` | safely rejected |
| 70000-character string literal | accepted | C-U |

## Arrays and pointers

| Case | Observed | Class |
|---|---|---|
| Literal index out of range (`a[4]`, `a[-1]`) | `E0114` at compile time | C+D |
| Variable index `-1`, `== length`, `INT_MAX`, `INT_MIN`, index from overflowing arithmetic | `astra: index out of bounds`, exit 101 | C+D (overflow wraps first, then the wrapped value is checked) |
| Constant expression index (`a[2+2]`) | run-time check, not compile-time | C-U |
| Multi-dimensional, global, `a[i]++`, `a[i] += 1` | checked | correct |
| Null dereference (read and write), `delete null` | exit 101 / ok | C+D |
| Double delete, delete of `&local` | exit 101 | C+D |
| Pointer equality (`&x == &x`, `&a[0] == &a[1]`, `p == null`) | correct | C-U |
| `null == null`, pointer vs Int, `Ptr[Int]` vs `Ptr[Float]` | `E0122`, `E0115` | safely rejected |
| Use after `delete` | not detected | known and permitted |

## Compiler capacity and CLI

| Case | Observed | Class |
|---|---|---|
| Flat chain of N binary operators | 445 terms build and run, 446 to 997 pass sema and fail in codegen with an unspanned `E0203` "expression or call nesting is too deep"; no out-of-bounds write found | safely rejected, **poor diagnostic**, limit not enforced before codegen |
| Right-nested expressions, nested calls | parser limit 200 / call limit 64, spanned `E0203` | C+D |
| Arena (128 MiB, committed up front) | `check` stops with `E0203` at about 1.05 MB of statement-heavy source, exit 1 | correct |
| Arena exhaustion in `build` at 62,500 to 85,000 statements | correct message, then **exit 139 (crash)** instead of exit 1; no `.exe`, no corruption | **BUG** |
| Compiler `argv`: `sys_args` stops at 64 tokens | tokens past 64 are dropped silently; a file name or `--release` past slot 64 is lost | **SM** |
| Output base name | `derive_base` truncates to 200 and always removes the last 4 bytes, so distinct names can map to one `.exe`, and a name without `.ast` loses characters | **SM** |
| `copy_cstr` clamps a path to 1000 bytes | silent (the OS refuses such paths first) | **BUG** (latent) |
| File name with a space | `check` works, `build` fails because `nasm`/`link` paths are not quoted | **BUG** |
| Non-ASCII file name | ANSI APIs only, name mangled, clean "cannot read source file" | safely rejected; unsupported by the current architecture |
| Unknown `--flags` | silently ignored | known and permitted |
| Astra programs have no `argv` | no runtime argument API exists | not applicable |
| Parser error cap | at 20 errors the parser jumps to end of input, summary says 22, no notice that parsing stopped | **BUG** (silent) |
| Sema and lexer errors | uncapped (tested to 200); a limit error such as `E0203` string-literal limit hides the others | C-U |
| Rendering: 100000-character line, 5000-character identifier, CRLF | truncated at about 405 characters, no overflow | correct |
| Tabs in a source line | caret line pads with spaces, so carets drift | cosmetic |

## Implementation order

1. Shifts and the documented integer rules (sema, codegen, runtime).
2. Compiler limits: temporaries, arena exit status.
3. Lexer escapes, `-0.0`, operator diagnostic wording.
4. CLI and diagnostic cap.
5. Regression suite and documentation of verified behaviour.
