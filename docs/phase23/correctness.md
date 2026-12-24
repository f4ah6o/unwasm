# Phase 23 — Correctness & Semantic Verification

## Preserved Phase 22 & WebAssembly Guarantees

Every Phase 23 optimization preserves strict WebAssembly semantics and all Phase 22 invariants:
1. **`PlanValidity` & `ssa_func_equal` (`internal/ssa_pass/plan_validity.mbt`)**: Unmodified; cached plans are still structurally validated before reuse.
2. **SIMD Exact Bit Preservation (`internal/ssa_pass/simd_rep.mbt`)**: Unmodified; `must_preserve_bits` backward worklist propagation continues to prevent JS float32 sNaN quietization.
3. **Default Control Nesting Depth (`ssa_validate.mbt`)**: `MAX_CONTROL_NESTING_DEPTH = 256` remains the default; deeper nesting requires explicit `--max-control-depth <n>`.
4. **Pure-JS Memory Cache Invalidation (`emitter_rt_js.mbt`, `emitter_rt_shared.mbt`)**: TypedArray views (`_w2m_i32`, `_w2m_f32`, `_w2m_f64`, `_w2m_i64`, `_w2m_u16`, `_w2m_i16`, `_w2m_dv`, and atomic views) are attached directly to the `Uint8Array` instance `self.data`. Whenever `Memory::grow` or `Runtime::restore` replaces `self.data`, old views become unreachable and fresh views are lazily created on the new backing buffer—eliminating stale-buffer aliasing.
5. **Unaligned & Bounds-Checked Semantics**: Any address not aligned to the access width (or where `data.byteOffset !== 0`) falls back to little-endian `DataView`. 32-bit unsigned address wraparound (`0xFFFFFFFF + 1`) still traps as out-of-bounds.
6. **Zero WebAssembly Runtime Dependency**: Generated JS contains 0 `WebAssembly.*` references and 0 `.wasm` references and executes with `globalThis.WebAssembly = undefined`.

## Local Verification Matrix

| Test Suite | Command | Result |
| :--- | :--- | :--- |
| MoonBit native unit & whitebox tests | `moon test --target native` | **1,493 / 1,493 PASS** |
| MoonBit JS unit & whitebox tests | `moon test --target js` | **1,446 / 1,446 PASS** |
| Phase 22 differential & trap classification | `node tools/phase22/differential.test.mjs` | **2 / 2 PASS** |
| Phase 22 SIMD sNaN bit-exactness (JS + Native vs Wasm) | `node tools/phase22/simd_bit_exact.test.mjs` | **1 / 1 PASS** |
| Phase 23 profiler, bounded hoisting, Pure-JS memory edge cases, `WebAssembly = undefined`, report null-safety | `node tools/phase23/regression.test.mjs` | **3 / 3 PASS** |
| Static check & formatting | `moon check --deny-warn && moon fmt` | **PASS (0 warnings, 0 diff)** |

## CI Verification (`.github/workflows/stable_check.yml`)

- Added `node tools/phase23/regression.test.mjs` to the `phase18-integration` job so every PR runs Phase 23 regression tests alongside `check (ubuntu/macos/windows)`, `moon prove`, `spec-conformance`, shared memory atomics, legacy EH, and DuckDB-Wasm SQL integration on Node 24.
