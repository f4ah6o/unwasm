# Phase 23 — unkernel Investigation & Results

## Workload Profile

- **Fixture**: `unkernel-up.wasm` (`11,081,691` bytes, `sha256=00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69`)
- **Scale**: 15,849 defined functions, 83 imports, 9 exports, 36 data segments (1,594,345 bytes), 64 chunks, 141 generated files, 4,557,531 SSA ops, 21,200,346 SSA values.
- **CLI flag**: `--max-control-depth 1024` (the default remains `256` per Phase 15 / PR #105).

## Compiler Transpile Results (Baseline vs Phase 23, 3-run median)

| Metric | Baseline (`112ea0b`) | Phase 23 (3-run median) | Min / p95 | Delta |
| :--- | ---: | ---: | ---: | ---: |
| Transpile wall time | 58,982.7 ms | **39,762.4 ms** | 38,860.8 / 39,832.8 ms | **-32.6%** |
| Transpile Peak RSS | 379.9 MB | **300.7 MB** | 300.7 / 300.7 MB | **-20.8%** |
| Generated package size | 269,932,115 B | **199,958,166 B** | — | **-25.9%** |
| `ssa_simplify` | 28,494.6 ms | **11,146.9 ms** | — | **-60.9%** |

### Top Slowest Function (`f_15805`)

Even after Opt C1–C6, `f_15805` (chunk 62, 552,354 SSA values, 7.16 MB generated source) remains the single largest function at `1,248.7 ms` total (`ssa_simplify`: `446.7 ms`, `lower`: `527.3 ms`, `print`: `92.9 ms`), making `lower` the clear next target for Phase 24.

## Pure-JS Execution & Wasm-less Verification

`tools/phase23/unkernel_probe.mjs` verifies that `unwasm`-generated JS packages run strictly without a WebAssembly runtime:
- **Static check**: 0 `WebAssembly.*` references and 0 `.wasm` asset references in generated JS.
- **Runtime check**: Executed with `globalThis.WebAssembly = undefined` (verified in `tools/phase23/regression.test.mjs`).
- **U5+ boot limitation**: Full unkernel interactive shell boot (U5+) requires external virtio/initramfs/device-emulation host shims not bundled in this repository and is explicitly reported as `null` (`reason: "requires_external_virtio_initramfs_harness"`).
