# Phase 22 — SIMD Exact Bit Preservation (R22-01)

## Root Cause

In `internal/ssa_pass/simd_rep.mbt`, `v128` representation selection used weighted voting across all uses of a value (`RepF32x4`, `RepF64x2`, `RepI32x4`, `RepPacked`). When a single `v128` value (for example, loaded via `v128.load`) was consumed by both floating-point arithmetic (such as `f32x4.sqrt`) and a raw-bit observer (`i32x4.extract_lane` or `v128.store`), weighted voting could select `RepF32x4`. On the JS target, storing a signaling NaN (`sNaN`) into a `Float` / `Float32Array` or float arithmetic representation can quietize the signaling bit (e.g. `0x7fa00001 -> 0x7fe00001`), violating WebAssembly's bit-exact preservation guarantee for `v128.load -> v128.store` and `i32x4.extract_lane`.

## Design & Fix

`internal/ssa_pass/simd_rep.mbt` now enforces a **hard semantic constraint** (`must_preserve_bits`) that weighted voting can never override:

1. **Raw-Bit Observer Seeding**: Any `v128` value consumed by a raw-bit-preserving operation (`v128.store`, `i32x4.extract_lane`, `i16x8`/`i8x16` lane ops, bitwise ops, shuffles, swizzles, bitmasks, calls, returns, globals, etc.) is marked `must_preserve_bits = true`.
2. **Monotone Backward Fixpoint (`compute_must_preserve_bits`)**:
   - Propagates `must_preserve_bits` backward through bit-preserving copies, `local.get`/`local.set`/`local.tee`, `select`, and block/loop parameters (`local_must_preserve_bits`).
   - Stops propagation at canonical float arithmetic definitions (`is_float_arith_def[v]`), because float arithmetic outputs (`f32x4.add`, `f32x4.mul`, `f32x4.sqrt`, etc.) already have canonical WebAssembly NaN semantics and do not carry uncanonicalized input `sNaN` payloads.
3. **Representation Constraint**:
   - Any value or local with `must_preserve_bits == true` is forbidden from selecting `RepF32x4` (falling back to `RepI32x4` / `RepPacked`, or `RepF64x2` where applicable).
   - Pure `f32x4` arithmetic kernels (`v128.load -> f32x4.add/mul/sqrt -> v128.store`) keep `RepF32x4` on both the loaded inputs (which have no raw-bit observer) and the arithmetic outputs (`is_float_arith_def`), preserving Phase 21 SIMD performance.

## Verification

- **Unit Tests (`internal/ssa_pass/simd_snan_wbtest.mbt`)**:
  - Mixed-use `v128.load` -> `f32x4.sqrt` + `i32x4.extract_lane` + `v128.store` selects `RepI32x4`.
  - Mixed-use through mutable `local.set`/`local.get`, `select`, loop parameters, and function parameters selects `RepI32x4`.
  - Pure `f32x4` arithmetic kernel still selects `RepF32x4`.
  - `moon test -p f4ah6o/unwasm/internal/ssa_pass` passes 246/246 on both native and JS targets.
- **End-to-End Differential Test (`tools/phase22/simd_bit_exact.test.mjs`)**:
  - Compiles a minimal Wasm module executing `f32x4.sqrt`, `i32x4.extract_lane`, and `v128.store` from the same `v128.load` (with all outputs independently observable so DCE cannot eliminate any use).
  - Tests all 9 required `f32` bit patterns (`0x7fa00001`, `0x7f800001`, `0xffa00001`, `0x7fc00001`, `0x80000000`, `0x00000000`, `0x7f800000`, `0xff800000`, `0x00000001`) plus `f64x2` `sNaN` (`0x7ff0000000000001`, `0xfff0000000000001`).
  - Confirms bit-exact agreement between Node.js `WebAssembly.Instance`, transpiled MoonBit JS target, and transpiled MoonBit Native target.
