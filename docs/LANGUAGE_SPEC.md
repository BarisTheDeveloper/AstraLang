# Astra Language Specification (implemented subset)

Status: **stage 3 (structs, fixed arrays)**. This document describes exactly what the current compiler
accepts and rejects. Anything not listed here is not implemented, and the
compiler reports `E0300` rather than silently ignoring it.

---

## 1. Source files

* Extension: `.ast`
* Encoding: UTF-8 source bytes; string literals are byte strings (no
  normalisation, no validation yet).
* Comments: `// line` and `/* block */`.
* Statements end with `;`.
* Blocks use `{ }`.
* The entry point is `process main()`.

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

One conversion exists: `Int` → `Float` (widening) on initialisation,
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
global Int counter = 0;           // module-level storage
```

* Explicitly typed declarations are the only form. `let` is **not** a keyword.
* A declaration without an initialiser zero-initialises the storage.
* `const` is enforced by the type checker (`E0104`).
* `global` allocates static storage, as does any top-level declaration. The
  initialiser must be a literal, optionally negated. Struct and array globals
  take no initialiser.
* Access modifiers `priv`, `pub`, `prot` are parsed and accepted; without
  modules they have no effect yet.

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
* A literal index outside the array is a compile-time error (`E0114`). Any
  other bad index, negative ones included, stops the program with
  `astra: index out of bounds` and exit code 101.
* Arrays are passed to and returned from functions by value (section 4). An
  array can be initialised or assigned from a function call, but not from
  another array: `a = b` is `E0119`. No array literals or comparison.
  An array inside a struct is copied with the struct.

## 3c. Pointers and heap

```astra
struct Node { Int value; Ptr[Node] next; }

process main() -> Void {
    Int x = 1;
    Ptr[Int] p = &x;          // address of a variable, field or element
    *p = 2;                   // x is now 2
    Ptr[Node] n = new Node;   // zeroed: value 0, next null
    (*n).value = *p;          // field access through a pointer
    delete n;
}
```

* `T` may be a primitive, struct, array or pointer type, not `Void` or
  `AnyType`. Pointee types match exactly; `null` converts to any `Ptr[T]`.
* Pointers support `=`, `==`, `!=`, `===`, `!==` and being passed to and
  returned from functions. No arithmetic, ordering, indexing or printing.
* `&` takes a variable, field, element or `*p`; not a temporary or anything
  rooted in a `const`. `return &local` and `global = &local` are rejected.
* Dereferencing null stops the program: `astra: null pointer dereference`.
* `new T` takes a primitive, pointer or struct type (no `new T[n]`). It is
  zeroed and never null; running out (1 GiB of live data) stops the program
  with `astra: out of memory`.
* `delete p;` ignores null. A second delete stops with `astra: double delete`,
  a stack, global or interior address with `astra: invalid delete`.
* All these runtime errors go to stderr with exit code 101.
* A top-level pointer variable needs `global`.

**This is not memory safety.** Use after `delete`, reused addresses and
dangling pointers to locals are not detected. See `POINTER_DESIGN.md`.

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
* Parameter passing: up to **4** parameters. More reports `E0200`.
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
* `test process` is parsed and marked, but no test runner exists yet.

---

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

* `break` and `continue` are only valid inside a `while` or `for` loop; using
  them anywhere else is a compile-time error (`E0110`).
* Blocks introduce a new scope; variables may be shadowed in inner blocks.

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

* Integer division truncates toward zero (`idiv`); `%` takes the sign of the
  dividend.
* Integer division or modulo by zero is a **runtime panic**: the program writes
  `astra: division by zero` to stderr and exits with code 101. It never executes
  the instruction that would trap.
* Integer division by `-1` is emitted as a negation, so `INT64_MIN / -1` wraps
  to `INT64_MIN` instead of raising a hardware overflow fault.
* Float division follows IEEE-754: `x / 0.0` yields `inf`, `-inf` or `nan`
  (printed as such) and never faults.
* `Int` arithmetic wraps on overflow: `9223372036854775807 + 1` is
  `-9223372036854775808`, and negating `-9223372036854775808` (as `-m`, or
  `- -9223372036854775808`) gives `-9223372036854775808` again. No overflow
  check exists.
* **Shift counts are not checked.** `<<` and `>>` use the hardware, which masks
  the count to 6 bits: `1 << 64` is `1`, `1 << 65` is `2`, `1 >> 64` is `1`.
  Behaviour for negative counts is not verified. This is a documented defect,
  not a feature.
* An integer literal must fit in 64 bits; `9223372036854775807` is the largest.
  `-9223372036854775808` is accepted as a negated literal; `9223372036854775808`
  alone, `5 - 9223372036854775808` and `-(9223372036854775808)` are `E0203`. A
  Float literal with more than 64 bits of digits (`99999999999999999999.5`) is
  `E0203`. There is no exponent syntax in source (`1.5e3` is a syntax error);
  exponents appear only in printed output.
* `&&` and `||` short-circuit through generated labels.
* `==`, `!=`, `===` and `!==` also work on two `Bool`s or two `Char`s; mixed
  types and ordering are `E0101`.
* `==` / `!=` on `String` compare bytes through `astra_str_eq`. Other string
  comparisons (`<`, `>`, …) are rejected (`E0101`).
* Compound assignment works on `Int` (all operators) and `Float`
  (`+=` `-=` `*=` `/=`). Anything else is `E0101`.
* `++` / `--` work on `Int` and `Float`.
* In an assignment the right-hand side is evaluated first, then the target's
  index: in `a[k] += k++` the element written is `a[k]` with the new `k`. The
  target's index is evaluated once.

---

## 7. Builtins

`io.print(x)` and `io.println(x)` write to stdout. `io.eprint(x)` and
`io.eprintln(x)` write to **stderr** — the runtime switches its output handle
for the duration of the call and restores it afterwards.

All four accept `Int`, `Float`, `Bool`, `Char` or `String`, chosen by the
static type of the argument.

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
#use "customlib.ast"
```

The directive is parsed and recorded. Only `std.io` has an effect in this
build; other module names are accepted but contribute no declarations yet, and
importing a user file is not implemented.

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
| `E0200` | unsupported: more than 4 parameters |
| `E0201` | too many local bytes (over 32 MiB) or variables (over 8192) in one function |
| `E0202` | unsupported: `main` returning a struct or array |
| `E0203` | compiler limit exceeded (table in `ABI_HARDENING.md`) |
| `E0300` | not implemented in this build |
| `W0001` | unused variable (warning) |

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

Compilation stops after 20 errors.

---

## 10. Explicitly not implemented

Rejected with `E0300` (never silently accepted):

classes, enums, generics (`type(T)`), `AnyType`, namespaces, module
blocks, macros, `switch`, `each` loops, `async`/`await`, `unsafe`, `asm`
blocks, function type declarations, operator overloading.

Also absent, and documented separately in `ROADMAP.md`: heap arrays, pointer arithmetic, references,
closures/lambdas, exceptions, threads, the standard library beyond `std.io`,
an IR, and any optimisation pass.
