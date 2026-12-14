///|
/// Structured SSA IR の Verifier（契約: docs/ssa/design.md §6、エラーコード:
/// docs/ssa/fixtures.md §1.3）。全違反を位置付きで収集して返す。
///
/// 検査は 2 層:
/// - 定義点の可視性（関数引数 / Region.param_values / 演算出力、語彙スコープ）
/// - 終端別の型検査（Yield / Br / BrIf / BrTable / Return / Unreachable）
#derive(Eq, Debug)
pub(all) enum VerifyErrorCode {
  UndefinedValue // E_SSA_UNDEF_VALUE
  TypeMismatch // E_SSA_TYPE_MISMATCH
  DuplicateDefinition // E_SSA_DUP_DEF
  UseBeforeDef // E_SSA_USE_BEFORE_DEF
  OutOfScope // E_SSA_OUT_OF_SCOPE
  BadLabel // E_SSA_BAD_LABEL
  BrArity // E_SSA_BR_ARITY
  BrType // E_SSA_BR_TYPE
  BrTableType // E_SSA_BRTABLE_TYPE
  IfArm // E_SSA_IF_ARM
  YieldArity // E_SSA_YIELD_ARITY
  RetArity // E_SSA_RET_ARITY
  StateArity // E_SSA_STATE_ARITY
  StateType // E_SSA_STATE_TYPE
  StateOrder // E_SSA_STATE_ORDER
  StateLayout // E_SSA_STATE_LAYOUT
  ParamType // E_SSA_PARAM_TYPE
  EffectOrder // E_SSA_EFFECT_ORDER
  BlockInput // E_SSA_BLOCK_INPUT
  BlockOut // E_SSA_BLOCK_OUT
  UnsupportedShape // E_SSA_UNSUPPORTED_SHAPE（Phase 1 の防御的検査）
}

///|
pub fn VerifyErrorCode::name(self : VerifyErrorCode) -> String {
  match self {
    UndefinedValue => "E_SSA_UNDEF_VALUE"
    TypeMismatch => "E_SSA_TYPE_MISMATCH"
    DuplicateDefinition => "E_SSA_DUP_DEF"
    UseBeforeDef => "E_SSA_USE_BEFORE_DEF"
    OutOfScope => "E_SSA_OUT_OF_SCOPE"
    BadLabel => "E_SSA_BAD_LABEL"
    BrArity => "E_SSA_BR_ARITY"
    BrType => "E_SSA_BR_TYPE"
    BrTableType => "E_SSA_BRTABLE_TYPE"
    IfArm => "E_SSA_IF_ARM"
    YieldArity => "E_SSA_YIELD_ARITY"
    RetArity => "E_SSA_RET_ARITY"
    StateArity => "E_SSA_STATE_ARITY"
    StateType => "E_SSA_STATE_TYPE"
    StateOrder => "E_SSA_STATE_ORDER"
    StateLayout => "E_SSA_STATE_LAYOUT"
    ParamType => "E_SSA_PARAM_TYPE"
    EffectOrder => "E_SSA_EFFECT_ORDER"
    BlockInput => "E_SSA_BLOCK_INPUT"
    BlockOut => "E_SSA_BLOCK_OUT"
    UnsupportedShape => "E_SSA_UNSUPPORTED_SHAPE"
  }
}

///|
/// Verifier の 1 違反。位置は領域パス（"0" = 関数本体、"0/1" = 本体直下の
/// 最初の子領域）と、その領域の `ops` 添字（終端は -1）。
pub(all) struct VerifyError {
  code : VerifyErrorCode
  region_path : String
  op_index : Int32
  message : String
}

///|
pub impl Show for VerifyError with fn output(self, logger) {
  logger.write_string(self.code.name())
  logger.write_string(" at region ")
  logger.write_string(self.region_path)
  if self.op_index >= 0 {
    logger.write_string(" op ")
    logger.write_string(self.op_index.to_string())
  } else {
    logger.write_string(" term")
  }
  logger.write_string(": ")
  logger.write_string(self.message)
}

///|
fn type_name(ty : SType) -> String {
  match ty {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
  }
}

///|
fn lit_type(lit : ConstLit) -> SType {
  match lit {
    I32(_) => SType::I32
    I64(_) => SType::I64
    F32Bits(_) => SType::F32
    F64Bits(_) => SType::F64
  }
}

///|
fn bin_operand_type(_op : BinOp) -> SType {
  SType::I32
}

///|
/// 領域種別。ラベル分岐の引数型（loop = params / block・if = results）の判定と、
/// 関数本体領域の例外規則に使う。
priv enum RegionKind {
  Body
  Block
  Loop
  If
}

///|
priv struct RegionEntry {
  region : Region
  kind : RegionKind
}

///|
priv struct VerifyCtx {
  f : Func
  errors : Array[VerifyError]
  def_path : Array[Array[Int32]?]
  defined : FixedArray[Bool]
  label_counts : Map[Int32, Int32]
  mut next_region_id : Int32
  mut last_effect_pos : Int32
}

///|
fn VerifyCtx::new(f : Func) -> VerifyCtx {
  let n = f.values.length()
  let def_path : Array[Array[Int32]?] = []
  let mut i = 0
  while i < n {
    def_path.push(None)
    i = i + 1
  }
  let defined : FixedArray[Bool] = FixedArray::make(n, false)
  {
    f,
    errors: [],
    def_path,
    defined,
    label_counts: Map([]),
    next_region_id: 1,
    last_effect_pos: -1,
  }
}

///|
fn VerifyCtx::add(
  self : VerifyCtx,
  code : VerifyErrorCode,
  region_path : Array[Int32],
  op_index : Int32,
  message : String,
) -> Unit {
  self.errors.push({
    code,
    region_path: path_to_string(region_path),
    op_index,
    message,
  })
}

///|
fn path_to_string(path : Array[Int32]) -> String {
  let sb = StringBuilder()
  for i, p in path {
    if i > 0 {
      sb.write_char('/')
    }
    sb.write_string(p.to_string())
  }
  sb.to_string()
}

///|
fn path_is_prefix(prefix : Array[Int32], path : Array[Int32]) -> Bool {
  if prefix.length() > path.length() {
    return false
  }
  for i, p in prefix {
    if path[i] != p {
      return false
    }
  }
  true
}

///|
fn path_child(parent : Array[Int32], id : Int32) -> Array[Int32] {
  let child = parent.copy()
  child.push(id)
  child
}

///|
fn list_value_types(values : Array[SType]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, ty in values {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(type_name(ty))
  }
  sb.write_char(']')
  sb.to_string()
}

///|
fn local_type(f : Func, idx : Int32) -> SType? {
  if idx < 0 {
    return None
  }
  let p = f.params.length()
  if idx < p {
    Some(f.params[idx])
  } else if idx - p < f.locals.length() {
    Some(f.locals[idx - p])
  } else {
    None
  }
}

///|
/// mutable_locals の型列（昇順のまま）。不正添字は None。
fn mutable_state_types(f : Func) -> Array[SType?] {
  let out : Array[SType?] = []
  for idx in f.mutable_locals {
    out.push(local_type(f, idx))
  }
  out
}

///|
/// 関数レベルの検査: 値表と関数引数の一致、mutable_locals の昇順・一意。
fn check_func_header(ctx : VerifyCtx) -> Unit {
  let f = ctx.f
  let p = f.params.length()
  if f.values.length() < p {
    ctx.add(
      TypeMismatch,
      [0],
      -1,
      "Func.values has fewer entries (\{f.values.length()}) than params (\{p})",
    )
  } else {
    for i, ty in f.params {
      if f.values[i] != ty {
        ctx.add(
          TypeMismatch,
          [0],
          -1,
          "Func.values[\{i}] type does not match param type",
        )
      }
    }
  }
  let mut prev = -1
  for i, idx in f.mutable_locals {
    if local_type(f, idx) is None {
      ctx.add(StateOrder, [0], -1, "mutable local index \{idx} out of range")
    }
    if idx <= prev {
      ctx.add(
        StateOrder,
        [0],
        -1,
        "mutable_locals must be strictly increasing and unique (index \{i})",
      )
    }
    prev = idx
  }
}

///|
/// 定義点の収集: 関数引数・領域 param_values・演算出力。二重定義を検出し、
/// 使用側のスコープ判定に使う定義領域パスを記録する。
fn collect_defs(
  ctx : VerifyCtx,
  region : Region,
  path : Array[Int32],
  kind : RegionKind,
) -> Unit {
  let is_body = kind is Body
  match region.label {
    Some(label) => {
      if is_body {
        ctx.add(
          BadLabel,
          path,
          -1,
          "function body region must not have a label",
        )
      }
      match ctx.label_counts.get(label.index) {
        Some(n) => {
          ctx.label_counts[label.index] = n + 1
          ctx.add(BadLabel, path, -1, "duplicate label L\{label.index}")
        }
        None => ctx.label_counts[label.index] = 1
      }
    }
    None => ()
  }
  for i, v in region.param_values {
    record_def(ctx, v, path, -1, "region param_values[\{i}]")
  }
  for op_index, op in region.ops {
    match op.kind {
      Const(_, out) => record_def(ctx, out, path, op_index, "const output")
      Bin(_, _, _, out) => record_def(ctx, out, path, op_index, "bin output")
      Drop(_) => ()
      BrIf(_, _, _) => ()
      Block(_, child, out) => {
        for v in out {
          record_def(ctx, v, path, op_index, "block output")
        }
        let cid = ctx.next_region_id
        ctx.next_region_id = cid + 1
        collect_defs(ctx, child, path_child(path, cid), Block)
      }
      Loop(_, child, out) => {
        for v in out {
          record_def(ctx, v, path, op_index, "loop output")
        }
        let cid = ctx.next_region_id
        ctx.next_region_id = cid + 1
        collect_defs(ctx, child, path_child(path, cid), Loop)
      }
      If(_, _, then_region, else_region, out) => {
        for v in out {
          record_def(ctx, v, path, op_index, "if output")
        }
        let tid = ctx.next_region_id
        ctx.next_region_id = tid + 1
        collect_defs(ctx, then_region, path_child(path, tid), If)
        let eid = ctx.next_region_id
        ctx.next_region_id = eid + 1
        collect_defs(ctx, else_region, path_child(path, eid), If)
      }
    }
  }
}

///|
fn record_def(
  ctx : VerifyCtx,
  v : ValueId,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> Unit {
  if v.index < 0 || v.index >= ctx.f.values.length() {
    ctx.add(UndefinedValue, path, -1, "\{what}: value \{v.index} out of range")
    return
  }
  match ctx.def_path[v.index] {
    Some(_) =>
      ctx.add(
        DuplicateDefinition,
        path,
        op_index,
        "\{what}: value \{v.index} is already defined",
      )
    None => ctx.def_path[v.index] = Some(path)
  }
}

///|
/// 値の使用検査: 範囲・定義支配（同一領域内の先行定義 / 可視な外側定義）・
/// 使用側の要求型。`type_code` は型不一致時のコード（文脈で変える）。
fn use_value(
  ctx : VerifyCtx,
  v : ValueId,
  expected : SType?,
  type_code : VerifyErrorCode,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> Unit {
  let n = ctx.f.values.length()
  if v.index < 0 || v.index >= n {
    ctx.add(
      UndefinedValue,
      path,
      op_index,
      "\{what}: value \{v.index} out of range",
    )
    return
  }
  let def = ctx.def_path[v.index]
  if !ctx.defined[v.index] {
    match def {
      Some(dp) =>
        if path_is_prefix(dp, path) {
          ctx.add(
            UseBeforeDef,
            path,
            op_index,
            "\{what}: value \{v.index} used before its definition",
          )
        } else {
          ctx.add(
            OutOfScope,
            path,
            op_index,
            "\{what}: value \{v.index} is defined in another region",
          )
        }
      None =>
        ctx.add(
          UndefinedValue,
          path,
          op_index,
          "\{what}: value \{v.index} is never defined",
        )
    }
    return
  }
  match def {
    Some(dp) =>
      if !path_is_prefix(dp, path) {
        ctx.add(
          OutOfScope,
          path,
          op_index,
          "\{what}: value \{v.index} is not visible in this region",
        )
        return
      }
    None => ()
  }
  match expected {
    Some(ty) =>
      if ctx.f.values[v.index] != ty {
        ctx.add(
          type_code,
          path,
          op_index,
          "\{what}: value \{v.index} has type \{type_name(ctx.f.values[v.index])}, expected \{type_name(ty)}",
        )
      }
    None => ()
  }
}

///|
/// 演算出力の定義検査（範囲・型）。二重定義は collect_defs で報告済みなので、
/// 2 回目以降は無視する。
fn define_value(
  ctx : VerifyCtx,
  v : ValueId,
  expected : SType?,
  type_code : VerifyErrorCode,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> Unit {
  let n = ctx.f.values.length()
  if v.index < 0 || v.index >= n {
    ctx.add(
      UndefinedValue,
      path,
      op_index,
      "\{what}: output value \{v.index} out of range",
    )
    return
  }
  if ctx.defined[v.index] {
    return
  }
  match expected {
    Some(ty) =>
      if ctx.f.values[v.index] != ty {
        ctx.add(
          type_code,
          path,
          op_index,
          "\{what}: output value \{v.index} has type \{type_name(ctx.f.values[v.index])}, expected \{type_name(ty)}",
        )
      }
    None => ()
  }
  ctx.defined[v.index] = true
}

///|
/// 型列の完全一致。
fn type_lists_equal(a : Array[SType], b : Array[SType]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i, ty in a {
    if b[i] != ty {
      return false
    }
  }
  true
}

///|
/// 引数列の arity / 型検査。arity 不一致時も使用（未定義・スコープ）は検査する。
fn check_args(
  ctx : VerifyCtx,
  args : Array[ValueId],
  expected : Array[SType],
  path : Array[Int32],
  op_index : Int32,
  what : String,
  arity_code : VerifyErrorCode,
  type_code : VerifyErrorCode,
) -> Unit {
  if args.length() != expected.length() {
    ctx.add(
      arity_code,
      path,
      op_index,
      "\{what}: \{args.length()} argument(s), expected \{expected.length()}",
    )
    for v in args {
      use_value(ctx, v, None, type_code, path, op_index, what)
    }
    return
  }
  for i, v in args {
    use_value(ctx, v, Some(expected[i]), type_code, path, op_index, what)
  }
}

///|
fn resolve_label(stack : Array[RegionEntry], label : LabelId) -> RegionEntry? {
  let mut i = stack.length() - 1
  while i >= 0 {
    let entry = stack[i]
    if entry.region.label is Some(l) {
      if l.index == label.index {
        return Some(entry)
      }
    }
    i = i - 1
  }
  None
}

///|
/// 分岐ターゲットの引数型列を解決する。解決できなければ E_SSA_BAD_LABEL。
fn try_resolve_target(
  ctx : VerifyCtx,
  stack : Array[RegionEntry],
  target : BranchTarget,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> (Bool, Array[SType]) {
  match target {
    Function => (true, ctx.f.results)
    Label(label) =>
      match resolve_label(stack, label) {
        Some(entry) =>
          match entry.kind {
            Loop => (true, entry.region.params)
            Body | Block | If => (true, entry.region.results)
          }
        None => {
          ctx.add(
            BadLabel,
            path,
            op_index,
            "\{what}: label L\{label.index} is not visible (self or outer regions only)",
          )
          (false, [])
        }
      }
  }
}

///|
fn check_region_shape(
  ctx : VerifyCtx,
  region : Region,
  path : Array[Int32],
  kind : RegionKind,
) -> Unit {
  let f = ctx.f
  match kind {
    Body => {
      // design §4.1: 関数本体は params=[] results=Func.results（状態を含めない）。
      if region.params.length() != 0 ||
        region.param_values.length() != 0 ||
        region.value_param_count != 0 {
        ctx.add(
          StateLayout,
          path,
          -1,
          "function body region must have params=[], param_values=[], value_param_count=0",
        )
      }
      if region.results.length() != f.results.length() {
        ctx.add(
          StateLayout,
          path,
          -1,
          "function body results arity \{region.results.length()} != Func.results \{f.results.length()}",
        )
      } else {
        for i, ty in region.results {
          if f.results[i] != ty {
            ctx.add(
              TypeMismatch,
              path,
              -1,
              "function body results[\{i}] type \{type_name(ty)} != Func.results \{type_name(f.results[i])}",
            )
          }
        }
      }
      if region.value_result_count != f.results.length() {
        ctx.add(
          StateLayout,
          path,
          -1,
          "function body value_result_count \{region.value_result_count} != Func.results \{f.results.length()}",
        )
      }
    }
    Block | Loop | If => {
      let mutable = mutable_state_types(f)
      if region.value_param_count < 0 ||
        region.value_param_count > region.params.length() {
        ctx.add(
          StateLayout,
          path,
          -1,
          "value_param_count \{region.value_param_count} out of range for params (\{region.params.length()})",
        )
      }
      if region.value_result_count < 0 ||
        region.value_result_count > region.results.length() {
        ctx.add(
          StateLayout,
          path,
          -1,
          "value_result_count \{region.value_result_count} out of range for results (\{region.results.length()})",
        )
      }
      if region.param_values.length() != region.params.length() {
        ctx.add(
          ParamType,
          path,
          -1,
          "param_values length \{region.param_values.length()} != params length \{region.params.length()}",
        )
      } else {
        for i, v in region.param_values {
          if v.index < 0 || v.index >= f.values.length() {
            ctx.add(
              UndefinedValue,
              path,
              -1,
              "param_values[\{i}] value \{v.index} out of range",
            )
          } else if f.values[v.index] != region.params[i] {
            ctx.add(
              ParamType,
              path,
              -1,
              "param_values[\{i}] type \{type_name(f.values[v.index])} != params type \{type_name(region.params[i])}",
            )
          }
        }
      }
      if region.params.length() !=
        region.value_param_count + f.mutable_locals.length() {
        ctx.add(
          StateArity,
          path,
          -1,
          "region params arity \{region.params.length()} != value_param_count \{region.value_param_count} + mutable_locals \{f.mutable_locals.length()}",
        )
      } else if region.value_param_count >= 0 &&
        region.value_param_count <= region.params.length() {
        // 状態引数の型（value_param_count 以降）。
        for i, expected in mutable {
          match expected {
            Some(ty) =>
              if region.params[region.value_param_count + i] != ty {
                ctx.add(
                  StateType,
                  path,
                  -1,
                  "state param \{i} type \{type_name(region.params[region.value_param_count + i])} != mutable local type \{type_name(ty)}",
                )
              }
            None => ()
          }
        }
      }
      if region.results.length() !=
        region.value_result_count + f.mutable_locals.length() {
        ctx.add(
          StateArity,
          path,
          -1,
          "region results arity \{region.results.length()} != value_result_count \{region.value_result_count} + mutable_locals \{f.mutable_locals.length()}",
        )
      } else if region.value_result_count >= 0 &&
        region.value_result_count <= region.results.length() {
        for i, expected in mutable {
          match expected {
            Some(ty) =>
              if region.results[region.value_result_count + i] != ty {
                ctx.add(
                  StateType,
                  path,
                  -1,
                  "state result \{i} type \{type_name(region.results[region.value_result_count + i])} != mutable local type \{type_name(ty)}",
                )
              }
            None => ()
          }
        }
      }
    }
  }
}

///|
fn verify_region(
  ctx : VerifyCtx,
  region : Region,
  path : Array[Int32],
  stack : Array[RegionEntry],
  kind : RegionKind,
) -> Unit {
  check_region_shape(ctx, region, path, kind)
  // 領域引数（param_values）は領域入口で定義済み。
  for v in region.param_values {
    if v.index >= 0 && v.index < ctx.f.values.length() {
      if !ctx.defined[v.index] {
        ctx.defined[v.index] = true
      }
    }
  }
  let entry = { region, kind, }
  stack.push(entry)
  let mut last_pos = -1
  for op_index, op in region.ops {
    if op.pos <= last_pos {
      ctx.add(
        EffectOrder,
        path,
        op_index,
        "op pos \{op.pos} is not strictly increasing in region",
      )
    }
    last_pos = op.pos
    if op_orders_ops(op.kind) {
      if op.pos <= ctx.last_effect_pos {
        ctx.add(
          EffectOrder,
          path,
          op_index,
          "effect op pos \{op.pos} is not greater than previous effect pos \{ctx.last_effect_pos}",
        )
      }
      ctx.last_effect_pos = op.pos
    }
    verify_op(ctx, op, op_index, path, stack)
  }
  verify_terminator(ctx, region.term, region, path, stack)
  let _ = stack.pop()
}

///|
fn verify_op(
  ctx : VerifyCtx,
  op : Op,
  op_index : Int32,
  path : Array[Int32],
  stack : Array[RegionEntry],
) -> Unit {
  match op.kind {
    Const(lit, out) =>
      define_value(
        ctx,
        out,
        Some(lit_type(lit)),
        TypeMismatch,
        path,
        op_index,
        "const",
      )
    Bin(binop, lhs, rhs, out) => {
      let ty = bin_operand_type(binop)
      use_value(ctx, lhs, Some(ty), TypeMismatch, path, op_index, "bin lhs")
      use_value(ctx, rhs, Some(ty), TypeMismatch, path, op_index, "bin rhs")
      define_value(ctx, out, Some(ty), TypeMismatch, path, op_index, "bin")
    }
    Drop(v) => use_value(ctx, v, None, TypeMismatch, path, op_index, "drop")
    BrIf(cond, target, args) => {
      use_value(
        ctx,
        cond,
        Some(I32),
        TypeMismatch,
        path,
        op_index,
        "br_if cond",
      )
      let (ok, expected) = try_resolve_target(
        ctx, stack, target, path, op_index, "br_if",
      )
      if ok {
        check_args(
          ctx,
          args,
          expected,
          path,
          op_index,
          "br_if",
          BrArity,
          BrType,
        )
      } else {
        for v in args {
          use_value(ctx, v, None, BrType, path, op_index, "br_if")
        }
      }
    }
    Block(entry_args, child, out) => {
      check_args(
        ctx,
        entry_args,
        child.params,
        path,
        op_index,
        "block entry",
        BlockInput,
        BlockInput,
      )
      let cid = ctx.next_region_id
      ctx.next_region_id = cid + 1
      verify_region(ctx, child, path_child(path, cid), stack, Block)
      check_block_out(ctx, out, child.results, path, op_index, "block")
    }
    Loop(entry_args, child, out) => {
      check_args(
        ctx,
        entry_args,
        child.params,
        path,
        op_index,
        "loop entry",
        BlockInput,
        BlockInput,
      )
      let cid = ctx.next_region_id
      ctx.next_region_id = cid + 1
      verify_region(ctx, child, path_child(path, cid), stack, Loop)
      check_block_out(ctx, out, child.results, path, op_index, "loop")
    }
    If(cond, entry_args, then_region, else_region, out) => {
      use_value(ctx, cond, Some(I32), TypeMismatch, path, op_index, "if cond")
      check_args(
        ctx,
        entry_args,
        then_region.params,
        path,
        op_index,
        "if entry",
        BlockInput,
        BlockInput,
      )
      if !type_lists_equal(then_region.params, else_region.params) {
        ctx.add(
          IfArm,
          path,
          op_index,
          "if arm params \{list_value_types(then_region.params)} != \{list_value_types(else_region.params)}",
        )
      }
      if !type_lists_equal(then_region.results, else_region.results) {
        ctx.add(
          IfArm,
          path,
          op_index,
          "if arm results \{list_value_types(then_region.results)} != \{list_value_types(else_region.results)}",
        )
      }
      let tid = ctx.next_region_id
      ctx.next_region_id = tid + 1
      verify_region(ctx, then_region, path_child(path, tid), stack, If)
      let eid = ctx.next_region_id
      ctx.next_region_id = eid + 1
      verify_region(ctx, else_region, path_child(path, eid), stack, If)
      check_block_out(ctx, out, then_region.results, path, op_index, "if")
    }
  }
}

///|
/// Block/Loop/If の出力 ValueId の個数・型 = 領域 results（E_SSA_BLOCK_OUT）。
fn check_block_out(
  ctx : VerifyCtx,
  out : Array[ValueId],
  results : Array[SType],
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> Unit {
  if out.length() != results.length() {
    ctx.add(
      BlockOut,
      path,
      op_index,
      "\{what} output arity \{out.length()} != region results \{results.length()}",
    )
    for v in out {
      define_value(ctx, v, None, BlockOut, path, op_index, what)
    }
    return
  }
  for i, v in out {
    define_value(ctx, v, Some(results[i]), BlockOut, path, op_index, what)
  }
}

///|
fn verify_terminator(
  ctx : VerifyCtx,
  term : Terminator,
  region : Region,
  path : Array[Int32],
  stack : Array[RegionEntry],
) -> Unit {
  match term {
    Yield(args) =>
      check_args(
        ctx,
        args,
        region.results,
        path,
        -1,
        "yield",
        YieldArity,
        YieldArity,
      )
    Br(label, args) =>
      match resolve_label(stack, label) {
        Some(entry) => {
          let expected = match entry.kind {
            Loop => entry.region.params
            Body | Block | If => entry.region.results
          }
          check_args(ctx, args, expected, path, -1, "br", BrArity, BrType)
        }
        None =>
          ctx.add(
            BadLabel,
            path,
            -1,
            "br: label L\{label.index} is not visible (self or outer regions only)",
          )
      }
    BrTable(index, targets, args) => {
      use_value(ctx, index, Some(I32), TypeMismatch, path, -1, "br_table index")
      if targets.length() == 0 {
        ctx.add(BadLabel, path, -1, "br_table requires at least one target")
      }
      let mut common : Array[SType] = []
      let mut have_common = false
      for target in targets {
        let (ok, types) = try_resolve_target(
          ctx, stack, target, path, -1, "br_table",
        )
        if ok {
          if have_common {
            if !type_lists_equal(types, common) {
              ctx.add(
                BrTableType,
                path,
                -1,
                "br_table target type \{list_value_types(types)} != \{list_value_types(common)}",
              )
            }
          } else {
            common = types
            have_common = true
          }
        }
      }
      if have_common {
        check_args(ctx, args, common, path, -1, "br_table", BrArity, BrType)
      } else {
        for v in args {
          use_value(ctx, v, None, BrType, path, -1, "br_table")
        }
      }
    }
    Return(args) =>
      check_args(
        ctx,
        args,
        ctx.f.results,
        path,
        -1,
        "return",
        RetArity,
        RetArity,
      )
    Unreachable => ()
  }
}

///|
/// Phase 1 の Verifier。全領域を再帰的に検査し、全違反を収集して返す。
/// 意味論との等価性は検査しない（design §6.3）。
pub fn verify(f : Func) -> Array[VerifyError] {
  let ctx = VerifyCtx::new(f)
  check_func_header(ctx)
  // 関数引数の ValueId（0..P-1）は関数入口で定義され、本体領域の全域で可視
  // （design §6.1 A.1: 定義点は関数引数 / Region.param_values / 演算出力）。
  let mut i = 0
  while i < f.params.length() && i < f.values.length() {
    if ctx.def_path[i] is None {
      ctx.def_path[i] = Some([0])
      ctx.defined[i] = true
    }
    i = i + 1
  }
  collect_defs(ctx, f.body, [0], Body)
  // 2 パス目は同じ領域 ID を振り直す（定義点のパスと使用位置のパスを一致させる）。
  ctx.next_region_id = 1
  verify_region(ctx, f.body, [0], [], Body)
  ctx.errors
}
