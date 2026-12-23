///|
/// Phase 19: 実験的最適化の規則名（既定 all には含めない）と CLI 解析。

///|
test "cli phase19: experimental rules are opt-in and summary appends them" {
  for rule in ["demand", "alias-mem", "stack-sroa", "loop-bce", "unroll"] {
    assert_true(ssa_simplify_rule_known(rule))
  }
  let holder : Array[String] = []
  assert_true(set_ssa_simplify_checked("all", holder))
  assert_eq(holder.length(), 15)
  assert_false(holder.contains("demand"))
  holder.clear()
  assert_true(set_ssa_simplify_checked("all,demand,unroll", holder))
  assert_eq(holder.length(), 17)
  assert_eq(holder[15], "demand")
  assert_eq(holder[16], "unroll")
  holder.clear()
  assert_true(set_ssa_simplify_checked("none", holder))
  assert_eq(holder, [])
  holder.clear()
  assert_true(set_ssa_simplify_checked("alias-mem,stack-sroa,loop-bce", holder))
  assert_eq(holder, ["alias-mem", "stack-sroa", "loop-bce"])
  holder.clear()
  assert_true(set_ssa_simplify_checked("none,demand", holder))
  assert_eq(holder, ["demand"])
  assert_false(ssa_simplify_rule_known("demand2"))
  assert_eq(
    ssa_simplify_summary([("expr", 3), ("demand", 2)]),
    "r01=0,r02=0,r03=0,r04=0,r05=0,constprop=0,cse=0,dce=0,range=0,load-fwd=0,store-elim=0,licm=0,addr=0,bce=0,expr=3,demand=2",
  )
}
