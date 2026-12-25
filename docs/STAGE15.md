# Stage 15: everyday conveniences

What makes ordinary programs short to write. Every part goes into both compilers, with
the same diagnostics, and is tested, documented and pushed on its own.

| | Part | State |
|---|---|---|
| 1 | `+` and `+=` join text with text, numbers, `Bool` and `Char` | done |
| 1b | `"Hello ${name}"`: values inside text | done |
| 2 | `io.println(a, b)`: several values | done |
| 3 | `let x = 5;`: the type comes from the value | done |
| 4 | array literals: `Int[3] a = [1, 2, 3];` | done |
| 5 | more than 4 parameters | done |
| 6 | `for each` | done |
| 7 | enums and `switch` | done |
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

## 1b. Values inside text

The lexer gives the text in pieces, `"a ${`, `} b ${` and `} c"` (`TT_TOPEN`, `TT_TMID`,
`TT_TCLOSE`; `T_TOPEN` ... in `selfhost/10_lexer.ast`), with the ordinary tokens of the values
between them. It counts the braces inside a value, so the `}` that ends it is found also
behind a text of its own. The parser (`ps_template`, `parse_text`) makes the same tree as for
`+`; nothing behind it is new, apart from the message for a value that cannot be printed.
The formatter and the language server work on the same tokens, so names in `${}` have
completion, hover and references. `astra fmt` takes the spaces out: `${ a }` is `${a}`.

## 2. Several values

The type checker joins the values with `__spaced(a, b)` of the runtime, "a, a space, b", and
the print functions behind it still have one argument.

## 3. `let`

The parser marks the declaration (`FL_LET`, `F_LET`); the type checker checks the value
first and takes its type, for a global that of the literal, before anything else asks for
it. Nothing behind the type checker knows of it. Without a type behind `const` and `global`
is the same thing: a name directly in front of `=`.

## 4. `[a, b, c]`

One new node (`N_ARRAY`) with its values where a call has its arguments, so most passes
treat it as they treat a call: it has a block of its own in the frame, which dies with the
statement, and its value is the address of that block. `sm_check_as`, `check_as` hand the
type wanted down to it; nothing else looks at that. For a global the values are folded to
literals and written into `.data`, in the IR of the seed as constants that follow each other.

## 5. Sixteen parameters

The first four are passed as before, so nothing that existed got slower. The others go to
the stack above the shadow space, where Win64 has them too (`docs/FUNCTION_ABI.md`), and
the caller's frame has the room from the start. The self-hosted compiler reads such a
parameter into the register its variable got, or into its slot; a call with one is never
turned into a jump, and a function that has one always has a frame. The lifetime analysis
puts parameters 0, 4, 8 ... into one group (`docs/LIFETIME_ANALYSIS.md`).

## 6. `for each`

The parser makes an `N_FOR` with the parts in it (`parse_each`), and the type checker
(`check_each`) puts an ordinary loop in its place before anything behind it looks:

```
{ Int k = 0;  for (; k < 3; k++) { let x = xs[k];  Int i = k;  ... } }
```

The variables it needs are called `_@0`, `_@1`, which no source can contain. Indices and
pointers in the place behind `in` go into such variables first, so they are evaluated once;
a `String` is kept in one, and its `Char`s come from `__len` and `__at` of the runtime. The
declarations carry `FL_EACH` (`F_EACH`): names in their values are bound already, and they
may be copies of an array. The loop costs what the written one does.

Found on the way: with `--ast`, `return;` in `main` left the exit code to chance.

## 7. Enums and `switch`

An enum is an entry of the struct table: its values are its "fields", with the number where a
field has its offset. The type checker makes an integer literal out of `Color.Red` that
remembers its enum (`enum_value`, `sm_enum_value`). When it is done every enum type becomes
`Int` in all the tables (`erase_enums`, `sm_erase`), so nothing behind the checker, neither
backend, knows of enums. The parser also makes a function `Color.text` for each enum (no
source can name it), which `println`, `+` and `${}` call; it is compiled only where it is used.

`switch` becomes a chain in the type checker (`check_switch`):

```
{ let s = value;  if (s == 1 || s == 2) { ... } else if (s == 3) { ... } else { ... } }
```

The value is in a variable `_@0` as for `for each`. The last `if` of a switch over an enum
without `default` is marked: no value is left, so the function needs no `return` behind it.
There is no jump table; many cases are compared one after the other. Since they are one tree,
a switch has at most about 990 values in its cases (`E0203`).

The limit for fields went from 256 to 1024, shared by structs and enums.

## Outside

Not part of it: classes, async, a debugger.

Done just before it: the warning `W0002` for a missing return, and `std.sys`.
