///|
/// Phase 10: ループ不変式移動 (LICM, P10-4) の計画。
///
/// 位置づけ:
/// - SSA IR の `Op.pos`・region params/results・ValueId スコープを壊さないため、
///   **IR は変更せず**、lower が参照する hoist 計画だけを返す。lower は
///   `Loop` op の直前に同じ op（同じ ValueId・同じ pos）のコードを 1 回だけ出し、
///   ループ本体からはその op の文を省く。これにより生成コード上で純粋・非 trap
///   なループ不変式がループ外へ移動する。Verifier は元の IR を通る。
/// - 対象は `phase10_op_hoistable` が true の演算（整数 Bin/Un・整数 Cmp・
///   Select・整数 SIMD・RefIsNull/RefFunc）で、全入力が Loop op より前に
///   定義済み（または同じループ内で先に hoist された演算の出力）のものだけ。
///   ループ引数（`child.param_values`）・ループ内で定義された値・ループ結果・
///   local.get / global.get / memory.size / load に依存する値は不変とみなさない。
/// - 除外:
///   - trap し得る演算（div/rem・trunc）: 実行回数が減ると trap が遅れる/消える
///     ため hoist しない（`licm:trap`）。
///   - メモリ読み書き（Load/Store/grow/bulk）: ループ内の別名 store・call・
///     grow・atomic で値が変わり得る、あるいは trap を早めるため hoist しない
///     （`licm:memory`）。
///   - call / atomic（`licm:call` / `licm:atomic`）、global（`licm:global`）、
///     状態更新（`licm:state`）、浮動小数点・NaN 自由度（`licm:float-nan`）、
///     table（`licm:table`）。
///   - 構造 op・br_if は候補にしない。ネストした Block/If の中の演算は
///     hoist しない（ループ本体直下のみ）。
/// - ゼロ回ループ: lower は hoist した let を同じ制御位置（Loop op の直前）に
///   置くため、Loop に到達しない実行では hoist 文も実行されない。Loop に到達
///   して本体が即分岐で抜ける場合も、hoist 対象は非 trap・副作用なしなので
///   余分な評価は観測不能（NaN 自由度を持つ演算は除外）。
/// - 決定論: ops 配列順の DFS。Map の反復順に依存しない。
/// - 不適用理由: `licm:trap` / `licm:memory` / `licm:call` / `licm:atomic` /
///   `licm:global` / `licm:state` / `licm:table` / `licm:float-nan` /
///   `licm:not-invariant` / `licm:unsupported`。

///|
/// 関数全体の LICM 計画。`hoists[loop_op_pos]` は hoist する op の pos 列（順序付き）。
pub(all) struct LicmPlan {
  hoists : Map[Int32, Array[Int32]]
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
/// 指定した Loop op の hoist 対象 pos 列（無ければ空）。
pub fn LicmPlan::hoist_positions(
  self : LicmPlan,
  loop_pos : Int32,
) -> Array[Int32] {
  match self.hoists.get(loop_pos) {
    Some(list) => list
    None => []
  }
}

///|
/// Phase 11: hoist 対象全 op の `pos` 集合。式復元が LICM を打ち消さない
/// よう、`plan_expr` へ「式展開から除外する op」として渡す。
pub fn LicmPlan::hoisted_positions(self : LicmPlan) -> Map[Int32, Bool] {
  let out : Map[Int32, Bool] = Map([])
  self.hoists.each(fn(_loop_pos, positions) {
    for p in positions {
      out[p] = true
    }
  })
  out
}

///|
priv struct LicmCtx {
  hoists : Map[Int32, Array[Int32]]
  mut applied : Int32
  rejected : Map[String, Int32]
  /// 値 ID ごとの定義深さ（0 = 未定義、1.. = 定義されたスコープ深さ）。
  /// 領域・ループごとの配列コピーを避け、undo-trail で O(V + ops) に保つ。
  defined_depth : FixedArray[Int32]
  defined_trail : Array[Int32]
  /// 現在処理中ループ内で hoist 済みの値 ID フラグ（undo-trail で復元）。
  hoisted : FixedArray[Bool]
  hoisted_trail : Array[Int32]
}

///|
fn licm_reject(ctx : LicmCtx, reason : String) -> Unit {
  let key = "licm:" + reason
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
fn licm_mark_defined(ctx : LicmCtx, v : @ssa.ValueId, depth : Int32) -> Unit {
  let i = v.index
  if i >= 0 && i < ctx.defined_depth.length() && ctx.defined_depth[i] == 0 {
    ctx.defined_depth[i] = depth
    ctx.defined_trail.push(i)
  }
}

///|
fn licm_unwind_defined(ctx : LicmCtx, mark : Int32) -> Unit {
  while ctx.defined_trail.length() > mark {
    let idx = ctx.defined_trail.unsafe_pop()
    ctx.defined_depth[idx] = 0
  }
}

///|
fn licm_mark_hoisted(ctx : LicmCtx, v : @ssa.ValueId) -> Unit {
  let i = v.index
  if i >= 0 && i < ctx.hoisted.length() && !ctx.hoisted[i] {
    ctx.hoisted[i] = true
    ctx.hoisted_trail.push(i)
  }
}

///|
fn licm_unwind_hoisted(ctx : LicmCtx, mark : Int32) -> Unit {
  while ctx.hoisted_trail.length() > mark {
    let idx = ctx.hoisted_trail.unsafe_pop()
    ctx.hoisted[idx] = false
  }
}

///|
fn licm_mark_outputs(ctx : LicmCtx, kind : @ssa.OpKind, depth : Int32) -> Unit {
  match kind {
    @ssa.Call(_, _, _, _, _, _, results) =>
      for v in results {
        licm_mark_defined(ctx, v, depth)
      }
    @ssa.CallIndirect(_, _, _, _, _, _, _, results) =>
      for v in results {
        licm_mark_defined(ctx, v, depth)
      }
    @ssa.Block(_, _, outs)
    | @ssa.Loop(_, _, outs)
    | @ssa.If(_, _, _, _, outs)
    | @ssa.LegacyTry(_, _, _, _, outs) =>
      for v in outs {
        licm_mark_defined(ctx, v, depth)
      }
    _ =>
      match op_output(kind) {
        Some(out) => licm_mark_defined(ctx, out, depth)
        None => ()
      }
  }
}

///|
fn licm_inputs_all_in(
  ctx : LicmCtx,
  inputs : Array[@ssa.ValueId],
  loop_depth : Int32,
) -> Bool {
  let n = ctx.defined_depth.length()
  for v in inputs {
    let i = v.index
    if i >= 0 && i < n {
      let d = ctx.defined_depth[i]
      if (d > 0 && d < loop_depth) || ctx.hoisted[i] {
        continue
      }
    }
    return false
  }
  true
}

///|
priv enum LicmWork {
  LicmEnterRegion(@ssa.Region, Int32)
  LicmEnterLoop(@ssa.Region, Int32, Int32)
  LicmOps(@ssa.Region, Int32, Int32, Array[Int32]?)
  LicmMarkOutputs(@ssa.OpKind, Int32)
  LicmExitRegion(Int32)
  LicmExitLoop(Int32, Array[Int32], Int32, Int32)
}

///|
fn licm_walk_region(
  ctx : LicmCtx,
  root_region : @ssa.Region,
  root_depth : Int32,
) -> Unit {
  let work : Array[LicmWork] = [LicmEnterRegion(root_region, root_depth)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      LicmMarkOutputs(kind, depth) => {
        let _ = work.pop()
        licm_mark_outputs(ctx, kind, depth)
      }
      LicmExitRegion(def_mark) => {
        let _ = work.pop()
        licm_unwind_defined(ctx, def_mark)
      }
      LicmExitLoop(loop_pos, positions, hoist_mark, def_mark) => {
        let _ = work.pop()
        if positions.length() > 0 {
          ctx.hoists[loop_pos] = positions
        }
        licm_unwind_hoisted(ctx, hoist_mark)
        licm_unwind_defined(ctx, def_mark)
      }
      LicmEnterRegion(region, depth) => {
        let _ = work.pop()
        let def_mark = ctx.defined_trail.length()
        for v in region.param_values {
          licm_mark_defined(ctx, v, depth)
        }
        work.push(LicmExitRegion(def_mark))
        work.push(LicmOps(region, 0, depth, None))
      }
      LicmEnterLoop(child, loop_pos, loop_depth) => {
        let _ = work.pop()
        let def_mark = ctx.defined_trail.length()
        let hoist_mark = ctx.hoisted_trail.length()
        let positions : Array[Int32] = []
        for v in child.param_values {
          licm_mark_defined(ctx, v, loop_depth)
        }
        work.push(LicmExitLoop(loop_pos, positions, hoist_mark, def_mark))
        work.push(LicmOps(child, 0, loop_depth, Some(positions)))
      }
      LicmOps(region, idx, depth, loop_positions) => {
        if idx >= region.ops.length() {
          let _ = work.pop()
          continue
        }
        work[top] = LicmOps(region, idx + 1, depth, loop_positions)
        let op = region.ops[idx]
        if op.pos < 0 {
          licm_mark_outputs(ctx, op.kind, depth)
          continue
        }
        match loop_positions {
          Some(positions) =>
            if phase10_op_hoistable(op.kind) {
              let inputs = op_inputs(op.kind)
              if licm_inputs_all_in(ctx, inputs, depth) {
                match op_output(op.kind) {
                  Some(out) => {
                    licm_mark_hoisted(ctx, out)
                    positions.push(op.pos)
                    ctx.applied = ctx.applied + 1
                  }
                  None => ()
                }
              } else {
                licm_reject(ctx, "not-invariant")
              }
            } else {
              match phase10_licm_exclusion_reason(op.kind) {
                Some(reason) =>
                  if licm_inputs_all_in(ctx, op_inputs(op.kind), depth) {
                    licm_reject(ctx, reason)
                  }
                None => ()
              }
            }
          None => ()
        }
        match op.kind {
          @ssa.Block(_, child, _) => {
            work.push(LicmMarkOutputs(op.kind, depth))
            work.push(LicmEnterRegion(child, depth + 1))
          }
          @ssa.Loop(_, child, _) => {
            work.push(LicmMarkOutputs(op.kind, depth))
            work.push(LicmEnterLoop(child, op.pos, depth + 1))
          }
          @ssa.If(_, _, then_region, else_region, _) => {
            work.push(LicmMarkOutputs(op.kind, depth))
            work.push(LicmEnterRegion(else_region, depth + 1))
            work.push(LicmEnterRegion(then_region, depth + 1))
          }
          @ssa.LegacyTry(_, body, catches, _, _) => {
            work.push(LicmMarkOutputs(op.kind, depth))
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              work.push(LicmEnterRegion(catches[i].region, depth + 1))
            }
            work.push(LicmEnterRegion(body, depth + 1))
          }
          _ => licm_mark_outputs(ctx, op.kind, depth)
        }
      }
    }
  }
}

///|
/// ループ不変式移動の計画を求める（IR は変更しない）。
pub fn plan_licm(f : @ssa.Func, enable : Bool) -> LicmPlan {
  if !enable {
    return { hoists: Map([]), applied: 0, rejected: [], }
  }
  let n_values = f.values.length()
  let ctx : LicmCtx = {
    hoists: Map([]),
    applied: 0,
    rejected: Map([]),
    defined_depth: FixedArray::make(n_values, 0),
    defined_trail: [],
    hoisted: FixedArray::make(n_values, false),
    hoisted_trail: [],
  }
  for i = 0; i < f.params.length(); i = i + 1 {
    if i >= 0 && i < n_values {
      ctx.defined_depth[i] = 1
    }
  }
  for entry in f.local_inits {
    licm_mark_defined(ctx, entry.1, 1)
  }
  licm_walk_region(ctx, f.body, 2)
  {
    hoists: ctx.hoists,
    applied: ctx.applied,
    rejected: rejected_list(ctx.rejected),
  }
}
