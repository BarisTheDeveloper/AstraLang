# Stage 7: registers and frames of the IR backend

## Promoted locals

Int, Bool, Char, String and pointer locals whose address is never taken may
live in `rbx r12 r13 r14 r15` for the whole function, ranked by references
weighted by 8^loop depth. A function with no calls promotes up to five, one with
calls four, so one callee-saved register stays free for temporaries. Float
locals are not promoted.

## Temporaries

Values are block-local; a forward scan gives each a location and frees it after
its last reader. Each instruction that destroys volatile registers (`call`,
`print`, `new`, `delete`, string equality) is counted, so a value's range is
checked in constant time:

* nothing destroys it: `r8`-`r11` (a Float: `xmm2`-`xmm5`);
* its last reader is a call-like instruction: `r10`/`r11` (string equality: `r11`);
* otherwise a callee-saved register, or a spill slot.

There is no eviction: a value keeps the place it got. `rax rcx rdx` (and
`rsi rdi` for copies) are scratch. No expression is rejected for lack of
registers.

## Instruction selection

* `add sub mul and or xor` work in the destination register when the operands
  are registers, slots or 32-bit immediates.
* A compare read only by the following `cbr` sets the flags and the branch
  uses `jcc`; branches fall through to the next block.
* Shifts by a constant 0..63 and divisions by a constant other than 0 and -1
  omit the run-time checks.
* Aggregates of at most 64 bytes are copied with quadword moves.
* Float arithmetic between xmm and slot operands stays in SSE registers.

## Frames

Locals in registers take no slot. Aggregates share slots by live range, and in
functions of up to 1024 locals so do scalars (the first fit is quadratic). A
local whose address escapes keeps its own slot. Probing, alignment and shadow
space are unchanged.

## Limits of this design

Operands pass through `rax` in many templates (calls, compares of spilled
values, field and index addressing), so the code is far from minimal; Float
locals stay in memory.
