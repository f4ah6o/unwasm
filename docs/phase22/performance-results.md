# Phase 22 — Performance & Scaling Results

## Measurement Environment

- **OS / Kernel**: Linux x86_64 (`6.12.105+`)
- **CPU**: 2 vCPUs
- **Memory**: 7.8 GiB total (5.97 GiB available pre-run / 5.95 GiB post-run, 0 B swap)
- **Disk**: `/` overlay 4.0 GiB total (~1.08 GiB free)
- **MoonBit**: `moon 0.1.20261207 (454d7df 2026-12-07)`
- **Node.js**: `v18.20.4` (sandbox preinstalled runtime)
- **Baseline**: `683f96f84483ce4a4cd1987d11a7e965731e4c2c` (release native binary)
- **Candidate**: `gemini/phase22-correctness-complexity-repro` (release native binary)

## Local-Variable Scaling Benchmark (`tools/phase22/bench_locals_scaling.mjs`)

Synthetic Wasm modules with a single function containing `N` mutable `i32` locals (`local.set`/`local.get` chain), transpiled end-to-end with release native `unwasm`:

| N (Mutable Locals) | Baseline Cold (ms) | Baseline Warm Median (ms) | Candidate Cold (ms) | Candidate Warm Median (ms) | Warm Speedup |
|---:|---:|---:|---:|---:|---:|
| 1,000 | 16.41 | 14.74 | 11.65 | 11.45 | **1.29×** |
| 2,000 | 36.13 | 33.35 | 20.52 | 20.63 | **1.62×** |
| 4,000 | 96.78 | 93.66 | 44.16 | 42.73 | **2.19×** |
| 8,000 | 352.21 | 311.10 | 97.75 | 95.30 | **3.26×** |
| 16,000 | 1,020.12 | 1,021.99 | 213.24 | 208.61 | **4.90×** |

### Scaling Ratio Analysis (2× Input Growth)

- **Baseline (`683f96f`)**: `14.74 -> 33.35 (2.26×) -> 93.66 (2.81×) -> 311.10 (3.32×) -> 1,021.99 (3.29×)` — super-linear / O(N²) behavior dominated by `is_mutable_local` linear scans.
- **Candidate**: `11.45 -> 20.63 (1.80×) -> 42.73 (2.07×) -> 95.30 (2.23×) -> 208.61 (2.19×)` — linear O(N) scaling across the full 16× range.

## Telemetry Snapshot

- **Pre-run (`2026-12-24T00:34:38.182Z`)**: loadavg `[1.21, 1.30, 0.79]`, available RAM `5,966,327,808` B, disk free `1,079,271,424` B.
- **Post-run (`2026-12-24T00:34:45.843Z`)**: loadavg `[1.27, 1.31, 0.80]`, available RAM `5,945,737,216` B, disk free `1,077,223,424` B.

## Unexecuted Benchmarks (Environment Constraint)

- **Full DuckDB Wasm (`tools/phase20/duckdb.mjs`)**: Not executed in this sandbox because the full DuckDB build requires ~2.32 GiB of disk space while the container overlay has ~1.08 GiB free. All manifest, contract, source-identity, and lock mechanisms used by `duckdb.mjs` were verified via `tools/phase20/manifest.test.mjs` and `tools/phase20/phase20.test.mjs` (32/32 PASS).
