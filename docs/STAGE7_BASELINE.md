| arith | 63 | 2 | 43 | 2956 | 5120 | 482 |
| array | 67 | 0 | 47 | 6985 | 38912 | 318 |
| branch | 65 | 1 | 38 | 4517 | 5120 | 648 |
| calls | 63 | 0 | 40 | 2867 | 5120 | 142 |
| float | 54 | 4 | 34 | 3211 | 5120 | 884 |
| loop | 64 | 12 | 27 | 2313 | 5120 | 132 |
| ptr | 62 | 2 | 34 | 3075 | 5120 | 153 |
| recur | 68 | 0 | 37 | 3735 | 5120 | 291 |
| string | 66 | 0 | 35 | 3768 | 5120 | 212 |
| struct | 59 | 6 | 34 | 4698 | 5632 | 285 |
| largefn | 63 | 0 | 5672 | 2097849 | 388608 | 65 |
| manyfn | 59 | 0 | 105 | 155208 | 30208 | 81 |
| largesrc | 142 | 3 | 33282 | 3877061 | 796672 | 52 |

## IR backend, debug (`--ir`)

| program | front | codegen | nasm+link | asm B | exe B | run ms |
|---|---|---|---|---|---|---|
| arith | 60 | 4 | 32 | 3436 | 5120 | 477 |
| array | 64 | 1 | 46 | 8654 | 38912 | 418 |
| branch | 69 | 0 | 45 | 4957 | 5120 | 667 |
| calls | 62 | 0 | 42 | 3604 | 5120 | 146 |
| float | 59 | 3 | 37 | 4189 | 5120 | 808 |
| loop | 55 | 4 | 35 | 3011 | 5120 | 148 |
| ptr | 54 | 12 | 28 | 4645 | 5120 | 160 |
| recur | 55 | 0 | 40 | 3921 | 5120 | 247 |
| string | 65 | 0 | 40 | 4749 | 5632 | 252 |
| struct | 64 | 2 | 42 | 6424 | 5632 | 391 |
| largefn | 68 | 3 | 711 | 1857700 | 344576 | 66 |
| manyfn | 64 | 1 | 129 | 175437 | 36352 | 66 |
| largesrc | 151 | 3 | 1529 | 3779755 | 718336 | 65 |

## Findings

* **The compile-time bottleneck was `nasm -g`, not code generation.** The same
  2.6 MB of IR-backend text assembled in 15 s with `-g` and 1 s without
  (superlinear in the size of one function: 14 MB took 15 s, 27 MB 59 s, 53 MB
  200 s). Lowering plus code generation take milliseconds even for 27 MB of
  text. The AST backend has the same problem (`largesrc`: 33 s of nasm).
  Fixed in `f779b2c` for the IR backend: text above 512 KiB is assembled
  without `-g` (10 MB: 4 s, 27 MB: 10 s). The IR backend's text has no source
  lines to map to, so the debug information is of no use for it anyway.
* **Run time: the IR backend is no faster than the AST backend on integer code.**
  `arith`, `branch`, `calls`, `recur`, `loop`, `float` are within about 10 percent of each other (an early single run showed `float` at 4.6 s vs 1.7 s; that was first-run cost, medians show 884 vs 808 ms); only `array`, `string`
  and `struct` are slower on the IR backend. The Stage 6
  generated code keeps every value in `rax` and spills locals to the frame, as
  the AST backend does.
* **Code size.** The IR text is 10 to 80 percent larger than the AST text for
  the same program (`array`: 6985 vs 8654 bytes), because each value moves
  through `rax` and a destination register.
* The 100-statement `&&` stress source of Stage 6 costs about 260 bytes of text
  per `&&` (`mov` chains through `rax`).

## What this baseline says to do

1. Remove the loads and stores of scalar locals (keep them in registers).
2. Stop routing every value through `rax`; use two-address instructions with
   the operands and destination where they live.
3. Fuse comparisons with the branches that consume them; drop `jmp` to the
   next block.
4. Keep `Float` values in XMM registers.
5. Clean the IR first (forwarding, folding, dead code, branches), so that the
   code generator sees less.
