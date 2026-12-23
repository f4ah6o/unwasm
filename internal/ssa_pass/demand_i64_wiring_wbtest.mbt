///|
/// Phase 19 (B): demand-i64 の simplify 統計配線テスト（PassConfig 有効化時）。
/// IR は不変で、適用件数・拒否理由が lower 時計画と一致することを固定する。

///|
test "demand-i64 wiring: simplify reports the plan without changing IR" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let plan = plan_demand_i64(f, true)
  let r = simplify(f, t_only("demand-i64"))
  assert_eq(t_applied(r, "demand-i64"), plan.applied)
  // 実際の不適用理由は 0（統計キーを rejected へ載せるかは配線側の任意）。
  assert_eq(t_rejected(r, "demand-i64:upper-demanded"), 0)
  assert_eq(t_rejected(r, "demand-i64:unsupported"), 0)
  assert_eq(t_rejected(r, "demand-i64:not-narrowed"), 0)
  assert_eq(t_rejected(r, "demand-i64:leaf"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_error_codes(r.func), "")
  // 16 番目（末尾）のキーとして 0 件でも並ぶ。
  assert_eq(r.applied.length(), 16)
  assert_eq(r.applied[15].0, "demand-i64")
  // OFF は空計画で IR も統計も従来どおり。
  let off = simplify(f, PassConfig::default())
  // OFF では実験キー自体を統計に追加しない（従来 15 キーのまま）。
  assert_eq(t_applied(off, "demand-i64"), -1)
  assert_eq(off.applied.length(), 15)
  assert_eq(t_dump(off.func), t_dump(f))
  // 上位ビット観測があると applied=0、拒否理由が統計に載る。
  let upper = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Cmp(@ssa.I64LtS, t_v(2), t_v(0), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(upper), "")
  let ru = simplify(upper, t_only("demand-i64"))
  assert_eq(t_applied(ru, "demand-i64"), 0)
  assert_eq(t_rejected(ru, "demand-i64:upper-demanded"), 1)
  assert_eq(t_dump(ru.func), t_dump(upper))
}
