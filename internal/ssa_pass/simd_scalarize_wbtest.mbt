///|
test "simd_scalarize: scalar-only function reports zero SIMD ops" {
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(@ssa.I32Add)
  b.return_()
  let f = b.finish()
  let report = analyze_simd_usage(f)
  assert_eq(report.total_simd_ops, 0)
  assert_false(report.has_v128_values)
  assert_false(func_uses_simd(f))
  assert_true(report.can_scalarize_pure())
}

///|
test "simd_scalarize: classifies const, bitwise, int, float, and shuffle ops" {
  let b = @ssa.Builder::new([], [@ssa.V128], [])
  b.const_v128(1L, 2L)
  b.const_v128(3L, 4L)
  b.bin(@ssa.I32x4Add)
  b.const_v128(5L, 6L)
  b.v128_f32x4_bin(@ssa.F32BinOp::Add)
  b.return_()
  let f = b.finish()
  let report = analyze_simd_usage(f)
  assert_eq(report.total_simd_ops, 5)
  assert_true(report.has_v128_values)
  assert_true(report.has_simd_int)
  assert_true(report.has_simd_float)
  assert_false(report.has_simd_memory)
  assert_false(report.has_simd_shuffle)
  assert_true(report.can_scalarize_pure())
  assert_true(func_uses_simd(f))
}

///|
test "simd_scalarize: marks shuffle and convert ops as non-pure-scalar" {
  let b = @ssa.Builder::new([@ssa.V128, @ssa.V128], [@ssa.V128], [])
  b.local_get(0)
  b.local_get(1)
  b.shuffle([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
  b.return_()
  let f = b.finish()
  let report = analyze_simd_usage(f)
  assert_true(report.has_simd_shuffle)
  assert_false(report.can_scalarize_pure())
  assert_eq(report.total_simd_ops, 1)
}
