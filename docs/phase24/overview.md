# unwasm Phase 24 Overview

Phase 24 builds directly on merged PR #112 (`78fa86154a4b16d8f8387229297c51711d2523c6`), adding:

1. **Lowering & Verification Data-Structure Optimizations (`internal/ssa/verify.mbt`, `internal/moon_backend/{lower,lower_codegen,simd_opt}.mbt`, `internal/ssa_pass/expr_plan.mbt`)**:
   - **Opt V1**: Replaced `def_path : Array[Array[Int32]?]` + `parent.copy()` + O(depth) `path_is_prefix` with Euler-tour `[tin, tout]` intervals (`def_region : FixedArray[Int32]`, `region_tin`, `region_tout`) for O(1) visibility checks and in-place `path` push/pop.
   - **Opt V2**: Precomputed `mutable_state_types(f)` once in `VerifyCtx::new`.
   - **Opt V6**: Removed temporary `[dst, src, len]` / `["dst", "src", "len"]` allocations in bulk memory verification (`verify_bulk3_i32`).
   - **Opt L1**: Replaced `inline_expr : Map[Int32, @moon_ast.MExpr]` with `FixedArray[@moon_ast.MExpr?]`.
   - **Opt L5**: Replaced `ExprPlan.inlines` and `ExprCtx.inlines` maps with `FixedArray[Bool]`.
   - **Opt L6**: Eliminated the intermediate `all_spans` map in `simd_opt.mbt`.
2. **Conservative Trap-Safe Opt-in SROA (`internal/ssa_pass/sroa.mbt`)**:
   - Reuses `analyze_sroa_d1` (`phase20_sroa_analysis.mbt`) with strict opt-in gating (`PassConfig.enable_sroa : Bool = false`, excluded from `PassConfig::all()` and `--ssa-simplify=all`, enabled via `--ssa-simplify=sroa`).
   - Threads `plan.mem_shared` through `PassConfig.mem_shared` so shared-memory modules are conservatively rejected with `sroa-d1:shared-memory`.
   - Preserves original `Store` ops so out-of-bounds traps remain identical.
3. **DuckDB-Wasm D0–D8 Harness (`tools/phase24/duckdb_bench.mjs`)**:
   - Unified D0–D8 milestone schema, disk preflight check via `statfsSync`, and full artifact sizing (`moonbit_source`, `raw_js`, `split_js`, `minified_js`, `gzip`, `brotli`, `external_data`, `total_distribution`).
   - Unexecuted measurements emit `null` with explicit reasons (never `0`).
4. **Real `unkernel-up.wasm` Pure-JS Boot Proof (`U0`–`U5`)**:
   - Documented actual `unkernel-up.wasm` Pure-JS boot with `globalThis.WebAssembly = undefined` reaching **U5** (`2,088` bytes of actual Linux 7.3.8+ boot log) before stopping cleanly at `wasm_switch_to`.
