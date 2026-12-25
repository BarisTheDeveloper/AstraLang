# Stage 15: everyday conveniences

What makes ordinary programs short to write. Every part goes into both compilers, with
the same diagnostics, and is tested, documented and pushed on its own.

| | Part | State |
|---|---|---|
| 1 | `+` and `+=` join text with text, numbers, `Bool` and `Char` | open |
| 2 | `io.println(a, b)`: several values | open |
| 3 | `let x = 5;`: the type comes from the value | open |
| 4 | array literals: `Int[3] a = [1, 2, 3];` | open |
| 5 | more than 4 parameters | open |
| 6 | `for each` | open |
| 7 | enums and `switch` | open |
| 8 | methods on structs | open |
| 9 | generics, growable lists of any type | open |

Not part of it: classes, async, a debugger.

Done just before it: the warning `W0002` for a missing return, and `std.sys`.
