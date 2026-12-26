# unwasm Phase 28 — Real-World Performance Qualification & PGO Report

## 1. Executive Summary

Phase 28 qualified `unwasm` end-to-end on real-world workloads (`duckdb-base.wasm`, `sqlite3.wasm`), eliminated verification false positives across the Phase 20–26 harness suite, fixed linear memory 4 GiB boundary & lazy view refresh, eliminated the Phase 27 ESM shared-hoisting size/startup regression, and proved real Pure-JS SQLite SQL execution in headless Chromium (`WebAssembly === undefined`, strict CSP, 0 console/page errors).

| Workstream | PR | Status | Headline Measured Result |
| --- | --- | --- | --- |
| Verification integrity & false-positive elimination | #130 | Merged (`5ee8cb76`) | Fixed `build_scalability.mjs` null-hash false positive (+12 tests), `browser_compat.mjs` null capability false positives (+12 tests), and 6 Phase 20–25 empty-array `.every()` guards |
| Linear memory 4 GiB boundary & lazy view refresh | #129 | Merged (`3df51396`) | Fixed `>>> 1/2/3` 4 GiB wraparound (`Math.floor(byteLength / 2\|4\|8)`); 0 TypedArray allocations on `memory.grow`; 1.70x faster grow invalidation vs eager |
| Headless Chromium Pure-JS SQLite real SQL | #131 | Open / CI | 13/13 SQL assertions PASS in Chromium 156 (`WebAssembly === undefined`, strict CSP, UTF-8, BLOB, BigInt, rollback, prepared statements) |
| ESM shared-hoisting cost model & cross-module mangling | #132 | Open / CI | Fixed +48.7% bloat on `sqlite3.wasm`: `15,036,918 B -> 10,070,723 B` (`-33.03%`), beating plain `fast-minify` (`10,109,900 B`); cold import `343.98ms -> 316.96ms` |
| Integrated DuckDB real-world qualification & V8 CPU profile | this doc | Measured | P27 (`b628a57`) 10/10 oracle-verified SQL: `3,638.2 ms` (`-38.9%` vs P25 `5,950.3 ms`; `35.22x` vs Original Wasm `103.3 ms` on Node v18.20.4) |

## 2. Pinned Fixtures & Environment

- **Host environment**: Linux x86_64, Node `v18.20.4`, Chromium `156.0.8078.114`
- **Pinned fixtures**:
  - `duckdb-base.wasm`: `33,733,211 B`, `sha256=76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119` (54,897 funcs, 220 split-ESM chunks, 398 MiB total split output)
  - `sqlite3.wasm`: `909,466 B`, `sha256=179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5` (2,742 funcs, 11 split-ESM chunks)

## 3. DuckDB Integrated Real-World Qualification (P25 vs P27)

All 10 DuckDB SQL queries were verified against the Original DuckDB Wasm oracle on every iteration (`n=3`, 0 comparison failures).

| Metric | P25 Ref Wasm (Node 22, n=5) | P25 Ref Gen JS (Node 22, n=5) | P27 Original Wasm (Node 18, n=3) | P27 Gen JS `b628a57` (Node 18, n=3) | P27 Gen / Wasm Ratio |
| --- | ---: | ---: | ---: | ---: | ---: |
| Initialization (`init_total_ms`) | 1,255.7 ms | 16,664.8 ms (13.27x) | 1,795.4 ms | 12,547.6 ms | 6.99x |
| DDL / Load (`ddl_load_ms`) | 197.6 ms | 5,435.3 ms (27.51x) | 32.2 ms | 3,464.0 ms | 107.6x |
| SQL Total (`total_sql_ms`) | 162.6 ms | 5,950.3 ms (36.59x) | 103.3 ms | 3,638.2 ms | 35.22x |
| Verify (`total_verify_ms`) | — | — | 0.11 ms | 1.06 ms | — |
| Peak RSS (`max_rss_kb`) | 225.5 MiB | 1,013.0 MiB (4.49x) | 355.1 MiB | 1,226.7 MiB | 3.45x |
| JS Heap Used (`heap_used_bytes`) | 81.9 MiB | 741.9 MiB (9.06x) | 83.8 MiB | 751.7 MiB | 8.97x |

### Per-Query Median Breakdown (Node v18.20.4, n=3, 10/10 Oracle Verified)

| Query | Original Wasm (ms) | P27 Generated JS (ms) | Slowdown | Rows |
| --- | ---: | ---: | ---: | ---: |
| `select_42` | 5.73 | 52.47 | 9.15x | 1 |
| `sum_count_avg` | 19.97 | 650.97 | 32.60x | 1 |
| `group_by` | 9.19 | 526.83 | 57.36x | 2 |
| `order_by` | 7.07 | 68.37 | 9.67x | 5 |
| `hash_join` | 9.58 | 645.37 | 67.34x | 1 |
| `bigint_arithmetic` | 6.90 | 65.87 | 9.55x | 1 |
| `decimal_precision` | 11.26 | 116.23 | 10.32x | 1 |
| `string_filter` | 12.16 | 170.66 | 14.03x | 3 |
| `tpch_q1_synthetic` | 34.44 | 1,105.10 | 32.09x | 6 |
| `tpch_q6_synthetic` | 8.88 | 236.76 | 26.67x | 1 |

## 4. V8 CPU Profile Hotspot Analysis (Real DuckDB Workload)

Captured via `node --cpu-prof` on full 220-chunk `duckdb-base.wasm` split-ESM execution (`21,849` samples, `3,260` unique hot frames).

### Overall Category Breakdown
- **Generated chunks (`chunk_*.mjs`)**: `44.23%` (`9,663` samples)
- **Node ESM loader (`translators:146` `moduleStrategy`)**: `42.54%` (`9,294` samples)
- **V8 script compilation (`Module`)**: `2.79%` (`609` samples)
- **V8 Garbage Collector**: `2.25%` (`491` samples)
- **Emscripten glue (`duckdb-node-blocking.cjs`)**: `1.74%` (`380` samples)
- **UTF-8 decoding (`encoding:426`)**: `1.68%` (`367` samples)
- **unwasm runtime (`emscripten-core.mjs`, `emscripten-host.mjs`, `index.mjs`)**: `2.25%` (`489` samples)

### Stage-Separated Root Causes & Phase 29 PGO Targets
1. **Startup (`13,488.1 ms` profiled)**: **`74.17%` (`10,004.3 ms`)** is spent in Node ESM `moduleStrategy` eagerly parsing all 220 chunks (`398 MiB` JS), plus `7.06%` V8 `Module` compilation and `3.11%` UTF-8 `decode` (>86% combined).
   - **Primary lever**: On-demand synchronous/lazy chunk loading or profile-guided cold-chunk deferral to avoid parsing unused chunks at startup (simultaneously targeting startup `<= 6,000 ms`, peak RSS `<= 760 MiB`, and JS heap `<= 550 MiB`).
2. **DDL & SQL (`chunk_047.mjs:$a0`, `chunk_045.mjs:$cY`, `chunk_129.mjs:$cZ`, `chunk_110.mjs:$a9`, `chunk_047.mjs:$b0`)**:
   - Inspection of the top 5 hot generated functions shows **every call allocates a MoonBit `Result` wrapper object (`new $s(val)` / `new $w(val)` / `if (_bind.$tag === 1)`)** because DuckDB is compiled with legacy Exception Handling (`try`/`catch`), forcing raising signatures across hot inner loops and creating GC pressure + polymorphic checks.
   - **Primary lever for SQL `<= 15x`**: Whole-module non-throwing call-graph analysis (eliding `Result` boxing for provably non-raising transitive leaf functions) combined with hot-loop bounds-check hoisting.

## 5. ESM Shared-Hoisting Regression Fix (`sqlite3.wasm`, n=5)

| Profile | Raw (B) | Gzip (B) | Brotli (B) | Cold Import (ms) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `no-minify` | 51,093,614 | 4,477,770 | 3,882,821 | 545.09 | 118.1 |
| `minify` | 9,852,689 | 2,604,477 | 2,277,194 | 308.73 | 35.8 |
| `fast-minify` | 10,109,900 | 2,618,564 | 2,281,360 | 310.36 | 35.1 |
| `fast-minify-hoisted` (BEFORE) | 15,036,918 | 2,856,290 | 2,434,552 | 343.98 | 44.4 |
| `fast-minify-hoisted` (AFTER, PR #132) | 10,070,723 | 2,615,831 | 2,279,098 | 316.96 | 35.5 |
| `lazy` (`--lazy --fast-minify`) | 10,148,423 | — | — | 10.07 | 14.7 |
| `bundle` | 9,630,141 | 2,564,858 | 2,192,073 | 304.70 | 40.8 |

## 6. Headless Chromium Pure-JS SQLite SQL Qualification (PR #131)

- **Browser**: Headless Chromium `156.0.8078.114`
- **Isolation**: `WebAssembly === undefined` before & after; CSP `default-src 'self' file:; script-src 'self' file:; connect-src 'self' file:` (no `unsafe-eval` / `unsafe-inline`); `0` console/page errors
- **SQLite version**: `3.55.0` (`3055000`)
- **Verified assertions (`13/13` PASS)**: `openMemory`, `createTable`, `insertRows`, `selectCount=2`, `selectValueById="beta"`, `transactionRollback`, `preparedStatement`, `nullHandling=5`, `utf8RoundTrip="日本語テスト🚀"`, `blobRoundTrip` (7B exact), `int64BigInt=9007199254740991n`, `syntaxErrorRecovery`, `closeAndReopen` (`sqlite3_close_v2`)
- **Timings**: `esmLoad = 193.8–389.3 ms`, `instantiate = 4.0–10.4 ms`, `sqlTotal = 261.7–477.6 ms`, `usedJSHeapSize = 35.1 MB`
