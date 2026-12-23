///|
/// Phase 19 Agent A: 需要ビット・需要レーンに基づくスカラー表現選択の
/// whitebox テスト。ON/OFF 差分・適用条件・拒否例・境界値を固定する。

///|
fn demand_opts(enabled : Bool) -> LowerMemOpts {
  {
    enable_addr: false,
    enable_bce: false,
    enable_licm: false,
    enable_expr: false,
    direct_callees: Map([]),
    enable_store_sink: false,
    mem_shared: false,
    has_memory: false,
    mem_min_pages: 0,
    fast_memory: false,
    enable_demand: enabled,
    enable_loop_bce: false,
    enable_unroll: false,
  }
}

///|
fn demand_lower(f : @ssa.Func, enabled : Bool) -> String {
  p10_lower(f, demand_opts(enabled))
}

///|
test "demand i64: narrows add/sub/mul/and/or/xor chain under wrap" {
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Const(@ssa.I64(7L), p10_v(2))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64Sub, p10_v(3), p10_v(0), p10_v(4))),
      p10_op(3, @ssa.Bin(@ssa.I64Mul, p10_v(4), p10_v(2), p10_v(5))),
      p10_op(4, @ssa.Bin(@ssa.I64And, p10_v(5), p10_v(1), p10_v(6))),
      p10_op(5, @ssa.Bin(@ssa.I64Or, p10_v(6), p10_v(0), p10_v(7))),
      p10_op(6, @ssa.Bin(@ssa.I64Xor, p10_v(7), p10_v(1), p10_v(8))),
      p10_op(7, @ssa.Un(@ssa.I32WrapI64, p10_v(8), p10_v(9))),
    ],
    @ssa.Yield([p10_v(9)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("let v_2 = 7L"))
  assert_true(off.contains("let v_3 = p_0 + p_1"))
  assert_true(off.contains("let v_9 = v_8.to_int()"))
  assert_false(on.contains("7L"))
  assert_false(on.contains("let v_2 ="))
  assert_false(on.contains("let v_3 ="))
  assert_true(on.contains("p_0.to_int() + p_1.to_int()"))
  assert_true(on.contains("* 7"))
  assert_true(on.contains("& p_1.to_int()"))
  assert_true(on.contains("^ p_1.to_int()"))
}

///|
test "demand i64: extend_i32_s/u under wrap is just the i32 input" {
  for op in [@ssa.I64ExtendI32S, @ssa.I64ExtendI32U] {
    let f = p10_func(
      [@ssa.I32],
      [@ssa.I32],
      [@ssa.I32, @ssa.I64, @ssa.I32],
      [
        p10_op(0, @ssa.Un(op, p10_v(0), p10_v(1))),
        p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(1), p10_v(2))),
      ],
      @ssa.Yield([p10_v(2)]),
    )
    let off = demand_lower(f, false)
    let on = demand_lower(f, true)
    assert_false(off.contains("let v_2 = p_0"))
    assert_true(on.contains("let v_2 = p_0"))
    assert_false(on.contains("to_int"))
  }
}

///|
test "demand i64: constant shl amounts 0/31/32/63/64 and non-constant shift" {
  // (amount, expected narrowed expression fragment, whether narrowed)
  let cases : Array[(Int32, String, Bool)] = [
    (0, "let v_3 = p_0.to_int()", true),
    (31, "@rt.i32_shl(p_0.to_int(), 31)", true),
    (32, "let v_3 = p_0.to_int() & 0", true),
    (63, "let v_3 = p_0.to_int() & 0", true),
    (64, "let v_3 = p_0.to_int()", true),
    (65, "@rt.i32_shl(p_0.to_int(), 1)", true),
  ]
  for c in cases {
    let (amount, frag, narrowed) = c
    let f = p10_func(
      [@ssa.I64],
      [@ssa.I32],
      [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
      [
        p10_op(0, @ssa.Const(@ssa.I64(amount.to_int64()), p10_v(1))),
        p10_op(1, @ssa.Bin(@ssa.I64Shl, p10_v(0), p10_v(1), p10_v(2))),
        p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      ],
      @ssa.Yield([p10_v(3)]),
    )
    let off = demand_lower(f, false)
    let on = demand_lower(f, true)
    assert_true(off.contains("@rt.i64_shl"))
    if narrowed {
      assert_true(on.contains(frag))
      assert_false(on.contains("@rt.i64_shl"))
    } else {
      assert_eq(on, off)
    }
  }
  // 非定数 shift 量は狭めない（量は 63 でマスクされるが、上位需要の解析が
  // できないため従来の i64 計算を維持する）。
  let dyn_shift = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Shl, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(dyn_shift, true), demand_lower(dyn_shift, false))
}

///|
test "demand i64: right shift / compare / div / sign-extend are not narrowed" {
  // i64.shr_u(x, const) は x の上位ビットに依存するので x を狭めない。
  let shr = p10_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Const(@ssa.I64(1L), p10_v(1))),
      p10_op(1, @ssa.Bin(@ssa.I64ShrU, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(shr, true), demand_lower(shr, false))
  // i64.div_u は上位ビットに依存する。
  let div = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64DivU, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(div, true), demand_lower(div, false))
  // i64.lt_s の比較結果と wrap の両方で x を使う → 上位需要あり。
  let upper = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Cmp(@ssa.I64LtS, p10_v(2), p10_v(0), p10_v(4))),
      p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(3), p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  assert_eq(demand_lower(upper, true), demand_lower(upper, false))
}

///|
test "demand i64: shared chain feeding two wraps is not duplicated" {
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(4))),
      p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(3), p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  assert_eq(demand_lower(f, true), demand_lower(f, false))
}

///|
test "demand i64: shl 32..63 under wrap keeps the trapping load" {
  let f = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Const(@ssa.I64(32L), p10_v(2))),
      p10_op(1, @ssa.Load(@ssa.I64Load, p10_ma(3, 0), p10_v(0), p10_v(1))),
      p10_op(2, @ssa.Bin(@ssa.I64Shl, p10_v(1), p10_v(2), p10_v(3))),
      p10_op(3, @ssa.Un(@ssa.I32WrapI64, p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@rt.i64_shl"))
  assert_false(on.contains("@rt.i64_shl"))
  assert_true(on.contains("load_i64"))
  assert_true(on.contains("& 0"))
}

///|
test "demand lanes: i32x4 splat/add/extract lowers to scalar Int" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 2, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@simd.i32x4_splat"))
  assert_true(off.contains("@simd.i32x4_add"))
  assert_false(on.contains("@simd"))
  assert_true(on.contains("let v_5 = p_0 + p_1"))
}

///|
test "demand lanes: i32x4 sub/mul and replace_lane on the demanded lane" {
  let replaced = p10_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(3))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(4))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Sub, p10_v(3), p10_v(4), p10_v(5))),
      p10_op(3, @ssa.Bin(@ssa.I32x4Mul, p10_v(5), p10_v(4), p10_v(6))),
      p10_op(4, @ssa.ReplaceLane(@ssa.I32x4, 1, p10_v(6), p10_v(2), p10_v(7))),
      p10_op(5, @ssa.ExtractLane(@ssa.I32x4, 1, p10_v(7), p10_v(8))),
    ],
    @ssa.Yield([p10_v(8)]),
  )
  let on = demand_lower(replaced, true)
  assert_false(on.contains("@simd"))
  assert_true(on.contains("let v_8 = p_2"))
  // 置換されていない lane は vec 側の連鎖をたどる（共有オペランドなし）。
  let kept = p10_func(
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(4))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(5))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Sub, p10_v(4), p10_v(5), p10_v(6))),
      p10_op(3, @ssa.Splat(@ssa.I32x4, p10_v(2), p10_v(7))),
      p10_op(4, @ssa.Bin(@ssa.I32x4Mul, p10_v(6), p10_v(7), p10_v(8))),
      p10_op(5, @ssa.ReplaceLane(@ssa.I32x4, 0, p10_v(8), p10_v(3), p10_v(9))),
      p10_op(6, @ssa.ExtractLane(@ssa.I32x4, 2, p10_v(9), p10_v(10))),
    ],
    @ssa.Yield([p10_v(10)]),
  )
  let on2 = demand_lower(kept, true)
  assert_false(on2.contains("@simd"))
  assert_true(on2.contains("p_0 - p_1"))
  assert_true(on2.contains("* p_2"))
}

///|
test "demand lanes: all four lanes required keeps the vector representation" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, p10_v(4), p10_v(5))),
      p10_op(4, @ssa.ExtractLane(@ssa.I32x4, 1, p10_v(4), p10_v(6))),
      p10_op(5, @ssa.ExtractLane(@ssa.I32x4, 2, p10_v(4), p10_v(7))),
      p10_op(6, @ssa.ExtractLane(@ssa.I32x4, 3, p10_v(4), p10_v(8))),
      p10_op(7, @ssa.Bin(@ssa.I32Add, p10_v(5), p10_v(6), p10_v(9))),
      p10_op(8, @ssa.Bin(@ssa.I32Add, p10_v(7), p10_v(8), p10_v(10))),
      p10_op(9, @ssa.Bin(@ssa.I32Add, p10_v(9), p10_v(10), p10_v(11))),
    ],
    @ssa.Yield([p10_v(11)]),
  )
  assert_eq(demand_lower(f, true), demand_lower(f, false))
}

///|
test "demand lanes: two extracts of one shared chain are not duplicated" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, p10_v(4), p10_v(5))),
      p10_op(4, @ssa.ExtractLane(@ssa.I32x4, 2, p10_v(4), p10_v(6))),
      p10_op(5, @ssa.Bin(@ssa.I32Add, p10_v(5), p10_v(6), p10_v(7))),
    ],
    @ssa.Yield([p10_v(7)]),
  )
  assert_eq(demand_lower(f, true), demand_lower(f, false))
}

///|
test "demand lanes: independent chains each with one demanded lane both narrow" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(4))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(5))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(4), p10_v(5), p10_v(6))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, p10_v(6), p10_v(7))),
      p10_op(4, @ssa.Splat(@ssa.I32x4, p10_v(2), p10_v(8))),
      p10_op(5, @ssa.Splat(@ssa.I32x4, p10_v(3), p10_v(9))),
      p10_op(6, @ssa.Bin(@ssa.I32x4Mul, p10_v(8), p10_v(9), p10_v(10))),
      p10_op(7, @ssa.ExtractLane(@ssa.I32x4, 3, p10_v(10), p10_v(11))),
      p10_op(8, @ssa.Bin(@ssa.I32Add, p10_v(7), p10_v(11), p10_v(12))),
    ],
    @ssa.Yield([p10_v(12)]),
  )
  let on = demand_lower(f, true)
  assert_false(on.contains("@simd"))
  assert_true(on.contains("p_0 + p_1"))
  assert_true(on.contains("p_2 * p_3"))
}

///|
test "demand lanes: f32x4 arithmetic chain stays Float without SIMD or fusion" {
  let f = p10_func(
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [@ssa.F32],
    [
      @ssa.F32,
      @ssa.F32,
      @ssa.F32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
    ],
    [
      p10_op(0, @ssa.F32x4Splat(p10_v(0), p10_v(3))),
      p10_op(1, @ssa.F32x4Splat(p10_v(1), p10_v(4))),
      p10_op(2, @ssa.F32x4Bin(@ssa.Mul, p10_v(3), p10_v(4), p10_v(5))),
      p10_op(3, @ssa.F32x4Splat(p10_v(2), p10_v(6))),
      p10_op(4, @ssa.F32x4Bin(@ssa.Add, p10_v(5), p10_v(6), p10_v(7))),
      p10_op(5, @ssa.F32x4ExtractLane(1, p10_v(7), p10_v(8))),
    ],
    @ssa.Yield([p10_v(8)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@simd.f32x4_mul"))
  assert_true(off.contains("@simd.f32x4_add"))
  assert_false(on.contains("@simd"))
  assert_true(on.contains("let v_8 = ((p_0 * p_1) + p_2)"))
  assert_true(on.contains("-> Float"))
}

///|
test "demand lanes: shared f32x4 operand falls back to the vector chain" {
  let f = p10_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.F32x4Splat(p10_v(0), p10_v(2))),
      p10_op(1, @ssa.F32x4Splat(p10_v(1), p10_v(3))),
      p10_op(2, @ssa.F32x4Bin(@ssa.Mul, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.F32x4Bin(@ssa.Add, p10_v(4), p10_v(2), p10_v(5))),
      p10_op(4, @ssa.F32x4ExtractLane(1, p10_v(5), p10_v(6))),
    ],
    @ssa.Yield([p10_v(6)]),
  )
  assert_eq(demand_lower(f, true), demand_lower(f, false))
}

///|
test "demand lanes: f32x4.const lanes keep exact bits (negative zero)" {
  let f = p10_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.Const(@ssa.V128(2147483648L, 0L), p10_v(1))),
      p10_op(1, @ssa.F32x4Splat(p10_v(0), p10_v(2))),
      p10_op(2, @ssa.F32x4Bin(@ssa.Add, p10_v(2), p10_v(1), p10_v(3))),
      p10_op(3, @ssa.F32x4ExtractLane(0, p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@simd.f32x4_add"))
  assert_false(on.contains("@simd"))
  assert_true(on.contains("Float::reinterpret_from_int(-2147483648)"))
  assert_true(on.contains("p_0 + Float::reinterpret_from_int(-2147483648)"))
}

///|
test "demand lanes: f32x4.const NaN payload bits survive the bitcast boundary" {
  // lane 0 = 0x7FC00001 (quiet NaN with payload 1), 他の lane は 0。
  let f = p10_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.Const(@ssa.V128(2143289345L, 0L), p10_v(1))),
      p10_op(1, @ssa.F32x4Splat(p10_v(0), p10_v(2))),
      p10_op(2, @ssa.F32x4ExtractLane(0, p10_v(1), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@simd.f32x4_extract_lane"))
  assert_false(on.contains("@simd"))
  assert_true(on.contains("Float::reinterpret_from_int(2143289345)"))
}

///|
test "demand lanes: unsupported f32x4 op and mixed lane widths are rejected" {
  // f32x4.sqrt は対象外。
  let sqrt = p10_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.F32x4Splat(p10_v(0), p10_v(1))),
      p10_op(1, @ssa.F32x4Un(@ssa.Sqrt, p10_v(1), p10_v(2))),
      p10_op(2, @ssa.F32x4ExtractLane(0, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(sqrt, true), demand_lower(sqrt, false))
  // i32x4.add の結果を f32x4.extract_lane で読む（幅混在）→ 狭めない。
  let mixed = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.F32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.F32x4ExtractLane(0, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  assert_eq(demand_lower(mixed, true), demand_lower(mixed, false))
}

///|
test "demand lanes: v128.load leaf keeps its width and trap check" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      p10_op(0, @ssa.Load(@ssa.V128Load, p10_ma(4, 0), p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(3), p10_v(2), p10_v(4))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 1, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let off = demand_lower(f, false)
  let on = demand_lower(f, true)
  assert_true(off.contains("@simd.i32x4_add"))
  assert_true(on.contains("@simd.v128_load"))
  assert_true(on.contains("check_v128"))
  assert_false(on.contains("@simd.i32x4_add"))
  assert_true(on.contains("@simd.i32x4_extract_lane("))
  assert_true(on.contains("p_1 + "))
}

///|
test "demand lanes: non-scalarized replace_lane keeps its vec definition" {
  // i32x4.replace_lane の結果を全幅で返す（mask 15）。vec の splat を
  // スカラー化して定義を消すと、通常の replace_lane が未定義値を参照する。
  let i32f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.ReplaceLane(@ssa.I32x4, 0, p10_v(2), p10_v(1), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(i32f, true), demand_lower(i32f, false))
  let f32f = p10_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.V128],
    [@ssa.F32, @ssa.F32, @ssa.V128, @ssa.V128],
    [
      p10_op(0, @ssa.F32x4Splat(p10_v(0), p10_v(2))),
      p10_op(1, @ssa.F32x4ReplaceLane(0, p10_v(2), p10_v(1), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  assert_eq(demand_lower(f32f, true), demand_lower(f32f, false))
}

///|
test "demand lanes: different lane kinds stay v128 and are extracted at the boundary" {
  // i32x4.splat(p0) を f32x4.add の入力にする（ビット再解釈が必要）。
  // 誤って i32 splat を Float 式として使わないこと。
  let to_f32 = p10_func(
    [@ssa.I32, @ssa.F32],
    [@ssa.F32],
    [@ssa.I32, @ssa.F32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      p10_op(0, @ssa.Splat(@ssa.I32x4, p10_v(0), p10_v(2))),
      p10_op(1, @ssa.F32x4Splat(p10_v(1), p10_v(3))),
      p10_op(2, @ssa.F32x4Bin(@ssa.Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.F32x4ExtractLane(0, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on_f = demand_lower(to_f32, true)
  assert_true(on_f.contains("@simd.i32x4_splat(p_0.reinterpret_as_uint())"))
  assert_true(on_f.contains("@simd.f32x4_extract_lane(v_2, 0)"))
  assert_false(on_f.contains("p_0 + p_1"))
  // 逆方向: f32x4.splat(p0) を i32x4.add の入力にする。
  let to_i32 = p10_func(
    [@ssa.F32, @ssa.I32],
    [@ssa.I32],
    [@ssa.F32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      p10_op(0, @ssa.F32x4Splat(p10_v(0), p10_v(2))),
      p10_op(1, @ssa.Splat(@ssa.I32x4, p10_v(1), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I32x4Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on_i = demand_lower(to_i32, true)
  assert_true(on_i.contains("@simd.f32x4_splat(p_0)"))
  assert_true(on_i.contains("@simd.i32x4_extract_lane(v_2, 0)"))
  assert_false(on_i.contains("p_0 + p_1"))
}

///|
test "demand i64: shift amount stays defined when shl itself is not narrowed" {
  // 定数 shift 量 v1 は別の wrap で下位需要になるが、shl の結果 v2 は
  // shr_u で上位まで使うため shl は狭められない。v1 を狭めて定義を消すと
  // 通常の @rt.i64_shl が未定義値を参照する。
  let const_amount = p10_func(
    [@ssa.I64],
    [@ssa.I32],
    [
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Const(@ssa.I64(3L), p10_v(1))),
      p10_op(1, @ssa.Bin(@ssa.I64Shl, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(1), p10_v(3))),
      p10_op(3, @ssa.Const(@ssa.I64(1L), p10_v(4))),
      p10_op(4, @ssa.Bin(@ssa.I64ShrU, p10_v(2), p10_v(4), p10_v(5))),
      p10_op(5, @ssa.Un(@ssa.I32WrapI64, p10_v(5), p10_v(6))),
      p10_op(6, @ssa.Bin(@ssa.I32Add, p10_v(3), p10_v(6), p10_v(7))),
    ],
    @ssa.Yield([p10_v(7)]),
  )
  let on_c = demand_lower(const_amount, true)
  assert_true(on_c.contains("let v_1 = 3L"))
  assert_true(on_c.contains("@rt.i64_shl"))
  // 非定数 shift 量: b = i64.add(p1, 1) を別の wrap が下位需要で使う。
  let dyn_amount = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Const(@ssa.I64(1L), p10_v(2))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(1), p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64Shl, p10_v(0), p10_v(3), p10_v(4))),
      p10_op(3, @ssa.Un(@ssa.I32WrapI64, p10_v(3), p10_v(5))),
      p10_op(4, @ssa.Bin(@ssa.I64ShrU, p10_v(4), p10_v(2), p10_v(6))),
      p10_op(5, @ssa.Bin(@ssa.I64Xor, p10_v(4), p10_v(6), p10_v(7))),
      p10_op(6, @ssa.Un(@ssa.I32WrapI64, p10_v(7), p10_v(8))),
      p10_op(7, @ssa.Bin(@ssa.I32Add, p10_v(5), p10_v(8), p10_v(9))),
    ],
    @ssa.Yield([p10_v(9)]),
  )
  let on_d = demand_lower(dyn_amount, true)
  assert_true(on_d.contains("let v_3 = p_1 + "))
  assert_true(on_d.contains("@rt.i64_shl"))
}
