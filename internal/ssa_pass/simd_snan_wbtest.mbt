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

///|
test "simd rep R22-01: mixed v128.load feeding f32x4.sqrt + i32x4.extract_lane + v128.store forces RepI32x4 on load, keeps RepF32x4 on sqrt" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(0), t_v(2))),
      // Heavy float arithmetic votes on v2 (weight 20 total)
      t_op(1, @ssa.F32x4Un(@ssa.Sqrt, t_v(2), t_v(3))),
      t_op(2, @ssa.F32x4Bin(@ssa.Add, t_v(2), t_v(3), t_v(4))),
      // Raw bit observers on the same v2
      t_op(3, @ssa.Store(@ssa.V128Store, rep_memarg(), t_v(1), t_v(2))),
      t_op(4, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepF32x4)
}

///|
test "simd rep R22-01: mixed v128.load with 2x f32x4.add + f32x4.abs/bitselect/shuffle keeps load RepI32x4" {
  let lanes = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
  let f = t_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(0), t_v(1))),
      t_op(1, @ssa.F32x4Bin(@ssa.Add, t_v(1), t_v(1), t_v(2))),
      t_op(2, @ssa.F32x4Bin(@ssa.Mul, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.F32x4Un(@ssa.Abs, t_v(1), t_v(4))),
      t_op(4, @ssa.V128Bitselect(t_v(1), t_v(4), t_v(1), t_v(5))),
      t_op(5, @ssa.I8x16Shuffle(lanes, t_v(1), t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(5), @moon_ast.RepI32x4)
}

///|
test "simd rep R22-01: mutable local carrying mixed float-arith + raw bit-observe forces RepI32x4" {
  let f = t_func_mut(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.V128],
    [1],
    [(1, t_v(1))],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.V128(0L, 0L), t_v(1))),
      t_op(1, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(0), t_v(2))),
      t_op(2, @ssa.LocalSet(1, t_v(2))),
      t_op(3, @ssa.LocalGet(1, t_v(3))),
      t_op(4, @ssa.F32x4Bin(@ssa.Add, t_v(3), t_v(3), t_v(4))),
      t_op(5, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(3), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.local_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepF32x4)
}

///|
test "simd rep R22-01: loop-carried & select v128 with raw observer forces RepI32x4 and converges" {
  // Loop param v2 used by f32x4.add (2x weight = 20) AND stored via v128.store.
  let inner = t_region(
    Some(t_l(1)),
    [@ssa.V128],
    [t_v(2)],
    [@ssa.V128],
    0,
    1,
    [
      t_op(2, @ssa.F32x4Bin(@ssa.Add, t_v(2), t_v(2), t_v(3))),
      t_op(3, @ssa.Store(@ssa.V128Store, rep_memarg(), t_v(0), t_v(2))),
      t_op(4, @ssa.Select(t_v(0), t_v(2), t_v(1), t_v(4))),
    ],
    @ssa.Br(t_l(1), [t_v(4)]),
  )
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(0), t_v(1))),
      t_op(1, @ssa.Loop([t_v(1)], inner, [t_v(5)])),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
}

///|
test "simd rep R22-01: function param used by f32x4.add AND returned directly stays RepI32x4" {
  let f = t_func(
    [@ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128],
    [t_op(0, @ssa.F32x4Bin(@ssa.Add, t_v(0), t_v(0), t_v(1)))],
    @ssa.Yield([t_v(0)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
}

///|
test "simd rep R22-01: pure load -> f32x4.add -> f32x4.sqrt -> store kernel stays RepF32x4" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(0), t_v(2))),
      t_op(1, @ssa.F32x4Bin(@ssa.Add, t_v(2), t_v(2), t_v(3))),
      t_op(2, @ssa.F32x4Un(@ssa.Sqrt, t_v(3), t_v(4))),
      t_op(3, @ssa.Store(@ssa.V128Store, rep_memarg(), t_v(1), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepF32x4)
}
