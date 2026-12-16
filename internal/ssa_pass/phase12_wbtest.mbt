///|
/// Phase 12 (P10-6): ループ内 store 末尾化計画 `plan_loop_store_sink` の
/// whitebox テスト。適用条件・不適用理由・OFF/shared・trap 保存・境界を固定する。

///|
fn p12_memarg0() -> @ssa.MemArg {
  { align: 2, offset: 0, }
}

///|
fn p12_rej(plan : LoopStoreSinkPlan, key : String) -> Int32 {
  plan.rejected_count("loop-store:" + key)
}

///|
/// 指定した `plan_loop_store_sink` を 1 ページ・非 shared で実行する。
fn p12_plan_loop(
  f : @ssa.Func,
  enable : Bool,
  shared : Bool,
) -> LoopStoreSinkPlan {
  plan_loop_store_sink(f, enable, true, 1, shared)
}

///|
test "phase12 loop_store: sinks a non-trapping single store whose value is yielded" {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b.loop_([], [@ssa.I32])
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.local_get(0)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let plan = p12_plan_loop(f, true, false)
  assert_eq(plan.applied, 1)
  assert_eq(plan.rejected.length(), 0)
  let entry = plan.get(0).unwrap()
  assert_true(entry.addr_const is Some(@ssa.I32(0)))
  assert_true(entry.addr_outer is None)
  // OFF / shared / メモリなしでは計画しない。
  assert_eq(p12_plan_loop(f, false, false).applied, 0)
  assert_eq(p12_plan_loop(f, true, true).applied, 0)
  assert_eq(plan_loop_store_sink(f, true, false, 1, false).applied, 0)
}

///|
test "phase12 loop_store: multiple stores and mixed load are rejected" {
  // 2 store: multiple-stores。
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b.loop_([], [@ssa.I32])
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.const_i32(4)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.local_get(0)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let p = p12_plan_loop(f, true, false)
  assert_eq(p.applied, 0)
  assert_eq(p12_rej(p, "multiple-stores"), 1)

  // store + load: other-memory。
  let b2 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b2.loop_([], [@ssa.I32])
  b2.const_i32(0)
  let _ = b2.load(@ssa.I32Load, p12_memarg0())
  b2.drop()
  b2.const_i32(0)
  b2.local_get(0)
  b2.store(@ssa.I32Store, p12_memarg0())
  b2.local_get(0)
  b2.local_get(0)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let f2 = b2.finish()
  let p2 = p12_plan_loop(f2, true, false)
  assert_eq(p2.applied, 0)
  assert_eq(p12_rej(p2, "other-memory"), 1)
}

///|
test "phase12 loop_store: control before store, nested control and early exit are rejected" {
  // store 前の分岐: control-before-store。
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b.loop_([], [@ssa.I32])
  b.local_get(0)
  b.br_if(0)
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.local_get(0)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let p = p12_plan_loop(f, true, false)
  assert_eq(p.applied, 0)
  assert_eq(p12_rej(p, "control-before-store"), 1)

  // then 内の store: nested-control。
  let b2 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b2.loop_([], [@ssa.I32])
  b2.local_get(0)
  b2.if_([], [])
  b2.const_i32(0)
  b2.local_get(0)
  b2.store(@ssa.I32Store, p12_memarg0())
  b2.end_if()
  b2.local_get(0)
  b2.local_get(0)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let f2 = b2.finish()
  let p2 = p12_plan_loop(f2, true, false)
  assert_eq(p2.applied, 0)
  assert_eq(p12_rej(p2, "nested-control"), 1)

  // store 後の関数への分岐: exit-branch。
  let b3 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b3.loop_([], [@ssa.I32])
  b3.const_i32(0)
  b3.local_get(0)
  b3.store(@ssa.I32Store, p12_memarg0())
  b3.local_get(0)
  b3.local_get(0)
  b3.br_if(1)
  b3.local_get(0)
  b3.local_get(0)
  b3.br_if(0)
  b3.end_loop()
  b3.fallthrough()
  let f3 = b3.finish()
  let p3 = p12_plan_loop(f3, true, false)
  assert_eq(p3.applied, 0)
  assert_eq(p12_rej(p3, "exit-branch"), 1)
}

///|
test "phase12 loop_store: value mismatch, non-invariant address and trap risk are rejected" {
  // yield が store 値と異なる: value-not-yielded。
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b.loop_([], [@ssa.I32])
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.const_i32(7)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let p = p12_plan_loop(f, true, false)
  assert_eq(p.applied, 0)
  assert_eq(p12_rej(p, "value-not-yielded"), 1)

  // ループ内で計算したアドレス: addr-not-invariant。
  let b2 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b2.loop_([], [@ssa.I32])
  b2.local_get(0)
  b2.const_i32(1)
  b2.bin(@ssa.I32Add)
  b2.local_get(0)
  b2.store(@ssa.I32Store, p12_memarg0())
  b2.local_get(0)
  b2.local_get(0)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let f2 = b2.finish()
  let p2 = p12_plan_loop(f2, true, false)
  assert_eq(p2.applied, 0)
  assert_eq(p12_rej(p2, "addr-not-invariant"), 1)

  // 未知アドレス（param）への store: trap-preserved。
  let b3 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b3.loop_([], [@ssa.I32])
  b3.local_get(0)
  b3.local_get(0)
  b3.store(@ssa.I32Store, p12_memarg0())
  b3.local_get(0)
  b3.local_get(0)
  b3.br_if(0)
  b3.end_loop()
  b3.fallthrough()
  let f3 = b3.finish()
  let p3 = p12_plan_loop(f3, true, false)
  assert_eq(p3.applied, 0)
  assert_eq(p12_rej(p3, "trap-preserved"), 1)
}

///|
test "phase12 loop_store: no backedge is rejected" {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [])
  b.loop_([], [@ssa.I32])
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store, p12_memarg0())
  b.local_get(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let p = p12_plan_loop(f, true, false)
  assert_eq(p.applied, 0)
  assert_eq(p12_rej(p, "no-backedge"), 1)
}
