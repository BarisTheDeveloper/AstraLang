# Stage 7: the IR optimiser

`compiler/iropt.asm` rewrites the verified module in place; the result is
verified again (`ir_codegen` reports "the optimiser produced invalid IR" if it
ever fails). `--no-opt` turns it off. It is block-chain local: a block merged
into its only predecessor is optimised with it, and nothing is carried across a
real control-flow edge.

## Passes and why each is correct

| Pass | What it does | Why it is safe |
|---|---|---|
| Jump threading | a block holding only `br X` is skipped | the block has no effect; block 0 is never redirected and cycles are detected |
| Same-target `cbr` | becomes `br` | the condition is a value already computed |
| Unreachable blocks | removed | BFS from block 0 |
| Block merging | `br B` where B has one predecessor | no other path enters B |
| Load forwarding (locals) | reuse the value stored or loaded earlier | only locals whose address is never taken; values are block-local |
| Load forwarding (globals) | same for globals | forgotten at every `call`, `stind`, `copy`, `zero` |
| Dead stores | an overwritten or re-stored value is dropped | no reader in between |
| Constant branch | `cbr` on a constant becomes `br` | the other edge can never run |
| Constant folding | Int add, sub, mul, and, or, xor, shl, shr, div, mod, compares, `itof` | wraps like the machine; div/mod only for a non-zero divisor (-1 handled); shifts only for counts 0..63, so every trap stays |
| Identities | `x+0`, `x*1`, `x*0`, `x&0`, `x^x`, `x-x`, ... | exact for wrapping integers; never applied to Float |
| Common subexpressions | one copy of a pure computation per block chain | operands are immutable values |
| Dead code | unused pure instructions and stores to unread locals | only instructions that cannot trap, call, print, allocate or write through a pointer; Float division is pure |

Float values are never folded (rounding, NaN, signed zero, infinity).

## Not done

Cross-block propagation, loop-invariant code motion and inlining are not
implemented. Values are block-local in this IR, so each needs a dataflow
framework or a way to carry values between blocks first; neither was built.

## Tests

`tests/iropt/*.ast` pins the transformed IR of each pass
(`lower_test --opt`, which also verifies it). `tests/irrun/o_*` run the same
programs on the AST backend and the IR backend with and without the optimiser;
`tools/run_ir_tests.sh --no-opt` runs every executable fixture unoptimised.
