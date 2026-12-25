# The standard library

Eight modules, written in Astra, in `std/<name>/mod.ast`. They are ordinary
modules: nothing in the compilers knows them, except that `io.print` and its
three relatives, which are part of the language, may also be written
`std.io.print` where `std.io` is imported.

```astra
#use std.io
#use std.string
#use std.convert

process main() -> Int {
    std.io.print("a number: ");
    String line = string.trim(std.io.read_line());
    std.io.println(convert.string_to_int(line, 0) * 2);
    return 0;
}
```

`#use std.string` makes the public names available as `string.trim`,
`std.string.trim` and, when no other import has it, `trim`. Rules:
`LANGUAGE_SPEC.md`, section 8. `std/` must be beside the compiler or up to two
folders above it. Every function below has a test in `tests/std/`, and
`tools/check_stdlib_docs.sh` checks that this file lists exactly what exists.

## Conventions

* **One type, one name.** The language has no overloading: where two types need the
  same operation there are two names (`max`, `maxf`). `collections.List[T]`, `Queue[T]`
  and `Map[T]` are for any type; `IntList`, `StringList` and the others are older and stay.
* **Failure is in the result.** What can go wrong outside the program (a missing
  file, text that is no number) gives `false`, a fallback that the caller names,
  or an empty `String` plus a function to ask. There is no error type.
* **A mistake in the program stops it.** Where the tables say **stops**, a
  message goes to stderr and the exit code is 101, as for an array index out of
  bounds.
* **Ownership.** What `alloc`, `..._new`, `split` and `open_...` return belongs
  to the caller, who ends it with `release`, `..._free` or `close`. Such a struct
  can be copied like any other, but the copies share the memory: end it through
  one of them and use no copy afterwards: that stops the program, as after `delete`
  (files are the exception, see `std.fs`).
* **Fields** of `Block`, `IntList` and the others can be read (`list.count`).
  The language cannot protect them from being written; doing so is not supported.
* Strings are bytes. Their memory is freed when nothing uses them any more, like that of
  every object (`MEMORY_MODEL.md`). `release` frees at once what it is given.

## std.io

| Function | |
|---|---|
| `read_line() -> String` | the next line of standard input without its line end (LF or CR LF); `""` at the end |
| `at_end() -> Bool` | did the last `read_line` find the end of the input instead of a line? |

Output, part of the language, with or without the import:

| Call | |
|---|---|
| `io.print(x)`, `std.io.print(x)` | `x` to stdout |
| `io.println(x)`, `std.io.println(x)` | and a line end |
| `io.eprint(x)`, `io.eprintln(x)`, also with `std.` | to stderr |

`x` is an `Int`, `Float`, `Bool`, `Char` or `String`; the static type decides.
Output is not buffered, so a prompt is visible before `read_line` waits.

## std.string

Lengths and positions count bytes. Case, spaces and order know ASCII only.

| Function | |
|---|---|
| `length(String s) -> Int` | bytes |
| `is_empty(String s) -> Bool` |  |
| `equal(String a, String b) -> Bool` | the same bytes; so does `a == b` |
| `compare(String a, String b) -> Int` | -1, 0 or 1 by byte values; a prefix comes first |
| `char_at(String s, Int i) -> Char` | the character at a position; **stops** outside the string |
| `byte_at(String s, Int i) -> Int` | the byte value 0..255, -1 outside the string |
| `concat(String a, String b) -> String` |  |
| `repeat(String s, Int count) -> String` | `""` for a count of 0 or less |
| `from_char(Char c) -> String` |  |
| `substring(String s, Int start, Int count) -> String` | what lies outside the string is left out |
| `find_from(String s, String part, Int from) -> Int` | first position at or after `from`, or -1; an empty part is found at once |
| `find(String s, String part) -> Int` |  |
| `find_last(String s, String part) -> Int` | last position, or -1 |
| `contains(String s, String part) -> Bool` |  |
| `starts_with(String s, String start) -> Bool` |  |
| `ends_with(String s, String end) -> Bool` |  |
| `count(String s, String part) -> Int` | occurrences that do not overlap; 0 for an empty part |
| `replace(String s, String part, String by) -> String` | every occurrence, from the left; an empty part changes nothing |
| `to_upper(String s) -> String` | ASCII letters |
| `to_lower(String s) -> String` | ASCII letters |
| `trim_start(String s) -> String` | without space, tab, LF, CR, VT, FF at the start |
| `trim_end(String s) -> String` | ... at the end |
| `trim(String s) -> String` | ... at both |

## std.math

Constants: `PI`, `E` (`Float`), `MAX_INT`, `MIN_INT`. `Int` functions stop the
program on overflow like `Int` arithmetic, except the `wrapping_` ones; `Float` functions follow IEEE-754 and never stop.

| Function | |
|---|---|
| `abs(Int x) -> Int` | **stops** for `MIN_INT`: the result does not fit |
| `min(Int a, Int b) -> Int` |  |
| `max(Int a, Int b) -> Int` |  |
| `clamp(Int x, Int low, Int high) -> Int` | `low` when the range is empty |
| `sign(Int x) -> Int` | -1, 0 or 1 |
| `gcd(Int a, Int b) -> Int` | never negative; **stops** when the result does not fit (`gcd(MIN_INT, 0)`) |
| `pow(Int base, Int exponent) -> Int` | **stops** on overflow; a negative exponent gives 0, or 1 / -1 for the bases 1 and -1, and **stops** (division by zero) for base 0 |
| `wrapping_add(Int a, Int b) -> Int` | `a + b` modulo 2^64: what does not fit wraps around, for hashes and random numbers |
| `wrapping_sub(Int a, Int b) -> Int` | `a - b` in the same way |
| `wrapping_mul(Int a, Int b) -> Int` | `a * b` in the same way |
| `absf(Float x) -> Float` |  |
| `minf(Float a, Float b) -> Float` | NaN when either is |
| `maxf(Float a, Float b) -> Float` | NaN when either is |
| `clampf(Float x, Float low, Float high) -> Float` | NaN when any is |
| `is_nan(Float x) -> Bool` |  |
| `is_finite(Float x) -> Bool` |  |
| `sqrt(Float x) -> Float` | correctly rounded; NaN below zero |
| `powf(Float x, Int exponent) -> Float` | repeated multiplication; `powf(x, 0)` is 1.0 |
| `trunc(Float x) -> Float` | toward zero |
| `floor(Float x) -> Float` |  |
| `ceil(Float x) -> Float` |  |
| `round(Float x) -> Float` | halves away from zero |

The last four return a `Float` that is a whole number; for an `Int` use
`convert.float_to_int`. A result of zero is `0.0`, never `-0.0`, except that an
argument beyond 2^52 is returned as it is. There are no trigonometric,
exponential or logarithmic functions and no random numbers yet.

## std.convert

| Function | |
|---|---|
| `int_to_string(Int x) -> String` |  |
| `float_to_string(Float x) -> String` | what `io.print` writes, so at most 6 digits after the point: **not exact** |
| `bool_to_string(Bool x) -> String` |  |
| `char_to_string(Char c) -> String` |  |
| `char_to_int(Char c) -> Int` | 0..255 |
| `int_to_char(Int code, Char fallback) -> Char` | fallback outside 0..255 |
| `bool_to_int(Bool x) -> Int` |  |
| `int_to_bool(Int x) -> Bool` | not zero |
| `int_to_float(Int x) -> Float` | as the language does by itself |
| `float_to_int(Float x, Int fallback) -> Int` | toward zero; fallback for NaN and what no `Int` can hold |
| `is_int(String s) -> Bool` | `[+\|-]digits` in the range of `Int`, nothing else |
| `string_to_int(String s, Int fallback) -> Int` |  |
| `is_bool(String s) -> Bool` | `true` or `false` |
| `string_to_bool(String s, Bool fallback) -> Bool` |  |
| `is_float(String s) -> Bool` | `[+\|-]digits[.digits][e[+\|-]digits]`, nothing else |
| `string_to_float(String s, Float fallback) -> Float` | the nearest `Float`, however long the text; `inf` when too large |

Text that is not of the form gives the fallback. `"inf"` and `"nan"` are not
accepted, spaces neither (use `string.trim`).

## std.memory

```astra
memory.Block b = memory.alloc(100);
memory.set(b, 5, 42);
memory.release(&b);
```

A `Block` is `count` elements of `Int`, a `StringBlock` the same of `String`.
Elements are 8 bytes and aligned to 8; another alignment, bytes and raw addresses
are not available. Positions are checked against `count`. **Not** checked: use of
another copy of a block after `release` or `resize`, and of an address from
`address` after either.

| Function | |
|---|---|
| `alloc(Int count) -> Block` | all 0; **stops** for a negative count |
| `release(Ptr[Block] b)` | frees it and leaves an empty block; an empty one may be released |
| `get(Block b, Int i) -> Int` | **stops** outside |
| `set(Block b, Int i, Int value)` | **stops** outside |
| `address(Block b, Int i) -> Ptr[Int]` | of an element; valid until `release` or `resize`; **stops** outside |
| `fill(Block b, Int value)` |  |
| `copy(Block to, Int at, Block from)` | all of `from`, to position `at`; **stops** when it does not fit |
| `resize(Ptr[Block] b, Int count)` | keeps the elements, new ones are 0; the memory moves |
| `compare(Block a, Block b) -> Int` | -1, 0 or 1: first difference, then length |
| `equal(Block a, Block b) -> Bool` |  |
| `alloc_strings(Int count) -> StringBlock` | all `""` |
| `release_strings(Ptr[StringBlock] b)` | the block; the texts in it go when nothing else uses them |
| `get_string(StringBlock b, Int i) -> String` | **stops** outside |
| `set_string(StringBlock b, Int i, String value)` | **stops** outside |
| `resize_strings(Ptr[StringBlock] b, Int count)` |  |

Memory comes from the same heap as `new`; when the computer has none left, the program stops
with `astra: out of memory`.

## std.collections

```astra
#use std.collections

collections.List[Int] xs;                   // empty and ready
xs.push(3);
xs.push(1);
xs[0] += 10;
xs.sort();
for each (x, i in xs) { io.println(i, x); }

collections.Map[Int] ages;                  // from String to Int
ages.set("Ann", 31);
io.println(ages.get("Bob", -1), ages.has("Ann"));

xs.free();
ages.free();
```

`List[T]`, `Queue[T]` and `Map[T]` hold any type: numbers, text, structs, pointers, other lists
(`List[List[Int]]`). An array goes in as a field of a struct. A variable of one starts empty,
without a call. `free` gives the memory back; afterwards it is empty and can be used again. A
copy of the struct (`let b = a;`, a parameter without `Ptr`) shares the elements until one of
the two grows, so use only one of them, hand over `&a`, or make a real copy with `a.copy()`.

| `List[T]` | |
|---|---|
| `xs[i]` | element i, to read and to write; **stops** outside |
| `len() -> Int` | how many |
| `push(T value)` | at the end |
| `pop() -> T` | takes the last one; **stops** when empty |
| `last() -> T` | **stops** when empty |
| `insert(Int i, T value)` | before position `i`; `i` may be the count; **stops** outside |
| `remove(Int i) -> T` | the ones after it move down; **stops** outside |
| `add(Ptr[List[T]] other)` | the elements of the other list at the end |
| `copy() -> List[T]` | a list with elements of its own |
| `find(T value) -> Int` | first position or -1; `T` needs `==` |
| `has(T value) -> Bool` | |
| `sort()` | smallest first; `T` needs `<` |
| `reverse()` | |
| `reserve(Int room)` | room for that many without moving |
| `clear()` | keeps the memory |
| `free()` | |
| `at(Int i) -> Ptr[T]` | `&xs[i]`: valid until the list grows or is freed |

| Function | |
|---|---|
| `sort_by[T, By](Ptr[List[T]] list)` | in the order of the struct `By`, see below |
| `parts(String s, String separator) -> List[String]` | always one more than separators |
| `joined(Ptr[List[String]] list, String separator) -> String` | |

For types without `<`, or another order, write a struct with a function `less`:

```astra
struct ByAge {
    Int unused;
    process less(Person a, Person b) -> Bool { return a.age < b.age; }
}

collections.sort_by[Person, ByAge](&people);
collections.sort_by[String, collections.Alphabet](&names);
```

Sorting takes n log n steps always, and equal elements keep their order.

| `Alphabet` | an order for text: byte by byte |
|---|---|
| `less(String a, String b) -> Bool` | |

| `Queue[T]` | first in, first out |
|---|---|
| `push(T value)` | at the back |
| `pop() -> T` | from the front; **stops** when empty |
| `peek() -> T` | the one `pop` would take; **stops** when empty |
| `len() -> Int`, `free()` | |
| `q[i]`, `for each` | 0 is the front |
| `at(Int i) -> Ptr[T]` | `&q[i]`: valid until the queue grows or is freed |

| `Map[T]` | from `String` to `T` (hash table) |
|---|---|
| `set(String key, T value)` | adds or replaces |
| `get(String key, T fallback) -> T` | the fallback when the key is not there |
| `has(String key) -> Bool` | |
| `find(String key) -> Int` | its position in `keys` and `values`, or -1 |
| `remove(String key) -> Bool` | false when it was not there; the last entry takes its position |
| `len() -> Int`, `free()` | |
| `keys`, `values` | two lists, to visit everything: `for each (k, i in m.keys) { ... m.values[i] ... }` |

### Before generics

The types below are from before a struct could have types in brackets. They stay as they are;
new programs use the ones above.

| Type | |
|---|---|
| `IntList`, `StringList` | arrays that grow; with `push`, `pop`, `last` also stacks |
| `IntQueue` | first in, first out (a ring that grows) |
| `IntMap` | from `String` to `Int` (hash table) |

Every one has `count`. For a size known in the source use a fixed array
(`Int[10]`), which is part of the language.

| Function | |
|---|---|
| `int_list_new() -> IntList` | empty, no memory yet |
| `int_list_free(Ptr[IntList] list)` |  |
| `int_list_push(Ptr[IntList] list, Int value)` | at the end |
| `int_list_pop(Ptr[IntList] list) -> Int` | the last one; **stops** when empty |
| `int_list_last(Ptr[IntList] list) -> Int` | **stops** when empty |
| `int_list_get(Ptr[IntList] list, Int i) -> Int` | **stops** outside |
| `int_list_set(Ptr[IntList] list, Int i, Int value)` | **stops** outside |
| `int_list_insert(Ptr[IntList] list, Int i, Int value)` | before position `i`; `i` may be the count |
| `int_list_remove(Ptr[IntList] list, Int i) -> Int` | the ones after it move down |
| `int_list_clear(Ptr[IntList] list)` | keeps the memory |
| `int_list_find(Ptr[IntList] list, Int value) -> Int` | first position or -1 |
| `int_list_sort(Ptr[IntList] list)` | smallest first, n log n always |
| `string_list_new() -> StringList` |  |
| `string_list_free(Ptr[StringList] list)` |  |
| `string_list_push(Ptr[StringList] list, String value)` |  |
| `string_list_pop(Ptr[StringList] list) -> String` | **stops** when empty |
| `string_list_last(Ptr[StringList] list) -> String` | **stops** when empty |
| `string_list_get(Ptr[StringList] list, Int i) -> String` | **stops** outside |
| `string_list_set(Ptr[StringList] list, Int i, String value)` | **stops** outside |
| `string_list_clear(Ptr[StringList] list)` |  |
| `string_list_find(Ptr[StringList] list, String value) -> Int` | first position or -1 |
| `split(String s, String separator) -> StringList` | always one part more than separators; the caller frees the list |
| `join(Ptr[StringList] list, String separator) -> String` |  |
| `int_queue_new() -> IntQueue` |  |
| `int_queue_free(Ptr[IntQueue] queue)` |  |
| `int_queue_push(Ptr[IntQueue] queue, Int value)` | at the back |
| `int_queue_pop(Ptr[IntQueue] queue) -> Int` | from the front; **stops** when empty |
| `int_queue_peek(Ptr[IntQueue] queue) -> Int` | the one `pop` would take; **stops** when empty |
| `int_map_new() -> IntMap` |  |
| `int_map_free(Ptr[IntMap] map)` |  |
| `int_map_has(Ptr[IntMap] map, String key) -> Bool` |  |
| `int_map_get(Ptr[IntMap] map, String key, Int fallback) -> Int` | fallback when the key is not there |
| `int_map_set(Ptr[IntMap] map, String key, Int value)` | adds or replaces |
| `int_map_remove(Ptr[IntMap] map, String key) -> Bool` | false when it was not there; the last entry takes its position |
| `int_map_key(Ptr[IntMap] map, Int i) -> String` | entry by position, 0 to `count - 1`, in the order added until something is removed; **stops** outside |
| `int_map_value(Ptr[IntMap] map, Int i) -> Int` | the value of that entry; **stops** outside |

Not there, because each would have to be written again for every type: lists of
`Float` or of structs, maps with other keys or values.

## std.fs

```astra
fs.File f = fs.open_read("notes.txt");
if (fs.is_open(f)) {
    while (!fs.at_end(&f)) { io.println(fs.read_line(&f)); }
    fs.close(&f);
}
```

Paths are UTF-8, relative to the current folder; `/` and
`\` both work. At most 64 files are open at a time. `write` holds nothing back.
A closed `File`, or a copy of one, is refused by every function and never means
a file opened later; files still open at the end are closed by Windows. A file
opened for reading cannot be written and the other way round.

| Function | |
|---|---|
| `ok() -> Bool` | did the last `read_file`, `read` or `read_line` work? |
| `read_file(String path) -> String` | at most 64 MiB; `""` and `ok()` false when it cannot be read |
| `write_file(String path, String data) -> Bool` | replaces or makes the file |
| `append_file(String path, String data) -> Bool` |  |
| `exists(String path) -> Bool` | file or directory |
| `is_directory(String path) -> Bool` |  |
| `make_directory(String path) -> Bool` | one level; true when it is there already |
| `remove_directory(String path) -> Bool` | an empty one |
| `remove_file(String path) -> Bool` | false when absent, a directory or in use |
| `open_read(String path) -> File` |  |
| `open_write(String path) -> File` | empties or makes the file |
| `open_append(String path) -> File` | writes go to the end; makes the file |
| `is_open(File f) -> Bool` | did `open_...` work, and is it not closed? |
| `write(File f, String data) -> Bool` | all of it, or false |
| `read(Ptr[File] f, Int most) -> String` | at most `most` and at most 16384 bytes; `""` at the end |
| `read_line(Ptr[File] f) -> String` | without LF or CR LF; `""` at the end |
| `at_end(Ptr[File] f) -> Bool` | everything read? True for a File that is not open |
| `close(Ptr[File] f) -> Bool` | false when it was not open |

There is no listing of a directory, no rename, no seek, no size or time of a
file.

## std.sys

Other programs, and the system this one runs on.

```astra
sys.run("git status");                      // wait for it; its exit code
String text = sys.output("git --version");  // what it wrote
sys.App game = sys.execute("game.exe");     // start it and go on
if (sys.running(game)) { sys.stop(game); }
```

A command is one line, as typed in a terminal. Windows looks for the program beside
this one, in the current folder and along `PATH`; `.exe` may be left out. No shell
reads the line: `*`, `>` and `|` mean nothing, and `dir` is no program. `shell` is for
those. What does not come from the program itself, such as a file name or what a user
typed, goes into a command through `quote`, and never into `shell`, where it could
become a command of its own.

| Function | |
|---|---|
| `run(String command) -> Int` | waits; the exit code, or -1 when it did not start. It has the input and output of this program |
| `shell(String command) -> Int` | the same for a line that `cmd.exe` reads |
| `output(String command) -> String` | waits; what it wrote to its standard output, without the last line end |
| `shell_output(String command) -> String` | the same for a line that `cmd.exe` reads |
| `ok() -> Bool` | did the program of the last `output`, `shell_output` or `capture` run and end with 0? |
| `capture(String command, Int milliseconds) -> Result` | waits, at most so long (0: for ever), then stops it with all that it had started |
| `quote(String argument) -> String` | one argument, so that the program gets exactly this text |
| `execute(String command) -> App` | starts it and goes on; it shares input and output with this program and may outlive it |
| `execute_to(String command, String out_file, String err_file) -> App` | the same with empty input and its output in files; with `err_file` `""` the errors go to `out_file` as well |
| `started(App a) -> Bool` | did it start? |
| `running(App a) -> Bool` | |
| `wait(App a) -> Int` | until it ends; the exit code, or -1 when it did not start |
| `wait_for(App a, Int milliseconds) -> Bool` | at most so long; has it ended? |
| `exit_code(App a) -> Int` | -1 while it runs and when it did not start |
| `stop(App a) -> Bool` | ends it and all that it had started, at once: nothing is saved, the exit code is 1; true when it has ended |
| `id(App a) -> Int` | the number in the Task Manager, or -1 |
| `argument_count() -> Int` | the words after the name of this program |
| `argument(Int i) -> String` | `argument(0)` is the first of them; `""` when there is none |
| `program_path() -> String` | this program |
| `process_id() -> Int` | its number |
| `exit(Int code)` | ends this program now |
| `sleep(Int milliseconds)` | |
| `ticks() -> Int` | milliseconds since the system started; for durations |
| `current_directory() -> String` | |
| `change_directory(String path) -> Bool` | |
| `os() -> String` | the system this program was made for: `"windows"`, the only one so far |
| `cpu_count() -> Int` | threads that can run at the same time |
| `env(String name) -> String` | an environment variable; `""` when there is none |
| `has_env(String name) -> Bool` | |
| `set_env(String name, String value)` | for this program and those it starts from then on; `""` removes it |
| `user_name() -> String` | |
| `computer_name() -> String` | |
| `home_directory() -> String` | |
| `temp_directory() -> String` | |

`Result` has `started`, `timed_out`, `code` (-1 when there is none), `out` and `err`
(at most 64 MiB each; more is given as `""`). `capture` and `output` keep the text in
two files in `temp_directory()` while the program runs.

An `App` is a number and can be copied. At most 256 can be open: one that has ended
counts until `running`, `wait` or `wait_for` has said so. Its exit code is known until
about 255 more were started.

**Some programs only hand over** to another one that Windows starts, and end: the
Notepad and other Store apps of Windows 11, a browser or an editor that is open
already. Such an `App` has ended at once, `running` is false, and `stop` cannot reach
the window. There is no way here to stop a program that this one did not start.

## Runtime functions behind it

Declared in the modules (`process __name(...);`, `LANGUAGE_SPEC.md` 4a) and
implemented in `runtime/runtime.asm`. They are internal: only what cannot be
written in Astra, without the checks that the modules add.

| Module | Functions |
|---|---|
| `std.io` | `__read_line`, `__ok` |
| `std.string` | `__len`, `__at`, `__sub`, `__concat`, `__chr`, `__ord`, `__sb_*`, `__exit` |
| `std.math` | `__trunc`, `__sqrt` |
| `std.convert` | `__len`, `__at`, `__fmt_float`, `__trunc`, `__chr`, `__ord`, `__sb_*` |
| `std.memory` | `__mem_new`, `__mem_at`, `__mem_new_s`, `__mem_at_s`, `__exit` |
| `std.collections` | `__len`, `__at`, `__sub`, `__sb_*`, `__exit`, `__mem_new[T]`, `__mem_at[T]`, `__words[T]`, `__wmul`; else memory through `std.memory` |
| `std.fs` | `__ok`, `__read`, `__write`, `__exists`, `__is_dir`, `__remove`, `__mkdir`, `__rmdir`, `__open`, `__fread`, `__fwrite`, `__close`, `__len`, `__at`, `__sub`, `__sb_*` |
| `std.sys` | `__run`, `__run_to`, `__prog_*`, `__argc`, `__argv`, `__self`, `__exit`, `__my_id`, `__cpus`, `__cwd`, `__chdir`, `__getenv`, `__setenv`, `__sleep`, `__ticks`, `__ok`, `__read`, `__remove`, `__len`, `__at`, `__sub`, `__sb_*` |

New in Stage 11: `__read_line`, `__concat`, `__chr`, `__ord`, `__trunc`,
`__sqrt`, `__fmt_float`, `__mem_*`, `__is_dir`, `__rmdir`, `__open`, `__fread`,
`__fwrite`, `__close`, and `__canon` for the compiler. `process __mem_new[T](Int words) -> Ptr[T];`
and `process __mem_at[T](Ptr[T] p, Int words) -> Ptr[T];` are the same two functions for any
pointer, counted in units of 8 bytes; `__words[T]()` is how many of them a `T` takes, a
number that the compiler puts in. `+` and `+=` on text use
`__concat`, `__append`, `__append_to`, `__spaced`, `__fmt_float`, `__text_int`, `__text_bool` and `__text_char`. The library uses the
string builders 16 to 20 and the runtime 23; a program has 0 to 15.
