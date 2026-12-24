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

## PR #111 Re-review Fixes (Reviewed HEAD `b64f8d2`)

| ID | Root Cause | Fix | Regression Test | Status |
|---|---|---|---|---|
| **P1-01** | `func_plan_fingerprint` ignored `BinOp`/`UnOp`/`CmpOp`/`LoadKind`/`StoreKind`/SIMD opcodes, immediates, and `SType`s via `_ =>` catch-all | Exhaustive zero-catch-all 128-bit fingerprint (`func_plan_fingerprint_128`) over all 73 `OpKind`, 7 `Terminator`, and 25 opcode/type enums + SSA snapshot binding (`source_func` + `ssa_func_equal`) in `internal/ssa_pass/plan_validity.mbt` | `internal/moon_backend/phase22_plan_validity_wbtest.mbt` (9 tests: all 8 single-mutation classes + in-place mutation) | **FIXED** |
| **P2-01** | `compute_must_preserve_bits`, `decide_value_reps`, and `compute_demands` performed repeated full-region/full-value sweeps (O(N²) on chains) and allocated arrays even for non-SIMD functions | Reverse dependency graph + worklist propagation in `compute_must_preserve_bits` (O(ops+V+E)), BFS frontier worklist in `decide_value_reps`, reverse-order backward demand pass in `demand_region`, and zero-allocation non-SIMD fast-path in `internal/ssa_pass/simd_rep.mbt` | `internal/ssa_pass/simd_rep_scaling_wbtest.mbt` + before/after N=1000..16000 scaling measurements | **FIXED** |
| **P2-02** | `tools/phase22/simd_bit_exact.test.mjs` discarded arithmetic results with `drop(...)`, risking DCE and leaving arithmetic semantics unverified | Upgraded `simd_bit_exact.test.mjs` to store raw bits and arithmetic results to independent memory regions across 6 functions (load+sqrt/add, mutable local+loop, select cond=0/1, block/if, shuffle+bitselect, f64x2), verify non-DCE in generated `.mbt`, and compare Wasm vs JS vs Native | `node --test tools/phase22/simd_bit_exact.test.mjs` (PASS on JS & Native) | **FIXED** |
| **P2-03** | `tools/phase22/differential.test.mjs` only executed JS target and lacked isolated trap-triggering and pre-trap memory effect tests | Upgraded `differential.test.mjs` to execute BOTH JS and Native runners against Wasm oracle across all 4 profiles (`none`, `default`, `all`, `all,demand-i64`), adding isolated div-by-zero, signed div overflow, memory OOB, loop zero-trip, pre-trap memory effect, and reproducible seed/fixture saving | `node --test tools/phase22/differential.test.mjs` (PASS on JS & Native) | **FIXED** |

## Detail Documents

- `docs/phase22/benchmark-integrity.md` (R22-03, R22-04, R22-05, R22-06)
- `docs/phase22/simd-bit-preservation.md` (R22-01)
- `docs/phase22/compiler-complexity.md` (R22-02 & LICM undo-trail audit)
- `docs/phase22/optimization-equivalence.md` (R22-07 & differential verification)
- `docs/phase22/performance-results.md` (Measured scaling & environment telemetry)
