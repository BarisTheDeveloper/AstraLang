# Runtime interface of generated code

The standard library is described in [STDLIB.md](STDLIB.md). This file keeps what
the compilers' output calls directly. The runtime is freestanding: it talks to
`kernel32` and has no CRT.

`io.print`, `io.println`, `io.eprint` and `io.eprintln` are part of the language.
The printer is chosen from the static type, so nothing is boxed or inspected at
run time. `eprint*` switches the output target for the duration of the call.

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
