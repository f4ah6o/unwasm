# Phase 23 Baseline Measurements

## Measurement Environment

All local baseline and candidate measurements were executed on the same host using identical native release builds of `cmd/main`:

- **Baseline commit**: `112ea0bce9aae023b9c7ab69e568a8269aa417ce` (`main`, post-PR #111)
- **OS / Kernel**: `Linux ace 6.12.105+ #1 SMP Sat Sep 19 19:37:41 UTC 2026 x86_64 GNU/Linux`
- **CPU**: `Intel(R) Xeon(R) Platinum 8481C`, `x86_64`, 2 logical CPUs
- **Memory**: `7.8 GiB` total (~6.7–7.0 GiB available), Swap `0 B`
- **Tmpfs (`/tmp`)**: `4.0 GiB` total (`1.5–2.3 GiB` available)
- **Toolchain**: `moon 0.1.20261207 (454d7df 2026-12-07)`, `moonc v1.0.0-rc2+ca74ebe6d (2026-12-04)`, Node.js `v18.20.4`, `git 2.39.5`
- **Peak RSS collection**: Python `resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss` (GNU `/usr/bin/time` is not installed on this container).

## Pinned Wasm Fixtures

| Fixture | File Size (bytes) | SHA-256 | Defined Funcs | Imports | Exports | Data Segments |
| :--- | ---: | :--- | ---: | ---: | ---: | ---: |
| `duckdb-base.wasm` | 33,733,211 | `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119` | 54,897 | 144 | 60,224 | 9,386 (2,215,716 B) |
| `unkernel-up.wasm` | 11,081,691 | `00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69` | 15,849 | 83 | 9 | 36 (1,594,345 B) |
| `sqlite3.wasm` | 909,466 | `179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5` | 2,742 | 36 | 269 | 432 (95,426 B) |

## Baseline Transpile Results (`112ea0b` + opt-in profiler)

| Fixture | CLI Flags | Wall Time (ms) | Peak RSS (MB) | Generated Size (bytes) | Files |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `duckdb-base.wasm` | `--profile-phases-out` (default depth 256) | 260,296.8 | 1,318.6 | 2,320,635,947 | 453 |
| `duckdb-base.wasm` | unprofiled (`112ea0b` clean) | 269,709.7 | 1,318.6 | 2,320,635,947 | 453 |
| `unkernel-up.wasm` | `--max-control-depth 1024 --profile-phases-out` | 58,982.7 | 379.9 | 269,932,115 | 141 |
| `sqlite3.wasm` | `--max-control-depth 1024 --profile-phases-out` | 12,888.2 | 338.6 | 112,919,095 | 35 |

> **Note on control nesting depth**: Both `unkernel-up.wasm` and `sqlite3.wasm` contain C/Rust compiler-emitted nested `block`/`if` chains exceeding the Phase 15 safety default (`MAX_CONTROL_NESTING_DEPTH = 256`). Phase 23 preserves the default `256` and exposes an opt-in `--max-control-depth <n>` CLI flag so these workloads can be benchmarked without weakening default DoS protection.

## Baseline Phase Breakdown (`duckdb-base.wasm`)

| Phase | Baseline Time (ms) | Share of Profiled Sum |
| :--- | ---: | ---: |
| `ssa_simplify` | 102,111.5 | 41.1% |
| `lower` | 55,672.5 | 22.4% |
| `chunk_finalize` | 43,240.3 | 17.4% |
| `print` | 19,410.9 | 7.8% |
| `ssa_verify` | 12,120.6 | 4.9% |
| `ssa_build` | 6,533.9 | 2.6% |
| `validate_module` | 5,857.3 | 2.4% |
| `inline` | 1,492.6 | 0.6% |
| `decode` | 544.5 | 0.2% |
| `module_plan` | 524.6 | 0.2% |

## Baseline Pure-JS Runtime Microkernels (Node `v18.20.4`)

| Microkernel | Workload | Baseline (ms) |
| :--- | :--- | ---: |
| `i32_scan` | 30,000 aligned `i32.store` + `i32.load` | 0.049 |
| `f64_dot` | 30,000 aligned `f64.store` + `f64.load` | 0.055 |
| `i64_xor` | 30,000 aligned `i64.store` + `i64.load` | 2.288 |

## Unmeasured Local Metrics (Explicitly Recorded as `null`)

- **Local `duckdb-base.wasm` `moon build --target js --release` & DuckDB SQL execution**: `null` (`reason: "local_tmpfs_4gb_limit_requires_gt_4.5gb_disk"`). Validated on GitHub Actions `phase18-integration` (Node 24).
- **unkernel U5+ interactive boot**: `null` (`reason: "requires_external_virtio_initramfs_harness"`). Pure-JS instantiation, zero `WebAssembly` dependency, and export surface are verified locally via `tools/phase23/unkernel_probe.mjs`.
