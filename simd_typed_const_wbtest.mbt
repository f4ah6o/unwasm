///|
/// Phase 20 regression: a V128 constant operand of a typed f32x4/f64x2
/// arithmetic op must be materialised from its bit pattern directly instead
/// of going through `@simd.i32x4_const` + `@simd.*_extract_lane`. On JS the
/// latter boxes the constant as BigInt and extracts each lane through Float
/// on every loop iteration.

///|
test "simd typed const: f32x4 constant operand uses bit reinterprets, not @simd extraction" {
  // 2.5f = 0x40200000 in all four lanes.
  let wm = emitter_wb_simd_module(
    [
      [
        LocalGet(0),
        V128Const(0x4020000040200000L, 0x4020000040200000L),
        V128FloatBin(F32x4, Mul),
      ],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_typed_const_f32"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("Float::reinterpret_from_int(1075838976)"))
  assert_false(scalar.contains("@simd.i32x4_const(0x40200000"))
}

///|
test "simd typed const: f64x2 constant operand uses bit reinterprets, not @simd extraction" {
  // 2.5d = 0x4004000000000000 in both lanes.
  let wm = emitter_wb_simd_module(
    [
      [
        LocalGet(0),
        V128Const(0x4004000000000000L, 0x4004000000000000L),
        V128FloatBin(F64x2, Mul),
      ],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_typed_const_f64"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("(4612811918334230528L).reinterpret_as_double()"))
  assert_false(scalar.contains("@simd.f64x2_extract_lane(_s_"))
  assert_false(scalar.contains("@simd.i64x2_const(0x4004000000000000"))
}
