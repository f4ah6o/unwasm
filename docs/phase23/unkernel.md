# Phase 23 — unkernel Investigation & Results

## Workload Profile

- **Fixture**: `unkernel-up.wasm` (`11,081,691` bytes, `sha256=00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69`)
- **Scale**: 15,849 defined functions, 83 imports, 9 exports, 36 data segments (1,594,345 bytes), 64 chunks, 141 generated files, 4,557,531 SSA ops, 21,200,346 SSA values.
- **CLI flag**: `--max-control-depth 1024` (the default remains `256` per Phase 15 / PR #105).

## Compiler Transpile Results (Baseline vs Phase 23, 3-run median)

| Metric | Baseline (`112ea0b`) | Phase 23 (3-run median) | Min / p95 | Delta |
| :--- | ---: | ---: | ---: | ---: |
| Transpile wall time | 58,982.7 ms | **39,762.4 ms** | 38,860.8 / 39,832.8 ms | **-32.6%** |
| Transpile Peak RSS | 379.9 MiB | **300.7 MiB** | 300.7 / 300.7 MiB | **-20.8%** |
| Generated package size | 269,932,115 B | **199,958,166 B** | — | **-25.9%** |
| `ssa_simplify` | 28,494.6 ms | **11,146.9 ms** | — | **-60.9%** |

### Top Slowest Function (`f_15805`)

Even after Opt C1–C6, `f_15805` (chunk 62, 552,354 SSA values, 7.16 MB generated source) remains the single largest function at `1,248.7 ms` total (`ssa_simplify`: `446.7 ms`, `lower`: `527.3 ms`, `print`: `92.9 ms`), making `lower` the clear next target for Phase 24.

## Unified U0–U8 Boot Milestones & Pure-JS Verification

`tools/phase23/unkernel_probe.mjs` (`unwasm-phase23-unkernel-probe-v2`) strictly separates **Pure-JS verification** (`WebAssembly = undefined`, 0 `WebAssembly.*` / `.wasm` references) from **kernel boot milestones (U0–U8)** and distinguishes **actual `unkernel-up.wasm`** from **synthetic fixtures**:

| Milestone | Condition | Actual `unkernel-up.wasm` (Phase 23) | Synthetic Fixture Probe Tests |
| :--- | :--- | :--- | :--- |
| **U0** | Fixture verified (`sha256` match) | Reached (`00c447f7...`) | Reached (`fixture_kind: "synthetic"`) |
| **U1** | Transpilation completed | Reached (`39,762.4 ms` median, 141 files) | N/A (`not_verified_by_standalone_probe`) |
| **U2** | MoonBit JS build completed | Deferred to Phase 24 (`null`) | Reached |
| **U3** | Generated JS initialized (`WebAssembly = undefined`) | Deferred to Phase 24 (`null`) | Reached |
| **U4** | Kernel entry `_start` reached expected `wasm_switch_to` boundary | Deferred to Phase 24 (`null`) | Verified (plus 8 negative failure cases) |
| **U5–U8** | Kernel boot log / userspace / shell prompt / command | Not reached (`null`; requires cooperative/stackful task switching + initramfs) | Not reached (`null`) |

Synthetic probe tests (`tools/phase23/regression.test.mjs`) verify that missing `create_instance`, invalid instance objects, missing `_start`, unexpected JS errors (including spoofed sentinel strings), unrelated Wasm traps, unexpected normal return, and `WebAssembly` references all fail with `ok: false` and non-zero CLI exit status. Synthetic fixture passes are never counted as actual `unkernel-up.wasm` boot milestones.
