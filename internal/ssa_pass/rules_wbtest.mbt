///|
/// R01-R05 の適用・不適用・型保存・trap 保存・適用回数の whitebox テスト。
/// 各ケースは 1 規則だけを有効化して、他規則の適用と交絡させない。

///|
test "r01 applies: wrap(popcnt(zext32(x))) -> i32.popcnt(x)" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 1)
  assert_eq(t_applied_total(result), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("v3 = i32.popcnt v0 : i32"))
  assert_false(text.contains("i64.popcnt"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_false(text.contains("i64.extend_i32_u"))
  assert_eq(t_error_codes(result.func), "")
  // Phase 11: 15 キー化（expr を末尾に追加。規則の実行結果は不変）。
  assert_eq(
    t_applied_keys(result),
    "r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
  )
  assert_eq(result.rejected.length(), 0)
}

///|
test "r01 rejects: popcnt of a non-zero-extended i64 value" {
  let f = t_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64Popcnt, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 0)
  assert_eq(t_rejected(result, "r01:popcnt-operand-not-zero-extended-i32"), 1)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r02 applies: wrap(extend_u(x)) and wrap(extend_s(x)) both reduce to x" {
  for kind in [@ssa.I64ExtendI32U, @ssa.I64ExtendI32S] {
    let f = t_func(
      [@ssa.I32],
      [@ssa.I32],
      [@ssa.I32, @ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Un(kind, t_v(0), t_v(1))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(2)]),
    )
    assert_eq(t_error_codes(f), "")
    let result = simplify(f, t_only("r02"))
    assert_eq(t_applied(result, "r02"), 1)
    let text = t_dump(result.func)
    assert_true(text.contains("yield v0"))
    assert_false(text.contains("i64.extend_i32_"))
    assert_false(text.contains("i32.wrap_i64"))
    assert_eq(t_error_codes(result.func), "")
  }
}

///|
test "r02 rejects: wrap of an in-width i64 sign extension" {
  for kind in [@ssa.I64Extend8S, @ssa.I64Extend16S, @ssa.I64Extend32S] {
    let f = t_func(
      [@ssa.I64],
      [@ssa.I32],
      [@ssa.I64, @ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Un(kind, t_v(0), t_v(1))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(2)]),
    )
    let result = simplify(f, t_only("r02"))
    assert_eq(t_applied(result, "r02"), 0)
    assert_eq(t_rejected(result, "r02:in-width-extend"), 1)
    assert_eq(t_error_codes(result.func), "")
  }
}

///|
test "r03 applies: eqz(cmp) becomes the dual comparison" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i32.ge_s v0, v1"))
  assert_false(text.contains("i32.eqz"))
  assert_false(text.contains("i32.lt_s"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 applies: eqz(i32.xor(x, c)) becomes i32.eq(x, c) reusing the constant" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i32.eq v0, v1"))
  assert_false(text.contains("i32.xor"))
  assert_true(text.contains("const -1 : i32"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 applies: double complement xor(x, -1) xor -1 reduces to x (i32/i64)" {
  let f32 = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Const(@ssa.I32(-1), t_v(3))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let r32 = simplify(f32, t_only("r03"))
  assert_eq(t_applied(r32, "r03"), 1)
  assert_true(t_dump(r32.func).contains("yield v0"))
  assert_false(t_dump(r32.func).contains("i32.xor"))
  assert_eq(t_error_codes(r32.func), "")
  let f64 = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(-1L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Xor, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Const(@ssa.I64(-1L), t_v(3))),
      t_op(3, @ssa.Bin(@ssa.I64Xor, t_v(2), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let r64 = simplify(f64, t_only("r03"))
  assert_eq(t_applied(r64, "r03"), 1)
  assert_true(t_dump(r64.func).contains("yield v0"))
  assert_eq(t_error_codes(r64.func), "")
}

///|
test "r03 rejects: nested eqz without a comparable operand and non-const xor" {
  let nested = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I32Eqz, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r = simplify(nested, t_only("r03"))
  assert_eq(t_applied(r, "r03"), 0)
  assert_eq(t_rejected(r, "r03:nested-eqz-without-const"), 1)
  assert_eq(t_error_codes(r.func), "")
  let nonconst = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let r2 = simplify(nonconst, t_only("r03"))
  assert_eq(t_applied(r2, "r03"), 0)
  assert_eq(t_rejected(r2, "r03:xor-without-const-operand"), 1)
  assert_eq(t_error_codes(r2.func), "")
}

///|
/// R04 の 6 種（shl / shr_s / shr_u × i32/i64）で定数 0 シフトが恒等になる。
test "r04 applies: constant shift by a multiple of the width is identity" {
  let cases : Array[(@ssa.BinOp, @ssa.SType, @ssa.ConstLit)] = [
    (@ssa.I32Shl, @ssa.I32, @ssa.I32(32)),
    (@ssa.I32ShrS, @ssa.I32, @ssa.I32(64)),
    (@ssa.I32ShrU, @ssa.I32, @ssa.I32(0)),
    (@ssa.I64Shl, @ssa.I64, @ssa.I64(64L)),
    (@ssa.I64ShrS, @ssa.I64, @ssa.I64(128L)),
    (@ssa.I64ShrU, @ssa.I64, @ssa.I64(0L)),
  ]
  for case in cases {
    let (binop, ty, lit) = case
    let f = t_func(
      [ty],
      [ty],
      [ty, ty, ty],
      [
        t_op(0, @ssa.Const(lit, t_v(1))),
        t_op(1, @ssa.Bin(binop, t_v(0), t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(2)]),
    )
    let result = simplify(f, t_only("r04"))
    assert_eq(t_applied(result, "r04"), 1)
    assert_true(t_dump(result.func).contains("yield v0"))
    assert_eq(t_error_codes(result.func), "")
  }
}

///|
test "r04 rejects: nonzero constant shift" {
  let f = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(1L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 0)
  assert_eq(t_rejected(result, "r04:nonzero-constant-shift"), 1)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r04 applies: mask that preserves low bits is redundant" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(63L), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I64And, t_v(1), t_v(2), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I64ShrU, t_v(0), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i64.shr_u v0, v1"))
  assert_false(text.contains("i64.and"))
  assert_eq(t_error_codes(result.func), "")
  // 再採番禁止: 残ったシフト op の pos は元の 2 のまま。
  assert_eq(t_positions(result.func).length(), 1)
  assert_eq(t_positions(result.func)[0], 2)
}

///|
test "r04 rejects: mask that does not preserve low bits" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(32L), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I64And, t_v(1), t_v(2), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 0)
  assert_eq(t_rejected(result, "r04:mask-does-not-preserve-low-bits"), 1)
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R04(c): シフト量の extend∘wrap を落とし、元の i64 値をシフト量にする。
/// shl / shr_s / shr_u × extend_u/extend_s の全 6 組合せ。
test "r04 applies: shift amount extend(wrap(y)) is normalized to y" {
  let shifts = [@ssa.I64Shl, @ssa.I64ShrS, @ssa.I64ShrU]
  let extends = [@ssa.I64ExtendI32U, @ssa.I64ExtendI32S]
  for shift in shifts {
    for ext in extends {
      let f = t_func(
        [@ssa.I64, @ssa.I64],
        [@ssa.I64],
        [@ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64, @ssa.I64],
        [
          t_op(0, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
          t_op(1, @ssa.Un(ext, t_v(2), t_v(3))),
          t_op(2, @ssa.Bin(shift, t_v(0), t_v(3), t_v(4))),
        ],
        @ssa.Yield([t_v(4)]),
      )
      let result = simplify(f, t_only("r04"))
      assert_eq(t_applied(result, "r04"), 1)
      let text = t_dump(result.func)
      assert_false(text.contains("i32.wrap_i64"))
      assert_false(text.contains("i64.extend_i32_"))
      assert_eq(t_error_codes(result.func), "")
      assert_true(t_dump(result.func).contains("yield v4"))
    }
  }
}

///|
test "r04 rejects: shift amount extend without a wrap" {
  let f = t_func(
    [@ssa.I64, @ssa.I32],
    [@ssa.I64],
    [@ssa.I64, @ssa.I32, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 0)
  assert_eq(t_rejected(result, "r04:extend-operand-not-wrap"), 1)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r05 applies: extend_u(wrap(orig)) reduces to orig when upper32 is provably zero" {
  // orig = i64.and(param, 0xffffffff)
  let f = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(0xFFFFFFFFL), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64And, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I64ExtendI32U, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let result = simplify(f, t_only("r05"))
  assert_eq(t_applied(result, "r05"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("yield v2"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_false(text.contains("i64.extend_i32_u"))
  assert_true(text.contains("i64.and"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r05 applies: nested zero extension and i64.const in [0, 0xffffffff]" {
  let nested = t_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I64ExtendI32U, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let r1 = simplify(nested, t_only("r05"))
  assert_eq(t_applied(r1, "r05"), 1)
  assert_true(t_dump(r1.func).contains("yield v1"))
  assert_eq(t_error_codes(r1.func), "")
  let constant = t_func(
    [],
    [@ssa.I64],
    [@ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(0xFFFFFFFFL), t_v(0))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r2 = simplify(constant, t_only("r05"))
  assert_eq(t_applied(r2, "r05"), 1)
  assert_true(t_dump(r2.func).contains("yield v0"))
  assert_eq(t_error_codes(r2.func), "")
}

///|
test "r05 rejects: arbitrary i64 and constants with nonzero upper 32 bits" {
  let param = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r0 = simplify(param, t_only("r05"))
  assert_eq(t_applied(r0, "r05"), 0)
  assert_eq(t_rejected(r0, "r05:upper32-not-proven"), 1)
  assert_eq(t_error_codes(r0.func), "")
  for c in [@ssa.ConstLit::I64(-1L), @ssa.ConstLit::I64(0x100000000L)] {
    let f = t_func(
      [],
      [@ssa.I64],
      [@ssa.I64, @ssa.I32, @ssa.I64],
      [
        t_op(0, @ssa.Const(c, t_v(0))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1))),
        t_op(2, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(2)]),
    )
    let result = simplify(f, t_only("r05"))
    assert_eq(t_applied(result, "r05"), 0)
    assert_eq(t_rejected(result, "r05:upper32-not-proven"), 1)
    assert_eq(t_error_codes(result.func), "")
  }
}

///|
test "r02 keeps LocalSet/LocalGet state identity after substitution" {
  let f = t_func_mut(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [1],
    [(1, t_v(1))],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(1))),
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.LocalSet(1, t_v(3))),
      t_op(3, @ssa.LocalGet(1, t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("local.set l1 v0"))
  assert_true(text.contains("local.get l1 -> v0"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r02 rewrites inside a nested region and keeps block structure" {
  let child = t_region(
    Some(t_l(0)),
    [@ssa.I32],
    [t_v(1)],
    [@ssa.I32],
    1,
    1,
    [
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Block([t_v(0)], child, [t_v(4)]))],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("block entry=[v0] out=[v4]"))
  assert_true(text.contains("yield v1"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 applies twice to eqz(eqz(cmp)) and folds back to the original comparison" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32Eqz, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 2)
  let text = t_dump(result.func)
  assert_true(text.contains("i32.lt_s v0, v1"))
  assert_false(text.contains("i32.eqz"))
  assert_false(text.contains("i32.ge_s"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 applies dual comparison for i64 comparisons" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Cmp(@ssa.I64LeU, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 1)
  assert_true(t_dump(result.func).contains("i64.gt_u v0, v1"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 leaves a single xor with -1 unchanged (no bitwise-not op in SSI)" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 0)
  assert_eq(t_rejected_total(result), 0)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r01 does not rewrite a bare i64.popcnt (no wrap)" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 0)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r02 does not rewrite the reverse order extend_u(wrap(x))" {
  let f = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 0)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r05 applies to shr_u, or, select and shl forms with provably zero upper32" {
  // orig = i64.shr_u(x, 32)
  let shr = t_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(32L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64ShrU, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I64ExtendI32U, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let r1 = simplify(shr, t_only("r05"))
  assert_eq(t_applied(r1, "r05"), 1)
  assert_true(t_dump(r1.func).contains("yield v2"))
  assert_eq(t_error_codes(r1.func), "")
  // orig = i64.or(zext32(x), 5)
  let or_case = t_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Const(@ssa.I64(5L), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I64Or, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
      t_op(4, @ssa.Un(@ssa.I64ExtendI32U, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let r2 = simplify(or_case, t_only("r05"))
  assert_eq(t_applied(r2, "r05"), 1)
  assert_true(t_dump(r2.func).contains("yield v3"))
  assert_eq(t_error_codes(r2.func), "")
  // orig = select(cond, zext32(x), 7)
  let select_case = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(1, @ssa.Const(@ssa.I64(7L), t_v(3))),
      t_op(2, @ssa.Select(t_v(0), t_v(2), t_v(3), t_v(4))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(4), t_v(5))),
      t_op(4, @ssa.Un(@ssa.I64ExtendI32U, t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  let r3 = simplify(select_case, t_only("r05"))
  assert_eq(t_applied(r3, "r05"), 1)
  assert_true(t_dump(r3.func).contains("yield v4"))
  assert_eq(t_error_codes(r3.func), "")
  // orig = i64.shl(zext32(x), 64) -- shift by 0, so upper32 is zero
  let shl_case = t_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Const(@ssa.I64(64L), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I64Shl, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
      t_op(4, @ssa.Un(@ssa.I64ExtendI32U, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let r4 = simplify(shl_case, t_only("r05"))
  assert_eq(t_applied(r4, "r05"), 1)
  assert_true(t_dump(r4.func).contains("yield v3"))
  assert_eq(t_error_codes(r4.func), "")
}

///|
test "r04 applies: i32 mask on the left operand preserves low 5 bits" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(31), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(2), t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Shl, t_v(0), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i32.shl v0, v1"))
  assert_false(text.contains("i32.and"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 applies: constant on the left of xor is reused as the comparison operand" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(7), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32Xor, t_v(1), t_v(0), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r03"))
  assert_eq(t_applied(result, "r03"), 1)
  assert_true(t_dump(result.func).contains("i32.eq v0, v1"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r04 keeps a synthetic local-init Const that becomes unused after simplification" {
  let f = t_func_mut(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64],
    [1],
    [(1, t_v(1))],
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(-1, @ssa.Const(@ssa.I64(0L), t_v(1))),
      t_op(0, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(0)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("init l1 -> v1 : i64"))
  assert_false(text.contains("i64.shl"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r01 keeps the i64.popcnt when it has another use" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Drop(t_v(2))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i64.popcnt"))
  assert_true(text.contains("i32.popcnt"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r01 applies per wrap site when a popcnt value is wrapped twice" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(4))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 2)
  let text = t_dump(result.func)
  assert_false(text.contains("i64.popcnt"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r02 rewrites a value used by BrIf and block yield" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      t_op(3, @ssa.BrIf(t_v(0), @ssa.Label(t_l(0)), [t_v(2)])),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Block([], child, [t_v(3)]))],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("br_if cond=v0 target=L0 args=[v0]"))
  assert_true(text.contains("yield v0"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "r03 leaves float comparison complement alone (NaN is not a total order)" {
  let f = t_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.I32],
    [@ssa.F32, @ssa.F32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Cmp(@ssa.F32Lt, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, t_only("r03"))
  // f32.lt の補元は f32.ge ではない（NaN では両方 false）。書き換えない。
  assert_eq(t_applied(result, "r03"), 0)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
}
