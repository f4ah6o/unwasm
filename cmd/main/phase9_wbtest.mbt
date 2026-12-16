///|
/// Phase 9: CLI の `--ssa-simplify` 規則名・サマリ整形の whitebox テスト。
/// 実際の引数解析・終了コードは workflow の CLI matrix と手動検証で固定する。

///|
test "cli phase9: simplify rule names cover R01-R05 and constprop/cse/dce/range" {
  // Phase 11: 15 キー化（expr を末尾に追加。Phase 10 までの順序は不変）。
  assert_eq(ssa_simplify_rule_names(), [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ])
  for name in ssa_simplify_rule_names() {
    assert_true(ssa_simplify_rule_known(name))
  }
  assert_false(ssa_simplify_rule_known("dce2"))
  assert_false(ssa_simplify_rule_known("all"))
  assert_false(ssa_simplify_rule_known("none"))
}

///|
test "cli phase9: simplify summary prints all 15 passes in fixed order" {
  let list : Array[(String, Int32)] = [
    ("r04", 2),
    ("constprop", 3),
    ("dce", 1),
    ("range", 4),
  ]
  // Phase 11: サマリは 15 パス固定順（expr=0 を含む）。
  assert_eq(
    ssa_simplify_summary(list),
    "r01=0,r02=0,r03=0,r04=2,r05=0,constprop=3,cse=0,dce=1,range=4,load-fwd=0,store-elim=0,licm=0,addr=0,bce=0,expr=0",
  )
  assert_eq(
    ssa_simplify_summary([]),
    "r01=0,r02=0,r03=0,r04=0,r05=0,constprop=0,cse=0,dce=0,range=0,load-fwd=0,store-elim=0,licm=0,addr=0,bce=0,expr=0",
  )
}
