# Phase 23 — DuckDB-Wasm Investigation & Results

## Workload Profile

- **Fixture**: `duckdb-base.wasm` (`33,733,211` bytes, `sha256=76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119`)
- **Scale**: 54,897 defined functions, 144 imports, 60,224 exports, 9,386 data segments (2,215,716 bytes), 453 generated files across chunks.

## Compiler Transpile Results (Baseline vs Phase 23 Opt C1–C6)

| Metric | Baseline (`112ea0b`) | Phase 23 (Opt C1–C6) | Delta |
| :--- | ---: | ---: | ---: |
| Transpile wall time | 260,296.8 ms | **148,549.3 ms** | **-42.9%** (-111.7 s) |
| Transpile Peak RSS | 1,318.6 MB | **688.7 MB** | **-47.8%** (-629.9 MB) |
| Generated package size | 2,320,635,947 B | **978,438,084 B** | **-57.8%** (-1.34 GiB) |

### Phase-by-Phase Breakdown

| Phase | Baseline (ms) | Phase 23 (ms) | Delta |
| :--- | ---: | ---: | ---: |
| `ssa_simplify` | 102,111.5 | **37,872.9** | **-62.9%** |
| `lower` | 55,672.5 | **50,338.8** | **-9.6%** |
| `chunk_finalize` | 43,240.3 | **16,643.7** | **-61.5%** |
| `print` | 19,410.9 | **8,120.3** | **-58.2%** |
| `ssa_verify` | 12,120.6 | **11,527.7** | **-4.9%** |
| `ssa_build` | 6,533.9 | **6,299.0** | **-3.6%** |
| `validate_module` | 5,857.3 | **5,554.4** | **-5.2%** |

## Impact on Generated Output & Downstream Build

Reducing generated MoonBit source from **2.32 GiB** to **978.4 MB** (-57.8%) directly relieves memory pressure, file I/O, and parse/typecheck volume in `moonc`. In addition:
- **Opt R1** (`emitter_rt_js.mbt`) accelerates aligned multi-byte loads/stores in Pure-JS execution via cached TypedArray views while preserving exact `DataView` fallback for unaligned accesses and automatic invalidation on `memory.grow`.
- **Opt R4** (`tools/duckdb_legacy_eh/emscripten-core.mjs`) removes per-call `args.map(...)` allocation for 0–4 argument host/export invocations.

## Local Environment Constraint & CI Verification

- On this container (`/tmp` overlay total `4.0 GiB`, available `1.5–2.3 GiB`), `moon build --target js --release` on the 978 MB generated DuckDB package requires >4.5 GiB of disk for `_build/` intermediates and therefore cannot complete locally (`status: null`, `reason: "local_tmpfs_4gb_limit_requires_gt_4.5gb_disk"`).
- Full DuckDB-Wasm transpile, `moon build --target js --release`, and SQL integration execution are verified in GitHub Actions `phase18-integration` (`tools/duckdb_legacy_eh/run-sql.sh` on Node 24).
