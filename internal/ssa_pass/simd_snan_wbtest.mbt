///|
test "simd rep phase21: bit-preserving f32x4 ops select RepI32x4 to preserve sNaN bits on JS" {
  // f32x4.abs / f32x4.neg / f32x4.splat / f32x4.replace_lane / f32x4.pmin / f32x4.pmax
  let f = t_func(
    [@ssa.V128, @ssa.F32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.F32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      t_op(0, @ssa.F32x4Un(@ssa.Abs, t_v(0), t_v(2))),
      t_op(1, @ssa.F32x4Un(@ssa.Neg, t_v(2), t_v(3))),
      t_op(2, @ssa.F32x4Splat(t_v(1), t_v(4))),
      t_op(3, @ssa.F32x4ReplaceLane(1, t_v(3), t_v(1), t_v(5))),
      t_op(4, @ssa.F32x4Bin(@ssa.Pmin, t_v(5), t_v(4), t_v(6))),
      t_op(5, @ssa.F32x4Bin(@ssa.Pmax, t_v(6), t_v(4), t_v(7))),
    ],
    @ssa.Yield([t_v(7)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(5), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(6), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(7), @moon_ast.RepI32x4)
}

///|
test "simd rep phase21: pure f32x4 arithmetic kernel still selects RepF32x4" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.F32x4Bin(@ssa.Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.F32x4Bin(@ssa.Mul, t_v(2), t_v(1), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
}
