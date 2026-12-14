///|
/// Structured SSA IR（SSI）の型。契約: docs/ssa/design.md §4。
///
/// Phase 1 は平坦な関数（Const/Bin/Return/Unreachable）を構築するが、
/// 構造（Block/Loop/If/BrIf）と分岐ターゲットの型は Verifier の構造検査と
/// 手組み IR の負例のために Phase 1 から定義する（design §12, §15-1）。
#derive(Eq, Debug)
pub(all) enum SType {
  I32
  I64
  F32
  F64
  V128
  FuncRef
  ExternRef
}

///|
/// 関数内で一意な値 ID。定義元は「関数引数・領域引数・演算結果」のいずれか 1 つ。
#derive(Eq, Debug)
pub(all) struct ValueId {
  index : Int32
}

///|
/// 関数内で一意な領域ラベル ID（design §4）。
#derive(Eq, Debug)
pub(all) struct LabelId {
  index : Int32
}

///|
/// 浮動小数点定数をビットで保持する（design §4.3, §5.8）。
#derive(Eq, Debug)
pub(all) enum ConstLit {
  I32(Int32)
  I64(Int64)
  F32Bits(Int32)
  F64Bits(Int64)
  // SIMD v128 定数（S1）。リトルエンディアン 2 ワードでビット保持する:
  // 第 1 引数 = 先頭 8 バイト、第 2 引数 = 後半 8 バイト。
  V128(Int64, Int64)
}

///|
/// 二項演算（Phase 4: i32/i64 の全二項命令）。オペランドと結果は同じ幅
/// （i32 系は i32、i64 系は i64）で、結果は常に 1 値。
///
/// Phase 1 の `I32Add`/`I32Mul`、Phase 2a の除算を後方互換に含み、
/// Phase 4 で減算・剰余・論理・シフト・回転を追加する。
/// `div_s/div_u/rem_s/rem_u` は may_trap（ゼロ除算。`div` は `MIN / -1` でも
/// trap し、`rem` は `MIN % -1` が 0 で trap しない。§4.3/§4.5）。
#derive(Eq, Debug)
pub(all) enum BinOp {
  // i32（15）
  I32Add
  I32Sub
  I32Mul
  I32DivS
  I32DivU
  I32RemS
  I32RemU
  I32And
  I32Or
  I32Xor
  I32Shl
  I32ShrS
  I32ShrU
  I32Rotl
  I32Rotr
  // i64（15）
  I64Add
  I64Sub
  I64Mul
  I64DivS
  I64DivU
  I64RemS
  I64RemU
  I64And
  I64Or
  I64Xor
  I64Shl
  I64ShrS
  I64ShrU
  I64Rotl
  I64Rotr
  // SIMD（S1）: v128, v128 -> v128。
  V128Xor
}

///|
/// 二項演算が trap し得るか（design §4.5）。ゼロ除算を起こし得る
/// div/rem の 8 種のみ true。`rem_s` の `MIN % -1` は 0 を返し trap しないが、
/// 除数が 0 の場合は trap するため may_trap とする。
pub fn BinOp::may_trap(self : BinOp) -> Bool {
  match self {
    I32DivS
    | I32DivU
    | I32RemS
    | I32RemU
    | I64DivS
    | I64DivU
    | I64RemS
    | I64RemU => true
    I32Add
    | I32Sub
    | I32Mul
    | I32And
    | I32Or
    | I32Xor
    | I32Shl
    | I32ShrS
    | I32ShrU
    | I32Rotl
    | I32Rotr => false
    I64Add
    | I64Sub
    | I64Mul
    | I64And
    | I64Or
    | I64Xor
    | I64Shl
    | I64ShrS
    | I64ShrU
    | I64Rotl
    | I64Rotr => false
    // SIMD（S1）: 純粋（trap なし）。
    V128Xor => false
  }
}

///|
/// SIMD lane 命令の lane 種別（S1 は i32x4.extract_lane のみ）。
#derive(Eq, Debug)
pub(all) enum V128LaneKind {
  I32x4
}

///|
/// 単項演算（Phase 4: 計数・eqz・幅変換・符号拡張）。型遷移は §4.3 の `Un`。
///
/// 基本は同幅（`I32*: i32 -> i32`, `I64*: i64 -> i64`）。例外は
/// `I64Eqz: i64 -> i32`、`I32WrapI64: i64 -> i32`、`I64ExtendI32S/U: i32 -> i64`。
/// 幅は variant 名の接頭辞で表す（オペランド型から推論しない）。
#derive(Eq, Debug)
pub(all) enum UnOp {
  // i32
  I32Clz
  I32Ctz
  I32Popcnt
  I32Eqz
  // i64
  I64Clz
  I64Ctz
  I64Popcnt
  I64Eqz
  // 幅変換
  I32WrapI64
  // 符号拡張（i32 内 / i64 内）
  I32Extend8S
  I32Extend16S
  I64Extend8S
  I64Extend16S
  I64Extend32S
  // 符号・ゼロ拡張（i32 -> i64）
  I64ExtendI32S
  I64ExtendI32U
}

///|
/// 比較演算（Phase 4: i32/i64 の整数比較）。オペランドは同じ幅で、
/// 結果は常に I32（0/1）。幅は variant 名の接頭辞で表す（§4.3 の `Cmp`）。
#derive(Eq, Debug)
pub(all) enum CmpOp {
  // i32
  I32Eq
  I32Ne
  I32LtS
  I32LtU
  I32GtS
  I32GtU
  I32LeS
  I32LeU
  I32GeS
  I32GeU
  // i64
  I64Eq
  I64Ne
  I64LtS
  I64LtU
  I64GtS
  I64GtU
  I64LeS
  I64LeU
  I64GeS
  I64GeU
}

///|
/// 分岐ターゲット（design §4.2 改訂）。
/// `Label(l)` は領域ラベル、`Function` は関数ラベル（条件付き return）を表す。
/// 無条件の関数出口は `Terminator::Return` を使う。
#derive(Eq, Debug)
pub(all) enum BranchTarget {
  Label(LabelId)
  Function
}

///|
/// 演算。`pos` は構築元（Wasm 命令列）の通し位置で、深さ優先の構築順に
/// 狭義単調増加する。最適化パスは再採番してはならない（design §6.2）。
pub(all) struct Op {
  pos : Int32
  kind : OpKind
}

///|
/// 演算種別。Phase 1 で構築するのは `Const`/`Bin` のみ。
/// Phase 2a で `LocalGet`/`LocalSet`/`LocalTee`/`Select` を加算する
/// （状態写像は §4.4。`Drop` は Phase 1 から型のみ先行定義していた）。
/// 構造 variant は Verifier 検査と手組み IR 用に型のみ先行定義する
/// （Builder の構造構築 API は Phase 2/3。design §15-1）。
pub(all) enum OpKind {
  // Phase 1/2a（Builder が構築する）
  Const(ConstLit, ValueId) // 出力 1
  Bin(BinOp, ValueId, ValueId, ValueId) // lhs, rhs -> 出力 1
  // Phase 4: 単項・比較（Un は入力 1 / 出力 1、Cmp は結果 I32 の 1 値）
  Un(UnOp, ValueId, ValueId) // in -> 出力 1
  Cmp(CmpOp, ValueId, ValueId, ValueId) // lhs, rhs -> 出力 1（i32 0/1）
  LocalGet(Int32, ValueId) // local_idx, 現在の状態値の別名（新規 ValueId ではない）
  LocalSet(Int32, ValueId) // local_idx, value -> 出力なし（状態更新）
  LocalTee(Int32, ValueId, ValueId) // local_idx, value -> 出力 1
  Select(ValueId, ValueId, ValueId, ValueId) // cond, a, b -> 出力 1（両辺は評価済み）
  Drop(ValueId) // 効果は消さない（Phase 2a で Builder が発行）
  // SIMD（S1）: kind, lane, 入力 -> 出力 1。
  ExtractLane(V128LaneKind, Int32, ValueId, ValueId)
  // 構造（Phase 1 は型と Verifier 検査のみ）
  Block(Array[ValueId], Region, Array[ValueId]) // 入口引数, 領域, 出力
  Loop(Array[ValueId], Region, Array[ValueId])
  If(ValueId, Array[ValueId], Region, Region, Array[ValueId]) // cond, 入口引数, then, else, 出力
  BrIf(ValueId, BranchTarget, Array[ValueId]) // 非分岐時は継続。引数型は Br と同じ
}

///|
/// 領域終端。領域は必ず 1 つの終端で終わる（design §4.2）。
/// `Return` は任意の領域で許される（ネスト return、design 改訂 P1-02）。
pub(all) enum Terminator {
  Yield(Array[ValueId]) // 通常出口。型 = Region.results
  Br(LabelId, Array[ValueId]) // Loop なら params / Block・If なら results
  BrTable(ValueId, Array[BranchTarget], Array[ValueId]) // index 値、飛び先（先頭が default）
  Return(Array[ValueId]) // 型 = Func.results
  Unreachable
}

///|
/// 構造化制御の単位（design §4.1）。
///
/// - `params` = Wasm ブロック引数 ++ 状態引数、`param_values` はそれに対応する
///   領域入口で定義される新しい値（関数本体は空）。
/// - `results` = Wasm ブロック結果 ++ 状態結果。
/// - `value_param_count` / `value_result_count` は Wasm 部分の個数。
/// - 関数本体領域の `params` は空、`results` は `Func.results` と一致する。
pub(all) struct Region {
  label : LabelId?
  params : Array[SType]
  param_values : Array[ValueId]
  results : Array[SType]
  value_param_count : Int32
  value_result_count : Int32
  ops : Array[Op]
  term : Terminator
}

///|
/// 関数単位の SSI（design §4）。
pub(all) struct Func {
  params : Array[SType]
  results : Array[SType]
  locals : Array[SType] // パラメータ以外の宣言ローカル（型のみ）
  mutable_locals : Array[Int32] // 書き込みのある local 添字（昇順・一意）
  // 非パラメータ local の合成ゼロ初期化値（昇順・一意）。
  // 対象 = 全 mutable 非パラメータ local（必須）+ アクセスされた不変非パラメータ local。
  // 各値は `body.ops` 先頭の pos<0 の合成 `Const` が定義する（dump では `init` 行）。
  local_inits : Array[(Int32, ValueId)]
  values : Array[SType] // ValueId.index -> 型
  body : Region
}

///|
/// 関数内の local 個数（パラメータ + 宣言ローカル）。
pub fn Func::local_count(self : Func) -> Int32 {
  self.params.length() + self.locals.length()
}

///|
/// local 添字 → 型。パラメータを先、宣言ローカルを後に並べた Wasm の local 添字空間。
/// 範囲外は None。
pub fn Func::local_type(self : Func, idx : Int32) -> SType? {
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
/// 書き込みのある local（`mutable_locals`）か。
pub fn Func::is_mutable_local(self : Func, idx : Int32) -> Bool {
  for i in self.mutable_locals {
    if i == idx {
      return true
    }
  }
  false
}

///|
/// 演算のエフェクト分類（design §4.5）。未知の効果は保守的に true とする。
/// Phase 1 では Verifier の効果順序検査だけが参照する。
pub(all) struct Effect {
  may_trap : Bool
  reads_memory : Bool
  writes_memory : Bool
  // local 状態の更新（Phase 2a）。値の観測可能性はないが、状態写像の
  // データフローを壊さないため元命令順に固定する（design §4.5/§6.2 追記）。
  writes_local : Bool
  reads_global : Bool
  writes_global : Bool
  reads_table : Bool
  writes_table : Bool
  calls : Bool
  host_reentry : Bool
  sync : Bool
  control : Bool
  nan : Bool
}

///|
/// エフェクト順序の固定対象か（design §6.2 改訂）。
/// may_trap / local・メモリ・グローバル・テーブル書き込み（読み書き）/
/// 呼び出し / ホスト再入 / 同期 / 制御 のいずれかを持つ演算は
/// 元命令順の単一順序に固定する。
fn Effect::orders_ops(self : Effect) -> Bool {
  self.may_trap ||
  self.reads_memory ||
  self.writes_memory ||
  self.writes_local ||
  self.reads_global ||
  self.writes_global ||
  self.reads_table ||
  self.writes_table ||
  self.calls ||
  self.host_reentry ||
  self.sync ||
  self.control
}

///|
/// 演算のエフェクト分類（design §4.5）。
/// Phase 2a の Select/Drop/LocalGet は移動可能（純粋）、除算は may_trap、
/// LocalSet/LocalTee は状態更新として順序固定対象（writes_local）。
fn op_effect(kind : OpKind) -> Effect {
  let pure = {
    may_trap: false,
    reads_memory: false,
    writes_memory: false,
    writes_local: false,
    reads_global: false,
    writes_global: false,
    reads_table: false,
    writes_table: false,
    calls: false,
    host_reentry: false,
    sync: false,
    control: false,
    nan: false,
  }
  match kind {
    Const(_, _)
    | Select(_, _, _, _)
    | Drop(_)
    | LocalGet(_, _)
    | Un(_, _, _)
    | Cmp(_, _, _, _)
    | ExtractLane(_, _, _, _) => pure
    // Phase 4: ゼロ除算を起こし得る div/rem のみ may_trap（§4.5）。
    Bin(op, _, _, _) =>
      if op.may_trap() {
        { ..pure, may_trap: true, }
      } else {
        pure
      }
    // 状態更新は元命令順に固定する（movable ではない）。
    LocalSet(_, _) | LocalTee(_, _, _) => { ..pure, writes_local: true, }
    // 構造化制御は control エフェクトを持つ（design §6.2 改訂）。
    // 構成順の検査なので、内部領域の演算はこの演算の後（DFS）に続く。
    Block(_, _, _) | Loop(_, _, _) | If(_, _, _, _, _) | BrIf(_, _, _) =>
      { ..pure, control: true, }
  }
}

///|
/// その演算が効果順序の検査対象か。
fn op_orders_ops(kind : OpKind) -> Bool {
  op_effect(kind).orders_ops()
}
