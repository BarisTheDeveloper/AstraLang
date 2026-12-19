# Standard Library

The runtime is freestanding: it talks to `kernel32` directly and has no CRT.
The library surface is deliberately tiny, and every symbol listed here is
actually implemented and exercised by the test suite.

## std.io  (implemented)

| Call | Behaviour |
|------|-----------|
| `io.print(x)` | write `x` to stdout, no newline |
| `io.println(x)` | write `x` followed by `\n` to stdout |
| `io.eprint(x)` | write `x` to stderr, no newline |
| `io.eprintln(x)` | write `x` followed by `\n` to stderr |

Accepted argument types: `Int`, `Float`, `Bool`, `Char`, `String`. The printer
is chosen from the static type, so no boxing or runtime type inspection is
involved. `eprint*` switches the runtime output target for the duration of the
call and restores it, so stdout ordering is unaffected.

Runtime entry points generated code may call (stable ABI, C-free):

```
astra_print_str(rcx = ptr, rdx = len)
astra_print_int(rcx = value)
astra_print_bool(rcx = 0/1)
astra_print_char(rcx = byte)
astra_print_float(xmm0 = double)
astra_print_nl()
astra_str_eq(rcx = a, rdx = alen, r8 = b, r9 = blen) -> rax = 0/1
astra_set_target(rcx = 1 stdout / 2 stderr)
astra_div_zero()                 ; message on stderr, exits 101
astra_halloc(rcx = bytes) -> rax ; behind `new`
astra_hfree(rcx = ptr)          ; behind `delete`
astra_panic()                    ; message on stderr, exits 101
```

Integer `/` and `%` are compiled to a guarded sequence: a zero divisor calls
`astra_div_zero`, a divisor of `-1` negates instead of dividing, and only then
`idiv` runs. Float division is untouched IEEE-754 arithmetic, so `x / 0.0`
produces `inf`/`nan` and prints as such.

Float output uses six fractional digits with trailing zeros trimmed and
switches to scientific notation outside `[1e-4, 1e15)`. It is not a shortest
round-trip formatter, and it does not localise decimal separators.

## Planned modules (not present in any usable form)

`std.string`, `std.memory`, `std.math`, `std.collections`, `std.filesystem`,
`std.process`, `std.time`, `std.thread`, `std.net`, `std.http`, `std.db`,
`std.security`, `std.system`, `std.ipc`, `std.ezhttp`.

The source tree contains empty directories with these names so that the layout
is visible, but **no code exists behind them**. `#use std.math` is accepted by
the parser and adds nothing.

## Gaps

* No formatting API (width, padding, hex, precision).
* No string building, splitting or conversion functions.
* No `Result`/error type; `astra_panic` is the only failure path.
