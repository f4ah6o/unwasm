///|
/// Regression tests for f64x2 demand masks in Step 3 SIMD representation
/// selection. These cases used to under-demand the upper f64 lane (or the
/// second word of an f32x4-held vector) and produced wrong scalar code.

///|
test "simd demand regression: f64x2.cmp lane 1 demands lane 1 of both operands" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.F64x2Cmp(@ssa.Eq, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF64x2)
  assert_eq(plan.value_rep(1), @moon_ast.RepF64x2)
  assert_eq(plan.value_rep(2), @moon_ast.RepPacked)
  assert_eq(plan.value_demand(2), 0x4)
  assert_eq(plan.value_demand(0), 0x2)
  assert_eq(plan.value_demand(1), 0x2)
}

///|
test "simd demand regression: stored f64x2.cmp demands both lanes of both operands" {
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.F64x2Cmp(@ssa.Eq, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Store(@ssa.V128Store, rep_memarg(), t_v(3), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(2), 0xF)
  assert_eq(plan.value_demand(0), 0x3)
  assert_eq(plan.value_demand(1), 0x3)
}

///|
test "simd demand regression: f64x2 bitselect lane 1 demands the upper double lane" {
  let f = t_func(
    [@ssa.F64, @ssa.F64, @ssa.V128],
    [@ssa.F64],
    [@ssa.F64, @ssa.F64, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F64],
    [
      t_op(0, @ssa.F64x2Splat(t_v(0), t_v(3))),
      t_op(1, @ssa.F64x2Splat(t_v(1), t_v(4))),
      t_op(2, @ssa.V128Bitselect(t_v(3), t_v(4), t_v(2), t_v(5))),
      t_op(3, @ssa.F64x2ExtractLane(1, t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(5), @moon_ast.RepF64x2)
  assert_eq(plan.value_demand(5), 0x2)
  assert_eq(plan.value_demand(3), 0x2)
  assert_eq(plan.value_demand(4), 0x2)
  assert_eq(plan.value_demand(2), 0xC)
}

///|
test "simd demand regression: i32x4.replace_lane into f64x2-held value keeps f32 upper words" {
  let f = t_func(
    [@ssa.F32, @ssa.I32],
    [@ssa.F64],
    [@ssa.F32, @ssa.V128, @ssa.I32, @ssa.V128, @ssa.F64],
    [
      t_op(0, @ssa.F32x4Splat(t_v(0), t_v(1))),
      t_op(1, @ssa.ReplaceLane(@ssa.I32x4, 0, t_v(1), t_v(2), t_v(3))),
      t_op(2, @ssa.F64x2ExtractLane(1, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let plan = analyze_simd_rep(f)
  // Phase 21: F32x4Splat stays in RepI32x4 to preserve sNaN bits on JS.
  assert_eq(plan.value_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF64x2)
  assert_eq(plan.value_demand(3), 0x2)
  assert_eq(plan.value_demand(1), 0xC)
}
