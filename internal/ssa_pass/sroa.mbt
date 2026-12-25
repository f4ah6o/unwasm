///|
/// Phase 24: 保守的・trap 安全な opt-in SROA パス（D1 store→load forwarding）。
///
/// 位置づけ:
/// - 既定 OFF（`PassConfig.enable_sroa = false`）。`PassConfig::all()` や
///   `--ssa-simplify=all` でも既定では有効にしない。
/// - CLI では `--ssa-simplify=sroa`（またはカンマ区切りリスト）で明示的に
///   有効化する。
/// - `analyze_sroa_d1`（`phase20_sroa_analysis.mbt`）の厳密な安全条件を満たす
///   store→load 転送だけを適用する:
///   - known memory model（`has_memory == true`）かつ非共有（`shared == false`）
///   - 基底・派生値がエスケープしない
///   - 単一 Region の直線区間内（制御境界・barrier 越えなし）
///   - 同一実効アドレス・フル幅同一組
///   - 元 store は保持する（out-of-bounds trap を消さない）

///|
fn sroa_collect_region(
  ctx : RuleCtx,
  root_region : @ssa.Region,
  forward_by_pos : Map[Int32, @ssa.ValueId],
) -> Unit {
  let work : Array[(@ssa.Region, Int32)] = [(root_region, 0)]
  while work.length() > 0 {
    let top = work.length() - 1
    let (region, idx) = work[top]
    if idx >= region.ops.length() {
      let _ = work.pop()
      continue
    }
    work[top] = (region, idx + 1)
    let op = region.ops[idx]
    if op.pos < 0 {
      continue
    }
    match op.kind {
      @ssa.Load(_, _, _, out) =>
        match forward_by_pos.get(op.pos) {
          Some(val) => {
            ctx.substitute(out, ctx.resolve(val))
            ctx.apply()
          }
          None => ()
        }
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => work.push((child, 0))
      @ssa.If(_, _, then_region, else_region, _) => {
        work.push((else_region, 0))
        work.push((then_region, 0))
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          work.push((catches[i].region, 0))
        }
        work.push((body, 0))
      }
      _ => ()
    }
  }
}

///|
/// 公開 API: trap 安全な D1 store→load forwarding を 1 回適用する。
fn sroa_pass(f : @ssa.Func, info : MemPlanInfo, shared : Bool) -> RuleOutcome {
  let analysis = analyze_sroa_d1(f, info, shared)
  if analysis.forwards.length() == 0 {
    return { func: f, applied: 0, rejected: analysis.rejected, }
  }
  let forward_by_pos : Map[Int32, @ssa.ValueId] = Map([])
  for fwd in analysis.forwards {
    if !forward_by_pos.contains(fwd.load_pos) {
      forward_by_pos[fwd.load_pos] = fwd.value
    }
  }
  let ctx = RuleCtx::new(f)
  sroa_collect_region(ctx, f.body, forward_by_pos)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected: analysis.rejected, }
  }
  {
    func: ctx.rebuild_func(),
    applied: ctx.applied,
    rejected: analysis.rejected,
  }
}
