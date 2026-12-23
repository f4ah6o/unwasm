///|
/// Step 3 SIMD demand: additional-use audit for PR #98's lane analysis.
///
/// #98's lane analysis (`demand.mbt`) narrows only these definitions:
/// `v128.const`, `i32x4.splat`, `f32x4.splat`, `i32x4.replace_lane`,
/// `f32x4.replace_lane`, `i32x4.add/sub/mul`, `f32x4.add/sub/mul/div`, rooted
/// at `i32x4.extract_lane` or `f32x4.extract_lane`. Every other use falls back
/// to a full 15 mask. These tests pin that #100 already narrows every one of
/// those uses (so #98 adds no new use), and that #100 narrows more besides.

///|
test "simd demand extra: #98 i32x4 splat/add/replace/extract is already narrowed" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(1))),
      t_op(1, @ssa.Const(@ssa.V128(0L, 0L), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.ReplaceLane(@ssa.I32x4, 1, t_v(3), t_v(0), t_v(4))),
      t_op(4, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepI32x4)
  assert_eq(plan.value_demand(4), 0x4)
  assert_eq(plan.value_demand(3), 0x4)
  assert_eq(plan.value_demand(2), 0x4)
  assert_eq(plan.value_demand(1), 0x4)
}

///|
test "simd demand extra: #98 f32x4 splat/div/replace/extract is already narrowed" {
  let f = t_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      t_op(0, @ssa.F32x4Splat(t_v(0), t_v(1))),
      t_op(1, @ssa.F32x4Splat(t_v(0), t_v(2))),
      t_op(2, @ssa.F32x4Bin(@ssa.Div, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.F32x4ReplaceLane(1, t_v(3), t_v(0), t_v(4))),
      t_op(4, @ssa.F32x4ExtractLane(2, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let plan = analyze_simd_rep(f)
  // Phase 21: F32x4Splat and F32x4ReplaceLane stay in RepI32x4 (bit-preserving),
  // while F32x4Bin(Div) remains RepF32x4 and lane demand stays narrowed to 0x4.
  assert_eq(plan.value_rep(1), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(2), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(3), @moon_ast.RepI32x4)
  assert_eq(plan.value_rep(4), @moon_ast.RepI32x4)
  assert_eq(plan.value_demand(4), 0x4)
  assert_eq(plan.value_demand(3), 0x4)
  assert_eq(plan.value_demand(2), 0x4)
  assert_eq(plan.value_demand(1), 0x4)
}

///|
test "simd demand extra: replace overwritten lane leaves upstream chain at zero demand" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32x4Add, t_v(1), t_v(1), t_v(2))),
      t_op(2, @ssa.ReplaceLane(@ssa.I32x4, 1, t_v(2), t_v(0), t_v(3))),
      t_op(3, @ssa.ExtractLane(@ssa.I32x4, 1, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let plan = analyze_simd_rep(f)
  assert_eq(plan.value_demand(3), 0x2)
  assert_eq(plan.value_demand(2), 0x0)
  assert_eq(plan.value_demand(1), 0x0)
}

///|
test "simd demand extra: #100 narrows i32x4 min/bitwise/shift/cmp beyond #98" {
  // i32x4.min_s: #98 treats it as an unknown use (full mask), #100 propagates.
  let fmin = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32x4MinS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 1, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pmin = analyze_simd_rep(fmin)
  assert_eq(pmin.value_demand(2), 0x2)
  assert_eq(pmin.value_demand(0), 0x2)
  assert_eq(pmin.value_demand(1), 0x2)

  // v128.and: #98 falls back to full; #100 propagates word-wise.
  let fand = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.V128And, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 3, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pand = analyze_simd_rep(fand)
  assert_eq(pand.value_demand(2), 0x8)
  assert_eq(pand.value_demand(0), 0x8)
  assert_eq(pand.value_demand(1), 0x8)

  // i32x4.shl: #98 full; #100 propagates the vector input only.
  let fshl = t_func(
    [@ssa.I32, @ssa.V128],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.V128Shift(@ssa.I32x4, @ssa.Shl, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pshl = analyze_simd_rep(fshl)
  assert_eq(pshl.value_demand(2), 0x1)
  assert_eq(pshl.value_demand(1), 0x1)

  // i32x4.eq: #98 full; #100 propagates lane-wise to both operands.
  let fcmp = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.V128Cmp(@ssa.I32x4Eq, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pcmp = analyze_simd_rep(fcmp)
  assert_eq(pcmp.value_demand(2), 0x4)
  assert_eq(pcmp.value_demand(0), 0x4)
  assert_eq(pcmp.value_demand(1), 0x4)
}

///|
test "simd demand extra: #100 narrows f32x4 sqrt/f64x2 add/shuffle/bitselect/select beyond #98" {
  // f32x4.sqrt: #98 full; #100 propagates the demanded lane.
  let fsqrt = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.F32x4Un(@ssa.Sqrt, t_v(0), t_v(1))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let psqrt = analyze_simd_rep(fsqrt)
  assert_eq(psqrt.value_rep(1), @moon_ast.RepF32x4)
  assert_eq(psqrt.value_demand(1), 0x1)
  assert_eq(psqrt.value_demand(0), 0x1)

  // f64x2.add: #98 full; #100 uses two-bit f64 lane masks.
  let fadd = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.F64],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.F64],
    [
      t_op(0, @ssa.F64x2Bin(@ssa.Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.F64x2ExtractLane(1, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pfadd = analyze_simd_rep(fadd)
  assert_eq(pfadd.value_rep(2), @moon_ast.RepF64x2)
  assert_eq(pfadd.value_demand(2), 0x2)
  assert_eq(pfadd.value_demand(0), 0x2)
  assert_eq(pfadd.value_demand(1), 0x2)

  // i8x16.shuffle: #98 full; #100 maps each demanded word to its source word.
  let lanes : Array[Int32] = [
    16, 17, 18, 19, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11,
  ]
  let fshuf = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.I8x16Shuffle(lanes, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pshuf = analyze_simd_rep(fshuf)
  assert_eq(pshuf.value_rep(2), @moon_ast.RepPacked)
  assert_eq(pshuf.value_demand(2), 0x1)
  assert_eq(pshuf.value_demand(0), 0x0)
  assert_eq(pshuf.value_demand(1), 0x1)

  // v128.bitselect with an i32x4 output: #98 full; #100 propagates word-wise.
  let fbsel = t_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 1, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let pbsel = analyze_simd_rep(fbsel)
  assert_eq(pbsel.value_demand(3), 0x2)
  assert_eq(pbsel.value_demand(0), 0x2)
  assert_eq(pbsel.value_demand(1), 0x2)
  assert_eq(pbsel.value_demand(2), 0x2)

  // select: #98 full; #100 demands the selected lanes from BOTH operands,
  // because both operands are already evaluated in Wasm.
  let fsel = t_func(
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let psel = analyze_simd_rep(fsel)
  assert_eq(psel.value_demand(3), 0x4)
  assert_eq(psel.value_demand(1), 0x4)
  assert_eq(psel.value_demand(2), 0x4)
}

///|
test "simd demand extra: uses neither selector narrows keep full demand" {
  // i16x8.add: neither #98 nor #100 propagates through sub-word arithmetic.
  let fadd16 = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I16x8Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let p16 = analyze_simd_rep(fadd16)
  // The output still only feeds extract_lane 0, but both operands of the
  // unsupported sub-word op are demanded in full.
  assert_eq(p16.value_demand(2), 0x1)
  assert_eq(p16.value_demand(0), 0xF)
  assert_eq(p16.value_demand(1), 0xF)

  // i8x16.swizzle: #98/#100 both full.
  let fswiz = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I8x16Swizzle, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let psw = analyze_simd_rep(fswiz)
  assert_eq(psw.value_demand(2), 0x1)
  assert_eq(psw.value_demand(0), 0xF)
  assert_eq(psw.value_demand(1), 0xF)

  // i32x4.dot_i16x8_s: #98/#100 both full.
  let fdot = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.V128Dot(t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let pdot = analyze_simd_rep(fdot)
  assert_eq(pdot.value_demand(2), 0x1)
  assert_eq(pdot.value_demand(0), 0xF)
  assert_eq(pdot.value_demand(1), 0xF)

  // bitmask / all_true / any_true observe the whole vector: full demand.
  let fmask = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bitmask(@ssa.I8x16U, t_v(0), t_v(1))),
      t_op(1, @ssa.AllTrue(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(2, @ssa.AnyTrue(t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(1)]),
  )
  let pmask = analyze_simd_rep(fmask)
  assert_eq(pmask.value_demand(0), 0xF)

  // call argument: full demand.
  let fcall = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32],
    [t_op(0, @ssa.Call(0, 0, 0, [@ssa.V128], [@ssa.I32], [t_v(0)], [t_v(1)]))],
    @ssa.Yield([t_v(1)]),
  )
  let pcall = analyze_simd_rep(fcall)
  assert_eq(pcall.value_demand(0), 0xF)
}
