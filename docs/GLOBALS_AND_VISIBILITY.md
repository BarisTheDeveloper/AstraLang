# Globals and visibility

Three words, two questions:

| Word | Question it answers | Status |
|---|---|---|
| `global` | *Where and how does the variable exist?* Once, in static storage, at top level | implemented |
| `pub` | *Who may use the declaration?* Also modules that import this one | recorded, **not enforced: there are no modules** |
| `priv` | *Who may use the declaration?* Only the module that declares it | recorded, **not enforced: there are no modules** |

They are independent: `global` says nothing about access, `pub`/`priv` say
nothing about storage. A program is one source file today, so all of it can use
every declaration, whatever its modifier.

## Syntax

```
declaration = { modifier } ( variable | function | struct )
modifier    = "pub" | "priv" | "prot" | "inline" | "async"
variable    = ( "global" | "const" ) Type name [ "=" literal ] ";"
            | ( "Int" | "Float" | "Bool" | "Char" | "String" ) name [ "=" literal ] ";"
literal     = [ "-" ] number | char | string | "true" | "false" | "null"
```

* The type comes first: `pub global Int version = 1;`. The form
  `global version: Int = 1` is not Astra.
* A visibility modifier comes before `global`, `const`, `process` or `struct`.
  `global pub Int x` is a syntax error (`E0100`).
* A top-level declaration that starts with one of the five type keywords (arrays
  of them too) is a global even without the word. Struct and `Ptr[T]` types need
  `global` or `const`.
* `const` replaces `global`; `global const` and `const global` are `E0100`.

## Globals (implemented)

* **Storage.** Static: one instance for the whole run. Initialised globals are in
  `.data`, zeroed ones in `.bss`. Reads and writes from any function see the
  same variable, and `&g` is valid for the whole run.
* **Mutability.** `global` is mutable. `const` has the same storage and cannot be
  assigned (`E0104`) or have its address taken.
* **Initial value.** Without an initialiser: zero, `false`, `""`, `null`, every
  element and field zero (also for `const`). An initialiser must be a literal,
  with an optional minus; an Int literal widens for a Float. Another global, a
  `const`, an expression or a call is `E0300`, and so is any initialiser of a
  struct or array global.
* **Order.** Values are in the executable before any code runs, so there is no
  initialisation order. A function may use a global declared after it.
* **Names.** Two globals or constants of one name are `E0105`, whatever their
  visibility. Functions and structs have their own names: a variable `g` and a
  function `g()` can both exist. A local may have the name of a global and
  hides it.
* **Limit.** 1024 globals (`E0203`).

## Visibility

### Implemented

* `pub`, `priv` and `prot` are accepted before a global, constant, function or
  struct, combined with `inline`/`async` in any order. They do not change the
  generated code.
* **At most one** per declaration. `pub priv ...` and `pub pub ...` are `E0100`,
  "a declaration takes only one visibility modifier". Before this change they
  were accepted and ignored.
* Before `#use` it is `E0100`, "only a function, struct or global can have a
  visibility modifier": an import declares nothing. This keeps `pub #use` free
  for re-exports.
* On locals, parameters and struct fields it is a syntax error, as before.
* It is recorded, as written, on the AST node: `FL_PUB`/`FL_PRIV`/`FL_PROT` in the
  seed (the global symbol table copies the flags), `F_PUB`/`F_PRIV`/`F_PROT` and
  `St.vis` in the self-hosted compiler. "No modifier" stays distinguishable from
  `priv`. The IR does not carry it on purpose: access is a question for the
  semantic checker, and later stages only see names that were already resolved.
* The self-hosted compiler lists the marked declarations as comments in its
  assembly, and the seed's IR test driver prints them; the tests compare the two.

### `prot`

`prot` already existed as a third keyword, reserved for classes. It is accepted
and recorded like the others and means nothing.

### Default visibility

There was no default rule to preserve: the modifiers had no effect, so nothing
depended on one. **Decision for the module system:** a declaration without a
modifier is private to its module. Nothing is exposed by accident, and making a
name public later breaks no one, while the reverse would.

## Modules (design, not implemented)

`#use` accepts `std.io` and ignores other names; no user file is loaded. When
modules exist:

1. Each module has its own symbol table. Lookup inside a module finds all of its
   declarations; lookup through an import finds only `pub` ones.
2. The check is in semantic analysis, never left to the linker. The error names
   the attempted use and the declaration, for example "`counter` is private to
   module `a`", with both locations. It needs a new diagnostic code in both
   compilers.
3. Two modules may use the same name. The generated symbols are already
   collision-free for globals (`astra_g<number>`), but functions are
   `astra_fn_<name>` and will need the module in the symbol.
4. The same name from two imports is an error at an unqualified use, not at the
   import.
5. A `pub` function or global whose type is a `priv` struct exposes the struct:
   to be rejected at the declaration.
6. With literal initialisers there is no initialisation order between modules.
   Allowing more than literals would create one.

## Not supported

Anything between modules; visibility of struct fields (planned with classes);
constant expressions and other constants as initialisers; initialisers for
struct and array globals.

## Tested examples

Every program below is a fixture that is compiled and, where valid, run by both
backends of the seed and by the self-hosted compiler, with and without the
optimiser.

```astra
pub global Int version = 3;
priv global Int counter = 10;
pub const Int MAX = 4;
priv struct Closed { Int a; }
pub process get() -> Int { return counter + version; }
```

(from `tests/run/visibility_modifiers.ast`)

```astra
process same() -> Int { return 100; }
global Int same = 5;                // `same` is the variable, `same()` the function
...
same = same() + same;               // 105
```

(from `tests/run/globals_access.ast`)

| Fixture | Covers |
|---|---|
| `tests/run/globals_access` | every type, initial and zero values, reads and writes from several functions, late declaration, shared and hidden names |
| `tests/run/visibility_modifiers` | modifiers on every kind of declaration |
| `tests/irlower/visibility` | the recorded visibility, in both compilers |
| `tests/diagnostics/vis_*` | twice, conflicting, on `#use`, at end of file, after `global`, on a local, field, parameter |
| `tests/diagnostics/global_dup_*` | duplicates, also with different visibility or `const` |
| `tests/diagnostics/global_init_*` | initialised from a global, a constant, a call; an array |
| `tests/diagnostics/global_const_write` | assignment to a constant |

## Differences between the compilers fixed on the way

The self-hosted compiler rejected a global with the name of a function when the
function came first (the seed never did), and accepted a modifier with nothing
after it at the end of the file (the seed reports `E0100`). It now does what the
seed does.

In the seed, a stray `}` after a modifier was reported twice, and any word that
begins with `use` (`#useful`) was read as `#use`. Both were wrong and are fixed;
fixtures `vis_stray_brace` and `use_word_exact`.
