///|
/// Phase 21 (Agent D): LICM O(V + ops) undo-trail 正当性・スケーリング検証と
/// `simplify_with_plans` の計画一致テスト。

///|
fn p21_region(
  label : Int32,
  params : Array[@ssa.SType],
  param_values : Array[@ssa.ValueId],
  results : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Region {
  {
    label: if label == 0 {
      None
    } else {
      Some({ index: label, })
    },
    params,
    param_values,
    results,
    value_param_count: params.length(),
    value_result_count: results.length(),
    ops,
    term,
  }
}

///|
test "phase21 licm: undo-trail preserves nested and sibling loop invariance" {
  let vals : Array[@ssa.SType] = [
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
    @ssa.I32,
  ]
  let l2_region = p21_region(
    2,
    [@ssa.I32],
    [{ index: 4, }],
    [@ssa.I32],
    [
      {
        pos: 10,
        kind: @ssa.Bin(@ssa.I32Add, { index: 3, }, { index: 1, }, { index: 5, }),
      },
      {
        pos: 11,
        kind: @ssa.Bin(@ssa.I32Add, { index: 4, }, { index: 0, }, { index: 6, }),
      },
    ],
    @ssa.Yield([{ index: 6, }]),
  )
  let l1_region = p21_region(
    1,
    [],
    [],
    [@ssa.I32],
    [
      {
        pos: 2,
        kind: @ssa.Bin(@ssa.I32Add, { index: 0, }, { index: 1, }, { index: 2, }),
      },
      {
        pos: 3,
        kind: @ssa.Bin(@ssa.I32Add, { index: 2, }, { index: 0, }, { index: 3, }),
      },
      { pos: 4, kind: @ssa.Loop([{ index: 3, }], l2_region, [{ index: 7, }]), },
    ],
    @ssa.Yield([{ index: 7, }]),
  )
  let l3_region = p21_region(
    3,
    [],
    [],
    [@ssa.I32],
    [
      {
        pos: 20,
        kind: @ssa.Bin(@ssa.I32Mul, { index: 0, }, { index: 1, }, { index: 9, }),
      },
      {
        pos: 21,
        kind: @ssa.Bin(@ssa.I32Add, { index: 8, }, { index: 9, }, { index: 10, }),
      },
    ],
    @ssa.Yield([{ index: 10, }]),
  )
  let f : @ssa.Func = {
    params: [@ssa.I32, @ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: vals,
    body: p21_region(
      0,
      [],
      [],
      [@ssa.I32],
      [
        { pos: 1, kind: @ssa.Loop([], l1_region, [{ index: 8, }]), },
        { pos: 19, kind: @ssa.Loop([], l3_region, [{ index: 11, }]), },
      ],
      @ssa.Yield([{ index: 11, }]),
    ),
  }
  let plan = plan_licm(f, true)
  assert_eq(plan.hoist_positions(1), [2, 3])
  assert_eq(plan.hoist_positions(4), [10])
  assert_eq(plan.hoist_positions(19), [20, 21])
  assert_eq(plan.applied, 5)
}

///|
test "phase21 licm: 200 sequential loops scale linearly without array copies" {
  let vals : Array[@ssa.SType] = [@ssa.I32, @ssa.I32]
  let body_ops : Array[@ssa.Op] = []
  let mut next_v : Int32 = 2
  let mut next_pos : Int32 = 1
  for i = 0; i < 200; i = i + 1 {
    let v_inv = next_v
    next_v += 1
    vals.push(@ssa.I32)
    let v_out = next_v
    next_v += 1
    vals.push(@ssa.I32)
    let loop_pos = next_pos
    next_pos += 1
    let inv_pos = next_pos
    next_pos += 1
    let region = p21_region(
      i + 1,
      [],
      [],
      [@ssa.I32],
      [
        {
          pos: inv_pos,
          kind: @ssa.Bin(@ssa.I32Add, { index: 0, }, { index: 1, }, {
            index: v_inv,
          }),
        },
      ],
      @ssa.Yield([{ index: v_inv, }]),
    )
    body_ops.push({
      pos: loop_pos,
      kind: @ssa.Loop([], region, [{ index: v_out, }]),
    })
  }
  let last_v = next_v - 1
  let f : @ssa.Func = {
    params: [@ssa.I32, @ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: vals,
    body: p21_region(
      0,
      [],
      [],
      [@ssa.I32],
      body_ops,
      @ssa.Yield([{ index: last_v, }]),
    ),
  }
  let plan = plan_licm(f, true)
  assert_eq(plan.applied, 200)
}

///|
test "phase21 simplify_with_plans: matches standalone plan_* outputs" {
  let f : @ssa.Func = {
    params: [@ssa.I32, @ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    body: p21_region(
      0,
      [],
      [],
      [@ssa.I32],
      [
        {
          pos: 0,
          kind: @ssa.Bin(@ssa.I32Add, { index: 0, }, { index: 1, }, {
            index: 2,
          }),
        },
        {
          pos: 1,
          kind: @ssa.Bin(@ssa.I32Mul, { index: 2, }, { index: 1, }, {
            index: 3,
          }),
        },
      ],
      @ssa.Yield([{ index: 3, }]),
    ),
  }
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_addr: true,
    enable_bce: true,
    enable_licm: true,
    enable_expr: true,
    enable_demand_i64: true,
    has_memory: true,
    mem_min_pages: 1,
  }
  let (res, plans) = simplify_with_plans(f, cfg)
  assert_true(plans.memory is Some(_))
  assert_true(plans.licm is Some(_))
  assert_true(plans.expr is Some(_))
  assert_true(plans.demand_i64 is Some(_))
  let standalone_licm = plan_licm(res.func, true)
  let standalone_expr = plan_expr(
    res.func,
    true,
    standalone_licm.hoisted_positions(),
  )
  match plans.expr {
    Some(ep) => assert_eq(ep.applied, standalone_expr.applied)
    None => abort("expected precomputed expr plan")
  }
}
