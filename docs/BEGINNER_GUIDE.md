# Your first steps with Astra

For people who have never written Astra, or anything else. You need the Astra compiler; how
to get it is in `README.md`, "Building". The commands here are typed in the root of this
repository.

## The first program

A program is a text file whose name ends in `.ast`. This is `examples/beginner/01_hello.ast`:

```astra
// Every program starts in `main`.
process main() {
    io.println("Hello, world!");
}
```

Run it:

```
build/astra.exe run examples/beginner/01_hello.ast
```

```
built build\01_hello.exe (ir backend)
Hello, world!
```

The first line is from Astra: it has made a real Windows program, `build\01_hello.exe`, which
runs without Astra. The second is from your program. Change the text between the quotes, save,
and run it again.

What you see there:

* `process main()` is where every program starts. A `process` is a function: a piece of
  program with a name.
* `{` and `}` stand around what belongs to it.
* `io.println(...)` writes a line. `io.print(...)` writes without ending the line.
* `;` ends every statement.
* `//` starts a remark for people. Astra does not read it.

## The examples, in order

Each one is short, shows one thing, and can be run and changed.

| File in `examples/beginner/` | What it shows |
|---|---|
| `01_hello.ast` | writing a line |
| `02_variables.ast` | `Int`, `Float`, `Bool`, `String`, `let`, `const` |
| `03_numbers.ast` | calculating, `std.math`, rounding |
| `04_text.ast` | `"Hello ${name}"`, joining and searching text |
| `05_input.ast` | asking the person at the keyboard |
| `06_decisions.ast` | `if`, `else`, `&&`, `\|\|`, `!`, `switch` |
| `07_loops.ast` | `for`, `while`, `for each`, `break`, `continue` |
| `08_functions.ast` | functions of your own |
| `09_arrays.ast` | a fixed number of values |
| `10_lists.ast` | a list that grows |
| `11_maps.ast` | finding a value by a name, counting words |
| `12_structs.ast` | values that belong together, and methods |
| `13_enums.ast` | a few values with names |
| `14_files.ast` | writing and reading a file |
| `15_modules.ast` | a program of two files (with `shapes.ast`) |

What each of them writes is beside it, in the file that ends in `.expected`. For
`05_input.ast` that is what happens when nobody answers.

## When something is wrong

**Before the program runs**, Astra checks it and says where the mistake is:

```
error[E0101]: type mismatch
  --> oops.ast:2:15
   |
 2 |     Int age = "fifteen";
   |               ^^^^^^^^^  expected Int, found String
```

`oops.ast:2:15` is the file, the line and the column. The `^` point at the place, and behind
them is what is wrong: an `Int` was wanted and a text stands there. Start with the first
error; the ones below it can be consequences.

**While it runs**, a mistake that nobody could see before stops the program with a message,
for example the sixth value of an array that has three:

```
astra: index out of bounds
```

The others are `division by zero`, `integer overflow` (a number too large for an `Int`),
`null pointer dereference` and `use after delete`.

Mistakes that everyone makes at first:

| Written | Meant |
|---|---|
| `io.println("Hi")` | `io.println("Hi");` with a `;`. Astra notices it at the next word, so it may point at the line below |
| `if (x = 5)` | `if (x == 5)`: one `=` stores, two compare |
| `xs[3]` for the last of 3 values | `xs[2]`: positions start at 0 |
| `7 / 2` for 3.5 | `7 / 2.0`: two `Int`s give an `Int`, here 3 |

## A project of your own

When a program becomes larger, let Astra make a folder for it:

```
build/astra.exe new game
build/astra.exe run game
```

The program is `game/src/main.ast`. Projects need the second compiler as well, made once by
`bash tools/bootstrap.sh`.

## Further

* `docs/EDITOR_SETUP.md`: errors while you type, in VS Code
* `docs/STDLIB.md`: everything that is there already
* `docs/LANGUAGE_SPEC.md`: the exact rules
* `docs/PACKAGES.md`: using what others have written
