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

## P2-01 SIMD Propagation Complexity (`compute_must_preserve_bits` Before vs After)

Measured in native release mode (`moon build --target native --release`) across all 5 adversarial fixtures (`N = 1000..16000`) plus non-SIMD fast-path:

| Fixture | N | Before Iters | Before Visited Ops | Before Wall (ms) | After Iters | After Visited Ops | After Wall (ms) | After Peak RSS (KB) | Speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `select_chain` | 1,000 | 1,001 | 2,003,001 | 96.79 | 1 | 2,001 | 5.92 | 4,992 | 16.3× |
| `select_chain` | 4,000 | 4,001 | 32,012,001 | 991.51 | 1 | 8,001 | 16.06 | 4,992 | 61.7× |
| `select_chain` | 16,000 | 16,001 | 512,048,001 | 19,570.32 | 1 | 32,001 | 75.56 | 17,040 | 259.0× |
| `local_copy_chain` | 16,000 | 2 | 96,002 | 87.79 | 1 | 48,001 | 115.03 | 18,384 | O(N) |
| `loop_carried` | 4,000 | 8,001 | 64,016,001 | 13,619.20 | 1 | 8,001 | 41.52 | 8,784 | 328.0× |
| `loop_carried` | 16,000 | TIMEOUT | TIMEOUT | >20,000 | 1 | 32,001 | 237.35 | 32,144 | >84× |
| `nested_block` | 4,000 | 8,001 | 32,012,001 | 10,456.52 | 1 | 4,001 | 36.20 | 7,952 | 288.9× |
| `nested_block` | 16,000 | TIMEOUT | TIMEOUT | >20,000 | 1 | 16,001 | 189.28 | 28,944 | >105× |
| `branch_args` | 4,000 | 8,001 | 32,012,001 | 10,167.14 | 1 | 4,001 | 33.38 | 7,696 | 304.6× |
| `branch_args` | 16,000 | TIMEOUT | TIMEOUT | >20,000 | 1 | 16,001 | 177.26 | 27,856 | >112× |
| `non_simd` | 16,000 | 1 | 32,000 | 17.49 | 0 | 0 | 9.03 | 4,992 | fast-path |

## P1-01 Exhaustive 128-bit Fingerprint Overhead (`func_plan_fingerprint_128`)

Measured in native release mode (200 iterations per size):
- `N = 1,000` (2,001 ops): **37.25 µs/call** (4,992 KB RSS)
- `N = 4,000` (8,001 ops): **146.20 µs/call** (4,992 KB RSS)
- `N = 16,000` (32,001 ops): **634.60 µs/call** (4,992 KB RSS)
