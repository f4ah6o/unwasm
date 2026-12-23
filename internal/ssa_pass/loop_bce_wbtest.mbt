///|
/// Phase 19 Agent C: `loop_range.mbt`（スコープ付き事実）と `loop_bce.mbt`
/// （軽量 SCEV によるループ BCE 計画）の whitebox テスト。

///|
fn lbc_base_plan() -> MemoryPlan {
  { decisions: Map([]), addr_applied: 0, bce_applied: 0, rejected: [], }
}

///|
fn lbc_info() -> LoopBceInfo {
  { has_memory: true, mem_shared: false, }
}

///|
/// 標準的なカウントループ:
///   block L1 (param i) {
///     loop L2 (param i) {
///       if i <s/u bound { } else { br L1 [i] }   // 先頭 br_if exit
///       <body_after_guard>
///       i' = i + step
///       br L2 [i']
///     }
///   }
/// 値: v0 = param n、v1 = const 0（開始値）、v2 = const shift、
/// v3 = const step、v4 = block param、v5 = loop param、v6 = 比較結果。
/// `body_after_guard` は v7 以降を使う。
fn lbc_std_func(
  cmp_op : @ssa.CmpOp,
  bound : @ssa.ValueId,
  step : Int32,
  shift : Int32,
  pre_ops : Array[@ssa.Op],
  body_after_guard : Array[@ssa.Op],
  update_pos : Int32,
  n_values : Int32,
  omit_guard : Bool,
) -> @ssa.Func {
  let loop_ops : Array[@ssa.Op] = [
    t_op(22, @ssa.Cmp(cmp_op, t_v(5), bound, t_v(6))),
  ]
  if !omit_guard {
    loop_ops.push(t_op(23, @ssa.BrIf(t_v(6), @ssa.Label(t_l(1)), [t_v(5)])))
  }
  loop_ops.push(t_op(24, @ssa.Const(@ssa.I32(shift), t_v(2))))
  loop_ops.push(t_op(25, @ssa.Const(@ssa.I32(step), t_v(3))))
  loop_ops.push(t_op(26, @ssa.Bin(@ssa.I32Shl, t_v(5), t_v(2), t_v(7))))
  for op in body_after_guard {
    loop_ops.push(op)
  }
  loop_ops.push(t_op(update_pos, @ssa.Bin(@ssa.I32Add, t_v(5), t_v(3), t_v(9))))
  let loop_region = t_region(
    Some(t_l(2)),
    [@ssa.I32],
    [t_v(5)],
    [@ssa.I32],
    1,
    1,
    loop_ops,
    @ssa.Br(t_l(2), [t_v(9)]),
  )
  let block_ops : Array[@ssa.Op] = [
    t_op(21, @ssa.Loop([t_v(4)], loop_region, [t_v(10)])),
  ]
  let block_region = t_region(
    Some(t_l(1)),
    [@ssa.I32],
    [t_v(4)],
    [@ssa.I32],
    1,
    1,
    block_ops,
    @ssa.Yield([t_v(10)]),
  )
  let top_ops : Array[@ssa.Op] = [t_op(0, @ssa.Const(@ssa.I32(0), t_v(1)))]
  for op in pre_ops {
    top_ops.push(op)
  }
  top_ops.push(t_op(20, @ssa.Block([t_v(1)], block_region, [t_v(11)])))
  let values : Array[@ssa.SType] = []
  for _i = 0; _i < n_values; _i = _i + 1 {
    values.push(@ssa.I32)
  }
  t_func([@ssa.I32], [@ssa.I32], values, top_ops, @ssa.Yield([t_v(11)]))
}

///|
/// 最小の成功例: 符号なし `i <u n`、step 1、`load i32 (i << 2)`。
fn lbc_simple_loop() -> @ssa.Func {
  lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
    ],
    40,
    12,
    false,
  )
}

///|
fn lbc_plan_of(f : @ssa.Func) -> LoopBcePlan {
  plan_loop_bce(f, lbc_info(), lbc_base_plan())
}

///|
fn lbc_rejected_count(plan : LoopBcePlan, key : String) -> Int32 {
  for pair in plan.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
test "loop-bce: simple unsigned counted loop is planned" {
  let f = lbc_simple_loop()
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 1)
  assert_eq(plan.loops, 1)
  assert_eq(plan.rejected.length(), 0)
  let entry = match plan.get(21) {
    Some(e) => e
    None => abort("expected loop-bce entry at loop pos 5")
  }
  assert_eq(entry.step, 1)
  assert_false(entry.signed_guard)
  assert_eq(entry.start_const, Some(0))
  assert_eq(entry.bound, Some(0))
  assert_eq(entry.accesses.length(), 1)
  let acc = entry.accesses[0]
  assert_eq(acc.pos, 27)
  assert_eq(acc.base, None)
  assert_eq(acc.scale_shift, 2)
  assert_eq(acc.const_add, 0UL)
  assert_eq(acc.width, 4)
  assert_true(plan.is_fast_access(27))
  assert_false(plan.is_fast_access(1))
}

///|
test "loop-bce: signed guard with aligned bound (n & -4) is planned" {
  // v12 = const -4, v13 = n & -4, v14 = load addr v7.
  let f = lbc_std_func(
    @ssa.I32GeS,
    t_v(13),
    4,
    2,
    [
      t_op(1, @ssa.Const(@ssa.I32(-4), t_v(12))),
      t_op(2, @ssa.Bin(@ssa.I32And, t_v(0), t_v(12), t_v(13))),
    ],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(14),
        ),
      ),
    ],
    40,
    15,
    false,
  )
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 1)
  let entry = match plan.get(21) {
    Some(e) => e
    None => abort("expected loop-bce entry")
  }
  assert_eq(entry.step, 4)
  assert_true(entry.signed_guard)
  assert_eq(entry.bound, Some(13))
  assert_eq(entry.bound_const, None)
}

///|
test "loop-bce: signed guard with unaligned arbitrary bound is rejected for wrap risk" {
  // `i <s n` を step 4 で回すと n が INT_MAX 付近のとき i+4 が wrap し得る。
  let f = lbc_std_func(
    @ssa.I32GeS,
    t_v(0),
    4,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
    ],
    40,
    12,
    false,
  )
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  assert_eq(plan.loops, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:bound-wrap-risk"), 1)
}

///|
test "loop-bce: unsigned guard with arbitrary bound and step 4 is rejected" {
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    4,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
    ],
    40,
    12,
    false,
  )
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:bound-wrap-risk"), 1)
}

///|
test "loop-bce: start must be non-negative" {
  // 開始値 v1 = const -1（v0 は param なので、開始値を -1 定数に差し替える）。
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
    ],
    40,
    12,
    false,
  )
  // v1 の Const を -1 に差し替える（検証は型のみ）。
  let ops : Array[@ssa.Op] = []
  for op in f.body.ops {
    match op.kind {
      @ssa.Const(@ssa.I32(0), out) if out.index == 1 =>
        ops.push(t_op(op.pos, @ssa.Const(@ssa.I32(-1), out)))
      _ => ops.push(op)
    }
  }
  let f2 = { ..f, body: { ..f.body, ops, }, }
  assert_eq(t_error_codes(f2), "")
  let plan = lbc_plan_of(f2)
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:start-not-nonnegative"), 1)
}

///|
test "loop-bce: call or memory.grow in body rejects the loop" {
  // v12 = memory.grow(0, v1) -> i32（v1 = const 0）
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
      t_op(29, @ssa.MemoryGrow(0, t_v(1), t_v(12))),
    ],
    40,
    13,
    false,
  )
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:call-or-grow"), 1)
}

///|
test "loop-bce: non-affine address (load result) is rejected" {
  // v12 = load v7; v13 = load v12 (アドレスが誘導変数のアフィン式でない)
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
      t_op(
        28,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(8),
          t_v(12),
        ),
      ),
    ],
    40,
    13,
    false,
  )
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:non-affine-access"), 1)
}

///|
test "loop-bce: loop without top guard is rejected" {
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(7),
          t_v(8),
        ),
      ),
    ],
    40,
    12,
    true,
  )
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  // ガードが先頭に無いので、メモリ op より前の段階で拒否される。
  assert_eq(lbc_rejected_count(plan, "loop-bce:guard-not-at-top"), 1)
}

///|
test "loop-bce: shared memory is rejected" {
  let f = lbc_simple_loop()
  let plan = plan_loop_bce(
    f,
    { has_memory: true, mem_shared: true, },
    lbc_base_plan(),
  )
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:shared-memory"), 1)
}

///|
test "loop-bce: no memory disables planning" {
  let f = lbc_simple_loop()
  let plan = plan_loop_bce(
    f,
    { has_memory: false, mem_shared: false, },
    lbc_base_plan(),
  )
  assert_eq(plan.applied, 0)
  assert_eq(plan.loops, 0)
}

///|
test "loop-bce: statically BCE-proven access is not double-guarded" {
  // 定数アドレス load（v12 = const 0）は既存 bce が静的に unchecked にできる。
  let f = lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [t_op(1, @ssa.Const(@ssa.I32(0), t_v(12)))],
    [
      t_op(
        27,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(12),
          t_v(8),
        ),
      ),
    ],
    40,
    13,
    false,
  )
  assert_eq(t_error_codes(f), "")
  let base = plan_memory(f, {
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: false,
    enable_bce: true,
  })
  assert_eq(base.bce_applied, 1)
  let plan = plan_loop_bce(f, lbc_info(), base)
  assert_eq(plan.applied, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:already-unchecked"), 1)
}

///|
test "loop-bce: simplify rule reports applied and leaves IR unchanged" {
  let f = lbc_simple_loop()
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_loop_bce: true,
    has_memory: true,
    mem_min_pages: 1,
  }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "loop-bce"), 1)
  assert_eq(t_dump(r.func), t_dump(f))
  // OFF は完全に何もしない。
  let r_off = simplify(f, PassConfig::default())
  // 全規則 OFF では実験規則のキー自体が現れない（恒等）。
  assert_eq(r_off.applied.length(), 15)
  assert_eq(t_dump(r_off.func), t_dump(f))
}

///|
test "loop-bce: simplify rule rejects without memory" {
  let f = lbc_simple_loop()
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_loop_bce: true,
    has_memory: false,
  }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "loop-bce"), 0)
  assert_eq(t_rejected(r, "loop-bce:bound-wrap-risk"), 0)
}

// ============================================================================
// ScopedFacts（loop_range.mbt）
// ============================================================================

///|
/// params x=v0, y=v1, 定数 10=v2, 5=v3, 比較値 v4.. を持つ関数。
/// `if` の中に比較・load を置かず、条件値だけを定義する。
fn lrf_func() -> @ssa.Func {
  // v0=x, v1=y, v2=const 10, v3=const 5
  // v4 = x <u 10, v5 = x <s 10, v6 = x >=u 10, v7 = x <u y, v8 = y >=u 10
  let ops : Array[@ssa.Op] = [
    t_op(0, @ssa.Const(@ssa.I32(10), t_v(2))),
    t_op(1, @ssa.Const(@ssa.I32(5), t_v(3))),
    t_op(2, @ssa.Cmp(@ssa.I32LtU, t_v(0), t_v(2), t_v(4))),
    t_op(3, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(2), t_v(5))),
    t_op(4, @ssa.Cmp(@ssa.I32GeU, t_v(0), t_v(2), t_v(6))),
    t_op(5, @ssa.Cmp(@ssa.I32LtU, t_v(0), t_v(1), t_v(7))),
    t_op(6, @ssa.Cmp(@ssa.I32GeU, t_v(1), t_v(2), t_v(8))),
  ]
  let values : Array[@ssa.SType] = []
  for _i = 0; _i < 9; _i = _i + 1 {
    values.push(@ssa.I32)
  }
  t_func([@ssa.I32, @ssa.I32], [@ssa.I32], values, ops, @ssa.Yield([t_v(2)]))
}

///|
test "scoped facts: unsigned constant upper bound and negation" {
  let f = lrf_func()
  assert_eq(t_error_codes(f), "")
  let ranges = analyze_ranges(f)
  let base = ScopedFacts::from_ranges(ranges)
  // 基底は不変（⊤のまま）。
  assert_true(base.get(f, t_v(0)).is_top())
  // x <u 10 が真 → x <= 9、符号付きも [0, 9]。
  let then_s = base.refine_if(f, t_v(4), true)
  let fx = then_s.get(f, t_v(0))
  assert_eq(fx.umax, 9UL)
  assert_eq(fx.umin, 0UL)
  assert_eq(fx.smax, 9L)
  assert_eq(fx.smin, 0L)
  // 偽 → x >=u 10。
  let else_s = base.refine_if(f, t_v(4), false)
  let gx = else_s.get(f, t_v(0))
  assert_eq(gx.umin, 10UL)
  // 兄弟スコープは互いに漏れない。
  assert_true(base.get(f, t_v(0)).is_top())
  assert_eq(then_s.get(f, t_v(0)).umin, 0UL)
  assert_eq(else_s.get(f, t_v(0)).umax, 0xFFFFFFFFUL)
  // 関係も地点ごと。
  assert_eq(then_s.upper_relations().length(), 1)
  let rel = then_s.upper_relations()[0]
  assert_eq(rel.lhs, 0)
  assert_eq(rel.rhs, 2)
  assert_false(rel.signed)
  assert_true(rel.strict)
}

///|
test "scoped facts: signed vs unsigned are kept separate" {
  let f = lrf_func()
  let base = ScopedFacts::from_ranges(analyze_ranges(f))
  // x <s 10 が真 → smax <= 9 だが unsigned 上限は不明のまま。
  let s = base.refine_if(f, t_v(5), true)
  let fx = s.get(f, t_v(0))
  assert_eq(fx.smax, 9L)
  assert_eq(fx.umax, 0xFFFFFFFFUL)
  assert_eq(fx.smin, -2147483648L)
  // 偽 → x >=s 10 → smin >= 10、そこから unsigned umin >= 10。
  let n = base.refine_if(f, t_v(5), false)
  let gx = n.get(f, t_v(0))
  assert_eq(gx.smin, 10L)
  assert_eq(gx.umin, 10UL)
  assert_true(n.upper_relations()[0].signed)
  // br_if の継続経路（条件が偽）は refine_br_if_continue と同じ。
  let cont = base.refine_br_if_continue(f, t_v(5))
  assert_eq(cont.get(f, t_v(0)).smin, 10L)
}

///|
test "scoped facts: variable-to-variable upper relation narrows after lower bound" {
  let f = lrf_func()
  let base = ScopedFacts::from_ranges(analyze_ranges(f))
  // y >=u 10 が真 → y.umin >= 10。
  let sy = base.refine_if(f, t_v(8), true)
  assert_eq(sy.get(f, t_v(1)).umin, 10UL)
  // その地点で x <u y が真 → x.umax <= y.umin - 1 = 9。
  let sxy = sy.refine_if(f, t_v(7), true)
  assert_eq(sxy.get(f, t_v(0)).umax, 9UL)
  let rels = sxy.upper_relations()
  let mut found = false
  for rel in rels {
    if rel.lhs == 0 && rel.rhs == 1 && !rel.signed && rel.strict {
      found = true
    }
  }
  assert_true(found)
  // y の下限を課さない基底では x の上限は絞れない（⊤のまま）。
  let sx_only = base.refine_if(f, t_v(7), true)
  assert_eq(sx_only.get(f, t_v(0)).umax, 0xFFFFFFFFUL)
}

///|
test "scoped facts: equality with constant makes both sides constant" {
  let f = lrf_func()
  // v9 = x == 10 を定義する比較を追加した関数。
  let cmp = t_op(7, @ssa.Cmp(@ssa.I32Eq, t_v(0), t_v(2), t_v(9)))
  let ops = f.body.ops.copy()
  ops.push(cmp)
  let values = f.values.copy()
  values.push(@ssa.I32)
  let f2 = { ..f, values, body: { ..f.body, ops, }, }
  assert_eq(t_error_codes(f2), "")
  let base = ScopedFacts::from_ranges(analyze_ranges(f2))
  let s = base.refine_if(f2, t_v(9), true)
  assert_eq(s.get(f2, t_v(0)).constant, Some(10L))
  assert_eq(s.get(f2, t_v(0)).umin, 10UL)
  assert_eq(s.get(f2, t_v(0)).umax, 10UL)
}

// ============================================================================
// loop_unroll.mbt（展開計画）
// ============================================================================

///|
/// 本体に `extra` 個の `i32.add` を追加した単純ループ。本体サイズ・live 値数に
/// 応じて自動倍率が 4 → 2 → 1 に落ちることを確認する。
fn lbu_body_loop(extra : Int32) -> @ssa.Func {
  let extras : Array[@ssa.Op] = []
  for i = 0; i < extra; i = i + 1 {
    extras.push(
      t_op(30 + i, @ssa.Bin(@ssa.I32Add, t_v(5), t_v(5), t_v(20 + i))),
    )
  }
  lbc_std_func(
    @ssa.I32GeU,
    t_v(0),
    1,
    2,
    [],
    extras,
    30 + extra,
    20 + extra,
    false,
  )
}

///|
fn lbu_rejected_count(plan : LoopUnrollPlan, key : String) -> Int32 {
  for pair in plan.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
test "unroll: 1x/2x/4x factors are selectable and bounded by body size" {
  // extra=6: ops=12, live=12 → 4x
  let f4 = lbu_body_loop(6)
  assert_eq(t_error_codes(f4), "")
  let p4 = plan_loop_unroll(f4, true, 4)
  assert_eq(p4.applied, 1)
  let e4 = match p4.get(21) {
    Some(e) => e
    None => abort("expected unroll entry")
  }
  assert_eq(e4.factor, 4)
  assert_eq(e4.rename_base, 2)
  assert_eq(e4.body_ops, 12)
  assert_eq(e4.live_values, 12)
  assert_eq(p4.extra_ops, 36)
  // 同じループでも max_factor=2 なら 2x、1 なら展開なし（1x）。
  let p2 = plan_loop_unroll(f4, true, 2)
  assert_eq(p2.applied, 1)
  assert_eq(
    match p2.get(21) {
      Some(e) => e.factor
      None => -1
    },
    2,
  )
  let p1 = plan_loop_unroll(f4, true, 1)
  assert_eq(p1.applied, 0)
  assert_eq(p1.entries.length(), 0)
  // extra=7: ops=13, live=13 → 2x
  let f2 = lbu_body_loop(7)
  let q2 = plan_loop_unroll(f2, true, 4)
  assert_eq(q2.applied, 1)
  assert_eq(
    match q2.get(21) {
      Some(e) => e.factor
      None => -1
    },
    2,
  )
  // extra=19: ops=25, live=25 → 1x（本体が大きすぎる）
  let f1 = lbu_body_loop(19)
  let r1 = plan_loop_unroll(f1, true, 4)
  assert_eq(r1.applied, 0)
  assert_eq(r1.entries.length(), 0)
  assert_eq(lbu_rejected_count(r1, "unroll:body-too-large-or-factor-1"), 1)
  // enable=false は恒等。
  let off = plan_loop_unroll(f4, false, 4)
  assert_eq(off.applied, 0)
  assert_eq(off.entries.length(), 0)
  assert_eq(off.rejected.length(), 0)
}

///|
test "unroll: loop with value params is planned and rename base covers params" {
  // lbc_std_func の loop は value_param_count=1（i を値引数で運搬）。
  // 複製間で lp_ slot を backedge 引数で更新するので展開可能。
  let f = lbc_simple_loop()
  let plan = plan_loop_unroll(f, true, 4)
  assert_eq(plan.applied, 1)
  let e = match plan.get(21) {
    Some(e) => e
    None => abort("expected unroll entry")
  }
  // ループ内で定義される値の最小は v2（shift の const）。
  assert_eq(e.rename_base, 2)
  assert_eq(e.factor, 4)
}

///|
test "unroll: simplify rule reports applied and leaves IR unchanged" {
  let f = lbu_body_loop(6)
  let cfg : PassConfig = { ..PassConfig::default(), enable_unroll: true, }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "unroll"), 1)
  assert_eq(t_dump(r.func), t_dump(f))
  let off = simplify(f, PassConfig::default())
  assert_eq(off.applied.length(), 15)
  assert_eq(t_dump(off.func), t_dump(f))
}

///|
/// ポインタ走査ループ: 誘導変数 i は step 1 で n と比較されるが、アドレスには
/// 別の非不変ループ引数 p（`p += 4`）を使う。p は入口ガードから参照できない
/// ので、非アフィンアクセスとして拒否されなければならない。
/// 値: v0 = param n、v1 = const 0（i 開始）、v2 = const 0（p 開始）、
/// v3 = const 1、v4 = const 4、v5/v6 = block params、v7/v8 = loop params、
/// v9 = cmp、v10 = load、v11 = i+1、v12 = p+4、v13/v14 = loop outs、
/// v15/v16 = block outs。
fn lbc_ptr_scan_loop() -> @ssa.Func {
  let loop_region = t_region(
    Some(t_l(2)),
    [@ssa.I32, @ssa.I32],
    [t_v(7), t_v(8)],
    [@ssa.I32, @ssa.I32],
    2,
    2,
    [
      t_op(12, @ssa.Cmp(@ssa.I32GeU, t_v(7), t_v(0), t_v(9))),
      t_op(13, @ssa.BrIf(t_v(9), @ssa.Label(t_l(1)), [t_v(7), t_v(8)])),
      t_op(
        14,
        @ssa.Load(
          @ssa.I32Load,
          @ssa.MemArg::{ align: 2, offset: 0, },
          t_v(8),
          t_v(10),
        ),
      ),
      t_op(15, @ssa.Bin(@ssa.I32Add, t_v(7), t_v(3), t_v(11))),
      t_op(16, @ssa.Bin(@ssa.I32Add, t_v(8), t_v(4), t_v(12))),
    ],
    @ssa.Br(t_l(2), [t_v(11), t_v(12)]),
  )
  let block_region = t_region(
    Some(t_l(1)),
    [@ssa.I32, @ssa.I32],
    [t_v(5), t_v(6)],
    [@ssa.I32, @ssa.I32],
    2,
    2,
    [t_op(11, @ssa.Loop([t_v(5), t_v(6)], loop_region, [t_v(13), t_v(14)]))],
    @ssa.Yield([t_v(13), t_v(14)]),
  )
  let values : Array[@ssa.SType] = []
  for _i = 0; _i < 17; _i = _i + 1 {
    values.push(@ssa.I32)
  }
  t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    values,
    [
      t_op(0, @ssa.Const(@ssa.I32(0), t_v(1))),
      t_op(1, @ssa.Const(@ssa.I32(0), t_v(2))),
      t_op(2, @ssa.Const(@ssa.I32(1), t_v(3))),
      t_op(3, @ssa.Const(@ssa.I32(4), t_v(4))),
      t_op(10, @ssa.Block([t_v(1), t_v(2)], block_region, [t_v(15), t_v(16)])),
    ],
    @ssa.Yield([t_v(15), t_v(16)]),
  )
}

///|
test "loop-bce: non-invariant loop param used as address base is rejected (no undefined guard value)" {
  let f = lbc_ptr_scan_loop()
  assert_eq(t_error_codes(f), "")
  let plan = lbc_plan_of(f)
  assert_eq(plan.applied, 0)
  assert_eq(plan.loops, 0)
  assert_eq(lbc_rejected_count(plan, "loop-bce:non-affine-access"), 1)
  assert_eq(plan.entries.length(), 0)
  // simplify 経由でも適用 0、IR 不変、拒否理由が観測できる。
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_loop_bce: true,
    has_memory: true,
  }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "loop-bce"), 0)
  assert_eq(t_rejected(r, "loop-bce:non-affine-access"), 1)
  assert_eq(t_dump(r.func), t_dump(f))
}

///|
test "loop-bce: shared memory is rejected in simplify stats too (matches lower)" {
  let f = lbc_simple_loop()
  let cfg : PassConfig = {
    ..PassConfig::default(),
    enable_loop_bce: true,
    has_memory: true,
    mem_shared: true,
  }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "loop-bce"), 0)
  assert_eq(t_rejected(r, "loop-bce:shared-memory"), 1)
  assert_eq(t_dump(r.func), t_dump(f))
  // 非共有なら従来どおり適用される。
  let r2 = simplify(f, { ..cfg, mem_shared: false, })
  assert_eq(t_applied(r2, "loop-bce"), 1)
}
