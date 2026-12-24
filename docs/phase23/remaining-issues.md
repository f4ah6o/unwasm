# Phase 23 — Remaining Issues & Next Phase Candidates

## Remaining Compiler Bottlenecks

After reducing `ssa_simplify` by **60.9–64.6%** across SQLite, unkernel, and DuckDB, the #1 remaining compiler phase is now **`lower`** (`internal/moon_backend/lower.mbt` + `lower_analysis.mbt`):
- `duckdb-base.wasm`: `lower` = **50,338.8 ms (35.8% of profiled time)** vs `ssa_simplify` `37,872.9 ms` (26.9%).
- `unkernel-up.wasm`: `lower` = **14,566.2 ms (38.9% of profiled time)** vs `ssa_simplify` `11,146.9 ms` (29.8%).
- `sqlite3.wasm`: `lower` = **2,551.0 ms (38.5% of profiled time)** vs `ssa_simplify` `1,986.5 ms` (30.0%).

High-leverage Phase 24 targets:
1. **Dense `FixedArray` migration in `internal/moon_backend/lower.mbt` and `lower_analysis.mbt`**: Several lowering maps remain keyed by dense SSA Value IDs or local indices.
2. **Parallel per-chunk lowering/printing**: Currently single-threaded; chunk compilation is embarrassingly parallel once `ModulePlan` is built.
3. **`ssa_verify` fast path (`11.5 s` on DuckDB)**: Converting remaining `Map[Int, ...]` checks in `internal/ssa/verify.mbt` to dense `FixedArray`s.

## Environment & Harness Limitations Explicitly Recorded as `null`

1. **Local DuckDB-Wasm `moon build --target js --release` & SQL timing**: Cannot run on a 4 GiB `/tmp` container (requires >4.5 GiB disk for `_build/` intermediates). Full DuckDB-Wasm build and SQL execution continue to be verified in GitHub Actions `phase18-integration` (Node 24).
2. **unkernel U5+ interactive boot**: Requires external virtio/initramfs/device-emulation host shims outside this repository. Local verification covers full transpile, 0 `WebAssembly.*` / `.wasm` references, and `globalThis.WebAssembly = undefined` execution.
3. **Pure-JS `i64` throughput**: `i64` operations in MoonBit JS map to JS `BigInt` (`BigInt64Array`), so V8 `BigInt` boxing still dominates `i64_xor` (~2.29 ms vs 0.034 ms for `i32_scan`).
