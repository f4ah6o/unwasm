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
}

///|
#derive(Eq, Debug)
pub(all) enum BinOp {
  I32Add
  I32Mul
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
/// 構造 variant は Verifier 検査と手組み IR 用に型のみ先行定義する
/// （Builder の構造構築 API は Phase 2/3。design §15-1）。
pub(all) enum OpKind {
  // Phase 1（Builder が構築する）
  Const(ConstLit, ValueId) // 出力 1
  Bin(BinOp, ValueId, ValueId, ValueId) // lhs, rhs -> 出力 1
  // 構造（Phase 1 は型と Verifier 検査のみ）
  Drop(ValueId) // 効果は消さない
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
  values : Array[SType] // ValueId.index -> 型
  body : Region
}

///|
/// 演算のエフェクト分類（design §4.5）。未知の効果は保守的に true とする。
/// Phase 1 では Verifier の効果順序検査だけが参照する。
pub(all) struct Effect {
  may_trap : Bool
  reads_memory : Bool
  writes_memory : Bool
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
/// may_trap / メモリ・グローバル・テーブル読み書き / 呼び出し / ホスト再入 /
/// 同期 / 制御 のいずれかを持つ演算は元命令順の単一順序に固定する。
fn Effect::orders_ops(self : Effect) -> Bool {
  self.may_trap ||
  self.reads_memory ||
  self.writes_memory ||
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
/// 演算のエフェクト分類（design §4.5）。Phase 1 の演算はすべて純粋・非 trap。
fn op_effect(kind : OpKind) -> Effect {
  let pure = {
    may_trap: false,
    reads_memory: false,
    writes_memory: false,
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
    Const(_, _) | Bin(_, _, _, _) | Drop(_) => pure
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
