# Astra Language Specification (implemented subset)

Status: **stage 3.6 (semantics and edge cases); Stage 3 is not finished**. This document describes exactly what the current compiler
accepts and rejects. Anything not listed here is not implemented, and the
compiler reports `E0300` rather than silently ignoring it.

---

## 1. Source files

* Extension: `.ast` (`build` and `run` require it; `check` does not).
* Encoding: UTF-8 source bytes; string literals are byte strings (no
  normalisation, no validation yet). A UTF-8 byte order mark is skipped; a
  UTF-16 one is rejected with a single `E0001`. Identifiers are ASCII, at
  most 1000 bytes (`E0203`).
* Lines end at LF, CRLF or a lone CR.
* Diagnostic columns count UTF-8 characters (`astra tokens` prints byte
  columns). Lexing stops after 100 lexer errors.
* Comments: `// line` and `/* block */`.
* Statements end with `;`.
* Blocks use `{ }`.
* The entry point is `process main()`.

### Literals

* String and char literals accept exactly the escapes `\n \t \r \0 \\ \" \' \$`.
  Any other escape is `E0126`. A `\` always consumes the next byte, so `"x\"` is
  unterminated (`E0002`). A raw LF or CR in a literal is `E0002`.
* A `Char` literal is exactly one byte (`''`, `'ab'`, `'é'` are `E0002`).
  Printing `'\0'` writes a NUL byte. A `String` may contain NUL bytes; it is
  length-prefixed.
* Integer literals are decimal (leading zeros allowed: `007` is 7). `.5`, `5.`,
  `1_000`, `0x1F` and `0b101` are syntax errors.

---

## 2. Types

| Type | Meaning | Representation |
|------|---------|----------------|
| `Int` | signed 64-bit integer | rax / frame slot |
| `Float` | IEEE-754 binary64 | xmm0 / frame slot |
| `Bool` | boolean | rax, 0 or 1 |
| `String` | UTF-8 byte string | pointer to `{len: i64, bytes...}` |
| `Char` | single byte (ASCII range today) | rax |
| `Void` | no value | – |
| `Ptr[T]` | address of a `T`, or `null` | rax / frame slot, 8 bytes |

A `String` that was never assigned reads as `""`.

`AnyType` is reserved but **not implemented**; using it as the type of a
variable, parameter, return value, struct field or array element reports
`E0300`. `Void` is not a value type: as a parameter type, struct field, global
or pointee it reports `E0121`; a local declared `Void x;` is a syntax error
(`E0100`). A function can still return `Void`. A struct that contains itself,
directly or through an array, is `E0118`. A type larger than 16 MiB is
rejected. Limits and the classification of known gaps: `ABI_HARDENING.md`.

### Implicit conversions

Two conversions exist. A value of an enum is an `Int` where one is wanted (section 3d).
And `Int` → `Float` (widening) on initialisation,
assignment, argument passing and return. It is emitted as `cvtsi2sd` and is
explicit in the generated code. No narrowing conversion exists.

---

## 3. Declarations

```astra
Int age = 15;
Float speed = 2.5;
Bool active = true;
String name = "Astra";
Char letter = 'A';

const Int MAX_PLAYERS = 100;      // may not be reassigned
global Int counter = 0;           // static storage
```

* **`let x = 5;`** gives the variable the type of its value, here `Int`; it has that type
  for good. It stands wherever a type may: locally, in `for (let i = 0; ...)`, at the top
  level. Behind `const` and `global` the word may be left out: `const LIMIT = 10;`,
  `global count = 0;`. A value is needed (`E0100`); it cannot be `null` (`E0122`), for a
  global it is a literal, and an array comes from a function call or a list of values
  only (`E0300`).
  `let` is no keyword, so a variable may be called `let`; a struct cannot be used under
  that name.
* A declaration without an initialiser zero-initialises the storage.
* `const` is enforced by the type checker (`E0104`).
* `global` allocates static storage, as does any top-level declaration. The
  initialiser must be a literal, optionally negated, or a list of
  literals (section 3b). A struct global takes no initialiser.
* At most one visibility modifier (`pub`, `priv`, `prot`) may precede a global,
  constant, function or struct. `pub` lets modules that import this one use the
  declaration; without it, or with `priv` or `prot`, only this file can
  (section 8, `GLOBALS_AND_VISIBILITY.md`).

---

## 3a. Structs

```astra
struct Point { Int x; Int y; }

Point a;
a.x = 1;
Point b = a;          // copies the value
b = a;                // so does assignment
```

Fields may be primitives, other structs or arrays. A struct cannot contain
itself (`E0118`). Structs are passed to and returned from functions by value
(section 4). They cannot be printed or compared.

### Methods

```astra
struct Point {
    Int x;
    Int y;

    process make(Int x, Int y) -> Point {       // without `self`: Point.make(1, 2)
        Point p;
        p.x = x;
        p.y = y;
        return p;
    }
    process move(self, Int dx) { self.x += dx; }
    process show(self) -> String { return "(${self.x}, ${self.y})"; }
}

Point p = Point.make(1, 2);
p.move(10);
io.println(p.show());                           // (11, 2)
```

* A function between the braces of a struct is a method of it. They may stand before,
  behind and between the fields; a struct needs at least one field.
* With **`self`** as its first parameter, written without a type, it is called on a value:
  `p.move(10)`. In it `self` is that value itself, not a copy: `self.x += dx;` changes `p`,
  `self = other;` replaces it, and `&self` is its address. Fields and other methods are
  reached only through `self`.
* Without `self` it is called on the struct: `Point.make(1, 2)`, for one of another module
  `geo.Point.make(1, 2)`.
* What is in front of the dot may be anything of that struct type: a variable, a field, an
  element, `*q`, the result of a call (`p.plus(q).show()`; a method that changes it changes a
  value nobody sees), or a pointer to one: `q.move(1)` is `(*q).move(1)`, and stops the program
  when `q` is null. It is evaluated once, before the arguments. A constant has no methods
  with `self` (`E0104`), because they could change it.
* `pub`, `priv` and `prot` may stand in front of `process`. Only a method with `pub` can be
  called from another module, and only if the struct is `pub` too (`E0128`). Fields have no
  visibility of their own.
* A method cannot have the name of a field (`E0117`) or of another method of its struct
  (`E0105`). Other structs and functions can have methods and functions of that name.
* `self` is an ordinary name everywhere else. It counts as one of the 16 parameters.
* A method that is missing, or is called in the wrong one of the two ways, is `E0103`.
* There is no inheritance, and a method cannot be used as a value.

## 3b. Fixed-size arrays

```astra
Int[4] xs;
Int[2][3] grid;       // 2 rows of 3: grid[1][2] is the last element
Point[8] points;
xs[0] = 7;
```

* The length is an integer literal from 1 to 65536 and is part of the type.
  Storage is inline and zero-initialised. One array or struct type may be at
  most 16 MiB. The locals of one function may take up to 32 MiB of frame, and
  at most 8192 variables (`E0201`); globals are not limited by this.
* An index must be an `Int` (`E0114`). A literal index outside the array,
  negated literals included, is a compile-time error (`E0114`). Any other bad
  index, including a constant expression such as `a[2+2]` on a 4-element array,
  stops the program with `astra: index out of bounds` and exit code 101. Each
  dimension of a multi-dimensional array is checked.
* Arrays are values, like structs: `Int[3] b = a;` and `a = b;` copy all of
  them, and functions take and return them by value (section 4). An assignment
  is also a value: in `a = b = f()` both get the result. There is no comparison
  and no arithmetic of whole arrays (`E0101`, `E0119`).
* **`[a, b, c]`** is an array of these values. It may stand wherever a value of
  its type may: `Int[3] a = [1, 2, 3];`, `let m = [[1, 2], [3, 4]];`, `f([1, 2])`,
  `return [x, y];`, `[10, 20, 30][i]`. A comma behind the last value is allowed;
  an empty list is not (`E0100`), and 65536 values are the most (`E0203`).
  The number of values is the length: `Int[3] a = [1, 2];` is `E0101`. The element
  type is the one wanted (`Float[2] f = [1, 2];`); where none is, that of the
  first value, `Float` if there are also Ints, a pointer if there are also nulls.
  Values are evaluated from left to right, all of them before the array is stored,
  so `a = [a[1], a[0]];` swaps. In a global every value is a literal, and the
  table is in the executable: `const DAYS = [31, 28, 31];`.
  An array inside a struct is copied with the struct.

## 3c. Pointers and heap

```astra
struct Node { Int value; Ptr[Node] next; }

process main() -> Void {
    Int x = 1;
    Ptr[Int] p = &x;          // address of a variable, field or element
    *p = 2;                   // x is now 2
    Ptr[Node] n = new Node;   // zeroed: value 0, next null
    n.value = *p;             // a field through a pointer: (*n).value
    delete n;
}
```

* `T` may be a primitive, struct, array or pointer type, not `Void` or
  `AnyType`. Pointee types match exactly; `null` converts to any `Ptr[T]`.
* Pointers support `=`, `==`, `!=`, `===`, `!==` and being passed to and
  returned from functions. No arithmetic, ordering or printing; an index only for a
  pointer to a struct that can be indexed (section 3e).
* A dot goes through one pointer: `n.next.value` is `(*(*n).next).value`.
* `&` takes a variable, field, element or `*p`; not a temporary or anything
  rooted in a `const`. `return &local` and `global = &local` are rejected.
* Dereferencing null stops the program: `astra: null pointer dereference`.
* `new T` takes a primitive, pointer or struct type (no `new T[n]`). It is
  zeroed and never null; running out of memory stops the program with
  `astra: out of memory`. An object that nothing points to any more is freed by itself.
* `delete p;` ends the object now; it is never needed. Using it afterwards, through any
  pointer, stops the program: `astra: use after delete`. It ignores null. A second delete stops with `astra: double delete`,
  a stack, global or non-zero-offset interior address with
  `astra: invalid delete`. The address of a first field or element is the
  block's start and frees the whole block.
* All these runtime errors go to stderr with exit code 101.
* A top-level pointer variable needs `global`.

**This is not memory safety.** Use after `delete`, reused addresses and
dangling pointers to locals are not detected. See `POINTER_DESIGN.md`.

## 3d. Enums

```astra
enum Color { Red, Green, Blue = 7, Black }      // 0, 1, 7, 8

Color c = Color.Red;
c = Color.Blue;
io.println(c);                                  // Blue
Int n = c;                                      // 7
```

* An enum is a type of its own, and its values are written with its name in front:
  `Color.Red`, for one of another module `paint.Color.Red`. Structs and enums share their
  names (`E0117`). A variable with the name of the enum hides it.
* A value without a number has the one after the value before it; the first has 0. A
  number is an integer literal, optionally negated. Two values of an enum cannot have the
  same name or the same number (`E0117`), and an enum has at least one value. A comma may
  stand behind the last.
* `==` and `!=` compare values of the same enum. There is no order between them and no
  arithmetic; where an `Int` is wanted, as in `Int n = c;` or `xs[c]`, a value is its number.
  Nothing else becomes an enum: `Color c = 1;` is `E0101`.
* Printing, `+` with a text and `${c}` give the name of the value.
* A variable that was never assigned has the number 0. If the enum has no value with that
  number, its text is the number.
* A value is a literal: it can initialise a global and stand in a list for one.

## 3e. Generics: types in brackets

A struct or a function can leave types open and get them where it is used:

```astra
struct Pair[A, B] {
    A first;
    B second;

    process make(A a, B b) -> Pair[A, B] {
        Pair[A, B] p;
        p.first = a;
        p.second = b;
        return p;
    }
    process swap(self) -> Pair[B, A] { return Pair[B, A].make(self.second, self.first); }
}

process larger[T](T a, T b) -> T {
    if (a > b) { return a; }
    return b;
}

Pair[Int, String] p = Pair[Int, String].make(1, "one");
io.println(p.swap().first, larger[Float](1.5, 2.5));    // one 2.5
```

* The names in brackets, up to 4, stand for types everywhere in the declaration, and nowhere
  else. They hide a struct of the same name. What the types are is always written at the use:
  `larger[Int](1, 2)`; they are not guessed from the arguments (`E0132`).
* Any type may be given: `Pair[Int[3], Ptr[Point]]`, `Box[Box[Int]]`. `Void` and `AnyType` may not.
* `Pair[Int, String]` is a struct like any other, with fields, methods, copies and a place in
  arrays and other structs. The same types give the same struct, others a different one.
* For every use with other types a copy is compiled in which the names are those types, so a
  generic costs nothing when the program runs.
* A mistake that does not depend on the types is reported even if nothing uses the generic. What
  depends on them, `a > b` for a `T`, is checked for each use, and the message says for which:
  `operator > is not defined for Point (in larger[Point])`. A method is only checked for the
  types with which something calls it: `List[Point]` is fine as long as nobody sorts it.
* `T.make()` calls a function of the struct that stands for `T`. Together with `pub` that is how an
  order or another behaviour is handed over; see `sort_by` in `STDLIB.md`. A generic may call
  every method of the types it was given, also one without `pub` in another module.
* A generic of another module is used as everything else: `geo.Box[Int]`, with `pub`.
* Methods have no types of their own, enums cannot be generic, and neither can `main`
  (`E0132`). A generic whose types grow without end (`f[T]` that calls `f[Box[T]]`) is stopped
  with `E0203`: a program has at most 256 generics and 512 different uses of them, and
  the name of one, all its types written out, has at most 1000 characters.

### Structs that behave like an array

A struct with the method `at(self, Int i) -> Ptr[T]` can be indexed: `x[i]` stands for
`*x.at(i)`, so it can be read, assigned (`x[i] += 1;`), and have its address taken. With
`len(self) -> Int` as well, `for each` goes through it. `List[T]` of the standard library is
made with nothing else:

```astra
struct Row {
    Int[3] cells;
    process at(self, Int i) -> Ptr[Int] { return &self.cells[i]; }
    process len(self) -> Int { return 3; }
}

Row r;
r[1] = 5;
for each (v, i in r) { io.println(i, v); }
```

* This holds for a pointer to such a struct, too: `p[1]` with a `Ptr[Row] p`.
* `len` is asked again before every round, so elements that the loop adds are visited. The
  variable of the loop is a copy of the element.
* The methods must be visible where the brackets are used: `pub` for another module.

---

## 4. Functions

```astra
process add(Int a, Int b) -> Int {
    return a + b;
}

process main() -> Void {
    io.println(add(2, 3));
}
```

* Keyword: `process` (not `fn`, not `function`).
* Return type is introduced by `->`. Omitted means `Void`.
* Parameter passing: up to **16** parameters. More reports `E0200`.
* Calls may be nested 64 deep in one expression (`E0203`).
* Recursion is supported; the stack reserve is 64 MiB and frames are sized per
  function. Running out of stack prints `astra: stack overflow` to stderr and
  exits with code 101 (`FUNCTION_ABI.md`). A one-parameter function recursed
  100000 deep in a probe; 1000000 deep overflowed.
* Structs and arrays are passed and returned **by value**. The caller copies
  each one when the argument is evaluated, so the callee changing its parameter
  never affects the caller, and `f(x, change_x())` sees the old `x`. An aggregate
  result is written to caller storage whose address is passed in `r10`.
  Array types must match exactly, length included. Returning a value that may
  hold the address of a local is `E0120`, as is storing it in a global or
  through a pointer into outside memory (`LIFETIME_ANALYSIS.md`). `main` takes no parameters and returns
  a scalar. Details and limits: `FUNCTION_ABI.md`.
* Calls use an internal convention close to Microsoft x64: integer-class
  arguments in `rcx, rdx, r8, r9`, float-class arguments in `xmm0..xmm3`
  (counted per class, not by position), return value in
  `rax` (integer class) or `xmm0` (float class).
* `test process` is a test: `astra test` runs it (`STAGE12.md`), a program never does.

---

## 4a. Functions supplied by the runtime

A declaration without a body, whose name starts with `__`, is implemented by
the runtime:

```astra
process __read(String path) -> String;
```

Any other declaration without a body is `E0100`. The runtime provides these;
a name it does not provide fails at link time.

| Declaration | Meaning |
|---|---|
| `__argc() -> Int`, `__argv(Int i) -> String` | command line; argument 0 is the program; `""` outside it |
| `__len(String s) -> Int` | length in bytes |
| `__at(String s, Int i) -> Int` | byte value, or -1 outside the string |
| `__sub(String s, Int start, Int n) -> String` | substring, clamped to the string |
| `__sb_reset(Int h)`, `__sb_putc(Int h, Int byte)`, `__sb_puts(Int h, String s)`, `__sb_puti(Int h, Int v)`, `__sb_len(Int h) -> Int`, `__sb_str(Int h) -> String` | string builders 0..15 (16..23 belong to the library and the runtime); another handle stops the program |
| `__read(String path) -> String`, `__write(String path, String data) -> Bool`, `__ok() -> Bool` | whole files (read: at most 64 MiB); `__ok` tells whether the last file call worked |
| `__exists(String path) -> Bool`, `__remove(String path) -> Bool`, `__mkdir(String path) -> Bool` | files and directories |
| `__run(String commandLine) -> Int` | run a program and wait; its exit code, or -1 if it did not start |
| `__exit(Int code)` | end the program |
| `__self() -> String` | path of the running executable |

The memory of Strings that nothing uses any more is freed. The standard library uses more
of them, listed in `STDLIB.md`, and so does the build system (`__rename`, `__lock`,
`__unlock`, `__list`, `__run_to`, `__ticks`, `__args_after`, `__getenv`, `__setenv`,
`__attributes`, `__unprotect`, `__write_limit`, described in
`runtime/runtime.asm`); they are internal and may change. Modules may
declare the same one, each for itself.

## 5. Statements

```astra
Int i = 0;
while (i < 10) { i += 1; }

for (Int j = 0; j < 3; j += 1) {
    if (j == 1) { continue; }
    if (j == 2) { break; }
}

if (cond) { ... } else if (other) { ... } else { ... }

return value;
```

`for each` goes through the values of an array, the `Char`s of a `String`, or a struct with
the methods `at` and `len`, such as `List[T]` (section 3e):

```astra
for each (x in xs) { io.println(x); }           // the type of x is that of the values
for each (Float x in [1, 2]) { io.println(x); } // or a written one, as for `Float x = 1;`
for each (c, i in "abc") { io.println(i, c); }  // i is the position, an Int from 0
```

* `x` is a new variable in every round, a copy of the value: assigning to `x` or `i`
  changes neither the array nor the loop. Both end with the loop, and need names that
  are not in use (`E0105`).
* What stands behind `in` is evaluated once, before the first round. For a place, such as
  `grid[j]` or `(*p).items`, that decides which array is meant; its values are read
  round by round, so a round sees what an earlier one wrote into the array. The value of
  a call, a list `[a, b]` and a `String` are kept as they were.
* Anything else behind `in` is `E0113`.
* `in` is no keyword: it can still be the name of a variable. There are no ranges
  (`0..3`); that is `for (Int i = 0; i < 3; i++)`.

`switch` runs the one case that has the value:

```astra
switch (c) {
    case Red: io.println("stop");
    case Green, Blue:
        io.println("go");
        go();
    default: io.println("dark");
}
```

* The value is an `Int`, a `Char`, a `String` or of an enum (`E0131`) and is evaluated once.
  What stands behind `case` has the same type (`E0101`) and is a literal, a constant or a value
  of an enum (`E0131`). In a switch over an enum its values need no `Color.` in front.
* **A case ends by itself**, it never runs into the next. Several values share a case with a
  comma, or as `case 1: case 2: ...` with nothing in between. A case is a block: its variables
  end with it.
* `break` in a case would leave neither the switch nor the loop around it; it is `E0110`.
  `continue` belongs to the loop around the switch. A loop inside a case has its own `break`.
* `default` runs when no case has the value; it can stand anywhere, once. Without it nothing
  runs, except that a switch over an enum has to name **every** value: a missing one is
  `E0131`, which says which. So a value added to an enum later is not forgotten anywhere.
* The same value in two cases is `E0131`. Constants are compared by name only: with
  `const K = 1;` the first of `case K:` and `case 1:` runs.
* A function in which every case of a switch returns needs no `return` behind it, if the
  switch has a `default` or is over an enum.

For all loops and blocks:

* `break` and `continue` are only valid inside a `while` or `for` loop; using
  them anywhere else is a compile-time error (`E0110`).
* Blocks introduce a new scope. An inner block cannot redeclare (shadow) a
  local of an enclosing one (`E0105`); a local may have the name of a global,
  and sibling blocks may reuse a name.

---

## 6. Expressions

Precedence, lowest to highest:

| Level | Operators |
|-------|-----------|
| 1 | `=` `+=` `-=` `*=` `/=` `&=` `\|=` `^=` `<<=` `>>=` (right assoc.) |
| 2 | `\|\|` |
| 3 | `&&` |
| 4 | `\|` |
| 5 | `^` |
| 6 | `&` |
| 7 | `==` `!=` `===` `!==` |
| 8 | `<` `>` `<=` `>=` |
| 9 | `<<` `>>` |
| 10 | `+` `-` |
| 11 | `*` `/` `%` |
| 12 | unary `!` `-` `~` `++` `--` `&` `*` |
| 13 | postfix `()` `.` `[]` `++` `--` |

* Integer division truncates toward zero; `%` takes the sign of the dividend
  (`-7 / 2` is -3, `-7 % 3` is -1). There is no `%=`.
* Integer division or modulo by zero is a **runtime panic**: the program writes
  `astra: division by zero` to stderr and exits with code 101. It never executes
  the instruction that would trap.
* An `Int` goes from `-9223372036854775808` to `9223372036854775807`. When the result of
  `+ - * /`, unary `-`, `++`, `--` or a compound form does not fit, the program stops with
  `astra: integer overflow`, exit 101. It does so whether or not the result is used, and
  only when the operation is reached: `9223372036854775807 + 1` compiles.
  `-9223372036854775808 % -1` is 0. Where numbers are to wrap around, in hashes and random
  numbers, use `math.wrapping_add`, `wrapping_sub` and `wrapping_mul`. Shifts and `& | ^ ~`
  work on the 64 bits and never overflow.
* **Shifts** (`<<`, `>>`, `<<=`, `>>=`) take counts 0..63. A literal count
  (also a negated literal) outside that range is `E0125`; any other count
  outside it stops the program with `astra: shift count out of range`, exit 101.
  `>>` is arithmetic (`-8 >> 1` is -4). `1 << 63` is `min`.
* **Floats** follow IEEE-754. `x / 0.0` yields `inf`, `-inf` or `nan` and never
  faults; `inf + -inf` and `inf * 0.0` are `nan`. NaN is unordered: `==`, `<`,
  `>`, `<=`, `>=` are false and `!=` is true. `-0.0 == 0.0` is true,
  `-0.0 < 0.0` is false, `-0.0` prints as `-0.0` and `1.0 / -0.0` is `-inf`.
  There is no `%` on `Float`, and no `Float` to `Int` conversion.
* **Mixed `Int`/`Float`** operands of `+ - * /` and of the comparisons are
  accepted; the `Int` widens (`1 == 1.0` is true, `1 + 2.5` is 3.5). A mixed
  `%` or bitwise operation is `E0101`, and so is `Int += Float`.
* An integer literal must fit in 64 bits; `9223372036854775807` is the largest.
  `-9223372036854775808` is accepted as a negated literal; `9223372036854775808`
  alone, `5 - 9223372036854775808` and `-(9223372036854775808)` are `E0203`. A
  Float literal with more than 64 bits of digits (`99999999999999999999.5`) is
  `E0203`. There is no exponent syntax in source (`1.5e3` is a syntax error);
  exponents appear only in printed output.
* `&&` and `||` short-circuit through generated labels.
* `==`, `!=`, `===` and `!==` also work on two `Bool`s or two `Char`s; mixed
  types (`Char` with `Int`, `Bool` with `Int`) and ordering are `E0101`.
* Pointers compare with `==` and `!=` (section 3c); `null == null` is `E0122`.
* **`+` with text**: when one side is a `String` and the other a `String`, `Int`,
  `Float`, `Bool` or `Char`, the result is both as one new `String`, each written as
  `io.print` writes it: `"level " + 20 + ", " + true` is `level 20, true`. `+` goes from
  left to right, so `1 + 2 + "a"` is `3a` and `"a" + 1 + 2` is `a12`. `Char + Char`
  without a `String` stays `E0101`; write `"" + a + b`. `s += x` is `s = s + x` for the
  same types, but finds `s` once: in `names[next()] += "x"` the value comes first, then
  `next()` is called, one time. The
  memory of texts that nothing uses any more is freed. `s += x` copies all of `s` each time. A
  global's initialiser is still a literal.
* **Values inside text**: `"Hello ${name}, level ${level + 1}"` is
  `"Hello " + name + ", level " + (level + 1)`. Any expression of a printable type may
  stand in `${}`, also one with texts of its own, up to 64 deep; anything else is `E0119`.
  A value is always converted, so `"${7}"` is a `String`. The text still ends on its line
  (`E0002`). `\$` writes a `$` in front of a `{`; a `$` without a `{` needs nothing. It is
  no literal: a global's initialiser and `#use` do not take it.
* `==` / `!=` on `String` compare bytes through `astra_str_eq`. Other string
  comparisons (`<`, `>`, …) are rejected (`E0101`).
* Compound assignment works on `Int` (all operators), `Float`
  (`+=` `-=` `*=` `/=`) and `String` (`+=`, above). Anything else is `E0101`.
* `++` / `--` work on `Int` and `Float`.
* In an assignment the right-hand side is evaluated first, then the target's
  index: in `a[k] += k++` the element written is `a[k]` with the new `k`. The
  target's index is evaluated once.

---

## 7. Builtins

`io.print(x)` and `io.println(x)` write to stdout. `io.eprint(x)` and
`io.eprintln(x)` write to **stderr** — the runtime switches its output handle
for the duration of the call and restores it afterwards.

All four accept an `Int`, `Float`, `Bool`, `Char` or `String`, chosen by the
static type of the argument, or a value of an enum, for which its name is written. They take any number of values and write a space between
two: `io.println("level", 20, true)` writes `level 20 true`. All values are evaluated
first, from left to right. Several values are joined into one `String` as with `+`, which
is not freed; a single value needs no memory.

`Int` to `Float` conversion of the extreme values prints `9.223372e+18` and
`-9.223372e+18`.

Float printing uses 6 fractional digits with trailing zeros trimmed, switching
to scientific notation outside `[1e-4, 1e15)`. Non-finite values print as
`inf`, `-inf` and `nan`. It is **not** a shortest round-trip formatter.

Verified outputs:

| Value | Printed |
|-------|---------|
| `999999999999999.0` | `999999999999999.0` |
| `1000000000000000.0` | `1.0e+15` |
| `0.0001` | `0.0001` |
| `0.00009` | `9.0e-5` |
| `0.00001` | `1.0e-5` |
| `1000000000000000.0 * 1000.0` | `1.0e+18` |
| `123456.789`, `100000.0` | `123456.789`, `100000.0` |

The mantissa always has at least one fractional digit and the exponent has a
sign.

---

## 8. Import directives

```astra
#use std.io
#use std.math
#use "project/local/locallib.ast"

process main() -> Int {
    std.io.println(math.max(1, 2));
    return locallib.answer();
}
```

A module is one source file. `#use` stands at top level, before or after the
declarations that need it; the order of imports has no effect.

* **Which file.** `std.name` is `std/name/mod.ast`, looked for beside the
  compiler and up to two folders above it. A path in quotes ends in `.ast` and is
  relative to the folder of the file that contains the `#use`; absolute paths
  work. In quotes `\\` is a backslash; `/` needs no escape. Two spellings of one
  file are one module, which is compiled once and has one set of globals.
* **Packages.** In a project, `#use json` and `#use json.parser` import from a
  dependency of `astra.toml` (`PACKAGES.md`). Elsewhere they are `E0127`.
* **Names.** `locallib.f`, `math.max` or `std.math.max` reaches a public
  function, global, constant or struct: the last part of the standard name, or the
  file name without `.ast`. (A file whose name is no identifier, or is a keyword,
  can be imported, but its names can only be written alone.)
* **A name written alone** is a local variable, else a declaration of the same
  file, else a public one of a directly imported module. If two imports have it,
  using it is `E0130`; importing both is not an error.
* In `x.y` a variable `x` comes before a module `x`. In a call `x.f(...)` it does if it
  is of a struct that has a method `f`; else `x` is the module.
* **Visibility.** Only `pub` declarations can be used from another file; any
  other use is `E0128`, which says where the declaration is. A `pub` declaration of
  an imported file may not use a struct that is not `pub` (`E0128`).
* Imports are not passed on: each file imports what it uses.
* **Circular imports** are `E0129`, which shows the whole circle. A file that
  cannot be loaded is `E0127`.
* `main` is the function of that name in the file given to the compiler. In an
  imported file it is an ordinary function.
* Modules do nothing by themselves: globals have literal initial values, so there
  is no code to run at start and no order of initialisation.

---

## 9. Diagnostics

Format:

```
error[E0101]: type mismatch
  --> main.ast:2:9
   |
 2 |     Int age = "Astra";
   |         ^  expected Int, found String
error: could not compile 'main.ast' due to 1 previous error
```

Codes implemented:

| Code | Meaning |
|------|---------|
| `E0001` | unexpected character |
| `E0002` | unterminated literal |
| `E0003` | unterminated block comment |
| `E0100` | syntax error |
| `E0101` | type mismatch |
| `E0102` | undefined variable |
| `E0103` | undefined function |
| `E0104` | assignment to a constant |
| `E0105` | duplicate declaration |
| `E0106` | missing `main` |
| `E0107` | non-Bool condition |
| `E0108` | return type mismatch |
| `E0109` | wrong argument count |
| `E0110` | `break`/`continue` outside a loop |
| `E0111` | unknown type name |
| `E0112` | no such field |
| `E0113` | wrong kind of value for field or index access |
| `E0114` | invalid array length or index |
| `E0115` | pointer type mismatch |
| `E0116` | dereference of a non-pointer |
| `E0117` | duplicate struct or field name |
| `E0118` | recursive struct type |
| `E0119` | operation not defined for this type |
| `E0120` | invalid address-of, or a possible local address that is returned, stored in a global or through a pointer into outside memory |
| `E0121` | invalid allocation or pointee type |
| `E0122` | invalid use of `null` |
| `E0123` | unsupported pointer operation |
| `E0124` | invalid `delete` operand |
| `E0125` | literal shift count outside 0..63 |
| `E0126` | invalid escape sequence |
| `E0127` | a module cannot be loaded |
| `E0128` | a declaration that is not `pub`, used from another module or by a `pub` one |
| `E0129` | circular import |
| `E0130` | two imported modules have the name |
| `E0131` | a `switch` and its cases do not fit: type, value twice, value missing |
| `E0200` | unsupported: more than 16 parameters |
| `E0201` | too many local bytes (over 32 MiB) or variables (over 8192) in one function |
| `E0202` | unsupported: `main` returning a struct or array |
| `E0203` | compiler limit exceeded (table in `ABI_HARDENING.md`) |
| `E0300` | not implemented in this build |
| `W0001` | unused variable (warning) |
| `W0002` | missing return: the end of a function with a return type can be reached (warning) |

Type mismatches underline the offending expression, not the declarator:

```
error[E0101]: type mismatch
  --> main.ast:3:17
   |
 3 |     Bool flag = 3 + 4;
   |                 ^^^^^  expected Bool, found Int
```

Unused-variable warnings name the variable and are suppressed for identifiers
starting with `_`.

The parser stops after 20 syntax errors and says so (`note: parsing stopped
after 20 syntax errors; ...`). The lexer stops after 100 errors. Type errors
are not capped.

### Limits

Nesting of statements, parentheses and prefix operators: 200 units (about 100
nested blocks). Expression tree depth: 1000 (a flat chain of about 997 terms).
Calls nested in one expression: 64. Pending temporary values: 444. A very large
program exhausts the compiler's 128 MiB of memory (between 60,000 and 65,000
simple statements). A program has at most 250 modules and 4095 imports. All are `E0203`, exit 1; `check` runs code generation, so
it reports what `build` would. The full table is in `ABI_HARDENING.md`.

### Command line

Projects (`astra.toml`) and `--file` are described in `STAGE12.md`, packages in
`PACKAGES.md`. For
`astra build file.ast`:

`build` and `run` need a file named `<name>.ast` and write `build\<name>.exe`
(for the same name in two directories, the second is refused while the first
source exists). A base name over 200
bytes, or more than 64 arguments after the program name
is exit 2. Paths with spaces work, and so does any character in a name. `build`, `run` and `check` warn about unknown `--flags`; see
`BUILDING.md`.

---

## 10. Explicitly not implemented

Rejected with `E0300` (never silently accepted):

classes, `type(T)` (generics have brackets: section 3e), `AnyType`, namespaces, module
blocks, macros, `async`/`await`, `unsafe`, `asm`
blocks, function type declarations, operator overloading.

Also absent, and documented separately in `ROADMAP.md`: heap arrays, pointer arithmetic, references,
closures/lambdas, inheritance, exceptions and threads. The standard library is described in `STDLIB.md`.
