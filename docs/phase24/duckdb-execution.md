# Phase 24 DuckDB-Wasm Execution & Benchmark Harness

- **Tool**: `tools/phase24/duckdb_bench.mjs` (`unwasm-phase24-duckdb-bench-v1`)
- **Milestones**: `D0` (fixture verified) through `D8` (teardown completed)
- **Disk preflight**: `checkDiskPreflight(targetDir, minFreeBytes)` uses `statfsSync` before large builds
- **Artifact sizing**: `moonbit_source`, `raw_js`, `split_js`, `minified_js`, `gzip`, `brotli`, `external_data`, `total_distribution`
- **Honesty invariant**: Unexecuted stages record `reached: false`, `duration_ms: null`, `reason: "not_executed"` (never `0`).

## Local Preflight Run

- Fixture: `duckdb-base.wasm` (`33,733,211` B, SHA-256 `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119`)
- `/dev/shm` free: `2,142,269,440` B (`ok: true`, min `1.0 GiB`)
- Live D3–D8 SQL execution continues to run in CI (`phase18 integration` job) via `tools/phase20/duckdb_sql_workload.mjs`.
