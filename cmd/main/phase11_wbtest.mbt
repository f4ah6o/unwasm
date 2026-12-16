///|
/// Phase 11: CLI `--ssa-simplify` の新規則名 expr の受理とサマリ整形の
/// whitebox テスト。

///|
test "cli phase11: expr rule name is accepted and summary includes all 15 keys" {
  assert_true(ssa_simplify_rule_known("expr"))
  let holder : Array[String] = []
  assert_true(set_ssa_simplify_checked("expr", holder))
  assert_eq(holder, ["expr"])
  holder.clear()
  assert_true(set_ssa_simplify_checked("expr,licm", holder))
  assert_eq(holder, ["expr", "licm"])
  holder.clear()
  assert_true(set_ssa_simplify_checked("all", holder))
  assert_eq(holder.length(), 15)
  assert_eq(holder[14], "expr")
  assert_eq(
    ssa_simplify_summary([("expr", 3)]),
    "r01=0,r02=0,r03=0,r04=0,r05=0,constprop=0,cse=0,dce=0,range=0,load-fwd=0,store-elim=0,licm=0,addr=0,bce=0,expr=3",
  )
  assert_false(ssa_simplify_rule_known("expr2"))
  assert_false(ssa_simplify_rule_known("expr "))
}
