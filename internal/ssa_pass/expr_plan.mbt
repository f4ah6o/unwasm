///|
/// Phase 11: 式復元 (expression recovery) の lower 時計画。
///
/// 位置づけ:
/// - SSA IR の `Op.pos`・region params/results・ValueId スコープ・Verifier を
///   壊さないため、**IR は変更せず**、lower が参照する「インライン化する値」の
///   計画だけを返す。lower は該当値の `let v_N = <expr>` を出さず、使用箇所で
///   式を展開する。Verifier は元の IR を通る。規則 OFF の生成コード・dump・
///   統計は完全一致（計画が空になる）。
/// - 対象は「純粋・非 trap・副作用なし・状態/メモリ/global/table 読み取りなし・
///   NaN 自由度なし」の単一出力演算（整数 Bin/Un/Cmp、Select、整数 SIMD、
///   RefIsNull/RefFunc、pos>=0 の Const）。浮動小数点と float SIMD、trunc、
///   div/rem、load/store、call、atomic、state、control は対象外。
/// - インライン化条件（すべて満たす場合のみ）:
///   1. 関数全体での使用回数が 1（各参照の実体化回数を重みに含む: `br_table` の
///      引数はターゲット数、TableGet/TableSet/CallIndirect の index と
///      LocalTee の値は生成コードで 2 回実体化されるため重み 2）。
///   2. 定義と使用が同一 Region（親 Region の値は子 Region へ持ち込まない）。
///      子 Region で使うと Block/If での複製・Loop での再評価が起きるため。
///   3. 定義が使用を支配する（同一 Region では definition の op 順 < 使用順、
///      オペランドも同様に利用可能）。支配外・循環は `expr:not-dominating`。
///   4. 式コスト（ノード数）<= 12、深さ <= 4（`expr_inline_node_limit` /
///      `expr_inline_depth_limit`）。深さはリテラル/変数参照を 1 とし、
///      演算ノードごとに 1 加える（`@rt.b2i` 等のラッパ、Select の条件比較は
///      追加ノードとして数える）。
///   5. 関数全体のインライン化ノード合計 <= 128（`expr_inline_total_limit`）。
///      単一使用のインライン化は let を消すだけで AST ノードを増やさないが、
///      極端に大きな式の連鎖を lower に持ち込まないための上限。
/// - 複数使用はコストに関係なくインライン化しない（式の重複評価・生成コード
///   肥大を避ける。副作用の重複・消失を構造的に起こさない）。
/// - ループ不変式移動 (LICM) が hoist する op は、LICM を優先して式復元の対象
///   から外す（`expr:licm-hoisted`）。これにより両規則 ON でも hoist の効果を
///   打ち消さない。
/// - 240 文字の文字列長ヒューリスティックは使わない（AST ノード数・深さ・
///   使用回数・Region・支配関係で判断する）。
/// - 決定論: ops 配列順の DFS。Map の反復順に依存しない。不適用理由は
///   `expr:` 接頭辞 + shortlex 昇順。適用件数は計画した値数（lower が実際に
///   let を省くのは `needed` な値のみ; pure な未使用値は lower の DCE が落とす）。

///|
/// 関数全体の式復元計画。`inlines[v]` が true の値は lower で let を出さず
/// 使用箇所へ展開する。
pub(all) struct ExprPlan {
  inlines : Map[Int32, Bool]
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
pub fn ExprPlan::inlines(self : ExprPlan, v : @ssa.ValueId) -> Bool {
  match self.inlines.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
fn expr_inline_node_limit() -> Int32 {
  12
}

///|
fn expr_inline_depth_limit() -> Int32 {
  4
}

///|
fn expr_inline_total_limit() -> Int32 {
  128
}

///|
priv struct ExprUse {
  region : Int32
  seq : Int32
  mult : Int32
}

///|
priv struct ExprCand {
  pos : Int32
  kind : @ssa.OpKind
  region : Int32
  seq : Int32
}

///|
priv struct ExprCtx {
  hoist_excluded : Map[Int32, Bool]
  uses : Map[Int32, Array[ExprUse]]
  def_region : Map[Int32, Int32]
  def_seq : Map[Int32, Int32]
  region_parent : Map[Int32, Int32]
  mut next_region : Int32
  cands : Array[ExprCand]
  inlines : Map[Int32, Bool]
  inline_cost : Map[Int32, Int32]
  inline_depth : Map[Int32, Int32]
  mut applied : Int32
  mut total_nodes : Int32
  rejected : Map[String, Int32]
}

///|
fn expr_reject(ctx : ExprCtx, reason : String) -> Unit {
  let key = "expr:" + reason
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
fn expr_record_use(
  ctx : ExprCtx,
  v : @ssa.ValueId,
  region : Int32,
  seq : Int32,
  mult : Int32,
) -> Unit {
  if mult <= 0 {
    return
  }
  let rec_use : ExprUse = { region, seq, mult, }
  match ctx.uses.get(v.index) {
    Some(list) => list.push(rec_use)
    None => ctx.uses[v.index] = [rec_use]
  }
}

///|
fn expr_define(
  ctx : ExprCtx,
  v : @ssa.ValueId,
  region : Int32,
  seq : Int32,
) -> Unit {
  ctx.def_region[v.index] = region
  ctx.def_seq[v.index] = seq
}

///|
fn expr_new_region(ctx : ExprCtx) -> Int32 {
  let id = ctx.next_region
  ctx.next_region = id + 1
  id
}

///|
/// 単一出力 op の出力値を返す。`engine.mbt` の `op_output` は SIMD S1/S2 の
/// 整数 lane 命令（ExtractLane/ReplaceLane/Splat/Bitmask/AllTrue/AnyTrue）を
/// 扱わない（他パスの既存挙動を変えないためここで補う）。
fn expr_single_output(kind : @ssa.OpKind) -> @ssa.ValueId? {
  match kind {
    @ssa.ExtractLane(_, _, _, out)
    | @ssa.ReplaceLane(_, _, _, _, out)
    | @ssa.Splat(_, _, out)
    | @ssa.Bitmask(_, _, out)
    | @ssa.AllTrue(_, _, out)
    | @ssa.AnyTrue(_, out) => Some(out)
    _ => op_output(kind)
  }
}

///|
/// 非構造 op の出力値列。`LocalGet` は現在状態値の別名なので新規定義を返さない。
fn expr_op_outputs(kind : @ssa.OpKind) -> Array[@ssa.ValueId] {
  match kind {
    @ssa.Call(_, _, _, _, _, _, results) => results
    @ssa.CallIndirect(_, _, _, _, _, _, _, results) => results
    @ssa.LocalGet(_, _) => []
    _ =>
      match expr_single_output(kind) {
        Some(v) => [v]
        None => []
      }
  }
}

///|
/// 1 演算の入力参照と、生成コード上の実体化回数の重み。
/// `Drop` は lower が式を出さないため参照に数えない。`LocalGet` は入力なし。
/// `LocalTee` の値・`TableGet`/`TableSet` の index・`CallIndirect` の index は
/// lower が同じ式を 2 回使うため重み 2 とする（インライン化で複製しない）。
fn expr_record_op_uses(
  ctx : ExprCtx,
  kind : @ssa.OpKind,
  region : Int32,
  seq : Int32,
) -> Unit {
  match kind {
    @ssa.Drop(_) | @ssa.LocalGet(_, _) => return
    _ => ()
  }
  let inputs = op_inputs(kind)
  for i, v in inputs {
    let mut mult = 1
    match kind {
      @ssa.LocalTee(_, _, _) => if i == 0 { mult = 2 }
      @ssa.TableGet(_, _, _, _) | @ssa.TableSet(_, _, _, _) =>
        if i == 0 {
          mult = 2
        }
      @ssa.CallIndirect(_, _, _, _, _, _, _, _) =>
        if i == inputs.length() - 1 {
          mult = 2
        }
      _ => ()
    }
    expr_record_use(ctx, v, region, seq, mult)
  }
}

///|
/// Region を DFS で走査し、定義位置・使用（Region と順序・重み）・候補 op を集める。
fn expr_collect_region(
  ctx : ExprCtx,
  region : @ssa.Region,
  region_id : Int32,
  parent : Int32,
) -> Unit {
  ctx.region_parent[region_id] = parent
  for pv in region.param_values {
    expr_define(ctx, pv, region_id, 0)
  }
  let mut seq = 0
  for op in region.ops {
    seq = seq + 1
    match op.kind {
      @ssa.Block(entry, child, outs) => {
        let cid = expr_new_region(ctx)
        for v in entry {
          expr_record_use(ctx, v, cid, 0, 1)
        }
        expr_collect_region(ctx, child, cid, region_id)
        for v in outs {
          expr_define(ctx, v, region_id, seq)
        }
      }
      @ssa.Loop(entry, child, outs) => {
        let cid = expr_new_region(ctx)
        for v in entry {
          expr_record_use(ctx, v, cid, 0, 1)
        }
        expr_collect_region(ctx, child, cid, region_id)
        for v in outs {
          expr_define(ctx, v, region_id, seq)
        }
      }
      @ssa.If(cond, entry, then_region, else_region, outs) => {
        expr_record_use(ctx, cond, region_id, seq, 1)
        let tid = expr_new_region(ctx)
        let eid = expr_new_region(ctx)
        for v in entry {
          expr_record_use(ctx, v, tid, 0, 1)
          expr_record_use(ctx, v, eid, 0, 1)
        }
        expr_collect_region(ctx, then_region, tid, region_id)
        expr_collect_region(ctx, else_region, eid, region_id)
        for v in outs {
          expr_define(ctx, v, region_id, seq)
        }
      }
      @ssa.LegacyTry(entry, body, catches, _, outs) => {
        let bid = expr_new_region(ctx)
        for v in entry {
          expr_record_use(ctx, v, bid, 0, 1)
        }
        expr_collect_region(ctx, body, bid, region_id)
        for c in catches {
          let cid = expr_new_region(ctx)
          expr_collect_region(ctx, c.region, cid, region_id)
        }
        for v in outs {
          expr_define(ctx, v, region_id, seq)
        }
      }
      _ => {
        expr_record_op_uses(ctx, op.kind, region_id, seq)
        let outs = expr_op_outputs(op.kind)
        for v in outs {
          expr_define(ctx, v, region_id, seq)
        }
        if op.pos >= 0 && outs.length() > 0 {
          ctx.cands.push({ pos: op.pos, kind: op.kind, region: region_id, seq, })
        }
      }
    }
  }
  let tseq = seq + 1
  match region.term {
    @ssa.Yield(args)
    | @ssa.Return(args)
    | @ssa.Br(_, args)
    | @ssa.Throw(_, _, args) =>
      for v in args {
        expr_record_use(ctx, v, region_id, tseq, 1)
      }
    @ssa.BrTable(index, targets, args) => {
      let n = targets.length()
      if n > 1 {
        expr_record_use(ctx, index, region_id, tseq, n - 1)
      }
      let arg_mult = if n > 0 { n } else { 1 }
      for v in args {
        expr_record_use(ctx, v, region_id, tseq, arg_mult)
      }
    }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
}

///|
/// 浮動小数点スカラー Bin（NaN payload の自由度を持つ）。整数 SIMD の Bin は
/// 対象外（NaN なし・決定的）。
fn expr_bin_may_nan(op : @ssa.BinOp) -> Bool {
  match op {
    @ssa.F32Add
    | @ssa.F32Sub
    | @ssa.F32Mul
    | @ssa.F32Div
    | @ssa.F32Min
    | @ssa.F32Max
    | @ssa.F32Copysign
    | @ssa.F64Add
    | @ssa.F64Sub
    | @ssa.F64Mul
    | @ssa.F64Div
    | @ssa.F64Min
    | @ssa.F64Max
    | @ssa.F64Copysign => true
    _ => false
  }
}

///|
/// 浮動小数点スカラー Un（float 演算・float 生成変換・reinterpret を含む。
/// trunc は may_trap 側で先に分類する）。
fn expr_un_may_nan(op : @ssa.UnOp) -> Bool {
  match op {
    @ssa.F32Abs
    | @ssa.F32Neg
    | @ssa.F32Ceil
    | @ssa.F32Floor
    | @ssa.F32Trunc
    | @ssa.F32Nearest
    | @ssa.F32Sqrt
    | @ssa.F64Abs
    | @ssa.F64Neg
    | @ssa.F64Ceil
    | @ssa.F64Floor
    | @ssa.F64Trunc
    | @ssa.F64Nearest
    | @ssa.F64Sqrt
    | @ssa.F32ConvertI32S
    | @ssa.F32ConvertI32U
    | @ssa.F32ConvertI64S
    | @ssa.F32ConvertI64U
    | @ssa.F64ConvertI32S
    | @ssa.F64ConvertI32U
    | @ssa.F64ConvertI64S
    | @ssa.F64ConvertI64U
    | @ssa.F32DemoteF64
    | @ssa.F64PromoteF32
    | @ssa.I32ReinterpretF32
    | @ssa.I64ReinterpretF64
    | @ssa.F32ReinterpretI32
    | @ssa.F64ReinterpretI64 => true
    _ => false
  }
}

///|
/// `kind` が式復元の対象外なら理由（`expr:` を除く）を返す。None は候補。
fn expr_kind_reason(kind : @ssa.OpKind, values : Array[@ssa.SType]) -> String? {
  match kind {
    @ssa.Const(_, _) => None
    @ssa.Bin(op, _, _, _) =>
      if op.may_trap() {
        Some("trap")
      } else if expr_bin_may_nan(op) {
        Some("float-nan")
      } else {
        None
      }
    @ssa.Un(op, _, _) =>
      if op.may_trap() {
        Some("trap")
      } else if expr_un_may_nan(op) {
        Some("float-nan")
      } else {
        None
      }
    @ssa.Cmp(op, _, _, _) =>
      if cmpop_is_int(op) {
        None
      } else {
        Some("float-nan")
      }
    @ssa.Select(_, _, _, out) =>
      if out.index >= 0 && out.index < values.length() {
        match values[out.index] {
          @ssa.SType::F32 | @ssa.SType::F64 => Some("float-select")
          _ => None
        }
      } else {
        None
      }
    @ssa.ExtractLane(_, _, _, _)
    | @ssa.ReplaceLane(_, _, _, _, _)
    | @ssa.Splat(_, _, _)
    | @ssa.Bitmask(_, _, _)
    | @ssa.AllTrue(_, _, _)
    | @ssa.AnyTrue(_, _)
    | @ssa.V128Bitselect(_, _, _, _)
    | @ssa.I8x16Shuffle(_, _, _, _)
    | @ssa.V128Shift(_, _, _, _, _)
    | @ssa.V128Cmp(_, _, _, _)
    | @ssa.V128Narrow(_, _, _, _)
    | @ssa.V128Extend(_, _, _)
    | @ssa.V128ExtMul(_, _, _, _)
    | @ssa.V128ExtAddPairwise(_, _, _)
    | @ssa.V128Dot(_, _, _)
    | @ssa.RefIsNull(_, _)
    | @ssa.RefFunc(_, _) => None
    @ssa.F32x4Splat(_, _)
    | @ssa.F64x2Splat(_, _)
    | @ssa.F32x4ExtractLane(_, _, _)
    | @ssa.F64x2ExtractLane(_, _, _)
    | @ssa.F32x4ReplaceLane(_, _, _, _)
    | @ssa.F64x2ReplaceLane(_, _, _, _)
    | @ssa.F32x4Un(_, _, _)
    | @ssa.F64x2Un(_, _, _)
    | @ssa.F32x4Bin(_, _, _, _)
    | @ssa.F64x2Bin(_, _, _, _)
    | @ssa.F32x4Cmp(_, _, _, _)
    | @ssa.F64x2Cmp(_, _, _, _)
    | @ssa.V128Convert(_, _, _) => Some("float-nan")
    @ssa.Load(_, _, _, _)
    | @ssa.LoadLane(_, _, _, _, _, _)
    | @ssa.Store(_, _, _, _)
    | @ssa.StoreLane(_, _, _, _, _)
    | @ssa.MemorySize(_, _)
    | @ssa.MemoryGrow(_, _, _)
    | @ssa.MemoryInit(_, _, _, _, _)
    | @ssa.DataDrop(_)
    | @ssa.MemoryCopy(_, _, _, _, _)
    | @ssa.MemoryFill(_, _, _, _) => Some("memory")
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _)
    | @ssa.AtomicFence => Some("atomic")
    @ssa.GlobalGet(_, _, _) | @ssa.GlobalSet(_, _, _) => Some("global")
    @ssa.LocalGet(_, _) | @ssa.LocalSet(_, _) | @ssa.LocalTee(_, _, _) =>
      Some("state")
    @ssa.TableGet(_, _, _, _)
    | @ssa.TableSet(_, _, _, _)
    | @ssa.TableSize(_, _)
    | @ssa.TableGrow(_, _, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.ElemDrop(_) => Some("table")
    @ssa.Call(_, _, _, _, _, _, _)
    | @ssa.CallIndirect(_, _, _, _, _, _, _, _) => Some("call")
    @ssa.Drop(_) => Some("unsupported")
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _)
    | @ssa.BrIf(_, _, _) => Some("control")
  }
}

///|
/// 式をインライン化したときのノード数（オペランドの参照は別途加算）。
/// lower の生成形に合わせた抽象単位数: 基本演算 1、比較/RefIsNull/eqz/all_true/
/// any_true は `@rt.b2i(...)` ラッパで +1、Select は条件比較込みで +2。
fn expr_base_cost(kind : @ssa.OpKind) -> Int32 {
  match kind {
    @ssa.Un(op, _, _) =>
      match op {
        @ssa.I32Eqz | @ssa.I64Eqz => 2
        _ => 1
      }
    @ssa.Cmp(_, _, _, _) => 2
    @ssa.Select(_, _, _, _) => 3
    @ssa.AllTrue(_, _, _) | @ssa.AnyTrue(_, _) => 2
    @ssa.RefIsNull(_, _) => 2
    _ => 1
  }
}

///|
/// 式の深さに加えるラッパ段数（基本演算の深さ 1 に加算）。
fn expr_depth_extra(kind : @ssa.OpKind) -> Int32 {
  match kind {
    @ssa.Un(op, _, _) =>
      match op {
        @ssa.I32Eqz | @ssa.I64Eqz => 1
        _ => 0
      }
    @ssa.Cmp(_, _, _, _) => 1
    @ssa.Select(_, _, _, _) => 1
    @ssa.AllTrue(_, _, _) | @ssa.AnyTrue(_, _) => 1
    @ssa.RefIsNull(_, _) => 1
    _ => 0
  }
}

///|
fn expr_is_ancestor(ctx : ExprCtx, anc : Int32, region : Int32) -> Bool {
  let mut cur = region
  let mut steps = 0
  while cur >= 0 && steps < 100000 {
    if cur == anc {
      return true
    }
    cur = match ctx.region_parent.get(cur) {
      Some(p) => p
      None => -1
    }
    steps = steps + 1
  }
  false
}

///|
/// 値 `v` の定義が `(region, seq)` の位置を支配するか。
fn expr_dominates(
  ctx : ExprCtx,
  v : @ssa.ValueId,
  region : Int32,
  seq : Int32,
) -> Bool {
  match (ctx.def_region.get(v.index), ctx.def_seq.get(v.index)) {
    (Some(dr), Some(ds)) =>
      if dr == region {
        ds < seq
      } else {
        expr_is_ancestor(ctx, dr, region)
      }
    _ => false
  }
}

///|
/// 候補 1 個の判定。インライン化する場合は true を返し、コスト・深さを記録する。
fn expr_decide(ctx : ExprCtx, cand : ExprCand) -> Bool {
  let out = match expr_single_output(cand.kind) {
    Some(v) => v
    None => return false
  }
  // 使用回数（生成コード上の実体化回数の重み込み）。
  let uses = match ctx.uses.get(out.index) {
    Some(list) => list
    None => []
  }
  let mut use_count = 0
  let mut cross_region = false
  let mut not_after_def = false
  for u in uses {
    use_count = use_count + u.mult
    if u.region != cand.region {
      cross_region = true
    } else if u.seq <= cand.seq {
      not_after_def = true
    }
  }
  if use_count == 0 {
    // pure な未使用値は lower の DCE が落とす。インライン化の対象にしない。
    return false
  }
  // LICM が hoist する op は LICM を優先する。
  match ctx.hoist_excluded.get(cand.pos) {
    Some(true) => {
      expr_reject(ctx, "licm-hoisted")
      return false
    }
    _ => ()
  }
  // オペランドが利用可能（支配）か。循環・定義順違反もここで落ちる。
  let inputs = op_inputs(cand.kind)
  for v in inputs {
    if !expr_dominates(ctx, v, cand.region, cand.seq) {
      expr_reject(ctx, "not-dominating")
      return false
    }
  }
  if use_count != 1 {
    expr_reject(ctx, "multi-use")
    return false
  }
  if cross_region {
    expr_reject(ctx, "cross-region")
    return false
  }
  if not_after_def {
    expr_reject(ctx, "not-dominating")
    return false
  }
  // 式コストと深さ（オペランドがインライン化済みならその式を含める）。
  let mut cost = expr_base_cost(cand.kind)
  let mut max_depth = 0
  for v in inputs {
    let (c, d) = match
      (ctx.inline_cost.get(v.index), ctx.inline_depth.get(v.index)) {
      (Some(ic), Some(id)) => (ic, id)
      _ => (1, 1)
    }
    cost = cost + c
    if d > max_depth {
      max_depth = d
    }
  }
  let depth = 1 + expr_depth_extra(cand.kind) + max_depth
  if cost > expr_inline_node_limit() {
    expr_reject(ctx, "cost")
    return false
  }
  if depth > expr_inline_depth_limit() {
    expr_reject(ctx, "depth")
    return false
  }
  if ctx.total_nodes + cost > expr_inline_total_limit() {
    expr_reject(ctx, "budget")
    return false
  }
  ctx.inlines[out.index] = true
  ctx.inline_cost[out.index] = cost
  ctx.inline_depth[out.index] = depth
  ctx.total_nodes = ctx.total_nodes + cost
  ctx.applied = ctx.applied + 1
  true
}

///|
/// 式復元の計画を求める（IR は変更しない）。
///
/// `hoist_excluded` は LICM が hoist する op の `pos` 集合（LICM OFF なら空）。
/// `enable == false` のときは空の計画を返す（lower のコード生成は従来と完全一致）。
pub fn plan_expr(
  f : @ssa.Func,
  enable : Bool,
  hoist_excluded : Map[Int32, Bool],
) -> ExprPlan {
  if !enable {
    return { inlines: Map([]), applied: 0, rejected: [], }
  }
  let ctx : ExprCtx = {
    hoist_excluded,
    uses: Map([]),
    def_region: Map([]),
    def_seq: Map([]),
    region_parent: Map([]),
    next_region: 1,
    cands: [],
    inlines: Map([]),
    inline_cost: Map([]),
    inline_depth: Map([]),
    applied: 0,
    total_nodes: 0,
    rejected: Map([]),
  }
  // 関数引数は関数本体 Region (id 0) の入口で利用可能。
  for i = 0; i < f.params.length(); i = i + 1 {
    expr_define(ctx, { index: i, }, 0, -1)
  }
  expr_collect_region(ctx, f.body, 0, -1)
  for cand in ctx.cands {
    if expr_kind_reason(cand.kind, f.values) is Some(reason) {
      expr_reject(ctx, reason)
      continue
    }
    let _ = expr_decide(ctx, cand)
  }
  {
    inlines: ctx.inlines,
    applied: ctx.applied,
    rejected: rejected_list(ctx.rejected),
  }
}
