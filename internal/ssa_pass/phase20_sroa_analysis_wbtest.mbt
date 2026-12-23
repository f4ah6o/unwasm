///|
/// Phase 20 D: D1 独立解析（`analyze_sroa_d1`）の安全条件テスト。
/// 解析は IR を変更しない・PassConfig/CLI/lowering に配線しない。
/// ここでは「安全と証明できた候補だけが forwards に出る」「危険な形は理由付きで
/// 拒否される」ことを固定する。

///|
fn p20_d1_info(has_memory : Bool) -> MemPlanInfo {
  { has_memory, mem_min_pages: 1, enable_addr: false, enable_bce: false, }
}

///|
fn p20_d1_rejected(a : SroaD1Analysis, key : String) -> Int32 {
  for pair in a.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
test "phase20 d1 analysis: exact same base/offset/width forwards without range facts" {
  // store p[0]=7; load p[0] -> 転送候補 1 件（元 store は保持）。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(a.forwards.length(), 1)
  assert_eq(a.forwards[0].load_pos, 2)
  assert_eq(a.forwards[0].store_pos, 1)
  assert_eq(a.forwards[0].value.index, 1)
  assert_eq(a.forwards[0].width, 4)
  assert_false(a.forwards[0].no_wrap)
  assert_eq(p20_d1_rejected(a, "sroa-d1:escaped-base"), 0)
}

///|
test "phase20 d1 analysis: no-wrap normalization matches base+4 offset=4 with base+4 offset=0" {
  // v2 = p & 0xfff0 (umax=0xfff0)。store [v2 offset=4]; load [(v2+4) offset=0]。
  // 両者とも no-wrap を証明でき、同一実効アドレス base+4 になる。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0xfff0, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p10_c_i32(2, 9, 3),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(2), t_v(3))),
      p10_c_i32(4, 4, 4),
      t_op(5, @ssa.Bin(@ssa.I32Add, t_v(2), t_v(4), t_v(5))),
      t_op(6, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(a.forwards.length(), 1)
  assert_eq(a.forwards[0].store_pos, 3)
  assert_eq(a.forwards[0].load_pos, 6)
  assert_eq(a.forwards[0].value.index, 3)
  assert_true(a.forwards[0].no_wrap)
  assert_eq(a.forwards[0].disp, 4L)
}

///|
test "phase20 d1 analysis: wrap counterexample is rejected as wrap-unproven" {
  // store p[0]=42; load (p-1)[offset=1]。mod 2^32 の和は 0 で一致するが
  // p の範囲が不明なので no-wrap を証明できず、転送してはならない。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 42, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(2, -1, 2),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(2), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 1), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(a.forwards.length(), 0)
  assert_true(p20_d1_rejected(a, "sroa-d1:wrap-unproven") >= 1)
}

///|
test "phase20 d1 analysis: partial-width store and partial overlap are rejected" {
  // store8 [v2 offset=0] then load i32 [v2 offset=0] -> width-mismatch。
  let wf = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0xfff0, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p10_c_i32(2, 0x11, 3),
      t_op(3, @ssa.Store(@ssa.I32Store8, p10_memarg(0, 0), t_v(2), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(2), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let wa = analyze_sroa_d1(wf, p20_d1_info(true), false)
  assert_eq(wa.forwards.length(), 0)
  assert_true(p20_d1_rejected(wa, "sroa-d1:width-mismatch") >= 1)

  // store i32 [v2 offset=0] then load i32 [(v2+2) offset=0] -> partial-overlap。
  let pf = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0xfff0, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p10_c_i32(2, 9, 3),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(3))),
      p10_c_i32(4, 2, 4),
      t_op(5, @ssa.Bin(@ssa.I32Add, t_v(2), t_v(4), t_v(5))),
      t_op(6, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  let pa = analyze_sroa_d1(pf, p20_d1_info(true), false)
  assert_eq(pa.forwards.length(), 0)
  assert_true(p20_d1_rejected(pa, "sroa-d1:partial-overlap") >= 1)
}

///|
test "phase20 d1 analysis: escaped base is rejected globally" {
  // store p[0]=7; call host(p); load p[0]。p が call 引数へ escape する。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Call(1, 0, 0, [@ssa.I32], [], [t_v(0)], [])),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let a = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(a.forwards.length(), 0)
  assert_eq(p20_d1_rejected(a, "sroa-d1:escaped-base"), 1)
}

///|
test "phase20 d1 analysis: call without pointer escape is still a barrier" {
  // store p[0]=7; call host(1); load p[0]。p は escape しないが call は barrier。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(2, 1, 2),
      t_op(3, @ssa.Call(1, 0, 0, [@ssa.I32], [], [t_v(2)], [])),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let a = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(a.forwards.length(), 0)
  assert_eq(p20_d1_rejected(a, "sroa-d1:escaped-base"), 0)
}

///|
test "phase20 d1 analysis: unknown memory model rejects the whole analysis" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let a = analyze_sroa_d1(f, p20_d1_info(false), false)
  assert_eq(a.forwards.length(), 0)
  assert_eq(p20_d1_rejected(a, "sroa-d1:unknown-memory-model"), 1)
}

///|
test "phase20 d1 analysis: shared memory rejects every candidate" {
  // 非共有なら 1 件転送候補になる store p[0]=7; load p[0] でも、
  // shared = true では全候補を拒否し sroa-d1:shared-memory を記録する。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let nonshared = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(nonshared.forwards.length(), 1)
  assert_eq(p20_d1_rejected(nonshared, "sroa-d1:shared-memory"), 0)
  let shared = analyze_sroa_d1(f, p20_d1_info(true), true)
  assert_eq(shared.forwards.length(), 0)
  assert_eq(p20_d1_rejected(shared, "sroa-d1:shared-memory"), 1)
  assert_eq(shared.rejected.length(), 1)
  // 共有メモリでは has_memory の有無にかかわらず全候補を拒否する。
  let shared_no_mem = analyze_sroa_d1(f, p20_d1_info(false), true)
  assert_eq(shared_no_mem.forwards.length(), 0)
  assert_eq(p20_d1_rejected(shared_no_mem, "sroa-d1:shared-memory"), 1)
}

///|
test "phase20 d1 analysis: analysis is pure (IR unchanged and deterministic)" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let a1 = analyze_sroa_d1(f, p20_d1_info(true), false)
  let a2 = analyze_sroa_d1(f, p20_d1_info(true), false)
  assert_eq(t_dump(f), before)
  assert_eq(a1.forwards.length(), a2.forwards.length())
  assert_eq(a1.forwards[0].load_pos, a2.forwards[0].load_pos)
  assert_eq(t_error_codes(f), "")
}
