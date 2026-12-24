///|
/// Phase 24: 保守的・trap 安全な opt-in SROA パス（`sroa_pass`）のテスト。

///|
fn p24_sroa_info(has_memory : Bool) -> MemPlanInfo {
  { has_memory, mem_min_pages: 1, enable_addr: false, enable_bce: false, }
}

///|
fn p24_rejected_count(list : Array[(String, Int32)], key : String) -> Int32 {
  for pair in list {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
fn p24_count_mem_ops(region : @ssa.Region) -> (Int32, Int32) {
  let mut stores = 0
  let mut loads = 0
  for op in region.ops {
    match op.kind {
      @ssa.Store(_, _, _, _) => stores = stores + 1
      @ssa.Load(_, _, _, _) => loads = loads + 1
      _ => ()
    }
  }
  (stores, loads)
}

///|
test "phase24 sroa: opt-in defaults stay false" {
  assert_false(PassConfig::default().enable_sroa)
  assert_false(PassConfig::all().enable_sroa)
  assert_false(PassConfig::default().mem_shared)
}

///|
test "phase24 sroa: forwards exact store->load while keeping store" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 42, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let out = sroa_pass(f, p24_sroa_info(true), false)
  assert_eq(out.applied, 1)
  assert_eq(t_error_codes(out.func), "")
  let (stores, loads) = p24_count_mem_ops(out.func.body)
  assert_eq(stores, 1)
  assert_eq(loads, 0)
  match out.func.body.term {
    @ssa.Yield(vs) => {
      assert_eq(vs.length(), 1)
      assert_eq(vs[0].index, 1)
    }
    _ => fail("expected Yield")
  }
}

///|
test "phase24 sroa: rejects shared memory and unknown memory model" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 9, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let shared_out = sroa_pass(f, p24_sroa_info(true), true)
  assert_eq(shared_out.applied, 0)
  assert_eq(p24_rejected_count(shared_out.rejected, "sroa-d1:shared-memory"), 1)
  let unknown_out = sroa_pass(f, p24_sroa_info(false), false)
  assert_eq(unknown_out.applied, 0)
  assert_eq(
    p24_rejected_count(unknown_out.rejected, "sroa-d1:unknown-memory-model"),
    1,
  )
}

///|
test "phase24 sroa: rejects escaping base pointer" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(0)]),
  )
  let out = sroa_pass(f, p24_sroa_info(true), false)
  assert_eq(out.applied, 0)
  assert_eq(p24_rejected_count(out.rejected, "sroa-d1:escaped-base"), 1)
}

///|
test "phase24 sroa: simplify pipeline applies opt-in sroa rule" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 123, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_sroa: true,
    has_memory: true,
    mem_min_pages: 1,
    verify_each_pass: true,
  }
  let res = simplify(f, cfg)
  assert_eq(t_error_codes(res.func), "")
  let (stores, loads) = p24_count_mem_ops(res.func.body)
  assert_eq(stores, 1)
  assert_eq(loads, 0)
}
