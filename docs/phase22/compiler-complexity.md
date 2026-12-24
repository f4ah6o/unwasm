# Phase 22 — Compiler Algorithmic Complexity (R22-02)

## Root Causes Identified

1. **`internal/moon_backend/lower.mbt` & `lower_analysis.mbt`**:
   - `f.is_mutable_local(idx)` linearly scanned `f.mutable_locals` (length M) for every local (L) and every local reference during lowering, causing O(L × M) behavior in `make_ctx` and `require_mutable_local`.
2. **`internal/ssa/builder.mbt`**:
   - `Builder` checked `mutable_locals.contains(idx)` linearly during SSA construction, causing O(L × M) overhead on functions with thousands of locals.
3. **`internal/ssa/verify.mbt`**:
   - `VerifyCtx` linearly scanned `mutable_locals` and `local_inits` during SSA verification.

## Fixes

- **`LowerCtx` (`internal/moon_backend/lower.mbt`, `lower_analysis.mbt`)**:
  - Added precomputed `is_mutable : FixedArray[Bool]` indexed by local ID, initialized once in O(L + M) in `make_ctx`.
  - Replaced `f.is_mutable_local(idx)` lookups in `make_ctx` and `require_mutable_local` with O(1) array indexing (`ctx.is_mutable[idx]`).
- **`Builder` (`internal/ssa/builder.mbt`)**:
  - Added O(1) `is_mutable : Array[Bool]` and `init_val_idx : Array[Int]` tables alongside `mutable_locals`, eliminating linear membership scans during SSA building.
- **`VerifyCtx` (`internal/ssa/verify.mbt`)**:
  - Added O(1) `is_mutable : FixedArray[Bool]` and `has_init : FixedArray[Bool]` lookup tables initialized once per function verification.

## LICM Undo-Trail Audit

Audited `internal/ssa_pass/licm.mbt`'s undo-trail mechanism for `in_scope_val` / `in_scope_local` restoration across nested and sibling control-flow regions:

- Confirmed that each `Region` pushes its own undo checkpoint and restores state strictly in LIFO order on exit, preventing stale scope leakage across sibling loops, nested loops, nested blocks/ifs, trapping instructions, and memory side-effect barriers.
- Added dedicated codegen/execution regression tests in `internal/moon_backend/phase22_scaling_and_equiv_wbtest.mbt` covering sibling loops, nested loops, and N=2,000 mutable locals.

## Complexity & Scaling Verification

Measured with `tools/phase22/bench_locals_scaling.mjs` across `N = 1000, 2000, 4000, 8000, 16000` mutable locals:
- Baseline (`683f96f`) exhibits quadratic growth (~3.3× per 2× increase in N, reaching 1,021.99 ms at N=16,000).
- Candidate exhibits linear O(N) growth (~2.1× per 2× increase in N, 208.61 ms at N=16,000 — **4.90× warm speedup**).

Full numbers and telemetry are recorded in `docs/phase22/performance-results.md`.
