///|
/// Step 3 representation selection + demand mask unit tests.

///|
fn rep_memarg() -> @ssa.MemArg {
  { align: 0, offset: 0, }
}

///|
test "simd rep: f32x4 affinity votes select RepF32x4 for inputs and output" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [t_op(1, @ssa.F32x4Bin(@ssa.Add, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.rep_of_name("p_0"), Some(@moon_ast.RepF32x4))
  assert_eq(plan.rep_of_name("v_2"), Some(@moon_ast.RepF32x4))
}

///|
test "simd rep: f64x2 affinity selects RepF64x2" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(1, @ssa.F64x2Bin(@ssa.Mul, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.F64x2Un(@ssa.Sqrt, t_v(2), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF64x2)
  assert_eq(plan.value_rep(1), @moon_ast.RepF64x2)
  assert_eq(plan.value_rep(2), @moon_ast.RepF64x2)
  assert_eq(plan.value_rep(3), @moon_ast.RepF64x2)
}

///|
test "simd rep: cross f32/f64 edge keeps defining affinity on tie" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(1, @ssa.F32x4Bin(@ssa.Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.F64x2Un(@ssa.Sqrt, t_v(2), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
  // v2: f32 def vote 10 vs f64 use vote 10 -> deterministic f32 tie-break.
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF64x2)
}

///|
test "simd rep: neutral load follows connected f32x4 value" {
  let f = t_func(
    [@ssa.V128, @ssa.I32],
    [],
    [@ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      t_op(1, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(1), t_v(2))),
      t_op(2, @ssa.F32x4Bin(@ssa.Mul, t_v(2), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepF32x4)
}

///|
test "simd rep: integer ops select RepI32x4 and cross-rep edge is explicit" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(1, @ssa.F32x4Bin(@ssa.Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(2), t_v(2), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
  // v2 is defined by an f32x4 op (10) and used by an integer op (6).
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepI32x4)
}

///|
test "simd rep: loop-carried parameter adopts loop-body f32x4 affinity" {
  let inner = t_region(
    Some(t_l(1)),
    [@ssa.V128],
    [t_v(1)],
    [@ssa.V128],
    0,
    1,
    [t_op(2, @ssa.F32x4Bin(@ssa.Add, t_v(1), t_v(1), t_v(2)))],
    @ssa.Br(t_l(1), [t_v(2)]),
  )
  let f = t_func(
    [],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Const(@ssa.V128(0L, 0L), t_v(0))),
      t_op(1, @ssa.Loop([t_v(0)], inner, [t_v(2)])),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepF32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
}

///|
test "simd rep: local representation follows local.set source" {
  let f = t_func_mut(
    [@ssa.V128],
    [],
    [@ssa.V128],
    [1],
    [(1, t_v(1))],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Const(@ssa.V128(0L, 0L), t_v(1))),
      t_op(1, @ssa.F32x4Bin(@ssa.Mul, t_v(0), t_v(0), t_v(2))),
      t_op(2, @ssa.LocalSet(1, t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.local_rep(1), @moon_ast.RepF32x4)
  assert_eq(plan.local_demand(1), 0xF)
  assert_eq(plan.rep_of_name("l_1"), Some(@moon_ast.RepF32x4))
  assert_eq(plan.value_rep(2), @moon_ast.RepF32x4)
}

///|
test "simd rep: unsupported convert output falls back to RepPacked" {
  let f = t_func(
    [@ssa.V128],
    [],
    [@ssa.V128, @ssa.V128],
    [t_op(1, @ssa.V128Convert(@ssa.F32x4ConvertI32x4S, t_v(0), t_v(1)))],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(0), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(1), @moon_ast.RepPacked)
}

///|
test "simd demand: extract_lane demands only that lane and propagates" {
  let f = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(1, @ssa.Bin(@ssa.I32x4Add, t_v(0), t_v(0), t_v(1))),
      t_op(2, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(1), 0x4)
  assert_eq(plan.value_demand(0), 0x4)
  assert_eq(plan.demand_of_name("p_0"), Some(0x4))
}

///|
test "simd demand: store demands all lanes" {
  let f = t_func(
    [@ssa.V128, @ssa.I32],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(1, @ssa.Bin(@ssa.I32x4Add, t_v(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.V128Store, rep_memarg(), t_v(2), t_v(1))),
    ],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(0), 0xF)
  assert_eq(plan.value_demand(1), 0xF)
}

///|
test "simd demand: shuffle maps demanded output word to source word" {
  let lanes : Array[Int32] = [
    16, 17, 18, 19, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
  ]
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(1, @ssa.I8x16Shuffle(lanes, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(2), @moon_ast.RepPacked)
  assert_eq(plan.value_demand(2), 0x1)
  assert_eq(plan.value_demand(0), 0x0)
  assert_eq(plan.value_demand(1), 0x1)
}

///|
test "simd demand: bitmask/all_true/any_true demand all lanes" {
  let f = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Bitmask(@ssa.I8x16U, t_v(0), t_v(1))),
      t_op(2, @ssa.AllTrue(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(3, @ssa.AnyTrue(t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(1)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(0), 0xF)
}

///|
test "simd demand: f64x2 masks are two bits wide" {
  let f = t_func(
    [@ssa.V128],
    [@ssa.F64],
    [@ssa.V128, @ssa.V128, @ssa.F64],
    [
      t_op(1, @ssa.F64x2Bin(@ssa.Mul, t_v(0), t_v(0), t_v(1))),
      t_op(2, @ssa.F64x2ExtractLane(1, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(1), @moon_ast.RepF64x2)
  assert_eq(plan.value_demand(1), 0x2)
  assert_eq(plan.value_demand(0), 0x2)
}

///|
test "simd demand: replace_lane does not demand the overwritten lane" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(1, @ssa.ReplaceLane(@ssa.I32x4, 1, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(2), 0x1)
  assert_eq(plan.value_demand(0), 0x1)
}

///|
test "simd demand: pure unused chain has zero demand while load trap stays" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.V128, @ssa.I32],
    [t_op(1, @ssa.Load(@ssa.V128Load, rep_memarg(), t_v(1), t_v(0)))],
    @ssa.Yield([]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(0), 0)
}
