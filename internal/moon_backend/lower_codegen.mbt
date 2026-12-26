///|
/// SSI → MoonBit AST のコード生成（Phase 3: 構造化制御 / Phase 4: i32/i64 全算術）。
///
/// 生成する制御構造:
/// - `block`: `lbl~: { ... }`（分岐がラベルを使う場合のみラベルを付ける）
/// - `loop`: `lbl~: while true { ... }`（同上）
/// - `if`: `if cond != 0 { ... } else { ... }`（if ラベル分岐がある場合のみ
///   外側に `lbl~: { ... }` を付ける）
/// - `br` / `br_if` / `br_table`: 結果 slot（`rs_<pos>_<i>`, `lp_<label>_<i>`,
///   状態 slot `l_<idx>`）へのコピー + `break` / `continue` / `return`
///
/// slot 名は決定的:
/// - 状態 slot: `l_<local idx>`
/// - 構造 op の値結果 slot: `rs_<op pos>_<i>`
/// - labeled loop の値 param slot: `lp_<label index>_<i>`
/// - MoonBit ラベル: block `b<label>`, loop `l<label>`, if `i<label>`
///   （ラベル ID は関数内で一意。If は then/else 共有ラベル）。

///|
/// 結果 slot の宣言を作る（使う位置だけ）。
fn result_slot_binds(
  ctx : LowerCtx,
  results : Array[@ssa.SType],
  value_slots : Array[String],
) -> Array[@moon_ast.MBind] {
  let binds : Array[@moon_ast.MBind] = []
  for i, slot in value_slots {
    if slot != "" {
      let ty = results[i]
      binds.push({
        name: slot,
        ty: lower_type(ctx.fname, "structural result \{i}", ty),
        expr: @moon_ast.Lit(zero_lit(ctx.fname, "structural result \{i}", ty)),
      })
    }
  }
  binds
}

///|
/// 値の名前を `Var` として取り出す。未定義なら内部不整合として LowerError。
fn use_expr(
  ctx : LowerCtx,
  id : @ssa.ValueId,
  what : String,
) -> @moon_ast.MExpr raise LowerError {
  check_value_id(id, ctx.n_values, what)
  if !ctx.defined[id.index] {
    raise LowerError(
      "invalid SSA: value v_\{id.index} is used before its definition (\{what}) in \{ctx.fname}",
    )
  }
  // Phase 11: 式復元でインライン化した値は、名前参照ではなく定義時の式を返す。
  match ctx.inline_expr[id.index] {
    Some(expr) => expr
    None => @moon_ast.Var(ctx.value_name(id))
  }
}

///|
/// 値の let 定義を 1 つ出す。二重定義は LowerError。
fn emit_let(
  ctx : LowerCtx,
  out_stmts : Array[@moon_ast.MStmt],
  id : @ssa.ValueId,
  expr : @moon_ast.MExpr,
) -> Unit raise LowerError {
  if ctx.defined[id.index] {
    raise LowerError(
      "invalid SSA: value v_\{id.index} is defined more than once in \{ctx.fname}",
    )
  }
  ctx.defined[id.index] = true
  out_stmts.push(@moon_ast.Let(ctx.value_name(id), expr))
}

///|
/// Phase 11: 値の定義。式復元の計画でインライン化対象かつ使用される値なら
/// `let` を出さず、式を `inline_expr` に保持して使用箇所で展開する
/// （`defined` は立てる: 以降の use_expr が式を返す）。それ以外は通常の let。
fn define_value(
  ctx : LowerCtx,
  out_stmts : Array[@moon_ast.MStmt],
  id : @ssa.ValueId,
  expr : @moon_ast.MExpr,
) -> Unit raise LowerError {
  if ctx.needed[id.index] && ctx.expr_plan.inlines(id) {
    if ctx.defined[id.index] {
      raise LowerError(
        "invalid SSA: value v_\{id.index} is defined more than once in \{ctx.fname}",
      )
    }
    ctx.defined[id.index] = true
    ctx.inline_expr[id.index] = Some(expr)
  } else {
    emit_let(ctx, out_stmts, id, expr)
  }
}

///|
/// 多値結果（2 個以上）の呼び出し結果をタプル分解 let で束縛する。
/// 使用される結果だけを名前で受け、未使用は `_` にする。どれも未使用なら
/// 副作用・trap を残すため `let _ = expr` を出す。
fn emit_multi_result_let(
  ctx : LowerCtx,
  out_stmts : Array[@moon_ast.MStmt],
  results : Array[@ssa.ValueId],
  expr : @moon_ast.MExpr,
  what : String,
) -> Unit raise LowerError {
  let mut any_needed = false
  for id in results {
    check_value_id(id, ctx.n_values, what + " result")
    if ctx.defined[id.index] {
      raise LowerError(
        "invalid SSA: value v_\{id.index} is defined more than once in \{ctx.fname}",
      )
    }
    if ctx.needed[id.index] {
      any_needed = true
    }
  }
  for id in results {
    ctx.defined[id.index] = true
  }
  if !any_needed {
    out_stmts.push(@moon_ast.Let("_", expr))
    return
  }
  let sb = StringBuilder()
  sb.write_char('(')
  for i, id in results {
    if i > 0 {
      sb.write_string(", ")
    }
    if ctx.needed[id.index] {
      sb.write_string(ctx.value_name(id))
    } else {
      sb.write_char('_')
    }
  }
  sb.write_char(')')
  out_stmts.push(@moon_ast.Let(sb.to_string(), expr))
}

///|
fn emit_abort(out_stmts : Array[@moon_ast.MStmt]) -> Unit {
  out_stmts.push(
    @moon_ast.Expr(
      @moon_ast.Abort(@moon_ast.Lit(@moon_ast.MStr("wasm trap: unreachable"))),
    ),
  )
}

///|
/// 条件付き trap（`if cond { abort(msg) }`）を文として出す。Phase 7-indirect の
/// table 系 trap 検査で使う。既存 MStmt の `If` / `Expr` / `Abort` だけで表現し、
/// AST variant は追加しない。Printer は `if <cond> {\n  abort("<msg>")\n} else {\n}`。
fn emit_trap_if(
  out_stmts : Array[@moon_ast.MStmt],
  cond : @moon_ast.MExpr,
  msg : String,
) -> Unit {
  out_stmts.push(
    @moon_ast.If(
      cond,
      [@moon_ast.Expr(@moon_ast.Abort(@moon_ast.Lit(@moon_ast.MStr(msg))))],
      [],
    ),
  )
}

///|
/// 関数結果（`Func.results`）を返す文を出す。多値はタプル。
fn emit_return(
  ctx : LowerCtx,
  args : Array[@ssa.ValueId],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  let n = ctx.f.results.length()
  match n {
    0 => out_stmts.push(@moon_ast.Return(None))
    1 =>
      out_stmts.push(
        @moon_ast.Return(Some(use_expr(ctx, args[0], "return value"))),
      )
    _ => {
      let items : Array[@moon_ast.MExpr] = []
      for i = 0; i < n; i = i + 1 {
        items.push(use_expr(ctx, args[i], "return value \{i}"))
      }
      out_stmts.push(@moon_ast.Return(Some(@moon_ast.Tuple(items))))
    }
  }
}

///|
/// 出口（Yield / 分岐）で、Wasm 値結果を slot へコピーする。
///
/// ソースは SSA 値の不変な名前、出力先は互いに異なる slot 変数なので、
/// 単純な順序コピーで並列コピーと同じ意味になる（§4.4 の ParallelCopy）。
///
/// Phase 12c: 状態 slot（`l_<idx>`）へのコピーは行わない。可変 local の
/// 状態 slot は `LocalSet` / `LocalTee` の位置で即時に更新され、状態値は
/// そこから別名として読まれるだけなので、分岐・出口の時点で slot は常に
/// 「現在の状態値」を保持している。したがって分岐引数の状態部分を
/// slot へ書き戻すコピーは冗長（`l_i = v; l_i = v` の重複や、変更の無い
/// 状態の `l_i = v` を生んでいた）。分岐先の Loop 先頭は状態 param を
/// slot から読み（`bind_params` の `direct=false`）、Block/If は入口引数を
/// 値 param として束縛したうえで状態出力を slot から読む（`emit_out_reads`）
/// ため、どちらも slot の内容だけで意味が保存される。
fn emit_exit_copies(
  ctx : LowerCtx,
  value_slots : Array[String],
  args : Array[@ssa.ValueId],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  for i, slot in value_slots {
    if slot != "" {
      out_stmts.push(
        @moon_ast.Assign(
          @moon_ast.Var(slot),
          demand_i64_i64_operand(ctx, args[i], "exit value \{i}"),
        ),
      )
    }
  }
}

///|
/// 分岐先スタックからラベル ID を引く（近い方が優先）。
fn find_dest(
  ctx : LowerCtx,
  dests : Array[BranchDest],
  label : Int32,
) -> BranchDest raise LowerError {
  let mut i = dests.length() - 1
  while i >= 0 {
    let dest = dests[i]
    if dest.label == label {
      return dest
    }
    i = i - 1
  }
  raise LowerError(
    "invalid SSA: label L\{label} is not visible during lowering in \{ctx.fname}",
  )
}

///|
/// 分岐 1 個を「slot コピー + break/continue/return」へ lower する。
fn emit_branch(
  ctx : LowerCtx,
  dests : Array[BranchDest],
  target : @ssa.BranchTarget,
  args : Array[@ssa.ValueId],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  match target {
    @ssa.Function => emit_return(ctx, args, out_stmts)
    @ssa.Label(label) => {
      let dest = find_dest(ctx, dests, label.index)
      match dest.kind {
        KBlock | KIf => {
          emit_exit_copies(ctx, dest.value_slots, args, out_stmts)
          out_stmts.push(@moon_ast.Expr(@moon_ast.Break(dest.moon_label, None)))
        }
        KLoop => {
          emit_exit_copies(ctx, dest.value_slots, args, out_stmts)
          out_stmts.push(@moon_ast.Expr(@moon_ast.Continue(dest.moon_label)))
        }
      }
    }
  }
}

///|
fn branch_target_eq(a : @ssa.BranchTarget, b : @ssa.BranchTarget) -> Bool {
  match (a, b) {
    (@ssa.Function, @ssa.Function) => true
    (@ssa.Label(x), @ssa.Label(y)) => x.index == y.index
    _ => false
  }
}

///|
/// `br_table` を lower する。
/// - `ctx.enable_expr` が有効なときは重複ターゲットを束ねた `match` 文へ lower する。
/// - それ以外は平坦な `if (idx != k) {} else { branch }` 列 + default へ lower する。
/// IR の targets は「先頭が default、以降 index 0..n-2」。
fn emit_br_table(
  ctx : LowerCtx,
  dests : Array[BranchDest],
  index : @ssa.ValueId,
  targets : Array[@ssa.BranchTarget],
  args : Array[@ssa.ValueId],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  if targets.length() == 0 {
    raise LowerError("br_table requires at least one target (in \{ctx.fname})")
  }
  if ctx.enable_expr {
    let default_target = targets[0]
    let groups : Array[(@ssa.BranchTarget, Array[Int32])] = []
    let mut k = 1
    while k < targets.length() {
      let t = targets[k]
      if !branch_target_eq(t, default_target) {
        let mut found = false
        for g in groups {
          if branch_target_eq(g.0, t) {
            g.1.push(k - 1)
            found = true
            break
          }
        }
        if !found {
          groups.push((t, [k - 1]))
        }
      }
      k = k + 1
    }
    if groups.length() == 0 {
      if targets.length() > 1 {
        out_stmts.push(
          @moon_ast.Let("_", use_expr(ctx, index, "br_table index")),
        )
      }
      emit_branch(ctx, dests, default_target, args, out_stmts)
      return
    }
    let arms : Array[(Array[Int32], Array[@moon_ast.MStmt])] = []
    for g in groups {
      let arm_stmts : Array[@moon_ast.MStmt] = []
      emit_branch(ctx, dests, g.0, args, arm_stmts)
      arms.push((g.1, arm_stmts))
    }
    let default_stmts : Array[@moon_ast.MStmt] = []
    emit_branch(ctx, dests, default_target, args, default_stmts)
    out_stmts.push(
      @moon_ast.Match(
        use_expr(ctx, index, "br_table index"),
        arms,
        default_stmts,
      ),
    )
    return
  }
  let mut k = 1
  while k < targets.length() {
    let case_stmts : Array[@moon_ast.MStmt] = []
    emit_branch(ctx, dests, targets[k], args, case_stmts)
    let cond : @moon_ast.MExpr = @moon_ast.Bin(
      @moon_ast.Ne,
      use_expr(ctx, index, "br_table index"),
      @moon_ast.Lit(@moon_ast.MI32(k - 1)),
    )
    // Moon AST の比較は != のみ。一致時は else 側で分岐する（then は空）。
    out_stmts.push(@moon_ast.If(cond, [], case_stmts))
    k = k + 1
  }
  // どの case にも一致しなかった場合（負値・範囲外を含む）は default。
  emit_branch(ctx, dests, targets[0], args, out_stmts)
}

///|
/// 領域の終端を lower する（Block / If arm / 関数本体で共通の分岐系）。
fn lower_exit(
  ctx : LowerCtx,
  region : @ssa.Region,
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  match region.term {
    @ssa.Br(label, args) =>
      emit_branch(ctx, dests, @ssa.Label(label), args, out_stmts)
    @ssa.BrTable(index, targets, args) =>
      emit_br_table(ctx, dests, index, targets, args, out_stmts)
    @ssa.Return(args) => emit_return(ctx, args, out_stmts)
    @ssa.Throw(tag, payload_types, args) =>
      emit_throw(ctx, tag, payload_types, args, out_stmts)
    @ssa.Rethrow(label) =>
      out_stmts.push(
        @moon_ast.Raise(@moon_ast.Var("_eh_caught_" + label.index.to_string())),
      )
    @ssa.Unreachable => emit_abort(out_stmts)
    @ssa.Yield(_) =>
      raise LowerError(
        "invalid lower state: yield must be handled by the region kind (in \{ctx.fname})",
      )
  }
}

///|
/// 領域の値を文脈に応じて実体化する。
/// - `direct=true`: 領域入口で param を入口引数から束縛する（Block / If / inline Loop）
/// - `direct=false`: labeled loop の while 先頭で slot から束縛する
fn bind_params(
  ctx : LowerCtx,
  region : @ssa.Region,
  entry_args : Array[@ssa.ValueId],
  param_slots : Array[String],
  direct : Bool,
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  let vpc = region.value_param_count
  for i, pv in region.param_values {
    if !ctx.needed[pv.index] {
      continue
    }
    let expr : @moon_ast.MExpr = if i < vpc && !direct {
      @moon_ast.Var(param_slots[i])
    } else if i >= vpc && !direct {
      // labeled loop の状態 param は現在の状態 slot から読む。
      @moon_ast.Var(local_name(ctx.state_local(i - vpc)))
    } else if ctx.demand_i64_plan.narrows_i64(pv) {
      // Int slot を持つ可変 local の状態引数は Int として束縛する。
      demand_i64_operand(ctx, entry_args[i], "region param \{i}")
    } else {
      demand_i64_i64_operand(ctx, entry_args[i], "region param \{i}")
    }
    let name = ctx.value_name(pv)
    if ctx.defined[pv.index] {
      raise LowerError(
        "invalid SSA: region param v_\{pv.index} is defined more than once in \{ctx.fname}",
      )
    }
    ctx.defined[pv.index] = true
    out_stmts.push(@moon_ast.Let(name, expr))
  }
}

///|
/// 構造 op の出力（値結果 ++ 状態結果）を構築後に実体化する。
fn emit_out_reads(
  ctx : LowerCtx,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  let vrc = value_slots.length()
  for i, slot in value_slots {
    if slot != "" {
      emit_let(ctx, out_stmts, outs[i], @moon_ast.Var(slot))
    }
  }
  let n_state = ctx.state_types.length()
  for j = 0; j < n_state; j = j + 1 {
    let id = outs[vrc + j]
    if ctx.needed[id.index] {
      emit_let(
        ctx,
        out_stmts,
        id,
        @moon_ast.Var(local_name(ctx.state_local(j))),
      )
    }
  }
}

///|
/// 構造 op が後続へ抜けないのに出力値が使われていたら LowerError。
fn check_completion_outputs(
  ctx : LowerCtx,
  completes : Bool,
  outs : Array[@ssa.ValueId],
  what : String,
) -> Unit raise LowerError {
  if completes {
    return
  }
  for out in outs {
    if ctx.needed[out.index] {
      raise LowerError(
        "invalid SSA: \{what} value v_\{out.index} is used although the region cannot fall through (in \{ctx.fname})",
      )
    }
  }
}

///|
/// 値結果 slot 名の決定的な割り当て。
fn make_value_slots(
  ctx : LowerCtx,
  outs : Array[@ssa.ValueId],
  value_result_count : Int32,
  pos : Int32,
) -> Array[String] {
  let slots : Array[String] = []
  for i = 0; i < value_result_count; i = i + 1 {
    if ctx.needed[outs[i].index] {
      slots.push("rs_" + pos.to_string() + "_" + i.to_string())
    } else {
      slots.push("")
    }
  }
  slots
}

///|
/// ラベルが実際に分岐ターゲットとして使われているか。
fn label_is_used(ctx : LowerCtx, label : @ssa.LabelId) -> Bool {
  match ctx.label_used.get(label.index) {
    Some(_) => true
    None => false
  }
}

///|
/// Block op の lower。
fn lower_block_enter(
  ctx : LowerCtx,
  pos : Int32,
  entry_args : Array[@ssa.ValueId],
  child : @ssa.Region,
  outs : Array[@ssa.ValueId],
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
  work : Array[LowerWork],
) -> Unit raise LowerError {
  let vrc = child.value_result_count
  let completes = region_completes_cached(child, false, 0, ctx.completes_cache)
  check_completion_outputs(ctx, completes, outs, "block")
  let value_slots = make_value_slots(ctx, outs, vrc, pos)
  let binds = result_slot_binds(ctx, child.results, value_slots)
  if binds.length() > 0 {
    out_stmts.push(@moon_ast.LetMut(binds))
  }
  let label = match child.label {
    Some(label) => Some(label)
    None => None
  }
  let labeled = match label {
    Some(label) => label_is_used(ctx, label)
    None => false
  }
  let moon_label = match label {
    Some(label) => "b" + label.index.to_string()
    None => ""
  }
  let dests2 = dests.copy()
  match label {
    Some(label) =>
      if labeled {
        dests2.push({
          label: label.index,
          kind: KBlock,
          value_slots,
          moon_label,
        })
      }
    None => ()
  }
  let body : Array[@moon_ast.MStmt] = []
  bind_params(ctx, child, entry_args, [], true, body)
  work.push(
    LBlockFinish(
      child, outs, value_slots, dests2, body, out_stmts, labeled, moon_label, completes,
    ),
  )
  work.push(LRegion(child, dests2, body, 0))
}

///|
fn lower_block_finish(
  ctx : LowerCtx,
  child : @ssa.Region,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  body : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  labeled : Bool,
  moon_label : String,
  completes : Bool,
  body_completes : Bool,
) -> Bool raise LowerError {
  if body_completes {
    match child.term {
      @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, body)
      @ssa.Br(_, _)
      | @ssa.BrTable(_, _, _)
      | @ssa.Return(_)
      | @ssa.Throw(_, _, _)
      | @ssa.Rethrow(_)
      | @ssa.Unreachable => lower_exit(ctx, child, dests2, body)
    }
  }
  if labeled {
    out_stmts.push(@moon_ast.LabeledBlock(moon_label, body))
  } else {
    for stmt in body {
      out_stmts.push(stmt)
    }
  }
  if completes {
    emit_out_reads(ctx, outs, value_slots, out_stmts)
  }
  completes
}

///|
/// Loop op の lower。labeled なら `lbl~: while true`、未使用なら 1 回実行の
/// インライン展開（分岐が無いのでループは 1 回で抜ける）。
fn lower_loop_enter(
  ctx : LowerCtx,
  pos : Int32,
  entry_args : Array[@ssa.ValueId],
  child : @ssa.Region,
  outs : Array[@ssa.ValueId],
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
  work : Array[LowerWork],
) -> Unit raise LowerError {
  let vpc = child.value_param_count
  let vrc = child.value_result_count
  let completes = region_completes_cached(child, true, 0, ctx.completes_cache)
  check_completion_outputs(ctx, completes, outs, "loop")
  // Phase 10 LICM: ループ不変の純粋・非 trap 演算を Loop op の直前で 1 回だけ
  // lower し、ループ本体からは省く（lower_ops が hoist_skip を見る）。
  // hoist 対象は `plan_licm` が Loop op の pos ごとに計画した op のみで、
  // 入力は Loop op より前に定義済み（または先に hoist した値）のものに限る。
  // 文の位置は同じ制御位置なので、Loop に到達しない実行では実行されない。
  let hoist_positions = ctx.licm_plan.hoist_positions(pos)
  if hoist_positions.length() > 0 {
    let wanted : Map[Int32, Bool] = Map([])
    for hp in hoist_positions {
      wanted[hp] = true
    }
    for op in child.ops {
      match wanted.get(op.pos) {
        Some(true) => {
          ctx.hoist_skip[op.pos] = true
          let _ = lower_op(ctx, op, dests, out_stmts)
        }
        _ => ()
      }
    }
  }
  let value_slots = make_value_slots(ctx, outs, vrc, pos)
  let label = match child.label {
    Some(label) => Some(label)
    None => None
  }
  let labeled = match label {
    Some(label) => label_is_used(ctx, label)
    None => false
  }
  let body : Array[@moon_ast.MStmt] = []
  if labeled {
    let label_id = match label {
      Some(label) => label.index
      None => -1
    }
    let moon_label = "l" + label_id.to_string()
    // loop 値 param slot（continue で運搬）。
    let param_slots : Array[String] = []
    let lp_binds : Array[@moon_ast.MBind] = []
    for i = 0; i < vpc; i = i + 1 {
      if ctx.needed[child.param_values[i].index] {
        let slot = "lp_" + label_id.to_string() + "_" + i.to_string()
        param_slots.push(slot)
        let ty = child.params[i]
        lp_binds.push({
          name: slot,
          ty: lower_type(ctx.fname, "loop param \{i}", ty),
          expr: demand_i64_i64_operand(
            ctx,
            entry_args[i],
            "loop entry argument",
          ),
        })
      } else {
        param_slots.push("")
      }
    }
    if lp_binds.length() > 0 {
      out_stmts.push(@moon_ast.LetMut(lp_binds))
    }
    let rbinds = result_slot_binds(ctx, child.results, value_slots)
    if rbinds.length() > 0 {
      out_stmts.push(@moon_ast.LetMut(rbinds))
    }
    let dests2 = dests.copy()
    dests2.push({
      label: label_id,
      kind: KLoop,
      value_slots: param_slots,
      moon_label,
    })
    bind_params(ctx, child, entry_args, param_slots, false, body)
    work.push(
      LLoopFinish(
        pos, child, outs, value_slots, dests2, body, out_stmts, true, moon_label,
        completes,
      ),
    )
    work.push(LRegion(child, dests2, body, 0))
  } else {
    // 1 回だけ実行するインライン展開。param は入口引数から直接束縛する。
    let rbinds = result_slot_binds(ctx, child.results, value_slots)
    if rbinds.length() > 0 {
      out_stmts.push(@moon_ast.LetMut(rbinds))
    }
    bind_params(ctx, child, entry_args, [], true, body)
    work.push(
      LLoopFinish(
        pos, child, outs, value_slots, dests, body, out_stmts, false, "", completes,
      ),
    )
    work.push(LRegion(child, dests, body, 0))
  }
}

///|
fn lower_loop_finish(
  ctx : LowerCtx,
  pos : Int32,
  child : @ssa.Region,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  body : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  labeled : Bool,
  moon_label : String,
  completes : Bool,
  body_completes : Bool,
) -> Bool raise LowerError {
  if labeled {
    if body_completes {
      match child.term {
        @ssa.Yield(args) => {
          emit_exit_copies(ctx, value_slots, args, body)
          body.push(@moon_ast.Expr(@moon_ast.Break(moon_label, None)))
        }
        @ssa.Br(_, _)
        | @ssa.BrTable(_, _, _)
        | @ssa.Return(_)
        | @ssa.Throw(_, _, _)
        | @ssa.Rethrow(_)
        | @ssa.Unreachable => lower_exit(ctx, child, dests2, body)
      }
    }
    out_stmts.push(@moon_ast.LabeledWhile(moon_label, body))
  } else {
    if body_completes {
      match child.term {
        @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, body)
        @ssa.Br(_, _)
        | @ssa.BrTable(_, _, _)
        | @ssa.Return(_)
        | @ssa.Throw(_, _, _)
        | @ssa.Rethrow(_)
        | @ssa.Unreachable => lower_exit(ctx, child, dests2, body)
      }
    }
    for stmt in body {
      out_stmts.push(stmt)
    }
  }
  if completes {
    emit_out_reads(ctx, outs, value_slots, out_stmts)
    // Phase 12 (P10-6): ループ内 store をループ直後の 1 回に末尾化する。
    // 値は最終反復で書かれた値（Loop の値結果）をそのまま使い、アドレスは
    // ループ外の値か、ループ内 Const の再材料化で用意する。
    match ctx.loop_store_sink_plan.get(pos) {
      Some(entry) => {
        let addr_expr : @moon_ast.MExpr = match entry.addr_const {
          Some(lit) => @moon_ast.Lit(lower_const(lit))
          None =>
            match entry.addr_outer {
              Some(a) => use_expr(ctx, a, "loop store sink address")
              None =>
                raise LowerError(
                  "loop store sink plan has neither address constant nor outer value in \{ctx.fname}",
                )
            }
        }
        let val_expr = use_expr(ctx, entry.value_out, "loop store sink value")
        out_stmts.push(
          @moon_ast.Expr(
            @moon_ast.MemStore(
              lower_store_kind(entry.kind),
              lower_memarg_plan(
                entry.memarg,
                ctx.memory_plan.get(entry.store_pos),
                ctx.fast_memory,
              ),
              addr_expr,
              val_expr,
            ),
          ),
        )
      }
      None => ()
    }
  }
  completes
}

///|
/// 値返し if 式の 1 腕が純粋な単一式として表現可能なら式を返す。
fn if_arm_pure_expr(
  ctx : LowerCtx,
  region : @ssa.Region,
  entry_args : Array[@ssa.ValueId],
  what : String,
) -> @moon_ast.MExpr? raise LowerError {
  if region.value_param_count != 0 {
    return None
  }
  let yield_id = match region.term {
    @ssa.Yield(args) => if args.length() >= 1 { args[0] } else { return None }
    _ => return None
  }
  if region.ops.length() == 0 {
    for i, pv in region.param_values {
      if pv.index == yield_id.index {
        return Some(use_expr(ctx, entry_args[i], what))
      }
    }
    return Some(use_expr(ctx, yield_id, what))
  }
  if region.ops.length() == 1 {
    match region.ops[0].kind {
      @ssa.Const(lit, out) =>
        if out.index == yield_id.index {
          return Some(@moon_ast.Lit(lower_const(lit)))
        }
      _ => ()
    }
  }
  None
}

///|
/// If op の lower。then/else は同一ラベルを共有する（Wasm の if は 1 ラベル）。
/// 分岐が if ラベルを使う場合だけ外側に `i<label>~: { ... }` を付ける。
fn lower_if_enter(
  ctx : LowerCtx,
  pos : Int32,
  cond : @ssa.ValueId,
  entry_args : Array[@ssa.ValueId],
  then_region : @ssa.Region,
  else_region : @ssa.Region,
  outs : Array[@ssa.ValueId],
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
  work : Array[LowerWork],
) -> Unit raise LowerError {
  let vrc = then_region.value_result_count
  let then_completes = region_completes_cached(
    then_region,
    false,
    0,
    ctx.completes_cache,
  )
  let else_completes = region_completes_cached(
    else_region,
    false,
    1,
    ctx.completes_cache,
  )
  let completes = then_completes || else_completes
  check_completion_outputs(ctx, completes, outs, "if")
  let then_used = match then_region.label {
    Some(label) => label_is_used(ctx, label)
    None => false
  }
  let else_used = match else_region.label {
    Some(label) => label_is_used(ctx, label)
    None => false
  }
  let wrapper_used = then_used || else_used
  if ctx.enable_expr && !wrapper_used && vrc == 1 && ctx.needed[outs[0].index] {
    match
      (
        if_arm_pure_expr(ctx, then_region, entry_args, "if then expr"),
        if_arm_pure_expr(ctx, else_region, entry_args, "if else expr"),
      ) {
      (Some(t_expr), Some(e_expr)) => {
        let cond_expr : @moon_ast.MExpr = @moon_ast.Bin(
          @moon_ast.Ne,
          use_expr(ctx, cond, "if cond"),
          @moon_ast.Lit(@moon_ast.MI32(0)),
        )
        define_value(
          ctx,
          out_stmts,
          outs[0],
          @moon_ast.If(cond_expr, t_expr, e_expr),
        )
        let n_state = ctx.state_types.length()
        for j = 0; j < n_state; j = j + 1 {
          let id = outs[1 + j]
          if ctx.needed[id.index] {
            emit_let(
              ctx,
              out_stmts,
              id,
              @moon_ast.Var(local_name(ctx.state_local(j))),
            )
          }
        }
        return
      }
      _ => ()
    }
  }
  let value_slots = make_value_slots(ctx, outs, vrc, pos)
  let rbinds = result_slot_binds(ctx, then_region.results, value_slots)
  if rbinds.length() > 0 {
    out_stmts.push(@moon_ast.LetMut(rbinds))
  }
  let wrapper_label : String = if then_used {
    match then_region.label {
      Some(label) => "i" + label.index.to_string()
      None => ""
    }
  } else {
    match else_region.label {
      Some(label) => "i" + label.index.to_string()
      None => ""
    }
  }
  let dests2 = dests.copy()
  if then_used {
    match then_region.label {
      Some(label) =>
        dests2.push({
          label: label.index,
          kind: KIf,
          value_slots,
          moon_label: wrapper_label,
        })
      None => ()
    }
  }
  if else_used {
    let duplicate = match (then_region.label, else_region.label) {
      (Some(a), Some(b)) => a.index == b.index
      _ => false
    }
    if !duplicate {
      match else_region.label {
        Some(label) =>
          dests2.push({
            label: label.index,
            kind: KIf,
            value_slots,
            moon_label: wrapper_label,
          })
        None => ()
      }
    }
  }
  let then_stmts : Array[@moon_ast.MStmt] = []
  bind_params(ctx, then_region, entry_args, [], true, then_stmts)
  work.push(
    LIfThenFinish(
      cond, entry_args, then_region, else_region, outs, value_slots, dests2, then_stmts,
      out_stmts, wrapper_used, wrapper_label, completes,
    ),
  )
  work.push(LRegion(then_region, dests2, then_stmts, 0))
}

///|
fn lower_if_then_finish(
  ctx : LowerCtx,
  cond : @ssa.ValueId,
  entry_args : Array[@ssa.ValueId],
  then_region : @ssa.Region,
  else_region : @ssa.Region,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  then_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  wrapper_used : Bool,
  wrapper_label : String,
  completes : Bool,
  then_completes : Bool,
  work : Array[LowerWork],
) -> Unit raise LowerError {
  if then_completes {
    match then_region.term {
      @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, then_stmts)
      @ssa.Br(_, _)
      | @ssa.BrTable(_, _, _)
      | @ssa.Return(_)
      | @ssa.Throw(_, _, _)
      | @ssa.Rethrow(_)
      | @ssa.Unreachable => lower_exit(ctx, then_region, dests2, then_stmts)
    }
  }
  let else_stmts : Array[@moon_ast.MStmt] = []
  bind_params(ctx, else_region, entry_args, [], true, else_stmts)
  work.push(
    LIfElseFinish(
      cond, else_region, outs, value_slots, dests2, then_stmts, else_stmts, out_stmts,
      wrapper_used, wrapper_label, completes,
    ),
  )
  work.push(LRegion(else_region, dests2, else_stmts, 0))
}

///|
fn lower_if_else_finish(
  ctx : LowerCtx,
  cond : @ssa.ValueId,
  else_region : @ssa.Region,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  then_stmts : Array[@moon_ast.MStmt],
  else_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  wrapper_used : Bool,
  wrapper_label : String,
  completes : Bool,
  else_completes : Bool,
) -> Bool raise LowerError {
  if else_completes {
    match else_region.term {
      @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, else_stmts)
      @ssa.Br(_, _)
      | @ssa.BrTable(_, _, _)
      | @ssa.Return(_)
      | @ssa.Throw(_, _, _)
      | @ssa.Rethrow(_)
      | @ssa.Unreachable => lower_exit(ctx, else_region, dests2, else_stmts)
    }
  }
  let cond_expr : @moon_ast.MExpr = @moon_ast.Bin(
    @moon_ast.Ne,
    use_expr(ctx, cond, "if cond"),
    @moon_ast.Lit(@moon_ast.MI32(0)),
  )
  let if_stmt : @moon_ast.MStmt = @moon_ast.If(
    cond_expr, then_stmts, else_stmts,
  )
  if wrapper_used {
    out_stmts.push(@moon_ast.LabeledBlock(wrapper_label, [if_stmt]))
  } else {
    out_stmts.push(if_stmt)
  }
  if completes {
    emit_out_reads(ctx, outs, value_slots, out_stmts)
  }
  completes
}

///|
/// Phase 8: atomic 命令の実効アドレス式。既存の `MemLoad`/`MemStore` と同じく
/// `@rt.mem_addr(addr, offset)` を常に経由する（offset 0 でも省略しない。
/// `offset` は u32 ビット保持の Int32 をそのまま `MI32` リテラルにして
/// Legacy と同じ符号付き十進へ描画する）。
fn atomic_mem_addr_expr(
  memarg : @ssa.MemArg,
  addr : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("@rt.mem_addr"), [
    addr,
    @moon_ast.Lit(@moon_ast.MI32(memarg.offset)),
  ])
}

///|
/// Phase 8: `rt.mem.<method>(args...)` のメソッド呼び出し式。
fn atomic_mem_call(
  method_name : String,
  args : Array[@moon_ast.MExpr],
) -> @moon_ast.MExpr {
  @moon_ast.MethodCall(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    method_name,
    args,
  )
}

///|
/// Phase 8: i64 → Int の切り詰め（Legacy `emit_atomic_*` の `to_int()`）。
fn atomic_to_int(expr : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.MethodCall(expr, "to_int", [])
}

///|
/// Phase 8: Int → i64 の拡張（Legacy `emit_atomic_rmw` / `emit_atomic_cmpxchg`
/// の `to_int64()`）。
fn atomic_to_int64(expr : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.MethodCall(expr, "to_int64", [])
}

///|
/// Phase 8: atomic load/rmw/cmpxchg/wait/notify の結果を、使用時は `let v_N =`、
/// 未使用時も trap・sync 効果を残すため `let _ =` で束縛する（DCE 不可）。
fn emit_atomic_result(
  ctx : LowerCtx,
  out_stmts : Array[@moon_ast.MStmt],
  out : @ssa.ValueId,
  expr : @moon_ast.MExpr,
) -> Unit raise LowerError {
  if ctx.needed[out.index] {
    emit_let(ctx, out_stmts, out, expr)
  } else {
    out_stmts.push(@moon_ast.Let("_", expr))
  }
}

///|
/// Phase 19 (B): i64 demanded-bits。狭めた i64 値は Int として出力済みなので
/// そのまま参照し、狭めていない i64 値は `.to_int()` で下位 32bit を取る。
fn demand_i64_operand(
  ctx : LowerCtx,
  v : @ssa.ValueId,
  what : String,
) -> @moon_ast.MExpr raise LowerError {
  if ctx.demand_i64_plan.narrows_i64(v) {
    use_expr(ctx, v, what)
  } else {
    @moon_ast.MethodCall(use_expr(ctx, v, what), "to_int", [])
  }
}

///|
/// Phase 20 (B): 狭めた i64 値を「下位 32bit だけが観測される i64 文脈」へ渡す。
/// Int は下位 32bit を保持しているので、`.to_int64()` の符号拡張で i64 に戻す。
/// 上位 bit が観測される文脈では需要解析が full を伝播するため、ここへは
/// 狭めた値が来ない（来たら解析の不変条件違反）。
fn demand_i64_i64_operand(
  ctx : LowerCtx,
  v : @ssa.ValueId,
  what : String,
) -> @moon_ast.MExpr raise LowerError {
  if ctx.demand_i64_plan.narrows_i64(v) {
    @moon_ast.MethodCall(use_expr(ctx, v, what), "to_int64", [])
  } else {
    use_expr(ctx, v, what)
  }
}

///|
/// Phase 19 (B): 狭めた i64 二項演算の下位 32bit を Int 式で計算する。
/// add/sub/mul/and/or/xor は mod 2^32 で下位 32bit が保存されるので同じ
/// Int 演算へ写す。定数 shl は s<32 なら Int の shl、s>=32 は下位 32bit が
/// 0 になる（入力の評価は `a & 0` で残す）。
fn demand_i64_bin_expr(
  ctx : LowerCtx,
  binop : @ssa.BinOp,
  lhs : @ssa.ValueId,
  rhs : @ssa.ValueId,
) -> @moon_ast.MExpr raise LowerError {
  match binop {
    @ssa.I64Add =>
      lower_bin_expr(
        @ssa.I32Add,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64Sub =>
      lower_bin_expr(
        @ssa.I32Sub,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64Mul =>
      lower_bin_expr(
        @ssa.I32Mul,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64And =>
      lower_bin_expr(
        @ssa.I32And,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64Or =>
      lower_bin_expr(
        @ssa.I32Or,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64Xor =>
      lower_bin_expr(
        @ssa.I32Xor,
        demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
        demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
      )
    @ssa.I64Shl =>
      match ctx.demand_i64_plan.def_of(rhs) {
        Some(op) =>
          match op.kind {
            @ssa.Const(@ssa.I64(c), _) => {
              let s = c.to_int() & 63
              if s == 0 {
                demand_i64_operand(ctx, lhs, "demand-i64 lhs")
              } else if s < 32 {
                lower_bin_expr(
                  @ssa.I32Shl,
                  demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
                  @moon_ast.Lit(@moon_ast.MI32(s)),
                )
              } else {
                @moon_ast.Bin(
                  @moon_ast.And,
                  demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
                  @moon_ast.Lit(@moon_ast.MI32(0)),
                )
              }
            }
            _ =>
              // 範囲解析がシフト量を 0..31 と証明した動的 shl。i32 シフトの
              // 下位 32bit は i64.shl の下位 32bit と一致する。
              lower_bin_expr(
                @ssa.I32Shl,
                demand_i64_operand(ctx, lhs, "demand-i64 lhs"),
                demand_i64_operand(ctx, rhs, "demand-i64 rhs"),
              )
          }
        None =>
          raise LowerError(
            "internal demand-i64: missing i64.shl amount in \{ctx.fname}",
          )
      }
    @ssa.I64ShrS | @ssa.I64ShrU | @ssa.I64Rotl | @ssa.I64Rotr =>
      match ctx.demand_i64_plan.def_of(rhs) {
        Some(op) =>
          match op.kind {
            @ssa.Const(@ssa.I64(c), _) =>
              if (c.to_int() & 63) == 0 {
                demand_i64_operand(ctx, lhs, "demand-i64 lhs")
              } else {
                raise LowerError(
                  "internal demand-i64: non-zero shift was narrowed in \{ctx.fname}",
                )
              }
            _ =>
              raise LowerError(
                "internal demand-i64: non-constant shift was narrowed in \{ctx.fname}",
              )
          }
        None =>
          raise LowerError(
            "internal demand-i64: missing shift amount in \{ctx.fname}",
          )
      }
    _ =>
      raise LowerError(
        "internal demand-i64: unsupported i64 bin was not narrowed in \{ctx.fname}",
      )
  }
}

///|
/// 1 演算を lower する。戻り値は「後続へ抜けるか」。
fn lower_op(
  ctx : LowerCtx,
  op : @ssa.Op,
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
) -> Bool raise LowerError {
  match op.kind {
    @ssa.Const(lit, out) => {
      if ctx.demand_i64_plan.elides_i64(out) {
        // 狭めた i64.shl の定数シフト量。定数は shl の式へ直接埋め込んだ。
        return true
      }
      if ctx.demand_i64_plan.narrows_i64(out) {
        if ctx.needed[out.index] {
          let c = match lit {
            @ssa.I64(c) => c
            _ =>
              raise LowerError(
                "internal demand-i64: narrowed const is not i64 in \{ctx.fname}",
              )
          }
          define_value(
            ctx,
            out_stmts,
            out,
            @moon_ast.Lit(@moon_ast.MI32(c.to_int())),
          )
        }
        return true
      }
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = if op.pos < 0 {
          // 合成ゼロ初期化（可変 local は slot に吸収済み、不変 local は定数）。
          if ctx.init_local[out.index] >= 0 {
            @moon_ast.Var(local_name(ctx.init_local[out.index]))
          } else {
            @moon_ast.Lit(lower_const(lit))
          }
        } else {
          @moon_ast.Lit(lower_const(lit))
        }
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.Bin(binop, lhs, rhs, out) => {
      if ctx.demand_i64_plan.narrows_i64(out) {
        // 下位 32bit だけが需要される純粋・非 trap の i64 演算。元の位置で
        // Int として 1 回だけ評価する（評価順序と複数 use の共有を保つ）。
        if ctx.needed[out.index] {
          define_value(
            ctx,
            out_stmts,
            out,
            demand_i64_bin_expr(ctx, binop, lhs, rhs),
          )
        }
        return true
      }
      let keep = bin_may_trap(binop) || ctx.needed[out.index]
      if keep {
        let expr = lower_bin_expr(
          binop,
          demand_i64_i64_operand(ctx, lhs, "bin lhs"),
          demand_i64_i64_operand(ctx, rhs, "bin rhs"),
        )
        if ctx.needed[out.index] {
          define_value(ctx, out_stmts, out, expr)
        } else {
          // 効果（trap）だけを残す。未使用値の警告を出さないため `let _ =`。
          out_stmts.push(@moon_ast.Let("_", expr))
        }
      }
      true
    }
    // Phase 4/6: 単項（計数・eqz・幅変換・符号拡張・float 演算・変換）。
    // - trap しない純粋演算は、結果が使われる場合だけ let を出す
    //   （未使用なら式ごと落とす = §8.5 の DCE）。
    // - Phase 6 の trunc 変換（`UnOp::may_trap`）は、結果が未使用でも
    //   trap を消さないため文を残す（Bin の div/rem と同じ規則）。
    // - eqz は Bool を返すため、i32 値として `@rt.b2i(...)` で 0/1 にする
    //   （Legacy と同じ）。
    @ssa.Un(unop, input, out) => {
      if ctx.demand_i64_plan.narrows_i64(out) {
        // i64.extend_i32_s/u の下位 32bit は入力 i32 のビット列そのもの。
        // extend8_s/16_s は i32 の符号拡張、extend32_s は恒等。
        if ctx.needed[out.index] {
          let expr : @moon_ast.MExpr = match unop {
            @ssa.I64ExtendI32S | @ssa.I64ExtendI32U =>
              use_expr(ctx, input, "demand-i64 extend input")
            @ssa.I64Extend8S =>
              lower_un_expr(
                @ssa.I32Extend8S,
                demand_i64_operand(ctx, input, "demand-i64 extend8_s input"),
              )
            @ssa.I64Extend16S =>
              lower_un_expr(
                @ssa.I32Extend16S,
                demand_i64_operand(ctx, input, "demand-i64 extend16_s input"),
              )
            @ssa.I64Extend32S =>
              demand_i64_operand(ctx, input, "demand-i64 extend32_s input")
            _ =>
              raise LowerError(
                "internal demand-i64: unsupported un was narrowed in \{ctx.fname}",
              )
          }
          define_value(ctx, out_stmts, out, expr)
        }
        return true
      }
      if unop == @ssa.I32WrapI64 && ctx.demand_i64_plan.narrows_wrap(out) {
        // 入力は Int として定義済みなので wrap は恒等。
        if ctx.needed[out.index] {
          define_value(
            ctx,
            out_stmts,
            out,
            use_expr(ctx, input, "demand-i64 wrap input"),
          )
        }
        return true
      }
      let keep = un_may_trap(unop) || ctx.needed[out.index]
      if keep {
        let raw = lower_un_expr(
          unop,
          demand_i64_i64_operand(ctx, input, "un input"),
        )
        let expr : @moon_ast.MExpr = if un_result_is_bool(unop) {
          rt_call("@rt.b2i", [raw])
        } else {
          raw
        }
        if ctx.needed[out.index] {
          define_value(ctx, out_stmts, out, expr)
        } else {
          // 効果（trap）だけを残す。未使用値の警告を出さないため `let _ =`。
          out_stmts.push(@moon_ast.Let("_", expr))
        }
      }
      true
    }
    // Phase 4/6: 比較（結果は i32 0/1）。Bool 式を `@rt.b2i(...)` で i32 化する。
    // float 比較も同じ経路（IEEE 準拠の Bool をそのまま使う）。
    @ssa.Cmp(cmpop, lhs, rhs, out) => {
      if ctx.needed[out.index] {
        let cmp_expr = lower_cmp_expr(
          cmpop,
          use_expr(ctx, lhs, "cmp lhs"),
          use_expr(ctx, rhs, "cmp rhs"),
        )
        define_value(ctx, out_stmts, out, rt_call("@rt.b2i", [cmp_expr]))
      }
      true
    }
    @ssa.LocalGet(idx, out) => {
      // valid IR では out は現在の状態値の別名で、既に名前がある場合は
      // 何も出さない。合成 init 値（slot 吸収）のときだけ slot から読む。
      if ctx.needed[out.index] && !ctx.defined[out.index] {
        emit_let(ctx, out_stmts, out, @moon_ast.Var(local_name(idx)))
      }
      true
    }
    @ssa.LocalSet(idx, value) => {
      if ctx.slot_read[idx] {
        let expr = if ctx.demand_i64_plan.narrows_state_local(idx) {
          demand_i64_operand(ctx, value, "local.set value")
        } else {
          demand_i64_i64_operand(ctx, value, "local.set value")
        }
        out_stmts.push(@moon_ast.Assign(@moon_ast.Var(local_name(idx)), expr))
      }
      true
    }
    @ssa.LocalTee(idx, value, out) => {
      if ctx.slot_read[idx] {
        let expr = if ctx.demand_i64_plan.narrows_state_local(idx) {
          demand_i64_operand(ctx, value, "local.tee value")
        } else {
          demand_i64_i64_operand(ctx, value, "local.tee value")
        }
        out_stmts.push(@moon_ast.Assign(@moon_ast.Var(local_name(idx)), expr))
      }
      if ctx.needed[out.index] && !ctx.defined[out.index] {
        if ctx.demand_i64_plan.narrows_i64(out) {
          emit_let(
            ctx,
            out_stmts,
            out,
            demand_i64_operand(ctx, value, "local.tee result"),
          )
        } else {
          emit_let(
            ctx,
            out_stmts,
            out,
            demand_i64_i64_operand(ctx, value, "local.tee result"),
          )
        }
      }
      true
    }
    @ssa.Select(cond, then_v, else_v, out) =>
      if ctx.needed[out.index] {
        let narrowed = ctx.demand_i64_plan.narrows_i64(out)
        let then_expr = if narrowed {
          demand_i64_operand(ctx, then_v, "select then value")
        } else {
          use_expr(ctx, then_v, "select then value")
        }
        let else_expr = if narrowed {
          demand_i64_operand(ctx, else_v, "select else value")
        } else {
          use_expr(ctx, else_v, "select else value")
        }
        let expr : @moon_ast.MExpr = @moon_ast.If(
          @moon_ast.Bin(
            @moon_ast.Ne,
            use_expr(ctx, cond, "select condition"),
            @moon_ast.Lit(@moon_ast.MI32(0)),
          ),
          then_expr,
          else_expr,
        )
        define_value(ctx, out_stmts, out, expr)
        true
      } else {
        true
      }
    @ssa.Drop(_) => true
    // Phase 7-global: 定義 global の get / set を 1:1 で lower する。
    // - get は `let v_N = rt.g_<gidx>`。結果が未使用なら式ごと落とす
    //   （DCE 可。分析側で needed が立たない）。
    // - set は `rt.g_<gidx> = <value>` の代入文。副作用（writes_global）を
    //   持つため未使用でも削除せず、ops 配列順のまま出力する（並べ替えない）。
    // - 型は op の `ty`（検証済み）を `MType` へ写す。v128 は `V128`。
    @ssa.GlobalGet(gidx, ty, out) => {
      if ctx.needed[out.index] {
        let mty = lower_type(ctx.fname, "global.get result", ty)
        emit_let(ctx, out_stmts, out, @moon_ast.GlobalGet(gidx, mty))
      }
      true
    }
    @ssa.GlobalSet(gidx, ty, val) => {
      let mty = lower_type(ctx.fname, "global.set value", ty)
      out_stmts.push(
        @moon_ast.GlobalSet(gidx, mty, use_expr(ctx, val, "global.set value")),
      )
      true
    }
    // SIMD S1/S2: `@simd.<shape>_extract_lane_(s|u)(v, lane)` を i32/i64 の
    // ビット表現へ再解釈する。純粋演算なので未使用なら値を落とす
    // （入力も要求しない）。
    @ssa.ExtractLane(kind, lane, input, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.SimdExtract(
          lower_extract_kind(kind),
          use_expr(ctx, input, "\{v128_extract_mnemonic(kind)} input"),
          lane,
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S2: replace_lane は v128 とスカラーから新しい v128 を作る。
    @ssa.ReplaceLane(kind, lane, vec, scalar, out) => {
      if ctx.needed[out.index] {
        let name = v128_lane_kind_name(kind) + ".replace_lane"
        let expr : @moon_ast.MExpr = @moon_ast.SimdReplace(
          lower_lane_kind(kind),
          use_expr(ctx, vec, "\{name} vector"),
          use_expr(ctx, scalar, "\{name} scalar"),
          lane,
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S2: splat はスカラーを全 lane へ複製する。
    @ssa.Splat(kind, scalar, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.SimdSplat(
          lower_lane_kind(kind),
          use_expr(ctx, scalar, "\{v128_lane_kind_name(kind)}.splat scalar"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S2: bitmask は Int32 をそのまま i32 として返す。
    @ssa.Bitmask(kind, input, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.SimdBitmask(
          lower_lane_kind(kind),
          use_expr(ctx, input, "\{v128_lane_kind_name(kind)}.bitmask input"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S2: all_true / any_true は Bool を返すため、既存の Bool→i32 経路
    // `@rt.b2i(...)` で i32 0/1 にする（eqz / Cmp と同じ）。
    @ssa.AllTrue(kind, input, out) => {
      if ctx.needed[out.index] {
        let raw : @moon_ast.MExpr = @moon_ast.SimdAllTrue(
          lower_lane_kind(kind),
          use_expr(ctx, input, "\{v128_lane_kind_name(kind)}.all_true input"),
        )
        define_value(ctx, out_stmts, out, rt_call("@rt.b2i", [raw]))
      }
      true
    }
    @ssa.AnyTrue(input, out) => {
      if ctx.needed[out.index] {
        let raw : @moon_ast.MExpr = @moon_ast.SimdAnyTrue(
          use_expr(ctx, input, "v128.any_true input"),
        )
        define_value(ctx, out_stmts, out, rt_call("@rt.b2i", [raw]))
      }
      true
    }
    // SIMD S4a: v128.bitselect は 3 入力（a, b, mask）を Wasm のスタック順の
    // まま AST へ写す。生成式 `@simd.v128_bitselect(a, b, mask)` の意味は
    // `(a & mask) | (b & ~mask)`（実 API の実装で確認済み）。
    @ssa.V128Bitselect(a, b, mask, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.SimdBitselect(
          use_expr(ctx, a, "v128.bitselect a"),
          use_expr(ctx, b, "v128.bitselect b"),
          use_expr(ctx, mask, "v128.bitselect mask"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S4a: i8x16.shuffle は 16 lane 即値（0..31）と 2 入力を保持し、
    // `@simd.i8x16_shuffle(a, b, i0, ..., i15)` を出す。lane は lower の
    // 検証済み配列をコピーして AST へ渡す（IR 側の配列変更の影響を受けない）。
    @ssa.I8x16Shuffle(lanes, a, b, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.SimdShuffle(
          lanes.copy(),
          use_expr(ctx, a, "i8x16.shuffle a"),
          use_expr(ctx, b, "i8x16.shuffle b"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S4b/S4d/S4e: ベクタ shift。vec（V128）と shift（i32）を Wasm の
    // スタック順 vec → shift で AST へ写す。shape（i8x16/i16x8/i32x4/i64x2）は
    // AST の形状付きノードで表し、`@simd.i8x16_*` / `@simd.i16x8_*` /
    // `@simd.i32x4_*` / `@simd.i64x2_*` の生成形を確定する。シフト量の mod は
    // MoonBit simd ライブラリ実装（i8x16 は `shift & 7`、i16x8 は `shift & 15`、
    // i32x4 は `shift & 31`、i64x2 は `shift & 63`）が行うため、i32 値をその
    // まま第 2 引数に渡す。純粋演算なので未使用なら式ごと落とす（入力も要求
    // しない）。
    @ssa.V128Shift(shape, kind, shift, vec, out) => {
      if ctx.needed[out.index] {
        let name = shape.mnemonic(kind)
        let expr : @moon_ast.MExpr = lower_v128_shift_expr(
          shape,
          kind,
          use_expr(ctx, vec, "\{name} vector"),
          use_expr(ctx, shift, "\{name} shift"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S4c: v128 整数比較。Wasm のスタック順 a → b のまま
    // `@moon_ast.SimdCmp` へ写し、結果は V128 の lane マスクのまま束縛する
    // （Bool や i32 への変換はしない）。pure なので未使用なら式ごと落とす。
    @ssa.V128Cmp(kind, a, b, out) => {
      if ctx.needed[out.index] {
        let name = kind.name()
        let expr : @moon_ast.MExpr = lower_v128_cmp_expr(
          kind,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot。
    // すべて V128 -> V128 の pure 演算（may_trap=false、memory 効果なし）で、
    // 入力は Wasm のスタック順（2 入力は a → b、1 入力は v）のまま AST へ
    // 写す。未使用なら式ごと（入力の計算ごと）落とす。
    @ssa.V128Narrow(kind, a, b, out) => {
      if ctx.needed[out.index] {
        let name = kind.name()
        let expr : @moon_ast.MExpr = lower_v128_narrow_expr(
          kind,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.V128Extend(kind, v, out) => {
      if ctx.needed[out.index] {
        let name = kind.name()
        let expr : @moon_ast.MExpr = lower_v128_extend_expr(
          kind,
          use_expr(ctx, v, "\{name} input"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.V128ExtMul(kind, a, b, out) => {
      if ctx.needed[out.index] {
        let name = kind.name()
        let expr : @moon_ast.MExpr = lower_v128_extmul_expr(
          kind,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.V128ExtAddPairwise(kind, v, out) => {
      if ctx.needed[out.index] {
        let name = kind.name()
        let expr : @moon_ast.MExpr = lower_v128_extadd_expr(
          kind,
          use_expr(ctx, v, "\{name} input"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.V128Dot(a, b, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_v128_dot_expr(
          use_expr(ctx, a, "i32x4.dot_i16x8_s a"),
          use_expr(ctx, b, "i32x4.dot_i16x8_s b"),
        )
        define_value(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S5a: 浮動小数点 SIMD 36 命令。すべて pure（may_trap=false、
    // memory 効果なし、movable）なので、未使用なら式ごと（入力の計算ごと）
    // 落とす。splat は scalar（F32/F64）、extract_lane は v（V128）を
    // そのまま AST へ写し、結果は Float / Double の let 束縛になる。
    // replace_lane は子を (v, scalar, lane) の順に保持する（実 API は
    // `(value, replacement, lane)` 順）。単項は v、二項は a → b の順。
    @ssa.F32x4Splat(scalar, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f32x4_splat_expr(
          use_expr(ctx, scalar, "f32x4.splat scalar"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2Splat(scalar, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f64x2_splat_expr(
          use_expr(ctx, scalar, "f64x2.splat scalar"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F32x4ExtractLane(lane, v, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f32x4_extract_expr(
          use_expr(ctx, v, "f32x4.extract_lane input"),
          lane,
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2ExtractLane(lane, v, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f64x2_extract_expr(
          use_expr(ctx, v, "f64x2.extract_lane input"),
          lane,
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F32x4ReplaceLane(lane, v, scalar, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f32x4_replace_expr(
          use_expr(ctx, v, "f32x4.replace_lane vector"),
          use_expr(ctx, scalar, "f32x4.replace_lane scalar"),
          lane,
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2ReplaceLane(lane, v, scalar, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f64x2_replace_expr(
          use_expr(ctx, v, "f64x2.replace_lane vector"),
          use_expr(ctx, scalar, "f64x2.replace_lane scalar"),
          lane,
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F32x4Un(op, v, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f32x4_un_expr(
          op,
          use_expr(ctx, v, "\{op.mnemonic()} input"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2Un(op, v, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_f64x2_un_expr(
          op,
          use_expr(ctx, v, "\{op.mnemonic()} input"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F32x4Bin(op, a, b, out) => {
      if ctx.needed[out.index] {
        let name = op.mnemonic()
        let expr : @moon_ast.MExpr = lower_f32x4_bin_expr(
          op,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2Bin(op, a, b, out) => {
      if ctx.needed[out.index] {
        let name = op.mnemonic()
        let expr : @moon_ast.MExpr = lower_f64x2_bin_expr(
          op,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    // SIMD S5b: 浮動小数点 SIMD の比較 12 命令と変換 10 命令。すべて pure
    // （may_trap=false、memory 効果なし、movable）なので、未使用なら式ごと
    // （入力の計算ごと）落とす。比較は a → b の 2 引数で結果は V128 マスクの
    // まま（`@rt.b2i` 等の int 化はしない）、変換は v の 1 引数で結果は
    // V128 のまま。どちらも 1 命令 = 1 `@simd.<api>` 呼び出し。
    @ssa.F32x4Cmp(op, a, b, out) => {
      if ctx.needed[out.index] {
        let name = op.f32x4_mnemonic()
        let expr : @moon_ast.MExpr = lower_f32x4_cmp_expr(
          op,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.F64x2Cmp(op, a, b, out) => {
      if ctx.needed[out.index] {
        let name = op.f64x2_mnemonic()
        let expr : @moon_ast.MExpr = lower_f64x2_cmp_expr(
          op,
          use_expr(ctx, a, "\{name} a"),
          use_expr(ctx, b, "\{name} b"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.V128Convert(kind, v, out) => {
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = lower_v128_convert_expr(
          kind,
          use_expr(ctx, v, "\{kind.name()} input"),
        )
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    // Phase 7-memory-1: 基本 load。全 load は may_trap（実効アドレス計算と
    // 幅込み境界検査）なので、結果が未使用でも文を残す（DCE 対象外）。
    // アドレス式は必ず評価する（`analyze_op` が無条件に needed にする）。
    @ssa.Load(kind, memarg, addr, out) => {
      let name = kind.mnemonic()
      let actual_kind = if ctx.demand_i64_plan.narrows_i64(out) {
        // 同じバイト幅の i32 load へ写す（trap 境界は不変）。
        match kind {
          @ssa.I64Load8S => @ssa.I32Load8S
          @ssa.I64Load8U => @ssa.I32Load8U
          @ssa.I64Load16S => @ssa.I32Load16S
          @ssa.I64Load16U => @ssa.I32Load16U
          @ssa.I64Load32S | @ssa.I64Load32U => @ssa.I32Load
          _ => kind
        }
      } else {
        kind
      }
      let expr : @moon_ast.MExpr = @moon_ast.MemLoad(
        lower_load_kind(actual_kind),
        lower_memarg_plan(memarg, ctx.memory_plan.get(op.pos), ctx.fast_memory),
        use_expr(ctx, addr, "\{name} address"),
      )
      if ctx.needed[out.index] {
        emit_let(ctx, out_stmts, out, expr)
      } else {
        // 効果（trap）だけを残す。未使用値の警告を出さないため `let _ =`。
        out_stmts.push(@moon_ast.Let("_", expr))
      }
      true
    }
    // Phase 7-memory-1: 基本 store。全 store は may_trap（境界検査）なので、
    // 未使用 store でも削除しない。評価順は addr → val（Wasm スタック順）で、
    // Printer は `rt.mem.store_*(@rt.mem_addr(addr, ...), val)` を出す。
    @ssa.Store(kind, memarg, addr, val) => {
      let name = kind.mnemonic()
      let (actual_kind, val_expr) = if ctx.demand_i64_plan.narrows_i64(val) {
        // Soundness: I64Store8/16/32 and I32Store8/16/32 have identical byte widths
        // (1/2/4 bytes), trap boundaries, and little-endian low-bit semantics.
        // Lowering directly to the matching i32 store avoids an Int -> Int64 -> Int
        // (Number -> BigInt -> Number) round-trip.
        match kind {
          @ssa.I64Store8 =>
            (@ssa.I32Store8, use_expr(ctx, val, "\{name} value"))
          @ssa.I64Store16 =>
            (@ssa.I32Store16, use_expr(ctx, val, "\{name} value"))
          @ssa.I64Store32 =>
            (@ssa.I32Store, use_expr(ctx, val, "\{name} value"))
          _ => (kind, demand_i64_i64_operand(ctx, val, "\{name} value"))
        }
      } else {
        (kind, demand_i64_i64_operand(ctx, val, "\{name} value"))
      }
      out_stmts.push(
        @moon_ast.Expr(
          @moon_ast.MemStore(
            lower_store_kind(actual_kind),
            lower_memarg_plan(
              memarg,
              ctx.memory_plan.get(op.pos),
              ctx.fast_memory,
            ),
            use_expr(ctx, addr, "\{name} address"),
            val_expr,
          ),
        ),
      )
      true
    }
    // SIMD S3b: lane load。拡張 load/splat/zero は通常の `@ssa.Load` 経路で
    // `MemLoad` の kind により Printer が `@simd.v128_load*` + `check_bytes`
    // へ分岐する。lane load は `MemLoadLane` へ写す。may_trap なので結果が
    // 未使用でも文を残す（`let _ = ...`）。addr → vec → lane の順。
    @ssa.LoadLane(kind, memarg, lane, addr, vec, out) => {
      let name = kind.mnemonic()
      let expr : @moon_ast.MExpr = @moon_ast.MemLoadLane(
        lower_load_lane_kind(kind),
        lower_memarg_plan(memarg, ctx.memory_plan.get(op.pos), ctx.fast_memory),
        lane,
        use_expr(ctx, addr, "\{name} address"),
        use_expr(ctx, vec, "\{name} vector"),
      )
      if ctx.needed[out.index] {
        emit_let(ctx, out_stmts, out, expr)
      } else {
        out_stmts.push(@moon_ast.Let("_", expr))
      }
      true
    }
    // SIMD S3b: lane store。may_trap なので常に式文で残す。評価順は
    // addr → vec（Wasm のスタック順）。Printer は
    // `@simd.v128_store<幅>_lane(_w2m_mem_data, rt.mem.check_bytes(...), vec, lane)`
    // を出す。
    @ssa.StoreLane(kind, memarg, lane, addr, vec) => {
      let name = kind.mnemonic()
      out_stmts.push(
        @moon_ast.Expr(
          @moon_ast.MemStoreLane(
            lower_store_lane_kind(kind),
            lower_memarg_plan(
              memarg,
              ctx.memory_plan.get(op.pos),
              ctx.fast_memory,
            ),
            lane,
            use_expr(ctx, addr, "\{name} address"),
            use_expr(ctx, vec, "\{name} value"),
          ),
        ),
      )
      true
    }
    // Phase 8: atomic 命令（67 命令）。Legacy `emitter_func.mbt` の
    // `emit_atomic_load_opt` / `emit_atomic_store_opt` / `emit_atomic_rmw` /
    // `emit_atomic_cmpxchg` と 1:1 の Runtime 呼び出しへ写す。すべて sync・
    // trap・メモリ効果を持つため、結果が未使用でも文を残す（DCE 不可）。
    // 評価順は addr → val（cmpxchg は addr → expected → replacement、wait は
    // addr → expected → timeout、notify は addr → count）。Runtime メソッドが
    // 整列・境界検査と trap を行う。
    @ssa.AtomicLoad(shape, memarg, addr, out) => {
      let name = shape.load_mnemonic()
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "\{name} address"),
      )
      let expr = atomic_mem_call(shape.load_method(), [addr_expr])
      emit_atomic_result(ctx, out_stmts, out, expr)
      true
    }
    @ssa.AtomicStore(shape, memarg, addr, val) => {
      let name = shape.store_mnemonic()
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "\{name} address"),
      )
      let raw_val = use_expr(ctx, val, "\{name} value")
      let val_expr = if shape.store_needs_to_int() {
        atomic_to_int(raw_val)
      } else {
        raw_val
      }
      out_stmts.push(
        @moon_ast.Expr(
          atomic_mem_call(shape.store_method(), [addr_expr, val_expr]),
        ),
      )
      true
    }
    @ssa.AtomicRmw(op, shape, memarg, addr, val, out) => {
      let name = shape.rmw_mnemonic(op)
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "\{name} address"),
      )
      let raw_val = use_expr(ctx, val, "\{name} value")
      let val_expr = if shape.is_i64_subword() {
        atomic_to_int(raw_val)
      } else {
        raw_val
      }
      let raw_expr = atomic_mem_call(shape.rmw_method(op), [addr_expr, val_expr])
      let expr = if shape.is_i64_subword() {
        atomic_to_int64(raw_expr)
      } else {
        raw_expr
      }
      emit_atomic_result(ctx, out_stmts, out, expr)
      true
    }
    @ssa.AtomicCmpxchg(shape, memarg, addr, expected, replacement, out) => {
      let name = shape.cmpxchg_mnemonic()
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "\{name} address"),
      )
      let raw_expected = use_expr(ctx, expected, "\{name} expected")
      let raw_replacement = use_expr(ctx, replacement, "\{name} replacement")
      let expected_expr = if shape.is_i64_subword() {
        atomic_to_int(raw_expected)
      } else {
        raw_expected
      }
      let replacement_expr = if shape.is_i64_subword() {
        atomic_to_int(raw_replacement)
      } else {
        raw_replacement
      }
      let raw_expr = atomic_mem_call(shape.cmpxchg_method(), [
        addr_expr, expected_expr, replacement_expr,
      ])
      let expr = if shape.is_i64_subword() {
        atomic_to_int64(raw_expr)
      } else {
        raw_expr
      }
      emit_atomic_result(ctx, out_stmts, out, expr)
      true
    }
    @ssa.AtomicWait(kind, memarg, addr, expected, timeout, out) => {
      let name = kind.mnemonic()
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "\{name} address"),
      )
      let expected_expr = use_expr(ctx, expected, "\{name} expected")
      let timeout_expr = use_expr(ctx, timeout, "\{name} timeout")
      let expr = atomic_mem_call(kind.runtime_method(), [
        addr_expr, expected_expr, timeout_expr,
      ])
      emit_atomic_result(ctx, out_stmts, out, expr)
      true
    }
    @ssa.AtomicNotify(memarg, addr, count, out) => {
      let addr_expr = atomic_mem_addr_expr(
        memarg,
        use_expr(ctx, addr, "memory.atomic.notify address"),
      )
      let count_expr = use_expr(ctx, count, "memory.atomic.notify count")
      let expr = atomic_mem_call("atomic_notify", [addr_expr, count_expr])
      emit_atomic_result(ctx, out_stmts, out, expr)
      true
    }
    @ssa.AtomicFence => {
      out_stmts.push(@moon_ast.Expr(atomic_mem_call("atomic_fence", [])))
      true
    }
    // Phase 7-bulk: memory.size / memory.grow / bulk memory。Legacy と同じ
    // ランタイムヘルパ（`rt.mem.size/grow/copy/fill`、`rt.memory_init`、
    // `rt.data_drop`）を呼ぶ。memory.size は純粋なので未使用なら落とす。
    // grow と bulk 系は副作用・trap を持つため未使用でも文を残す。
    @ssa.MemorySize(_, out) =>
      if ctx.needed[out.index] {
        let expr : @moon_ast.MExpr = @moon_ast.MethodCall(
          @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
          "size",
          [],
        )
        emit_let(ctx, out_stmts, out, expr)
        true
      } else {
        true
      }
    @ssa.MemoryGrow(_, delta, out) => {
      let expr : @moon_ast.MExpr = @moon_ast.MethodCall(
        @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
        "grow",
        [use_expr(ctx, delta, "memory.grow delta")],
      )
      if ctx.needed[out.index] {
        emit_let(ctx, out_stmts, out, expr)
      } else {
        out_stmts.push(@moon_ast.Let("_", expr))
      }
      true
    }
    @ssa.MemoryInit(dataidx, _, dst, src, len) => {
      let expr = rt_call("rt.memory_init", [
        @moon_ast.Lit(@moon_ast.MI32(dataidx)),
        use_expr(ctx, dst, "memory.init dst"),
        use_expr(ctx, src, "memory.init src"),
        use_expr(ctx, len, "memory.init len"),
      ])
      out_stmts.push(@moon_ast.Expr(expr))
      true
    }
    @ssa.DataDrop(dataidx) => {
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.data_drop", [@moon_ast.Lit(@moon_ast.MI32(dataidx))]),
        ),
      )
      true
    }
    @ssa.MemoryCopy(_, _, dst, src, len) => {
      let expr : @moon_ast.MExpr = @moon_ast.MethodCall(
        @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
        "copy",
        [
          use_expr(ctx, dst, "memory.copy dst"),
          use_expr(ctx, src, "memory.copy src"),
          use_expr(ctx, len, "memory.copy len"),
        ],
      )
      out_stmts.push(@moon_ast.Expr(expr))
      true
    }
    @ssa.MemoryFill(_, dst, val, len) => {
      let expr : @moon_ast.MExpr = @moon_ast.MethodCall(
        @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
        "fill",
        [
          use_expr(ctx, dst, "memory.fill dst"),
          use_expr(ctx, val, "memory.fill val"),
          use_expr(ctx, len, "memory.fill len"),
        ],
      )
      out_stmts.push(@moon_ast.Expr(expr))
      true
    }
    // Phase 7-ref/table: 参照型命令と table 命令。table.get/set は call_indirect
    // と同じ符号なし明示 bounds check を先に置き、OOB を
    // `wasm trap: out of bounds table access` に揃える。table.fill/copy/init は
    // runtime ヘルパ側が境界検査と abort を行う。
    @ssa.RefIsNull(v, out) =>
      if ctx.needed[out.index] {
        let expr = rt_call("@rt.b2i", [
          @moon_ast.Cmp(
            @moon_ast.I32LtS,
            use_expr(ctx, v, "ref.is_null input"),
            @moon_ast.Lit(@moon_ast.MI32(0)),
          ),
        ])
        define_value(ctx, out_stmts, out, expr)
        true
      } else {
        true
      }
    @ssa.RefFunc(fidx, out) =>
      if ctx.needed[out.index] {
        define_value(ctx, out_stmts, out, @moon_ast.Lit(@moon_ast.MI32(fidx)))
        true
      } else {
        true
      }
    @ssa.TableGet(tidx, _, index, out) => {
      let idx_expr = use_expr(ctx, index, "table.get index")
      let tables_expr : @moon_ast.MExpr = @moon_ast.Index(
        @moon_ast.Field(@moon_ast.Var("rt"), "tables"),
        @moon_ast.Lit(@moon_ast.MI32(tidx)),
      )
      let table_len : @moon_ast.MExpr = @moon_ast.MethodCall(
        tables_expr,
        "length",
        [],
      )
      emit_trap_if(
        out_stmts,
        @moon_ast.Cmp(@moon_ast.I32GeU, idx_expr, table_len),
        "wasm trap: out of bounds table access",
      )
      if ctx.needed[out.index] {
        let expr = rt_call("rt.table_get", [
          @moon_ast.Lit(@moon_ast.MI32(tidx)),
          idx_expr,
        ])
        emit_let(ctx, out_stmts, out, expr)
      }
      true
    }
    @ssa.TableSet(tidx, _, index, val) => {
      let idx_expr = use_expr(ctx, index, "table.set index")
      let tables_expr : @moon_ast.MExpr = @moon_ast.Index(
        @moon_ast.Field(@moon_ast.Var("rt"), "tables"),
        @moon_ast.Lit(@moon_ast.MI32(tidx)),
      )
      let table_len : @moon_ast.MExpr = @moon_ast.MethodCall(
        tables_expr,
        "length",
        [],
      )
      emit_trap_if(
        out_stmts,
        @moon_ast.Cmp(@moon_ast.I32GeU, idx_expr, table_len),
        "wasm trap: out of bounds table access",
      )
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.table_set", [
            @moon_ast.Lit(@moon_ast.MI32(tidx)),
            idx_expr,
            use_expr(ctx, val, "table.set value"),
          ]),
        ),
      )
      true
    }
    @ssa.TableSize(tidx, out) =>
      if ctx.needed[out.index] {
        let expr = rt_call("rt.table_size", [
          @moon_ast.Lit(@moon_ast.MI32(tidx)),
        ])
        emit_let(ctx, out_stmts, out, expr)
        true
      } else {
        true
      }
    @ssa.TableGrow(tidx, _, init_v, delta, out) => {
      let expr = rt_call("rt.table_grow", [
        @moon_ast.Lit(@moon_ast.MI32(tidx)),
        use_expr(ctx, init_v, "table.grow init"),
        use_expr(ctx, delta, "table.grow delta"),
      ])
      if ctx.needed[out.index] {
        emit_let(ctx, out_stmts, out, expr)
      } else {
        out_stmts.push(@moon_ast.Let("_", expr))
      }
      true
    }
    @ssa.TableFill(tidx, _, dst, val, len) => {
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.table_fill", [
            @moon_ast.Lit(@moon_ast.MI32(tidx)),
            use_expr(ctx, dst, "table.fill dst"),
            use_expr(ctx, val, "table.fill val"),
            use_expr(ctx, len, "table.fill len"),
          ]),
        ),
      )
      true
    }
    @ssa.TableCopy(dst_tidx, src_tidx, dst, src, len) => {
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.table_copy", [
            @moon_ast.Lit(@moon_ast.MI32(dst_tidx)),
            @moon_ast.Lit(@moon_ast.MI32(src_tidx)),
            use_expr(ctx, dst, "table.copy dst"),
            use_expr(ctx, src, "table.copy src"),
            use_expr(ctx, len, "table.copy len"),
          ]),
        ),
      )
      true
    }
    @ssa.TableInit(eidx, tidx, dst, src, len) => {
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.table_init", [
            @moon_ast.Lit(@moon_ast.MI32(eidx)),
            @moon_ast.Lit(@moon_ast.MI32(tidx)),
            use_expr(ctx, dst, "table.init dst"),
            use_expr(ctx, src, "table.init src"),
            use_expr(ctx, len, "table.init len"),
          ]),
        ),
      )
      true
    }
    @ssa.ElemDrop(eidx) => {
      out_stmts.push(
        @moon_ast.Expr(
          rt_call("rt.elem_drop", [@moon_ast.Lit(@moon_ast.MI32(eidx))]),
        ),
      )
      true
    }
    // Phase 7-call: 同一モジュール内の定義関数への直接呼び出し。calls /
    // may_trap の効果を持つため、結果が未使用でも削除せず ops 配列順のまま
    // 出力する（DCE しない）。引数は Wasm の引数順（左から右）のまま渡し、
    // `rt` を第 1 引数に付ける。
    // - 1 結果: 使用時は `let v_N = ...`、未使用時は `let _ = ...`
    // - 0 結果: 式文 `(rt.fn_sig_<sig_id>[<slot>])(rt, ...)`
    @ssa.Call(func_idx, sig_id, slot, _, _, args, results) => {
      let arg_exprs : Array[@moon_ast.MExpr] = []
      for i, arg in args {
        arg_exprs.push(use_expr(ctx, arg, "call argument \{i}"))
      }
      // Phase 12 (P10-5): 同一 chunk の非 override 定義関数は直接 call へ。
      // cross-chunk / imported / override 対象は従来どおり rt.fn_sig_<sig> 経由
      // （override の差し替え・chunk 境界の登録テーブルを維持する）。
      let direct = match ctx.direct_callees.get(func_idx) {
        Some(true) => true
        _ => false
      }
      let expr = if direct {
        ctx.direct_calls = ctx.direct_calls + 1
        lower_direct_call_expr(func_idx, arg_exprs)
      } else {
        ctx.indirect_calls = ctx.indirect_calls + 1
        lower_call_expr(sig_id, slot, arg_exprs)
      }
      match results.length() {
        0 => out_stmts.push(@moon_ast.Expr(expr))
        1 => {
          let out = results[0]
          if ctx.needed[out.index] {
            emit_let(ctx, out_stmts, out, expr)
          } else {
            // 未使用結果でも trap・副作用を残す。未使用値の警告を出さないため
            // `let _ =`（Load の未使用時と同じ）。
            out_stmts.push(@moon_ast.Let("_", expr))
          }
        }
        _ => emit_multi_result_let(ctx, out_stmts, results, expr, "call")
      }
      true
    }
    // Phase 7-indirect: funcref table 経由の間接呼び出し。calls / may_trap の
    // 効果を持つため、結果が未使用でも削除せず ops 配列順のまま出力する
    // （DCE しない）。生成形は Legacy `emitter_func.mbt` の CallIndirect と
    // 同じ意味論:
    //   OOB 検査（明示 bounds check: 4 target で同じ trap にするため）→
    //   `let _ci_fidx = rt.table_get(table_idx, index)` → 未初期化検査 →
    //   `let _ci_p = rt.func_packed[_ci_fidx]` → 型不一致検査 →
    //   `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])(rt, args...)`
    // 1 結果は使用時に `let v_N = ...`、未使用時に `let _ = ...`。0 結果は
    // 式文。index と args は先行 op で実体化済みの SSA 値名を読むだけで、
    // ここで評価順を入れ替えない（Wasm は args → index の順）。
    @ssa.CallIndirect(table_idx, _, sig_id, _, _, index, args, results) => {
      let idx_expr = use_expr(ctx, index, "call_indirect index")
      let tables_expr : @moon_ast.MExpr = @moon_ast.Index(
        @moon_ast.Field(@moon_ast.Var("rt"), "tables"),
        @moon_ast.Lit(@moon_ast.MI32(table_idx)),
      )
      let table_len : @moon_ast.MExpr = @moon_ast.MethodCall(
        tables_expr,
        "length",
        [],
      )
      // 符号なし比較: Wasm の table index は u32。負の i32 も OOB になる。
      emit_trap_if(
        out_stmts,
        @moon_ast.Cmp(@moon_ast.I32GeU, idx_expr, table_len),
        "wasm trap: out of bounds table access",
      )
      out_stmts.push(
        @moon_ast.Let(
          "_ci_fidx",
          rt_call("rt.table_get", [
            @moon_ast.Lit(@moon_ast.MI32(table_idx)),
            idx_expr,
          ]),
        ),
      )
      emit_trap_if(
        out_stmts,
        @moon_ast.Cmp(
          @moon_ast.I32LtS,
          @moon_ast.Var("_ci_fidx"),
          @moon_ast.Lit(@moon_ast.MI32(0)),
        ),
        "wasm trap: uninitialized table element",
      )
      out_stmts.push(
        @moon_ast.Let(
          "_ci_p",
          @moon_ast.Index(
            @moon_ast.Field(@moon_ast.Var("rt"), "func_packed"),
            @moon_ast.Var("_ci_fidx"),
          ),
        ),
      )
      emit_trap_if(
        out_stmts,
        @moon_ast.Cmp(
          @moon_ast.I32Ne,
          @moon_ast.Bin(
            @moon_ast.ShrS,
            @moon_ast.Var("_ci_p"),
            @moon_ast.Lit(@moon_ast.MI32(20)),
          ),
          @moon_ast.Lit(@moon_ast.MI32(sig_id)),
        ),
        "wasm trap: indirect call type mismatch",
      )
      let arg_exprs : Array[@moon_ast.MExpr] = []
      for i, arg in args {
        arg_exprs.push(use_expr(ctx, arg, "call_indirect argument \{i}"))
      }
      let expr = lower_call_indirect_expr(sig_id, arg_exprs)
      match results.length() {
        0 => out_stmts.push(@moon_ast.Expr(expr))
        1 => {
          let out = results[0]
          if ctx.needed[out.index] {
            emit_let(ctx, out_stmts, out, expr)
          } else {
            // 未使用結果でも trap・副作用を残す。未使用値の警告を出さないため
            // `let _ =`（Load / 直接呼び出しの未使用時と同じ）。
            out_stmts.push(@moon_ast.Let("_", expr))
          }
        }
        _ =>
          emit_multi_result_let(ctx, out_stmts, results, expr, "call_indirect")
      }
      true
    }
    @ssa.BrIf(cond, target, args) => {
      let cond_expr : @moon_ast.MExpr = @moon_ast.Bin(
        @moon_ast.Ne,
        use_expr(ctx, cond, "br_if cond"),
        @moon_ast.Lit(@moon_ast.MI32(0)),
      )
      let branch_stmts : Array[@moon_ast.MStmt] = []
      emit_branch(ctx, dests, target, args, branch_stmts)
      out_stmts.push(@moon_ast.If(cond_expr, branch_stmts, []))
      true
    }
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _) => true
  }
}

///|
priv enum LowerWork {
  LRegion(@ssa.Region, Array[BranchDest], Array[@moon_ast.MStmt], Int32)
  LBlockFinish(
    @ssa.Region,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Bool,
    String,
    Bool,
  )
  LLoopFinish(
    Int32,
    @ssa.Region,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Bool,
    String,
    Bool,
  )
  LIfThenFinish(
    @ssa.ValueId,
    Array[@ssa.ValueId],
    @ssa.Region,
    @ssa.Region,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Bool,
    String,
    Bool,
  )
  LIfElseFinish(
    @ssa.ValueId,
    @ssa.Region,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Bool,
    String,
    Bool,
  )
  LTryBodyFinish(
    Int32,
    @ssa.Region,
    Array[@ssa.LegacyCatchRegion],
    Int32?,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Bool,
    String,
    Bool,
  )
  LTryCatchFinish(
    Array[@ssa.LegacyCatchRegion],
    Int32,
    Array[@ssa.ValueId],
    Array[String],
    Array[BranchDest],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    Array[@moon_ast.MStmt],
    String,
    String,
    String,
    String,
    Bool,
    String,
    Bool,
  )
}

///|
/// 領域の op 列を反復 lower する。途中で後続へ抜けない構造 op があれば false。
fn lower_ops(
  ctx : LowerCtx,
  root_region : @ssa.Region,
  root_dests : Array[BranchDest],
  root_out_stmts : Array[@moon_ast.MStmt],
) -> Bool raise LowerError {
  let work : Array[LowerWork] = [
    LRegion(root_region, root_dests, root_out_stmts, 0),
  ]
  let mut last_completes = true
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      LBlockFinish(
        child,
        outs,
        value_slots,
        dests2,
        body,
        out_stmts,
        labeled,
        moon_label,
        completes,
      ) => {
        let _ = work.pop()
        last_completes = lower_block_finish(
          ctx, child, outs, value_slots, dests2, body, out_stmts, labeled, moon_label,
          completes, last_completes,
        )
      }
      LLoopFinish(
        pos,
        child,
        outs,
        value_slots,
        dests2,
        body,
        out_stmts,
        labeled,
        moon_label,
        completes,
      ) => {
        let _ = work.pop()
        last_completes = lower_loop_finish(
          ctx, pos, child, outs, value_slots, dests2, body, out_stmts, labeled, moon_label,
          completes, last_completes,
        )
      }
      LIfThenFinish(
        cond,
        entry_args,
        then_region,
        else_region,
        outs,
        value_slots,
        dests2,
        then_stmts,
        out_stmts,
        wrapper_used,
        wrapper_label,
        completes,
      ) => {
        let _ = work.pop()
        lower_if_then_finish(
          ctx, cond, entry_args, then_region, else_region, outs, value_slots, dests2,
          then_stmts, out_stmts, wrapper_used, wrapper_label, completes, last_completes,
          work,
        )
        last_completes = true
      }
      LIfElseFinish(
        cond,
        else_region,
        outs,
        value_slots,
        dests2,
        then_stmts,
        else_stmts,
        out_stmts,
        wrapper_used,
        wrapper_label,
        completes,
      ) => {
        let _ = work.pop()
        last_completes = lower_if_else_finish(
          ctx, cond, else_region, outs, value_slots, dests2, then_stmts, else_stmts,
          out_stmts, wrapper_used, wrapper_label, completes, last_completes,
        )
      }
      LTryBodyFinish(
        lbl_id,
        body,
        catches,
        delegate_skip,
        outs,
        value_slots,
        dests2,
        try_stmts,
        out_stmts,
        labeled,
        moon_label,
        completes,
      ) => {
        let _ = work.pop()
        match
          lower_legacy_try_body_finish(
            ctx, lbl_id, body, catches, delegate_skip, outs, value_slots, dests2,
            try_stmts, out_stmts, labeled, moon_label, completes, last_completes,
            work,
          ) {
          Some(c) => last_completes = c
          None => last_completes = true
        }
      }
      LTryCatchFinish(
        catches,
        ci,
        outs,
        value_slots,
        dests2,
        try_stmts,
        handler_stmts,
        tail_stmts,
        clause_stmts,
        out_stmts,
        tag_var,
        args_var,
        skip_var,
        idx_var,
        labeled,
        moon_label,
        completes,
      ) => {
        let _ = work.pop()
        match
          lower_legacy_try_catch_finish(
            ctx, catches, ci, outs, value_slots, dests2, try_stmts, handler_stmts,
            tail_stmts, clause_stmts, out_stmts, tag_var, args_var, skip_var, idx_var,
            labeled, moon_label, completes, last_completes, work,
          ) {
          Some(c) => last_completes = c
          None => last_completes = true
        }
      }
      LRegion(region, dests, out_stmts, op_idx) => {
        if !last_completes {
          let _ = work.pop()
          continue
        }
        if op_idx >= region.ops.length() {
          let _ = work.pop()
          last_completes = true
          continue
        }
        work[top] = LRegion(region, dests, out_stmts, op_idx + 1)
        let op = region.ops[op_idx]
        // Phase 10 LICM: Loop 直前で既に lower した不変式を本体から省く。
        match ctx.hoist_skip.get(op.pos) {
          Some(true) => continue
          _ => ()
        }
        // Phase 12 (P10-6): ループ内 store は lower_loop がループ直後に 1 回出す。
        match ctx.sink_skip.get(op.pos) {
          Some(true) => continue
          _ => ()
        }
        let kind = op.kind
        // Shared memory: another worker may grow the shared WebAssembly.Memory at any
        // point (e.g. during atomic.wait or before a SIMD load/store), so refresh
        // `_w2m_mem_data` immediately before each SIMD memory access.
        if ctx.mem_data_mode == 2 && ctx.mem_shared {
          let is_v128_access = match kind {
            @ssa.Load(lk, _, _, _) => load_kind_is_v128(lk)
            @ssa.Store(sk, _, _, _) => store_kind_is_v128(sk)
            @ssa.LoadLane(_, _, _, _, _, _) | @ssa.StoreLane(_, _, _, _, _) =>
              true
            _ => false
          }
          if is_v128_access {
            out_stmts.push(
              @moon_ast.Assign(
                @moon_ast.Var("_w2m_mem_data"),
                @moon_ast.Field(
                  @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
                  "data",
                ),
              ),
            )
          }
        }
        match kind {
          @ssa.Block(entry_args, child, outs) => {
            lower_block_enter(
              ctx,
              op.pos,
              entry_args,
              child,
              outs,
              dests,
              out_stmts,
              work,
            )
            last_completes = true
          }
          @ssa.Loop(entry_args, child, outs) => {
            lower_loop_enter(
              ctx,
              op.pos,
              entry_args,
              child,
              outs,
              dests,
              out_stmts,
              work,
            )
            last_completes = true
          }
          @ssa.If(cond, entry_args, then_region, else_region, outs) => {
            lower_if_enter(
              ctx,
              op.pos,
              cond,
              entry_args,
              then_region,
              else_region,
              outs,
              dests,
              out_stmts,
              work,
            )
            last_completes = true
          }
          @ssa.LegacyTry(entry_args, body, catches, delegate_skip, outs) => {
            lower_legacy_try_enter(
              ctx, op, entry_args, body, catches, delegate_skip, outs, dests, out_stmts,
              work,
            )
            last_completes = true
          }
          _ => {
            let continues = lower_op(ctx, op, dests, out_stmts)
            if !continues {
              last_completes = false
              continue
            }
            // SIMD S7b / Phase 7-bulk: call/call_indirect と同一関数内の memory.grow
            // （および shared memory 下の atomic 同期命令）はデータ配列を差し替えうるため、
            // 再読込する（mutable 束縛のときだけ）。
            if ctx.mem_data_mode == 2 {
              let need_reload = match kind {
                @ssa.Call(_, _, _, _, _, _, _)
                | @ssa.CallIndirect(_, _, _, _, _, _, _, _)
                | @ssa.MemoryGrow(_, _, _) => true
                @ssa.AtomicLoad(_, _, _, _)
                | @ssa.AtomicStore(_, _, _, _)
                | @ssa.AtomicRmw(_, _, _, _, _, _)
                | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
                | @ssa.AtomicWait(_, _, _, _, _, _)
                | @ssa.AtomicNotify(_, _, _, _)
                | @ssa.AtomicFence => ctx.mem_shared
                _ => false
              }
              if need_reload {
                out_stmts.push(
                  @moon_ast.Assign(
                    @moon_ast.Var("_w2m_mem_data"),
                    @moon_ast.Field(
                      @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
                      "data",
                    ),
                  ),
                )
              }
            }
          }
        }
      }
    }
  }
  last_completes
}

///|
/// SIMD S7b: 領域から v128 メモリ式（SIMD kind の Load/Store/Lane）の有無と、
/// 呼び出し（Call/CallIndirect）の有無を再帰的に集計する。
fn region_mem_data_needs(root : @ssa.Region) -> (Bool, Bool) {
  let mut has_v128_mem = false
  let mut has_call = false
  let stack : Array[@ssa.Region] = [root]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      match op.kind {
        @ssa.Load(kind, _, _, _) =>
          if load_kind_is_v128(kind) {
            has_v128_mem = true
          }
        @ssa.Store(kind, _, _, _) =>
          if store_kind_is_v128(kind) {
            has_v128_mem = true
          }
        @ssa.LoadLane(_, _, _, _, _, _) | @ssa.StoreLane(_, _, _, _, _) =>
          has_v128_mem = true
        @ssa.Call(_, _, _, _, _, _, _)
        | @ssa.CallIndirect(_, _, _, _, _, _, _, _) => has_call = true
        // Phase 7-bulk: 同一関数内の memory.grow はデータ配列を差し替える。
        @ssa.MemoryGrow(_, _, _) => has_call = true
        @ssa.Block(_, r, _) | @ssa.Loop(_, r, _) => stack.push(r)
        @ssa.If(_, _, r1, r2, _) => {
          stack.push(r2)
          stack.push(r1)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for c in catches {
            stack.push(c.region)
          }
          stack.push(body)
        }
        _ => ()
      }
      if has_v128_mem && has_call {
        return (true, true)
      }
    }
  }
  (has_v128_mem, has_call)
}

///|
/// SIMD S7b: SIMD メモリ kind（`@simd.v128_load*` 系）か。スカラー load は false。
fn load_kind_is_v128(kind : @ssa.LoadKind) -> Bool {
  match kind {
    @ssa.I32Load
    | @ssa.I64Load
    | @ssa.F32Load
    | @ssa.F64Load
    | @ssa.I32Load8S
    | @ssa.I32Load8U
    | @ssa.I32Load16S
    | @ssa.I32Load16U
    | @ssa.I64Load8S
    | @ssa.I64Load8U
    | @ssa.I64Load16S
    | @ssa.I64Load16U
    | @ssa.I64Load32S
    | @ssa.I64Load32U => false
    _ => true
  }
}

///|
/// SIMD S7b: SIMD store kind（`@simd.v128_store`）か。
fn store_kind_is_v128(kind : @ssa.StoreKind) -> Bool {
  match kind {
    @ssa.V128Store => true
    _ => false
  }
}

///|
/// 文が MoonBit の型検査上「確実に後続へ落ちない」か（末尾 abort の重複回避）。
fn stmt_diverges(stmt : @moon_ast.MStmt) -> Bool {
  match stmt {
    @moon_ast.Return(_) => true
    @moon_ast.Expr(@moon_ast.Abort(_)) => true
    @moon_ast.Expr(@moon_ast.Break(_, _)) => true
    @moon_ast.Expr(@moon_ast.Continue(_)) => true
    _ => false
  }
}

///|
/// 関数本体領域を lower する。戻り値は「本体が正常終端まで到達したか」。
fn lower_body_region(
  ctx : LowerCtx,
  out_stmts : Array[@moon_ast.MStmt],
) -> Bool raise LowerError {
  if !lower_ops(ctx, ctx.f.body, [], out_stmts) {
    return false
  }
  match ctx.f.body.term {
    @ssa.Yield(args) | @ssa.Return(args) => {
      emit_return(ctx, args, out_stmts)
      true
    }
    @ssa.Throw(tag, payload_types, args) => {
      emit_throw(ctx, tag, payload_types, args, out_stmts)
      true
    }
    @ssa.Rethrow(label) => {
      out_stmts.push(
        @moon_ast.Raise(@moon_ast.Var("_eh_caught_" + label.index.to_string())),
      )
      true
    }
    @ssa.Unreachable => {
      emit_abort(out_stmts)
      true
    }
    @ssa.Br(label, args) => {
      emit_branch(ctx, [], @ssa.Label(label), args, out_stmts)
      true
    }
    @ssa.BrTable(index, targets, args) => {
      emit_br_table(ctx, [], index, targets, args, out_stmts)
      true
    }
  }
}

///|
/// SSI Func → 型付き MoonBit AST。
///
/// # 対応範囲（Phase 1-4 / Phase 6 / SIMD S2-S4b）
/// - 対応型: `i32` / `i64` / `f32` / `f64` / `v128`（関数 params/results、
///   mutable local、領域 params/results、分岐引数、`Cmp` の結果）。`f32` は
///   `Float`、`f64` は `Double`、`v128` は MoonBit builtin の `V128`、参照型は
///   Legacy と同じ `Int`（null=-1）へ lower する。
/// - 対応命令: `const`（i32/i64/f32/f64。float はビット保持）/ 全 i32/i64
///   二項算術（add/sub/mul/div/rem/and/or/xor/shl/shr/rot）/ 単項（clz/ctz/
///   popcnt/eqz/wrap/extend 系）/ 全 i32/i64 比較 / Phase 6 の float 全 64
///   命令（二項 14・単項 14・比較 12・変換 22。trunc は trap を保持）/
///   Phase 7-memory-1 の基本 load/store 23 命令（memory 0。checked wrapper、
///   全種 may_trap のため未使用でも文を残す）/
///   Phase 7-call の定義関数への直接 `call`（`(rt.fn_sig_<sig_id>[<slot>])`、
///   多値結果はタプル分解 let。未使用でも呼び出しを残す）/
///   `local.get/set/tee` / `select` / `drop` /
///   `block` / `loop` / `if` / `br` / `br_if` / `br_table` /
///   `return` / `yield` / `unreachable` /
///   SIMD: `v128.const` / `v128.xor` / `v128.any_true` / 整数 lane 23 命令
///   （i8x16・i16x8・i32x4・i64x2 の extract/replace/splat/bitmask/all_true）/
///   SIMD S4a の論理・bitselect・shuffle/swizzle 7 命令 / SIMD S4b の
///   i8x16 整数演算 17 命令（abs/neg/popcnt・shift 3・二項 11）。
///   Phase 7-indirect の `call_indirect`（`rt.table_get` → 未初期化・型不一致の
///   trap → `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])(rt, args...)`、多値結果対応。
///   OOB は明示 bounds check で `wasm trap: out of bounds table access`。
///   未使用でも呼び出しを残す）。
/// - 多値: 関数結果 >1 はタプル戻り、領域結果 >1 は結果 slot。関数内の
///   多値 block/loop/if を運搬できる。
///
/// # 状態と分岐
/// - 状態（mutable local）は `let mut l_<idx>` へ lower する。`LocalSet`/`LocalTee`
///   が即時に更新し、Loop 先頭の状態 param は slot から読み、Block/If の状態出力も
///   slot から読む。分岐・出口では状態 slot へ書き戻さず、値結果 slot だけを
///   コピーする（Phase 12c）。slot は実際に読まれる場合だけ宣言する。
/// - 値結果の分岐コピーは「全ソースを不変な SSA 値名で読む → 互いに異なる slot へ
///   書く」ため、順序コピーで並列コピーと同じ意味になる（§4.4）。
/// - 未対応・不正形状は必ず `LowerError`。内部 panic や誤変換をしない。
pub fn lower_func(
  name : String,
  doc : Array[String],
  f : @ssa.Func,
) -> @moon_ast.MFunc raise LowerError {
  let (mf, _) = lower_func_with_opts(name, doc, f, LowerMemOpts::none())
  mf
}

///|
/// Phase 10: メモリ最適化オプション付きの lower。生成 AST と適用件数を返す。
pub fn lower_func_with_opts(
  name : String,
  doc : Array[String],
  f : @ssa.Func,
  opts : LowerMemOpts,
) -> (@moon_ast.MFunc, LowerStats) raise LowerError {
  lower_func_with_opts_and_plans(
    name,
    doc,
    f,
    opts,
    @ssa_pass.PrecomputedPlans::none(),
  )
}

///|
/// Phase 21 (Agent D): `simplify_with_plans` が計算済みの lower 用計画を再利用する lower。
pub fn lower_func_with_opts_and_plans(
  name : String,
  doc : Array[String],
  f : @ssa.Func,
  opts : LowerMemOpts,
  plans : @ssa_pass.PrecomputedPlans,
) -> (@moon_ast.MFunc, LowerStats) raise LowerError {
  let ctx = make_ctx(name, f, opts, plans)
  validate_func(ctx)
  scan_labels_func(ctx)
  analyze(ctx)
  let (has_v128_mem, has_call) = region_mem_data_needs(f.body)
  let mem_data_mode = if has_v128_mem {
    if has_call || ctx.mem_shared {
      2
    } else {
      1
    }
  } else {
    0
  }
  ctx.mem_data_mode = mem_data_mode
  let params : Array[(String, @moon_ast.MType)] = []
  for i, ty in f.params {
    params.push(
      (
        value_name({ index: i, }, ctx.p_count),
        lower_type(name, "param \{i}", ty),
      ),
    )
  }
  let result : @moon_ast.MType = match f.results.length() {
    0 => @moon_ast.Unit
    1 => lower_type(name, "result", f.results[0])
    _ => {
      let items : Array[@moon_ast.MType] = []
      for i, ty in f.results {
        items.push(lower_type(name, "result \{i}", ty))
      }
      @moon_ast.Tuple(items)
    }
  }
  // 関数引数は最初から名前が使える。
  for i = 0; i < ctx.p_count; i = i + 1 {
    ctx.defined[i] = true
  }
  // 状態 slot の宣言（実際に読まれるものだけ）。
  let mut_binds : Array[@moon_ast.MBind] = []
  for idx in f.mutable_locals {
    if ctx.slot_read[idx] {
      let ty = local_type_at(f, ctx.p_count, idx)
      if ctx.demand_i64_plan.narrows_state_local(idx) {
        // 下位 32bit だけが観測される i64 local は Int slot で運搬する。
        let expr : @moon_ast.MExpr = if idx < ctx.p_count {
          @moon_ast.MethodCall(
            @moon_ast.Var(value_name({ index: idx, }, ctx.p_count)),
            "to_int",
            [],
          )
        } else {
          @moon_ast.Lit(@moon_ast.MI32(0))
        }
        mut_binds.push({ name: local_name(idx), ty: @moon_ast.Int, expr, })
      } else {
        let expr : @moon_ast.MExpr = if idx < ctx.p_count {
          @moon_ast.Var(value_name({ index: idx, }, ctx.p_count))
        } else {
          @moon_ast.Lit(zero_lit(name, "mutable local l_\{idx}", ty))
        }
        mut_binds.push({
          name: local_name(idx),
          ty: lower_type(name, "mutable local l_\{idx}", ty),
          expr,
        })
      }
    }
  }
  let body : Array[@moon_ast.MStmt] = []
  if mut_binds.length() > 0 {
    body.push(@moon_ast.LetMut(mut_binds))
  }
  // SIMD S7b: v128 メモリ式を含む関数はメモリのデータ配列を関数先頭で
  // `_w2m_mem_data` に束縛する。呼び出しを含む場合は call 後に再読込するため
  // mutable にする（Phase 7-bulk で同一関数内の memory.grow も再読込トリガに
  // 追加し、callee 経由の grow も含めて call 後に `rt.mem.data` を読み直す）。
  let mem_data_expr : @moon_ast.MExpr = @moon_ast.Field(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    "data",
  )
  if mem_data_mode == 1 {
    body.push(@moon_ast.Let("_w2m_mem_data", mem_data_expr))
  } else if mem_data_mode == 2 {
    body.push(
      @moon_ast.LetMut([
        {
          name: "_w2m_mem_data",
          ty: @moon_ast.FixedArrayByte,
          expr: mem_data_expr,
        },
      ]),
    )
  }
  let completes = lower_body_region(ctx, body)
  if !completes {
    // 関数本体が正常終端に到達しない場合でも MoonBit の戻り型検査を通すため、
    // 到達不能な abort を末尾に置く（実行時には到達しない）。直前に return /
    // abort / break / continue がある場合は重ねない。
    let last_diverges = body.length() > 0 &&
      stmt_diverges(body[body.length() - 1])
    if !last_diverges {
      emit_abort(body)
    }
  }
  let mf : @moon_ast.MFunc = { doc, name, params, result, body, }
  let rejected = lower_merge_rejected(
    ctx.memory_plan.rejected,
    ctx.licm_plan.rejected,
    ctx.expr_plan.rejected,
  )
  let (optimized, loop_stats) = optimize_simd_mfunc_with_stats(mf, opts)
  let stats : LowerStats = {
    addr_applied: ctx.memory_plan.addr_applied,
    bce_applied: ctx.memory_plan.bce_applied,
    licm_applied: ctx.licm_plan.applied,
    expr_applied: ctx.expr_plan.applied,
    demand_i64_applied: ctx.demand_i64_plan.applied,
    direct_calls: ctx.direct_calls,
    indirect_calls: ctx.indirect_calls,
    store_sink_applied: ctx.loop_store_sink_plan.applied,
    loop_guard_applied: loop_stats.guard_applied,
    loop_unroll_applied: loop_stats.unroll_applied,
    loop_copies: loop_stats.copies,
    rejected,
  }
  (optimized, stats)
}

///|
fn lower_merge_rejected(
  a : Array[(String, Int32)],
  b : Array[(String, Int32)],
  c : Array[(String, Int32)],
) -> Array[(String, Int32)] {
  let m : Map[String, Int32] = Map([])
  for pairs in [a, b, c] {
    for pair in pairs {
      if pair.1 > 0 {
        match m.get(pair.0) {
          Some(n) => m[pair.0] = n + pair.1
          None => m[pair.0] = pair.1
        }
      }
    }
  }
  let out : Array[(String, Int32)] = []
  m.each(fn(k, v) { if v > 0 { out.push((k, v)) } })
  out.sort_by(fn(x, y) { x.0.compare(y.0) })
  out
}

///|
fn emit_throw(
  ctx : LowerCtx,
  tag : Int32,
  payload_types : Array[@ssa.SType],
  args : Array[@ssa.ValueId],
  out_stmts : Array[@moon_ast.MStmt],
) -> Unit raise LowerError {
  let payloads : Array[(@moon_ast.MType, @moon_ast.MExpr)] = []
  for i = 0; i < payload_types.length(); i = i + 1 {
    payloads.push(
      (
        lower_type(ctx.fname, "eh payload", payload_types[i]),
        use_expr(ctx, args[i], "throw payload"),
      ),
    )
  }
  out_stmts.push(
    @moon_ast.Raise(
      @moon_ast.EhThrown(
        @moon_ast.EhTagRef(tag),
        payloads,
        @moon_ast.Lit(@moon_ast.MI32(0)),
      ),
    ),
  )
}

///|
fn region_uses_rethrow(root : @ssa.Region, label_index : Int32) -> Bool {
  let stack : Array[@ssa.Region] = [root]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      match op.kind {
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => stack.push(child)
        @ssa.If(_, _, t, e, _) => {
          stack.push(e)
          stack.push(t)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for c in catches {
            stack.push(c.region)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
    match region.term {
      @ssa.Rethrow(lbl) => if lbl.index == label_index { return true }
      _ => ()
    }
  }
  false
}

///|
fn lower_legacy_try_enter(
  ctx : LowerCtx,
  op : @ssa.Op,
  entry_args : Array[@ssa.ValueId],
  body : @ssa.Region,
  catches : Array[@ssa.LegacyCatchRegion],
  delegate_skip : Int32?,
  outs : Array[@ssa.ValueId],
  dests : Array[BranchDest],
  out_stmts : Array[@moon_ast.MStmt],
  work : Array[LowerWork],
) -> Unit raise LowerError {
  let vrc = body.value_result_count
  let completes = op_falls_through_cached(op, ctx.completes_cache)
  check_completion_outputs(ctx, completes, outs, "legacy_try")
  let value_slots = make_value_slots(ctx, outs, vrc, op.pos)
  let binds = result_slot_binds(ctx, body.results, value_slots)
  if binds.length() > 0 {
    out_stmts.push(@moon_ast.LetMut(binds))
  }
  let lbl_id = match body.label {
    Some(label) => label.index
    None => op.pos
  }
  let labeled = match body.label {
    Some(label) => label_is_used(ctx, label)
    None => false
  }
  let moon_label = "b" + lbl_id.to_string()
  let dests2 = dests.copy()
  match body.label {
    Some(label) =>
      if labeled {
        dests2.push({
          label: label.index,
          kind: KBlock,
          value_slots,
          moon_label,
        })
      }
    None => ()
  }
  let try_stmts : Array[@moon_ast.MStmt] = []
  bind_params(ctx, body, entry_args, [], true, try_stmts)
  work.push(
    LTryBodyFinish(
      lbl_id, body, catches, delegate_skip, outs, value_slots, dests2, try_stmts,
      out_stmts, labeled, moon_label, completes,
    ),
  )
  work.push(LRegion(body, dests2, try_stmts, 0))
}

///|
fn lower_legacy_try_emit_done(
  ctx : LowerCtx,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  try_stmts : Array[@moon_ast.MStmt],
  handler_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  tag_var : String,
  args_var : String,
  skip_var : String,
  labeled : Bool,
  moon_label : String,
  completes : Bool,
) -> Bool raise LowerError {
  let try_stmt = @moon_ast.TryThrown(
    try_stmts, tag_var, args_var, skip_var, handler_stmts,
  )
  if labeled {
    out_stmts.push(@moon_ast.LabeledBlock(moon_label, [try_stmt]))
  } else {
    out_stmts.push(try_stmt)
  }
  if completes {
    emit_out_reads(ctx, outs, value_slots, out_stmts)
  }
  completes
}

///|
fn lower_legacy_try_push_catch(
  ctx : LowerCtx,
  catches : Array[@ssa.LegacyCatchRegion],
  ci : Int32,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  try_stmts : Array[@moon_ast.MStmt],
  handler_stmts : Array[@moon_ast.MStmt],
  tail_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  tag_var : String,
  args_var : String,
  skip_var : String,
  idx_var : String,
  labeled : Bool,
  moon_label : String,
  completes : Bool,
  work : Array[LowerWork],
) -> Unit raise LowerError {
  let c = catches[ci]
  let clause_stmts : Array[@moon_ast.MStmt] = []
  let vpc = c.region.value_param_count
  for pi = 0; pi < vpc; pi = pi + 1 {
    let pv = c.region.param_values[pi]
    if ctx.needed[pv.index] {
      let mty = lower_type(ctx.fname, "eh payload", c.payload_types[pi])
      emit_let(
        ctx,
        clause_stmts,
        pv,
        @moon_ast.EhUnpackPayload(args_var, pi, mty),
      )
    }
  }
  for j = 0; j < ctx.state_types.length(); j = j + 1 {
    let pv = c.region.param_values[vpc + j]
    if ctx.needed[pv.index] {
      emit_let(
        ctx,
        clause_stmts,
        pv,
        @moon_ast.Var(local_name(ctx.state_local(j))),
      )
    }
  }
  work.push(
    LTryCatchFinish(
      catches, ci, outs, value_slots, dests2, try_stmts, handler_stmts, tail_stmts,
      clause_stmts, out_stmts, tag_var, args_var, skip_var, idx_var, labeled, moon_label,
      completes,
    ),
  )
  work.push(LRegion(c.region, dests2, clause_stmts, 0))
}

///|
fn lower_legacy_try_body_finish(
  ctx : LowerCtx,
  lbl_id : Int32,
  body : @ssa.Region,
  catches : Array[@ssa.LegacyCatchRegion],
  delegate_skip : Int32?,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  try_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  labeled : Bool,
  moon_label : String,
  completes : Bool,
  body_completes : Bool,
  work : Array[LowerWork],
) -> Bool? raise LowerError {
  if body_completes {
    match body.term {
      @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, try_stmts)
      @ssa.Br(_, _)
      | @ssa.BrTable(_, _, _)
      | @ssa.Return(_)
      | @ssa.Throw(_, _, _)
      | @ssa.Rethrow(_)
      | @ssa.Unreachable => lower_exit(ctx, body, dests2, try_stmts)
    }
  }
  let tag_var = "_eh_tag_" + lbl_id.to_string()
  let args_var = "_eh_args_" + lbl_id.to_string()
  let skip_var = "_eh_skip_" + lbl_id.to_string()
  let caught_var = "_eh_caught_" + lbl_id.to_string()
  let idx_var = "_eh_idx_" + lbl_id.to_string()
  let handler_stmts : Array[@moon_ast.MStmt] = []
  handler_stmts.push(
    @moon_ast.If(
      @moon_ast.Cmp(
        @moon_ast.I32GtS,
        @moon_ast.Var(skip_var),
        @moon_ast.Lit(@moon_ast.MI32(0)),
      ),
      [
        @moon_ast.Raise(
          @moon_ast.EhThrownForward(
            tag_var,
            args_var,
            @moon_ast.Bin(
              @moon_ast.Sub,
              @moon_ast.Var(skip_var),
              @moon_ast.Lit(@moon_ast.MI32(1)),
            ),
          ),
        ),
      ],
      [],
    ),
  )
  match delegate_skip {
    Some(skip) => {
      handler_stmts.push(
        @moon_ast.Raise(
          @moon_ast.EhThrownForward(
            tag_var,
            args_var,
            @moon_ast.Lit(@moon_ast.MI32(skip)),
          ),
        ),
      )
      Some(
        lower_legacy_try_emit_done(
          ctx, outs, value_slots, try_stmts, handler_stmts, out_stmts, tag_var, args_var,
          skip_var, labeled, moon_label, completes,
        ),
      )
    }
    None => {
      if ctx.mem_data_mode == 2 {
        handler_stmts.push(
          @moon_ast.Assign(
            @moon_ast.Var("_w2m_mem_data"),
            @moon_ast.Field(@moon_ast.Field(@moon_ast.Var("rt"), "mem"), "data"),
          ),
        )
      }
      let mut has_catch_all = false
      let mut has_tagged = false
      let mut uses_rethrow = false
      for c in catches {
        match c.tag {
          None => has_catch_all = true
          Some(_) => has_tagged = true
        }
        if region_uses_rethrow(c.region, lbl_id) {
          uses_rethrow = true
        }
      }
      if !has_catch_all || uses_rethrow {
        handler_stmts.push(
          @moon_ast.Let(
            caught_var,
            @moon_ast.EhThrownForward(
              tag_var,
              args_var,
              @moon_ast.Lit(@moon_ast.MI32(0)),
            ),
          ),
        )
      }
      if has_tagged {
        handler_stmts.push(
          @moon_ast.Let(idx_var, @moon_ast.EhTagMatchIndex(tag_var)),
        )
      }
      let tail_stmts : Array[@moon_ast.MStmt] = if has_catch_all {
        []
      } else {
        [@moon_ast.Raise(@moon_ast.Var(caught_var))]
      }
      if catches.is_empty() {
        for s in tail_stmts {
          handler_stmts.push(s)
        }
        Some(
          lower_legacy_try_emit_done(
            ctx, outs, value_slots, try_stmts, handler_stmts, out_stmts, tag_var,
            args_var, skip_var, labeled, moon_label, completes,
          ),
        )
      } else {
        lower_legacy_try_push_catch(
          ctx,
          catches,
          catches.length() - 1,
          outs,
          value_slots,
          dests2,
          try_stmts,
          handler_stmts,
          tail_stmts,
          out_stmts,
          tag_var,
          args_var,
          skip_var,
          idx_var,
          labeled,
          moon_label,
          completes,
          work,
        )
        None
      }
    }
  }
}

///|
fn lower_legacy_try_catch_finish(
  ctx : LowerCtx,
  catches : Array[@ssa.LegacyCatchRegion],
  ci : Int32,
  outs : Array[@ssa.ValueId],
  value_slots : Array[String],
  dests2 : Array[BranchDest],
  try_stmts : Array[@moon_ast.MStmt],
  handler_stmts : Array[@moon_ast.MStmt],
  tail_stmts : Array[@moon_ast.MStmt],
  clause_stmts : Array[@moon_ast.MStmt],
  out_stmts : Array[@moon_ast.MStmt],
  tag_var : String,
  args_var : String,
  skip_var : String,
  idx_var : String,
  labeled : Bool,
  moon_label : String,
  completes : Bool,
  c_completes : Bool,
  work : Array[LowerWork],
) -> Bool? raise LowerError {
  let c = catches[ci]
  if c_completes {
    match c.region.term {
      @ssa.Yield(args) => emit_exit_copies(ctx, value_slots, args, clause_stmts)
      @ssa.Br(_, _)
      | @ssa.BrTable(_, _, _)
      | @ssa.Return(_)
      | @ssa.Throw(_, _, _)
      | @ssa.Rethrow(_)
      | @ssa.Unreachable => lower_exit(ctx, c.region, dests2, clause_stmts)
    }
  }
  let next_tail : Array[@moon_ast.MStmt] = match c.tag {
    None => clause_stmts
    Some(tag) =>
      [
        @moon_ast.If(
          @moon_ast.Cmp(
            @moon_ast.I32Eq,
            @moon_ast.Var(idx_var),
            @moon_ast.Lit(@moon_ast.MI32(tag)),
          ),
          clause_stmts,
          tail_stmts,
        ),
      ]
  }
  if ci > 0 {
    lower_legacy_try_push_catch(
      ctx,
      catches,
      ci - 1,
      outs,
      value_slots,
      dests2,
      try_stmts,
      handler_stmts,
      next_tail,
      out_stmts,
      tag_var,
      args_var,
      skip_var,
      idx_var,
      labeled,
      moon_label,
      completes,
      work,
    )
    None
  } else {
    for s in next_tail {
      handler_stmts.push(s)
    }
    Some(
      lower_legacy_try_emit_done(
        ctx, outs, value_slots, try_stmts, handler_stmts, out_stmts, tag_var, args_var,
        skip_var, labeled, moon_label, completes,
      ),
    )
  }
}
