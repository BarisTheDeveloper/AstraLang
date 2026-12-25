# Stage 15: everyday conveniences

What makes ordinary programs short to write. Every part goes into both compilers, with
the same diagnostics, and is tested, documented and pushed on its own.

| | Part | State |
|---|---|---|
| 1 | `+` and `+=` join text with text, numbers, `Bool` and `Char` | done |
| 1b | `"Hello ${name}"`: values inside text | open |
| 2 | `io.println(a, b)`: several values | open |
| 3 | `let x = 5;`: the type comes from the value | open |
| 4 | array literals: `Int[3] a = [1, 2, 3];` | open |
| 5 | more than 4 parameters | open |
| 6 | `for each` | open |
| 7 | enums and `switch` | open |
| 8 | methods on structs | open |
| 9 | generics, growable lists of any type | open |

## 1. Joining text

`LANGUAGE_SPEC.md` section 6 has the rules. The type checker turns `a + b` into a call of
the runtime (`__concat`, after `__text_int`, `__fmt_float`, `__text_bool` or `__text_char`
for a side that is no text) and `s += x` into `s = __append(x, s)`, which keeps the order
of evaluation of `+=`. The passes behind it, both backends, the optimizer and the
incremental build, see ordinary calls. The declarations are made on first use
(`text_fn()` in `selfhost/40_sema.ast`, `sm_text_fn` in `compiler/sema.asm`), under names
that no source can contain; a program without `+` on text is compiled as before. With
`--ast` a chain ends at about 110 operands (`E0203`, the 444 temporaries of that backend).

## Outside

Not part of it: classes, async, a debugger.

Done just before it: the warning `W0002` for a missing return, and `std.sys`.
