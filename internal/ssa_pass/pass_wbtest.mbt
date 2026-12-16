///|
/// パス基盤（PassConfig・決定性・Verifier 表面化・trap 保存・統計）の wbtest。

///|
fn t_simple_add() -> @ssa.Func {
  t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
}

///|
/// 全規則に 1 つずつ候補を持つ合成関数（決定性・横断統計用）。
/// 各値は一意に定義され、pos は 0.. で狭義増加する。
fn t_combined() -> @ssa.Func {
  t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param
      @ssa.I32, // v1 param
      @ssa.I64, // v2 const 0xffffffff
      @ssa.I32, // v3 wrap(v2)
      @ssa.I64, // v4 extend_u(v3)  [r04(c) のシフト量]
      @ssa.I64, // v5 extend_u(v0)
      @ssa.I64, // v6 popcnt(v5)
      @ssa.I32, // v7 wrap(v6)      [r01]
      @ssa.I32, // v8 cmp lt_s(v0, v1)
      @ssa.I32, // v9 eqz(v8)       [r03(a)]
      @ssa.I64, // v10 extend_s(v0)
      @ssa.I32, // v11 wrap(v10)    [r02]
      @ssa.I64, // v12 const 64L
      @ssa.I64, // v13 shl(v5, v12) [r04(a)]
      @ssa.I64, // v14 const 63L
      @ssa.I64, // v15 and(v5, v14)
      @ssa.I64, // v16 shr_s(v5, v15) [r04(b)]
      @ssa.I64, // v17 shr_u(v5, v4)  [r04(c)]
      @ssa.I32, // v18 const -1
      @ssa.I32, // v19 xor(v0, v18)
      @ssa.I32, // v20 const -1
      @ssa.I32, // v21 xor(v19, v20) [r03(d)]
      @ssa.I64, // v22 and(v5, v14)
      @ssa.I32, // v23 wrap(v22)
      @ssa.I64, // v24 extend_u(v23) [r05]
    ],
    [
      t_op(0, @ssa.Const(@ssa.I64(0xFFFFFFFFL), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I64ExtendI32U, t_v(3), t_v(4))),
      t_op(3, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(5))),
      t_op(4, @ssa.Un(@ssa.I64Popcnt, t_v(5), t_v(6))),
      t_op(5, @ssa.Un(@ssa.I32WrapI64, t_v(6), t_v(7))),
      t_op(6, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(8))),
      t_op(7, @ssa.Un(@ssa.I32Eqz, t_v(8), t_v(9))),
      t_op(8, @ssa.Un(@ssa.I64ExtendI32S, t_v(0), t_v(10))),
      t_op(9, @ssa.Un(@ssa.I32WrapI64, t_v(10), t_v(11))),
      t_op(10, @ssa.Const(@ssa.I64(64L), t_v(12))),
      t_op(11, @ssa.Bin(@ssa.I64Shl, t_v(5), t_v(12), t_v(13))),
      t_op(12, @ssa.Const(@ssa.I64(63L), t_v(14))),
      t_op(13, @ssa.Bin(@ssa.I64And, t_v(5), t_v(14), t_v(15))),
      t_op(14, @ssa.Bin(@ssa.I64ShrS, t_v(5), t_v(15), t_v(16))),
      t_op(15, @ssa.Bin(@ssa.I64ShrU, t_v(5), t_v(4), t_v(17))),
      t_op(16, @ssa.Const(@ssa.I32(-1), t_v(18))),
      t_op(17, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(18), t_v(19))),
      t_op(18, @ssa.Const(@ssa.I32(-1), t_v(20))),
      t_op(19, @ssa.Bin(@ssa.I32Xor, t_v(19), t_v(20), t_v(21))),
      t_op(20, @ssa.Bin(@ssa.I64And, t_v(5), t_v(14), t_v(22))),
      t_op(21, @ssa.Un(@ssa.I32WrapI64, t_v(22), t_v(23))),
      t_op(22, @ssa.Un(@ssa.I64ExtendI32U, t_v(23), t_v(24))),
    ],
    @ssa.Yield([t_v(7)]),
  )
}

///|
test "ssa_pass: default config is the identity and reports zero counts" {
  let f = t_simple_add()
  let result = simplify(f, PassConfig::default())
  assert_eq(t_dump(result.func), t_dump(f))
  assert_eq(t_applied_total(result), 0)
  assert_eq(t_rejected_total(result), 0)
  // Phase 11: 15 キー化（expr を末尾に追加。既存規則の順序は不変）。
  assert_eq(
    t_applied_keys(result),
    "r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
  )
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: all-enabled on a function without rule patterns changes nothing" {
  let f = t_simple_add()
  let result = simplify(f, PassConfig::all())
  // IR は恒等（add は非定数入力なので constprop/range は事実を作れない）。
  // Phase 11: expr は lower 時の計画のみで IR を変えないが、単一使用の
  // `add` をインライン化対象として 1 件数える（生成コードは let を省く）。
  assert_eq(t_dump(result.func), t_dump(f))
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 1)
  // 非適用理由だけが記録される: constprop の非定数オペランド 1 件と
  // range の不明入力 1 件（どちらも安全側で書き換えない）。
  assert_eq(t_rejected(result, "constprop:operand-not-constant"), 1)
  assert_eq(t_rejected(result, "range:unbounded"), 1)
  assert_eq(t_rejected_total(result), 2)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: simplification is deterministic across calls" {
  let a = simplify(t_combined(), PassConfig::all())
  let b = simplify(t_combined(), PassConfig::all())
  assert_eq(t_dump(a.func), t_dump(b.func))
  assert_eq(t_applied_keys(a), t_applied_keys(b))
  for i, pair in a.applied {
    assert_eq(pair.0, b.applied[i].0)
    assert_eq(pair.1, b.applied[i].1)
  }
  assert_eq(a.rejected.length(), b.rejected.length())
  for i, pair in a.rejected {
    assert_eq(pair.0, b.rejected[i].0)
    assert_eq(pair.1, b.rejected[i].1)
  }
  assert_eq(t_error_codes(a.func), "")
}

///|
test "ssa_pass: rule selection is isolated (r01 does not apply r02 patterns)" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r01 = simplify(f, t_only("r01"))
  assert_eq(t_applied(r01, "r01"), 0)
  assert_eq(t_applied(r01, "r02"), 0)
  assert_eq(t_dump(r01.func), t_dump(f))
  let r02 = simplify(f, t_only("r02"))
  assert_eq(t_applied(r02, "r02"), 1)
  assert_eq(t_applied(r02, "r01"), 0)
}

///|
test "ssa_pass: trap op is kept when the rewrite makes its result unused" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i32.div_s"))
  assert_false(text.contains("i32.wrap_i64"))
  assert_false(text.contains("i64.extend_i32_u"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: a pure producer with another use is not deleted" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I64Popcnt, t_v(1), t_v(3))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  // v1 は wrap 以外に popcnt でも使われるため extend は残る。
  let result = simplify(f, t_only("r02"))
  assert_eq(t_applied(result, "r02"), 1)
  let text = t_dump(result.func)
  assert_true(text.contains("i64.extend_i32_u"))
  assert_true(text.contains("i64.popcnt"))
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: verifier failures are surfaced as SimplifyError" {
  // 未定義値 v0 を yield する不正 IR。R01 有効時はパス後に verify され raise する。
  let invalid = t_func([], [@ssa.I32], [@ssa.I32], [], @ssa.Yield([t_v(0)]))
  let mut caught = false
  try {
    let _ = simplify(invalid, t_only("r01"))
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught = true
      assert_true(msg.contains("verifier failed after r01"))
      assert_true(msg.contains("E_SSA_"))
    }
  }
  assert_true(caught)
}

///|
test "ssa_pass: rejected keys are sorted and counted per site" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Const(@ssa.I64(1L), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(2), t_v(3))),
      t_op(2, @ssa.Const(@ssa.I64(32L), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I64And, t_v(1), t_v(4), t_v(5))),
      t_op(4, @ssa.Bin(@ssa.I64ShrS, t_v(0), t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let result = simplify(f, t_only("r04"))
  assert_eq(t_applied(result, "r04"), 0)
  assert_eq(t_rejected(result, "r04:nonzero-constant-shift"), 1)
  assert_eq(t_rejected(result, "r04:mask-does-not-preserve-low-bits"), 1)
  assert_eq(result.rejected.length(), 2)
  assert_true(result.rejected[0].0.compare(result.rejected[1].0) < 0)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: values and pos are not renumbered by a rewrite" {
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
  let before_types = t_value_types(f)
  let result = simplify(f, t_only("r01"))
  let after_types = t_value_types(result.func)
  assert_eq(after_types.length(), before_types.length())
  for i, ty in before_types {
    assert_eq(after_types[i], ty)
  }
  // 残った演算は元の wrap op を差し替えたものだけ。pos は 2 のまま。
  assert_eq(t_positions(result.func).length(), 1)
  assert_eq(t_positions(result.func)[0], 2)
  // 差し替え後の op は元の出力 ValueId v3 を定義する。
  assert_true(t_dump(result.func).contains("v3 = i32.popcnt v0 : i32"))
}

///|
test "ssa_pass: combined fixture applies each rule with the expected counts" {
  let result = simplify(t_combined(), PassConfig::all())
  assert_eq(t_applied(result, "r01"), 1)
  assert_eq(t_applied(result, "r02"), 1)
  assert_eq(t_applied(result, "r03"), 2)
  assert_eq(t_applied(result, "r04"), 3)
  assert_eq(t_applied(result, "r05"), 1)
  // Phase 9: 独立 DCE が未使用の純粋演算 5 個を削除し、範囲解析が
  // i32.popcnt の範囲 [0, 32] を得る。constprop/cse は適用なし。
  assert_eq(t_applied(result, "constprop"), 0)
  assert_eq(t_applied(result, "cse"), 0)
  assert_eq(t_applied(result, "dce"), 5)
  assert_eq(t_applied(result, "range"), 1)
  // Phase 11: 残った単一使用の純粋値 1 個が expr の計画対象になる。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 15)
  assert_eq(t_rejected(result, "constprop:operand-not-constant"), 5)
  assert_eq(result.rejected.length(), 1)
  assert_eq(t_error_codes(result.func), "")
}

///|
test "ssa_pass: counts are per-call and the second call sees no new sites" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let first = simplify(f, t_only("r02"))
  assert_eq(t_applied(first, "r02"), 1)
  let second = simplify(first.func, t_only("r02"))
  assert_eq(t_applied(second, "r02"), 0)
  assert_eq(t_dump(second.func), t_dump(first.func))
  assert_eq(t_error_codes(second.func), "")
}
