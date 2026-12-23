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
  /// 値 ID で引く可用性配列の長さ（= 関数の値数）。
  n_values : Int32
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
fn licm_mark_id(defined : FixedArray[Bool], v : @ssa.ValueId) -> Unit {
  let i = v.index
  if i >= 0 && i < defined.length() {
    defined[i] = true
  }
}

///|
fn licm_copy_bool(src : FixedArray[Bool]) -> FixedArray[Bool] {
  let n = src.length()
  let dst : FixedArray[Bool] = FixedArray::make(n, false)
  for i = 0; i < n; i = i + 1 {
    dst[i] = src[i]
  }
  dst
}

///|
fn licm_mark_outputs(defined : FixedArray[Bool], kind : @ssa.OpKind) -> Unit {
  match kind {
    @ssa.Call(_, _, _, _, _, _, results) =>
      for v in results {
        licm_mark_id(defined, v)
      }
    @ssa.CallIndirect(_, _, _, _, _, _, _, results) =>
      for v in results {
        licm_mark_id(defined, v)
      }
    @ssa.Block(_, _, outs)
    | @ssa.Loop(_, _, outs)
    | @ssa.If(_, _, _, _, outs)
    | @ssa.LegacyTry(_, _, _, _, outs) =>
      for v in outs {
        licm_mark_id(defined, v)
      }
    _ =>
      match op_output(kind) {
        Some(out) => licm_mark_id(defined, out)
        None => ()
      }
  }
}

///|
fn licm_inputs_all_in(
  inputs : Array[@ssa.ValueId],
  available : FixedArray[Bool],
  hoisted : FixedArray[Bool],
) -> Bool {
  for v in inputs {
    let i = v.index
    if i >= 0 && i < available.length() && available[i] {
      continue
    }
    if i >= 0 && i < hoisted.length() && hoisted[i] {
      continue
    }
    return false
  }
  true
}

///|
fn licm_plan_loop(
  ctx : LicmCtx,
  available_before : FixedArray[Bool],
  child : @ssa.Region,
  loop_pos : Int32,
) -> Unit {
  let hoisted_ids : FixedArray[Bool] = FixedArray::make(ctx.n_values, false)
  let positions : Array[Int32] = []
  let child_defined = licm_copy_bool(available_before)
  for v in child.param_values {
    licm_mark_id(child_defined, v)
  }
  for op in child.ops {
    if op.pos < 0 {
      licm_mark_outputs(child_defined, op.kind)
      continue
    }
    if phase10_op_hoistable(op.kind) {
      let inputs = op_inputs(op.kind)
      if licm_inputs_all_in(inputs, available_before, hoisted_ids) {
        match op_output(op.kind) {
          Some(out) => {
            licm_mark_id(hoisted_ids, out)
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
          if licm_inputs_all_in(
              op_inputs(op.kind),
              available_before,
              hoisted_ids,
            ) {
            licm_reject(ctx, reason)
          }
        None => ()
      }
    }
    // ネストした構造 op の中の Loop も個別に計画する。
    match op.kind {
      @ssa.Block(_, nested, _) => {
        licm_walk_region(ctx, child_defined, nested)
        licm_mark_outputs(child_defined, op.kind)
      }
      @ssa.Loop(_, nested, _) => {
        licm_plan_loop(ctx, licm_copy_bool(child_defined), nested, op.pos)
        licm_mark_outputs(child_defined, op.kind)
      }
      @ssa.If(_, _, then_region, else_region, _) => {
        licm_walk_region(ctx, child_defined, then_region)
        licm_walk_region(ctx, child_defined, else_region)
        licm_mark_outputs(child_defined, op.kind)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        licm_walk_region(ctx, child_defined, body)
        for c in catches {
          licm_walk_region(ctx, child_defined, c.region)
        }
        licm_mark_outputs(child_defined, op.kind)
      }
      _ => licm_mark_outputs(child_defined, op.kind)
    }
  }
  if positions.length() > 0 {
    ctx.hoists[loop_pos] = positions
  }
}

///|
fn licm_walk_region(
  ctx : LicmCtx,
  defined_in : FixedArray[Bool],
  region : @ssa.Region,
) -> Unit {
  let defined = licm_copy_bool(defined_in)
  for v in region.param_values {
    licm_mark_id(defined, v)
  }
  for op in region.ops {
    if op.pos < 0 {
      licm_mark_outputs(defined, op.kind)
      continue
    }
    match op.kind {
      @ssa.Block(_, child, _) => {
        licm_walk_region(ctx, defined, child)
        licm_mark_outputs(defined, op.kind)
      }
      @ssa.If(_, _, then_region, else_region, _) => {
        licm_walk_region(ctx, defined, then_region)
        licm_walk_region(ctx, defined, else_region)
        licm_mark_outputs(defined, op.kind)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        licm_walk_region(ctx, defined, body)
        for c in catches {
          licm_walk_region(ctx, defined, c.region)
        }
        licm_mark_outputs(defined, op.kind)
      }
      @ssa.Loop(_, child, _) => {
        licm_plan_loop(ctx, licm_copy_bool(defined), child, op.pos)
        licm_mark_outputs(defined, op.kind)
      }
      _ => licm_mark_outputs(defined, op.kind)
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
    n_values,
  }
  let base : FixedArray[Bool] = FixedArray::make(n_values, false)
  for i = 0; i < f.params.length(); i = i + 1 {
    if i >= 0 && i < n_values {
      base[i] = true
    }
  }
  for entry in f.local_inits {
    licm_mark_id(base, entry.1)
  }
  licm_walk_region(ctx, base, f.body)
  {
    hoists: ctx.hoists,
    applied: ctx.applied,
    rejected: rejected_list(ctx.rejected),
  }
}
