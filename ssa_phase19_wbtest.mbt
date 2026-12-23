///|
/// Phase 19 Step 1: SsaOptions.verify_each_pass から PassConfig への配線テスト。

///|
test "phase19 root: SsaOptions.verify_each_pass defaults false and is forwarded to PassConfig" {
  let opts = SsaOptions::default()
  assert_false(opts.verify_each_pass)
  let opts_on = { ..opts, verify_each_pass: true, }
  assert_true(opts_on.verify_each_pass)
  let off = ssa_pass_config(["load-fwd", "store-elim"], true, 1, false)
  assert_false(off.verify_each_pass)
  assert_true(off.enable_load_fwd)
  assert_true(off.enable_store_elim)
  let on = ssa_pass_config(["load-fwd", "store-elim"], true, 1, true)
  assert_true(on.verify_each_pass)
  assert_true(on.enable_load_fwd)
  assert_true(on.enable_store_elim)
  // メモリ情報も従来どおり写る。
  assert_true(on.has_memory)
  assert_eq(on.mem_min_pages, 1)
}
