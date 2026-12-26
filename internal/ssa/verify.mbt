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
  LocalIndex // E_SSA_LOCAL_INDEX
  LocalState // E_SSA_LOCAL_STATE
  LocalType // E_SSA_LOCAL_TYPE
  SelectType // E_SSA_SELECT_TYPE
  Init // E_SSA_INIT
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
    LocalIndex => "E_SSA_LOCAL_INDEX"
    LocalState => "E_SSA_LOCAL_STATE"
    LocalType => "E_SSA_LOCAL_TYPE"
    SelectType => "E_SSA_SELECT_TYPE"
    Init => "E_SSA_INIT"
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
    V128(_, _) => SType::V128
    NullRef(ty) => ty
  }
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
  // 定義領域 ID（未定義は -1）。Euler tour の [tin, tout] で O(1) 可視性判定。
  def_region : FixedArray[Int32]
  region_tin : Array[Int32]
  region_tout : Array[Int32]
  mut cur_region : Int32
  mut euler_clock : Int32
  defined : FixedArray[Bool]
  label_counts : Map[Int32, Int32]
  mut next_region_id : Int32
  mut last_effect_pos : Int32
  // 可変 local 判定ビットマップ（O(1) 参照、Phase 22）
  is_mutable : FixedArray[Bool]
  // 可変 local の型列（VerifyCtx 構築時に 1 回だけ計算）
  mutable_types : Array[SType?]
  // 可変 local の現在値（データフロー事実）。未初期化は index=-1。
  local_state : Array[ValueId]
}

///|
fn VerifyCtx::new(f : Func) -> VerifyCtx {
  let n = f.values.length()
  let def_region : FixedArray[Int32] = FixedArray::make(n, -1)
  let defined : FixedArray[Bool] = FixedArray::make(n, false)
  let nlocals = f.params.length() + f.locals.length()
  let is_mutable = FixedArray::make(nlocals, false)
  for idx in f.mutable_locals {
    if idx >= 0 && idx < nlocals {
      is_mutable[idx] = true
    }
  }
  let mutable_types = mutable_state_types(f)
  let local_state : Array[ValueId] = []
  for i = 0; i < nlocals; i = i + 1 {
    local_state.push({ index: -1, })
  }
  {
    f,
    errors: [],
    def_region,
    region_tin: [0],
    region_tout: [0],
    cur_region: 0,
    euler_clock: 0,
    defined,
    label_counts: Map([]),
    next_region_id: 1,
    last_effect_pos: -1,
    is_mutable,
    mutable_types,
    local_state,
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
fn region_is_ancestor(ctx : VerifyCtx, anc : Int32, cur : Int32) -> Bool {
  if anc < 0 || cur < 0 {
    return false
  }
  ctx.region_tin[anc] <= ctx.region_tin[cur] &&
  ctx.region_tout[cur] <= ctx.region_tout[anc]
}

///|
fn enter_collect_region(ctx : VerifyCtx, rid : Int32) -> Int32 {
  let saved = ctx.cur_region
  while ctx.region_tin.length() <= rid {
    ctx.region_tin.push(0)
    ctx.region_tout.push(0)
  }
  ctx.cur_region = rid
  ctx.euler_clock = ctx.euler_clock + 1
  ctx.region_tin[rid] = ctx.euler_clock
  saved
}

///|
fn exit_collect_region(ctx : VerifyCtx, rid : Int32, saved : Int32) -> Unit {
  ctx.region_tout[rid] = ctx.euler_clock
  ctx.cur_region = saved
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
  f.local_type(idx)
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
  check_local_inits_header(ctx)
}

///|
/// `Func.local_inits`（合成ゼロ初期化）のヘッダ検査:
/// 昇順・一意、非パラメータ local の範囲、型一致、可変非パラメータ local の網羅。
fn check_local_inits_header(ctx : VerifyCtx) -> Unit {
  let f = ctx.f
  let num_params = f.params.length()
  let num_locals = f.local_count()
  let mut prev = -1
  let seen = FixedArray::make(f.values.length(), false)
  let has_init = FixedArray::make(num_locals, false)
  for i, pair in f.local_inits {
    let idx = pair.0
    let v = pair.1
    if idx <= prev {
      ctx.add(
        Init,
        [0],
        -1,
        "local_inits must be strictly increasing and unique (entry \{i}, local \{idx})",
      )
    }
    prev = idx
    if idx < num_params || idx >= num_locals {
      ctx.add(
        Init,
        [0],
        -1,
        "local_inits[\{i}] local index \{idx} must be a non-parameter local in [\{num_params}, \{num_locals})",
      )
      continue
    }
    has_init[idx] = true
    if v.index >= 0 && v.index < num_params {
      ctx.add(
        Init,
        [0],
        -1,
        "local_inits[\{i}] value v\{v.index} must not be a function argument (params are initialized from arguments)",
      )
    }
    match f.local_type(idx) {
      Some(ty) =>
        if v.index < 0 || v.index >= f.values.length() {
          ctx.add(
            Init,
            [0],
            -1,
            "local_inits[\{i}] value \{v.index} out of range",
          )
        } else if seen[v.index] {
          ctx.add(
            Init,
            [0],
            -1,
            "local_inits[\{i}] value v\{v.index} is used by more than one local",
          )
        } else {
          seen[v.index] = true
          if f.values[v.index] != ty {
            ctx.add(
              Init,
              [0],
              -1,
              "local_inits[\{i}] value v\{v.index} type \{type_name(f.values[v.index])} != local \{idx} type \{type_name(ty)}",
            )
          }
        }
      None => ()
    }
  }
  // 可変な非パラメータ local は必ずゼロ初期化を持つ（body が状態写像を始められる）。
  for idx in f.mutable_locals {
    if idx >= num_params && idx < num_locals {
      if !has_init[idx] {
        ctx.add(
          Init,
          [0],
          -1,
          "mutable local \{idx} is missing its zero init in Func.local_inits",
        )
      }
    }
  }
}

///|
/// 合成ゼロ初期化リテラルが型のゼロ値か（design §4.4）。
fn is_zero_init_lit(lit : ConstLit, ty : SType) -> Bool {
  match (lit, ty) {
    (I32(0), I32)
    | (I64(0L), I64)
    | (F32Bits(0), F32)
    | (F64Bits(0), F64)
    | (V128(0L, 0L), V128)
    | (NullRef(FuncRef), FuncRef)
    | (NullRef(ExternRef), ExternRef) => true
    _ => false
  }
}

///|
/// 関数本体先頭の合成ゼロ初期化 `Const` の配置検査。
/// `pos` は `-1, -2, …` で `Func.local_inits` の順に対応し、実命令より前に置く。
fn check_local_init_ops(ctx : VerifyCtx) -> Unit {
  let f = ctx.f
  let mut seen_real = false
  let mut init_index : Int32 = 0
  for op_index, op in f.body.ops {
    if op.pos >= 0 {
      seen_real = true
      continue
    }
    if seen_real {
      ctx.add(
        Init,
        [0],
        op_index,
        "synthetic init op (pos \{op.pos}) must precede all instructions",
      )
      continue
    }
    if init_index >= f.local_inits.length() {
      ctx.add(
        Init,
        [0],
        op_index,
        "unexpected synthetic init op (pos \{op.pos})",
      )
      init_index = init_index + 1
      continue
    }
    let pair = f.local_inits[init_index]
    let idx = pair.0
    let v = pair.1
    if op.pos != -1 - init_index {
      ctx.add(
        Init,
        [0],
        op_index,
        "synthetic init pos \{op.pos} != expected \{-1 - init_index}",
      )
    }
    match op.kind {
      Const(lit, out) => {
        if out.index != v.index {
          ctx.add(
            Init,
            [0],
            op_index,
            "synthetic init output v\{out.index} != local_inits[\{init_index}] value v\{v.index}",
          )
        }
        if out.index >= 0 && out.index < f.values.length() {
          if lit_type(lit) != f.values[out.index] {
            ctx.add(
              Init,
              [0],
              op_index,
              "synthetic init literal type \{type_name(lit_type(lit))} != value v\{out.index} type \{type_name(f.values[out.index])}",
            )
          }
          match f.local_type(idx) {
            Some(ty) => {
              if f.values[out.index] != ty {
                ctx.add(
                  Init,
                  [0],
                  op_index,
                  "synthetic init type \{type_name(f.values[out.index])} != local \{idx} type \{type_name(ty)}",
                )
              }
              if !is_zero_init_lit(lit, ty) {
                ctx.add(
                  Init,
                  [0],
                  op_index,
                  "synthetic init literal for local \{idx} must be the type's zero value",
                )
              }
            }
            None => ()
          }
        }
      }
      _ => ctx.add(Init, [0], op_index, "synthetic init op must be Const")
    }
    init_index = init_index + 1
  }
  if init_index != f.local_inits.length() {
    ctx.add(
      Init,
      [0],
      -1,
      "Func.local_inits has \{f.local_inits.length()} entries but body has \{init_index} synthetic init op(s)",
    )
  }
}

///|
/// 定義点の収集: 関数引数・領域 param_values・演算出力。二重定義を検出し、
/// 使用側のスコープ判定に使う定義領域パスを記録する。
/// `skip_label` は If の then/else が同一ラベル（Wasm の if ラベル）を共有する
/// 場合に、両枝で二重計上しないためのフラグ。
priv enum CollectDefWork {
  CdEnter(Region, RegionKind, Bool, Bool) // region, kind, skip_label, push_id
  CdOps(Region, Int32)
  CdPopPath(Int32, Int32) // rid, saved_cur_region
}

///|
fn collect_defs(
  ctx : VerifyCtx,
  root_region : Region,
  root_path : Array[Int32],
  root_kind : RegionKind,
  skip_label~ : Bool = false,
) -> Unit {
  let root_rid = ctx.cur_region
  let path = root_path.copy()
  let work : Array[CollectDefWork] = [
    CdEnter(root_region, root_kind, skip_label, false),
  ]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      CdPopPath(cid, saved) => {
        let _ = work.pop()
        let _ = path.pop()
        exit_collect_region(ctx, cid, saved)
      }
      CdEnter(region, kind, cur_skip_label, push_id) => {
        let _ = work.pop()
        if push_id {
          let cid = ctx.next_region_id
          ctx.next_region_id = cid + 1
          let saved = enter_collect_region(ctx, cid)
          path.push(cid)
          work.push(CdPopPath(cid, saved))
        } else {
          let rid = ctx.cur_region
          ctx.euler_clock = ctx.euler_clock + 1
          while ctx.region_tin.length() <= rid {
            ctx.region_tin.push(0)
            ctx.region_tout.push(0)
          }
          ctx.region_tin[rid] = ctx.euler_clock
        }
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
            if !cur_skip_label {
              count_label(ctx, label, path)
            }
          }
          None => ()
        }
        for i, v in region.param_values {
          record_def(ctx, v, path, -1, "region param_values[\{i}]")
        }
        work.push(CdOps(region, 0))
      }
      CdOps(region, op_index) => {
        if op_index >= region.ops.length() {
          let _ = work.pop()
          continue
        }
        work[top] = CdOps(region, op_index + 1)
        let op = region.ops[op_index]
        // 合成ゼロ初期化（pos<0）は check_local_init_ops が検査する。定義点の収集は
        // verify() が local_inits から行うため、ここでは二重定義にしない。
        if op.pos < 0 {
          continue
        }
        match op.kind {
          Const(_, out) => record_def(ctx, out, path, op_index, "const output")
          Bin(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "bin output")
          Un(_, _, out) => record_def(ctx, out, path, op_index, "un output")
          Cmp(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "cmp output")
          LocalGet(_, _) => ()
          LocalSet(_, _) => ()
          LocalTee(_, _, out) =>
            record_def(ctx, out, path, op_index, "local.tee output")
          Select(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "select output")
          Drop(_) => ()
          // Phase 7-global: global.get は出力 1、global.set は出力なし。
          GlobalGet(_, _, out) =>
            record_def(ctx, out, path, op_index, "global.get output")
          GlobalSet(_, _, _) => ()
          ExtractLane(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "extract_lane output")
          ReplaceLane(_, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "replace_lane output")
          Splat(_, _, out) =>
            record_def(ctx, out, path, op_index, "splat output")
          Bitmask(_, _, out) =>
            record_def(ctx, out, path, op_index, "bitmask output")
          AllTrue(_, _, out) =>
            record_def(ctx, out, path, op_index, "all_true output")
          AnyTrue(_, out) =>
            record_def(ctx, out, path, op_index, "any_true output")
          // SIMD S4a: bitselect / shuffle は出力 1。
          V128Bitselect(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "v128.bitselect output")
          I8x16Shuffle(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "i8x16.shuffle output")
          // SIMD S4b/S4d/S4e: shift は出力 1。
          V128Shift(_, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "v128.shift output")
          // SIMD S4c: 整数比較は出力 1（v128 のマスク）。
          V128Cmp(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "v128.cmp output")
          // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot は出力 1。
          V128Narrow(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "v128.narrow output")
          V128Extend(_, _, out) =>
            record_def(ctx, out, path, op_index, "v128.extend output")
          V128ExtMul(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "v128.extmul output")
          V128ExtAddPairwise(_, _, out) =>
            record_def(ctx, out, path, op_index, "v128.extadd_pairwise output")
          V128Dot(_, _, out) =>
            record_def(ctx, out, path, op_index, "i32x4.dot_i16x8_s output")
          // SIMD S5a: f32x4 / f64x2 浮動小数点命令はすべて出力 1。
          F32x4Splat(_, out) =>
            record_def(ctx, out, path, op_index, "f32x4.splat output")
          F64x2Splat(_, out) =>
            record_def(ctx, out, path, op_index, "f64x2.splat output")
          F32x4ExtractLane(_, _, out) =>
            record_def(ctx, out, path, op_index, "f32x4.extract_lane output")
          F64x2ExtractLane(_, _, out) =>
            record_def(ctx, out, path, op_index, "f64x2.extract_lane output")
          F32x4ReplaceLane(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f32x4.replace_lane output")
          F64x2ReplaceLane(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f64x2.replace_lane output")
          F32x4Un(_, _, out) =>
            record_def(ctx, out, path, op_index, "f32x4.un output")
          F64x2Un(_, _, out) =>
            record_def(ctx, out, path, op_index, "f64x2.un output")
          F32x4Bin(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f32x4.bin output")
          F64x2Bin(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f64x2.bin output")
          // SIMD S5b: 比較・変換も出力 1（ともに v128）。
          F32x4Cmp(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f32x4.cmp output")
          F64x2Cmp(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "f64x2.cmp output")
          V128Convert(_, _, out) =>
            record_def(ctx, out, path, op_index, "v128.convert output")
          // Phase 7-memory-1: load は出力 1、store は出力なし。
          Load(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "load output")
          Store(_, _, _, _) => ()
          // SIMD S3b: lane load は出力 1、lane store は出力なし。
          LoadLane(_, _, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "load_lane output")
          StoreLane(_, _, _, _, _) => ()
          // Phase 8: atomic load / rmw / cmpxchg / wait / notify は出力 1、
          // atomic store / fence は出力なし。
          AtomicLoad(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "atomic load output")
          AtomicStore(_, _, _, _) => ()
          AtomicRmw(_, _, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "atomic rmw output")
          AtomicCmpxchg(_, _, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "atomic cmpxchg output")
          AtomicWait(_, _, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "atomic wait output")
          AtomicNotify(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "atomic notify output")
          AtomicFence => ()
          // Phase 7-bulk: memory.size / memory.grow は出力 1、bulk 系は出力なし。
          MemorySize(_, out) =>
            record_def(ctx, out, path, op_index, "memory.size output")
          MemoryGrow(_, _, out) =>
            record_def(ctx, out, path, op_index, "memory.grow output")
          MemoryInit(_, _, _, _, _) => ()
          DataDrop(_) => ()
          MemoryCopy(_, _, _, _, _) => ()
          MemoryFill(_, _, _, _) => ()
          // Phase 7-ref/table: 参照型・table 命令の定義点。
          RefIsNull(_, out) =>
            record_def(ctx, out, path, op_index, "ref.is_null output")
          RefFunc(_, out) =>
            record_def(ctx, out, path, op_index, "ref.func output")
          TableGet(_, _, _, out) =>
            record_def(ctx, out, path, op_index, "table.get output")
          TableSet(_, _, _, _) => ()
          TableSize(_, out) =>
            record_def(ctx, out, path, op_index, "table.size output")
          TableGrow(_, _, _, _, out) =>
            record_def(ctx, out, path, op_index, "table.grow output")
          TableFill(_, _, _, _, _) => ()
          TableCopy(_, _, _, _, _) => ()
          TableInit(_, _, _, _, _) => ()
          ElemDrop(_) => ()
          // Phase 7-call: 結果は 0 個以上（多値対応）。各結果が新しい値の定義点。
          Call(_, _, _, _, _, _, results) =>
            for v in results {
              record_def(ctx, v, path, op_index, "call output")
            }
          // Phase 7-indirect: 結果は 0 個以上（多値対応）。各結果が新しい値の定義点。
          CallIndirect(_, _, _, _, _, _, _, results) =>
            for v in results {
              record_def(ctx, v, path, op_index, "call_indirect output")
            }
          BrIf(_, _, _) => ()
          Block(_, child, out) => {
            for v in out {
              record_def(ctx, v, path, op_index, "block output")
            }
            work.push(CdEnter(child, Block, false, true))
          }
          Loop(_, child, out) => {
            for v in out {
              record_def(ctx, v, path, op_index, "loop output")
            }
            work.push(CdEnter(child, Loop, false, true))
          }
          LegacyTry(_, body, catches, _, out) => {
            for v in out {
              record_def(ctx, v, path, op_index, "legacy_try output")
            }
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              work.push(CdEnter(catches[i].region, Block, true, true))
            }
            work.push(CdEnter(body, Block, false, true))
          }
          If(_, _, then_region, else_region, out) => {
            for v in out {
              record_def(ctx, v, path, op_index, "if output")
            }
            let shared = if_arms_share_label(then_region, else_region)
            work.push(CdEnter(else_region, If, shared, true))
            work.push(CdEnter(then_region, If, false, true))
          }
        }
      }
    }
  }
  ctx.region_tout[root_rid] = ctx.euler_clock
}

///|
/// ラベル定義を 1 回計上する。2 回目以降は E_SSA_BAD_LABEL（関数内で一意）。
fn count_label(ctx : VerifyCtx, label : LabelId, path : Array[Int32]) -> Unit {
  match ctx.label_counts.get(label.index) {
    Some(n) => {
      ctx.label_counts[label.index] = n + 1
      ctx.add(BadLabel, path, -1, "duplicate label L\{label.index}")
    }
    None => ctx.label_counts[label.index] = 1
  }
}

///|
/// If の then/else が同一 LabelId を共有しているか（Builder は Wasm の if ラベル
/// として両枝に同じ ID を付与する。契約修正案: design §6.1.18）。
fn if_arms_share_label(then_region : Region, else_region : Region) -> Bool {
  match (then_region.label, else_region.label) {
    (Some(a), Some(b)) => a.index == b.index
    _ => false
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
  if ctx.def_region[v.index] >= 0 {
    ctx.add(
      DuplicateDefinition,
      path,
      op_index,
      "\{what}: value \{v.index} is already defined",
    )
  } else {
    ctx.def_region[v.index] = ctx.cur_region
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
  let def_rid = ctx.def_region[v.index]
  if !ctx.defined[v.index] {
    if def_rid >= 0 {
      if region_is_ancestor(ctx, def_rid, ctx.cur_region) {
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
    } else {
      ctx.add(
        UndefinedValue,
        path,
        op_index,
        "\{what}: value \{v.index} is never defined",
      )
    }
    return
  }
  if def_rid >= 0 && !region_is_ancestor(ctx, def_rid, ctx.cur_region) {
    ctx.add(
      OutOfScope,
      path,
      op_index,
      "\{what}: value \{v.index} is not visible in this region",
    )
    return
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
/// 型列の先頭 count 個（設計の `params[0..value_param_count]` 相当）。
fn slice_types(types : Array[SType], count : Int32) -> Array[SType] {
  let out : Array[SType] = []
  if count <= 0 {
    return out
  }
  let n = if count > types.length() { types.length() } else { count }
  for i = 0; i < n; i = i + 1 {
    out.push(types[i])
  }
  out
}

///|
/// 分岐ターゲットの **Wasm 型列**（状態部分を除く）を返す。
/// Loop は `params[0..value_param_count]`、Block/If は
/// `results[0..value_result_count]`、関数ラベルは `Func.results`（design §4.2）。
fn target_wasm_types(entry : RegionEntry) -> Array[SType] {
  match entry.kind {
    Loop => slice_types(entry.region.params, entry.region.value_param_count)
    Block | If =>
      slice_types(entry.region.results, entry.region.value_result_count)
    Body => entry.region.results
  }
}

///|
/// 分岐ターゲットの Wasm 型列を解決する。解決できなければ E_SSA_BAD_LABEL を
/// 記録して None。
fn try_resolve_target(
  ctx : VerifyCtx,
  stack : Array[RegionEntry],
  target : BranchTarget,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> Array[SType]? {
  match target {
    Function => Some(ctx.f.results)
    Label(label) =>
      match resolve_label(stack, label) {
        Some(entry) => Some(target_wasm_types(entry))
        None => {
          ctx.add(
            BadLabel,
            path,
            op_index,
            "\{what}: label L\{label.index} is not visible (self or outer regions only)",
          )
          None
        }
      }
  }
}

///|
/// 現在の状態写像値（未初期化・範囲外は index=-1）。
fn current_state_value(ctx : VerifyCtx, idx : Int32) -> ValueId {
  if idx >= 0 && idx < ctx.local_state.length() {
    ctx.local_state[idx]
  } else {
    { index: -1, }
  }
}

///|
/// 領域入口で状態写像を領域の状態引数（新しい ValueId）へ束縛する（design §4.4）。
fn bind_region_state(ctx : VerifyCtx, region : Region) -> Unit {
  let n = region.value_param_count
  let m = ctx.f.mutable_locals.length()
  if n < 0 || n + m != region.param_values.length() {
    return
  }
  for i, idx in ctx.f.mutable_locals {
    let v = region.param_values[n + i]
    if idx >= 0 && idx < ctx.local_state.length() {
      ctx.local_state[idx] = v
    }
  }
}

///|
/// 構造 op の出力の状態部分で親の状態写像を更新する（design §4.4）。
/// arity 不一致は E_SSA_BLOCK_OUT / E_SSA_STATE_ARITY が報告済みなので何もしない。
fn update_state_from_out(
  ctx : VerifyCtx,
  out : Array[ValueId],
  value_result_count : Int32,
) -> Unit {
  let m = ctx.f.mutable_locals.length()
  if out.length() != value_result_count + m {
    return
  }
  for i, idx in ctx.f.mutable_locals {
    let pos = value_result_count + i
    if idx >= 0 &&
      idx < ctx.local_state.length() &&
      pos >= 0 &&
      pos < out.length() {
      ctx.local_state[idx] = out[pos]
    }
  }
}

///|
/// 分岐引数の型検査: 「ターゲットの Wasm 型列 ++ 現在の状態値列」（design §6.1.8）。
/// Wasm 部分は `BrType`、状態部分は `StateType`（値 ID は現在の状態写像と同一で
/// なければならない）。
fn check_branch_args(
  ctx : VerifyCtx,
  args : Array[ValueId],
  wasm_types : Array[SType],
  path : Array[Int32],
  op_index : Int32,
  what : String,
  arity_code : VerifyErrorCode,
) -> Unit {
  let n_wasm = wasm_types.length()
  let n_state = ctx.f.mutable_locals.length()
  let expected_len = n_wasm + n_state
  if args.length() != expected_len {
    ctx.add(
      arity_code,
      path,
      op_index,
      "\{what}: \{args.length()} argument(s), expected \{expected_len} (wasm \{n_wasm} + state \{n_state})",
    )
    for v in args {
      use_value(ctx, v, None, BrType, path, op_index, what)
    }
    return
  }
  for i = 0; i < n_wasm; i = i + 1 {
    use_value(
      ctx,
      args[i],
      Some(wasm_types[i]),
      BrType,
      path,
      op_index,
      "\{what} wasm arg",
    )
  }
  for i, idx in ctx.f.mutable_locals {
    let v = args[n_wasm + i]
    match local_type(ctx.f, idx) {
      Some(ty) =>
        use_value(
          ctx,
          v,
          Some(ty),
          StateType,
          path,
          op_index,
          "\{what} state arg",
        )
      None =>
        use_value(ctx, v, None, StateType, path, op_index, "\{what} state arg")
    }
    let cur = current_state_value(ctx, idx)
    if cur.index >= 0 && v.index >= 0 && v.index != cur.index {
      ctx.add(
        StateType,
        path,
        op_index,
        "\{what}: state arg v\{v.index} is not the current state value v\{cur.index} of local \{idx}",
      )
    }
  }
}

///|
/// Yield の引数型（region.results）と、状態部分が現在の状態写像と同一であること
/// （design §4.4/§6.1.19）。関数本体領域は状態を持たないため対象外。
fn check_yield_state(
  ctx : VerifyCtx,
  args : Array[ValueId],
  region : Region,
  path : Array[Int32],
) -> Unit {
  let n = region.value_result_count
  let m = ctx.f.mutable_locals.length()
  if n < 0 || n + m != region.results.length() {
    return
  }
  if args.length() != region.results.length() {
    return
  }
  for i, idx in ctx.f.mutable_locals {
    let v = args[n + i]
    let cur = current_state_value(ctx, idx)
    if cur.index >= 0 && v.index != cur.index {
      ctx.add(
        StateType,
        path,
        -1,
        "yield: state arg v\{v.index} is not the current state value v\{cur.index} of local \{idx}",
      )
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
      // 分岐ターゲットになる領域はラベルを持つ（関数本体のみ None。design §4.1）。
      if region.label is None {
        ctx.add(
          BadLabel,
          path,
          -1,
          "non-body region must have a label (branch target)",
        )
      }
      let mutable = ctx.mutable_types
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
priv enum VerifyWork {
  VEnter(Region, RegionKind, Bool) // region, kind, push_id
  VOps(Region, RegionKind, Int32, Int32) // region, kind, op_index, last_pos
  VFinishRegion(Region, Int32?) // region, saved_cur_region (Some if pushed)
  VFinishBlockOut(Array[ValueId], Array[SType], Int32, Int32, String) // out, results, value_result_count, op_index, what
}

///|
fn verify_region(
  ctx : VerifyCtx,
  root_region : Region,
  root_path : Array[Int32],
  stack : Array[RegionEntry],
  root_kind : RegionKind,
) -> Unit {
  let path = root_path.copy()
  let work : Array[VerifyWork] = [VEnter(root_region, root_kind, false)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      VFinishBlockOut(out, results, value_result_count, op_index, what) => {
        let _ = work.pop()
        check_block_out(ctx, out, results, path, op_index, what)
        update_state_from_out(ctx, out, value_result_count)
      }
      VFinishRegion(region, saved_opt) => {
        let _ = work.pop()
        verify_terminator(ctx, region.term, region, path, stack)
        let _ = stack.pop()
        match saved_opt {
          Some(saved) => {
            let _ = path.pop()
            ctx.cur_region = saved
          }
          None => ()
        }
      }
      VEnter(region, kind, push_id) => {
        let _ = work.pop()
        let saved_opt : Int32? = if push_id {
          let cid = ctx.next_region_id
          ctx.next_region_id = cid + 1
          let saved = ctx.cur_region
          ctx.cur_region = cid
          path.push(cid)
          Some(saved)
        } else {
          None
        }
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
        // 領域に入ると状態写像を領域の状態引数へ束縛する（design §4.4）。
        // 関数本体は params/results に状態を持たない（入口で初期化済み）。
        match kind {
          Body => ()
          _ => bind_region_state(ctx, region)
        }
        work.push(VFinishRegion(region, saved_opt))
        work.push(VOps(region, kind, 0, -1))
      }
      VOps(region, kind, op_index, last_pos) => {
        if op_index >= region.ops.length() {
          let _ = work.pop()
          continue
        }
        let op = region.ops[op_index]
        if op.pos < 0 {
          // 合成ゼロ初期化 Const（関数入口専用）。効果順序・単調性の対象外。
          if kind is Body {
            // check_local_init_ops が位置・型・順序を検査済み。
          } else {
            ctx.add(
              Init,
              path,
              op_index,
              "synthetic op with pos \{op.pos} is only allowed at the function entry",
            )
          }
          work[top] = VOps(region, kind, op_index + 1, last_pos)
          continue
        }
        if op.pos <= last_pos {
          ctx.add(
            EffectOrder,
            path,
            op_index,
            "op pos \{op.pos} is not strictly increasing in region",
          )
        }
        let next_last_pos = op.pos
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
        work[top] = VOps(region, kind, op_index + 1, next_last_pos)
        match op.kind {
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
            work.push(
              VFinishBlockOut(
                out,
                child.results,
                child.value_result_count,
                op_index,
                "block",
              ),
            )
            work.push(VEnter(child, Block, true))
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
            work.push(
              VFinishBlockOut(
                out,
                child.results,
                child.value_result_count,
                op_index,
                "loop",
              ),
            )
            work.push(VEnter(child, Loop, true))
          }
          LegacyTry(entry_args, body, catches, _, out) => {
            check_args(
              ctx,
              entry_args,
              body.params,
              path,
              op_index,
              "legacy_try entry",
              BlockInput,
              BlockInput,
            )
            work.push(
              VFinishBlockOut(
                out,
                body.results,
                body.value_result_count,
                op_index,
                "legacy_try",
              ),
            )
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              work.push(VEnter(catches[i].region, Block, true))
            }
            work.push(VEnter(body, Block, true))
          }
          If(cond, entry_args, then_region, else_region, out) => {
            use_value(
              ctx,
              cond,
              Some(I32),
              TypeMismatch,
              path,
              op_index,
              "if cond",
            )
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
            if then_region.value_param_count != else_region.value_param_count {
              ctx.add(
                IfArm,
                path,
                op_index,
                "if arm value_param_count \{then_region.value_param_count} != \{else_region.value_param_count}",
              )
            }
            if then_region.value_result_count != else_region.value_result_count {
              ctx.add(
                IfArm,
                path,
                op_index,
                "if arm value_result_count \{then_region.value_result_count} != \{else_region.value_result_count}",
              )
            }
            work.push(
              VFinishBlockOut(
                out,
                then_region.results,
                then_region.value_result_count,
                op_index,
                "if",
              ),
            )
            work.push(VEnter(else_region, If, true))
            work.push(VEnter(then_region, If, true))
          }
          _ => verify_op(ctx, op, op_index, path, stack)
        }
      }
    }
  }
}

///|
/// local 演算の対象検査: 範囲内かつ書き込み可能（mutable_locals）であること。
/// 成功時は宣言型を返す。範囲外は E_SSA_LOCAL_INDEX、不変 local は E_SSA_LOCAL_STATE。
fn check_mutable_local_target(
  ctx : VerifyCtx,
  idx : Int32,
  path : Array[Int32],
  op_index : Int32,
  what : String,
) -> SType? {
  match ctx.f.local_type(idx) {
    None => {
      ctx.add(
        LocalIndex,
        path,
        op_index,
        "\{what}: local index \{idx} out of range (locals = \{ctx.f.local_count()})",
      )
      None
    }
    Some(ty) =>
      if idx >= 0 && idx < ctx.is_mutable.length() && ctx.is_mutable[idx] {
        Some(ty)
      } else {
        ctx.add(
          LocalState,
          path,
          op_index,
          "\{what}: local \{idx} is not mutable (in Func.mutable_locals)",
        )
        None
      }
  }
}

///|
/// `LocalGet(idx, out)`: idx は可変 local。out は現在の状態値の別名で、
/// 型は local 型でなければならない（plan §1.1）。
fn verify_local_get(
  ctx : VerifyCtx,
  idx : Int32,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  match check_mutable_local_target(ctx, idx, path, op_index, "local.get") {
    None => ()
    Some(ty) => {
      let state = ctx.local_state[idx]
      if state.index < 0 {
        ctx.add(
          LocalState,
          path,
          op_index,
          "local.get: mutable local \{idx} has no current state",
        )
      } else if out.index != state.index {
        ctx.add(
          LocalState,
          path,
          op_index,
          "local.get: out v\{out.index} != current state v\{state.index} of local \{idx}",
        )
      }
      if out.index < 0 || out.index >= ctx.f.values.length() {
        ctx.add(
          UndefinedValue,
          path,
          op_index,
          "local.get: output value \{out.index} out of range",
        )
      } else if ctx.f.values[out.index] != ty {
        ctx.add(
          LocalType,
          path,
          op_index,
          "local.get: out v\{out.index} type \{type_name(ctx.f.values[out.index])} != local \{idx} type \{type_name(ty)}",
        )
      }
    }
  }
}

///|
/// `LocalSet(idx, v)`: idx は可変 local。v の型 = local 型。出力なし。
/// `state[idx] = v` に更新する。
fn verify_local_set(
  ctx : VerifyCtx,
  idx : Int32,
  v : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  match check_mutable_local_target(ctx, idx, path, op_index, "local.set") {
    None => ()
    Some(ty) => {
      use_value(ctx, v, Some(ty), LocalType, path, op_index, "local.set")
      ctx.local_state[idx] = v
    }
  }
}

///|
/// `LocalTee(idx, v, out)`: set + get の合成。out は新規 ValueId で型 = local 型。
/// 状態は v に更新する（plan §1.1）。
fn verify_local_tee(
  ctx : VerifyCtx,
  idx : Int32,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  match check_mutable_local_target(ctx, idx, path, op_index, "local.tee") {
    None => ()
    Some(ty) => {
      use_value(ctx, v, Some(ty), LocalType, path, op_index, "local.tee value")
      define_value(ctx, out, Some(ty), LocalType, path, op_index, "local.tee")
      ctx.local_state[idx] = v
    }
  }
}

///|
/// `Select(cond, a, b, out)`: cond は i32、a/b は同型、out は a/b と同型。
/// 純粋（movable）で、両辺は評価済みの値として扱う。
fn verify_select(
  ctx : VerifyCtx,
  cond : ValueId,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, cond, Some(I32), SelectType, path, op_index, "select cond")
  use_value(ctx, a, None, SelectType, path, op_index, "select a")
  use_value(ctx, b, None, SelectType, path, op_index, "select b")
  let n = ctx.f.values.length()
  let a_ty = if a.index >= 0 && a.index < n {
    Some(ctx.f.values[a.index])
  } else {
    None
  }
  let b_ty = if b.index >= 0 && b.index < n {
    Some(ctx.f.values[b.index])
  } else {
    None
  }
  let mut branch_ty : SType? = None
  match (a_ty, b_ty) {
    (Some(ta), Some(tb)) =>
      if ta != tb {
        ctx.add(
          SelectType,
          path,
          op_index,
          "select branches have different types: \{type_name(ta)} and \{type_name(tb)}",
        )
      } else {
        branch_ty = Some(ta)
      }
    _ => ()
  }
  define_value(ctx, out, branch_ty, SelectType, path, op_index, "select")
}

///|
/// `ExtractLane(kind, lane, input, out)`: lane は 0..lane_count-1、input は
/// v128、out は kind の結果型（i8x16/i16x8/i32x4 は i32、i64x2 は i64）。
fn verify_extract_lane(
  ctx : VerifyCtx,
  kind : V128LaneKind,
  lane : Int32,
  input : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let (input_ty, output_ty, lane_count) = lane_kind_shape(kind)
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "extract_lane lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
  use_value(
    ctx,
    input,
    Some(input_ty),
    TypeMismatch,
    path,
    op_index,
    "extract_lane input",
  )
  define_value(
    ctx,
    out,
    Some(output_ty),
    TypeMismatch,
    path,
    op_index,
    "extract_lane",
  )
}

///|
/// lane 即値の範囲検査（shape ごとの lane 数）。
fn verify_lane_range(
  ctx : VerifyCtx,
  what : String,
  kind : V128LaneKind,
  lane : Int32,
  path : Array[Int32],
  op_index : Int32,
) -> Bool {
  let lane_count = kind.lane_count()
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
    false
  } else {
    true
  }
}

///|
/// `ReplaceLane(kind, lane, vec, scalar, out)`: vec は v128、scalar は
/// shape のスカラー型（i64x2 のみ i64）、out は v128。lane 範囲も検査する。
fn verify_replace_lane(
  ctx : VerifyCtx,
  kind : V128LaneKind,
  lane : Int32,
  vec : ValueId,
  scalar : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let _ = verify_lane_range(ctx, "replace_lane", kind, lane, path, op_index)
  use_value(
    ctx,
    vec,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "replace_lane vec",
  )
  use_value(
    ctx,
    scalar,
    Some(kind.scalar_type()),
    TypeMismatch,
    path,
    op_index,
    "replace_lane scalar",
  )
  define_value(
    ctx,
    out,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "replace_lane",
  )
}

///|
/// `Splat(kind, scalar, out)`: scalar は shape のスカラー型、out は v128。
fn verify_splat(
  ctx : VerifyCtx,
  kind : V128LaneKind,
  scalar : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(
    ctx,
    scalar,
    Some(kind.scalar_type()),
    TypeMismatch,
    path,
    op_index,
    "splat scalar",
  )
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, "splat")
}

///|
/// `Bitmask`/`AllTrue`: v128 を消費して i32（0/1）を定義する。
fn verify_v128_to_i32(
  ctx : VerifyCtx,
  what : String,
  input : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(
    ctx,
    input,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    what + " input",
  )
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, what)
}

///|
/// `V128Bitselect(a, b, mask, out)`: 3 入力とも v128、出力も v128。
fn verify_v128_bitselect(
  ctx : VerifyCtx,
  a : ValueId,
  b : ValueId,
  mask : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(
    ctx,
    a,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "v128.bitselect a",
  )
  use_value(
    ctx,
    b,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "v128.bitselect b",
  )
  use_value(
    ctx,
    mask,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "v128.bitselect mask",
  )
  define_value(
    ctx,
    out,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "v128.bitselect",
  )
}

///|
/// `I8x16Shuffle(lanes, a, b, out)`: lanes は 16 要素、各 0..31。a/b/out は
/// v128。長さ・lane 範囲・型違反はすべて TypeMismatch（decode/Builder でも
/// 拒否する二重防御）。
fn verify_i8x16_shuffle(
  ctx : VerifyCtx,
  lanes : Array[Int32],
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if lanes.length() != 16 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "i8x16.shuffle lanes length \{lanes.length()} != 16",
    )
  }
  for i, lane in lanes {
    if lane < 0 || lane > 31 {
      ctx.add(
        TypeMismatch,
        path,
        op_index,
        "i8x16.shuffle lane \{lane} at index \{i} out of range 0..31",
      )
    }
  }
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, "i8x16.shuffle a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, "i8x16.shuffle b")
  define_value(
    ctx,
    out,
    Some(V128),
    TypeMismatch,
    path,
    op_index,
    "i8x16.shuffle",
  )
}

///|
/// `V128Shift(shape, kind, shift, vec, out)`: vec は v128、shift は i32、out は
/// v128。シフト量のマスク（i8x16 は `count & 7`、i16x8 は `count & 15`、
/// i32x4 は `count & 31`、i64x2 は `count & 63`）は lower が呼ぶ core simd
/// library（`@simd.i8x16_shl` / `@simd.i16x8_shl` / `@simd.i32x4_shl` /
/// `@simd.i64x2_shl` 等）が実装内で行うため、IR では i32 のまま型だけを検査
/// する。エラー文言は wasm mnemonic（`i16x8.shl` / `i32x4.shl` 等）を使う。
fn verify_v128_shift(
  ctx : VerifyCtx,
  shape : ShiftShape,
  kind : ShiftKind,
  shift : ValueId,
  vec : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = shape.mnemonic(kind)
  use_value(ctx, vec, Some(V128), TypeMismatch, path, op_index, what + " vec")
  use_value(
    ctx,
    shift,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " shift",
  )
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128Cmp(kind, a, b, out)`: 整数比較。a/b は v128、out は v128 のマスク
/// （lane ごとに全ビット 1/0）。36 種すべて同じ型規則で、shape や signed /
/// unsigned による型の違いはない（型違反の文言に wasm mnemonic を使う）。
fn verify_v128_cmp(
  ctx : VerifyCtx,
  kind : V128CmpKind,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.name()
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128Narrow(kind, a, b, out)`: 飽和 narrow。a/b は v128、out は v128。
/// 4 種すべて同じ型規則（エラー文言は wasm mnemonic + a/b/out の区別）。
fn verify_v128_narrow(
  ctx : VerifyCtx,
  kind : V128NarrowKind,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.name()
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128Extend(kind, v, out)`: 整数幅拡張。v は v128、out は v128。
/// 12 種すべて同じ型規則（エラー文言は wasm mnemonic）。
fn verify_v128_extend(
  ctx : VerifyCtx,
  kind : V128ExtendKind,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.name()
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128ExtMul(kind, a, b, out)`: 拡張乗算。a/b は v128、out は v128。
/// 12 種すべて同じ型規則（エラー文言は wasm mnemonic）。
fn verify_v128_extmul(
  ctx : VerifyCtx,
  kind : V128ExtMulKind,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.name()
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128ExtAddPairwise(kind, v, out)`: 隣接ペアの拡張加算。v は v128、out は
/// v128。4 種すべて同じ型規則（エラー文言は wasm mnemonic）。
fn verify_v128_extadd_pairwise(
  ctx : VerifyCtx,
  kind : V128ExtAddKind,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.name()
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `V128Dot(a, b, out)`: `i32x4.dot_i16x8_s` 固定。a/b は v128、out は v128。
/// エラー文言は wasm mnemonic `i32x4.dot_i16x8_s`。
fn verify_v128_dot(
  ctx : VerifyCtx,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "i32x4.dot_i16x8_s"
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5a の浮動小数点 splat: scalar（f32 / f64）を消費して v128 を定義する。
/// エラー文言は wasm mnemonic（`f32x4.splat` / `f64x2.splat`）。
fn verify_float_splat(
  ctx : VerifyCtx,
  what : String,
  scalar_ty : SType,
  scalar : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(
    ctx,
    scalar,
    Some(scalar_ty),
    TypeMismatch,
    path,
    op_index,
    what + " scalar",
  )
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5a の浮動小数点 extract_lane: lane は 0..lane_count-1、v は v128、
/// out は scalar_ty（f32 / f64）。lane 範囲外は TypeMismatch
/// （decode・Builder でも拒否する二重防御）。
fn verify_float_extract_lane(
  ctx : VerifyCtx,
  what : String,
  lane_count : Int32,
  result_ty : SType,
  lane : Int32,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  define_value(ctx, out, Some(result_ty), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5a の浮動小数点 replace_lane: lane は 0..lane_count-1、v は v128、
/// scalar は scalar_ty（f32 / f64）、out は v128。
fn verify_float_replace_lane(
  ctx : VerifyCtx,
  what : String,
  lane_count : Int32,
  scalar_ty : SType,
  lane : Int32,
  v : ValueId,
  scalar : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  use_value(
    ctx,
    scalar,
    Some(scalar_ty),
    TypeMismatch,
    path,
    op_index,
    what + " scalar",
  )
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5a の f32x4 / f64x2 単項演算: v128 -> v128。what は wasm mnemonic
/// （`f32x4.abs` / `f64x2.nearest` 等）。
fn verify_v128_float_un(
  ctx : VerifyCtx,
  what : String,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5a の f32x4 / f64x2 二項演算: a, b（v128, v128）-> v128。
/// what は wasm mnemonic（`f32x4.add` / `f64x2.pmax` 等）。
fn verify_v128_float_bin(
  ctx : VerifyCtx,
  what : String,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5b の f32x4 / f64x2 比較: a, b（v128, v128）-> v128 の lane マスク。
/// what は wasm mnemonic（`f32x4.eq` / `f64x2.ge` 等）。
fn verify_v128_float_cmp(
  ctx : VerifyCtx,
  what : String,
  a : ValueId,
  b : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, a, Some(V128), TypeMismatch, path, op_index, what + " a")
  use_value(ctx, b, Some(V128), TypeMismatch, path, op_index, what + " b")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// SIMD S5b の変換（demote/promote/convert 4/trunc_sat 4）: v128 -> v128。
/// what は wasm mnemonic（`f32x4.demote_f64x2_zero` 等）。
fn verify_v128_convert(
  ctx : VerifyCtx,
  what : String,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, v, Some(V128), TypeMismatch, path, op_index, what + " v")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `Load(kind, memarg, addr, out)`: addr は i32、out は kind の結果型。
/// memarg（align/offset）は decode/Root が作る即値で、境界検査・truncate は
/// lower の checked wrapper（Legacy と同じ `rt.mem.load_*`）が担う。
/// ここでは IR 内の型整合のみを検査する（may_trap のため pos 順序は
/// verify_region の効果順序検査が別途固定する）。
fn verify_load(
  ctx : VerifyCtx,
  kind : LoadKind,
  addr : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.mnemonic()
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  define_value(
    ctx,
    out,
    Some(kind.result_type()),
    TypeMismatch,
    path,
    op_index,
    what,
  )
}

///|
/// `Store(kind, memarg, addr, val)`: addr は i32、val は kind の値型
/// （sub-width store も元の i32/i64。truncate は lower が行う）。出力なし。
fn verify_store(
  ctx : VerifyCtx,
  kind : StoreKind,
  addr : ValueId,
  val : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.mnemonic()
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    val,
    Some(kind.value_type()),
    TypeMismatch,
    path,
    op_index,
    what + " value",
  )
}

///|
/// `LoadLane(kind, memarg, lane, addr, vec, out)`: addr は i32、vec は v128、
/// lane は kind.lane_count() の範囲（8bit=16 / 16bit=8 / 32bit=4 / 64bit=2）、
/// out は v128。memarg は decode/Root が作る即値で、境界検査と trap は lower が
/// 担う。lane 範囲外は TypeMismatch（decode 側でも拒否する二重防御）。
fn verify_load_lane(
  ctx : VerifyCtx,
  kind : LoadLaneKind,
  lane : Int32,
  addr : ValueId,
  vec : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.mnemonic()
  let lane_count = kind.lane_count()
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(ctx, vec, Some(V128), TypeMismatch, path, op_index, what + " vec")
  define_value(ctx, out, Some(V128), TypeMismatch, path, op_index, what)
}

///|
/// `StoreLane(kind, memarg, lane, addr, vec)`: addr は i32、vec は v128、
/// lane は kind.lane_count() の範囲。出力なし。
fn verify_store_lane(
  ctx : VerifyCtx,
  kind : StoreLaneKind,
  lane : Int32,
  addr : ValueId,
  vec : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.mnemonic()
  let lane_count = kind.lane_count()
  if lane < 0 || lane >= lane_count {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(ctx, vec, Some(V128), TypeMismatch, path, op_index, what + " vec")
}

///|
/// Phase 8: atomic 命令の memarg align 検査。threads 仕様では atomic 命令の
/// memarg align（log2 指数）が自然アラインメントに一致しなければならない
/// （`align <= natural` ではない）。
fn verify_atomic_memarg(
  ctx : VerifyCtx,
  what : String,
  expected_align : Int32,
  memarg : MemArg,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if memarg.align != expected_align {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what} alignment \{memarg.align} must equal natural alignment \{expected_align}",
    )
  }
}

///|
/// Phase 8: `AtomicLoad(shape, memarg, addr, out)`: addr は i32、out は
/// shape の結果型、memarg align は自然アラインメントに一致。
fn verify_atomic_load(
  ctx : VerifyCtx,
  shape : AtomicShape,
  memarg : MemArg,
  addr : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = shape.load_mnemonic()
  verify_atomic_memarg(ctx, what, shape.align_exp(), memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  define_value(
    ctx,
    out,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what,
  )
}

///|
/// Phase 8: `AtomicStore(shape, memarg, addr, val)`: addr は i32、val は
/// shape の結果型（元の i32/i64。sub-width の切り詰めは lower）、出力なし。
fn verify_atomic_store(
  ctx : VerifyCtx,
  shape : AtomicShape,
  memarg : MemArg,
  addr : ValueId,
  val : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = shape.store_mnemonic()
  verify_atomic_memarg(ctx, what, shape.align_exp(), memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    val,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what + " value",
  )
}

///|
/// Phase 8: `AtomicRmw(op, shape, memarg, addr, val, out)`: addr は i32、
/// val / out は shape の結果型、memarg align は自然アラインメントに一致。
fn verify_atomic_rmw(
  ctx : VerifyCtx,
  op : AtomicRmwOp,
  shape : AtomicShape,
  memarg : MemArg,
  addr : ValueId,
  val : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = shape.rmw_mnemonic(op)
  verify_atomic_memarg(ctx, what, shape.align_exp(), memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    val,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what + " value",
  )
  define_value(
    ctx,
    out,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what,
  )
}

///|
/// Phase 8: `AtomicCmpxchg(shape, memarg, addr, expected, replacement, out)`:
/// addr は i32、expected / replacement / out は shape の結果型、memarg align は
/// 自然アラインメントに一致。
fn verify_atomic_cmpxchg(
  ctx : VerifyCtx,
  shape : AtomicShape,
  memarg : MemArg,
  addr : ValueId,
  expected : ValueId,
  replacement : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = shape.cmpxchg_mnemonic()
  verify_atomic_memarg(ctx, what, shape.align_exp(), memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    expected,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what + " expected",
  )
  use_value(
    ctx,
    replacement,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what + " replacement",
  )
  define_value(
    ctx,
    out,
    Some(shape.result_type()),
    TypeMismatch,
    path,
    op_index,
    what,
  )
}

///|
/// Phase 8: `AtomicWait(kind, memarg, addr, expected, timeout, out)`: addr は
/// i32、expected は wait32=i32 / wait64=i64、timeout は i64、out は i32。
/// memarg align はアクセス幅の自然アラインメントに一致。
fn verify_atomic_wait(
  ctx : VerifyCtx,
  kind : AtomicWaitKind,
  memarg : MemArg,
  addr : ValueId,
  expected : ValueId,
  timeout : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = kind.mnemonic()
  verify_atomic_memarg(ctx, what, kind.align_exp(), memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    expected,
    Some(kind.expected_type()),
    TypeMismatch,
    path,
    op_index,
    what + " expected",
  )
  use_value(
    ctx,
    timeout,
    Some(I64),
    TypeMismatch,
    path,
    op_index,
    what + " timeout",
  )
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, what)
}

///|
/// Phase 8: `AtomicNotify(memarg, addr, count, out)`: addr / count / out は
/// すべて i32。memarg align は 4B の自然アラインメント指数 2 に一致。
fn verify_atomic_notify(
  ctx : VerifyCtx,
  memarg : MemArg,
  addr : ValueId,
  count : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "memory.atomic.notify"
  verify_atomic_memarg(ctx, what, 2, memarg, path, op_index)
  use_value(ctx, addr, Some(I32), TypeMismatch, path, op_index, what + " addr")
  use_value(
    ctx,
    count,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " count",
  )
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, what)
}

///|
/// Phase 7-bulk: memory.size / memory.grow / bulk memory の型検査。
fn verify_memory0(
  ctx : VerifyCtx,
  what : String,
  mem_idx : Int32,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if mem_idx != 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: memory index \{mem_idx} is out of range (only memory 0 is supported)",
    )
  }
}

///|
fn verify_memory_size(
  ctx : VerifyCtx,
  mem_idx : Int32,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  verify_memory0(ctx, "memory.size", mem_idx, path, op_index)
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, "memory.size")
}

///|
fn verify_memory_grow(
  ctx : VerifyCtx,
  mem_idx : Int32,
  delta : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  verify_memory0(ctx, "memory.grow", mem_idx, path, op_index)
  use_value(
    ctx,
    delta,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    "memory.grow delta",
  )
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, "memory.grow")
}

///|
fn verify_bulk3_i32(
  ctx : VerifyCtx,
  a0 : ValueId,
  a1 : ValueId,
  a2 : ValueId,
  l0 : String,
  l1 : String,
  l2 : String,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, a0, Some(I32), TypeMismatch, path, op_index, l0)
  use_value(ctx, a1, Some(I32), TypeMismatch, path, op_index, l1)
  use_value(ctx, a2, Some(I32), TypeMismatch, path, op_index, l2)
}

///|
/// `MemoryInit(dataidx, memidx, dst, src, len)` と `MemoryCopy` / `MemoryFill`
/// のスタック引数（すべて i32）を検査する。
fn verify_memory_init(
  ctx : VerifyCtx,
  mem_idx : Int32,
  dst : ValueId,
  src : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  verify_memory0(ctx, "memory.init", mem_idx, path, op_index)
  verify_bulk3_i32(
    ctx, dst, src, len, "memory.init dst", "memory.init src", "memory.init len",
    path, op_index,
  )
}

///|
fn verify_memory_copy(
  ctx : VerifyCtx,
  dst_mem : Int32,
  src_mem : Int32,
  dst : ValueId,
  src : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  verify_memory0(ctx, "memory.copy dst", dst_mem, path, op_index)
  verify_memory0(ctx, "memory.copy src", src_mem, path, op_index)
  verify_bulk3_i32(
    ctx, dst, src, len, "memory.copy dst", "memory.copy src", "memory.copy len",
    path, op_index,
  )
}

///|
fn verify_memory_fill(
  ctx : VerifyCtx,
  mem_idx : Int32,
  dst : ValueId,
  val : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  verify_memory0(ctx, "memory.fill", mem_idx, path, op_index)
  verify_bulk3_i32(
    ctx, dst, val, len, "memory.fill dst", "memory.fill val", "memory.fill len",
    path, op_index,
  )
}

///|
/// Phase 7-ref: `RefIsNull(v, out)`。入力は funcref/externref、出力は i32。
fn verify_ref_is_null(
  ctx : VerifyCtx,
  v : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, v, None, TypeMismatch, path, op_index, "ref.is_null input")
  let n = ctx.f.values.length()
  if v.index >= 0 && v.index < n && !is_ref_type(ctx.f.values[v.index]) {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "ref.is_null input has type \{type_name(ctx.f.values[v.index])}, expected funcref/externref",
    )
  }
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, "ref.is_null")
}

///|
fn verify_ref_func(
  ctx : VerifyCtx,
  fidx : Int32,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if fidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "ref.func index \{fidx} is out of range",
    )
  }
  define_value(
    ctx,
    out,
    Some(FuncRef),
    TypeMismatch,
    path,
    op_index,
    "ref.func",
  )
}

///|
fn verify_table_access_type(
  ctx : VerifyCtx,
  tidx : Int32,
  ty : SType,
  what : String,
  path : Array[Int32],
  op_index : Int32,
) -> Bool {
  let mut ok = true
  if tidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: table index \{tidx} is out of range",
    )
    ok = false
  }
  if !is_ref_type(ty) {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: unsupported table element type \{type_name(ty)} (funcref/externref only)",
    )
    ok = false
  }
  ok
}

///|
fn verify_table_get(
  ctx : VerifyCtx,
  tidx : Int32,
  ty : SType,
  index : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "table.get \{tidx}"
  let ok = verify_table_access_type(ctx, tidx, ty, what, path, op_index)
  use_value(
    ctx,
    index,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " index",
  )
  define_value(
    ctx,
    out,
    if ok {
      Some(ty)
    } else {
      None
    },
    TypeMismatch,
    path,
    op_index,
    what,
  )
}

///|
fn verify_table_set(
  ctx : VerifyCtx,
  tidx : Int32,
  ty : SType,
  index : ValueId,
  val : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "table.set \{tidx}"
  let ok = verify_table_access_type(ctx, tidx, ty, what, path, op_index)
  use_value(
    ctx,
    index,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " index",
  )
  use_value(
    ctx,
    val,
    if ok {
      Some(ty)
    } else {
      None
    },
    TypeMismatch,
    path,
    op_index,
    what + " value",
  )
}

///|
fn verify_table_size(
  ctx : VerifyCtx,
  tidx : Int32,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if tidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "table.size: table index \{tidx} is out of range",
    )
  }
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, "table.size")
}

///|
fn verify_table_grow(
  ctx : VerifyCtx,
  tidx : Int32,
  ty : SType,
  init_v : ValueId,
  delta : ValueId,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "table.grow \{tidx}"
  let ok = verify_table_access_type(ctx, tidx, ty, what, path, op_index)
  use_value(
    ctx,
    init_v,
    if ok {
      Some(ty)
    } else {
      None
    },
    TypeMismatch,
    path,
    op_index,
    what + " init",
  )
  use_value(
    ctx,
    delta,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " delta",
  )
  define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, what)
}

///|
fn verify_table_fill(
  ctx : VerifyCtx,
  tidx : Int32,
  ty : SType,
  dst : ValueId,
  val : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "table.fill \{tidx}"
  let ok = verify_table_access_type(ctx, tidx, ty, what, path, op_index)
  use_value(ctx, dst, Some(I32), TypeMismatch, path, op_index, what + " dst")
  use_value(
    ctx,
    val,
    if ok {
      Some(ty)
    } else {
      None
    },
    TypeMismatch,
    path,
    op_index,
    what + " val",
  )
  use_value(ctx, len, Some(I32), TypeMismatch, path, op_index, what + " len")
}

///|
fn verify_table_i32_triple(
  ctx : VerifyCtx,
  dst : ValueId,
  src : ValueId,
  len : ValueId,
  what : String,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  use_value(ctx, dst, Some(I32), TypeMismatch, path, op_index, what + " dst")
  use_value(ctx, src, Some(I32), TypeMismatch, path, op_index, what + " src")
  use_value(ctx, len, Some(I32), TypeMismatch, path, op_index, what + " len")
}

///|
fn verify_table_copy(
  ctx : VerifyCtx,
  dst_tidx : Int32,
  src_tidx : Int32,
  dst : ValueId,
  src : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if dst_tidx < 0 || src_tidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "table.copy: table index dst=\{dst_tidx} src=\{src_tidx} is out of range",
    )
  }
  verify_table_i32_triple(ctx, dst, src, len, "table.copy", path, op_index)
}

///|
fn verify_table_init(
  ctx : VerifyCtx,
  eidx : Int32,
  tidx : Int32,
  dst : ValueId,
  src : ValueId,
  len : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if eidx < 0 || tidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "table.init: index elem=\{eidx} table=\{tidx} is out of range",
    )
  }
  verify_table_i32_triple(ctx, dst, src, len, "table.init", path, op_index)
}

///|
fn verify_elem_drop(
  ctx : VerifyCtx,
  eidx : Int32,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  if eidx < 0 {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "elem.drop: elem index \{eidx} is out of range",
    )
  }
}

///|
/// `GlobalGet(gidx, ty, out)`: 定義 global の読み取り。`ty` は
/// i32/i64/f32/f64/v128 のみ許可し（参照型は TypeMismatch）、出力 `out` の
/// 型は `ty` と一致しなければならない。
fn verify_global_get(
  ctx : VerifyCtx,
  gidx : Int32,
  ty : SType,
  out : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "global.get \{gidx}"
  if !is_global_type(ty) {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: unsupported global type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
    )
    define_value(ctx, out, None, TypeMismatch, path, op_index, what)
    return
  }
  define_value(ctx, out, Some(ty), TypeMismatch, path, op_index, what)
}

///|
/// `GlobalSet(gidx, ty, val)`: 定義 global への書き込み。`ty` は
/// i32/i64/f32/f64/v128 のみ許可し（参照型は TypeMismatch）、値 `val` の型は
/// `ty` と一致しなければならない。出力なし。
fn verify_global_set(
  ctx : VerifyCtx,
  gidx : Int32,
  ty : SType,
  val : ValueId,
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "global.set \{gidx}"
  if !is_global_type(ty) {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: unsupported global type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
    )
    use_value(ctx, val, None, TypeMismatch, path, op_index, what + " value")
    return
  }
  use_value(ctx, val, Some(ty), TypeMismatch, path, op_index, what + " value")
}

///|
/// `Call(func_idx, sig_id, slot, param_types, result_types, args, results)`:
/// 直接呼び出しの型検査（Phase 7-call）。
///
/// - `param_types` / `result_types` は i32/i64/f32/f64/v128 のみ許可する
///   （参照型は TypeMismatch）。
/// - 多値結果（`result_types.length() > 1`）も Phase 7-multi で対応する。
/// - 引数は arity・型・可視性を `check_args` で検査する（arity/型違反は
///   TypeMismatch、未定義・スコープ違反は use_value のコード）。
/// - 結果は `results.length() == result_types.length()` を要求し（違反は
///   TypeMismatch）、各結果 ValueId の定義（範囲・型・二重定義）を
///   `define_value` で検査する。
fn verify_call(
  ctx : VerifyCtx,
  func_idx : Int32,
  param_types : Array[SType],
  result_types : Array[SType],
  args : Array[ValueId],
  results : Array[ValueId],
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "call \{func_idx}"
  for i, ty in param_types {
    if !is_call_type(ty) {
      ctx.add(
        TypeMismatch,
        path,
        op_index,
        "\{what}: unsupported parameter type \{type_name(ty)} at param \{i} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  for i, ty in result_types {
    if !is_call_type(ty) {
      ctx.add(
        TypeMismatch,
        path,
        op_index,
        "\{what}: unsupported result type \{type_name(ty)} at result \{i} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  check_args(
    ctx,
    args,
    param_types,
    path,
    op_index,
    what,
    TypeMismatch,
    TypeMismatch,
  )
  if results.length() != result_types.length() {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: result count \{results.length()} != result_types length \{result_types.length()}",
    )
  }
  for i, v in results {
    if i < result_types.length() {
      define_value(
        ctx,
        v,
        Some(result_types[i]),
        TypeMismatch,
        path,
        op_index,
        "\{what} result",
      )
    } else {
      define_value(ctx, v, None, TypeMismatch, path, op_index, "\{what} result")
    }
  }
}

///|
/// `CallIndirect(table_idx, type_idx, sig_id, param_types, result_types, index,
/// args, results)`: 間接呼び出しの型検査（Phase 7-indirect、直接 call と同じ規則）。
///
/// - `param_types` / `result_types` は i32/i64/f32/f64/v128 のみ許可する
///   （参照型は TypeMismatch）。
/// - 多値結果（`result_types.length() > 1`）も Phase 7-multi で対応する。
/// - table 要素索引 `index` は I32 を要求する。
/// - 引数は arity・型・可視性を `check_args` で検査する（arity/型違反は
///   TypeMismatch、未定義・スコープ違反は use_value のコード）。
/// - 結果は `results.length() == result_types.length()` を要求し（違反は
///   TypeMismatch）、各結果 ValueId の定義（範囲・型・二重定義）を
///   `define_value` で検査する。
fn verify_call_indirect(
  ctx : VerifyCtx,
  table_idx : Int32,
  type_idx : Int32,
  param_types : Array[SType],
  result_types : Array[SType],
  index : ValueId,
  args : Array[ValueId],
  results : Array[ValueId],
  path : Array[Int32],
  op_index : Int32,
) -> Unit {
  let what = "call_indirect \{table_idx} type=\{type_idx}"
  for i, ty in param_types {
    if !is_call_type(ty) {
      ctx.add(
        TypeMismatch,
        path,
        op_index,
        "\{what}: unsupported parameter type \{type_name(ty)} at param \{i} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  for i, ty in result_types {
    if !is_call_type(ty) {
      ctx.add(
        TypeMismatch,
        path,
        op_index,
        "\{what}: unsupported result type \{type_name(ty)} at result \{i} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  use_value(
    ctx,
    index,
    Some(I32),
    TypeMismatch,
    path,
    op_index,
    what + " index",
  )
  check_args(
    ctx,
    args,
    param_types,
    path,
    op_index,
    what,
    TypeMismatch,
    TypeMismatch,
  )
  if results.length() != result_types.length() {
    ctx.add(
      TypeMismatch,
      path,
      op_index,
      "\{what}: result count \{results.length()} != result_types length \{result_types.length()}",
    )
  }
  for i, v in results {
    if i < result_types.length() {
      define_value(
        ctx,
        v,
        Some(result_types[i]),
        TypeMismatch,
        path,
        op_index,
        "\{what} result",
      )
    } else {
      define_value(ctx, v, None, TypeMismatch, path, op_index, "\{what} result")
    }
  }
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
      let (operand_ty, result_ty) = bin_types(binop)
      use_value(
        ctx,
        lhs,
        Some(operand_ty),
        TypeMismatch,
        path,
        op_index,
        "bin lhs",
      )
      use_value(
        ctx,
        rhs,
        Some(operand_ty),
        TypeMismatch,
        path,
        op_index,
        "bin rhs",
      )
      define_value(
        ctx,
        out,
        Some(result_ty),
        TypeMismatch,
        path,
        op_index,
        "bin",
      )
    }
    Un(unop, v, out) => {
      // Phase 4: 単項演算のオペランド/結果型（wrap/extend の型遷移を含む）。
      let (operand_ty, result_ty) = un_types(unop)
      use_value(
        ctx,
        v,
        Some(operand_ty),
        TypeMismatch,
        path,
        op_index,
        "un operand",
      )
      define_value(
        ctx,
        out,
        Some(result_ty),
        TypeMismatch,
        path,
        op_index,
        "un",
      )
    }
    Cmp(cmpop, lhs, rhs, out) => {
      // Phase 4: 比較の両オペランドは同じ幅、結果は常に I32（design §4.3）。
      let operand_ty = cmp_operand_type(cmpop)
      use_value(
        ctx,
        lhs,
        Some(operand_ty),
        TypeMismatch,
        path,
        op_index,
        "cmp lhs",
      )
      use_value(
        ctx,
        rhs,
        Some(operand_ty),
        TypeMismatch,
        path,
        op_index,
        "cmp rhs",
      )
      define_value(ctx, out, Some(I32), TypeMismatch, path, op_index, "cmp")
    }
    LocalGet(idx, out) => verify_local_get(ctx, idx, out, path, op_index)
    LocalSet(idx, v) => verify_local_set(ctx, idx, v, path, op_index)
    LocalTee(idx, v, out) => verify_local_tee(ctx, idx, v, out, path, op_index)
    Select(cond, a, b, out) =>
      verify_select(ctx, cond, a, b, out, path, op_index)
    Drop(v) => use_value(ctx, v, None, TypeMismatch, path, op_index, "drop")
    GlobalGet(gidx, ty, out) =>
      verify_global_get(ctx, gidx, ty, out, path, op_index)
    GlobalSet(gidx, ty, val) =>
      verify_global_set(ctx, gidx, ty, val, path, op_index)
    ExtractLane(kind, lane, input, out) =>
      verify_extract_lane(ctx, kind, lane, input, out, path, op_index)
    ReplaceLane(kind, lane, vec, scalar, out) =>
      verify_replace_lane(ctx, kind, lane, vec, scalar, out, path, op_index)
    Splat(kind, scalar, out) =>
      verify_splat(ctx, kind, scalar, out, path, op_index)
    Bitmask(_, input, out) =>
      verify_v128_to_i32(ctx, "bitmask", input, out, path, op_index)
    AllTrue(_, input, out) =>
      verify_v128_to_i32(ctx, "all_true", input, out, path, op_index)
    AnyTrue(input, out) =>
      verify_v128_to_i32(ctx, "any_true", input, out, path, op_index)
    V128Bitselect(a, b, mask, out) =>
      verify_v128_bitselect(ctx, a, b, mask, out, path, op_index)
    I8x16Shuffle(lanes, a, b, out) =>
      verify_i8x16_shuffle(ctx, lanes, a, b, out, path, op_index)
    V128Shift(shape, kind, shift, vec, out) =>
      verify_v128_shift(ctx, shape, kind, shift, vec, out, path, op_index)
    V128Cmp(kind, a, b, out) =>
      verify_v128_cmp(ctx, kind, a, b, out, path, op_index)
    V128Narrow(kind, a, b, out) =>
      verify_v128_narrow(ctx, kind, a, b, out, path, op_index)
    V128Extend(kind, v, out) =>
      verify_v128_extend(ctx, kind, v, out, path, op_index)
    V128ExtMul(kind, a, b, out) =>
      verify_v128_extmul(ctx, kind, a, b, out, path, op_index)
    V128ExtAddPairwise(kind, v, out) =>
      verify_v128_extadd_pairwise(ctx, kind, v, out, path, op_index)
    V128Dot(a, b, out) => verify_v128_dot(ctx, a, b, out, path, op_index)
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令。
    F32x4Splat(scalar, out) =>
      verify_float_splat(ctx, "f32x4.splat", F32, scalar, out, path, op_index)
    F64x2Splat(scalar, out) =>
      verify_float_splat(ctx, "f64x2.splat", F64, scalar, out, path, op_index)
    F32x4ExtractLane(lane, v, out) =>
      verify_float_extract_lane(
        ctx,
        "f32x4.extract_lane",
        4,
        F32,
        lane,
        v,
        out,
        path,
        op_index,
      )
    F64x2ExtractLane(lane, v, out) =>
      verify_float_extract_lane(
        ctx,
        "f64x2.extract_lane",
        2,
        F64,
        lane,
        v,
        out,
        path,
        op_index,
      )
    F32x4ReplaceLane(lane, v, scalar, out) =>
      verify_float_replace_lane(
        ctx,
        "f32x4.replace_lane",
        4,
        F32,
        lane,
        v,
        scalar,
        out,
        path,
        op_index,
      )
    F64x2ReplaceLane(lane, v, scalar, out) =>
      verify_float_replace_lane(
        ctx,
        "f64x2.replace_lane",
        2,
        F64,
        lane,
        v,
        scalar,
        out,
        path,
        op_index,
      )
    F32x4Un(op, v, out) =>
      verify_v128_float_un(ctx, op.mnemonic(), v, out, path, op_index)
    F64x2Un(op, v, out) =>
      verify_v128_float_un(ctx, op.mnemonic(), v, out, path, op_index)
    F32x4Bin(op, a, b, out) =>
      verify_v128_float_bin(ctx, op.mnemonic(), a, b, out, path, op_index)
    F64x2Bin(op, a, b, out) =>
      verify_v128_float_bin(ctx, op.mnemonic(), a, b, out, path, op_index)
    // SIMD S5b: f32x4 / f64x2 比較・変換。
    F32x4Cmp(op, a, b, out) =>
      verify_v128_float_cmp(ctx, op.f32x4_mnemonic(), a, b, out, path, op_index)
    F64x2Cmp(op, a, b, out) =>
      verify_v128_float_cmp(ctx, op.f64x2_mnemonic(), a, b, out, path, op_index)
    V128Convert(kind, v, out) =>
      verify_v128_convert(ctx, kind.name(), v, out, path, op_index)
    Load(kind, _, addr, out) =>
      verify_load(ctx, kind, addr, out, path, op_index)
    Store(kind, _, addr, val) =>
      verify_store(ctx, kind, addr, val, path, op_index)
    LoadLane(kind, _, lane, addr, vec, out) =>
      verify_load_lane(ctx, kind, lane, addr, vec, out, path, op_index)
    StoreLane(kind, _, lane, addr, vec) =>
      verify_store_lane(ctx, kind, lane, addr, vec, path, op_index)
    AtomicLoad(shape, memarg, addr, out) =>
      verify_atomic_load(ctx, shape, memarg, addr, out, path, op_index)
    AtomicStore(shape, memarg, addr, val) =>
      verify_atomic_store(ctx, shape, memarg, addr, val, path, op_index)
    AtomicRmw(op, shape, memarg, addr, val, out) =>
      verify_atomic_rmw(ctx, op, shape, memarg, addr, val, out, path, op_index)
    AtomicCmpxchg(shape, memarg, addr, expected, replacement, out) =>
      verify_atomic_cmpxchg(
        ctx, shape, memarg, addr, expected, replacement, out, path, op_index,
      )
    AtomicWait(kind, memarg, addr, expected, timeout, out) =>
      verify_atomic_wait(
        ctx, kind, memarg, addr, expected, timeout, out, path, op_index,
      )
    AtomicNotify(memarg, addr, count, out) =>
      verify_atomic_notify(ctx, memarg, addr, count, out, path, op_index)
    AtomicFence => ()
    MemorySize(mem_idx, out) =>
      verify_memory_size(ctx, mem_idx, out, path, op_index)
    MemoryGrow(mem_idx, delta, out) =>
      verify_memory_grow(ctx, mem_idx, delta, out, path, op_index)
    MemoryInit(_, mem_idx, dst, src, len) =>
      verify_memory_init(ctx, mem_idx, dst, src, len, path, op_index)
    DataDrop(_) => ()
    MemoryCopy(dst_mem, src_mem, dst, src, len) =>
      verify_memory_copy(ctx, dst_mem, src_mem, dst, src, len, path, op_index)
    MemoryFill(mem_idx, dst, val, len) =>
      verify_memory_fill(ctx, mem_idx, dst, val, len, path, op_index)
    RefIsNull(v, out) => verify_ref_is_null(ctx, v, out, path, op_index)
    RefFunc(fidx, out) => verify_ref_func(ctx, fidx, out, path, op_index)
    TableGet(tidx, ty, index, out) =>
      verify_table_get(ctx, tidx, ty, index, out, path, op_index)
    TableSet(tidx, ty, index, val) =>
      verify_table_set(ctx, tidx, ty, index, val, path, op_index)
    TableSize(tidx, out) => verify_table_size(ctx, tidx, out, path, op_index)
    TableGrow(tidx, ty, init_v, delta, out) =>
      verify_table_grow(ctx, tidx, ty, init_v, delta, out, path, op_index)
    TableFill(tidx, ty, dst, val, len) =>
      verify_table_fill(ctx, tidx, ty, dst, val, len, path, op_index)
    TableCopy(dst_tidx, src_tidx, dst, src, len) =>
      verify_table_copy(ctx, dst_tidx, src_tidx, dst, src, len, path, op_index)
    TableInit(eidx, tidx, dst, src, len) =>
      verify_table_init(ctx, eidx, tidx, dst, src, len, path, op_index)
    ElemDrop(eidx) => verify_elem_drop(ctx, eidx, path, op_index)
    Call(func_idx, _, _, param_types, result_types, args, results) =>
      verify_call(
        ctx, func_idx, param_types, result_types, args, results, path, op_index,
      )
    CallIndirect(
      table_idx,
      type_idx,
      _,
      param_types,
      result_types,
      index,
      args,
      results,
    ) =>
      verify_call_indirect(
        ctx, table_idx, type_idx, param_types, result_types, index, args, results,
        path, op_index,
      )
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
      match try_resolve_target(ctx, stack, target, path, op_index, "br_if") {
        Some(wasm_types) =>
          check_branch_args(
            ctx,
            args,
            wasm_types,
            path,
            op_index,
            "br_if",
            BrArity,
          )
        None =>
          for v in args {
            use_value(ctx, v, None, BrType, path, op_index, "br_if")
          }
      }
    }
    Block(_, _, _)
    | Loop(_, _, _)
    | LegacyTry(_, _, _, _, _)
    | If(_, _, _, _, _) => ()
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
    Yield(args) => {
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
      check_yield_state(ctx, args, region, path)
    }
    Br(label, args) =>
      match resolve_label(stack, label) {
        Some(entry) => {
          let wasm_types = target_wasm_types(entry)
          check_branch_args(ctx, args, wasm_types, path, -1, "br", BrArity)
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
        match try_resolve_target(ctx, stack, target, path, -1, "br_table") {
          Some(types) =>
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
          None => ()
        }
      }
      if have_common {
        // 比較は Wasm 型列のみ。状態部分は全ターゲットで同一の現在値列
        // （design §4.2/§6.1.10）。
        check_branch_args(ctx, args, common, path, -1, "br_table", BrArity)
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
    Throw(_, payload_types, args) =>
      check_args(
        ctx,
        args,
        payload_types,
        path,
        -1,
        "throw payload",
        TypeMismatch,
        TypeMismatch,
      )
    Rethrow(label) =>
      match resolve_label(stack, label) {
        Some(_) => ()
        None =>
          ctx.add(
            BadLabel,
            path,
            -1,
            "rethrow target L\{label.index} is not visible",
          )
      }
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
    if ctx.def_region[i] < 0 {
      ctx.def_region[i] = 0
      ctx.defined[i] = true
    }
    i = i + 1
  }
  // 合成ゼロ初期化値の定義点は body 先頭の pos<0 Const。check_local_init_ops が
  // 配置を検査し、ここで定義済みとして登録する（collect_defs は pos<0 を飛ばす）。
  for pair in f.local_inits {
    let v = pair.1
    if v.index >= 0 &&
      v.index < f.values.length() &&
      ctx.def_region[v.index] < 0 {
      ctx.def_region[v.index] = 0
      ctx.defined[v.index] = true
    }
  }
  check_local_init_ops(ctx)
  collect_defs(ctx, f.body, [0], Body)
  // 状態写像の初期化: パラメータは関数引数値、非パラメータは合成ゼロ値。
  for i = 0; i < f.params.length() && i < ctx.local_state.length(); i = i + 1 {
    ctx.local_state[i] = { index: i, }
  }
  for pair in f.local_inits {
    let idx = pair.0
    if idx >= 0 && idx < ctx.local_state.length() {
      ctx.local_state[idx] = pair.1
    }
  }
  // 2 パス目は同じ領域 ID を振り直す（定義点のパスと使用位置のパスを一致させる）。
  ctx.next_region_id = 1
  ctx.cur_region = 0
  verify_region(ctx, f.body, [0], [], Body)
  ctx.errors
}
