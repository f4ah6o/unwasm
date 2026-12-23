///|
/// Phase 19 Agent A: 需要ビット・需要レーン計画 `plan_demand` の whitebox
/// テスト。適用件数・拒否理由・OFF 恒等・複数 use・全レーン需要を固定する。

///|
fn demand_rej(plan : DemandPlan, key : String) -> Int32 {
  let mut n = 0
  for entry in plan.rejected {
    if entry.0 == key {
      n = n + entry.1
    }
  }
  n
}

///|
test "demand plan: i64 chain under wrap counts narrowed ops and the wrap" {
  let f = t_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I64(5L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = plan_demand(f, true)
  assert_eq(plan.applied, 3)
  assert_eq(plan.rejected.length(), 0)
  assert_true(plan.narrows_i64(t_v(1)))
  assert_true(plan.narrows_i64(t_v(2)))
  assert_true(plan.narrows_wrap(t_v(3)))
  assert_false(plan.narrows_i64(t_v(0)))
  // OFF は空計画（lower の生成コード不変）。
  let off = plan_demand(f, false)
  assert_eq(off.applied, 0)
  assert_eq(off.rejected.length(), 0)
  assert_false(off.narrows_i64(t_v(1)))
  assert_false(off.narrows_wrap(t_v(3)))
}

///|
test "demand plan: upper-bit use rejects narrowing with a reason" {
  let f = t_func(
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
  let plan = plan_demand(f, true)
  assert_eq(plan.applied, 0)
  assert_eq(demand_rej(plan, "demand:i64-upper-demanded"), 1)
  assert_false(plan.narrows_wrap(t_v(3)))
}

///|
test "demand plan: non-constant shift and shared chain are rejected" {
  let dyn_shift = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let p1 = plan_demand(dyn_shift, true)
  assert_eq(p1.applied, 0)
  assert_eq(demand_rej(p1, "demand:i64-unsupported"), 1)
  // 同じ i64 チェーンを 2 つの wrap が使うと複製になるので狭めない。
  let shared = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let p2 = plan_demand(shared, true)
  assert_eq(p2.applied, 0)
  assert_eq(demand_rej(p2, "demand:i64-multi-use"), 2)
}

///|
test "demand plan: single i32x4 lane narrows the chain; all lanes do not" {
  let one = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(1, @ssa.Splat(@ssa.I32x4, t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(2), t_v(3), t_v(4))),
      t_op(3, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let p1 = plan_demand(one, true)
  assert_eq(p1.applied, 4)
  assert_eq(p1.rejected.length(), 0)
  assert_true(p1.scalarizes_vec(t_v(2)))
  assert_true(p1.scalarizes_vec(t_v(3)))
  assert_true(p1.scalarizes_vec(t_v(4)))
  assert_true(p1.extract_lane_of(t_v(5)) is Some(2))
  // 4 レーンすべてを extract すると従来の v128 表現を維持する。
  let all = t_func(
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
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(1, @ssa.Splat(@ssa.I32x4, t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(2), t_v(3), t_v(4))),
      t_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(4), t_v(5))),
      t_op(4, @ssa.ExtractLane(@ssa.I32x4, 1, t_v(4), t_v(6))),
      t_op(5, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(4), t_v(7))),
      t_op(6, @ssa.ExtractLane(@ssa.I32x4, 3, t_v(4), t_v(8))),
      t_op(7, @ssa.Bin(@ssa.I32Add, t_v(5), t_v(6), t_v(9))),
      t_op(8, @ssa.Bin(@ssa.I32Add, t_v(7), t_v(8), t_v(10))),
      t_op(9, @ssa.Bin(@ssa.I32Add, t_v(9), t_v(10), t_v(11))),
    ],
    @ssa.Yield([t_v(11)]),
  )
  let p2 = plan_demand(all, true)
  assert_eq(p2.applied, 0)
  assert_false(p2.scalarizes_vec(t_v(4)))
  assert_eq(demand_rej(p2, "demand:lanes-all-required"), 4)
}

///|
test "demand plan: shared lanes, unsupported op and kind mismatch are rejected" {
  let shared = t_func(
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
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(1, @ssa.Splat(@ssa.I32x4, t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(2), t_v(3), t_v(4))),
      t_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(4), t_v(5))),
      t_op(4, @ssa.ExtractLane(@ssa.I32x4, 2, t_v(4), t_v(6))),
      t_op(5, @ssa.Bin(@ssa.I32Add, t_v(5), t_v(6), t_v(7))),
    ],
    @ssa.Yield([t_v(7)]),
  )
  let p1 = plan_demand(shared, true)
  assert_eq(p1.applied, 0)
  assert_eq(demand_rej(p1, "demand:lanes-multi-use"), 2)
  // f32x4.sqrt は対象外。
  let sqrt = t_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      t_op(0, @ssa.F32x4Splat(t_v(0), t_v(1))),
      t_op(1, @ssa.F32x4Un(@ssa.Sqrt, t_v(1), t_v(2))),
      t_op(2, @ssa.F32x4ExtractLane(0, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let p2 = plan_demand(sqrt, true)
  assert_eq(p2.applied, 0)
  assert_eq(demand_rej(p2, "demand:lanes-unsupported"), 1)
  // i32x4.add を f32x4.extract_lane で読む幅混在は狭めない。
  let mixed = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.F32],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.F32],
    [
      t_op(0, @ssa.Splat(@ssa.I32x4, t_v(0), t_v(2))),
      t_op(1, @ssa.Splat(@ssa.I32x4, t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32x4Add, t_v(2), t_v(3), t_v(4))),
      t_op(3, @ssa.F32x4ExtractLane(0, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let p3 = plan_demand(mixed, true)
  assert_eq(p3.applied, 0)
  assert_eq(demand_rej(p3, "demand:lanes-kind-mismatch"), 1)
  // v128 引数の直接 extract は葉値として通常の v128 extract を残す。
  let leaf = t_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32],
    [t_op(0, @ssa.ExtractLane(@ssa.I32x4, 0, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  let p4 = plan_demand(leaf, true)
  assert_eq(p4.applied, 0)
  assert_eq(demand_rej(p4, "demand:lanes-leaf"), 1)
}
