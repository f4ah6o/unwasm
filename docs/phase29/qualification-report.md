# unwasm Phase 29 Qualification Report

Date: 2026-12-26
Repository: `f4ah6o/unwasm`
Phase 29 BASE (`P28`): `0ea6f488ecec6a4f3a26c21d67f7a5db9c070620`
Integrated Code `main` SHA (`FINAL`): `b15956e69e8c0271235e6123f86da985506c58b6`
Historical Anchors: `P25 = f6dbee57071cba493de5083ecdffc072e59f76fa`, `P27 = b628a57fda3f36563357023d46a8db3963a9f9f3`

Host environment for local measurements: Linux x86_64, Node `v18.20.4`, MoonBit `0.1.20261207 (454d7df 2026-12-07)`, Chromium `156.0.8078.114` (Firefox, WebKit, and `wasm-tools` not installed locally; GitHub Actions CI runs Node 24 + `wasm-tools`).

---

## 1. Phase 28 Review Findings & False-Pass Fixes (Workstream A)

- **Required SQLite assertion suite enforcement (`PR #135`)**:
  - Previously, `browser_sqlite_sql.mjs` could accept partial or empty assertion objects without verifying that every required assertion ID executed and passed.
  - Added strict `evaluateSqliteAssertionSuite` validation rejecting empty `{}` payloads, missing required IDs, duplicate IDs, unexpected extra IDs, unexecuted assertions, conflicting `ok`/`pass` flags, and premature termination.
- **True 64-bit `BigInt` roundtrips (`PR #135`)**:
  - Replaced `Number`-coerced integer checks with true 64-bit `BigInt` roundtrip verification (`typeof === "bigint"`) across `9007199254740993n`, `-9007199254740993n`, `9223372036854775807n`, and `-9223372036854775808n`.
- **Node 18 compatibility**:
  - Avoided Node 20+ `import.meta.dirname` across all Phase 28/29 harnesses so both local Node `v18.20.4` and CI Node 24 execute identically.
- **Headless Chromium 156 verification (`WebAssembly === undefined`, strict CSP, 0 console/page errors)**:
  - `sqlite3` `3.55.0` (`3055000`), **13/13 PASS**, all 4 true 64-bit `BigInt` values verified as `typeof === "bigint"`, `esmLoad = 298.2 ms`, `instantiate = 4.7 ms`, `sqlTotal = 399.2 ms`, `total = 732 ms`, `usedJSHeapSize = 35.1 MB`.

---

## 2. DuckDB DDL/Load 107.6x Root-Cause Analysis (Workstream B)

- **Diagnostic tool (`PR #134`)**: Added `tools/phase29/duckdb_ddl_breakdown.mjs` and unit tests (`tools/phase29/duckdb_ddl_breakdown.test.mjs`) for DDL sub-stage timing, checksum verification, and OLS row-scaling (`N = 100, 1000, 10000`).
- **Root-cause findings**:
  1. Workload equivalence confirmed (`LINEITEM_DDL`, `range(20000)`, autocommit, 1 DDL, no `extractTable`).
  2. Host/FFI boundary calls are low (`export = 102`, `host = 237`, `dynamicCallbacks = 263`), ruling out JS/Wasm bridge thrashing as the dominant cause.
  3. Untimed `db.getVersion()` at `tools/phase25/duckdb_sql_worker.mjs:775` takes `120.87 ms` in Original Wasm vs `~4,168 ms` (`13,510–17,678 ms`) in the P27 generated-JS profile, explaining the `4,203.21 ms` `#122` profile calibration gap (`25,126.57 ms` span vs `20,923.36 ms` timed sum).
  4. The actual `LINEITEM_DDL` window (`17,682.8–21,302 ms`, `3,619.4 ms`) is flat-distributed pure generated JS (top self `$cN [chunk_024.mjs]` = `1.9%` / `67.2 ms`, GC `1.5%`). Small-row SQL overhead exhibits the same 67–108x profile (`group_by` 4 rows `108.4x`, `sum_count_avg` 4 rows `73.2x`, `hash_join` `67.5x`).
- **Fresh Original DuckDB Wasm 5-run baseline (`v2.0.1`, `duckdb-base.wasm` `33,733,211 B`, `sha256=76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119`, Node `v18.20.4`)**:
  - `module_require`: `179.18 ms`
  - `runtime_init`: `2162.14 ms`
  - `get_version`: `120.87 ms`
  - `connect`: `0.31 ms`
  - `first_noop_sql`: `67.88 ms`
  - `ctas_lineitem(20k)`: `50.11 ms`
  - `insert_data_ms` median: `N=100 -> 18.01 ms`, `N=1000 -> 18.19 ms`, `N=10000 -> 25.42 ms`
  - OLS linear scaling fit: `fixed_ms = 17.69 ms`, `per_row_us = 0.771 µs/row` (`R^2 = 0.9964`)

---

## 3. Selective Non-Throwing EH Optimization (Workstream C)

- **Implementation (`PR #139`, clean rebase of closed `PR #138`)**:
  - Whole-module conservative fixed-point analysis `compute_func_may_throw` in `module_plan.mbt` proves which defined functions in legacy-EH modules cannot raise `@rt.WasmException` (conservatively keeping imports, overridden functions, `LegacyTry`/`Throw`/`Rethrow`/`CallIndirect` bodies, cross-chunk calls through `rt.fn_sig_*`, and transitive callers as `may_throw = true`).
  - `ssa_build.mbt` attaches `raise @rt.WasmException` only when `plan.eh && plan.func_may_throw[fidx]`, eliminating MoonBit JS `Result` boxing on provably non-throwing internal functions.
  - `emitter_pkg.mbt` emits boundary-only `f_<N>_eh` wrappers for provably non-throwing functions and registers them in `rt.fn_sig_*`.
  - `tools/common/{codegen,lazy_js,native_direct}.mbt` and `tools/duckdb_legacy_eh/lazy-split.mjs` support `_eh` suffixes across split-JS/lazy-JS registration (encoding `_eh` in bit 31 of `register.bin` with an explicit `> 0x7fffffff` guard) and exclude raising functions from `extern "C"` C-ABI devirtualization.
- **Measured coverage on real `duckdb-base.wasm`**:
  - `12,130 / 54,897` defined functions (**22.1%**) proven non-throwing (zero `Result` boxing).
  - Verified end-to-end on GitHub CI `phase18 integration (shared atomics, legacy EH, DuckDB SQL)` (PASS on both PR #138 and PR #139).

---

## 4. Startup & Shared Helper Hoisting Hardening (Workstream D)

- **Implementation (`PR #136`)**:
  - Fixed non-`_M0` `$`-identifier collision scanning in `tools/common/js_shared_hoist.mbt`.
  - Removed stale `_shared.mjs` output when chunk count `< 2` in `tools/build_split_js/main.mbt`.
  - Added 4 regression tests in `tools/common/common_test.mbt`.
- **Fresh SQLite `moduleStrategy` cold-start benchmark (`n=5`, Node `v18.20.4`, `sqlite3.wasm` `909,466 B`, `sha256=179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5`, 11 chunks, `SELECT COUNT(*)=2` verified)**:

| Strategy | Raw Bytes | Gzip Bytes | Brotli Bytes | Cold Import | Cold Init | Cold SQL | Cold Total | Warm | RSS | Heap |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `fast-minify` | 10,141,478 | 2,621,127 | 2,512,998 | 625.2 ms | 27.8 ms | 560.6 ms | **1214.9 ms** | 43.1 ms | 45.32 MB | 21.87 MB |
| `fast-minify-hoisted` | 10,074,097 | 2,616,144 | 2,507,663 | 644.4 ms | 24.0 ms | 531.6 ms | **1290.4 ms** | 44.5 ms | 46.13 MB | 22.02 MB |
| `bundle` | 9,633,515 | 2,565,252 | 2,400,209 | 758.7 ms | 37.8 ms | 679.3 ms | **1392.2 ms** | 44.4 ms | 52.07 MB | 20.63 MB |
| `lazy` | 10,180,001 | — | — | 10.1 ms (+823.8 ms deferred, 11/11 chunks) | — | 721.1 ms | **1559.1 ms** | 61.5 ms | 46.58 MB | — |

---

## 5. unkernel Lifecycle & Browser DuckDB Feasibility (Workstream E)

- **Implementation (`PR #137`)**:
  - Strengthened `tools/phase26/unkernel_lifecycle.mjs` & `unkernel_lifecycle.test.mjs` to separate genuine guest `kernel_powerdown` confirmation (`guest_shutdown_confirmed`, `host_forced_cleanup_only`, `post_cleanup_quiescent`) from forced host cleanup.
  - Added `tools/phase29/browser_duckdb_sql.mjs` & `browser_duckdb_sql.test.mjs` for browser Pure-JS DuckDB feasibility probing under `WebAssembly === undefined` and strict CSP.
- **Fresh unkernel Node U0–U10c 5-process run (`unkernel-up.wasm` `11,081,691 B`, `sha256=00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69`, 64 chunks, `selective_async` `12,044/15,849` = `75.99%` async)**:
  - **5/5 PASS**, `webassembly_disabled: true`, `guest_shutdown_event: "kernel_powerdown"`, `guest_shutdown_confirmed: true`, `host_forced_cleanup_only: false`, `post_cleanup_quiescent: true`, total `46.28–48.16 s` (median `47.47 s`), RSS `1117–1295 MB`, context switches `1142–1357`.
- **Browser reachability matrix**:
  - Chromium `156.0.8078.114` — SQLite Pure-JS (`WebAssembly === undefined`, strict CSP): **PASS** (`13/13`, 0 console/page errors, `732 ms`).
  - Chromium `156.0.8078.114` — DuckDB Pure-JS (`WebAssembly === undefined`, strict CSP): **BLOCKED** at `browser-bundle-and-csp-gate` (`emscripten-core.mjs` / `split-effects.mjs` `WebAssembly.*` references + upstream `@duckdb/duckdb-wasm/dist/duckdb-browser-blocking.mjs` `checkPlatformSupport()` and Embind `new Function` under strict CSP).
  - Firefox / WebKit: **未実行** (not installed on host).

---

## 6. Merged PRs & Integrated `main` Verification

| Workstream | PR | Status | Merge SHA (squash) | CI (5/5) | Review | Branch Deleted |
| --- | --- | --- | --- | --- | --- | --- |
| 29-B | [#134](https://github.com/f4ah6o/unwasm/pull/134) | Merged | `2caf7c9209e9e1d40b5b1dc31d29b4c84232baf5` | 5/5 GREEN | R1 APPROVED | Yes (`gemini/phase29-b-ddl-analysis`) |
| 29-A | [#135](https://github.com/f4ah6o/unwasm/pull/135) | Merged | `98ea418dd0d9740f81a228643783eb05a706378e` | 5/5 GREEN | R1 APPROVED | Yes (`gemini/phase29-a-sqlite-integrity`) |
| 29-E | [#137](https://github.com/f4ah6o/unwasm/pull/137) | Merged | `8701577d3705261c96e4301372a6faf4255c3efe` | 5/5 GREEN | — | Yes (`gemini/phase29-e-browser-unkernel`) |
| 29-D | [#136](https://github.com/f4ah6o/unwasm/pull/136) | Merged | `c274317d8c900d910ea4483c56ce69c3684dbdba` | 5/5 GREEN | R3 APPROVED | Yes (`gemini/phase29-d-startup-opt`) |
| 29-C (superseded) | [#138](https://github.com/f4ah6o/unwasm/pull/138) | Closed (conflict on `common_test.mbt` after #136) | — | 5/5 GREEN | R2 APPROVED | Yes (`gemini/phase29-c-eh-sql-opt`) |
| 29-C | [#139](https://github.com/f4ah6o/unwasm/pull/139) | Merged | `b15956e69e8c0271235e6123f86da985506c58b6` | 5/5 GREEN | R2 APPROVED | Yes (`gemini/phase29-c-eh-sql-opt-v2`) |

Integrated `main` (`b15956e69e8c0271235e6123f86da985506c58b6`) local revalidation:
- `moon fmt --check`: PASS
- `moon check --deny-warn`: PASS
- `moon test --target js`: **1,477/1,477 PASS**
- `moon test --target native`: **1,524/1,524 PASS**
- `node --test tools/phase28/browser_sqlite_sql.test.mjs tools/phase29/duckdb_ddl_breakdown.test.mjs tools/phase29/browser_duckdb_sql.test.mjs tools/phase26/unkernel_lifecycle.test.mjs`: **45/48 PASS, 0 FAIL, 3 SKIP** (3 skips due to absent local `/tmp/unwasm_p28/tmp_f/sqlite3-split` after VM reset; live Chromium 156 13/13 PASS verified on PR #135).

---

## 7. Open Items & Unexecuted Checks

- **Post-PR #139 Pure-JS DuckDB 5-run end-to-end latency comparison**: **未実行** locally (`wasm-tools` not installed on host to rebuild DuckDB split locally; functional correctness of PR #139 on DuckDB SQL + legacy EH + shared atomics is verified by GitHub CI `phase18 integration` PASS).
- **Firefox / WebKit browser qualification**: **未実行** (browsers not installed on host).
- **Browser Pure-JS DuckDB under strict CSP (`WebAssembly === undefined`)**: **BLOCKED** at `browser-bundle-and-csp-gate`; requires removing `WebAssembly.*` checks in `emscripten-core.mjs` / `split-effects.mjs` and replacing upstream `@duckdb/duckdb-wasm` `checkPlatformSupport()` and Embind `new Function` usage.
- **Open pre-existing PR #71 (`gemini/port-pr18-duckdb-threads-eh`)**: Left untouched per standing rules.
