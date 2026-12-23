///|
/// Phase 19 Agent C: 単純なカウントループの展開計画（実験的・既定 OFF）。
///
/// 位置づけ:
/// - 解析・計画のみの独立パス。SSA IR は変更しない。lower の
///   `lower_loop` が `LoopUnrollEntry.factor` に従い、ループ本体の
///   生成コードを factor 回複製する（1x = 従来と同一）。
/// - 対象は「単一 backedge の labeled loop、ループ値引数なし（状態のみ）、
///   先頭に `br_if exit` の前判定ガードがあり、本体が直線（If/Block/Loop/
///   続きの BrIf なし）」のループ。各複製は状態 local slot を読み直して
///   から本体を実行するので、反復間の依存・alias・実行順・浮動小数点の
///   評価順をそのまま保つ。演算の再結合・並べ替えは一切しない。
/// - 余り（factor 未満の端数反復）は専用ループを別途作らず、各複製の先頭に
///   ある既存ガードが途中で `break` することで処理する。したがって
///   0/1/2/... 回のどの反復数でも、複製前後で同じ回数だけ本体が実行される。
/// - コード増加は「ループ本体の op 数 × 倍率」と「ループ内で定義される
///   値の数」で制限する。大きすぎる本体は 1x に落とす（`unroll:body-too-large`）。
/// - 倍率は `max_factor` で上限を指定でき、1/2/4 を比較可能。1x は
///   `enable_unroll = false` でも、`max_factor = 1` でも得られる。

///|
/// 展開対象ループ 1 個分の計画。
pub(all) struct LoopUnrollEntry {
  loop_pos : Int32
  /// 1 / 2 / 4。1 は従来どおり（展開なし）。
  factor : Int32
  /// ループ内で定義される値の最小 ValueId。lower は 2 複製目以降で
  /// この番号以上の値名に接尾辞を付けて再定義を避ける。
  rename_base : Int32
  body_ops : Int32
  live_values : Int32
}

///|
/// 関数全体の展開計画。キーは Loop op の `pos`。
pub(all) struct LoopUnrollPlan {
  entries : Map[Int32, LoopUnrollEntry]
  /// factor > 1 のループ数。
  applied : Int32
  /// 増加する見積もり op 数（(factor - 1) * body_ops の合計）。
  extra_ops : Int32
  rejected : Array[(String, Int32)]
}

///|
pub fn LoopUnrollPlan::empty() -> LoopUnrollPlan {
  { entries: Map([]), applied: 0, extra_ops: 0, rejected: [], }
}

///|
pub fn LoopUnrollPlan::get(
  self : LoopUnrollPlan,
  pos : Int32,
) -> LoopUnrollEntry? {
  self.entries.get(pos)
}

///|
priv struct LbuCtx {
  max_factor : Int32
  entries : Map[Int32, LoopUnrollEntry]
  mut applied : Int32
  mut extra_ops : Int32
  rejected : Map[String, Int32]
}

///|
fn lbu_reject(ctx : LbuCtx, key : String) -> Unit {
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
/// 自動倍率: 本体が小さいほど大きく展開する。上限は `max_factor`。
fn lbu_choose_factor(ops : Int32, live : Int32) -> Int32 {
  if ops <= 16 && live <= 12 {
    4
  } else if ops <= 40 && live <= 24 {
    2
  } else {
    1
  }
}

///|
fn lbu_analyze_loop(
  ctx : LbuCtx,
  loop_pos : Int32,
  child : @ssa.Region,
) -> Unit {
  let lbl = match child.label {
    Some(l) => l
    None => {
      lbu_reject(ctx, "unroll:unlabeled-loop")
      return
    }
  }
  let back_ok = match child.term {
    @ssa.Br(target, args) =>
      target.index == lbl.index && args.length() == child.param_values.length()
    _ => false
  }
  if !back_ok {
    lbu_reject(ctx, "unroll:not-single-backedge")
    return
  }
  // 先頭の前判定ガードを探す（純粋な整数 op の並びの後）。
  let mut guard_idx = -1
  let mut guard_is_exit = false
  for i, op in child.ops {
    match op.kind {
      @ssa.BrIf(_, target, _) => {
        guard_idx = i
        guard_is_exit = match target {
          @ssa.Label(l) => l.index != lbl.index
          @ssa.Function => true
        }
        break
      }
      @ssa.LocalGet(_, _) | @ssa.Const(_, _) | @ssa.Cmp(_, _, _, _) => ()
      @ssa.Bin(bop, _, _, _) =>
        if bop.may_trap() {
          lbu_reject(ctx, "unroll:guard-not-at-top")
          return
        }
      @ssa.Un(uop, _, _) =>
        if uop.may_trap() {
          lbu_reject(ctx, "unroll:guard-not-at-top")
          return
        }
      _ => {
        lbu_reject(ctx, "unroll:guard-not-at-top")
        return
      }
    }
  }
  if guard_idx < 0 {
    lbu_reject(ctx, "unroll:no-top-guard")
    return
  }
  if !guard_is_exit {
    lbu_reject(ctx, "unroll:guard-not-exit")
    return
  }
  // 本体は直線でなければならない（ガード以外の分岐・入れ子制御なし）。
  let mut live = 0
  let mut min_inner = -1
  for pv in child.param_values {
    live = live + 1
    if min_inner < 0 || pv.index < min_inner {
      min_inner = pv.index
    }
  }
  for i, op in child.ops {
    if i > guard_idx {
      match op.kind {
        @ssa.Block(_, _, _)
        | @ssa.Loop(_, _, _)
        | @ssa.If(_, _, _, _, _)
        | @ssa.LegacyTry(_, _, _, _, _)
        | @ssa.BrIf(_, _, _) => {
          lbu_reject(ctx, "unroll:complex-control")
          return
        }
        _ => ()
      }
    }
    for idx in lbc_op_outputs(op.kind) {
      live = live + 1
      if min_inner < 0 || idx < min_inner {
        min_inner = idx
      }
    }
  }
  let body_ops = child.ops.length()
  let auto = lbu_choose_factor(body_ops, live)
  let mut factor = if auto < ctx.max_factor { auto } else { ctx.max_factor }
  if factor < 1 {
    factor = 1
  }
  if factor <= 1 {
    lbu_reject(ctx, "unroll:body-too-large-or-factor-1")
    return
  }
  if body_ops * factor > 64 {
    lbu_reject(ctx, "unroll:code-growth-limit")
    return
  }
  ctx.entries[loop_pos] = {
    loop_pos,
    factor,
    rename_base: if min_inner < 0 {
      0
    } else {
      min_inner
    },
    body_ops,
    live_values: live,
  }
  ctx.applied = ctx.applied + 1
  ctx.extra_ops = ctx.extra_ops + (factor - 1) * body_ops
}

///|
fn lbu_walk_region(ctx : LbuCtx, region : @ssa.Region) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Loop(_, child, _) => {
        lbu_analyze_loop(ctx, op.pos, child)
        lbu_walk_region(ctx, child)
      }
      @ssa.Block(_, child, _) => lbu_walk_region(ctx, child)
      @ssa.If(_, _, then_r, else_r, _) => {
        lbu_walk_region(ctx, then_r)
        lbu_walk_region(ctx, else_r)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        lbu_walk_region(ctx, body)
        for c in catches {
          lbu_walk_region(ctx, c.region)
        }
      }
      _ => ()
    }
  }
}

///|
/// ループ展開の計画を求める（解析のみ）。`enable = false` なら恒等。
/// `max_factor` は 1/2/4 の上限（自動選択した倍率を超えない）。
pub fn plan_loop_unroll(
  f : @ssa.Func,
  enable : Bool,
  max_factor : Int32,
) -> LoopUnrollPlan {
  if !enable || max_factor <= 1 {
    return LoopUnrollPlan::empty()
  }
  let ctx : LbuCtx = {
    max_factor,
    entries: Map([]),
    applied: 0,
    extra_ops: 0,
    rejected: Map([]),
  }
  lbu_walk_region(ctx, f.body)
  {
    entries: ctx.entries,
    applied: ctx.applied,
    extra_ops: ctx.extra_ops,
    rejected: rejected_list(ctx.rejected),
  }
}

///|
/// `simplify` の `unroll` 規則: 計画のみで IR は不変。
fn loop_unroll_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  if !config.enable_unroll {
    return { func: f, applied: 0, rejected: [], }
  }
  let plan = plan_loop_unroll(f, true, 4)
  { func: f, applied: plan.applied, rejected: plan.rejected, }
}
