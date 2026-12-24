# f4ah6o/unwasm

Translate WebAssembly binaries into MoonBit source packages ahead of time.

## Install the CLI

On Linux (x86_64 or ARM64) and macOS (Apple Silicon), use
[moon-binstall](https://github.com/f4ah6o/moon-binstall) to install a verified
binary. Add `$HOME/.local/bin` to `PATH` and choose **one** of these commands:

```sh
moon binstall f4ah6o/unwasm                  # latest GitHub Release
moon binstall f4ah6o/unwasm@v0.1.1           # specific GitHub tag
moon binstall f4ah6o/unwasm/cmd/main@0.1.1  # via Mooncakes metadata
```

On Windows x86_64, download `unwasm-windows-x86_64.exe` from
[GitHub Releases](https://github.com/f4ah6o/unwasm/releases/latest) and
rename it to `unwasm.exe` in a directory on `PATH`.

Alternatively, build from Mooncakes source with the native MoonBit toolchain.
The package is named `main`, so install to a separate directory first:

```sh
tmp=$(mktemp -d)
moon install f4ah6o/unwasm/cmd/main@0.1.1 --bin "$tmp"
mkdir -p "$HOME/.local/bin"
install -m 755 "$tmp/main" "$HOME/.local/bin/unwasm"
```

Try an empty, valid WebAssembly module:

```sh
printf '\000asm\001\000\000\000' > minimal.wasm
mkdir generated
unwasm minimal.wasm generated smoke
```

## Releasing

Configure the `MOONCAKES_TOKEN` Actions secret for the `f4ah6o` namespace.
Merge a new `version` in `moon.mod` into `main` and wait for CI. Merging
does not publish. To release the tested commit, move **only** `latest`:

```sh
git fetch origin main --no-tags
git tag -f latest origin/main
git push origin +refs/tags/latest:refs/tags/latest
```

Replace `origin/main` with the tested commit SHA if the branch has advanced.
Only a push of `latest` triggers publication. Actions creates an immutable
`vX.Y.Z` tag from the manifest, publishes native binaries under that version,
then publishes to Mooncakes. Never move or delete a version tag. To resume a
failed publication, rerun the workflow before moving `latest` again.

## Proving optimization guards

Run `moon prove` from the module root with Z3 on PATH (Ubuntu: `sudo apt install z3`).
Linux CI requires a successful run with at least 48 proved goals (ratchet). Z3 is only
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

`internal/lemmas/p10/*.mbtp` adds the Phase 10 value-level lemmas for the memory
and loop optimizations `addr`, `bce`, `load-fwd`, `store-elim`, and `licm`
(another separate proof-only package, 6 goals; CI ratchet **48 proved goals**):

- **address elision / folding** (`p10_addr_zero_offset_trap_inclusion`,
  `p10_offset_no_wrap`, `p10_bce_pages_bound`): when the checked access's bounds
  check is active, an address above `mem_addr`'s 0x7FFFFFF0 limit is
  out-of-bounds for every runtime memory (byte length at most 0x7FFF0000), so
  omitting `mem_addr(addr, 0)` preserves the trap; `umax + offset <= 0x7FFFFFF0`
  implies the folded `addr + offset` does not wrap; the 1..32767 page range
  keeps all effective addresses under the limit.
- **BCE non-trap** (`p10_bce_non_trap`): `umax + offset + width <= pages * 65536`
  implies the effective address is in bounds and under the `mem_addr` limit.
- **load-fwd / store-elim** (`p10_mem_non_shrinking_load_safe`,
  `p10_store_elim_trap_free`): a non-shrinking memory keeps a same-width access
  in bounds; a non-trapping wider same-address store covers the non-trapping
  narrower store.

Still unproved: soundness of the whole dataflow (range facts across joins and
loops), alias analysis beyond the same SSA value / same i32 constant, exact
byte-level memory contents, host re-entry behavior, LICM purity/dominance
lifted to the whole program, and generated-code correspondence. These are
covered by counterexample tests (OOB, u32 wrap, 0-page memory, alias,
partial-width stores, call/grow/atomic barriers, zero-trip/early-exit loops) and
the differential e2e suite; see `docs/ssa/design.md` §12.30 and
`docs/ssa/memory-effects.md` §13.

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
the proof package was not extended, so the CI ratchet remains the Phase 10
value of **48 proved goals** (Phase 10's `internal/lemmas/p10` contributes 6).
`expr` is a lower-time plan only (SSA IR is unchanged); the unproved scope is the
dataflow soundness of use counts / Region / dominance, the purity classification
matching the lowering, the cost/depth/budget bounds preventing code bloat, and
the preservation of evaluation/trap order in general. See `docs/ssa/design.md`
§12.31 and `docs/ssa/memory-effects.md` §14. These are covered by whitebox
tests (ON/OFF goldens, no duplicate evaluation, no inlining of effect/trap ops,
Region/LICM interactions, and a >240-character pure expression that is still
inlined) and by the differential e2e S11 cases.

Phase 12 (`P10-5` direct intra-chunk calls and `P10-6` loop store sinking, plus the
printer precedence fix) adds **no new `moon prove` lemmas**: the proof package was
not extended, so the CI ratchet remains **48 proved goals**. `P10-5` is a lowering
change (`f_<idx>(rt, ...)` for same-chunk non-override defined functions; cross-chunk,
imported and override targets stay on `rt.fn_sig_*`) whose unproved scope is the
chunk/override eligibility invariant. `P10-6` (`plan_loop_store_sink`) is a lower-time
plan (SSA IR is unchanged) whose unproved scope is the loop shape, single-store,
value/address/result relation, non-trapping BCE precondition, loop-exit placement and
shared-memory exclusion. These are covered by `internal/ssa_pass/phase12_wbtest.mbt`
(ON/OFF, shared/no-memory, multiple stores, mixed load, control-before-store,
nested-control, exit-branch, value mismatch, non-invariant address, trap-preserved,
no-backedge), root `ssa_wbtest.mbt` Phase 12 tests (OOB/shared stays in loop,
cross-chunk fallback, override target stays on fn_sig, P10-6 positive/OFF),
`tools/ssa_e2e` E61/E63 static expectations and self-check, and the generated-core4 /
K1-K4 value verification; see `docs/ssa/design.md` §12.32, `docs/ssa/perf.md` §9 and
`docs/simd/s8.md` §7.

Phase 13 made strict SSA the default (PR #68, main `850831c`): `SsaOptions::default()`
was changed to strict SSA with all 15 simplify rules, so `transpile(m, cfg)` and
the CLI default generated strict SSA without fallback. At that point explicit
`--ssa=legacy` / `mode: Legacy` still kept the old path; Phase 14 then removed it.
S8 remains **未達** in the records (`docs/simd/s8.md` §7, `docs/ssa/perf.md` §9);
Phase 13 was done under the user's explicit decision 「未達でも良い」 and never
relabels S8 as passing. See `docs/ssa/design.md` §12.33.

Phase 14 removes the old string-emitter path entirely: `emitter_func.mbt`,
`eval_ir.mbt`, `recover_expr.mbt`, `loop_store.mbt`, `dce.mbt`, and `opt_range.mbt`
are deleted, along with `Inline(String)` / `EvalStmt` / `SsaMode`, the `mode` and
`strict` fields of `SsaOptions`, `TranspileConfig.enable_opt` / `enable_recover`,
and the legacy CLI switches (`--ssa`, `--ssa-strict`, `--no-opt`,
`--no-recover`, `--recover`). `transpile` and the CLI are strict SSA only, with the
default `simplify` set to all 15 rules; the shared module-planning code lives in
`module_plan.mbt`. The remaining final rendering for runtime global initializers
(`eval_const_expr_mbt` in `emitter_pkg.mbt`) and the fixed runtime templates are
kept as legitimate final rendering (no `Inline`/`EvalStmt` expression IR remains).
`docs/ssa/audit/legacy_paths_audit.sh` is run in CI as a reintroduction guard. Because `tools/spec_runner` now runs strict SSA by default,
Phase 14 also restored core-spec parity under SSA: all 8 scalar `trunc_sat`
conversions, ref-typed block results, memoized region-completion analysis for
deep nesting (`block.wast`), and flat `br_table` lowering (avoiding O(n^2)
indentation on 1,000-way tables). The local core-spec ratchet reports js
7,449/7,449 and native assert_return 6,843/6,843 (assert_trap 0/606 remains
unexecuted as in the baseline), with 0 target differences and 0 baseline
regressions. The S8 record remains
**未達** (see `docs/simd/s8.md` §7). Tests: wasm/wasm-gc/js 1,219; native 1,264;
e2e 305 cases / 2,861 cells / self-check 1,323; `moon prove` 48 goals.
See `docs/ssa/design.md` §12.34.

## Phase 22 — Correctness, Complexity and Reproducibility

Phase 22 resolves review findings R22-01 through R22-07 on top of baseline `683f96f`:

- **SIMD Exact Bit Preservation (R22-01)**: `internal/ssa_pass/simd_rep.mbt` enforces a mandatory backward-propagated `must_preserve_bits` constraint so any `v128` value or local whose raw bit pattern is observed (`v128.store`, `i32x4.extract_lane`, bitmask/shuffle/bitwise ops) never selects `RepF32x4` (preventing JS float32 sNaN quietization), while keeping pure floating-point kernels on `RepF32x4`/`RepF64x2`. Verified bit-exact across all 9 `f32` bit patterns and `f64x2` sNaN on JS & Native vs `WebAssembly.Instance` (`tools/phase22/simd_bit_exact.test.mjs`).
- **Compiler Algorithmic Complexity (R22-02)**: Eliminated O(L*M) `is_mutable_local` scans in `internal/moon_backend/lower.mbt` and `lower_analysis.mbt`, plus O(N²) mutable-local scans in `internal/ssa/builder.mbt` and `internal/ssa/verify.mbt`, achieving linear O(N) scaling (4.90× warm speedup at N=16,000 locals).
- **Benchmark Integrity (R22-03..R22-06)**: `tools/phase20/manifest.mjs` unifies stage hash contracts (`STAGE_CONTRACTS`, schema `unwasm-phase22-stage-manifest-v2`), strictly rejects incomplete/missing-`tree_sha256` manifests, hashes tracked/staged/unstaged/untracked/binary source identity via streaming NUL-delimited Git inspection with `excludePaths`, and secures `acquireBenchLock` with atomic `linkSync` + UUID ownership tokens + serialized stale-lock recovery.
- **Optimization Equivalence (R22-07)**: `internal/ssa_pass/plan_validity.mbt` guards `PrecomputedPlans` with `PlanValidity` (deterministic FNV-1a 64-bit `func_plan_fingerprint`, memory metadata, and pass flags), falling back to live recomputation on any mismatch.

See `docs/phase22/review-resolution.md` and the companion documents under `docs/phase22/` for details.

## Phase 23 — Real-world Performance Engineering & Runtime Optimization

Phase 23 profiles and optimizes `unwasm` on large real-world WebAssembly workloads (`duckdb-base.wasm`, `unkernel-up.wasm`, `sqlite3.wasm`) on top of `112ea0b` while preserving strict WebAssembly semantics, Phase 22 guarantees, and the Wasm-less Pure-JS execution path:

- **Opt-in Phase Profiler & Control-Depth Flag**: `--profile-phases` / `--profile-phases-out <path>` emits nanosecond phase timings and top-20 slowest functions with zero overhead when disabled; `--max-control-depth <n>` allows large generated modules to opt past the default `256` nesting limit without weakening default protection.
- **Compiler Performance (Opt C1–C6)**: Bounded mutable `_w2m_mem_lim_*` hoisting when `may_grow` is true (eliminating quadratic code explosion), streaming C UTF-8 file writer, zero-copy chunk comment scanner, redundant SSA verify elision, dense `FixedArray` dataflow tables + structural `CseKey`, and shared `cached_defs` across `r01..r05`:
  - `duckdb-base.wasm`: wall time **-42.9%** (260.3 s → 148.5 s), Peak RSS **-47.8%** (1,318.6 MB → 688.7 MB), generated size **-57.8%** (2.32 GB → 978.4 MB).
  - `unkernel-up.wasm` (3-run median): wall time **-32.6%** (59.0 s → 39.8 s), Peak RSS **-20.8%** (379.9 MB → 300.7 MB), generated size **-25.9%** (269.9 MB → 200.0 MB).
  - `sqlite3.wasm` (3-run median): wall time **-46.9%** (12.9 s → 6.8 s), Peak RSS **-76.3%** (338.6 MB → 80.3 MB), generated size **-71.5%** (112.9 MB → 32.2 MB).
- **Pure-JS Runtime & Codegen (Opt R1–R4)**: Concise lazily cached TypedArray views with `DataView` unaligned fallback (`i32_scan` **-30.6%**, `f64_dot` **-16.4%**, auto-invalidated on `memory.grow`), cached atomic views, `blit_from_bytes` passive segment init, and 0–4 arg Emscripten bridge fast path.

See `docs/phase23/overview.md`, `docs/phase23/performance-results.md`, and `docs/phase23/report.html` for full measurements and attribution.
