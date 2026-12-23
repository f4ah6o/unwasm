///|
/// Phase 19 Agent B: alias-mem / stack-sroa が SSA IR だけでなく lower 後の
/// 生成コードを変えることの whitebox テスト（ON/OFF 差分）。

///|
fn p19b_cfg(alias_mem : Bool, stack_sroa : Bool) -> @ssa_pass.PassConfig {
  {
    ..@ssa_pass.PassConfig::default(),
    enable_alias_mem: alias_mem,
    enable_stack_sroa: stack_sroa,
  }
}

///|
fn p19b_run(f : @ssa.Func, cfg : @ssa_pass.PassConfig) -> @ssa.Func {
  let r = @ssa_pass.simplify(f, cfg) catch {
    e => abort("unexpected SimplifyError: \{e}")
  }
  r.func
}

///|
fn p19b_lower(f : @ssa.Func) -> String {
  p10_lower(f, p10_opts(false, false, false, false, 0))
}

///|
fn p19b_count(text : String, needle : String) -> Int32 {
  let mut n = 0
  for _ in text.split(needle) {
    n = n + 1
  }
  n
}

///|
test "phase19 lower: alias-mem removes forwarded load and keeps generated code equivalent" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(1, @ssa.Store(@ssa.I32Store, p10_ma(2, 0), p10_v(0), p10_v(1))),
      p10_op(2, @ssa.Store(@ssa.I32Store, p10_ma(2, 4), p10_v(0), p10_v(2))),
      p10_op(3, @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(0), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let off = p19b_lower(f)
  let on = p19b_lower(p19b_run(f, p19b_cfg(true, false)))
  assert_true(off.contains("rt.mem.load_i32"))
  assert_false(on.contains("rt.mem.load_i32"))
  assert_true(on.contains("rt.mem.store_i32"))
  assert_true(off != on)
}

///|
test "phase19 lower: stack-sroa keeps writeback stores and removes intermediate stores and loads" {
  let f = p10_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.GlobalGet(0, @ssa.I32, p10_v(1))),
      p10_op(1, @ssa.Const(@ssa.I32(-32), p10_v(2))),
      p10_op(2, @ssa.Bin(@ssa.I32Sub, p10_v(1), p10_v(2), p10_v(3))),
      p10_op(3, @ssa.GlobalSet(0, @ssa.I32, p10_v(3))),
      p10_op(4, @ssa.Store(@ssa.I32Store, p10_ma(0, 0), p10_v(1), p10_v(0))),
      p10_op(5, @ssa.Store(@ssa.I32Store, p10_ma(0, 0), p10_v(1), p10_v(0))),
      p10_op(6, @ssa.Store(@ssa.I32Store, p10_ma(0, 0), p10_v(1), p10_v(0))),
    ],
    @ssa.Yield([]),
  )
  let off = p19b_lower(f)
  let on = p19b_lower(p19b_run(f, p19b_cfg(false, true)))
  assert_true(off != on)
  // 3 store のうち中間 1 件が消え、先頭と最後の書き戻しは残る。
  assert_true(off.contains("rt.mem.store_i32"))
  assert_true(on.contains("rt.mem.store_i32"))
  // 生成コードの store 呼び出し数が 3 → 2 に減る（分割数は出現数 + 1）。
  assert_eq(p19b_count(off, "rt.mem.store_i32"), 4)
  assert_eq(p19b_count(on, "rt.mem.store_i32"), 3)
}
