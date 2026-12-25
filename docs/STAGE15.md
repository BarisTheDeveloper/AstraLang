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
| 8 | methods on structs, `p.x` through a pointer | done |
| 9 | generics, growable lists of any type | done |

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

## 8. Methods

A method is a function with a name that no source can write: `Point.move`, in module 2
`Point.move@2`. The parser makes it (`parse_method`; `ps_owner` in `parse_fn`) and puts it
behind its struct in the list of declarations, so everything that goes over the functions finds
it there: both backends, the optimizer, inlining, incremental builds. `self` is a first
parameter of type `Ptr[Point]`, and the parser writes `*self` wherever the source has `self`.

A call `a.f(b)` is `N_METHOD` in the self-hosted compiler and an `N_CALL` of an `N_MEMBER` in the
seed until it is checked. `check_method`, `sm_method` look at what is in front of the dot, find the function
and make an ordinary call of it with the address of `a` as its first argument, which is marked
as checked. Nothing behind the type checker knows of methods. For `p.x` with a pointer p the
checker puts the `*` into the tree.

With several modules, names are bound just before an expression is checked, and `m.f()` can be
a function of module m or a method of a variable m. The variables in scope are known then, so
`sm_has_method`, `on_variable` decide it by the type of the variable.

The lifetime analysis (`docs/LIFETIME_ANALYSIS.md`) sees `&a` handed to a function, as if it
were written, and `&` of the result of a call counts as the address of a local. It does
not tell the address of `a` from what a method reads through it, so for a local `a` a method
that returns a pointer out of it cannot be returned further (`E0120`).

For incremental builds the body of a method is left out of the interface of its module, like
that of a function, unless it may be copied into its callers.

The language server gets the place of a method's name from `note_method` in `05_host.ast`.

## 9. Generics

A generic is not compiled; its uses are. The parser finds the generics by looking at the tokens
`struct Name [` and `process name [` before it reads anything (`GENS`, `gn_recs`). Where it meets
`List[Int]` it makes a name that no source can write, `List#Int~`, with `?` between several
types and the module behind it as always (`List#Int~@2`), and notes that this instance is
wanted. After the rest of the program it reads the tokens of the declaration once more for every
instance, with `T` standing for `Int` and the struct named like the instance, until nothing new is
asked for (`parse_instances`; `compiler/generic.asm`, `selfhost/32_generics.ast`). From then on
an instance is an ordinary struct or function: the type checker, both backends, the
optimizer and the incremental build know nothing of generics. Messages show `List[Int]` for
the name (`mod_shown`, `shown_name`).

The declaration itself is read once with `T` as the type of something already reported, so
everything that does not depend on `T` is checked even if nothing uses it. No code is made of it.
The functions of instances are checked only when something that is checked calls them, in rounds
until nothing new turns up (`FL_USED`, `FL_CHECKED`; `FN_CALLED`, `FN_CHECKED`). So `find` with its
`==` may stand in `List[T]`, and only `List[Point].find` is an error. What was never
checked is emptied, because later passes go over the whole tree.

`x[i]` on a struct becomes `*x.at(i)` in the type checker (`at_method`, `sm_at_method`), before
anything else looks at it, and `for each` over one the loop with `len` and `at`.

The library needed one thing the language could not say: memory for a number of `T`s.
`__mem_new[T]` and `__mem_at[T]` are declared as generics without a body, and all their
instances are the same function of the runtime; `__words[T]()` is a number.

The address rule had to learn more (`docs/LIFETIME_ANALYSIS.md`): with lists, pointers go into and
come out of memory behind a parameter all the time.

Limits that were too low for this went up: 1024 structs and enums, 8192 fields and enum values
together, 1024 names of types, 4096 types, 8192 functions, 16384 pieces of text
(`docs/ABI_HARDENING.md`).

For errors that everyone makes once there are new messages: a `#use` that is missing in front of
`collections.List[Int]`, and types in brackets behind a name that is no generic. One
mistake in a type gives one error now.

In the language server a generic and its instances are one symbol, because they are read from
the same tokens (`name_sym` in `lsp/96_analyze.ast`): hover, references and rename go from
any use to the declaration and to all other uses. The names shown are those of the source,
`process push(self, T value)`; for a variable or a field behind a dot the types filled in count.

## Outside

Not part of it: classes, async, a debugger. With part 9 the stage is complete.

Done just before it: the warning `W0002` for a missing return, and `std.sys`.
