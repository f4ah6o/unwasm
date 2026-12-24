# Phase 23 Overview — Real-world Performance Engineering & Runtime Optimization

## Objective

Phase 23 measures and optimizes `unwasm` end-to-end on real-world large WebAssembly workloads—primarily **DuckDB-Wasm (`duckdb-base.wasm`, 33.7 MB, 54,897 defined functions)** and **unkernel (`unkernel-up.wasm`, 11.1 MB, 15,849 defined functions)**, plus **SQLite (`sqlite3.wasm`, 909 KB, 2,742 defined functions)** and Pure-JS memory microkernels—while preserving strict WebAssembly semantics, Phase 22 guarantees (`PlanValidity`, `ssa_func_equal`, SIMD `must_preserve_bits`, linear mutable-local bitmap, `MAX_CONTROL_NESTING_DEPTH = 256` default), and the Wasm-less generated JavaScript execution path (`WebAssembly = undefined`).

## Scope and Baseline

- **Baseline commit**: `112ea0bce9aae023b9c7ab69e568a8269aa417ce` (`main` immediately after squash-merging PR #111 / Phase 22).
- **Working branch**: `gemini/phase23-real-world-performance`.
- **Host environment**: Linux x86_64 (`6.12.105+`), Intel Xeon Platinum 8481C (2 logical CPUs), 7.8 GiB RAM, 4.0 GiB `/tmp` overlay, `moon 0.1.20261207`, `moonc v1.0.0-rc2+ca74ebe6d`, Node.js `v18.20.4` (local) / Node.js `24` (GitHub Actions `phase18-integration`).

## Headline Results (Measured)

| Workload | Metric | Baseline (`112ea0b`) | Phase 23 | Delta | Target | Status |
| :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| `duckdb-base.wasm` | Transpile wall time | 260,296.8 ms | 148,549.3 ms | **-42.9%** | -30% | Achieved |
| `duckdb-base.wasm` | Transpile Peak RSS | 1,318.6 MB | 688.7 MB | **-47.8%** | -20% | Achieved |
| `duckdb-base.wasm` | Generated package size | 2,320.6 MB | 978.4 MB | **-57.8%** | -15% | Achieved |
| `unkernel-up.wasm` | Transpile wall time (3-run median) | 58,982.7 ms | 39,762.4 ms | **-32.6%** | -30% | Achieved |
| `unkernel-up.wasm` | Transpile Peak RSS (3-run median) | 379.9 MB | 300.7 MB | **-20.8%** | -20% | Achieved |
| `unkernel-up.wasm` | Generated package size | 269.9 MB | 200.0 MB | **-25.9%** | -15% | Achieved |
| `sqlite3.wasm` | Transpile wall time (3-run median) | 12,888.2 ms | 6,844.7 ms | **-46.9%** | -30% | Achieved |
| `sqlite3.wasm` | Transpile Peak RSS (3-run median) | 338.6 MB | 80.3 MB | **-76.3%** | -20% | Achieved |
| `sqlite3.wasm` | Generated package size | 112.9 MB | 32.2 MB | **-71.5%** | -15% | Achieved |
| Pure-JS `i32_scan` | 30K aligned i32 store+load | 0.049 ms | 0.034 ms | **-30.6%** | -20% | Achieved |
| Pure-JS `f64_dot` | 30K aligned f64 store+load | 0.055 ms | 0.046 ms | **-16.4%** | -20% | Partial |
| Local DuckDB `moon build` / SQL | `moon build --target js --release` & SQL | N/A | N/A | N/A | -20% | Deferred to CI (`phase18-integration`; >4.5 GB disk required) |
| unkernel U5+ boot | Interactive kernel shell boot | N/A | N/A | N/A | -20% | Blocked (requires host VM / virtio / initramfs harness) |

## Implemented Deliverables

1. **Opt-in Compiler Phase Profiler & Control-Depth Flag** (`phase_profile.mbt`, `cmd/main/main.mbt`, `cmd/main/ffi.c`, `ssa_validate.mbt`): `--profile-phases` / `--profile-phases-out <path>` emits `unwasm-phase23-compiler-profile-v1` JSON with zero overhead when disabled; `--max-control-depth <n>` allows large generated modules (`unkernel`, `sqlite3`) to opt into deeper nesting while keeping the default strictly at `256`.
2. **Compiler Optimizations (Opt C1–C6)**: Bounded mutable `_w2m_mem_lim_*` hoisting (`internal/moon_backend/simd_opt.mbt`), streaming C UTF-8 file writer (`cmd/main/ffi.c`), zero-copy comment scanner (`emitter_pkg.mbt`), redundant SSA verify elision (`internal/ssa_pass/pass.mbt`), dense `FixedArray` dataflow tables & structural `#derive(Eq, Hash) CseKey` (`internal/ssa_pass/{engine,dce,cse,expr_plan}.mbt`), and shared `cached_defs` across `r01..r05`.
3. **Runtime & Codegen Optimizations (Opt R1–R4)**: Concise lazily cached TypedArray views with `DataView` unaligned fallback (`emitter_rt_js.mbt`), cached atomic TypedArray views (`emitter_rt_shared.mbt`), `blit_from_bytes` passive segment init (`emitter_pkg.mbt`), and 0–4 arg fast-path in Emscripten bridge (`tools/duckdb_legacy_eh/emscripten-core.mjs`).
4. **Reproducible Benchmark Harness & Static Report (`tools/phase23/`, `docs/phase23/report.html`)**: `environment.mjs`, `profile.mjs`, `unkernel_probe.mjs`, `run.mjs`, `compare.mjs`, `report.mjs`, `regression.test.mjs`, and zero-CDN self-contained HTML report.

## Document Index

- [Baseline Measurements](baseline.md)
- [Hotspot Analysis](hotspot-analysis.md)
- [DuckDB-Wasm Investigation](duckdb.md)
- [unkernel Investigation](unkernel.md)
- [Compiler Performance Engineering](compiler-performance.md)
- [Correctness & Verification](correctness.md)
- [Performance Results & Attribution](performance-results.md)
- [Remaining Issues & Future Work](remaining-issues.md)
- [Static Visual Report](report.html)
