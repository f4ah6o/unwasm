///|
/// lower の事前検査・ラベル走査・liveness 解析。
///
/// 目的:
/// 1. 不正な IR で panic せず `LowerError` を返す（§1.6）。検証は
///    「型・スコープ・arity・状態レイアウト・分岐ターゲット」を網羅する。
/// 2. コード生成で未使用ラベル・未使用変数を出さないために、
///    (a) 分岐が実際に使うラベルだけを `label_used` に記録し、
///    (b) 「値を実体化する必要があるか」（needed）と
///    「可変 local の slot が実際に読まれるか」（slot_read）を不動点で求める。
///
/// needed/slot_read の意味:
/// - `needed[v]`: v の定義文（let / param 束縛 / slot 読み）を生成し、その名前が
///   後続の生成コードから参照される。
/// - `slot_read[idx]`: `l_<idx>` を宣言する必要がある（local.set / local.tee の
///   即時更新・初期化・loop 先頭の読み出しが対象。Phase 12c で分岐/出口の状態
///   コピーは廃止したため、状態引数を needed にしない）。
/// どちらも単調に真へ増える不動点で、反復回数は値数 + local 数で抑えられる。

///|
/// 検証用の分岐ターゲット情報（可視ラベルのスタック要素）。
priv struct TargetInfo {
  label : Int32
  kind : DestKind
  params : Array[@ssa.SType]
  results : Array[@ssa.SType]
}

///|
fn target_expected_types(t : TargetInfo) -> Array[@ssa.SType] {
  match t.kind {
    KLoop => t.params
    KBlock | KIf => t.results
  }
}

///|
fn dest_kind_of(rkind : LRKind) -> DestKind {
  match rkind {
    LBlock => KBlock
    LLoop => KLoop
    LIf => KIf
    LBody => KBlock
  }
}

///|
/// 型列の完全一致（順序込み）。
fn type_lists_equal(a : Array[@ssa.SType], b : Array[@ssa.SType]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i, ty in a {
    if ty != b[i] {
      return false
    }
  }
  true
}

///|
/// `op` が正常に後続へ抜けるか（構造 op は子領域の完了性を見る）。
/// 到達不能コードの解析・生成を打ち切るために使う（design §5.5）。
/// 深い入れ子（block.wast の巨大な if/block 連鎖）で再帰が指数爆発しないよう、
/// 領域完了性・自己ラベル脱出を LowerCtx 単位のキャッシュでメモ化する。
fn op_falls_through_from_cache(
  op : @ssa.Op,
  cache : Map[(Int32, Int32), Bool],
) -> Bool {
  match op.kind {
    @ssa.Block(_, child, _) =>
      match child.label {
        Some(l) => cache.get((l.index, 0)).unwrap_or(false)
        None => false
      }
    @ssa.Loop(_, child, _) =>
      match child.label {
        Some(l) => cache.get((l.index, 0)).unwrap_or(false)
        None => false
      }
    @ssa.If(_, _, then_region, else_region, _) => {
      let t = match then_region.label {
        Some(l) => cache.get((l.index, 0)).unwrap_or(false)
        None => false
      }
      let e = match else_region.label {
        Some(l) => cache.get((l.index, 1)).unwrap_or(false)
        None => false
      }
      t || e
    }
    @ssa.LegacyTry(_, body, catches, _, _) => {
      let b = match body.label {
        Some(l) => cache.get((l.index, 0)).unwrap_or(false)
        None => false
      }
      if b {
        return true
      }
      for i, c in catches {
        let cb = match c.region.label {
          Some(l) => cache.get((l.index, i + 1)).unwrap_or(false)
          None => false
        }
        if cb {
          return true
        }
      }
      false
    }
    _ => true
  }
}

///|
fn op_falls_through_cached(
  op : @ssa.Op,
  cache : Map[(Int32, Int32), Bool],
) -> Bool {
  match op.kind {
    @ssa.Block(_, child, _) => region_completes_cached(child, false, 0, cache)
    @ssa.Loop(_, child, _) => region_completes_cached(child, true, 0, cache)
    @ssa.If(_, _, then_region, else_region, _) =>
      region_completes_cached(then_region, false, 0, cache) ||
      region_completes_cached(else_region, false, 1, cache)
    @ssa.LegacyTry(_, body, catches, _, _) => {
      if region_completes_cached(body, false, 0, cache) {
        return true
      }
      for i, c in catches {
        if region_completes_cached(c.region, false, i + 1, cache) {
          return true
        }
      }
      false
    }
    _ => true
  }
}

///|
/// ターゲットがラベル `label` を指すか。
fn target_is_label(target : @ssa.BranchTarget, label : Int32) -> Bool {
  match target {
    @ssa.Function => false
    @ssa.Label(l) => l.index == label
  }
}

///|
/// 領域の op 列だけを反復走査し、ラベル `label` への到達可能な分岐があるか
/// （領域自身の終端は見ない。完了性の判定で使う）。
/// 呼び出し時点で全子領域の完了性が `cache` に入っていることを前提とする。
fn region_ops_target_label_cached(
  root_region : @ssa.Region,
  label : Int32,
  cache : Map[(Int32, Int32), Bool],
) -> Bool {
  // (region, check_term): root_region は終端を見ないが、子領域は終端も見る。
  let stack : Array[(@ssa.Region, Bool)] = [(root_region, false)]
  while stack.length() > 0 {
    let (region, check_term) = stack.pop().unwrap()
    let mut all_complete = true
    for op in region.ops {
      match op.kind {
        @ssa.BrIf(_, target, _) =>
          if target_is_label(target, label) {
            return true
          }
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
          stack.push((child, true))
        @ssa.If(_, _, then_region, else_region, _) => {
          stack.push((else_region, true))
          stack.push((then_region, true))
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for i = catches.length() - 1; i >= 0; i = i - 1 {
            stack.push((catches[i].region, true))
          }
          stack.push((body, true))
        }
        _ => ()
      }
      if !op_falls_through_from_cache(op, cache) {
        all_complete = false
        break
      }
    }
    if check_term && all_complete {
      match region.term {
        @ssa.Br(l, _) => if l.index == label { return true }
        @ssa.BrTable(_, targets, _) =>
          for target in targets {
            if target_is_label(target, label) {
              return true
            }
          }
        _ => ()
      }
    }
  }
  false
}

///|
/// 領域が「後続へ抜ける経路」を持つか（design §5.5 の伝播表を入れ子分岐まで
/// 正しく扱う版）。反復 postorder で子領域から順にキャッシュを埋める。
fn region_completes_cached(
  root_region : @ssa.Region,
  root_is_loop : Bool,
  root_tag : Int32,
  cache : Map[(Int32, Int32), Bool],
) -> Bool {
  match root_region.label {
    Some(l) =>
      match cache.get((l.index, root_tag)) {
        Some(v) => return v
        None => ()
      }
    None => ()
  }
  let stack : Array[(@ssa.Region, Bool, Int32, Bool)] = [
    (root_region, root_is_loop, root_tag, false),
  ]
  let mut last_result = false
  while stack.length() > 0 {
    let (region, is_loop, tag, expanded) = stack.pop().unwrap()
    let key = match region.label {
      Some(l) => Some((l.index, tag))
      None => None
    }
    if !expanded {
      match key {
        Some(k) =>
          match cache.get(k) {
            Some(v) => {
              last_result = v
              continue
            }
            None => ()
          }
        None => ()
      }
      stack.push((region, is_loop, tag, true))
      for op in region.ops {
        match op.kind {
          @ssa.Block(_, child, _) => stack.push((child, false, 0, false))
          @ssa.Loop(_, child, _) => stack.push((child, true, 0, false))
          @ssa.If(_, _, then_region, else_region, _) => {
            stack.push((else_region, false, 1, false))
            stack.push((then_region, false, 0, false))
          }
          @ssa.LegacyTry(_, body, catches, _, _) => {
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              stack.push((catches[i].region, false, i + 1, false))
            }
            stack.push((body, false, 0, false))
          }
          _ => ()
        }
      }
      continue
    }
    let mut all_complete = true
    for op in region.ops {
      if !op_falls_through_from_cache(op, cache) {
        all_complete = false
        break
      }
    }
    // 入れ子領域からの自己ラベル脱出（Block/If のみ）。
    let mut result = false
    match region.label {
      Some(l) =>
        if !is_loop && region_ops_target_label_cached(region, l.index, cache) {
          result = true
        }
      None => ()
    }
    if !result {
      result = if !all_complete {
        false
      } else {
        match region.term {
          @ssa.Yield(_) => true
          @ssa.Br(l, _) =>
            match region.label {
              Some(self) => !is_loop && self.index == l.index
              None => false
            }
          @ssa.BrTable(_, targets, _) =>
            match region.label {
              Some(self) => {
                let mut escapes = false
                for target in targets {
                  match target {
                    @ssa.Label(tl) =>
                      if tl.index == self.index && !is_loop {
                        escapes = true
                      }
                    @ssa.Function => ()
                  }
                }
                escapes
              }
              None => false
            }
          _ => false
        }
      }
    }
    match key {
      Some(k) => cache[k] = result
      None => ()
    }
    last_result = result
  }
  last_result
}

///|
fn contains_label(labels : Array[Int32], idx : Int32) -> Bool {
  for l in labels {
    if l == idx {
      return true
    }
  }
  false
}

///|
// ---------------------------------------------------------------------------
// 検証
// ---------------------------------------------------------------------------

///|
fn validate_func(ctx : LowerCtx) -> Unit raise LowerError {
  for i, ty in ctx.f.params {
    let _ = lower_type(ctx.fname, "param \{i}", ty)
  }
  for i, ty in ctx.f.results {
    let _ = lower_type(ctx.fname, "result \{i}", ty)
  }
  for idx in ctx.f.mutable_locals {
    let _ = lower_type(
      ctx.fname,
      "mutable local l_\{idx}",
      local_type_at(ctx.f, ctx.p_count, idx),
    )
  }
  validate_region(ctx, ctx.f.body, LBody, [], false)
}

///|
fn check_arg_types(
  ctx : LowerCtx,
  args : Array[@ssa.ValueId],
  expected : Array[@ssa.SType],
  what : String,
) -> Unit raise LowerError {
  if args.length() != expected.length() {
    raise LowerError(
      "\{what}: \{args.length()} argument(s), expected \{expected.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  for i, arg in args {
    check_value_id(arg, ctx.n_values, "\{what} argument in \{ctx.fname}")
    check_value_type(ctx.fname, ctx.f, arg, expected[i], "\{what} argument")
    if !is_lowerable_type(expected[i]) {
      raise LowerError(
        "\{what}: argument \{i} type \{ssa_type_name(expected[i])} is not lowerable in phase 4 (in \{ctx.fname})",
      )
    }
  }
}

///|
fn check_out_types(
  ctx : LowerCtx,
  outs : Array[@ssa.ValueId],
  results : Array[@ssa.SType],
  what : String,
) -> Unit raise LowerError {
  if outs.length() != results.length() {
    raise LowerError(
      "\{what}: \{outs.length()} output(s), expected \{results.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  for i, out in outs {
    check_value_id(out, ctx.n_values, "\{what} output in \{ctx.fname}")
    check_value_type(ctx.fname, ctx.f, out, results[i], "\{what} output")
    if !is_lowerable_type(results[i]) {
      raise LowerError(
        "\{what}: output \{i} type \{ssa_type_name(results[i])} is not lowerable in phase 4 (in \{ctx.fname})",
      )
    }
  }
}

///|
fn check_values_match(
  ctx : LowerCtx,
  values : Array[@ssa.ValueId],
  types : Array[@ssa.SType],
  what : String,
) -> Unit raise LowerError {
  check_arg_types(ctx, values, types, what)
}

///|
fn resolve_target(
  ctx : LowerCtx,
  stack : Array[TargetInfo],
  target : @ssa.BranchTarget,
  what : String,
) -> Array[@ssa.SType] raise LowerError {
  match target {
    @ssa.Function => {
      let expected : Array[@ssa.SType] = []
      for ty in ctx.f.results {
        expected.push(ty)
      }
      for ty in ctx.state_types {
        expected.push(ty)
      }
      expected
    }
    @ssa.Label(label) => {
      let mut i = stack.length() - 1
      while i >= 0 {
        let entry = stack[i]
        if entry.label == label.index {
          return target_expected_types(entry)
        }
        i = i - 1
      }
      raise LowerError(
        "\{what}: label L\{label.index} is not visible (self or outer regions only) in \{ctx.fname}",
      )
    }
  }
}

///|
fn register_label(
  ctx : LowerCtx,
  label : @ssa.LabelId,
  allow_duplicate : Bool,
) -> Unit raise LowerError {
  match ctx.seen_labels.get(label.index) {
    Some(_) =>
      if !allow_duplicate {
        raise LowerError("duplicate label L\{label.index} in \{ctx.fname}")
      }
    None => ctx.seen_labels[label.index] = true
  }
}

///|
fn register_struct_pos(ctx : LowerCtx, pos : Int32) -> Unit raise LowerError {
  match ctx.struct_pos.get(pos) {
    Some(_) =>
      raise LowerError(
        "duplicate structural op pos \{pos} in \{ctx.fname} (result slot names would collide)",
      )
    None => ctx.struct_pos[pos] = true
  }
}

///|
priv enum ValidateTask {
  EnterRegion(@ssa.Region, LRKind, Bool)
  RunOp(@ssa.Op)
  RunTerm(@ssa.Region, LRKind)
  CheckOuts(Array[@ssa.ValueId], Array[@ssa.SType], String)
  PopTarget
}

///|
fn validate_region(
  ctx : LowerCtx,
  root_region : @ssa.Region,
  root_rkind : LRKind,
  root_stack : Array[TargetInfo],
  root_allow_duplicate_label : Bool,
) -> Unit raise LowerError {
  let n_state = ctx.state_types.length()
  let stack = root_stack.copy()
  let tasks : Array[ValidateTask] = [
    EnterRegion(root_region, root_rkind, root_allow_duplicate_label),
  ]
  while tasks.length() > 0 {
    let task = tasks.pop().unwrap()
    match task {
      PopTarget => {
        let _ = stack.pop()
      }
      CheckOuts(outs, tys, what) => check_out_types(ctx, outs, tys, what)
      RunTerm(region, rkind) => validate_terminator(ctx, region, rkind, stack)
      RunOp(op) => validate_op(ctx, op, stack, tasks)
      EnterRegion(region, rkind, allow_duplicate_label) => {
        match rkind {
          LBody =>
            if region.results.length() != ctx.f.results.length() ||
              region.value_result_count != ctx.f.results.length() {
              raise LowerError(
                "invalid function-body region results (\{region_shape(region)}) in \{ctx.fname}",
              )
            }
          LBlock | LLoop | LIf => {
            if region.value_param_count < 0 ||
              region.value_param_count > region.params.length() {
              raise LowerError(
                "invalid value_param_count \{region.value_param_count} (\{region_shape(region)}) in \{ctx.fname}",
              )
            }
            if region.params.length() != region.value_param_count + n_state {
              raise LowerError(
                "region params arity \{region.params.length()} != value_param_count \{region.value_param_count} + mutable_locals \{n_state} (\{region_shape(region)}) in \{ctx.fname}",
              )
            }
            if region.value_result_count < 0 ||
              region.value_result_count > region.results.length() {
              raise LowerError(
                "invalid value_result_count \{region.value_result_count} (\{region_shape(region)}) in \{ctx.fname}",
              )
            }
            if region.results.length() != region.value_result_count + n_state {
              raise LowerError(
                "region results arity \{region.results.length()} != value_result_count \{region.value_result_count} + mutable_locals \{n_state} (\{region_shape(region)}) in \{ctx.fname}",
              )
            }
            for j, ty in ctx.state_types {
              let p = region.params[region.value_param_count + j]
              if p != ty {
                raise LowerError(
                  "region state param \{j} type \{ssa_type_name(p)} != mutable local type \{ssa_type_name(ty)} in \{ctx.fname}",
                )
              }
              let r = region.results[region.value_result_count + j]
              if r != ty {
                raise LowerError(
                  "region state result \{j} type \{ssa_type_name(r)} != mutable local type \{ssa_type_name(ty)} in \{ctx.fname}",
                )
              }
            }
          }
        }
        if region.param_values.length() != region.params.length() {
          raise LowerError(
            "region param_values length \{region.param_values.length()} != params \{region.params.length()} (\{region_shape(region)}) in \{ctx.fname}",
          )
        }
        for i, pv in region.param_values {
          check_value_id(pv, ctx.n_values, "region param in \{ctx.fname}")
          check_value_type(
            ctx.fname,
            ctx.f,
            pv,
            region.params[i],
            "region param",
          )
          if !is_lowerable_type(region.params[i]) {
            raise LowerError(
              "region param \{i} type \{ssa_type_name(region.params[i])} is not lowerable in phase 4 (in \{ctx.fname})",
            )
          }
        }
        for ty in region.results {
          if !is_lowerable_type(ty) {
            raise LowerError(
              "region result type \{ssa_type_name(ty)} is not lowerable in phase 4 (\{region_shape(region)}) in \{ctx.fname}",
            )
          }
        }
        match region.label {
          Some(label) =>
            match rkind {
              LBody => ()
              _ => {
                register_label(ctx, label, allow_duplicate_label)
                stack.push({
                  label: label.index,
                  kind: dest_kind_of(rkind),
                  params: region.params,
                  results: region.results,
                })
                tasks.push(PopTarget)
              }
            }
          None => ()
        }
        tasks.push(RunTerm(region, rkind))
        let mut idx = region.ops.length() - 1
        while idx >= 0 {
          tasks.push(RunOp(region.ops[idx]))
          idx = idx - 1
        }
      }
    }
  }
}

///|
/// Phase 8: atomic 命令の memarg align 検査（threads 仕様は自然アラインメント
/// への一致を要求する）。Lower は Func 単体で検証できるよう memarg を op に
/// 保持しているため、Root 検証を経ない手組み IR もここで止める。
fn check_lower_atomic_align(
  fname : String,
  what : String,
  expected_align : Int32,
  memarg : @ssa.MemArg,
) -> Unit raise LowerError {
  if memarg.align != expected_align {
    raise LowerError(
      "\{what} alignment \{memarg.align} must equal natural alignment \{expected_align} (in \{fname})",
    )
  }
}

///|
fn validate_op(
  ctx : LowerCtx,
  op : @ssa.Op,
  stack : Array[TargetInfo],
  tasks : Array[ValidateTask],
) -> Unit raise LowerError {
  match op.kind {
    @ssa.Const(lit, out) => {
      check_value_id(out, ctx.n_values, "const output in \{ctx.fname}")
      let ty = const_lit_type(lit)
      if ctx.f.values[out.index] != ty {
        raise LowerError(
          "const output v_\{out.index} has type \{ssa_type_name(ctx.f.values[out.index])}, expected \{ssa_type_name(ty)} (in \{ctx.fname})",
        )
      }
    }
    @ssa.Bin(binop, lhs, rhs, out) => {
      check_value_id(lhs, ctx.n_values, "bin lhs in \{ctx.fname}")
      check_value_id(rhs, ctx.n_values, "bin rhs in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "bin result in \{ctx.fname}")
      let (lhs_ty, rhs_ty, out_ty) = bin_operand_types(binop)
      check_value_type(ctx.fname, ctx.f, lhs, lhs_ty, "bin lhs")
      check_value_type(ctx.fname, ctx.f, rhs, rhs_ty, "bin rhs")
      check_value_type(ctx.fname, ctx.f, out, out_ty, "bin result")
    }
    @ssa.Un(unop, input, out) => {
      check_value_id(input, ctx.n_values, "un input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "un result in \{ctx.fname}")
      let (in_ty, out_ty) = un_operand_types(unop)
      check_value_type(ctx.fname, ctx.f, input, in_ty, "un input")
      check_value_type(ctx.fname, ctx.f, out, out_ty, "un result")
    }
    @ssa.Cmp(cmpop, lhs, rhs, out) => {
      check_value_id(lhs, ctx.n_values, "cmp lhs in \{ctx.fname}")
      check_value_id(rhs, ctx.n_values, "cmp rhs in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "cmp result in \{ctx.fname}")
      let (lhs_ty, rhs_ty, out_ty) = cmp_operand_types(cmpop)
      check_value_type(ctx.fname, ctx.f, lhs, lhs_ty, "cmp lhs")
      check_value_type(ctx.fname, ctx.f, rhs, rhs_ty, "cmp rhs")
      check_value_type(ctx.fname, ctx.f, out, out_ty, "cmp result")
    }
    @ssa.LocalGet(idx, out) => {
      check_local_index(ctx.fname, idx, ctx.n_locals)
      require_mutable_local(ctx.fname, "local.get", idx, ctx.is_mutable)
      check_value_id(out, ctx.n_values, "local.get result in \{ctx.fname}")
      let ty = local_type_at(ctx.f, ctx.p_count, idx)
      check_value_type(ctx.fname, ctx.f, out, ty, "local.get result")
      let _ = lower_type(ctx.fname, "local.get result", ty)
    }
    @ssa.LocalSet(idx, value) => {
      check_local_index(ctx.fname, idx, ctx.n_locals)
      require_mutable_local(ctx.fname, "local.set", idx, ctx.is_mutable)
      check_value_id(value, ctx.n_values, "local.set value in \{ctx.fname}")
      let ty = local_type_at(ctx.f, ctx.p_count, idx)
      check_value_type(ctx.fname, ctx.f, value, ty, "local.set value")
      let _ = lower_type(ctx.fname, "local.set value", ty)
    }
    @ssa.LocalTee(idx, value, out) => {
      check_local_index(ctx.fname, idx, ctx.n_locals)
      require_mutable_local(ctx.fname, "local.tee", idx, ctx.is_mutable)
      check_value_id(value, ctx.n_values, "local.tee value in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "local.tee result in \{ctx.fname}")
      let ty = local_type_at(ctx.f, ctx.p_count, idx)
      check_value_type(ctx.fname, ctx.f, value, ty, "local.tee value")
      check_value_type(ctx.fname, ctx.f, out, ty, "local.tee result")
      let _ = lower_type(ctx.fname, "local.tee result", ty)
    }
    @ssa.Select(cond, then_v, else_v, out) => {
      check_value_id(cond, ctx.n_values, "select condition in \{ctx.fname}")
      check_value_id(then_v, ctx.n_values, "select then value in \{ctx.fname}")
      check_value_id(else_v, ctx.n_values, "select else value in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "select result in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, cond, I32, "select condition")
      let branch_ty = ctx.f.values[then_v.index]
      check_value_type(ctx.fname, ctx.f, else_v, branch_ty, "select else value")
      check_value_type(ctx.fname, ctx.f, out, branch_ty, "select result")
      let _ = lower_type(ctx.fname, "select branch", branch_ty)
    }
    @ssa.Drop(value) =>
      check_value_id(value, ctx.n_values, "drop value in \{ctx.fname}")
    // Phase 7-global: 定義 global の get / set。型は op が持つ `ty` と値型の
    // 一致を検査し、`ty` は lower 可能な scalar / v128 に限る（ref 型は
    // lower_type が LowerError にする）。global 添字は負を拒否する
    // （定義 global の総数は Func 単体からは分からないため上限は検査しない）。
    @ssa.GlobalGet(gidx, ty, out) => {
      validate_global_op(ctx, "global.get result", gidx, ty)
      check_value_id(out, ctx.n_values, "global.get result in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, out, ty, "global.get result")
    }
    @ssa.GlobalSet(gidx, ty, val) => {
      validate_global_op(ctx, "global.set value", gidx, ty)
      check_value_id(val, ctx.n_values, "global.set value in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, val, ty, "global.set value")
    }
    // SIMD S1/S2: v128 入力 → i32（i64x2 は i64）出力。lane は 0..n-1 の
    // 即値（範囲外は LowerError）。
    @ssa.ExtractLane(kind, lane, input, out) => {
      let (in_ty, out_ty, n_lanes) = v128_lane_shape(kind)
      let name = v128_extract_mnemonic(kind)
      check_value_id(input, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, input, in_ty, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, out_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", out_ty)
      if lane < 0 || lane >= n_lanes {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..\{n_lanes - 1} (in \{ctx.fname})",
        )
      }
    }
    // SIMD S2: replace_lane は (v128, scalar) -> v128。scalar は i64x2 のみ
    // i64、他は i32（@ssa の scalar_type が唯一の情報源）。
    @ssa.ReplaceLane(kind, lane, vec, scalar, out) => {
      let (vec_ty, _, n_lanes) = v128_lane_shape(kind)
      let name = v128_lane_kind_name(kind) + ".replace_lane"
      let scalar_ty = kind.scalar_type()
      check_value_id(vec, ctx.n_values, "\{name} vector in \{ctx.fname}")
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, vec, vec_ty, "\{name} vector")
      check_value_type(ctx.fname, ctx.f, scalar, scalar_ty, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, vec_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", vec_ty)
      if lane < 0 || lane >= n_lanes {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..\{n_lanes - 1} (in \{ctx.fname})",
        )
      }
    }
    // SIMD S2: splat は scalar -> v128。
    @ssa.Splat(kind, scalar, out) => {
      let name = v128_lane_kind_name(kind) + ".splat"
      let scalar_ty = kind.scalar_type()
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, scalar, scalar_ty, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // SIMD S2: bitmask / all_true / any_true は v128 -> i32。
    @ssa.Bitmask(kind, input, out) => {
      let name = v128_lane_kind_name(kind) + ".bitmask"
      check_value_id(input, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, input, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, I32, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", I32)
    }
    @ssa.AllTrue(kind, input, out) => {
      let name = v128_lane_kind_name(kind) + ".all_true"
      check_value_id(input, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, input, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, I32, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", I32)
    }
    @ssa.AnyTrue(input, out) => {
      check_value_id(input, ctx.n_values, "v128.any_true input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "v128.any_true output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, input, V128, "v128.any_true input")
      check_value_type(ctx.fname, ctx.f, out, I32, "v128.any_true output")
      let _ = lower_type(ctx.fname, "v128.any_true output", I32)
    }
    // SIMD S4a: v128.bitselect は 3 入力（a, b, mask）すべて V128、出力 V128。
    // 引数順は Wasm のスタック順 a, b, mask をそのまま保持する。
    @ssa.V128Bitselect(a, b, mask, out) => {
      check_value_id(a, ctx.n_values, "v128.bitselect a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "v128.bitselect b in \{ctx.fname}")
      check_value_id(mask, ctx.n_values, "v128.bitselect mask in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "v128.bitselect output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "v128.bitselect a")
      check_value_type(ctx.fname, ctx.f, b, V128, "v128.bitselect b")
      check_value_type(ctx.fname, ctx.f, mask, V128, "v128.bitselect mask")
      check_value_type(ctx.fname, ctx.f, out, V128, "v128.bitselect output")
      let _ = lower_type(ctx.fname, "v128.bitselect output", V128)
    }
    // SIMD S4a: i8x16.shuffle は 16 個の lane 即値（0..31）と 2 入力、出力
    // V128。lane 数・範囲は LowerError で拒否する。
    @ssa.I8x16Shuffle(lanes, a, b, out) => {
      check_value_id(a, ctx.n_values, "i8x16.shuffle a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "i8x16.shuffle b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "i8x16.shuffle output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "i8x16.shuffle a")
      check_value_type(ctx.fname, ctx.f, b, V128, "i8x16.shuffle b")
      check_value_type(ctx.fname, ctx.f, out, V128, "i8x16.shuffle output")
      let _ = lower_type(ctx.fname, "i8x16.shuffle output", V128)
      if lanes.length() != 16 {
        raise LowerError(
          "i8x16.shuffle requires exactly 16 lanes, got \{lanes.length()} (in \{ctx.fname})",
        )
      }
      for lane in lanes {
        if lane < 0 || lane >= 32 {
          raise LowerError(
            "i8x16.shuffle lane \{lane} is out of range 0..31 (in \{ctx.fname})",
          )
        }
      }
    }
    // SIMD S4b/S4d/S4e: ベクタ shift。shape（i8x16/i16x8/i32x4/i64x2）と
    // kind から wasm mnemonic を作り、vec=V128、shift=I32、out=V128 を検証
    // する。シフト量の mod は MoonBit simd ライブラリ側（i8x16 は
    // `shift & 7`、i16x8 は `shift & 15`、i32x4 は `shift & 31`、i64x2 は
    // `shift & 63`）が行うため、IR の i32 値をそのまま渡す（lower で追加の
    // マスクはしない）。
    @ssa.V128Shift(shape, kind, shift, vec, out) => {
      let name = shape.mnemonic(kind)
      check_value_id(shift, ctx.n_values, "\{name} shift in \{ctx.fname}")
      check_value_id(vec, ctx.n_values, "\{name} vector in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, shift, I32, "\{name} shift")
      check_value_type(ctx.fname, ctx.f, vec, V128, "\{name} vector")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // SIMD S4c: v128 整数比較 36 命令。a / b / out はすべて V128（結果は
    // lane マスクの V128 で、i32 0/1 にはならない）。kind ごとの型差は無い。
    // 診断には wasm mnemonic（`i8x16.eq` 等）を使う。
    @ssa.V128Cmp(kind, a, b, out) => {
      let name = kind.name()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // SIMD S4f: narrow / extmul / dot は 2 入力（a, b）と出力が V128、
    // extend / extadd_pairwise は 1 入力（input）と出力が V128。kind ごとの
    // 型差は無い。診断には wasm mnemonic（`i8x16.narrow_i16x8_s` 等）を使う。
    @ssa.V128Narrow(kind, a, b, out) => {
      let name = kind.name()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.V128Extend(kind, v, out) => {
      let name = kind.name()
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.V128ExtMul(kind, a, b, out) => {
      let name = kind.name()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.V128ExtAddPairwise(kind, v, out) => {
      let name = kind.name()
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.V128Dot(a, b, out) => {
      let name = "i32x4.dot_i16x8_s"
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // SIMD S5a: 浮動小数点 SIMD 36 命令。splat は scalar（F32/F64）-> V128、
    // extract_lane は V128 -> F32/F64、replace_lane は (V128, F32/F64) -> V128、
    // 単項・二項は V128 入出力。lane 範囲は f32x4 0..3 / f64x2 0..1 で、
    // 範囲外は LowerError（診断には wasm mnemonic `f32x4.add` 等を使う）。
    @ssa.F32x4Splat(scalar, out) => {
      let name = "f32x4.splat"
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, scalar, F32, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} scalar", F32)
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F64x2Splat(scalar, out) => {
      let name = "f64x2.splat"
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, scalar, F64, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} scalar", F64)
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F32x4ExtractLane(lane, v, out) => {
      let name = "f32x4.extract_lane"
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, F32, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", F32)
      if lane < 0 || lane >= 4 {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..3 (in \{ctx.fname})",
        )
      }
    }
    @ssa.F64x2ExtractLane(lane, v, out) => {
      let name = "f64x2.extract_lane"
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, F64, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", F64)
      if lane < 0 || lane >= 2 {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..1 (in \{ctx.fname})",
        )
      }
    }
    @ssa.F32x4ReplaceLane(lane, v, scalar, out) => {
      let name = "f32x4.replace_lane"
      check_value_id(v, ctx.n_values, "\{name} vector in \{ctx.fname}")
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} vector")
      check_value_type(ctx.fname, ctx.f, scalar, F32, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} scalar", F32)
      let _ = lower_type(ctx.fname, "\{name} output", V128)
      if lane < 0 || lane >= 4 {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..3 (in \{ctx.fname})",
        )
      }
    }
    @ssa.F64x2ReplaceLane(lane, v, scalar, out) => {
      let name = "f64x2.replace_lane"
      check_value_id(v, ctx.n_values, "\{name} vector in \{ctx.fname}")
      check_value_id(scalar, ctx.n_values, "\{name} scalar in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} vector")
      check_value_type(ctx.fname, ctx.f, scalar, F64, "\{name} scalar")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} scalar", F64)
      let _ = lower_type(ctx.fname, "\{name} output", V128)
      if lane < 0 || lane >= 2 {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..1 (in \{ctx.fname})",
        )
      }
    }
    @ssa.F32x4Un(op, v, out) => {
      let name = op.mnemonic()
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F64x2Un(op, v, out) => {
      let name = op.mnemonic()
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F32x4Bin(op, a, b, out) => {
      let name = op.mnemonic()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F64x2Bin(op, a, b, out) => {
      let name = op.mnemonic()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // SIMD S5b: 浮動小数点 SIMD の比較 12 命令と変換 10 命令。比較は a / b /
    // out、変換は v / out がすべて V128（結果は比較が lane マスク、変換が
    // 変換後の V128 で、どちらも int 化しない）。診断には wasm mnemonic
    // （`f32x4.eq` / `f32x4.convert_i32x4_s` 等）を使う。
    @ssa.F32x4Cmp(op, a, b, out) => {
      let name = op.f32x4_mnemonic()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.F64x2Cmp(op, a, b, out) => {
      let name = op.f64x2_mnemonic()
      check_value_id(a, ctx.n_values, "\{name} a in \{ctx.fname}")
      check_value_id(b, ctx.n_values, "\{name} b in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, a, V128, "\{name} a")
      check_value_type(ctx.fname, ctx.f, b, V128, "\{name} b")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    @ssa.V128Convert(kind, v, out) => {
      let name = kind.name()
      check_value_id(v, ctx.n_values, "\{name} input in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, v, V128, "\{name} input")
      check_value_type(ctx.fname, ctx.f, out, V128, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", V128)
    }
    // Phase 7-memory-1: 基本 load。addr は i32、out は kind の結果型
    // （i32/i64/f32/f64）。型・幅の情報源は @ssa.LoadKind 側
    // （`result_type()`）で、lower は再実装しない。
    @ssa.Load(kind, _, addr, out) => {
      let name = kind.mnemonic()
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let out_ty = kind.result_type()
      check_value_type(ctx.fname, ctx.f, out, out_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", out_ty)
    }
    // Phase 7-memory-1: 基本 store。addr は i32、val は kind の値型
    // （sub-width store も元の i32/i64。truncate は Printer が行う）。
    @ssa.Store(kind, _, addr, val) => {
      let name = kind.mnemonic()
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "\{name} value in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let val_ty = kind.value_type()
      check_value_type(ctx.fname, ctx.f, val, val_ty, "\{name} value")
      let _ = lower_type(ctx.fname, "\{name} value", val_ty)
    }
    // SIMD S3b: lane load。addr は i32、vec と out は V128、lane は
    // 0..n-1 の即値（n = 16/8/4/2。範囲外は LowerError）。
    @ssa.LoadLane(kind, _, lane, addr, vec, out) => {
      let name = kind.mnemonic()
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(vec, ctx.n_values, "\{name} vector in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      check_value_type(ctx.fname, ctx.f, vec, V128, "\{name} vector")
      let out_ty = kind.result_type()
      check_value_type(ctx.fname, ctx.f, out, out_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", out_ty)
      let n_lanes = kind.lane_count()
      if lane < 0 || lane >= n_lanes {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..\{n_lanes - 1} (in \{ctx.fname})",
        )
      }
    }
    // SIMD S3b: lane store。addr は i32、値（vec）は V128、lane は
    // 0..n-1 の即値（n = 16/8/4/2。範囲外は LowerError）。
    @ssa.StoreLane(kind, _, lane, addr, vec) => {
      let name = kind.mnemonic()
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(vec, ctx.n_values, "\{name} value in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let val_ty = kind.value_type()
      check_value_type(ctx.fname, ctx.f, vec, val_ty, "\{name} value")
      let _ = lower_type(ctx.fname, "\{name} value", val_ty)
      let n_lanes = kind.lane_count()
      if lane < 0 || lane >= n_lanes {
        raise LowerError(
          "\{name} lane \{lane} is out of range 0..\{n_lanes - 1} (in \{ctx.fname})",
        )
      }
    }
    // Phase 8: atomic 命令。addr は i32、値は shape の結果型（sub-width でも
    // 元の i32/i64）、memarg align は自然アラインメントに一致、wait の
    // expected は wait32=i32 / wait64=i64、timeout は i64、notify は i32。
    @ssa.AtomicLoad(shape, memarg, addr, out) => {
      let name = shape.load_mnemonic()
      check_lower_atomic_align(ctx.fname, name, shape.align_exp(), memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let out_ty = shape.result_type()
      check_value_type(ctx.fname, ctx.f, out, out_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", out_ty)
    }
    @ssa.AtomicStore(shape, memarg, addr, val) => {
      let name = shape.store_mnemonic()
      check_lower_atomic_align(ctx.fname, name, shape.align_exp(), memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "\{name} value in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let val_ty = shape.result_type()
      check_value_type(ctx.fname, ctx.f, val, val_ty, "\{name} value")
      let _ = lower_type(ctx.fname, "\{name} value", val_ty)
    }
    @ssa.AtomicRmw(op, shape, memarg, addr, val, out) => {
      let name = shape.rmw_mnemonic(op)
      check_lower_atomic_align(ctx.fname, name, shape.align_exp(), memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "\{name} value in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let val_ty = shape.result_type()
      check_value_type(ctx.fname, ctx.f, val, val_ty, "\{name} value")
      check_value_type(ctx.fname, ctx.f, out, val_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", val_ty)
    }
    @ssa.AtomicCmpxchg(shape, memarg, addr, expected, replacement, out) => {
      let name = shape.cmpxchg_mnemonic()
      check_lower_atomic_align(ctx.fname, name, shape.align_exp(), memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(expected, ctx.n_values, "\{name} expected in \{ctx.fname}")
      check_value_id(
        replacement,
        ctx.n_values,
        "\{name} replacement in \{ctx.fname}",
      )
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      let val_ty = shape.result_type()
      check_value_type(ctx.fname, ctx.f, expected, val_ty, "\{name} expected")
      check_value_type(
        ctx.fname,
        ctx.f,
        replacement,
        val_ty,
        "\{name} replacement",
      )
      check_value_type(ctx.fname, ctx.f, out, val_ty, "\{name} output")
      let _ = lower_type(ctx.fname, "\{name} output", val_ty)
    }
    @ssa.AtomicWait(kind, memarg, addr, expected, timeout, out) => {
      let name = kind.mnemonic()
      check_lower_atomic_align(ctx.fname, name, kind.align_exp(), memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(expected, ctx.n_values, "\{name} expected in \{ctx.fname}")
      check_value_id(timeout, ctx.n_values, "\{name} timeout in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      check_value_type(
        ctx.fname,
        ctx.f,
        expected,
        kind.expected_type(),
        "\{name} expected",
      )
      check_value_type(ctx.fname, ctx.f, timeout, I64, "\{name} timeout")
      check_value_type(ctx.fname, ctx.f, out, I32, "\{name} output")
    }
    @ssa.AtomicNotify(memarg, addr, count, out) => {
      let name = "memory.atomic.notify"
      check_lower_atomic_align(ctx.fname, name, 2, memarg)
      check_value_id(addr, ctx.n_values, "\{name} address in \{ctx.fname}")
      check_value_id(count, ctx.n_values, "\{name} count in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "\{name} output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, addr, I32, "\{name} address")
      check_value_type(ctx.fname, ctx.f, count, I32, "\{name} count")
      check_value_type(ctx.fname, ctx.f, out, I32, "\{name} output")
    }
    @ssa.AtomicFence => ()
    // Phase 7-bulk: memory.size/grow と bulk memory。memidx は 0 固定を検査し、
    // dataidx は負値のみ検査する（モジュール総数は Func 単体では分からない）。
    // スタック引数と出力は i32 に限る。
    @ssa.MemorySize(memidx, out) => {
      if memidx != 0 {
        raise LowerError(
          "memory.size memory index \{memidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(out, ctx.n_values, "memory.size output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, out, I32, "memory.size output")
    }
    @ssa.MemoryGrow(memidx, delta, out) => {
      if memidx != 0 {
        raise LowerError(
          "memory.grow memory index \{memidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(delta, ctx.n_values, "memory.grow delta in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "memory.grow output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, delta, I32, "memory.grow delta")
      check_value_type(ctx.fname, ctx.f, out, I32, "memory.grow output")
    }
    @ssa.MemoryInit(dataidx, memidx, dst, src, len) => {
      if dataidx < 0 {
        raise LowerError(
          "memory.init data index \{dataidx} is out of range (in \{ctx.fname})",
        )
      }
      if memidx != 0 {
        raise LowerError(
          "memory.init memory index \{memidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "memory.init dst in \{ctx.fname}")
      check_value_id(src, ctx.n_values, "memory.init src in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "memory.init len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "memory.init dst")
      check_value_type(ctx.fname, ctx.f, src, I32, "memory.init src")
      check_value_type(ctx.fname, ctx.f, len, I32, "memory.init len")
    }
    @ssa.DataDrop(dataidx) =>
      if dataidx < 0 {
        raise LowerError(
          "data.drop data index \{dataidx} is out of range (in \{ctx.fname})",
        )
      }
    @ssa.MemoryCopy(dst_mem, src_mem, dst, src, len) => {
      if dst_mem != 0 || src_mem != 0 {
        raise LowerError(
          "memory.copy index dst=\{dst_mem} src=\{src_mem} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "memory.copy dst in \{ctx.fname}")
      check_value_id(src, ctx.n_values, "memory.copy src in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "memory.copy len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "memory.copy dst")
      check_value_type(ctx.fname, ctx.f, src, I32, "memory.copy src")
      check_value_type(ctx.fname, ctx.f, len, I32, "memory.copy len")
    }
    @ssa.MemoryFill(memidx, dst, val, len) => {
      if memidx != 0 {
        raise LowerError(
          "memory.fill memory index \{memidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "memory.fill dst in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "memory.fill val in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "memory.fill len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "memory.fill dst")
      check_value_type(ctx.fname, ctx.f, val, I32, "memory.fill val")
      check_value_type(ctx.fname, ctx.f, len, I32, "memory.fill len")
    }
    // Phase 7-ref/table: 参照型・table 命令の型検査。
    @ssa.RefIsNull(v, out) => {
      check_value_id(v, ctx.n_values, "ref.is_null input in \{ctx.fname}")
      if !@ssa.is_ref_type(ctx.f.values[v.index]) {
        raise LowerError(
          "ref.is_null input has type \{ssa_type_name(ctx.f.values[v.index])}, expected funcref/externref (in \{ctx.fname})",
        )
      }
      check_value_id(out, ctx.n_values, "ref.is_null output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, out, I32, "ref.is_null output")
    }
    @ssa.RefFunc(fidx, out) => {
      if fidx < 0 {
        raise LowerError(
          "ref.func index \{fidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(out, ctx.n_values, "ref.func output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, out, FuncRef, "ref.func output")
    }
    @ssa.TableGet(tidx, ty, index, out) => {
      if tidx < 0 || !@ssa.is_ref_type(ty) {
        raise LowerError(
          "table.get table=\{tidx} type=\{ssa_type_name(ty)} is invalid (in \{ctx.fname})",
        )
      }
      check_value_id(index, ctx.n_values, "table.get index in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "table.get output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, index, I32, "table.get index")
      check_value_type(ctx.fname, ctx.f, out, ty, "table.get output")
    }
    @ssa.TableSet(tidx, ty, index, val) => {
      if tidx < 0 || !@ssa.is_ref_type(ty) {
        raise LowerError(
          "table.set table=\{tidx} type=\{ssa_type_name(ty)} is invalid (in \{ctx.fname})",
        )
      }
      check_value_id(index, ctx.n_values, "table.set index in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "table.set value in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, index, I32, "table.set index")
      check_value_type(ctx.fname, ctx.f, val, ty, "table.set value")
    }
    @ssa.TableSize(tidx, out) => {
      if tidx < 0 {
        raise LowerError(
          "table.size table=\{tidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(out, ctx.n_values, "table.size output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, out, I32, "table.size output")
    }
    @ssa.TableGrow(tidx, ty, init_v, delta, out) => {
      if tidx < 0 || !@ssa.is_ref_type(ty) {
        raise LowerError(
          "table.grow table=\{tidx} type=\{ssa_type_name(ty)} is invalid (in \{ctx.fname})",
        )
      }
      check_value_id(init_v, ctx.n_values, "table.grow init in \{ctx.fname}")
      check_value_id(delta, ctx.n_values, "table.grow delta in \{ctx.fname}")
      check_value_id(out, ctx.n_values, "table.grow output in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, init_v, ty, "table.grow init")
      check_value_type(ctx.fname, ctx.f, delta, I32, "table.grow delta")
      check_value_type(ctx.fname, ctx.f, out, I32, "table.grow output")
    }
    @ssa.TableFill(tidx, ty, dst, val, len) => {
      if tidx < 0 || !@ssa.is_ref_type(ty) {
        raise LowerError(
          "table.fill table=\{tidx} type=\{ssa_type_name(ty)} is invalid (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "table.fill dst in \{ctx.fname}")
      check_value_id(val, ctx.n_values, "table.fill val in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "table.fill len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "table.fill dst")
      check_value_type(ctx.fname, ctx.f, val, ty, "table.fill val")
      check_value_type(ctx.fname, ctx.f, len, I32, "table.fill len")
    }
    @ssa.TableCopy(dst_tidx, src_tidx, dst, src, len) => {
      if dst_tidx < 0 || src_tidx < 0 {
        raise LowerError(
          "table.copy dst=\{dst_tidx} src=\{src_tidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "table.copy dst in \{ctx.fname}")
      check_value_id(src, ctx.n_values, "table.copy src in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "table.copy len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "table.copy dst")
      check_value_type(ctx.fname, ctx.f, src, I32, "table.copy src")
      check_value_type(ctx.fname, ctx.f, len, I32, "table.copy len")
    }
    @ssa.TableInit(eidx, tidx, dst, src, len) => {
      if eidx < 0 || tidx < 0 {
        raise LowerError(
          "table.init elem=\{eidx} table=\{tidx} is out of range (in \{ctx.fname})",
        )
      }
      check_value_id(dst, ctx.n_values, "table.init dst in \{ctx.fname}")
      check_value_id(src, ctx.n_values, "table.init src in \{ctx.fname}")
      check_value_id(len, ctx.n_values, "table.init len in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, dst, I32, "table.init dst")
      check_value_type(ctx.fname, ctx.f, src, I32, "table.init src")
      check_value_type(ctx.fname, ctx.f, len, I32, "table.init len")
    }
    @ssa.ElemDrop(eidx) =>
      if eidx < 0 {
        raise LowerError(
          "elem.drop elem=\{eidx} is out of range (in \{ctx.fname})",
        )
      }
    // Phase 7-call: 同一モジュール内の定義関数への直接呼び出し。args と
    // param_types、results と result_types の型・arity、値 ID の範囲、型の
    // lower 可能性、結果数 0/1、func_idx/sig_id/slot の非負を検証する。
    @ssa.Call(func_idx, sig_id, slot, param_types, result_types, args, results) =>
      validate_call_op(
        ctx, func_idx, sig_id, slot, param_types, result_types, args, results,
      )
    // Phase 7-indirect: funcref table 経由の間接呼び出し。table_idx /
    // type_idx / sig_id の非負、index=I32、args と param_types、results と
    // result_types の型・arity、値 ID の範囲、型の lower 可能性、結果数 0/1 を
    // 検証する。
    @ssa.CallIndirect(
      table_idx,
      type_idx,
      sig_id,
      param_types,
      result_types,
      index,
      args,
      results,
    ) =>
      validate_call_indirect_op(
        ctx, table_idx, type_idx, sig_id, param_types, result_types, index, args,
        results,
      )
    @ssa.BrIf(cond, target, args) => {
      check_value_id(cond, ctx.n_values, "br_if cond in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, cond, I32, "br_if cond")
      let expected = resolve_target(ctx, stack, target, "br_if")
      check_arg_types(ctx, args, expected, "br_if")
    }
    @ssa.Block(entry_args, child, outs) => {
      register_struct_pos(ctx, op.pos)
      check_values_match(ctx, entry_args, child.params, "block entry")
      tasks.push(CheckOuts(outs, child.results, "block"))
      tasks.push(EnterRegion(child, LBlock, false))
    }
    @ssa.Loop(entry_args, child, outs) => {
      register_struct_pos(ctx, op.pos)
      check_values_match(ctx, entry_args, child.params, "loop entry")
      tasks.push(CheckOuts(outs, child.results, "loop"))
      tasks.push(EnterRegion(child, LLoop, false))
    }
    @ssa.LegacyTry(entry_args, body, catches, _, outs) => {
      register_struct_pos(ctx, op.pos)
      check_values_match(ctx, entry_args, body.params, "legacy_try entry")
      tasks.push(CheckOuts(outs, body.results, "legacy_try"))
      let mut ci = catches.length() - 1
      while ci >= 0 {
        tasks.push(EnterRegion(catches[ci].region, LBlock, true))
        ci = ci - 1
      }
      tasks.push(EnterRegion(body, LBlock, false))
    }
    @ssa.If(cond, entry_args, then_region, else_region, outs) => {
      register_struct_pos(ctx, op.pos)
      check_value_id(cond, ctx.n_values, "if cond in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, cond, I32, "if cond")
      if !type_lists_equal(then_region.params, else_region.params) {
        raise LowerError(
          "if arm params \{ssa_types_str(then_region.params)} != \{ssa_types_str(else_region.params)} in \{ctx.fname}",
        )
      }
      if !type_lists_equal(then_region.results, else_region.results) {
        raise LowerError(
          "if arm results \{ssa_types_str(then_region.results)} != \{ssa_types_str(else_region.results)} in \{ctx.fname}",
        )
      }
      if then_region.value_result_count != else_region.value_result_count {
        raise LowerError(
          "if arm value_result_count \{then_region.value_result_count} != \{else_region.value_result_count} in \{ctx.fname}",
        )
      }
      check_values_match(ctx, entry_args, then_region.params, "if entry")
      let shared = match (then_region.label, else_region.label) {
        (Some(a), Some(b)) => a.index == b.index
        _ => false
      }
      tasks.push(CheckOuts(outs, then_region.results, "if"))
      tasks.push(EnterRegion(else_region, LIf, shared))
      tasks.push(EnterRegion(then_region, LIf, false))
    }
  }
}

///|
fn validate_terminator(
  ctx : LowerCtx,
  region : @ssa.Region,
  _rkind : LRKind,
  stack : Array[TargetInfo],
) -> Unit raise LowerError {
  match region.term {
    @ssa.Yield(args) => check_values_match(ctx, args, region.results, "yield")
    @ssa.Return(args) => check_values_match(ctx, args, ctx.f.results, "return")
    @ssa.Throw(_, payload_types, args) =>
      check_values_match(ctx, args, payload_types, "throw payload")
    @ssa.Rethrow(_) => ()
    @ssa.Unreachable => ()
    @ssa.Br(label, args) => {
      let expected = resolve_target(ctx, stack, @ssa.Label(label), "br")
      check_arg_types(ctx, args, expected, "br")
    }
    @ssa.BrTable(index, targets, args) => {
      check_value_id(index, ctx.n_values, "br_table index in \{ctx.fname}")
      check_value_type(ctx.fname, ctx.f, index, I32, "br_table index")
      if targets.length() == 0 {
        raise LowerError(
          "br_table requires at least one target (in \{ctx.fname})",
        )
      }
      let mut common : Array[@ssa.SType] = []
      let mut first = true
      for target in targets {
        let expected = resolve_target(ctx, stack, target, "br_table")
        if first {
          common = expected
          first = false
        } else if !type_lists_equal(expected, common) {
          raise LowerError(
            "br_table target types \{ssa_types_str(expected)} != \{ssa_types_str(common)} (in \{ctx.fname})",
          )
        }
      }
      check_arg_types(ctx, args, common, "br_table")
    }
  }
}

///|
// ---------------------------------------------------------------------------
// 使用ラベルの走査（分岐が実際にターゲットにするラベルだけを label_used に）
// ---------------------------------------------------------------------------

///|
fn scan_labels_func(ctx : LowerCtx) -> Unit {
  scan_labels_region(ctx, ctx.f.body, [])
}

///|
fn scan_labels_target(
  ctx : LowerCtx,
  target : @ssa.BranchTarget,
  labels : Array[Int32],
) -> Unit {
  match target {
    @ssa.Function => ()
    @ssa.Label(label) =>
      if contains_label(labels, label.index) {
        ctx.label_used[label.index] = true
      }
  }
}

///|
priv struct ScanLabelFrame {
  region : @ssa.Region
  mut idx : Int32
  mut all_complete : Bool
  mut entered : Bool
  mut pushed : Bool
}

///|
fn scan_labels_region(
  ctx : LowerCtx,
  root_region : @ssa.Region,
  labels : Array[Int32],
) -> Unit {
  let frames : Array[ScanLabelFrame] = [
    {
      region: root_region,
      idx: 0,
      all_complete: true,
      entered: false,
      pushed: false,
    },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if !frame.entered {
      frame.entered = true
      match frame.region.label {
        Some(label) => {
          labels.push(label.index)
          frame.pushed = true
        }
        None => ()
      }
    }
    if !frame.all_complete || frame.idx >= frame.region.ops.length() {
      let done = frames.pop().unwrap()
      if done.all_complete {
        match done.region.term {
          @ssa.Br(label, _) =>
            if contains_label(labels, label.index) {
              ctx.label_used[label.index] = true
            }
          @ssa.BrTable(_, targets, _) =>
            for target in targets {
              scan_labels_target(ctx, target, labels)
            }
          _ => ()
        }
      }
      if done.pushed {
        let _ = labels.pop()
      }
      continue
    }
    let op = frame.region.ops[frame.idx]
    frame.idx += 1
    if !op_falls_through_cached(op, ctx.completes_cache) {
      frame.all_complete = false
    }
    match op.kind {
      @ssa.BrIf(_, target, _) => scan_labels_target(ctx, target, labels)
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        frames.push({
          region: child,
          idx: 0,
          all_complete: true,
          entered: false,
          pushed: false,
        })
      @ssa.If(_, _, then_region, else_region, _) => {
        frames.push({
          region: else_region,
          idx: 0,
          all_complete: true,
          entered: false,
          pushed: false,
        })
        frames.push({
          region: then_region,
          idx: 0,
          all_complete: true,
          entered: false,
          pushed: false,
        })
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          frames.push({
            region: catches[i].region,
            idx: 0,
            all_complete: true,
            entered: false,
            pushed: false,
          })
        }
        frames.push({
          region: body,
          idx: 0,
          all_complete: true,
          entered: false,
          pushed: false,
        })
      }
      _ => ()
    }
  }
}

///|
// ---------------------------------------------------------------------------
// liveness（needed / slot_read）
// ---------------------------------------------------------------------------

///|
/// 分岐先の「引数消費」を表す解析用情報。
priv struct AnTarget {
  label : Int32
  // 分岐（br/br_if/br_table）でターゲットに渡す Wasm 値の個数と定義点。
  // Block/If: 領域結果の値部分（親 op の out）。Loop: 領域 params の値部分。
  branch_count : Int32
  branch_consume : Array[@ssa.ValueId]
  // 通常出口（Yield）で領域結果として渡す Wasm 値の個数と定義点
  // （= 親 op の out の値部分。Loop では params ではなく results）。
  yield_count : Int32
  yield_consume : Array[@ssa.ValueId]
}

///|
fn analyze(ctx : LowerCtx) -> Unit raise LowerError {
  let max_rounds = ctx.n_values + ctx.n_locals + 8
  let mut rounds = 0
  ctx.changed = true
  while ctx.changed {
    ctx.changed = false
    // 合成 init の値が実体化されるなら、対応する slot を読む。
    for entry in ctx.f.local_inits {
      let (idx, vid) = entry
      if ctx.needed[vid.index] {
        ctx.mark_slot_read(idx)
      }
    }
    analyze_body(ctx)
    rounds = rounds + 1
    if rounds > max_rounds {
      raise LowerError(
        "lower: liveness analysis did not converge (\{ctx.fname})",
      )
    }
  }
}

///|
fn analyze_body(ctx : LowerCtx) -> Unit raise LowerError {
  if !analyze_region(ctx, ctx.f.body, [], None) {
    return
  }
  match ctx.f.body.term {
    @ssa.Yield(args) | @ssa.Return(args) =>
      for arg in args {
        ctx.mark_needed(arg, "function result")
      }
    @ssa.BrTable(index, targets, args) => {
      ctx.mark_needed(index, "br_table index")
      for target in targets {
        analyze_branch_args(ctx, target, args, [])
      }
    }
    @ssa.Br(_, args) =>
      for arg in args {
        ctx.mark_needed(arg, "function-body br")
      }
    @ssa.Throw(_, _, args) =>
      for arg in args {
        ctx.mark_needed(arg, "throw payload")
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
}

///|
fn analyze_branch_args(
  ctx : LowerCtx,
  target : @ssa.BranchTarget,
  args : Array[@ssa.ValueId],
  stack : Array[AnTarget],
) -> Unit raise LowerError {
  match target {
    @ssa.Function =>
      for i = 0; i < ctx.f.results.length(); i = i + 1 {
        ctx.mark_needed(args[i], "branch result")
      }
    @ssa.Label(label) => {
      let mut i = stack.length() - 1
      while i >= 0 {
        let entry = stack[i]
        if entry.label == label.index {
          for k = 0; k < entry.branch_count; k = k + 1 {
            if ctx.needed[entry.branch_consume[k].index] {
              ctx.mark_needed(args[k], "branch value argument")
            }
          }
          // Phase 12c: 状態 slot は LocalSet/LocalTee が即時更新するため、
          // 分岐・出口で状態引数を slot へ書き戻さない（emit_exit_copies）。
          // よって分岐引数の状態部分は実体化也不要。
          return
        }
        i = i - 1
      }
      // 検証済みなら到達しない。念のため LowerError にする。
      raise LowerError(
        "invalid SSA: label L\{label.index} is not visible during liveness analysis in \{ctx.fname}",
      )
    }
  }
}

///|
priv enum AnWork {
  AnEnter(@ssa.Region, AnTarget?)
  AnOps(@ssa.Region, AnTarget?, Int32, Bool) // region, self, idx, all_complete
  AnFinishStructural(
    Array[@ssa.ValueId],
    @ssa.Region,
    Array[@ssa.ValueId],
    Bool,
  )
  AnFinishIf(Array[@ssa.ValueId], @ssa.Region, @ssa.Region, Array[@ssa.ValueId])
  AnFinishTry(Array[@ssa.ValueId], @ssa.Region, Array[@ssa.ValueId])
  AnFinishCatch(@ssa.Region)
}

///|
fn analyze_region(
  ctx : LowerCtx,
  root_region : @ssa.Region,
  stack : Array[AnTarget],
  root_self : AnTarget?,
) -> Bool raise LowerError {
  let work : Array[AnWork] = [AnEnter(root_region, root_self)]
  let mut root_complete = true
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      AnFinishStructural(entry_args, child, outs, is_loop) => {
        let _ = work.pop()
        let vpc = child.value_param_count
        let vrc = child.value_result_count
        let labeled = match child.label {
          Some(label) =>
            match ctx.label_used.get(label.index) {
              Some(_) => true
              None => false
            }
          None => false
        }
        if is_loop && labeled {
          for i = 0; i < vpc; i = i + 1 {
            if ctx.needed[child.param_values[i].index] {
              ctx.mark_needed(entry_args[i], "loop entry argument")
            }
          }
          for j = 0; j < ctx.state_types.length(); j = j + 1 {
            let pv = child.param_values[vpc + j]
            if ctx.needed[pv.index] {
              ctx.mark_slot_read(ctx.state_local(j))
            }
          }
        } else {
          for i, pv in child.param_values {
            if ctx.needed[pv.index] {
              ctx.mark_needed(entry_args[i], "region entry argument")
            }
          }
        }
        analyze_structural_out(ctx, outs, vrc)
      }
      AnFinishIf(entry_args, then_region, else_region, outs) => {
        let _ = work.pop()
        let vrc = then_region.value_result_count
        for i, pv in then_region.param_values {
          if ctx.needed[pv.index] {
            ctx.mark_needed(entry_args[i], "if entry argument")
          }
        }
        for i, pv in else_region.param_values {
          if ctx.needed[pv.index] {
            ctx.mark_needed(entry_args[i], "if entry argument")
          }
        }
        analyze_structural_out(ctx, outs, vrc)
      }
      AnFinishCatch(c_region) => {
        let _ = work.pop()
        for j = 0; j < ctx.state_types.length(); j = j + 1 {
          let pv = c_region.param_values[c_region.value_param_count + j]
          if ctx.needed[pv.index] {
            ctx.mark_slot_read(ctx.state_local(j))
          }
        }
      }
      AnFinishTry(entry_args, body, outs) => {
        let _ = work.pop()
        let vrc = body.value_result_count
        for i, pv in body.param_values {
          if ctx.needed[pv.index] {
            ctx.mark_needed(entry_args[i], "legacy_try entry argument")
          }
        }
        analyze_structural_out(ctx, outs, vrc)
      }
      AnEnter(region, self) => {
        let _ = work.pop()
        match self {
          Some(target) => stack.push(target)
          None => ()
        }
        work.push(AnOps(region, self, 0, true))
      }
      AnOps(region, self, idx, all_complete) => {
        if !all_complete || idx >= region.ops.length() {
          let _ = work.pop()
          if self is None {
            root_complete = all_complete
          } else if all_complete {
            match region.term {
              @ssa.Yield(args) =>
                match self {
                  Some(target) =>
                    for k = 0; k < target.yield_count; k = k + 1 {
                      if ctx.needed[target.yield_consume[k].index] {
                        ctx.mark_needed(args[k], "yield value")
                      }
                    }
                  None => ()
                }
              @ssa.Br(label, args) =>
                analyze_branch_args(ctx, @ssa.Label(label), args, stack)
              @ssa.BrTable(index, targets, args) => {
                ctx.mark_needed(index, "br_table index")
                for target in targets {
                  analyze_branch_args(ctx, target, args, stack)
                }
              }
              @ssa.Return(args) =>
                for arg in args {
                  ctx.mark_needed(arg, "return value")
                }
              @ssa.Throw(_, _, args) =>
                for arg in args {
                  ctx.mark_needed(arg, "throw payload")
                }
              @ssa.Rethrow(_) | @ssa.Unreachable => ()
            }
          }
          if self is Some(_) {
            let _ = stack.pop()
          }
          continue
        }
        let op = region.ops[idx]
        let next_complete = op_falls_through_cached(op, ctx.completes_cache)
        work[top] = AnOps(region, self, idx + 1, next_complete)
        match op.kind {
          @ssa.Block(entry_args, child, outs) => {
            let vrc = child.value_result_count
            let consume : Array[@ssa.ValueId] = []
            for i = 0; i < vrc; i = i + 1 {
              consume.push(outs[i])
            }
            let child_self : AnTarget = {
              label: match child.label {
                Some(label) => label.index
                None => -1
              },
              branch_count: vrc,
              branch_consume: consume,
              yield_count: vrc,
              yield_consume: consume,
            }
            work.push(AnFinishStructural(entry_args, child, outs, false))
            work.push(AnEnter(child, Some(child_self)))
          }
          @ssa.Loop(entry_args, child, outs) => {
            match ctx.loop_store_sink_plan.get(op.pos) {
              Some(entry) => {
                ctx.mark_needed(entry.value_out, "loop store sink value")
                match entry.addr_outer {
                  Some(a) => ctx.mark_needed(a, "loop store sink address")
                  None => ()
                }
              }
              None => ()
            }
            let vpc = child.value_param_count
            let vrc = child.value_result_count
            let consume : Array[@ssa.ValueId] = []
            for i = 0; i < vpc; i = i + 1 {
              consume.push(child.param_values[i])
            }
            let yield_consume : Array[@ssa.ValueId] = []
            for i = 0; i < vrc; i = i + 1 {
              yield_consume.push(outs[i])
            }
            let child_self : AnTarget = {
              label: match child.label {
                Some(label) => label.index
                None => -1
              },
              branch_count: vpc,
              branch_consume: consume,
              yield_count: vrc,
              yield_consume,
            }
            work.push(AnFinishStructural(entry_args, child, outs, true))
            work.push(AnEnter(child, Some(child_self)))
          }
          @ssa.If(cond, entry_args, then_region, else_region, outs) => {
            ctx.mark_needed(cond, "if cond")
            let vrc = then_region.value_result_count
            let consume : Array[@ssa.ValueId] = []
            for i = 0; i < vrc; i = i + 1 {
              consume.push(outs[i])
            }
            let self1 : AnTarget = {
              label: match then_region.label {
                Some(label) => label.index
                None => -1
              },
              branch_count: vrc,
              branch_consume: consume,
              yield_count: vrc,
              yield_consume: consume,
            }
            let self2 : AnTarget = {
              label: match else_region.label {
                Some(label) => label.index
                None => -1
              },
              branch_count: vrc,
              branch_consume: consume,
              yield_count: vrc,
              yield_consume: consume,
            }
            work.push(AnFinishIf(entry_args, then_region, else_region, outs))
            work.push(AnEnter(else_region, Some(self2)))
            work.push(AnEnter(then_region, Some(self1)))
          }
          @ssa.LegacyTry(entry_args, body, catches, _, outs) => {
            let vrc = body.value_result_count
            let consume : Array[@ssa.ValueId] = []
            for i = 0; i < vrc; i = i + 1 {
              consume.push(outs[i])
            }
            let self_target : AnTarget = {
              label: match body.label {
                Some(label) => label.index
                None => -1
              },
              branch_count: vrc,
              branch_consume: consume,
              yield_count: vrc,
              yield_consume: consume,
            }
            work.push(AnFinishTry(entry_args, body, outs))
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              let c = catches[i]
              let c_target : AnTarget = {
                label: match c.region.label {
                  Some(label) => label.index
                  None => -1
                },
                branch_count: vrc,
                branch_consume: consume,
                yield_count: vrc,
                yield_consume: consume,
              }
              work.push(AnFinishCatch(c.region))
              work.push(AnEnter(c.region, Some(c_target)))
            }
            work.push(AnEnter(body, Some(self_target)))
          }
          _ => analyze_op(ctx, op, stack)
        }
      }
    }
  }
  root_complete
}

///|
fn analyze_op(
  ctx : LowerCtx,
  op : @ssa.Op,
  stack : Array[AnTarget],
) -> Unit raise LowerError {
  match op.kind {
    @ssa.Const(_, _) => ()
    @ssa.Bin(binop, lhs, rhs, out) =>
      if bin_may_trap(binop) || ctx.needed[out.index] {
        ctx.mark_needed(lhs, "bin lhs")
        ctx.mark_needed(rhs, "bin rhs")
      }
    // Phase 4/6: 単項・比較は trap しない純粋演算。結果が使われる場合だけ
    // オペランドを実体化する（未使用なら式ごと落とす）。
    // 例外は Phase 6 の trunc 変換（`UnOp::may_trap`）で、結果が未使用でも
    // trap を残すため入力を実体化する（Bin の div/rem と同じ）。
    @ssa.Un(unop, input, out) =>
      if un_may_trap(unop) || ctx.needed[out.index] {
        ctx.mark_needed(input, "un input")
      }
    @ssa.Cmp(_, lhs, rhs, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(lhs, "cmp lhs")
        ctx.mark_needed(rhs, "cmp rhs")
      }
    @ssa.LocalGet(idx, out) =>
      // LocalGet の out は現在の状態値の別名。合成 init 値（slot 吸収）の場合だけ
      // slot 読みが必要になる。それ以外は定義済みの名前を再利用できる。
      if ctx.needed[out.index] && ctx.init_local[out.index] == idx {
        ctx.mark_slot_read(idx)
      }
    @ssa.LocalSet(idx, value) =>
      if ctx.slot_read[idx] {
        ctx.mark_needed(value, "local.set value")
      }
    @ssa.LocalTee(idx, value, out) => {
      if ctx.slot_read[idx] {
        ctx.mark_needed(value, "local.tee value")
      }
      if ctx.needed[out.index] {
        ctx.mark_needed(value, "local.tee result")
      }
    }
    @ssa.Select(cond, then_v, else_v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(cond, "select condition")
        ctx.mark_needed(then_v, "select then value")
        ctx.mark_needed(else_v, "select else value")
      }
    @ssa.Drop(_) => ()
    // Phase 7-global: global.get は入力を持たない読み取り。結果が未使用なら
    // 式ごと落とす（DCE 可。観測可能な効果はない）。global.set は副作用
    // （writes_global）なので常に文を出し、値式を無条件に実体化する。
    @ssa.GlobalGet(_, _, _) => ()
    @ssa.GlobalSet(_, _, val) => ctx.mark_needed(val, "global.set value")
    // SIMD S1/S2: 未使用なら純粋演算として落とす（入力も要求しない）。
    @ssa.ExtractLane(kind, _, input, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(input, "\{v128_extract_mnemonic(kind)} input")
      }
    @ssa.ReplaceLane(kind, _, vec, scalar, out) =>
      if ctx.needed[out.index] {
        let name = v128_lane_kind_name(kind) + ".replace_lane"
        ctx.mark_needed(vec, "\{name} vector")
        ctx.mark_needed(scalar, "\{name} scalar")
      }
    @ssa.Splat(kind, scalar, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(scalar, "\{v128_lane_kind_name(kind)}.splat scalar")
      }
    @ssa.Bitmask(kind, input, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(input, "\{v128_lane_kind_name(kind)}.bitmask input")
      }
    @ssa.AllTrue(kind, input, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(input, "\{v128_lane_kind_name(kind)}.all_true input")
      }
    @ssa.AnyTrue(input, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(input, "v128.any_true input")
      }
    // SIMD S4a: bitselect / shuffle は純粋演算。結果が使われる場合だけ
    // 3 入力（bitselect）または 2 入力（shuffle）を実体化する。
    @ssa.V128Bitselect(a, b, mask, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(a, "v128.bitselect a")
        ctx.mark_needed(b, "v128.bitselect b")
        ctx.mark_needed(mask, "v128.bitselect mask")
      }
    @ssa.I8x16Shuffle(_, a, b, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(a, "i8x16.shuffle a")
        ctx.mark_needed(b, "i8x16.shuffle b")
      }
    // SIMD S4b/S4d/S4e: shift も純粋演算。結果が使われる場合だけ vec と
    // shift を実体化する（未使用なら式ごと落とす）。
    @ssa.V128Shift(shape, kind, shift, vec, out) =>
      if ctx.needed[out.index] {
        let name = shape.mnemonic(kind)
        ctx.mark_needed(shift, "\{name} shift")
        ctx.mark_needed(vec, "\{name} vector")
      }
    // SIMD S4c: v128 整数比較は pure。結果が使われる場合だけ a と b を
    // 実体化する（未使用なら入力の計算ごと式を落とす）。
    @ssa.V128Cmp(kind, a, b, out) =>
      if ctx.needed[out.index] {
        let name = kind.name()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot は pure。
    // 結果が使われる場合だけ入力を実体化する（未使用なら入力の計算ごと式を
    // 落とす）。2 入力は a → b、1 入力は input。
    @ssa.V128Narrow(kind, a, b, out) =>
      if ctx.needed[out.index] {
        let name = kind.name()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    @ssa.V128Extend(kind, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "\{kind.name()} input")
      }
    @ssa.V128ExtMul(kind, a, b, out) =>
      if ctx.needed[out.index] {
        let name = kind.name()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    @ssa.V128ExtAddPairwise(kind, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "\{kind.name()} input")
      }
    @ssa.V128Dot(a, b, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(a, "i32x4.dot_i16x8_s a")
        ctx.mark_needed(b, "i32x4.dot_i16x8_s b")
      }
    // SIMD S5a: 浮動小数点 SIMD 36 命令はすべて pure（may_trap=false、
    // 副作用なし）。結果が使われる場合だけ入力を実体化する（未使用なら
    // 入力の計算ごと式を落とす）。splat は scalar、extract_lane は v、
    // replace_lane は v → scalar、単項は v、二項は a → b。
    @ssa.F32x4Splat(scalar, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(scalar, "f32x4.splat scalar")
      }
    @ssa.F64x2Splat(scalar, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(scalar, "f64x2.splat scalar")
      }
    @ssa.F32x4ExtractLane(_, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "f32x4.extract_lane input")
      }
    @ssa.F64x2ExtractLane(_, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "f64x2.extract_lane input")
      }
    @ssa.F32x4ReplaceLane(_, v, scalar, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "f32x4.replace_lane vector")
        ctx.mark_needed(scalar, "f32x4.replace_lane scalar")
      }
    @ssa.F64x2ReplaceLane(_, v, scalar, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "f64x2.replace_lane vector")
        ctx.mark_needed(scalar, "f64x2.replace_lane scalar")
      }
    @ssa.F32x4Un(op, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "\{op.mnemonic()} input")
      }
    @ssa.F64x2Un(op, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "\{op.mnemonic()} input")
      }
    @ssa.F32x4Bin(op, a, b, out) =>
      if ctx.needed[out.index] {
        let name = op.mnemonic()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    @ssa.F64x2Bin(op, a, b, out) =>
      if ctx.needed[out.index] {
        let name = op.mnemonic()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    // SIMD S5b: 浮動小数点 SIMD の比較 12 命令と変換 10 命令はすべて pure
    // （may_trap=false、副作用なし）。結果が使われる場合だけ入力を実体化する
    // （未使用なら入力の計算ごと式を落とす）。比較は a → b、変換は v。
    @ssa.F32x4Cmp(op, a, b, out) =>
      if ctx.needed[out.index] {
        let name = op.f32x4_mnemonic()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    @ssa.F64x2Cmp(op, a, b, out) =>
      if ctx.needed[out.index] {
        let name = op.f64x2_mnemonic()
        ctx.mark_needed(a, "\{name} a")
        ctx.mark_needed(b, "\{name} b")
      }
    @ssa.V128Convert(kind, v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "\{kind.name()} input")
      }
    // Phase 7-memory-1: load は may_trap のため常に文を出し、addr を無条件に
    // 実体化する（結果が未使用でも境界検査を消さない）。store も may_trap で
    // 常に文を出すため、addr と val の両方を無条件に実体化する
    // （評価順は addr → val。lower_op は ops 配列順のまま）。
    @ssa.Load(_, _, addr, _) => ctx.mark_needed(addr, "load address")
    @ssa.Store(_, _, addr, val) => {
      ctx.mark_needed(addr, "store address")
      ctx.mark_needed(val, "store value")
    }
    // SIMD S3b: lane load / lane store も may_trap のため常に文を出し、addr と
    // vec の両方を無条件に実体化する（評価順は addr → vec → lane）。lane load
    // は出力が未使用でも vec の評価（trap し得る式）を落とさない。
    @ssa.LoadLane(_, _, _, addr, vec, _) => {
      ctx.mark_needed(addr, "load lane address")
      ctx.mark_needed(vec, "load lane vector")
    }
    @ssa.StoreLane(_, _, _, addr, vec) => {
      ctx.mark_needed(addr, "store lane address")
      ctx.mark_needed(vec, "store lane value")
    }
    // Phase 8: atomic 命令は sync・trap・メモリ読み書きの効果を持ち、結果が
    // 未使用でも文を出して順序と副作用を保持する。全入力を無条件に実体化する
    // （addr → val / expected → replacement / expected → timeout の順）。
    @ssa.AtomicLoad(_, _, addr, _) =>
      ctx.mark_needed(addr, "atomic load address")
    @ssa.AtomicStore(_, _, addr, val) => {
      ctx.mark_needed(addr, "atomic store address")
      ctx.mark_needed(val, "atomic store value")
    }
    @ssa.AtomicRmw(_, _, _, addr, val, _) => {
      ctx.mark_needed(addr, "atomic rmw address")
      ctx.mark_needed(val, "atomic rmw value")
    }
    @ssa.AtomicCmpxchg(_, _, addr, expected, replacement, _) => {
      ctx.mark_needed(addr, "atomic cmpxchg address")
      ctx.mark_needed(expected, "atomic cmpxchg expected")
      ctx.mark_needed(replacement, "atomic cmpxchg replacement")
    }
    @ssa.AtomicWait(_, _, addr, expected, timeout, _) => {
      ctx.mark_needed(addr, "atomic wait address")
      ctx.mark_needed(expected, "atomic wait expected")
      ctx.mark_needed(timeout, "atomic wait timeout")
    }
    @ssa.AtomicNotify(_, addr, count, _) => {
      ctx.mark_needed(addr, "atomic notify address")
      ctx.mark_needed(count, "atomic notify count")
    }
    @ssa.AtomicFence => ()
    // Phase 7-bulk: memory.size は純粋読み取り（未使用なら落とす）。
    // memory.grow と bulk 系は副作用・trap を持つため常に文を出し、入力を
    // 無条件に実体化する。memory.grow は失敗しても trap しない。
    @ssa.MemorySize(_, _) => ()
    @ssa.MemoryGrow(_, delta, _) => ctx.mark_needed(delta, "memory.grow delta")
    @ssa.MemoryInit(_, _, dst, src, len) => {
      ctx.mark_needed(dst, "memory.init dst")
      ctx.mark_needed(src, "memory.init src")
      ctx.mark_needed(len, "memory.init len")
    }
    @ssa.DataDrop(_) => ()
    @ssa.MemoryCopy(_, _, dst, src, len) => {
      ctx.mark_needed(dst, "memory.copy dst")
      ctx.mark_needed(src, "memory.copy src")
      ctx.mark_needed(len, "memory.copy len")
    }
    @ssa.MemoryFill(_, dst, val, len) => {
      ctx.mark_needed(dst, "memory.fill dst")
      ctx.mark_needed(val, "memory.fill val")
      ctx.mark_needed(len, "memory.fill len")
    }
    // Phase 7-ref/table: 純粋な参照型命令は使用時のみ入力を要求。table.get は
    // may_trap のため index を常に要求。table.set/grow/fill/copy/init は効果を
    // 持つため入力を無条件に実体化する。elem.drop は入力なし。
    @ssa.RefIsNull(v, out) =>
      if ctx.needed[out.index] {
        ctx.mark_needed(v, "ref.is_null input")
      }
    @ssa.RefFunc(_, _) => ()
    @ssa.TableGet(_, _, index, _) => ctx.mark_needed(index, "table.get index")
    @ssa.TableSet(_, _, index, val) => {
      ctx.mark_needed(index, "table.set index")
      ctx.mark_needed(val, "table.set value")
    }
    @ssa.TableSize(_, _) => ()
    @ssa.TableGrow(_, _, init_v, delta, _) => {
      ctx.mark_needed(init_v, "table.grow init")
      ctx.mark_needed(delta, "table.grow delta")
    }
    @ssa.TableFill(_, _, dst, val, len) => {
      ctx.mark_needed(dst, "table.fill dst")
      ctx.mark_needed(val, "table.fill val")
      ctx.mark_needed(len, "table.fill len")
    }
    @ssa.TableCopy(_, _, dst, src, len) => {
      ctx.mark_needed(dst, "table.copy dst")
      ctx.mark_needed(src, "table.copy src")
      ctx.mark_needed(len, "table.copy len")
    }
    @ssa.TableInit(_, _, dst, src, len) => {
      ctx.mark_needed(dst, "table.init dst")
      ctx.mark_needed(src, "table.init src")
      ctx.mark_needed(len, "table.init len")
    }
    @ssa.ElemDrop(_) => ()
    // Phase 7-call: call は calls / may_trap の効果を持ち、任意の callee が
    // memory・global・table・host に触れ得る。結果が未使用でも呼び出しを残し、
    // 引数式は評価順（左から右）のまま無条件に実体化する（DCE しない）。
    // 結果を使う場合は後続の op が needed を立てるので、ここでは結果を
    // needed にしない（未使用時は codegen が `let _ =` で呼び出しを残す）。
    @ssa.Call(_, _, _, _, _, args, _) =>
      for i, arg in args {
        ctx.mark_needed(arg, "call argument \{i}")
      }
    // Phase 7-indirect: 間接呼び出しは calls / may_trap（memory・global・
    // table・host を触れ得る）の効果を持ち、結果が未使用でも呼び出しと
    // index・引数の評価を残す（DCE しない）。Wasm は args を左から右に評価した
    // 後に index を評価するため、args と index の両方を無条件に needed にする
    // （op 配列順がそのまま評価順）。結果は使用時に後続 op が needed を立て、
    // 未使用時は codegen が `let _ =` で呼び出しを残す。
    @ssa.CallIndirect(_, _, _, _, _, index, args, _) => {
      for i, arg in args {
        ctx.mark_needed(arg, "call_indirect argument \{i}")
      }
      ctx.mark_needed(index, "call_indirect index")
    }
    @ssa.BrIf(cond, target, args) => {
      ctx.mark_needed(cond, "br_if cond")
      analyze_branch_args(ctx, target, args, stack)
    }
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _) => ()
  }
}

///|
/// 構造 op の出力（Wasm 値結果 ++ 状態結果）の消費を解析する。
fn analyze_structural_out(
  ctx : LowerCtx,
  outs : Array[@ssa.ValueId],
  value_result_count : Int32,
) -> Unit {
  for j = 0; j < ctx.state_types.length(); j = j + 1 {
    if ctx.needed[outs[value_result_count + j].index] {
      ctx.mark_slot_read(ctx.state_local(j))
    }
  }
}
