# Phase 23 — Performance Results & Individual Attribution

## Aggregate Summary (Baseline `112ea0b` vs Phase 23)

| Workload | Metric | Baseline | Phase 23 | Delta | Notes |
| :--- | :--- | ---: | ---: | ---: | :--- |
| `duckdb-base.wasm` | Transpile wall time | 260,296.8 ms | **148,549.3 ms** | **-42.9%** | Single profiled run |
| `duckdb-base.wasm` | Transpile Peak RSS | 1,318.6 MB | **688.7 MB** | **-47.8%** | `ru_maxrss` |
| `duckdb-base.wasm` | Generated size | 2,320.6 MB | **978.4 MB** | **-57.8%** | 453 files |
| `unkernel-up.wasm` | Transpile wall time | 58,982.7 ms | **39,762.4 ms** | **-32.6%** | 3-run median (min 38,860.8, p95 39,832.8) |
| `unkernel-up.wasm` | Transpile Peak RSS | 379.9 MB | **300.7 MB** | **-20.8%** | 3-run median (min 300.7, p95 300.7) |
| `unkernel-up.wasm` | Generated size | 269.9 MB | **200.0 MB** | **-25.9%** | 141 files |
| `sqlite3.wasm` | Transpile wall time | 12,888.2 ms | **6,844.7 ms** | **-46.9%** | 3-run median (min 6,829.6, p95 7,584.2) |
| `sqlite3.wasm` | Transpile Peak RSS | 338.6 MB | **80.3 MB** | **-76.3%** | 3-run median (min 80.3, p95 80.8) |
| `sqlite3.wasm` | Generated size | 112.9 MB | **32.2 MB** | **-71.5%** | 35 files; `moon build --target js --release` = 14,240.6 ms |
| Pure-JS `i32_scan` | 30K aligned i32 store+load | 0.049 ms | **0.034 ms** | **-30.6%** | Node `v18.20.4`, bit-exact |
| Pure-JS `f64_dot` | 30K aligned f64 store+load | 0.055 ms | **0.046 ms** | **-16.4%** | Node `v18.20.4`, bit-exact |
| Pure-JS `i64_xor` | 30K aligned i64 store+load | 2.288 ms | 2.295 ms | +0.3% | BigInt overhead dominates; bit-exact |

## Step-by-Step Optimization Attribution

| ID | Optimization | Target Files | Measured Incremental Impact |
| :--- | :--- | :--- | :--- |
| **Opt C1** | Bound mutable `_w2m_mem_lim_*` hoisting (`<= 4` spans when `may_grow`) | `internal/moon_backend/simd_opt.mbt` | SQLite: wall `-21.6%`, RSS `-67.2%`, size `-71.5%`; unkernel: wall `-6.9%`, size `-25.9%`; DuckDB: size `-57.8%` (-1.34 GiB) |
| **Opt C2** | Streaming C UTF-8 file writer (`w2m_file_write_str`) | `cmd/main/ffi.c`, `cmd/main/main.mbt` | Eliminates per-flush `Array[Byte]` + `Bytes::from_array` allocation; contributes to DuckDB `chunk_finalize` `-61.5%` |
| **Opt C3** | Zero-copy `chunk_has_noncomment_substr` line scanner | `emitter_pkg.mbt` | Eliminates 2× full-chunk string copy in `chunk_finalize` (DuckDB `chunk_finalize` `43.2 s → 16.6 s`) |
| **Opt C4** | `already_verified` + skip unchanged exit verify | `internal/ssa_pass/pass.mbt`, `ssa_build.mbt` | Cumulative C1–C4: SQLite `-26.8%` wall, unkernel `-14.3%` wall |
| **Opt C5** | Dense `FixedArray` in `engine`/`dce` + structural `CseKey` | `internal/ssa_pass/{engine,dce,cse}.mbt` | Cumulative C1–C5: SQLite `-32.6%` wall (`ssa_simplify` `5.61 s → 3.83 s`); unkernel `ssa_simplify` `28.49 s → 20.72 s` |
| **Opt C6** | Shared `cached_defs` across `r01..r05` + dense `expr_plan.mbt` | `internal/ssa_pass/{engine,pass,expr_plan}.mbt` | Cumulative C1–C6: SQLite `-46.9%` wall, unkernel `-32.6%` wall, DuckDB `-42.9%` wall (`ssa_simplify` `-62.9%`) |
| **Opt R1** | Concise lazily cached TypedArray views + `DataView` fallback | `emitter_rt_js.mbt` | Pure-JS `i32_scan` `-30.6%`, `f64_dot` `-16.4%`; auto-invalidates on `memory.grow` |
| **Opt R2** | Lazily cached atomic TypedArray views | `emitter_rt_shared.mbt` | Eliminates per-atomic-op TypedArray allocation |
| **Opt R3** | `blit_from_bytes` + `unsafe_reinterpret_as_bytes` passive segment init | `emitter_pkg.mbt` | Eliminates byte-by-byte loop and `Bytes::from_array` on passive data segments |
| **Opt R4** | Fast-path 0–4 arg Emscripten host/export bridge calls | `tools/duckdb_legacy_eh/emscripten-core.mjs` | Eliminates `args.map(...)` allocation on common 0–4 arg bridge calls |

## Visual Report

See [`docs/phase23/report.html`](report.html), generated deterministically from measured JSON by `tools/phase23/report.mjs` with zero external CDN dependencies.
