///|
test "expr_plan: rejects F32/F64 Select inlining to avoid unparenthesized float binop If" {
  let f = t_func(
    [@ssa.SType::I32, @ssa.SType::F64, @ssa.SType::F64],
    [@ssa.SType::F64],
    [
      @ssa.SType::I32,
      @ssa.SType::F64,
      @ssa.SType::F64,
      @ssa.SType::F64,
      @ssa.SType::F64,
    ],
    [
      t_op(0, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.Bin(@ssa.F64Add, t_v(3), t_v(1), t_v(4))),
    ],
    @ssa.Return([t_v(4)]),
  )
  let plan = plan_expr(f, true, Map([]))
  assert_eq(plan.inlines.get(3), None)
  assert_true(
    plan.rejected.iter().any(fn(pair) { pair.0 == "expr:float-select" }),
  )
}

///|
test "expr_plan: keeps I32 Select eligible for inlining" {
  let f = t_func(
    [@ssa.SType::I32, @ssa.SType::I32, @ssa.SType::I32],
    [@ssa.SType::I32],
    [
      @ssa.SType::I32,
      @ssa.SType::I32,
      @ssa.SType::I32,
      @ssa.SType::I32,
      @ssa.SType::I32,
    ],
    [
      t_op(0, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(1), t_v(4))),
    ],
    @ssa.Return([t_v(4)]),
  )
  let plan = plan_expr(f, true, Map([]))
  assert_eq(plan.inlines.get(3), Some(true))
}
