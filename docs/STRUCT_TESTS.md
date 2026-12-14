# Struct test corpus (stage 3)

`tests/stage3_struct/` is the staging area for the struct work. It is **not**
wired into `tests/run_tests.sh`: the runner only scans `tests/run`,
`tests/runtime`, `tests/warnings` and `tests/diagnostics`, so nothing here can
turn the suite red before the features exist. Fixtures move out of here (see
§5) as the corresponding feature lands, and only then become part of the
suite.

Everything below was verified against commit `fb01e03` on branch
`stage3-wip` with the compiler built by `bash tools/build_compiler.sh`.

---

## 1. Layout

```
tests/stage3_struct/
  run/      12 fixtures: works today, .expected captured from a real run
  pending/   7 fixtures: rejected today, .expected hand-derived from the contract
  diag/     10 fixtures: .expected_err = first line the diagnostic must emit
```

Every `.ast` is a complete, self-contained program: `#use std.io` plus a
`process main() -> Void`, no includes, no external state.

Marker files follow the existing conventions (`tests/run_tests.sh`):

| Directory | Marker | Meaning |
|---|---|---|
| `run/` | `.expected` | stdout of `astra run`, after the `built …` line |
| `pending/` | `.expected` | stdout once the feature exists (**not verified by a run** — see §4) |
| `diag/` | `.expected_err` | first line of the diagnostic; `astra check` must exit 1 |

Each `diag/*.ast` also carries an `// EXPECT: error[…]: …` line as its first
comment, so the intent survives even if the marker file is lost.

---

## 2. Running them manually

**Run every command from the repository root.** `astra build`/`run` writes its
intermediates to `build/<base>.asm` using a path relative to the *current*
directory, so running from anywhere else fails with `error: NASM failed`
(exit 3) even for a fixture that is perfectly valid. This is a compiler
driver limitation, not a test failure.

```bash
cd /c/Users/baris/Desktop/AstraLang          # repo root, always
bash tools/build_compiler.sh                 # -> build/astra.exe
```

`astra run <file>` prints `built build\<base>.exe` as its first stdout line.
The runner strips that line (`tail -n +2`) and so must you; it is not part of
any `.expected`.

### 2.1 The `run/` group

```bash
for f in tests/stage3_struct/run/*.ast; do
  name=$(basename "$f" .ast)
  got=$(./build/astra.exe run "$f" 2>&1 | tail -n +2 | tr -d '\r')
  exp=$(tr -d '\r' < "${f%.ast}.expected")
  if [ "$got" = "$exp" ]; then
    echo "PASS $name"
  else
    echo "FAIL $name"; diff <(printf '%s\n' "$got") <(printf '%s\n' "$exp")
  fi
done
```

### 2.2 The `diag/` group

Same three assertions the real `diag_one` makes: `check` exits 1 and prints the
recorded first line, `build` fails, and no executable is left behind.

```bash
for f in tests/stage3_struct/diag/*.ast; do
  name=$(basename "$f" .ast)
  want=$(head -1 "${f%.ast}.expected_err" | tr -d '\r')
  out=$(./build/astra.exe check "$f" 2>&1); rc=$?
  rm -f "build/$name.exe"
  if [ $rc -eq 1 ] && printf '%s\n' "$out" | grep -qF "$want" \
     && ! ./build/astra.exe build "$f" >/dev/null 2>&1 \
     && [ ! -f "build/$name.exe" ]; then
    echo "PASS $name"
  else
    echo "FAIL $name (rc=$rc, wanted: $want)"
  fi
done
```

### 2.3 The `pending/` group

A pending fixture is *supposed* to fail. This loop reports the ones that have
started compiling, which is the signal to check the hand-written expectation
against real output and move the file to `run/`.

```bash
for f in tests/stage3_struct/pending/*.ast; do
  name=$(basename "$f" .ast)
  if ./build/astra.exe run "$f" >/dev/null 2>&1; then
    echo "FEATURE LANDED $name — compare, then move to run/"
    ./build/astra.exe run "$f" | tail -n +2 | diff - "${f%.ast}.expected"
  else
    echo "still blocked  $name"
  fi
done
```

### 2.4 Single fixture

```bash
./build/astra.exe run tests/stage3_struct/run/struct_nested_depth3.ast
./build/astra.exe check tests/stage3_struct/diag/unknown_field.ast
```

---

## 3. Status on `fb01e03` (measured, not assumed)

### 3.1 `run/` — 12/12 pass

| Fixture | Covers |
|---|---|
| `struct_one_field` | 1-field struct, offset 0, overwrite, field arithmetic |
| `struct_two_fields` | offsets 0/8, read-back in both orders, overwrite one field only |
| `struct_three_fields` | offsets 0/8/16, written out of order, packed into one number |
| `struct_field_arithmetic` | `+= -= *= /=`, `%`, comparisons, fields in larger expressions |
| `struct_two_instances` | two instances of one type, mutated one at a time |
| `struct_block_scope` | instances inside `if` / `while` / `for` bodies next to an outer local |
| `struct_float_bool` | `Float` and `Bool` fields, `Int`→`Float` widening through a field |
| `struct_layout_offsets` | `Char`/`Int`/`Float`/`Bool` field, no overlap, no spill into a guard local |
| `struct_field_argument` | `p.x` passed to a process, both operands, nested call |
| `struct_nested_depth2` | `o.inner.v`, neighbour field at a struct-dependent offset |
| `struct_nested_depth3` | depth 3 with plain fields before *and* after each nested member, two instances |
| `struct_zero_init` | uninitialised struct fields read as `0`, `.0`, `false` |

Two things this pins down that were previously unrecorded:

* **Nested structs already work** on `fb01e03`, depth 2 and 3, including
  forward-declared types and repeated instances. `docs/STAGE3_PROGRESS.md`
  lists them as "unverified"; they are now verified, which is why they live in
  `run/` and not in `pending/`. They are still *not* covered by the contract's
  declare-before-use rule — see §6.
* A `Float` field whose value is `0` prints as `.0` (not `0.0`) with this
  runtime's float formatter. `struct_zero_init.expected` records the real
  output; changing the formatter will require updating that file.

### 3.2 `pending/` — 7/7 rejected today

| Fixture | Blocker | Error today |
|---|---|---|
| `struct_copy_init` | `P b = a;` | `E0101` type mismatch |
| `struct_copy_assign` | `b = a;` | `E0101` type mismatch |
| `struct_copy_independence` | copy then mutate both sides | `E0101` type mismatch |
| `struct_copy_nested_depth2` | copy of a struct with a struct field | `E0101` type mismatch |
| `struct_copy_nested_depth3` | copy at depth 3, full flattened size | `E0101` type mismatch |
| `struct_param` | `f(Point p)` | `E0101` type mismatch |
| `struct_return` | `-> Point` | `E0108` + `E0101` |

All copies report `expected unknown, found unknown` because `types_assignable`
only compares primitive type ids — a `TY_STRUCT` id never equals another
`TY_STRUCT` id, so even a *valid* same-type copy is rejected. Both spellings of
copy are covered on purpose: fixing `P b = a;` without fixing `b = a;` would
leave `struct_copy_assign` red.

### 3.3 `diag/` — 6 pass, 4 red today

| Fixture | Expected | Today |
|---|---|---|
| `unknown_field` | `E0112` this struct has no such field | **pass** |
| `scalar_field_access` | `E0113` field access needs a struct value | **pass** |
| `scalar_to_struct` | `E0101` type mismatch | **pass** |
| `copy_mismatched_structs` | `E0101` type mismatch (init *and* assignment) | **pass** |
| `unknown_struct_type` | `E0111` unknown type name | **pass** |
| `struct_decl_in_function` | `E0100` syntax error | **pass** (cascades several `E0100`s; the contract wants one dedicated message) |
| `dup_field` | `E0117` duplicate struct or field name | **red** — accepted, `check` exits 0 |
| `dup_field_mixed` | `E0117` duplicate name across types | **red** — accepted |
| `self_referential` | `E0111` unknown type name | **red** — accepted *and builds* |
| `mutual_recursive` | `E0111` unknown type name | **red** — accepted *and builds* |

The four red ones are known open holes, not accidents of this corpus:
`E0117` has an emitter only for a duplicate *struct* (never for a duplicate
field, see `docs/FIX_STRUCT_NAMES.md` §0), and no code exists for a recursive
type at all. They are written the way the finished compiler must behave, so
they go green when validation lands and must not be softened to match today.

---

## 4. The `pending/*.expected` files are hand-derived

No compiler run produced them — the feature does not compile. Each value is
computed from the semantics in `docs/STAGE3_CONTRACTS.md` §3.4 (a copy is a
shallow byte copy of `size` bytes, so the two instances are independent) and
each nested case from §3.2 (offsets follow declaration order, size is the sum
of the field sizes rounded to 8).

That makes them a **specification, not evidence**. When a copy feature lands:
run the fixture, `diff` the real output against the file, and only accept the
result if the difference is a compiler bug — never paste the new output over
the old values to make it green.

---

## 5. What moves where, once the feature lands

`tests/run_tests.sh` auto-discovers by directory, so moving a `.ast` together
with its marker file is the whole wiring step. No runner change is needed for
any fixture below.

### 5.1 Struct copy lands → `tests/run/`

| From | To | Notes |
|---|---|---|
| `pending/struct_copy_init.ast` + `.expected` | `tests/run/struct_copy_init.*` | also proves the source is unchanged |
| `pending/struct_copy_assign.ast` + `.expected` | `tests/run/struct_copy_assign.*` | separate code path from initialisation |
| `pending/struct_copy_independence.ast` + `.expected` | `tests/run/struct_copy_independence.*` | **the** value-semantics test: fails if copy aliases |
| `pending/struct_copy_nested_depth2.ast` + `.expected` | `tests/run/struct_copy_nested_depth2.*` | |
| `pending/struct_copy_nested_depth3.ast` + `.expected` | `tests/run/struct_copy_nested_depth3.*` | |

### 5.2 Struct parameters / returns

Two outcomes, pick one per feature — do not leave them in `pending/`:

* **Contract decision stands** (`docs/STAGE3_CONTRACTS.md` §3.4: aggregate by
  value is unsupported, `E0202`): move `pending/struct_param.ast` and
  `pending/struct_return.ast` to `tests/diagnostics/` and replace their
  `.expected` with an `.expected_err` whose first line is
  `error[E0202]: unsupported: aggregate by value`. `E0202` is **not
  registered yet** — `%define E_AGGVAL 202` in `compiler/astra.inc`, a
  `codetab` entry + `CODE_COUNT` bump in `compiler/diagnostics.asm`, and the
  `codes:` list in `compiler/main.asm` all have to exist first, or emitting it
  calls `dg_ice`.
* **ABI extended to pass/return structs by value**: move them to `tests/run/`
  with their current `.expected` files.

### 5.3 Field-name and recursive-type validation lands → `tests/diagnostics/`

| From | To | Expected line |
|---|---|---|
| `diag/dup_field.ast` + `.expected_err` | `tests/diagnostics/struct_dup_field.*` | `error[E0117]: duplicate struct or field name` |
| `diag/dup_field_mixed.ast` + `.expected_err` | `tests/diagnostics/struct_dup_field_mixed.*` | `error[E0117]: duplicate struct or field name` |
| `diag/self_referential.ast` + `.expected_err` | `tests/diagnostics/struct_self_referential.*` | `error[E0111]: unknown type name` |
| `diag/mutual_recursive.ast` + `.expected_err` | `tests/diagnostics/struct_mutual_recursive.*` | `error[E0111]: unknown type name` |

If the implementation introduces a dedicated recursion code instead of `E0111`,
update the first line of those two `.expected_err` files in the same commit.
JSON-style prefixes are not used: the runner greps the literal first line.

### 5.4 Already green → move now, independently of any feature

These need nothing from the compiler; they can move as soon as the orchestrator
is ready to touch `tests/run` / `tests/diagnostics`:

| From | To |
|---|---|
| all 12 files in `run/` | `tests/run/` (same basenames; no clash with the existing `tests/run/struct_fields.ast`) |
| `diag/unknown_field.ast` | `tests/diagnostics/struct_unknown_field.*` (the name `docs/STAGE3_CONTRACTS.md` §11 already reserves) |
| `diag/unknown_struct_type.ast` | `tests/diagnostics/struct_unknown_type.*` (§11 already reserves it) |
| `diag/scalar_field_access.ast` | `tests/diagnostics/struct_scalar_field.*` |
| `diag/scalar_to_struct.ast` | `tests/diagnostics/struct_scalar_to_struct.*` |
| `diag/copy_mismatched_structs.ast` | `tests/diagnostics/struct_copy_mismatch.*` |
| `diag/struct_decl_in_function.ast` | `tests/diagnostics/struct_decl_in_function.*` (tighten to a single dedicated message then) |

`docs/STAGE3_CONTRACTS.md` §11 also asks for `tests/run/struct_nested.ast`;
`run/struct_nested_depth2.ast` and `run/struct_nested_depth3.ast` supersede it.

After moving anything, update §3 of this file, delete the emptied `pending/`
entries, and run `bash tests/run_tests.sh` from the repo root.

---

## 6. Known gaps this corpus does not close

* **`io.println(p)` on a whole struct is accepted today** and would print the
  struct's address; the contract wants `E0119` (operation not defined for
  aggregates), which is not registered. No fixture is shipped for it because
  it needs a code that does not exist yet — add `diag/struct_print.ast`
  together with `E0119` registration.
* **`==` / `!=` on structs reports `E0101`** today, not `E0119`; same blocker.
* **Declare-before-use is not enforced**: `struct Outer { Inner i; }` with
  `Inner` declared *after* `Outer` compiles today, and so does a recursive
  struct. The corpus declares every nested type before its user, so it stays
  valid whichever rule the compiler ends up enforcing.
* **No struct layout (byte-offset) assertion** is possible from the language
  yet — sizes and offsets are only observable indirectly, by writing fields and
  checking that neighbours are not corrupted, which is what
  `struct_layout_offsets` and `struct_nested_depth3` do.
* Globals of struct type, arrays of structs, struct literals, and
  struct-typed `const` are out of scope here (not implemented).
