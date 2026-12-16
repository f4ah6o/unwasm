# username/wasm2moon
## Proving optimization guards

Run `moon prove` from the module root with Z3 on PATH (Ubuntu: `sudo apt install z3`).
Linux CI requires a successful run with at least 42 proved goals (ratchet). Z3 is only
needed for proofs, not for normal builds, tests, or generated programs.

`internal/div_guard` checks the shared i32/i64 signed division guard: success
requires a nonzero divisor fact and excludes the MIN / -1 pair. This assumes
sound range facts and the correct MIN argument; it does not prove range
inference or generated code. Keep `moon test` as a separate check.

`internal/lemmas` contains the mathematical lemmas for the recovery rules
(FV-01..FV-06): a single loop iteration of the store-forwarding rule, the
upper-32-bit predicate used by R05, signed/zero extension round trips (R02),
the parallel-copy origin map, the bit-count invariant (R01), and the XOR
truth table used by R03 (Complement).

`internal/lemmas/p5/*.mbtp` adds the Phase 5 value-level lemmas for the
independent SSA reduction rules (a separate proof-only package with logic-side
`.mbtp` models, one goal per lemma with the default proof prelude):

- **R01 Count64** (`r01_*`): for a zero-extended i32 operand, the i64 population
  count equals the i32 count; the i64 leading-zero count is the i32 count plus
  32; the i64 and i32 trailing-zero counts agree except at the zero input, where
  the i64 count is 32 larger (rules that switch width must reject that case or
  keep the correction).
- **R02 extend/wrap** (`r02_*`): sign and zero extension agree on the low 32
  bits, and they differ exactly when the i32 sign bit is set.
- **R03 Complement** (`r03_*`): i32 complement is range-preserving and an
  involution; `eqz(eqz(x))` is the 0/1 `ne0`; `eqz` of every i32 comparison is
  its dual comparison (`eqz(lt) = ge`, ...); i64 complement `-1 - x` is an
  involution.
- **R04 shift amount** (`r04_*`): sign/zero extension preserves the low 6 bits
  used by i64 shifts; wrapping to i32 preserves the low 6/5 bits used by shifts;
  an amount already in range needs no further masking.
- **R05 upper-32-zero** (`r05_*`): `extend_u(wrap(x)) = x` holds exactly for
  `0 <= x <= 2^32 - 1`, so a sound `umax <= 0xffffffff` fact implies the
  identity; clz/ctz results are in [0, 64] and therefore satisfy the pass's
  syntactic upper-32-zero witness.

`internal/lemmas/p9/*.mbtp` adds the Phase 9 value-level lemmas for the
independent optimization passes `constprop`, `cse`, `dce` and `range`
(`internal/ssa_pass`). They are also a separate proof-only package (15 goals):

- **wrap/range guards** (`p9_wrap_*`, `p9_shl_range`, `p9_shr_u_range`): i32
  wrap of `add`/`sub`/`mul`-by-16 is the mathematical result when no overflow
  or underflow occurs; shl by 4 (multiplication by 16) stays within a shifted
  bound; `shr_u` by 4 is monotone. These are the conditions under which the
  `range` pass narrows an unsigned range instead of falling back to top.
- **low bits** (`p9_low_bits_bound`): the low 4 bits of any i32 value are at
  most 15 (arithmetic model for `x & 0xf`'s `umax` and `known_zero` upper bits).
- **signed conversions** (`p9_sint32_range`, `p9_sext8_range`,
  `p9_sext16_range`, `p9_extend_u_range`): the signed range derived from an
  unsigned range and the `extend8_s`/`extend16_s`/`extend_i32_u` ranges.
- **select/traps** (`p9_select_nonzero`, `p9_select_zero`,
  `p9_rem_min_minus_one_safe`): a constant select condition picks the modeled
  branch; `div_s` traps on a zero divisor or MIN/-1 while `rem_s` traps only on
  a zero divisor (`rem_s(MIN, -1) = 0` is not folded away into a trap).

Still value-level models: they do not prove the whole dataflow (joins, loops),
the bitwise `known_zero`/`known_one` transfer for and/or/xor/rotates (the
arithmetic low-bits bound is the proved instance), arbitrary shift amounts, trap
preservation of the whole program, or that generated code matches the model.
See `docs/ssa/design.md` §12.29.

Phase 10 (`addr` / `bce` / `load-fwd` / `store-elim` / `licm`) adds **no new
`moon prove` lemmas** in this change: no SMT solver was available in the
implementation environment, so the proof package was not extended and the CI
ratchet remains **42 proved goals**. The unproved assumptions are listed in
`docs/ssa/design.md` §12.30 and `docs/ssa/memory-effects.md` §13: soundness of
the range facts, the BCE bound `umax + offset + width <= min_pages * 65536`
implying no trap, trap inclusion of the checked wrapper for offset=0
`mem_addr` elision, LICM purity/dominance, and generated-code correspondence.
They are covered by counterexample tests (OOB, u32 wrap, 0-page memory, alias,
partial-width stores, call/grow/atomic barriers, zero-trip/early-exit loops) and
by the differential e2e suite. Pending lemmas (to be added when a solver is
available, raising the ratchet at that time): BCE non-trap, offset=0 address
elision trap equivalence, and offset folding without wrap.

These are **value-level models**: they do not prove that the generated code
matches the model, that operands are evaluated exactly once, that
trap/evaluation order is preserved, that the range facts (`umax`, `known_zero`,
...) are sound, or that the pass wiring/application counts are correct. The
`known_zero` mask branch of R05 needs a bitwise semantics and is not proved.
The R03 lemmas model all-ones xor as the arithmetic complement (`2^32 - 1 - u`
and `-1 - x`); lifting FV-06's per-bit truth table to that whole-word identity
is a hand proof, not a machine proof. The R03 zero test after `xor` with a
constant and the R05 popcnt syntactic witness are not proved either. The R01
count models are the digit-sum / threshold / divisibility formulas, and their
correspondence to the MoonBit `clz`/`ctz`/`popcnt` builtins is assumed. The
production code does not import `internal/lemmas` (checked by review; no import
rule enforces this today).
The proofs are checked in the default unbounded-integer proof prelude, which is
what CI runs. The optional machine-integer prelude is not part of CI; it stays
green for `internal/div_guard` and `internal/lemmas` (11 existing goals), but it
is not fully green for the Phase 5 package with this toolchain version. The
Phase 9 package is checked in the default prelude (like Phase 5).
`moon prove` cannot produce counterexamples: a false theorem ends in a
timeout/unknown failure, and a run only reports the first failing goal, so
"no counterexample" also depends on differential tests; only a fully green run
counts as a proof.

Phase 11 (`expr`, expression recovery) adds **no new `moon prove` lemmas**:
Z3 was not available in the implementation environment, so the
proof package was not extended and the CI ratchet remains **42 proved goals**.
`expr` is a lower-time plan only (SSA IR is unchanged); the unproved scope is the
dataflow soundness of use counts / Region / dominance, the purity classification
matching the lowering, the cost/depth/budget bounds preventing code bloat, and
the preservation of evaluation/trap order in general. See `docs/ssa/design.md`
§12.31 and `docs/ssa/memory-effects.md` §14. These are covered by whitebox
tests (ON/OFF goldens, no duplicate evaluation, no inlining of effect/trap ops,
Region/LICM interactions, and a >240-character pure expression that is still
inlined) and by the differential e2e S11 cases.
