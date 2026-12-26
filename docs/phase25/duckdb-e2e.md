# Phase 25 DuckDB-Wasm End-to-End Benchmark & CPU Profile (PR 25-A)

## Environment & Methodology

- **Fixture**: `duckdb-base.wasm` (DuckDB `v2.0.1`, verified via SHA-256)
- **Runtime**: Node.js `v22.23.5` (`--max-old-space-size=4096`)
- **Runner**: `tools/phase25/duckdb_e2e_bench.mjs` + `tools/phase25/duckdb_sql_worker.mjs` + `tools/phase25/profile_classify.mjs`
- **Runs**: 5 independent processes each for Original DuckDB Wasm (oracle) and transpiled MoonBit Split-JS (`220` ESM chunks, `54,897` functions), plus 1 dedicated `--cpu-prof` run (3 SQL iterations).
- **Correctness**: Every query result from generated JS is compared against the Original DuckDB Wasm oracle (column types, row counts, ordering, `NULL`, `BIGINT`, `DECIMAL` TypedArray, and float tolerance). All **10/10 queries** passed with **0 failures** across all 5 benchmark runs and the 3-iteration profile run.

## Milestone Status (D0–D8)

| Milestone | Description | Status | Duration (median) |
| :--- | :--- | :---: | ---: |
| **D0** | Fixture verified (SHA-256 + byte size) | PASS | 136.0 ms |
| **D1** | Transpile `duckdb-base.wasm` → MoonBit (`audit/duckdb`) | PASS | 296.3 s |
| **D2** | MoonBit JS split build (`220` ESM chunks, `54,897` funcs) | PASS | 361.3 s |
| **D3** | Generated JS engine load (`split/index.mjs`) | PASS | 15,628.3 ms |
| **D4** | Emscripten runtime init + `duckdb_open` | PASS | 1,031.6 ms |
| **D5** | Database connection (`duckdb_connect`) | PASS | 4.9 ms |
| **D6** | DDL + synthetic dataset load | PASS | 5,435.3 ms |
| **D7** | Full 10-query SQL suite (exact oracle match) | PASS | 5,951.5 ms |
| **D8** | Clean teardown (`disconnect` + `close`) | PASS | 3.0 ms |

## Original Wasm vs Generated JS (n = 5)

### Lifecycle, Memory & Aggregate SQL

| Metric | Original Wasm (median [min–max], p95) | Generated JS (median [min–max], p95) | Ratio (JS / Wasm) |
| :--- | ---: | ---: | ---: |
| **Init total** | 1,255.7 ms [1,250.2–1,264.4], p95 1,262.7 | 16,664.8 ms [16,382.6–17,382.2], p95 17,260.3 | **13.27×** |
| **DDL + Load** | 197.6 ms [153.5–202.2], p95 201.5 | 5,435.3 ms [5,144.5–5,718.9], p95 5,689.9 | **27.51×** |
| **Total SQL (10 queries)** | 162.6 ms [159.9–191.8], p95 188.9 | 5,950.3 ms [5,710.3–6,229.6], p95 6,206.1 | **36.59×** |
| **Max RSS** | 225.5 MiB [223.2–232.6], p95 231.3 | 1,013.0 MiB [1,008.0–1,027.1], p95 1,026.5 | **4.49×** |
| **JS Heap Used** | 81.9 MiB [79.0–82.2], p95 82.2 | 741.9 MiB [741.6–741.9], p95 741.9 | **9.06×** |

### Per-Query Breakdown (Median Total Time)

| Query | Rows | Oracle Match | Original Wasm | Generated JS | Ratio |
| :--- | ---: | :---: | ---: | ---: | ---: |
| `select_42` | 1 | PASS | 4.42 ms | 115.24 ms | 26.07× |
| `sum_count_avg` | 1 | PASS | 32.51 ms | 1,284.13 ms | 39.49× |
| `group_by` | 2 | PASS | 29.74 ms | 757.80 ms | 25.48× |
| `order_by` | 5 | PASS | 3.55 ms | 187.02 ms | 52.61× |
| `hash_join` | 1 | PASS | 32.03 ms | 929.83 ms | 29.03× |
| `bigint_arithmetic` | 1 | PASS | 3.44 ms | 140.64 ms | 40.90× |
| `decimal_precision` | 1 | PASS | 6.64 ms | 236.63 ms | 35.65× |
| `string_filter` | 3 | PASS | 10.70 ms | 314.64 ms | 29.40× |
| `tpch_q1_synthetic` | 6 | PASS | 32.55 ms | 1,609.67 ms | 49.45× |
| `tpch_q6_synthetic` | 1 | PASS | 6.65 ms | 371.08 ms | 55.83× |

## CPU Profile Hotspot Classification (`--cpu-prof`, 3 SQL iterations)

### Category Breakdown

| Category | Self Time | % Active |
| :--- | ---: | ---: |
| `generated_wasm_func` | 22,230.7 ms | **48.41%** |
| `other` (incl. ESM compile & typed-array `get buffer`) | 19,240.9 ms | **41.90%** |
| `runtime_host` (`emscripten-core.mjs` / `emscripten-host.mjs`) | 3,766.0 ms | **8.20%** |
| `gc` | 655.3 ms | **1.43%** |
| `bigint` | 25.7 ms | **0.06%** |
| `closure_alloc` | 5.4 ms | **0.01%** |

### Top Hotspots

| Rank | Function | Category | Self Time | % Active | Location |
| ---: | :--- | :--- | ---: | ---: | :--- |
| 1 | `compileSourceTextModule` | `other` | 15,207.0 ms | 33.11% | `node:internal/modules/esm/utils:343` |
| 2 | `get buffer` | `other` | 2,455.3 ms | 5.35% | V8 `TypedArray.prototype.buffer` |
| 3 | `get data` | `runtime_host` | 2,235.8 ms | 4.87% | `tools/duckdb_legacy_eh/emscripten-core.mjs:146` |
| 4 | `$aZ` | `generated_wasm_func` | 889.4 ms | 1.94% | `split/chunk_047.mjs:698` |
| 5 | `(garbage collector)` | `gc` | 655.3 ms | 1.43% | V8 GC |
| 6 | `$cZ` | `generated_wasm_func` | 593.2 ms | 1.29% | `split/chunk_045.mjs:97485` |
| 7 | `get byte_len` | `runtime_host` | 492.8 ms | 1.07% | `tools/duckdb_legacy_eh/emscripten-core.mjs:158` |
| 8 | `decode` | `other` | 439.8 ms | 0.96% | `node:internal/encoding:441` |
| 9 | `loadDuckDbEngine` | `runtime_host` | 269.0 ms | 0.59% | `tools/duckdb_legacy_eh/emscripten-host.mjs:65` |
| 10 | `$cY` | `generated_wasm_func` | 181.1 ms | 0.39% | `split/chunk_129.mjs:6754` |

### Key Takeaways for Optimization

1. **Startup / Init (33.1% active)**: Parsing and compiling the 220 ESM chunks (`compileSourceTextModule`, ~15.2 s) accounts for almost the entire 16.7 s init time.
2. **Linear Memory Accessor Overhead (~11.3% active)**: `get buffer` (5.35%) + `get data` (4.87%) + `get byte_len` (1.07%) in `emscripten-core.mjs` are called per memory access in hot loops. Caching/inlining direct `Uint8Array`/`DataView` fields without getter indirection is a high-leverage runtime optimization.
3. **Generated Wasm Functions (48.4% active)**: Spread across hot DuckDB execution kernels (`$aZ`, `$cZ`, `$cY`, `$p`, `$a8`, `$b0`), while GC (1.43%), BigInt (0.06%), and closure allocation (0.01%) are already minimal.
