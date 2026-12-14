# Astra Language Specification (implemented subset)

Status: **stage 2**. This document describes exactly what the current compiler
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

`AnyType` is reserved but **not implemented**; declaring one reports `E0300`.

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
* `global` allocates static storage; the initialiser must be a literal.
* Access modifiers `priv`, `pub`, `prot` are parsed and accepted; without
  modules they have no effect yet.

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
* Recursion is supported.
* Calls use the Microsoft x64 convention internally: integer-class arguments
  in `rcx, rdx, r8, r9`, float-class arguments in `xmm0..xmm3`, return value in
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
| 12 | unary `!` `-` `~` `++` `--` |
| 13 | postfix `()` `.` `++` `--` |

* Integer division truncates toward zero (`idiv`); `%` takes the sign of the
  dividend.
* Integer division or modulo by zero is a **runtime panic**: the program writes
  `astra: division by zero` to stderr and exits with code 101. It never executes
  the instruction that would trap.
* Integer division by `-1` is emitted as a negation, so `INT64_MIN / -1` wraps
  to `INT64_MIN` instead of raising a hardware overflow fault.
* Float division follows IEEE-754: `x / 0.0` yields `inf`, `-inf` or `nan`
  (printed as such) and never faults.
* `&&` and `||` short-circuit through generated labels.
* `==` / `!=` on `String` compare bytes through `astra_str_eq`. Other string
  comparisons (`<`, `>`, …) are rejected (`E0101`).
* Compound assignment is **Int only**. On `Float` it reports `E0300`.
* `++` / `--` are Int only; Float reports `E0300`.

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
| `E0200` | unsupported: more than 4 parameters |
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

classes, structs, enums, generics (`type(T)`), `AnyType`, namespaces, module
blocks, macros, `switch`, `each` loops, `async`/`await`, `unsafe`, `asm`
blocks, function type declarations, operator overloading, user-defined types
in annotations, member access on user values.

Also absent, and documented separately in `ROADMAP.md`: pointers, references,
closures/lambdas, exceptions, threads, the standard library beyond `std.io`,
an IR, and any optimisation pass.
