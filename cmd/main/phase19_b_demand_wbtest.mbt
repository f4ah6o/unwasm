///|
/// Phase 19 (B): CLI `--ssa-simplify` の新規則名 demand-i64 の受理とサマリ整形。
/// 既存 15 規則の順序は不変で、demand-i64 は末尾に追加される。

///|
test "cli phase19 b: demand-i64 rule is accepted and summary includes it" {
  assert_true(ssa_simplify_rule_known("demand-i64"))
  let holder : Array[String] = []
  assert_true(set_ssa_simplify_checked("demand-i64", holder))
  assert_eq(holder, ["demand-i64"])
  holder.clear()
  assert_true(set_ssa_simplify_checked("all", holder))
  assert_eq(holder.length(), 15)
  holder.clear()
  assert_true(set_ssa_simplify_checked("all,demand-i64", holder))
  assert_eq(holder.length(), 16)
  assert_eq(holder[15], "demand-i64")
  assert_eq(holder[14], "expr")
  let summary = ssa_simplify_summary([("demand-i64", 3)])
  assert_true(summary.contains("demand-i64=3"))
  assert_true(
    summary.has_prefix(
      "r01=0,r02=0,r03=0,r04=0,r05=0,constprop=0,cse=0,dce=0,range=0",
    ),
  )
  assert_false(ssa_simplify_rule_known("demand_i64"))
  assert_false(ssa_simplify_rule_known("demand"))
}
