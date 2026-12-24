///|
/// Builder の構築エラー（fixtures.md §1.3 の E_SSA_BUILD_* / E_SSA_BUILD_TERM_MISSING）。
/// 内部エラーを握り潰さず、Root が TranspileError として表面化できるようにする。
#derive(Eq, Debug)
pub(all) enum BuildErrorKind {
  StackUnderflow // E_SSA_BUILD_STACK_UNDERFLOW
  TypeMismatch // E_SSA_BUILD_TYPE_MISMATCH
  BadBranch // E_SSA_BUILD_BAD_BRANCH（Phase 2 の分岐 Builder 用）
  BadLocal // E_SSA_BUILD_BAD_LOCAL
  ReturnArity // E_SSA_BUILD_RET_ARITY
  AfterTerminator // E_SSA_BUILD_AFTER_TERMINATOR
  MissingTerminator // E_SSA_BUILD_TERM_MISSING
  BadRegion // E_SSA_BUILD_BAD_REGION（Phase 3: end/else の対応不正）
}

///|
pub(all) suberror BuildError {
  BuildError(BuildErrorKind, String)
}

///|
pub fn BuildErrorKind::name(self : BuildErrorKind) -> String {
  match self {
    StackUnderflow => "E_SSA_BUILD_STACK_UNDERFLOW"
    TypeMismatch => "E_SSA_BUILD_TYPE_MISMATCH"
    BadBranch => "E_SSA_BUILD_BAD_BRANCH"
    BadLocal => "E_SSA_BUILD_BAD_LOCAL"
    ReturnArity => "E_SSA_BUILD_RET_ARITY"
    AfterTerminator => "E_SSA_BUILD_AFTER_TERMINATOR"
    MissingTerminator => "E_SSA_BUILD_TERM_MISSING"
    BadRegion => "E_SSA_BUILD_BAD_REGION"
  }
}

///|
fn build_err(kind : BuildErrorKind, msg : String) -> BuildError {
  BuildError(kind, kind.name() + ": " + msg)
}

///|
/// 型のゼロ値リテラル（可変 local の関数入口初期化。design §4.4）。
/// 参照型は `ConstLit` で表現できないため Phase 2a 対象外（None）。
fn zero_lit(ty : SType) -> ConstLit? {
  match ty {
    I32 => Some(ConstLit::I32(0))
    I64 => Some(ConstLit::I64(0L))
    F32 => Some(ConstLit::F32Bits(0))
    F64 => Some(ConstLit::F64Bits(0))
    // SIMD S2: v128 のゼロ値（全ビット 0）。S1 では local/引数/戻りに
    // v128 を使えなかったが、S2 で解禁する（plan §A）。
    V128 => Some(ConstLit::V128(0L, 0L))
    // Phase 7-ref: 参照型のゼロ値は null（Runtime の -1 sentinel）。
    FuncRef | ExternRef => Some(ConstLit::NullRef(ty))
  }
}

///|
/// 二項演算の (オペランド型, 結果型)。Phase 4 の全 30 種と Phase 6 の float 14 種を
/// 幅別に分類する（design §4.3）。除算・剰余も結果は 1 値。
fn bin_types(op : BinOp) -> (SType, SType) {
  match op {
    I32Add
    | I32Sub
    | I32Mul
    | I32DivS
    | I32DivU
    | I32RemS
    | I32RemU
    | I32And
    | I32Or
    | I32Xor
    | I32Shl
    | I32ShrS
    | I32ShrU
    | I32Rotl
    | I32Rotr => (I32, I32)
    I64Add
    | I64Sub
    | I64Mul
    | I64DivS
    | I64DivU
    | I64RemS
    | I64RemU
    | I64And
    | I64Or
    | I64Xor
    | I64Shl
    | I64ShrS
    | I64ShrU
    | I64Rotl
    | I64Rotr => (I64, I64)
    F32Add | F32Sub | F32Mul | F32Div | F32Min | F32Max | F32Copysign =>
      (F32, F32)
    F64Add | F64Sub | F64Mul | F64Div | F64Min | F64Max | F64Copysign =>
      (F64, F64)
    V128Xor
    | V128And
    | V128AndNot
    | V128Or
    | I8x16Swizzle
    | I8x16Add
    | I8x16AddSatS
    | I8x16AddSatU
    | I8x16Sub
    | I8x16SubSatS
    | I8x16SubSatU
    | I8x16MinS
    | I8x16MinU
    | I8x16MaxS
    | I8x16MaxU
    | I8x16AvgrU
    | I16x8Q15MulrSatS
    | I16x8Add
    | I16x8AddSatS
    | I16x8AddSatU
    | I16x8Sub
    | I16x8SubSatS
    | I16x8SubSatU
    | I16x8Mul
    | I16x8MinS
    | I16x8MinU
    | I16x8MaxS
    | I16x8MaxU
    | I16x8AvgrU
    | I32x4Add
    | I32x4Sub
    | I32x4Mul
    | I32x4MinS
    | I32x4MinU
    | I32x4MaxS
    | I32x4MaxU
    | I64x2Add
    | I64x2Sub
    | I64x2Mul => (V128, V128)
  }
}

///|
/// extract_lane の (入力型, 出力型, lane 数)。S2 は 6 shape を扱う
/// （出力型は i64x2 のみ I64、他は I32。S/U は lower の拡張だけに影響する）。
fn lane_kind_shape(kind : V128LaneKind) -> (SType, SType, Int32) {
  (V128, kind.extract_result_type(), kind.lane_count())
}

///|
/// 単項演算の (オペランド型, 結果型)。型遷移の唯一の情報源（design §4.3）。
/// 幅変換（`I32WrapI64` / `I64ExtendI32S/U`）と `I64Eqz` の結果 I32 が例外。
/// Phase 6 の float 単項は同型、変換 22 種は幅・浮動小数点型をまたぐ。
fn un_types(op : UnOp) -> (SType, SType) {
  match op {
    I32Clz | I32Ctz | I32Popcnt | I32Eqz => (I32, I32)
    I64Clz | I64Ctz | I64Popcnt => (I64, I64)
    I64Eqz => (I64, I32)
    I32WrapI64 => (I64, I32)
    I32Extend8S | I32Extend16S => (I32, I32)
    I64Extend8S | I64Extend16S | I64Extend32S => (I64, I64)
    I64ExtendI32S | I64ExtendI32U => (I32, I64)
    F32Abs | F32Neg | F32Ceil | F32Floor | F32Trunc | F32Nearest | F32Sqrt =>
      (F32, F32)
    F64Abs | F64Neg | F64Ceil | F64Floor | F64Trunc | F64Nearest | F64Sqrt =>
      (F64, F64)
    F32ConvertI32S | F32ConvertI32U => (I32, F32)
    F32ConvertI64S | F32ConvertI64U => (I64, F32)
    F64ConvertI32S | F64ConvertI32U => (I32, F64)
    F64ConvertI64S | F64ConvertI64U => (I64, F64)
    I32TruncF32S | I32TruncF32U => (F32, I32)
    I32TruncF64S | I32TruncF64U => (F64, I32)
    I64TruncF32S | I64TruncF32U => (F32, I64)
    I64TruncF64S | I64TruncF64U => (F64, I64)
    I32TruncSatF32S | I32TruncSatF32U => (F32, I32)
    I32TruncSatF64S | I32TruncSatF64U => (F64, I32)
    I64TruncSatF32S | I64TruncSatF32U => (F32, I64)
    I64TruncSatF64S | I64TruncSatF64U => (F64, I64)
    F32DemoteF64 => (F64, F32)
    F64PromoteF32 => (F32, F64)
    I32ReinterpretF32 => (F32, I32)
    I64ReinterpretF64 => (F64, I64)
    F32ReinterpretI32 => (I32, F32)
    F64ReinterpretI64 => (I64, F64)
    V128Not
    | I8x16Abs
    | I8x16Neg
    | I8x16Popcnt
    | I16x8Abs
    | I16x8Neg
    | I32x4Abs
    | I32x4Neg
    | I64x2Abs
    | I64x2Neg => (V128, V128)
  }
}

///|
/// 比較演算のオペランド型（両辺同型）。結果は常に I32（design §4.3）。
fn cmp_operand_type(op : CmpOp) -> SType {
  match op {
    I32Eq
    | I32Ne
    | I32LtS
    | I32LtU
    | I32GtS
    | I32GtU
    | I32LeS
    | I32LeU
    | I32GeS
    | I32GeU => I32
    I64Eq
    | I64Ne
    | I64LtS
    | I64LtU
    | I64GtS
    | I64GtU
    | I64LeS
    | I64LeU
    | I64GeS
    | I64GeU => I64
    F32Eq | F32Ne | F32Lt | F32Gt | F32Le | F32Ge => F32
    F64Eq | F64Ne | F64Lt | F64Gt | F64Le | F64Ge => F64
  }
}

///|
/// Phase 1/2a の単一領域（関数本体）Builder。
/// 構造（Block/Loop/If）の構築 API は Phase 2/3（design §15-1）。
///
/// `pos` は命令列の通し位置に相当する。Phase 1 の Root は `Nop` を Builder に
/// 通知しないため、`Nop` を含む関数では命令位置がずれ得る（平坦 Phase 1 の
/// IR では pos は dump に出ず、効果演算も無いため観測差はない）。
///
/// Phase 2a の状態モデル（design §4.4）:
/// - 可変 local は `state[local_idx]` に現在の ValueId を持つ。
/// - 可変な非パラメータ local は関数入口で合成ゼロ初期化 `Const` を持ち、
///   `local_inits` に (local_idx, value) として記録する。合成 `Const` の pos は
///   `-1, -2, …`（`local_inits` の昇順）で、実命令の pos（0 以降）より小さい。
/// - 不変の非パラメータ local も、最初の `local.get` でゼロ値 `Const` を合成し、
///   `local_inits` に記録する（静的 IR には定義点が必要なため）。
pub(all) struct Builder {
  params : Array[SType]
  results : Array[SType]
  locals : Array[SType]
  mutable_locals : Array[Int32]
  values : Array[SType]
  mut stack : Array[ValueId]
  mut ops : Array[Op]
  mut term : Terminator?
  mut next_pos : Int32
  mut state : Array[ValueId] // local_idx -> 現在値（未初期化は index=-1）
  is_mutable : FixedArray[Bool]
  init_val_idx : FixedArray[Int32]
  mut init_values : Array[(Int32, ValueId)] // (local_idx, 合成ゼロ値)
  // Phase 3: 構造化制御の領域フレーム（現在の領域は `stack`/`ops`/`term`/`state`）。
  mut frames : Array[BuilderFrame]
  // frames と同長。各領域のラベルへの脱出分岐が（子孫を含めて）あったか。
  // Block/If は「正常出口の経路が存在する」判定に使う（design §5.5）。
  mut escaped : Array[Bool]
  mut next_label : Int32
  // 現在の領域が到達不能（終端済み、または子構造が脱出不能で親も到達不能）。
  mut rest_unreachable : Bool
}

///|
pub fn Builder::new(
  params : Array[SType],
  results : Array[SType],
  locals : Array[SType],
) -> Builder {
  Builder::new_with_mutable_locals(params, results, locals, [])
}

///|
/// 書き込みのある local（`mutable_locals`。パラメータ含む）を受け取る
/// Phase 2a のコンストラクタ。`mutable_locals` は昇順・一意を要求し、
/// `finish` が検査する。
pub fn Builder::new_with_mutable_locals(
  params : Array[SType],
  results : Array[SType],
  locals : Array[SType],
  mutable_locals : Array[Int32],
) -> Builder {
  let values : Array[SType] = []
  for p in params {
    values.push(p)
  }
  let num_locals = params.length() + locals.length()
  let is_mutable = FixedArray::make(num_locals, false)
  for idx in mutable_locals {
    if idx >= 0 && idx < num_locals {
      is_mutable[idx] = true
    }
  }
  let init_val_idx = FixedArray::make(num_locals, -1)
  let state : Array[ValueId] = []
  for i = 0; i < num_locals; i = i + 1 {
    state.push({ index: -1, })
  }
  for i = 0; i < params.length(); i = i + 1 {
    state[i] = { index: i, }
  }
  let b : Builder = {
    params,
    results,
    locals,
    mutable_locals,
    values,
    stack: [],
    ops: [],
    term: None,
    next_pos: 0,
    state,
    is_mutable,
    init_val_idx,
    init_values: [],
    frames: [],
    escaped: [],
    next_label: 0,
    rest_unreachable: false,
  }
  // 可変な非パラメータ local のゼロ初期化 Const（関数入口の合成演算）。
  for idx in mutable_locals {
    if idx >= params.length() && idx < num_locals {
      match b.local_type(idx) {
        Some(ty) =>
          match zero_lit(ty) {
            Some(_) => {
              let out = b.fresh(ty)
              b.state[idx] = out
              b.init_val_idx[idx] = out.index
              b.init_values.push((idx, out))
            }
            None => () // 参照型等。finish で BadLocal として表面化する。
          }
        None => ()
      }
    }
  }
  b
}

///|
fn Builder::fresh(self : Builder, ty : SType) -> ValueId {
  let id : ValueId = { index: self.values.length(), }
  self.values.push(ty)
  id
}

///|
fn Builder::local_type(self : Builder, idx : Int32) -> SType? {
  if idx < 0 {
    return None
  }
  let p = self.params.length()
  if idx < p {
    Some(self.params[idx])
  } else if idx - p < self.locals.length() {
    Some(self.locals[idx - p])
  } else {
    None
  }
}

///|
fn Builder::is_mutable_local(self : Builder, idx : Int32) -> Bool {
  idx >= 0 && idx < self.is_mutable.length() && self.is_mutable[idx]
}

///|
fn Builder::init_value_for(self : Builder, idx : Int32) -> ValueId? {
  if idx >= 0 && idx < self.init_val_idx.length() {
    let v = self.init_val_idx[idx]
    if v >= 0 {
      return Some({ index: v, })
    }
  }
  None
}

///|
/// 不変な非パラメータ local のゼロ値を合成し、関数入口の init として記録する。
fn Builder::materialize_zero(
  self : Builder,
  idx : Int32,
  ty : SType,
  what : String,
) -> ValueId raise BuildError {
  match zero_lit(ty) {
    Some(_) => {
      let out = self.fresh(ty)
      self.state[idx] = out
      self.init_val_idx[idx] = out.index
      self.init_values.push((idx, out))
      out
    }
    None =>
      raise build_err(
        BadLocal,
        "\{what}: local \{idx} type \{type_name(ty)} has no zero value in phase 2a",
      )
  }
}

///|
/// 次の命令位置を払い出す。演算を生成しない命令（local.get 等）も位置を消費する。
fn Builder::advance(self : Builder) -> Int32 {
  let pos = self.next_pos
  self.next_pos += 1
  pos
}

///|
fn Builder::push_op(self : Builder, pos : Int32, kind : OpKind) -> Unit {
  self.ops.push({ pos, kind, })
}

///|
fn Builder::check_open(self : Builder) -> Unit raise BuildError {
  if self.term is Some(_) || self.rest_unreachable {
    raise build_err(AfterTerminator, "instruction after terminator")
  }
}

///|
fn Builder::pop(self : Builder) -> ValueId raise BuildError {
  match self.stack.pop() {
    Some(id) => id
    None => raise build_err(StackUnderflow, "operand stack underflow")
  }
}

///|
fn Builder::pop_typed(
  self : Builder,
  expected : SType,
) -> ValueId raise BuildError {
  match self.stack.pop() {
    Some(id) =>
      if self.values[id.index] != expected {
        raise build_err(TypeMismatch, "operand type mismatch")
      } else {
        id
      }
    None => raise build_err(StackUnderflow, "operand stack underflow")
  }
}

///|
/// 参照型（funcref / externref）の値をスタックから pop する（Phase 7-ref）。
fn Builder::pop_ref(self : Builder, what : String) -> ValueId raise BuildError {
  match self.stack.pop() {
    Some(id) =>
      if !is_ref_type(self.values[id.index]) {
        raise build_err(
          TypeMismatch,
          "\{what}: operand type mismatch (got \{type_name(self.values[id.index])})",
        )
      } else {
        id
      }
    None => raise build_err(StackUnderflow, "operand stack underflow")
  }
}

///|
/// table の要素型が参照型であることを検査する。
fn check_table_type(what : String, ty : SType) -> Unit raise BuildError {
  if !is_ref_type(ty) {
    raise build_err(
      TypeMismatch,
      "\{what}: unsupported table element type \{type_name(ty)} (funcref/externref only)",
    )
  }
}

///|
/// `local.set`/`local.tee` の対象が書き込み可能（mutable_locals）であることを検査し、
/// 宣言型を返す。範囲外・不変 local は E_SSA_BUILD_BAD_LOCAL。
fn Builder::require_mutable_local(
  self : Builder,
  idx : Int32,
  what : String,
) -> SType raise BuildError {
  match self.local_type(idx) {
    Some(ty) =>
      if self.is_mutable_local(idx) {
        ty
      } else {
        raise build_err(
          BadLocal,
          "\{what} of immutable local \{idx} is not allowed (mutable_locals only)",
        )
      }
    None =>
      raise build_err(
        BadLocal,
        "\{what} index \{idx} out of range (locals = \{self.params.length() + self.locals.length()})",
      )
  }
}

///|
/// 呼び出し側が型を渡した場合の宣言型との一致検査（ty は省略可）。
fn Builder::check_given_type(
  self : Builder,
  idx : Int32,
  ty : SType?,
  what : String,
) -> Unit raise BuildError {
  match ty {
    Some(given) =>
      match self.local_type(idx) {
        Some(actual) =>
          if given != actual {
            raise build_err(
              TypeMismatch,
              "\{what}: given type \{type_name(given)} != declared local type \{type_name(actual)} (local \{idx})",
            )
          }
        None => ()
      }
    None => ()
  }
}

///|
/// `nop`: 演算を生成しないが、元命令位置を消費する（`pos` を 1 進める）。
pub fn Builder::nop(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
}

///|
pub fn Builder::const_i32(self : Builder, v : Int32) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(I32)
  self.push_op(self.advance(), Const(I32(v), out))
  self.stack.push(out)
}

///|
pub fn Builder::const_i64(self : Builder, v : Int64) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(I64)
  self.push_op(self.advance(), Const(I64(v), out))
  self.stack.push(out)
}

///|
/// `f32.const`: IEEE 754 の 32bit をそのままビット保持する（design §4.3）。
/// NaN payload・-0.0 を失わないため、浮動小数点値ではなく Int32 ビットを受け取る。
pub fn Builder::const_f32_bits(
  self : Builder,
  bits : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(F32)
  self.push_op(self.advance(), Const(F32Bits(bits), out))
  self.stack.push(out)
}

///|
/// `f64.const`: IEEE 754 の 64bit をそのままビット保持する（design §4.3）。
pub fn Builder::const_f64_bits(
  self : Builder,
  bits : Int64,
) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(F64)
  self.push_op(self.advance(), Const(F64Bits(bits), out))
  self.stack.push(out)
}

///|
/// `local.get`（Phase 2a は全 local 対応）。
///
/// - 不変パラメータ: 関数引数の ValueId を push（演算を生成しない。Phase 1 と同じ）。
/// - 可変 local（パラメータ含む）: `LocalGet(idx, out)` を発行し、out は
///   現在の状態値の別名（新しい ValueId ではない）を push。
/// - 不変の非パラメータ local: 関数入口のゼロ値 Const（`local_inits`）を push。
///   LocalGet op は発行しない（plan §1.1）。
pub fn Builder::local_get(self : Builder, idx : Int32) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let num_params = self.params.length()
  let num_locals = num_params + self.locals.length()
  if idx < 0 || idx >= num_locals {
    raise build_err(
      BadLocal,
      "local.get index \{idx} out of range (locals = \{num_locals})",
    )
  }
  if idx < num_params && !self.is_mutable_local(idx) {
    // 不変パラメータ: 関数引数値（Phase 1 と同じ）。
    self.stack.push(self.state[idx])
    return
  }
  if self.is_mutable_local(idx) {
    let state = self.state[idx]
    if state.index < 0 {
      raise build_err(
        BadLocal,
        "local.get index \{idx}: mutable local has no initial state",
      )
    }
    self.push_op(pos, LocalGet(idx, state))
    self.stack.push(state)
    return
  }
  // 不変の非パラメータ local: ゼロ値 Const を関数入口に合成する。
  match self.local_type(idx) {
    Some(ty) =>
      match self.init_value_for(idx) {
        Some(out) => self.stack.push(out)
        None => {
          let out = self.materialize_zero(idx, ty, "local.get")
          self.stack.push(out)
        }
      }
    None =>
      raise build_err(
        BadLocal,
        "local.get index \{idx} out of range (locals = \{num_locals})",
      )
  }
}

///|
/// `local.set`: スタックから値を消費し、`LocalSet(idx, v)` を発行する（出力なし）。
/// `state[idx]` を v に更新する。`ty` は省略可（宣言型と一致検査）。
pub fn Builder::local_set(
  self : Builder,
  idx : Int32,
  ty? : SType,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let local_ty = self.require_mutable_local(idx, "local.set")
  self.check_given_type(idx, ty, "local.set")
  let v = self.pop_typed(local_ty)
  self.push_op(pos, LocalSet(idx, v))
  self.state[idx] = v
}

///|
/// `local.tee`: スタックから値を消費し、`LocalTee(idx, v, out)` を発行する
/// （out は新規 ValueId、スタックには out を push）。`state[idx]` は v に更新する
/// （plan §1.1: out = value、state = value）。
pub fn Builder::local_tee(
  self : Builder,
  idx : Int32,
  ty? : SType,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let local_ty = self.require_mutable_local(idx, "local.tee")
  self.check_given_type(idx, ty, "local.tee")
  let v = self.pop_typed(local_ty)
  let out = self.fresh(local_ty)
  self.push_op(pos, LocalTee(idx, v, out))
  self.state[idx] = v
  self.stack.push(out)
}

///|
/// `select`: スタック（a, b, cond の順）から cond（i32）・b・a を pop し、
/// `Select(cond, a, b, out)` を発行する。両辺は評価済みの値（遅延評価しない）。
/// `ty` は省略可（a/b の型から解決。指定時は一致検査）。
pub fn Builder::select(self : Builder, ty? : SType) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let cond = self.pop_typed(I32)
  let b = self.pop()
  let a = self.pop()
  let a_ty = self.values[a.index]
  let b_ty = self.values[b.index]
  if a_ty != b_ty {
    raise build_err(
      TypeMismatch,
      "select branches have different types: \{type_name(a_ty)} and \{type_name(b_ty)}",
    )
  }
  match ty {
    Some(given) =>
      if given != a_ty {
        raise build_err(
          TypeMismatch,
          "select result type \{type_name(given)} != branch type \{type_name(a_ty)}",
        )
      }
    None => ()
  }
  let out = self.fresh(a_ty)
  self.push_op(pos, Select(cond, a, b, out))
  self.stack.push(out)
}

///|
/// `drop`: スタックから 1 値消費し、`Drop(v)` を発行する（出力なし）。
/// 値の定義演算は消さない（効果・trap はそのまま残る）。
pub fn Builder::drop(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop()
  self.push_op(pos, Drop(v))
}

///|
/// global の型検査（Phase 7-global）。I32/I64/F32/F64/V128 のみ許可し、
/// 参照型 global は E_SSA_BUILD_TYPE_MISMATCH で拒否する。
fn check_global_type(what : String, ty : SType) -> Unit raise BuildError {
  if !is_global_type(ty) {
    raise build_err(
      TypeMismatch,
      "\{what}: unsupported global type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
    )
  }
}

///|
/// Phase 7-global の `global.get`。定義 global `gidx`（値型 `ty`）の現在値を
/// 読み、`GlobalGet(gidx, ty, out)` を発行して結果値（型 `ty`）を stack に
/// push する。返り値は out（`let _ = b.global_get(...)` で捨ててよい）。
/// 効果は reads_global のため Verifier の pos 単調検査に参加する。
/// `ty` が参照型なら E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::global_get(
  self : Builder,
  gidx : Int32,
  ty : SType,
) -> ValueId raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_global_type("global.get", ty)
  let out = self.fresh(ty)
  self.push_op(pos, GlobalGet(gidx, ty, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-global の `global.set`。stack から `ty` 型の値 1 つを pop し、
/// `GlobalSet(gidx, ty, val)` を発行する（出力なし）。効果は writes_global の
/// ため Verifier の pos 単調検査に参加し、順序は保存される。
/// 型不一致・stack 不足はそれぞれ E_SSA_BUILD_TYPE_MISMATCH /
/// E_SSA_BUILD_STACK_UNDERFLOW。`ty` が参照型なら TypeMismatch。
pub fn Builder::global_set(
  self : Builder,
  gidx : Int32,
  ty : SType,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_global_type("global.set", ty)
  let v = self.pop_typed(ty)
  self.push_op(pos, GlobalSet(gidx, ty, v))
}

///|
/// Phase 4 の二項演算（i32/i64 の算術・論理・シフト・回転・除算・剰余）。
/// オペランド型・結果型は `bin_types` が決める（型不一致は E_SSA_BUILD_TYPE_MISMATCH）。
/// div/rem は may_trap として Verifier が順序固定する（効果は `BinOp::may_trap`）。
pub fn Builder::bin(self : Builder, op : BinOp) -> Unit raise BuildError {
  self.check_open()
  let (operand_ty, result_ty) = bin_types(op)
  let rhs = self.pop_typed(operand_ty)
  let lhs = self.pop_typed(operand_ty)
  let out = self.fresh(result_ty)
  self.push_op(self.advance(), Bin(op, lhs, rhs, out))
  self.stack.push(out)
}

///|
/// Phase 4 の単項演算（clz/ctz/popcnt/eqz/wrap/符号拡張）。
/// 入力型・結果型は `un_types` が決める（例: `I64Eqz: i64 -> i32`）。
pub fn Builder::un(self : Builder, op : UnOp) -> Unit raise BuildError {
  self.check_open()
  let (operand_ty, result_ty) = un_types(op)
  let v = self.pop_typed(operand_ty)
  let out = self.fresh(result_ty)
  self.push_op(self.advance(), Un(op, v, out))
  self.stack.push(out)
}

///|
/// Phase 4 の比較演算（i32/i64 の eq/ne/lt/gt/le/ge の符号・ゼロ拡張比較）。
/// 両オペランドは同じ幅（`cmp_operand_type`）で、結果は常に i32（0/1）。
pub fn Builder::cmp(self : Builder, op : CmpOp) -> Unit raise BuildError {
  self.check_open()
  let operand_ty = cmp_operand_type(op)
  let rhs = self.pop_typed(operand_ty)
  let lhs = self.pop_typed(operand_ty)
  let out = self.fresh(I32)
  self.push_op(self.advance(), Cmp(op, lhs, rhs, out))
  self.stack.push(out)
}

///|
/// 除算・剰余専用の `bin`（後方互換 API）。IR 上は `Bin(BinOp::I32DivS…, …)`
/// として表現し、結果 1 値・may_trap（ゼロ除算 / MIN ÷ -1）として Verifier が
/// 順序固定する。div/rem 以外を渡すと E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::bin_div(self : Builder, op : BinOp) -> Unit raise BuildError {
  if op.may_trap() {
    self.bin(op)
  } else {
    raise build_err(
      TypeMismatch,
      "bin_div expects a division or remainder BinOp",
    )
  }
}

///|
/// `v128.const`: 16 バイトの定数をリトルエンディアン 2 ワードでビット保持する
/// （w0 = 先頭 8 バイト、w1 = 後半 8 バイト）。
pub fn Builder::const_v128(
  self : Builder,
  w0 : Int64,
  w1 : Int64,
) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(V128)
  self.push_op(self.advance(), Const(ConstLit::V128(w0, w1), out))
  self.stack.push(out)
}

///|
/// lane 即値の範囲検査（shape ごとの lane 数）。範囲外は
/// E_SSA_BUILD_TYPE_MISMATCH（decode 側でも同じ範囲を拒否する二重防御）。
fn check_lane(
  what : String,
  kind : V128LaneKind,
  lane : Int32,
) -> Unit raise BuildError {
  let lane_count = kind.lane_count()
  if lane < 0 || lane >= lane_count {
    raise build_err(
      TypeMismatch,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
}

///|
/// lane 即値の範囲検査（lane 数だけを受け取る版。S3b の lane load/store 用）。
/// 範囲外は E_SSA_BUILD_TYPE_MISMATCH（decode 側でも同じ範囲を拒否する二重防御）。
fn check_lane_range(
  what : String,
  lane_count : Int32,
  lane : Int32,
) -> Unit raise BuildError {
  if lane < 0 || lane >= lane_count {
    raise build_err(
      TypeMismatch,
      "\{what} lane \{lane} out of range 0..\{lane_count - 1}",
    )
  }
}

///|
/// `extract_lane`: スタックから v128 を消費し、shape の結果型（i8x16/i16x8/
/// i32x4 は i32、i64x2 は i64）を push する。S/U は lower の符号拡張/
/// ゼロ拡張だけに影響する。
pub fn Builder::extract_lane(
  self : Builder,
  kind : V128LaneKind,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane("extract_lane", kind, lane)
  let (input_ty, output_ty, _) = lane_kind_shape(kind)
  let input = self.pop_typed(input_ty)
  let out = self.fresh(output_ty)
  self.push_op(pos, ExtractLane(kind, lane, input, out))
  self.stack.push(out)
}

///|
/// `replace_lane`: スタック（vec, scalar の順）から scalar・vec を pop し、
/// `ReplaceLane(kind, lane, vec, scalar, out)` を発行して v128 を push する。
/// scalar 型は i64x2 のみ i64、他は i32。
pub fn Builder::replace_lane(
  self : Builder,
  kind : V128LaneKind,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane("replace_lane", kind, lane)
  let scalar = self.pop_typed(kind.scalar_type())
  let vec = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, ReplaceLane(kind, lane, vec, scalar, out))
  self.stack.push(out)
}

///|
/// `splat`: scalar（i64x2 は i64、他は i32）を pop し、全 lane に複製した
/// v128 を push する。
pub fn Builder::splat(
  self : Builder,
  kind : V128LaneKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let scalar = self.pop_typed(kind.scalar_type())
  let out = self.fresh(V128)
  self.push_op(pos, Splat(kind, scalar, out))
  self.stack.push(out)
}

///|
/// `bitmask`: v128 を pop し、各 lane の MSB を集約した i32 を push する。
pub fn Builder::bitmask(
  self : Builder,
  kind : V128LaneKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let vec = self.pop_typed(V128)
  let out = self.fresh(I32)
  self.push_op(pos, Bitmask(kind, vec, out))
  self.stack.push(out)
}

///|
/// `all_true`: v128 を pop し、全 lane が非ゼロなら 1 の i32 を push する。
pub fn Builder::all_true(
  self : Builder,
  kind : V128LaneKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let vec = self.pop_typed(V128)
  let out = self.fresh(I32)
  self.push_op(pos, AllTrue(kind, vec, out))
  self.stack.push(out)
}

///|
/// `v128.any_true`: v128 を pop し、いずれかのビットが非ゼロなら 1 の i32 を
/// push する。shape を持たない（全 128bit の検査）。
pub fn Builder::any_true(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let vec = self.pop_typed(V128)
  let out = self.fresh(I32)
  self.push_op(pos, AnyTrue(vec, out))
  self.stack.push(out)
}

///|
/// `v128.bitselect`: スタック（a, b, mask の順、mask が上）から mask・b・a を
/// pop し、`V128Bitselect(a, b, mask, out)` を発行して v128 を push する。
/// 意味は `(a & mask) | (b & ~mask)`。
pub fn Builder::bitselect(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let mask = self.pop_typed(V128)
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Bitselect(a, b, mask, out))
  self.stack.push(out)
}

///|
/// `i8x16.shuffle`: lanes は 16 個の lane index（各 0..31）。長さ・範囲違反は
/// E_SSA_BUILD_TYPE_MISMATCH（decode 側でも拒否する二重防御）。スタック
/// （a, b の順、b が上）から b・a を pop し、
/// `I8x16Shuffle(lanes, a, b, out)` を発行して v128 を push する。
pub fn Builder::shuffle(
  self : Builder,
  lanes : Array[Int32],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  if lanes.length() != 16 {
    raise build_err(
      TypeMismatch,
      "i8x16.shuffle lanes length \{lanes.length()} != 16",
    )
  }
  for lane in lanes {
    if lane < 0 || lane > 31 {
      raise build_err(
        TypeMismatch,
        "i8x16.shuffle lane \{lane} out of range 0..31",
      )
    }
  }
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  let lanes_copy : Array[Int32] = []
  for lane in lanes {
    lanes_copy.push(lane)
  }
  self.push_op(pos, I8x16Shuffle(lanes_copy, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S4b の `i8x16` ベクタ shift（`i8x16.shl` / `i8x16.shr_s` / `i8x16.shr_u`）。
/// 既存 API の互換維持のため shape は i8x16 固定で、`v128_shift_w(I8x16, kind)`
/// へ委譲する。
pub fn Builder::v128_shift(
  self : Builder,
  kind : ShiftKind,
) -> Unit raise BuildError {
  self.v128_shift_w(I8x16, kind)
}

///|
/// SIMD S4d/S4e の形状付きベクタ shift。Wasm のスタックは
/// `[vec(v128), shift(i32)]`（shift が上）なので、shift を先に pop し、次に
/// vec を pop して `V128Shift(shape, kind, shift, vec, out)` を発行し、結果の
/// v128 を push する。シフト量のマスク（i8x16 は `count & 7`、i16x8 は
/// `count & 15`、i32x4 は `count & 31`、i64x2 は `count & 63`）は lower が
/// 呼ぶ core simd library（`@simd.i8x16_shl` / `@simd.i16x8_shl` /
/// `@simd.i32x4_shl` / `@simd.i64x2_shl` 等）が実装内で行うため、lower は
/// i32 をそのまま渡す（IR でも i32 のまま保持する）。
pub fn Builder::v128_shift_w(
  self : Builder,
  shape : ShiftShape,
  kind : ShiftKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let shift = self.pop_typed(I32)
  let vec = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Shift(shape, kind, shift, vec, out))
  self.stack.push(out)
}

///|
/// SIMD S4c の整数比較（i8x16/i16x8/i32x4 の 10 演算ずつ + i64x2 の
/// 符号付き 6 演算 = 36）。Wasm のスタックは `[a(v128), b(v128)]`（b が上）
/// なので b を先に pop し、次に a を pop して `V128Cmp(kind, a, b, out)` を
/// 発行し、結果の v128 マスク（各 lane が真なら全ビット 1、偽なら 0）を
/// push する。効果は pure（may_trap=false、副作用なし、movable、DCE 可能）。
pub fn Builder::v128_cmp(
  self : Builder,
  kind : V128CmpKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Cmp(kind, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S4f の narrow（飽和変換、4 命令）。Wasm のスタックは [a(v128), b(v128)]
/// （b が上）なので b を先に pop し、次に a を pop して
/// `V128Narrow(kind, a, b, out)` を発行し、結果の v128 を push する。
/// 飽和の意味論は lower が呼ぶ core simd library が担う。効果は pure。
pub fn Builder::v128_narrow(
  self : Builder,
  kind : V128NarrowKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Narrow(kind, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S4f の extend（整数幅拡張、12 命令）。入力 v128 を 1 つ pop して
/// `V128Extend(kind, v, out)` を発行し、結果の v128 を push する。
/// 下位/上位半分の選択と符号/ゼロ拡張は kind が表す。効果は pure。
pub fn Builder::v128_extend(
  self : Builder,
  kind : V128ExtendKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Extend(kind, v, out))
  self.stack.push(out)
}

///|
/// SIMD S4f の extmul（拡張乗算、12 命令）。Wasm のスタックは [a(v128), b(v128)]
/// （b が上）なので b を先に pop し、次に a を pop して
/// `V128ExtMul(kind, a, b, out)` を発行し、結果の v128 を push する。
/// 拡張と乗算の意味論は lower が呼ぶ core simd library が担う。効果は pure。
pub fn Builder::v128_extmul(
  self : Builder,
  kind : V128ExtMulKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128ExtMul(kind, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S4f の extadd_pairwise（隣接ペアの拡張加算、4 命令）。入力 v128 を
/// 1 つ pop して `V128ExtAddPairwise(kind, v, out)` を発行し、結果の v128 を
/// push する。効果は pure。
pub fn Builder::v128_extadd_pairwise(
  self : Builder,
  kind : V128ExtAddKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128ExtAddPairwise(kind, v, out))
  self.stack.push(out)
}

///|
/// SIMD S4f の `i32x4.dot_i16x8_s`（i16x8 の隣接ペア積和を i32x4 へ）。
/// Wasm のスタックは [a(v128), b(v128)]（b が上）なので b を先に pop し、
/// 次に a を pop して `V128Dot(a, b, out)` を発行し、結果の v128 を push する。
/// 積和は飽和なしの wrap で、意味論は lower が呼ぶ core simd library が担う。
/// 効果は pure。
pub fn Builder::v128_dot(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Dot(a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f32x4.splat` / `f64x2.splat`。スタックからスカラー
/// （f32 / f64）を 1 つ pop し、`F32x4Splat` / `F64x2Splat` を発行して
/// 結果の v128 を push する。効果は pure（nan=true、movable）。
pub fn Builder::v128_f32x4_splat(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let scalar = self.pop_typed(F32)
  let out = self.fresh(V128)
  self.push_op(pos, F32x4Splat(scalar, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f64x2.splat`。f64 を pop して v128 を push する。
pub fn Builder::v128_f64x2_splat(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let scalar = self.pop_typed(F64)
  let out = self.fresh(V128)
  self.push_op(pos, F64x2Splat(scalar, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f32x4.extract_lane` / `f64x2.extract_lane`。v128 を pop し、
/// lane 番号の lane（f32x4 は 0..3、f64x2 は 0..1）をスカラー
/// （f32 / f64）として push する。lane 範囲外は E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::v128_f32x4_extract_lane(
  self : Builder,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("f32x4.extract_lane", 4, lane)
  let v = self.pop_typed(V128)
  let out = self.fresh(F32)
  self.push_op(pos, F32x4ExtractLane(lane, v, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f64x2.extract_lane`。v128 を pop して f64 を push する。
pub fn Builder::v128_f64x2_extract_lane(
  self : Builder,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("f64x2.extract_lane", 2, lane)
  let v = self.pop_typed(V128)
  let out = self.fresh(F64)
  self.push_op(pos, F64x2ExtractLane(lane, v, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f32x4.replace_lane` / `f64x2.replace_lane`。Wasm のスタックは
/// `[v128, scalar]`（scalar が上）なので scalar（f32 / f64）を先に pop し、
/// 次に v128 を pop して `F32x4ReplaceLane` / `F64x2ReplaceLane` を発行し、
/// 結果の v128 を push する。lane 範囲外は E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::v128_f32x4_replace_lane(
  self : Builder,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("f32x4.replace_lane", 4, lane)
  let scalar = self.pop_typed(F32)
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F32x4ReplaceLane(lane, v, scalar, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の `f64x2.replace_lane`。f64 と v128 を pop して v128 を push する。
pub fn Builder::v128_f64x2_replace_lane(
  self : Builder,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("f64x2.replace_lane", 2, lane)
  let scalar = self.pop_typed(F64)
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F64x2ReplaceLane(lane, v, scalar, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の f32x4 単項演算（abs/neg/sqrt/ceil/floor/trunc/nearest）。
/// v128 を pop して `F32x4Un(op, v, out)` を発行し、v128 を push する。
pub fn Builder::v128_f32x4_un(
  self : Builder,
  op : F32UnOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F32x4Un(op, v, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の f64x2 単項演算（abs/neg/sqrt/ceil/floor/trunc/nearest）。
pub fn Builder::v128_f64x2_un(
  self : Builder,
  op : F64UnOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F64x2Un(op, v, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の f32x4 二項演算（add/sub/mul/div/min/max/pmin/pmax）。
/// Wasm のスタックは `[a, b]`（b が上）なので b を先に pop し、次に a を pop
/// して `F32x4Bin(op, a, b, out)` を発行し、v128 を push する。
pub fn Builder::v128_f32x4_bin(
  self : Builder,
  op : F32BinOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F32x4Bin(op, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S5a の f64x2 二項演算（add/sub/mul/div/min/max/pmin/pmax）。
pub fn Builder::v128_f64x2_bin(
  self : Builder,
  op : F64BinOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F64x2Bin(op, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S5b の f32x4 比較（eq/ne/lt/gt/le/ge）。Wasm のスタックは `[a, b]`
/// （b が上）なので b を先に pop し、次に a を pop して
/// `F32x4Cmp(op, a, b, out)` を発行し、結果の v128（lane マスク）を push する。
/// 効果は pure。
pub fn Builder::v128_f32x4_cmp(
  self : Builder,
  op : FloatCmpOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F32x4Cmp(op, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S5b の f64x2 比較（eq/ne/lt/gt/le/ge）。スタック [a, b] を pop して
/// `F64x2Cmp(op, a, b, out)` を発行し、結果の v128（lane マスク）を push する。
pub fn Builder::v128_f64x2_cmp(
  self : Builder,
  op : FloatCmpOp,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let b = self.pop_typed(V128)
  let a = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, F64x2Cmp(op, a, b, out))
  self.stack.push(out)
}

///|
/// SIMD S5b の変換 10 命令（f32x4.demote_f64x2_zero / f64x2.promote_low_f32x4 /
/// i32x4.trunc_sat_f32x4_s/u / f32x4.convert_i32x4_s/u /
/// i32x4.trunc_sat_f64x2_s_zero/u_zero / f64x2.convert_low_i32x4_s/u）。
/// v128 を 1 つ pop して `V128Convert(kind, v, out)` を発行し、結果の v128 を
/// push する。効果は pure（trunc_sat は飽和で trap しない）。
pub fn Builder::v128_convert(
  self : Builder,
  kind : V128ConvertKind,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_typed(V128)
  let out = self.fresh(V128)
  self.push_op(pos, V128Convert(kind, v, out))
  self.stack.push(out)
}

///|
/// Phase 7-memory-1 の基本 load（`i32.load` 等 14 種）と SIMD S3a の
/// `v128.load`。
///
/// スタック先頭の addr（i32）を pop し、`Load(kind, memarg, addr, out)` を
/// 発行して結果値（`kind.result_type()`）を push する。返り値は out
/// （root は `let _ = b.load(...)` で捨ててよい）。
///
/// 効果は may_trap（境界検査）+ reads_memory で、Verifier の pos 単調検査に
/// 参加する。bounds/trap 語彙と checked wrapper は lower（Legacy と同じ
/// `rt.mem.load_*`）が担う。型違反は E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::load(
  self : Builder,
  kind : LoadKind,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  let pos = self.advance()
  let addr = self.pop_typed(I32)
  let out = self.fresh(kind.result_type())
  self.push_op(pos, Load(kind, memarg, addr, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-memory-1 の基本 store（`i32.store` 等 9 種）と SIMD S3a の
/// `v128.store`。
///
/// スタックは Wasm のスタック順（addr を積んでから val を積む）なので、
/// val（`kind.value_type()`）を先に pop し、次に addr（i32）を pop して
/// `Store(kind, memarg, addr, val)` を発行する（出力なし）。
/// 効果は may_trap + writes_memory で、Verifier の pos 単調検査に参加する。
pub fn Builder::store(
  self : Builder,
  kind : StoreKind,
  memarg : MemArg,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let val = self.pop_typed(kind.value_type())
  let addr = self.pop_typed(I32)
  self.push_op(pos, Store(kind, memarg, addr, val))
}

///|
/// S3b の `load_extend` が受け取れる LoadKind（widen load 6 種）か。
fn is_extend_load_kind(kind : LoadKind) -> Bool {
  match kind {
    V128Load8x8S
    | V128Load8x8U
    | V128Load16x4S
    | V128Load16x4U
    | V128Load32x2S
    | V128Load32x2U => true
    _ => false
  }
}

///|
/// S3b の `load_splat` が受け取れる LoadKind（splat load 4 種）か。
fn is_splat_load_kind(kind : LoadKind) -> Bool {
  match kind {
    V128Load8Splat | V128Load16Splat | V128Load32Splat | V128Load64Splat => true
    _ => false
  }
}

///|
/// S3b の `load_zero` が受け取れる LoadKind（zero load 2 種）か。
fn is_zero_load_kind(kind : LoadKind) -> Bool {
  match kind {
    V128Load32Zero | V128Load64Zero => true
    _ => false
  }
}

///|
/// SIMD S3b の widen load（`v128.load8x8_s/u`, `load16x4_s/u`,
/// `load32x2_s/u`）。
///
/// `load` と同じくスタック先頭の addr（i32）を pop し、`Load(kind, memarg,
/// addr, out)` を発行して v128 を push する。`kind` が widen load 以外なら
/// E_SSA_BUILD_TYPE_MISMATCH（呼び出し側の種類取り違えを早期に止める）。
pub fn Builder::load_extend(
  self : Builder,
  kind : LoadKind,
  memarg : MemArg,
) -> ValueId raise BuildError {
  if !is_extend_load_kind(kind) {
    raise build_err(
      TypeMismatch,
      "load_extend requires an extend load kind, got \{kind.mnemonic()}",
    )
  }
  self.load(kind, memarg)
}

///|
/// SIMD S3b の splat load（`v128.load8/16/32/64_splat`）。`load` と同じ
/// スタック規則（addr i32 → v128）。`kind` が splat load 以外なら
/// E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::load_splat(
  self : Builder,
  kind : LoadKind,
  memarg : MemArg,
) -> ValueId raise BuildError {
  if !is_splat_load_kind(kind) {
    raise build_err(
      TypeMismatch,
      "load_splat requires a splat load kind, got \{kind.mnemonic()}",
    )
  }
  self.load(kind, memarg)
}

///|
/// SIMD S3b の zero load（`v128.load32_zero` / `v128.load64_zero`）。`load` と
/// 同じスタック規則（addr i32 → v128）。`kind` が zero load 以外なら
/// E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::load_zero(
  self : Builder,
  kind : LoadKind,
  memarg : MemArg,
) -> ValueId raise BuildError {
  if !is_zero_load_kind(kind) {
    raise build_err(
      TypeMismatch,
      "load_zero requires a zero load kind, got \{kind.mnemonic()}",
    )
  }
  self.load(kind, memarg)
}

///|
/// SIMD S3b の lane load（`v128.load8/16/32/64_lane`）。
///
/// Wasm のスタックは `[addr(i32), vec(v128)]`（addr を先に積む）なので、
/// vec（v128）を先に pop し、次に addr（i32）を pop して
/// `LoadLane(kind, memarg, lane, addr, vec, out)` を発行し、結果の v128 を
/// push する。lane 範囲は `kind.lane_count()`、範囲外は
/// E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::load_lane(
  self : Builder,
  kind : LoadLaneKind,
  memarg : MemArg,
  lane : Int32,
) -> ValueId raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("load_lane", kind.lane_count(), lane)
  let vec = self.pop_typed(V128)
  let addr = self.pop_typed(I32)
  let out = self.fresh(kind.result_type())
  self.push_op(pos, LoadLane(kind, memarg, lane, addr, vec, out))
  self.stack.push(out)
  out
}

///|
/// SIMD S3b の lane store（`v128.store8/16/32/64_lane`）。
///
/// Wasm のスタックは `[addr(i32), vec(v128)]` なので vec を先に pop し、次に
/// addr を pop して `StoreLane(kind, memarg, lane, addr, vec)` を発行する
/// （出力なし）。lane 範囲は `kind.lane_count()`、範囲外は
/// E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::store_lane(
  self : Builder,
  kind : StoreLaneKind,
  memarg : MemArg,
  lane : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  check_lane_range("store_lane", kind.lane_count(), lane)
  let vec = self.pop_typed(V128)
  let addr = self.pop_typed(I32)
  self.push_op(pos, StoreLane(kind, memarg, lane, addr, vec))
}

///|
/// Phase 8: atomic 命令の memarg align 検査。threads 仕様は atomic 命令の
/// memarg align が自然アラインメントの指数に **一致** することを要求する
/// （非 atomic の `align <= natural` とは異なる。decode/Root 検証でも
/// 同じ条件を検査する）。ここでは手組み IR の取り違えを Builder で止める。
fn check_atomic_memarg(
  what : String,
  expected_align : Int32,
  memarg : MemArg,
) -> Unit raise BuildError {
  if memarg.align != expected_align {
    raise build_err(
      TypeMismatch,
      "\{what} alignment \{memarg.align} must equal natural alignment \{expected_align}",
    )
  }
}

///|
/// Phase 8: atomic load（`i32.atomic.load` 等 7 命令）。addr（i32）を pop し、
/// `AtomicLoad(shape, memarg, addr, out)` を発行して shape の結果型を push する。
/// 効果は may_trap + reads_memory + sync（順序固定・DCE 不可）。
pub fn Builder::atomic_load(
  self : Builder,
  shape : AtomicShape,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  let name = shape.load_mnemonic()
  check_atomic_memarg(name, shape.align_exp(), memarg)
  let pos = self.advance()
  let addr = self.pop_typed(I32)
  let out = self.fresh(shape.result_type())
  self.push_op(pos, AtomicLoad(shape, memarg, addr, out))
  self.stack.push(out)
  out
}

///|
/// Phase 8: atomic store（`i32.atomic.store` 等 7 命令）。Wasm のスタック順
/// `[addr(i32), val(shape.result_type())]` なので val を先に pop し、addr を
/// pop して `AtomicStore(shape, memarg, addr, val)` を発行する（出力なし）。
/// 効果は may_trap + writes_memory + sync（順序固定・DCE 不可）。
pub fn Builder::atomic_store(
  self : Builder,
  shape : AtomicShape,
  memarg : MemArg,
) -> Unit raise BuildError {
  self.check_open()
  let name = shape.store_mnemonic()
  check_atomic_memarg(name, shape.align_exp(), memarg)
  let pos = self.advance()
  let val = self.pop_typed(shape.result_type())
  let addr = self.pop_typed(I32)
  self.push_op(pos, AtomicStore(shape, memarg, addr, val))
}

///|
/// Phase 8: atomic RMW（add/sub/and/or/xor/xchg × 7 形状 = 42 命令）。Wasm の
/// スタック順 `[addr(i32), val(shape.result_type())]` なので val を先に pop し、
/// addr を pop して `AtomicRmw(op, shape, memarg, addr, val, out)` を発行し、
/// 旧値を push する。効果は may_trap + reads_memory + writes_memory + sync。
pub fn Builder::atomic_rmw(
  self : Builder,
  op : AtomicRmwOp,
  shape : AtomicShape,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  let name = shape.rmw_mnemonic(op)
  check_atomic_memarg(name, shape.align_exp(), memarg)
  let pos = self.advance()
  let val = self.pop_typed(shape.result_type())
  let addr = self.pop_typed(I32)
  let out = self.fresh(shape.result_type())
  self.push_op(pos, AtomicRmw(op, shape, memarg, addr, val, out))
  self.stack.push(out)
  out
}

///|
/// Phase 8: atomic cmpxchg（7 命令）。Wasm のスタック順
/// `[addr(i32), expected, replacement]` なので replacement、expected、addr の順に
/// pop して `AtomicCmpxchg(shape, memarg, addr, expected, replacement, out)` を
/// 発行し、旧値を push する。expected/replacement/結果は shape の値型。
/// 効果は may_trap + reads_memory + writes_memory + sync。
pub fn Builder::atomic_cmpxchg(
  self : Builder,
  shape : AtomicShape,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  let name = shape.cmpxchg_mnemonic()
  check_atomic_memarg(name, shape.align_exp(), memarg)
  let pos = self.advance()
  let replacement = self.pop_typed(shape.result_type())
  let expected = self.pop_typed(shape.result_type())
  let addr = self.pop_typed(I32)
  let out = self.fresh(shape.result_type())
  self.push_op(
    pos,
    AtomicCmpxchg(shape, memarg, addr, expected, replacement, out),
  )
  self.stack.push(out)
  out
}

///|
/// Phase 8: `memory.atomic.wait32` / `wait64`。Wasm のスタック順
/// `[addr(i32), expected(kind.expected_type()), timeout(i64)]` なので timeout、
/// expected、addr の順に pop して `AtomicWait(kind, memarg, addr, expected,
/// timeout, out)` を発行し、i32（1=not-equal / 2=timed-out）を push する。
/// 効果は may_trap + reads_memory + host_reentry + sync。
pub fn Builder::atomic_wait(
  self : Builder,
  kind : AtomicWaitKind,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  check_atomic_memarg(kind.mnemonic(), kind.align_exp(), memarg)
  let pos = self.advance()
  let timeout = self.pop_typed(I64)
  let expected = self.pop_typed(kind.expected_type())
  let addr = self.pop_typed(I32)
  let out = self.fresh(I32)
  self.push_op(pos, AtomicWait(kind, memarg, addr, expected, timeout, out))
  self.stack.push(out)
  out
}

///|
/// Phase 8: `memory.atomic.notify`。Wasm のスタック順 `[addr(i32), count(i32)]`
/// なので count、addr の順に pop して `AtomicNotify(memarg, addr, count, out)`
/// を発行し、i32（wake した waiter 数）を push する。memarg align は 4B の
/// 自然アラインメント指数 2 に一致すること。効果は may_trap + reads_memory +
/// host_reentry + sync。
pub fn Builder::atomic_notify(
  self : Builder,
  memarg : MemArg,
) -> ValueId raise BuildError {
  self.check_open()
  check_atomic_memarg("memory.atomic.notify", 2, memarg)
  let pos = self.advance()
  let count = self.pop_typed(I32)
  let addr = self.pop_typed(I32)
  let out = self.fresh(I32)
  self.push_op(pos, AtomicNotify(memarg, addr, count, out))
  self.stack.push(out)
  out
}

///|
/// Phase 8: `atomic.fence`。オペランドを消費せず結果も push しない
/// （スタック効果なし）。効果は sync のみで、memory 無しのモジュールでも
/// 適格。順序固定・DCE 不可のため lower は常に `rt.mem.atomic_fence()` を残す。
pub fn Builder::atomic_fence(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.push_op(pos, AtomicFence)
}

///|
/// Phase 7-bulk: memory 0 固定の検査（IR 契約上 memidx は 0 のみ）。
fn check_memory0(what : String, mem_idx : Int32) -> Unit raise BuildError {
  if mem_idx != 0 {
    raise build_err(
      TypeMismatch,
      "\{what}: memory index \{mem_idx} is out of range (only memory 0 is supported)",
    )
  }
}

///|
/// Phase 7-bulk: `memory.size`（memory 0）。結果 i32（pages）を push する。
pub fn Builder::memory_size(
  self : Builder,
  mem_idx : Int32,
) -> ValueId raise BuildError {
  self.check_open()
  check_memory0("memory.size", mem_idx)
  let pos = self.advance()
  let out = self.fresh(I32)
  self.push_op(pos, MemorySize(mem_idx, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-bulk: `memory.grow`（memory 0）。delta（i32）を pop し、旧 pages
/// （i32、失敗時 -1）を push する。効果は writes_memory。
pub fn Builder::memory_grow(
  self : Builder,
  mem_idx : Int32,
) -> ValueId raise BuildError {
  self.check_open()
  check_memory0("memory.grow", mem_idx)
  let pos = self.advance()
  let delta = self.pop_typed(I32)
  let out = self.fresh(I32)
  self.push_op(pos, MemoryGrow(mem_idx, delta, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-bulk: `memory.init dataidx memidx`。スタック [dst, src, len] を
/// len → src → dst の順に pop する（すべて i32）。出力なし。
pub fn Builder::memory_init(
  self : Builder,
  data_idx : Int32,
  mem_idx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  check_memory0("memory.init", mem_idx)
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let src = self.pop_typed(I32)
  let dst = self.pop_typed(I32)
  self.push_op(pos, MemoryInit(data_idx, mem_idx, dst, src, len))
}

///|
/// Phase 7-bulk: `data.drop dataidx`。入力なし・出力なし。
pub fn Builder::data_drop(
  self : Builder,
  data_idx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.push_op(pos, DataDrop(data_idx))
}

///|
/// Phase 7-bulk: `memory.copy`。スタック [dst, src, len] を len → src → dst の
/// 順に pop する（すべて i32）。出力なし。メモリは 0 固定。
pub fn Builder::memory_copy(
  self : Builder,
  dst_mem : Int32,
  src_mem : Int32,
) -> Unit raise BuildError {
  self.check_open()
  check_memory0("memory.copy dst", dst_mem)
  check_memory0("memory.copy src", src_mem)
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let src = self.pop_typed(I32)
  let dst = self.pop_typed(I32)
  self.push_op(pos, MemoryCopy(dst_mem, src_mem, dst, src, len))
}

///|
/// Phase 7-bulk: `memory.fill`。スタック [dst, val, len] を len → val → dst の
/// 順に pop する（すべて i32）。出力なし。
pub fn Builder::memory_fill(
  self : Builder,
  mem_idx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  check_memory0("memory.fill", mem_idx)
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let val = self.pop_typed(I32)
  let dst = self.pop_typed(I32)
  self.push_op(pos, MemoryFill(mem_idx, dst, val, len))
}

///|
/// Phase 7-ref: `ref.null <ty>`。ty は funcref/externref。null 値（-1 sentinel）
/// を表す `Const(NullRef(ty))` を発行して結果値を push する。
pub fn Builder::ref_null(
  self : Builder,
  ty : SType,
) -> ValueId raise BuildError {
  self.check_open()
  if !is_ref_type(ty) {
    raise build_err(
      TypeMismatch,
      "ref.null: unsupported type \{type_name(ty)} (funcref/externref only)",
    )
  }
  let out = self.fresh(ty)
  self.push_op(self.advance(), Const(NullRef(ty), out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-ref: `ref.is_null`。参照値を pop し、i32 0/1 を push する。
pub fn Builder::ref_is_null(self : Builder) -> ValueId raise BuildError {
  self.check_open()
  let pos = self.advance()
  let v = self.pop_ref("ref.is_null")
  let out = self.fresh(I32)
  self.push_op(pos, RefIsNull(v, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-ref: `ref.func <fidx>`。funcref（Runtime では関数索引 Int）を push する。
pub fn Builder::ref_func(
  self : Builder,
  fidx : Int32,
) -> ValueId raise BuildError {
  self.check_open()
  if fidx < 0 {
    raise build_err(TypeMismatch, "ref.func index \{fidx} is out of range")
  }
  let out = self.fresh(FuncRef)
  self.push_op(self.advance(), RefFunc(fidx, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-table: `table.get <tidx>`（要素型 ty）。idx（i32）を pop し、ty を push。
pub fn Builder::table_get(
  self : Builder,
  tidx : Int32,
  ty : SType,
) -> ValueId raise BuildError {
  self.check_open()
  check_table_type("table.get", ty)
  let pos = self.advance()
  let index = self.pop_typed(I32)
  let out = self.fresh(ty)
  self.push_op(pos, TableGet(tidx, ty, index, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-table: `table.set <tidx>`。スタック [index, val] を val → index の順に pop。
pub fn Builder::table_set(
  self : Builder,
  tidx : Int32,
  ty : SType,
) -> Unit raise BuildError {
  self.check_open()
  check_table_type("table.set", ty)
  let pos = self.advance()
  let val = self.pop_typed(ty)
  let index = self.pop_typed(I32)
  self.push_op(pos, TableSet(tidx, ty, index, val))
}

///|
/// Phase 7-table: `table.size <tidx>`。i32 を push する。
pub fn Builder::table_size(
  self : Builder,
  tidx : Int32,
) -> ValueId raise BuildError {
  self.check_open()
  let pos = self.advance()
  let out = self.fresh(I32)
  self.push_op(pos, TableSize(tidx, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-table: `table.grow <tidx>`。スタック [init(ty), delta(i32)] を
/// delta → init の順に pop し、旧サイズ（失敗時 -1）の i32 を push する。
pub fn Builder::table_grow(
  self : Builder,
  tidx : Int32,
  ty : SType,
) -> ValueId raise BuildError {
  self.check_open()
  check_table_type("table.grow", ty)
  let pos = self.advance()
  let delta = self.pop_typed(I32)
  let init_v = self.pop_typed(ty)
  let out = self.fresh(I32)
  self.push_op(pos, TableGrow(tidx, ty, init_v, delta, out))
  self.stack.push(out)
  out
}

///|
/// Phase 7-table: `table.fill <tidx>`。スタック [dst(i32), val(ty), len(i32)] を
/// len → val → dst の順に pop する。
pub fn Builder::table_fill(
  self : Builder,
  tidx : Int32,
  ty : SType,
) -> Unit raise BuildError {
  self.check_open()
  check_table_type("table.fill", ty)
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let val = self.pop_typed(ty)
  let dst = self.pop_typed(I32)
  self.push_op(pos, TableFill(tidx, ty, dst, val, len))
}

///|
/// Phase 7-table: `table.copy dst_t src_t`。スタック [dst, src, len] を
/// len → src → dst の順に pop する。
pub fn Builder::table_copy(
  self : Builder,
  dst_tidx : Int32,
  src_tidx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let src = self.pop_typed(I32)
  let dst = self.pop_typed(I32)
  self.push_op(pos, TableCopy(dst_tidx, src_tidx, dst, src, len))
}

///|
/// Phase 7-table: `table.init eidx tidx`。スタック [dst, src, len] を
/// len → src → dst の順に pop する。
pub fn Builder::table_init(
  self : Builder,
  eidx : Int32,
  tidx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let len = self.pop_typed(I32)
  let src = self.pop_typed(I32)
  let dst = self.pop_typed(I32)
  self.push_op(pos, TableInit(eidx, tidx, dst, src, len))
}

///|
/// Phase 7-table: `elem.drop eidx`。入力なし・出力なし。
pub fn Builder::elem_drop(
  self : Builder,
  eidx : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.push_op(pos, ElemDrop(eidx))
}

///|
/// Phase 7-call の直接呼び出し（`call $f`）。定義関数 `func_idx` のシグネチャを
/// `sig_id`/`slot`（Runtime の `rt.fn_sig_{sig_id}[slot]`）と型列
/// `params`/`results` で受け取る。
///
/// スタックから引数を右（最後の引数）から順に pop して型検査し、`args` を
/// Wasm の引数順（左から右）に並べる。結果は `results` の型ごとに新しい
/// `ValueId` を作って左から順に stack に push する（多値結果対応）。
/// 型は参照型・多値結果を含む SType を許可し、引数不足は
/// E_SSA_BUILD_STACK_UNDERFLOW、引数型不一致は E_SSA_BUILD_TYPE_MISMATCH。
/// 効果は calls/may_trap/読書き memory・global・table 等のため Verifier の
/// pos 単調検査に参加する。
pub fn Builder::call(
  self : Builder,
  func_idx : Int32,
  sig_id : Int32,
  slot : Int32,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  for ty in params {
    if !is_call_type(ty) {
      raise build_err(
        TypeMismatch,
        "call \{func_idx}: unsupported parameter type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  for ty in results {
    if !is_call_type(ty) {
      raise build_err(
        TypeMismatch,
        "call \{func_idx}: unsupported result type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  let n = params.length()
  let popped : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    popped.push(self.pop_typed(params[n - 1 - i]))
  }
  let args : Array[ValueId] = Array(capacity=n)
  for i = n - 1; i >= 0; i = i - 1 {
    args.push(popped[i])
  }
  let result_values : Array[ValueId] = []
  for ty in results {
    result_values.push(self.fresh(ty))
  }
  // 呼び出し側の配列と IR 内の配列を共有しない（op はイミュータブルに扱う）。
  let param_types : Array[SType] = []
  for ty in params {
    param_types.push(ty)
  }
  let result_types : Array[SType] = []
  for ty in results {
    result_types.push(ty)
  }
  self.push_op(
    pos,
    Call(func_idx, sig_id, slot, param_types, result_types, args, result_values),
  )
  for out in result_values {
    self.stack.push(out)
  }
}

///|
/// Phase 7-indirect の間接呼び出し（`call_indirect (type $t)`）。table
/// `table_idx` の要素索引 `index`（I32）で callee を選び、シグネチャは
/// `type_idx` と canonical signature の `sig_id`、型列は `params`/`results`
/// で受け取る（`sig_id` は Runtime の `rt.fn_sig_{sig_id}[slot]` 用）。
///
/// Wasm のスタックは `[args..., index]`（index が最上）なので、`index`（I32）を
/// pop し、引数を右（最後の引数）から順に pop して型検査した上で、`args` を
/// Wasm の引数順（左から右）に並べる。結果は `results` の型ごとに新しい
/// `ValueId` を作って左から順に stack に push する（多値結果対応）。
/// 型は参照型・多値結果を含む SType を許可し、スタック不足は
/// E_SSA_BUILD_STACK_UNDERFLOW、index/引数型不一致は
/// E_SSA_BUILD_TYPE_MISMATCH。
pub fn Builder::call_indirect(
  self : Builder,
  table_idx : Int32,
  type_idx : Int32,
  sig_id : Int32,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let what = "call_indirect table=\{table_idx} type=\{type_idx}"
  for ty in params {
    if !is_call_type(ty) {
      raise build_err(
        TypeMismatch,
        "\{what}: unsupported parameter type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  for ty in results {
    if !is_call_type(ty) {
      raise build_err(
        TypeMismatch,
        "\{what}: unsupported result type \{type_name(ty)} (i32/i64/f32/f64/v128 only)",
      )
    }
  }
  // stack の最上は table 要素索引（i32）。引数より後に積まれる。
  let index = self.pop_typed(I32)
  let n = params.length()
  let popped : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    popped.push(self.pop_typed(params[n - 1 - i]))
  }
  let args : Array[ValueId] = Array(capacity=n)
  for i = n - 1; i >= 0; i = i - 1 {
    args.push(popped[i])
  }
  let result_values : Array[ValueId] = []
  for ty in results {
    result_values.push(self.fresh(ty))
  }
  // 呼び出し側の配列と IR 内の配列を共有しない（op はイミュータブルに扱う）。
  let param_types : Array[SType] = []
  for ty in params {
    param_types.push(ty)
  }
  let result_types : Array[SType] = []
  for ty in results {
    result_types.push(ty)
  }
  self.push_op(
    pos,
    CallIndirect(
      table_idx, type_idx, sig_id, param_types, result_types, index, args, result_values,
    ),
  )
  for out in result_values {
    self.stack.push(out)
  }
}

///|
/// 領域出口の結果値をスタック上から取り、残余は捨てる（Wasm の分岐規則どおり）。
fn Builder::pop_results(self : Builder) -> Array[ValueId] raise BuildError {
  let n = self.results.length()
  if self.stack.length() < n {
    raise build_err(
      ReturnArity,
      "operand stack underflow: expected \{n} result value(s), found \{self.stack.length()}",
    )
  }
  let popped : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let expected = self.results[n - 1 - i]
    popped.push(self.pop_typed(expected))
  }
  let args : Array[ValueId] = Array(capacity=n)
  for i = n - 1; i >= 0; i = i - 1 {
    args.push(popped[i])
  }
  args
}

///|
/// return: 結果値をスタック上から取り、残余は捨てる（Wasm の分岐規則どおり）。
/// スタックが結果数に満たない場合は E_SSA_BUILD_RET_ARITY。
pub fn Builder::return_(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Return(self.pop_results()))
}

///|
/// 関数本体の fallthrough（Wasm `end`）。通常出口は `Terminator::Yield`
/// （design §4.1/§7.4）。スタック不足・型不一致は return_ と同じ規則。
pub fn Builder::fallthrough(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Yield(self.pop_results()))
}

///|
pub fn Builder::unreachable_(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Unreachable)
}

///|
pub fn Builder::is_terminated(self : Builder) -> Bool {
  self.term is Some(_) || self.rest_unreachable
}

///|
/// `mutable_locals` の昇順・一意・範囲を検査する（Verifier と同じ規則の前倒し）。
fn Builder::check_mutable_locals(self : Builder) -> Unit raise BuildError {
  let num_locals = self.params.length() + self.locals.length()
  let mut prev = -1
  for idx in self.mutable_locals {
    if idx <= prev {
      raise build_err(
        BadLocal,
        "mutable_locals must be strictly increasing and unique (index \{idx})",
      )
    }
    prev = idx
    if idx < 0 || idx >= num_locals {
      raise build_err(
        BadLocal,
        "mutable local index \{idx} out of range (locals = \{num_locals})",
      )
    }
  }
}

///|
/// 単一領域（関数本体）の Func を確定する。
/// 本体領域は params=[] / results=Func.results（状態を含めない。design 改訂 P1-03）。
/// 可変 local の合成ゼロ初期化 `Const` は pos=-1,-2,… で body の ops 先頭に入る。
/// 平坦関数（可変 local も宣言ローカルも無い）の IR は Phase 1 と同一になる。
pub fn Builder::finish(self : Builder) -> Func raise BuildError {
  if self.frames.length() > 0 {
    raise build_err(
      BadRegion,
      "finish: \{self.frames.length()} region(s) are still open",
    )
  }
  self.check_mutable_locals()
  // 可変な非パラメータ local は必ずゼロ初期化を持つ。
  for idx in self.mutable_locals {
    if idx >= self.params.length() && self.init_value_for(idx) is None {
      raise build_err(
        BadLocal,
        "mutable local \{idx} cannot be zero-initialized in phase 2a",
      )
    }
  }
  // 関数本体の終端: 構築中に到達不能が確定した場合は Unreachable を合成する
  // （design §5.5。Root は is_terminated() で残り命令を捨てる）。
  let term = match self.term {
    Some(term) => term
    None =>
      if self.rest_unreachable {
        Unreachable
      } else {
        raise build_err(MissingTerminator, "missing terminator")
      }
  }
  let inits = self.init_values.copy()
  inits.sort_by(fn(a, b) { a.0.compare(b.0) })
  let ops : Array[Op] = []
  let mut k : Int32 = 0
  for pair in inits {
    let idx = pair.0
    let out = pair.1
    let ty = self.values[out.index]
    match zero_lit(ty) {
      Some(lit) => ops.push({ pos: -1 - k, kind: Const(lit, out), })
      None =>
        raise build_err(
          BadLocal,
          "local \{idx}: unsupported zero init type \{type_name(ty)}",
        )
    }
    k = k + 1
  }
  for op in self.ops {
    ops.push(op)
  }
  {
    params: self.params,
    results: self.results,
    locals: self.locals,
    mutable_locals: self.mutable_locals,
    local_inits: inits,
    values: self.values,
    body: {
      label: None,
      params: [],
      param_values: [],
      results: self.results,
      value_param_count: 0,
      value_result_count: self.results.length(),
      ops,
      term,
    },
  }
}

///|
pub impl Show for BuildError with fn output(self, logger) {
  match self {
    BuildError(_, msg) => logger.write_string(msg)
  }
}
