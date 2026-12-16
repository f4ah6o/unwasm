///|
/// Phase 10: CLI `--ssa-simplify` の新規則名（load-fwd / store-elim / licm /
/// addr / bce）の受理とサマリ整形の whitebox テスト。

///|
test "cli phase10: new rule names are accepted and summary includes all 15 keys" {
  for rule in ["load-fwd", "store-elim", "licm", "addr", "bce"] {
    assert_true(ssa_simplify_rule_known(rule))
  }
  let holder : Array[String] = []
  assert_true(
    set_ssa_simplify_checked("addr,bce,load-fwd,store-elim,licm", holder),
  )
  assert_eq(holder, ["addr", "bce", "load-fwd", "store-elim", "licm"])
  holder.clear()
  assert_true(set_ssa_simplify_checked("all", holder))
  // Phase 11: all は 15 規則（expr を末尾に含む）。
  assert_eq(holder, [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ])
  assert_eq(
    ssa_simplify_summary([("addr", 2), ("bce", 1), ("licm", 3)]),
    "r01=0,r02=0,r03=0,r04=0,r05=0,constprop=0,cse=0,dce=0,range=0,load-fwd=0,store-elim=0,licm=3,addr=2,bce=1,expr=0",
  )
  assert_false(ssa_simplify_rule_known("addr2"))
  assert_false(ssa_simplify_rule_known("licm "))
}
