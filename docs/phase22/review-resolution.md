# Phase 22 — Review Resolution Summary

- **Repository**: `f4ah6o/unwasm`
- **Review Baseline**: `683f96f84483ce4a4cd1987d11a7e965731e4c2c` (`origin/main`)
- **Working Branch**: `gemini/phase22-correctness-complexity-repro`

## Review Item Matrix

| ID | Area | Issue Summary | Status | Key Files | Verification |
|---|---|---|---|---|---|
| **R22-01** | SIMD Bit Preservation | Mixed-use `v128` (float arithmetic + raw-bit observation) could pick `RepF32x4` via weighted voting, quietizing sNaN on JS | **FIXED** | `internal/ssa_pass/simd_rep.mbt`, `internal/ssa_pass/simd_snan_wbtest.mbt`, `tools/phase22/simd_bit_exact.test.mjs` | `moon test` (native/js), `simd_bit_exact.test.mjs` (all 9 f32 patterns + f64x2 sNaN vs WebAssembly) |
| **R22-02** | Compiler Complexity | O(L×M) `is_mutable_local` scan in `lower.mbt`/`lower_analysis.mbt` and O(N²) mutable-local scans in `ssa/builder.mbt` & `ssa/verify.mbt` | **FIXED** | `internal/moon_backend/lower.mbt`, `internal/moon_backend/lower_analysis.mbt`, `internal/ssa/builder.mbt`, `internal/ssa/verify.mbt`, `internal/moon_backend/phase22_scaling_and_equiv_wbtest.mbt`, `tools/phase22/bench_locals_scaling.mjs` | N=1000..16000 benchmark (4.90× speedup at N=16000, O(N) scaling), LICM undo-trail audit |
| **R22-03** | Stage Hash Contract | `moon-build` filtered `.core`/`.js`/`.wasm` during manifest creation, but reuse verification did not apply the same filter | **FIXED** | `tools/phase20/manifest.mjs`, `tools/phase20/duckdb.mjs`, `tools/phase20/manifest.test.mjs` | `manifest.test.mjs` (32/32 PASS including filter/ignore/add/delete/rename) |
| **R22-04** | Incomplete Manifest Rejection | Missing `tree_sha256` skipped tree verification; partial `required_files` accepted; `hashDirectoryTree` silently skipped missing required files | **FIXED** | `tools/phase20/manifest.mjs`, `tools/phase20/manifest.test.mjs` | `manifest.test.mjs` (missing `tree_sha256`, partial/empty `required_files`, bad schema/hash, upstream change, partial build, timing source) |
| **R22-05** | Source Identity | `collectSourceIdentity` relied on `git status`/`git diff HEAD`, missing untracked file content changes and risking self-invalidation or git-failure misclassification | **FIXED** | `tools/phase20/lib.mjs`, `tools/phase20/manifest.mjs`, `tools/phase20/duckdb.mjs`, `tools/phase20/manifest.test.mjs` | `manifest.test.mjs` (real temp Git repo: tracked/staged/unstaged/untracked/binary/unicode/spaces/excludePaths/git-failure) |
| **R22-06** | Benchmark Lock Correctness | Stale lock recovery (`read -> unlink -> create`) had a race where concurrent recoverers could unlink a newly acquired live lock | **FIXED** | `tools/phase20/manifest.mjs`, `tools/phase20/manifest.test.mjs` | `manifest.test.mjs` (8 concurrent Node.js worker processes with file barrier, max concurrency = 1) |
| **R22-07** | PrecomputedPlans Validity | `PrecomputedPlans` lacked validation of target `Func`, memory metadata, and pass-enable flags | **FIXED** | `internal/ssa_pass/plan_validity.mbt`, `internal/ssa_pass/pass.mbt`, `internal/moon_backend/lower.mbt`, `internal/ssa_pass/licm_scaling_wbtest.mbt`, `internal/moon_backend/phase22_scaling_and_equiv_wbtest.mbt`, `tools/phase22/differential.test.mjs` | Cached vs uncached exact equality, full invalidation matrix, seeded differential test vs `WebAssembly.Instance` |

## Detail Documents

- `docs/phase22/benchmark-integrity.md` (R22-03, R22-04, R22-05, R22-06)
- `docs/phase22/simd-bit-preservation.md` (R22-01)
- `docs/phase22/compiler-complexity.md` (R22-02 & LICM undo-trail audit)
- `docs/phase22/optimization-equivalence.md` (R22-07 & differential verification)
- `docs/phase22/performance-results.md` (Measured scaling & environment telemetry)
