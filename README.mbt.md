# username/wasm2moon
## Proving optimization guards

Run `moon prove` from the module root with Z3 on PATH (Ubuntu: `sudo apt install z3`).
Linux CI requires a successful run with at least 12 proved goals (ratchet). Z3 is only
needed for proofs, not for normal builds, tests, or generated programs.

`internal/div_guard` checks the shared i32/i64 signed division guard: success
requires a nonzero divisor fact and excludes the MIN / -1 pair. This assumes
sound range facts and the correct MIN argument; it does not prove range
inference or generated code. Keep `moon test` as a separate check.

`internal/lemmas` contains the mathematical lemmas for the recovery rules
(FV-01..FV-06): a single loop iteration of the store-forwarding rule, the
upper-32-bit predicate used by R05, signed/zero extension round trips (R02),
the parallel-copy origin map, the bit-count invariant (R01), and the XOR
truth table used by R03 (Complement). These are **value-level models**: they
do not prove that the generated code matches the model, that operands are
evaluated exactly once, that trap/evaluation order is preserved, that the
range facts (`umax`, `known_zero`, ...) are sound, or that the pass wiring is
correct. The production code does not import `internal/lemmas` (checked by review; no import rule enforces this today).
`moon prove` cannot produce counterexamples: a false theorem ends in a
timeout/unknown failure, so "no counterexample" also depends on differential
tests.
