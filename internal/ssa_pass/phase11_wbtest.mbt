///|
/// Phase 11: 式復元 (expr) 計画の whitebox テスト。
/// 使用回数・Region・支配関係・コスト・深さ・予算・効果分類・LICM 相互作用を
/// 個別に固定する。IR 不変（ON/OFF で dump が一致）も検査する。

///|
fn p11_no_hoist() -> Map[Int32, Bool] {
  Map([])
}

///|
fn p11_plan(f : @ssa.Func) -> ExprPlan {
  plan_expr(f, true, p11_no_hoist())
}

///|
fn p11_plan_rejected(plan : ExprPlan, key : String) -> Int32 {
  for pair in plan.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
fn p11_add_func() -> @ssa.Func {
  t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
}

///|
test "phase11 config: expr is a 15th independently switchable rule and IR is unchanged" {
  let d = PassConfig::default()
  assert_false(d.enable_expr)
  let all = PassConfig::all()
  assert_true(all.enable_expr)
  let f = p11_add_func()
  let before = t_dump(f)
  // OFF: 完全一致（dump・適用 0・不適用 0）。
  let off = simplify(f, PassConfig::default())
  assert_eq(t_dump(off.func), before)
  assert_eq(t_applied_total(off), 0)
  assert_eq(t_rejected_total(off), 0)
  // expr 単独 ON: IR は不変で、単一使用 add を 1 件計画する。
  let on = simplify(f, t_only("expr"))
  assert_eq(t_dump(on.func), before)
  assert_eq(t_applied(on, "expr"), 1)
  assert_eq(t_applied_total(on), 1)
  assert_eq(t_rejected_total(on), 0)
  assert_eq(on.applied.length(), 15)
  assert_eq(on.applied[14].0, "expr")
  // 決定性。
  let again = simplify(f, t_only("expr"))
  assert_eq(t_applied(again, "expr"), 1)
  assert_eq(again.rejected, on.rejected)
}

///|
test "phase11 plan: single-use pure op is inlined; OFF returns an empty plan" {
  let f = p11_add_func()
  let plan = p11_plan(f)
  assert_eq(plan.applied, 1)
  assert_true(plan.inlines(t_v(2)))
  assert_eq(plan.rejected.length(), 0)
  let off = plan_expr(f, false, p11_no_hoist())
  assert_eq(off.applied, 0)
  assert_false(off.inlines(t_v(2)))
  assert_eq(off.rejected.length(), 0)
  // 同じ入力で 2 回呼んでも同じ。
  let again = p11_plan(f)
  assert_eq(again.applied, plan.applied)
  assert_true(again.inlines(t_v(2)))
}

///|
test "phase11 plan: multi-use value is not inlined (no duplicate evaluation)" {
  // v2 = v0 + v1 は v3 の両オペランドで 2 回参照。v3 は Yield で 1 回。
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plan = p11_plan(f)
  assert_false(plan.inlines(t_v(2)))
  assert_true(plan.inlines(t_v(3)))
  assert_eq(plan.applied, 1)
  assert_eq(p11_plan_rejected(plan, "expr:multi-use"), 1)
  // 別の消費 op からの複数使用でも同じ。
  let f2 = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(0), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(2), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let plan2 = p11_plan(f2)
  assert_false(plan2.inlines(t_v(2)))
  assert_eq(p11_plan_rejected(plan2, "expr:multi-use"), 1)
  assert_true(plan2.inlines(t_v(3)))
  assert_true(plan2.inlines(t_v(4)))
}

///|
test "phase11 plan: div/rem/trunc are rejected as trap" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let plan = p11_plan(f)
  assert_eq(plan.applied, 0)
  assert_false(plan.inlines(t_v(2)))
  assert_eq(p11_plan_rejected(plan, "expr:trap"), 1)

  let ft = t_func(
    [@ssa.F64],
    [@ssa.I32],
    [@ssa.F64, @ssa.I32],
    [t_op(0, @ssa.Un(@ssa.I32TruncF64S, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  let plant = p11_plan(ft)
  assert_eq(plant.applied, 0)
  assert_eq(p11_plan_rejected(plant, "expr:trap"), 1)
}

///|
test "phase11 plan: scalar float ops and integer SIMD are eligible; float SIMD is rejected as float-nan" {
  let ff = t_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [t_op(0, @ssa.Bin(@ssa.F32Add, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let planf = p11_plan(ff)
  assert_eq(planf.applied, 1)
  assert_true(planf.inlines(t_v(2)))
  assert_eq(p11_plan_rejected(planf, "expr:float-nan"), 0)

  let fs = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [t_op(0, @ssa.F32x4Cmp(@ssa.Eq, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let plans = p11_plan(fs)
  assert_eq(plans.applied, 0)
  assert_eq(p11_plan_rejected(plans, "expr:float-nan"), 1)

  // 整数 SIMD (v128.xor) は純粋・決定的なので単一使用なら対象。
  let fi = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [t_op(0, @ssa.Bin(@ssa.V128Xor, t_v(0), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let plani = p11_plan(fi)
  assert_eq(plani.applied, 1)
  assert_true(plani.inlines(t_v(2)))
}

///|
test "phase11 plan: memory/call/atomic/global/table/state/control outputs are rejected" {
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  let fmem = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Load(@ssa.I32Load, ma, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  assert_eq(p11_plan_rejected(p11_plan(fmem), "expr:memory"), 1)
  assert_eq(p11_plan(fmem).applied, 0)

  let fcall = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Call(0, 0, 0, [@ssa.I32], [@ssa.I32], [t_v(0)], [t_v(1)]))],
    @ssa.Yield([t_v(1)]),
  )
  assert_eq(p11_plan_rejected(p11_plan(fcall), "expr:call"), 1)
  assert_eq(p11_plan(fcall).applied, 0)

  // 多値 call は 1 op につき 1 件（結果ごとに数えない）。
  let fmulti = t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(
        0,
        @ssa.Call(0, 0, 0, [@ssa.I32], [@ssa.I32, @ssa.I32], [t_v(0)], [
          t_v(1),
          t_v(2),
        ]),
      ),
    ],
    @ssa.Yield([t_v(1), t_v(2)]),
  )
  let planm = p11_plan(fmulti)
  assert_eq(planm.applied, 0)
  assert_eq(p11_plan_rejected(planm, "expr:call"), 1)
  assert_eq(planm.rejected.length(), 1)

  let fatomic = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.AtomicLoad(@ssa.AtomicI32, ma, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  assert_eq(p11_plan_rejected(p11_plan(fatomic), "expr:atomic"), 1)
  assert_eq(p11_plan(fatomic).applied, 0)

  let fglobal = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(0)))],
    @ssa.Yield([t_v(0)]),
  )
  assert_eq(p11_plan_rejected(p11_plan(fglobal), "expr:global"), 1)

  let ftable = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.TableGet(0, @ssa.I32, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  assert_eq(p11_plan_rejected(p11_plan(ftable), "expr:table"), 1)

  // LocalTee の出力は状態更新を伴うため対象外。
  let fstate = t_func_mut(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [0],
    [(0, t_v(1))],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(1))),
      t_op(0, @ssa.LocalTee(0, t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let plans = p11_plan(fstate)
  assert_eq(plans.applied, 0)
  assert_eq(p11_plan_rejected(plans, "expr:state"), 1)
}

///|
test "phase11 plan: node cost limit rejects wide expressions while depth stays within limit" {
  // 8 引数から 4 つの加算 (cost 3, depth 2)、2 つの中間加算 (cost 7, depth 3)、
  // 最後の加算は cost 15 depth 4 → depth は許容内だが node cost 超過。
  let f = t_func(
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [@ssa.I32],
    [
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
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(8))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(2), t_v(3), t_v(9))),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(4), t_v(5), t_v(10))),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(6), t_v(7), t_v(11))),
      t_op(4, @ssa.Bin(@ssa.I32Add, t_v(8), t_v(9), t_v(12))),
      t_op(5, @ssa.Bin(@ssa.I32Add, t_v(10), t_v(11), t_v(13))),
      t_op(6, @ssa.Bin(@ssa.I32Add, t_v(12), t_v(13), t_v(14))),
    ],
    @ssa.Yield([t_v(14)]),
  )
  let plan = p11_plan(f)
  assert_eq(plan.applied, 6)
  assert_true(plan.inlines(t_v(8)))
  assert_true(plan.inlines(t_v(13)))
  assert_false(plan.inlines(t_v(14)))
  assert_eq(p11_plan_rejected(plan, "expr:cost"), 1)
  assert_eq(p11_plan_rejected(plan, "expr:depth"), 0)
}

///|
test "phase11 plan: depth limit rejects a long unary chain while cost stays within limit" {
  // v1..v4 = extend8_s の連鎖。コストは 2,3,4,5 で <= 12、深さは 2,3,4,5。
  // 深さ 5 の v4 だけが拒否される。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I32Extend8S, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32Extend8S, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32Extend8S, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32Extend8S, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let plan = p11_plan(f)
  assert_eq(plan.applied, 3)
  assert_true(plan.inlines(t_v(1)))
  assert_true(plan.inlines(t_v(3)))
  assert_false(plan.inlines(t_v(4)))
  assert_eq(p11_plan_rejected(plan, "expr:depth"), 1)
  assert_eq(p11_plan_rejected(plan, "expr:cost"), 0)
}

///|
test "phase11 plan: total inline node budget bounds many expressions" {
  // 22 個の select（各 cost = 3 + 3 参照 = 6）。予算 128 では 21 個 (126) まで。
  let n = 22
  let values : Array[@ssa.SType] = [@ssa.I32, @ssa.I32, @ssa.I32]
  let ops : Array[@ssa.Op] = []
  let results : Array[@ssa.SType] = []
  let yields : Array[@ssa.ValueId] = []
  for i = 0; i < n; i = i + 1 {
    let out = 3 + i
    values.push(@ssa.I32)
    results.push(@ssa.I32)
    yields.push(t_v(out))
    ops.push(t_op(i, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(out))))
  }
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    results,
    values,
    ops,
    @ssa.Yield(yields),
  )
  let plan = p11_plan(f)
  assert_eq(plan.applied, 21)
  assert_eq(p11_plan_rejected(plan, "expr:budget"), 1)
}

///|
test "phase11 plan: same-region definition dominates terminator use; cross-region is rejected" {
  // 同一 Region の定義を関数終端 (Yield) で使う場合は対象。
  let f = p11_add_func()
  assert_true(p11_plan(f).inlines(t_v(2)))
  // 親 Region の純粋値を block の入口引数として子 Region へ渡すと cross-region。
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.block([@ssa.I32], [@ssa.I32])
  b.end_block()
  b.fallthrough()
  let fb = b.finish()
  assert_eq(t_error_codes(fb), "")
  let plan = p11_plan(fb)
  assert_eq(plan.applied, 0)
  assert_eq(p11_plan_rejected(plan, "expr:cross-region"), 1)
  // Region を跨がない場合は適用される（block 内の定義を block 内で使う）。
  let b2 = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b2.block([], [@ssa.I32])
  b2.local_get(0)
  b2.local_get(0)
  b2.bin(@ssa.I32Add)
  b2.end_block()
  b2.fallthrough()
  let fb2 = b2.finish()
  assert_eq(t_error_codes(fb2), "")
  let plan2 = p11_plan(fb2)
  assert_eq(plan2.applied, 1)
}

///|
test "phase11 plan: use-before-def / cyclic operand is rejected as not-dominating" {
  // v2 = v1 + v0 の v1 は後方の op で定義される（不正 SSA・循環の代表）。
  // plan_expr は Verifier なしでも安全側に拒否する。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(0), t_v(2))),
      t_op(1, @ssa.Const(@ssa.I32(1), t_v(1))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let plan = p11_plan(f)
  assert_eq(plan.applied, 0)
  assert_false(plan.inlines(t_v(2)))
  // v2（オペランドが未定義）と v1（使用が定義より前）の両方が支配外。
  assert_eq(p11_plan_rejected(plan, "expr:not-dominating"), 2)
}

///|
test "phase11 plan: LICM-hoisted ops are excluded from expression recovery" {
  let f = p11_add_func()
  let hoist : Map[Int32, Bool] = Map([])
  hoist[0] = true
  let plan = plan_expr(f, true, hoist)
  assert_eq(plan.applied, 0)
  assert_false(plan.inlines(t_v(2)))
  assert_eq(p11_plan_rejected(plan, "expr:licm-hoisted"), 1)
}

///|
test "phase11 plan: constant values are inlined but synthetic local inits are not" {
  // v1 = const 5 は単一使用（v2 のオペランド）なので対象。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(5), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let plan = p11_plan(f)
  assert_true(plan.inlines(t_v(1)))
  assert_true(plan.inlines(t_v(2)))
  assert_eq(plan.applied, 2)

  // 可変 local の合成 init (pos<0) は let を省かない対象外。
  let fm = t_func_mut(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [1],
    [(1, t_v(2))],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(2))),
      t_op(0, @ssa.LocalGet(1, t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let planm = p11_plan(fm)
  assert_false(planm.inlines(t_v(2)))
  assert_eq(planm.applied, 0)
}

///|
test "phase11 plan: br_table operand multiplicity and LocalTee/TableGet index multiplicity" {
  // br_table: 2 ターゲットの引数は 2 回実体化、index は 1 回（target-1）。
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.local_get(1)
  b.local_get(1)
  b.bin(@ssa.I32Add)
  b.local_get(0)
  b.br_table([1, 0])
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  assert_eq(t_error_codes(f), "")
  let plan = p11_plan(f)
  // 引数 (v1 + v1) は 2 ターゲット分の参照になり multi-use。
  assert_eq(plan.applied, 0)
  assert_eq(p11_plan_rejected(plan, "expr:multi-use"), 1)

  // TableGet の index は lower が bounds check と table_get の 2 回使う。
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  let _ = ma
  let ft = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.TableGet(0, @ssa.I32, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let plant = p11_plan(ft)
  assert_eq(plant.applied, 0)
  assert_false(plant.inlines(t_v(2)))
  assert_eq(p11_plan_rejected(plant, "expr:multi-use"), 1)
  assert_eq(p11_plan_rejected(plant, "expr:table"), 1)
}
