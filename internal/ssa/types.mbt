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
/// global として扱える値型か（Phase 7-global: i32/i64/f32/f64/v128 のみ。
/// 参照型 global は対象外）。Builder と Verifier が共有する。
fn is_global_type(ty : SType) -> Bool {
  match ty {
    I32 | I64 | F32 | F64 | V128 | FuncRef | ExternRef => true
  }
}

///|
/// call / call_indirect の引数・結果として扱える値型か（Phase 7-call /
/// Phase 7-indirect: i32/i64/f32/f64/v128 のみ。参照型の直接呼び出しと参照型
/// シグネチャは対象外）。Builder と Verifier が共有する。
fn is_call_type(ty : SType) -> Bool {
  match ty {
    I32 | I64 | F32 | F64 | V128 | FuncRef | ExternRef => true
  }
}

///|
/// 参照型（funcref / externref）か（Phase 7-ref/table）。
pub fn is_ref_type(ty : SType) -> Bool {
  match ty {
    FuncRef | ExternRef => true
    _ => false
  }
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
  // Phase 7-ref: 参照型の null 値（Runtime では -1 sentinel）。型を保持して
  // FuncRef / ExternRef の別を Const 単体で検証できるようにする。
  NullRef(SType)
}

///|
/// メモリ即値（Phase 7-memory-1。memory 0 固定。multi-memory/memory64 は対象外）。
/// 型は `internal/ssa` が持ち、Root が `ast.MemArg` から変換する
/// （`docs/ssa/memory-effects.md` §1）。
///
/// - `align` は wasm テキストの log2 指数（decode の生値）。非アトミックな
///   load/store では実行時に検査しない（decode/Verifier の妥当性検査のみ）。
/// - `offset` は **u32 のビットを Int32 で保持**する（decode の `read_u32` の
///   ビットそのまま。0xFFFFFFFF は -1）。実効アドレスは Legacy と同じく
///   u32+u32 を u64 で計算する（`@rt.mem_addr`）。
#derive(Eq, Debug)
pub(all) struct MemArg {
  align : Int32
  offset : Int32
}

///|
/// 基本 load の種別（Phase 7-memory-1 の 14 命令 + SIMD S3a の `v128.load` +
/// SIMD S3b の 12 命令。
/// design §4.3）。
/// 幅・符号・結果型は variant 名で表し、`width`/`result_type` が唯一の情報源。
#derive(Eq, Debug)
pub(all) enum LoadKind {
  I32Load
  I64Load
  F32Load
  F64Load
  I32Load8S
  I32Load8U
  I32Load16S
  I32Load16U
  I64Load8S
  I64Load8U
  I64Load16S
  I64Load16U
  I64Load32S
  I64Load32U
  // SIMD S3a: 16B load。結果は V128。
  V128Load
  // SIMD S3b: widen load 6（すべて 8B 読み）、splat load 4（1/2/4/8B）、
  // zero load 2（4/8B）。結果はすべて V128（幅はアクセス幅）。
  V128Load8x8S
  V128Load8x8U
  V128Load16x4S
  V128Load16x4U
  V128Load32x2S
  V128Load32x2U
  V128Load8Splat
  V128Load16Splat
  V128Load32Splat
  V128Load64Splat
  V128Load32Zero
  V128Load64Zero
}

///|
/// アクセス幅（バイト数）。境界検査・lower の checked wrapper 選択・
/// memarg の妥当性検査に使う。
pub fn LoadKind::width(self : LoadKind) -> Int32 {
  match self {
    I32Load => 4
    I64Load => 8
    F32Load => 4
    F64Load => 8
    I32Load8S | I32Load8U => 1
    I32Load16S | I32Load16U => 2
    I64Load8S | I64Load8U => 1
    I64Load16S | I64Load16U => 2
    I64Load32S | I64Load32U => 4
    V128Load => 16
    // S3b: widen load 6 種はすべて 8B（16B の v128 へ拡張する）。
    V128Load8x8S
    | V128Load8x8U
    | V128Load16x4S
    | V128Load16x4U
    | V128Load32x2S
    | V128Load32x2U => 8
    // splat load: 1/2/4/8B。
    V128Load8Splat => 1
    V128Load16Splat => 2
    V128Load32Splat => 4
    V128Load64Splat => 8
    // zero load: 4/8B。
    V128Load32Zero => 4
    V128Load64Zero => 8
  }
}

///|
/// load の結果型（Wasm の値型）。i32.load8_s/u 等の sub-width は I32、
/// i64.load8_s/u 等は I64。
pub fn LoadKind::result_type(self : LoadKind) -> SType {
  match self {
    I32Load | I32Load8S | I32Load8U | I32Load16S | I32Load16U => I32
    I64Load
    | I64Load8S
    | I64Load8U
    | I64Load16S
    | I64Load16U
    | I64Load32S
    | I64Load32U => I64
    F32Load => F32
    F64Load => F64
    V128Load => V128
    V128Load8x8S
    | V128Load8x8U
    | V128Load16x4S
    | V128Load16x4U
    | V128Load32x2S
    | V128Load32x2U
    | V128Load8Splat
    | V128Load16Splat
    | V128Load32Splat
    | V128Load64Splat
    | V128Load32Zero
    | V128Load64Zero => V128
  }
}

///|
/// load の wasm mnemonic（dump・統計キー・lower のデバッグ表記）。
pub fn LoadKind::mnemonic(self : LoadKind) -> String {
  match self {
    I32Load => "i32.load"
    I64Load => "i64.load"
    F32Load => "f32.load"
    F64Load => "f64.load"
    I32Load8S => "i32.load8_s"
    I32Load8U => "i32.load8_u"
    I32Load16S => "i32.load16_s"
    I32Load16U => "i32.load16_u"
    I64Load8S => "i64.load8_s"
    I64Load8U => "i64.load8_u"
    I64Load16S => "i64.load16_s"
    I64Load16U => "i64.load16_u"
    I64Load32S => "i64.load32_s"
    I64Load32U => "i64.load32_u"
    V128Load => "v128.load"
    V128Load8x8S => "v128.load8x8_s"
    V128Load8x8U => "v128.load8x8_u"
    V128Load16x4S => "v128.load16x4_s"
    V128Load16x4U => "v128.load16x4_u"
    V128Load32x2S => "v128.load32x2_s"
    V128Load32x2U => "v128.load32x2_u"
    V128Load8Splat => "v128.load8_splat"
    V128Load16Splat => "v128.load16_splat"
    V128Load32Splat => "v128.load32_splat"
    V128Load64Splat => "v128.load64_splat"
    V128Load32Zero => "v128.load32_zero"
    V128Load64Zero => "v128.load64_zero"
  }
}

///|
/// 基本 store の種別（Phase 7-memory-1 の 9 命令 + SIMD S3a の `v128.store`。
/// design §4.3）。
/// sub-width（store8/16/32）は書き込み幅だけを変え、値型は元の i32/i64 のまま。
#derive(Eq, Debug)
pub(all) enum StoreKind {
  I32Store
  I64Store
  F32Store
  F64Store
  I32Store8
  I32Store16
  I64Store8
  I64Store16
  I64Store32
  // SIMD S3a: 16B store。値は V128。
  V128Store
}

///|
/// 書き込み幅（バイト数）。sub-width store は値を truncate して書く
/// （lower は Legacy と同じ checked wrapper を使う）。
pub fn StoreKind::width(self : StoreKind) -> Int32 {
  match self {
    I32Store => 4
    I64Store => 8
    F32Store => 4
    F64Store => 8
    I32Store8 => 1
    I32Store16 => 2
    I64Store8 => 1
    I64Store16 => 2
    I64Store32 => 4
    V128Store => 16
  }
}

///|
/// store がスタックから消費する値の型（Wasm の値型）。sub-width store も
/// 元の幅の型を取る（i32.store8/16 は I32、i64.store8/16/32 は I64）。
pub fn StoreKind::value_type(self : StoreKind) -> SType {
  match self {
    I32Store | I32Store8 | I32Store16 => I32
    I64Store | I64Store8 | I64Store16 | I64Store32 => I64
    F32Store => F32
    F64Store => F64
    V128Store => V128
  }
}

///|
/// store の wasm mnemonic（dump・統計キー・lower のデバッグ表記）。
pub fn StoreKind::mnemonic(self : StoreKind) -> String {
  match self {
    I32Store => "i32.store"
    I64Store => "i64.store"
    F32Store => "f32.store"
    F64Store => "f64.store"
    I32Store8 => "i32.store8"
    I32Store16 => "i32.store16"
    I64Store8 => "i64.store8"
    I64Store16 => "i64.store16"
    I64Store32 => "i64.store32"
    V128Store => "v128.store"
  }
}

///|
/// SIMD S3b: lane load の種別（`v128.load8/16/32/64_lane`）。
/// アクセス幅は 1/2/4/8B、置換対象 lane の数は 16/8/4/2。入力は addr と vec、
/// 結果は V128（指定 lane だけを置換し、他 lane は入力 vec を保つ）。
#derive(Eq, Debug)
pub(all) enum LoadLaneKind {
  V128Load8Lane
  V128Load16Lane
  V128Load32Lane
  V128Load64Lane
}

///|
/// lane load のアクセス幅（1/2/4/8 バイト）。
pub fn LoadLaneKind::width(self : LoadLaneKind) -> Int32 {
  match self {
    V128Load8Lane => 1
    V128Load16Lane => 2
    V128Load32Lane => 4
    V128Load64Lane => 8
  }
}

///|
/// lane load が合法な lane 添字の個数（8bit=16 / 16bit=8 / 32bit=4 / 64bit=2）。
pub fn LoadLaneKind::lane_count(self : LoadLaneKind) -> Int32 {
  match self {
    V128Load8Lane => 16
    V128Load16Lane => 8
    V128Load32Lane => 4
    V128Load64Lane => 2
  }
}

///|
/// lane load の結果型（常に V128）。
pub fn LoadLaneKind::result_type(self : LoadLaneKind) -> SType {
  ignore(self)
  V128
}

///|
/// lane load の wasm mnemonic。
pub fn LoadLaneKind::mnemonic(self : LoadLaneKind) -> String {
  match self {
    V128Load8Lane => "v128.load8_lane"
    V128Load16Lane => "v128.load16_lane"
    V128Load32Lane => "v128.load32_lane"
    V128Load64Lane => "v128.load64_lane"
  }
}

///|
/// SIMD S3b: lane store の種別（`v128.store8/16/32/64_lane`）。
/// アクセス幅は 1/2/4/8B、対象 lane の数は 16/8/4/2。入力は addr と vec、
/// 出力なし。
#derive(Eq, Debug)
pub(all) enum StoreLaneKind {
  V128Store8Lane
  V128Store16Lane
  V128Store32Lane
  V128Store64Lane
}

///|
/// lane store の書き込み幅（1/2/4/8 バイト）。
pub fn StoreLaneKind::width(self : StoreLaneKind) -> Int32 {
  match self {
    V128Store8Lane => 1
    V128Store16Lane => 2
    V128Store32Lane => 4
    V128Store64Lane => 8
  }
}

///|
/// lane store が合法な lane 添字の個数（8bit=16 / 16bit=8 / 32bit=4 / 64bit=2）。
pub fn StoreLaneKind::lane_count(self : StoreLaneKind) -> Int32 {
  match self {
    V128Store8Lane => 16
    V128Store16Lane => 8
    V128Store32Lane => 4
    V128Store64Lane => 2
  }
}

///|
/// lane store が消費する値の型（常に V128）。
pub fn StoreLaneKind::value_type(self : StoreLaneKind) -> SType {
  ignore(self)
  V128
}

///|
/// lane store の wasm mnemonic。
pub fn StoreLaneKind::mnemonic(self : StoreLaneKind) -> String {
  match self {
    V128Store8Lane => "v128.store8_lane"
    V128Store16Lane => "v128.store16_lane"
    V128Store32Lane => "v128.store32_lane"
    V128Store64Lane => "v128.store64_lane"
  }
}

///|
/// Phase 8: atomic 命令のアクセス形状（幅・値型・自然アラインメント）。
///
/// 7 種の形状が load/store/RMW/cmpxchg の 63 命令を覆う（wait32/wait64、
/// notify、fence の 4 命令は別種別）:
/// - `AtomicI32` / `AtomicI64`: フルワード（4B / 8B）。
/// - `AtomicI32_8U` / `AtomicI32_16U`: i32 結果の sub-width（1B / 2B）。
/// - `AtomicI64_8U` / `AtomicI64_16U` / `AtomicI64_32U`: i64 結果の
///   sub-width（1B / 2B / 4B。ゼロ拡張）。
///
/// `width` はアクセス幅（1/2/4/8）、`result_type` は式の値型（i32 または
/// i64）、`align_exp` は wasm の memarg align に要求される自然アラインメント
/// の指数（log2 width）。threads 仕様は atomic 命令の memarg align が自然
/// アラインメントに **一致** することを要求する（`<=` ではない）。
#derive(Eq, Debug)
pub(all) enum AtomicShape {
  AtomicI32
  AtomicI64
  AtomicI32_8U
  AtomicI32_16U
  AtomicI64_8U
  AtomicI64_16U
  AtomicI64_32U
}

///|
/// atomic アクセスのアクセス幅（バイト数: 1/2/4/8）。
pub fn AtomicShape::width(self : AtomicShape) -> Int32 {
  match self {
    AtomicI32 | AtomicI64_32U => 4
    AtomicI64 => 8
    AtomicI32_8U | AtomicI64_8U => 1
    AtomicI32_16U | AtomicI64_16U => 2
  }
}

///|
/// atomic 命令の結果型（および値型）。sub-width でも元の i32/i64 を返す。
pub fn AtomicShape::result_type(self : AtomicShape) -> SType {
  match self {
    AtomicI32 | AtomicI32_8U | AtomicI32_16U => I32
    AtomicI64 | AtomicI64_8U | AtomicI64_16U | AtomicI64_32U => I64
  }
}

///|
/// memarg align に要求する自然アラインメントの指数（log2 width）。
pub fn AtomicShape::align_exp(self : AtomicShape) -> Int32 {
  match self.width() {
    1 => 0
    2 => 1
    4 => 2
    _ => 3
  }
}

///|
/// atomic 命令の型接頭辞（`i32` / `i64`）。
fn AtomicShape::type_prefix(self : AtomicShape) -> String {
  match self {
    AtomicI32 | AtomicI32_8U | AtomicI32_16U => "i32"
    AtomicI64 | AtomicI64_8U | AtomicI64_16U | AtomicI64_32U => "i64"
  }
}

///|
/// atomic load の mnemonic 接尾辞。
fn AtomicShape::load_suffix(self : AtomicShape) -> String {
  match self {
    AtomicI32 | AtomicI64 => "load"
    AtomicI32_8U | AtomicI64_8U => "load8_u"
    AtomicI32_16U | AtomicI64_16U => "load16_u"
    AtomicI64_32U => "load32_u"
  }
}

///|
/// atomic store の mnemonic 接尾辞。
fn AtomicShape::store_suffix(self : AtomicShape) -> String {
  match self {
    AtomicI32 | AtomicI64 => "store"
    AtomicI32_8U | AtomicI64_8U => "store8"
    AtomicI32_16U | AtomicI64_16U => "store16"
    AtomicI64_32U => "store32"
  }
}

///|
/// atomic RMW / cmpxchg の mnemonic 中間部（`rmw` / `rmw8` / ...）。
fn AtomicShape::rmw_mid(self : AtomicShape) -> String {
  match self {
    AtomicI32 | AtomicI64 => "rmw"
    AtomicI32_8U | AtomicI64_8U => "rmw8"
    AtomicI32_16U | AtomicI64_16U => "rmw16"
    AtomicI64_32U => "rmw32"
  }
}

///|
/// atomic RMW / cmpxchg の sub-width `_u` 接尾辞を持つか。
fn AtomicShape::rmw_unsigned(self : AtomicShape) -> Bool {
  match self {
    AtomicI32 | AtomicI64 => false
    _ => true
  }
}

///|
/// atomic load の wasm mnemonic（例 `i32.atomic.load`, `i64.atomic.load32_u`）。
pub fn AtomicShape::load_mnemonic(self : AtomicShape) -> String {
  self.type_prefix() + ".atomic." + self.load_suffix()
}

///|
/// atomic store の wasm mnemonic（例 `i32.atomic.store`, `i64.atomic.store32`）。
pub fn AtomicShape::store_mnemonic(self : AtomicShape) -> String {
  self.type_prefix() + ".atomic." + self.store_suffix()
}

///|
/// atomic RMW の wasm mnemonic（例 `i32.atomic.rmw.add`,
/// `i64.atomic.rmw32.xchg_u`）。
pub fn AtomicShape::rmw_mnemonic(
  self : AtomicShape,
  op : AtomicRmwOp,
) -> String {
  let base = self.type_prefix() + ".atomic." + self.rmw_mid() + "." + op.name()
  if self.rmw_unsigned() {
    base + "_u"
  } else {
    base
  }
}

///|
/// atomic cmpxchg の wasm mnemonic（例 `i64.atomic.rmw32.cmpxchg_u`）。
pub fn AtomicShape::cmpxchg_mnemonic(self : AtomicShape) -> String {
  let base = self.type_prefix() + ".atomic." + self.rmw_mid() + ".cmpxchg"
  if self.rmw_unsigned() {
    base + "_u"
  } else {
    base
  }
}

///|
/// atomic load が呼ぶ Runtime メソッド名（Legacy `emitter_func.mbt` の
/// `emit_atomic_load_opt` と 1:1。`rt.mem.<method>(addr)`）。
pub fn AtomicShape::load_method(self : AtomicShape) -> String {
  match self {
    AtomicI32 => "atomic_load_i32"
    AtomicI64 => "atomic_load_i64"
    AtomicI32_8U => "atomic_load_i8_u"
    AtomicI32_16U => "atomic_load_i16_u"
    AtomicI64_8U => "atomic_load_i64_8_u"
    AtomicI64_16U => "atomic_load_i64_16_u"
    AtomicI64_32U => "atomic_load_i64_32_u"
  }
}

///|
/// atomic store が呼ぶ Runtime メソッド名。i64 の sub-width store は
/// Legacy と同じく `atomic_store_8` / `atomic_store_16` / `atomic_store_i32`
/// を使い、値を `.to_int()` で切り詰める。
pub fn AtomicShape::store_method(self : AtomicShape) -> String {
  match self {
    AtomicI32 => "atomic_store_i32"
    AtomicI64 => "atomic_store_i64"
    AtomicI32_8U | AtomicI64_8U => "atomic_store_8"
    AtomicI32_16U | AtomicI64_16U => "atomic_store_16"
    AtomicI64_32U => "atomic_store_i32"
  }
}

///|
/// atomic RMW（add/sub/and/or/xor/xchg）が呼ぶ Runtime メソッド名。
pub fn AtomicShape::rmw_method(self : AtomicShape, op : AtomicRmwOp) -> String {
  let name = op.name()
  match self {
    AtomicI32 => "atomic_rmw_" + name + "_i32"
    AtomicI64 => "atomic_rmw_" + name + "_i64"
    AtomicI32_8U | AtomicI64_8U => "atomic_rmw8_" + name + "_u"
    AtomicI32_16U | AtomicI64_16U => "atomic_rmw16_" + name + "_u"
    AtomicI64_32U => "atomic_rmw32_" + name + "_u"
  }
}

///|
/// atomic cmpxchg が呼ぶ Runtime メソッド名。
pub fn AtomicShape::cmpxchg_method(self : AtomicShape) -> String {
  match self {
    AtomicI32 => "atomic_rmw_cmpxchg_i32"
    AtomicI64 => "atomic_rmw_cmpxchg_i64"
    AtomicI32_8U | AtomicI64_8U => "atomic_rmw8_cmpxchg_u"
    AtomicI32_16U | AtomicI64_16U => "atomic_rmw16_cmpxchg_u"
    AtomicI64_32U => "atomic_rmw32_cmpxchg_u"
  }
}

///|
/// i64 の sub-width（8/16 ビット）atomic RMW/cmpxchg は、Runtime メソッドが
/// `Int` 入出力のため値に `.to_int()`、結果に `.to_int64()` を適用する
/// （Legacy `emit_atomic_rmw` / `emit_atomic_cmpxchg` の `i64_subword`）。
/// i64.atomic.rmw32.* は Runtime メソッド自体が Int64 入出力なので対象外。
pub fn AtomicShape::is_i64_subword(self : AtomicShape) -> Bool {
  match self {
    AtomicI64_8U | AtomicI64_16U => true
    _ => false
  }
}

///|
/// i64 の sub-width store（8/16/32 ビット）は Runtime が `Int` 値を受けるため
/// 値を `.to_int()` で切り詰める（Legacy `emit_atomic_store_opt` の `to_int`）。
pub fn AtomicShape::store_needs_to_int(self : AtomicShape) -> Bool {
  match self {
    AtomicI64_8U | AtomicI64_16U | AtomicI64_32U => true
    _ => false
  }
}

///|
/// Phase 8: atomic RMW の演算種別（xchg を含む 6 種）。cmpxchg は
/// 2 入力（expected, replacement）のため `AtomicCmpxchg` として別に扱う。
#derive(Eq, Debug)
pub(all) enum AtomicRmwOp {
  RmwAdd
  RmwSub
  RmwAnd
  RmwOr
  RmwXor
  RmwXchg
}

///|
/// atomic RMW 演算の wasm mnemonic 断片（`add` / `sub` / ... / `xchg`）。
pub fn AtomicRmwOp::name(self : AtomicRmwOp) -> String {
  match self {
    RmwAdd => "add"
    RmwSub => "sub"
    RmwAnd => "and"
    RmwOr => "or"
    RmwXor => "xor"
    RmwXchg => "xchg"
  }
}

///|
/// Phase 8: `memory.atomic.wait32` / `wait64` の種別。
#derive(Eq, Debug)
pub(all) enum AtomicWaitKind {
  Wait32
  Wait64
}

///|
pub fn AtomicWaitKind::mnemonic(self : AtomicWaitKind) -> String {
  match self {
    Wait32 => "memory.atomic.wait32"
    Wait64 => "memory.atomic.wait64"
  }
}

///|
/// wait の expected 引数型（wait32 は i32、wait64 は i64）。
pub fn AtomicWaitKind::expected_type(self : AtomicWaitKind) -> SType {
  match self {
    Wait32 => I32
    Wait64 => I64
  }
}

///|
/// wait のアクセス幅（wait32 は 4B、wait64 は 8B）。
pub fn AtomicWaitKind::width(self : AtomicWaitKind) -> Int32 {
  match self {
    Wait32 => 4
    Wait64 => 8
  }
}

///|
/// wait の自然アラインメント指数（memarg align はこれに一致すること）。
pub fn AtomicWaitKind::align_exp(self : AtomicWaitKind) -> Int32 {
  match self {
    Wait32 => 2
    Wait64 => 3
  }
}

///|
/// wait が呼ぶ Runtime メソッド名（Legacy `emitter_func.mbt` と 1:1）。
pub fn AtomicWaitKind::runtime_method(self : AtomicWaitKind) -> String {
  match self {
    Wait32 => "atomic_wait32"
    Wait64 => "atomic_wait64"
  }
}

///|
/// SIMD S4b: ベクタ shift の種別（`shl` / `shr_s` / `shr_u`）。
/// ShiftKind は lane 幅を持たない（幅は隣の `ShiftShape` が表す）。シフト量は
/// i32 で、Wasm 仕様どおり lane 幅でマスクされる（i8x16 は `count & 7`、
/// i16x8 は `count & 15`、i32x4 は `count & 31`、i64x2 は `count & 63`。
/// lower が呼ぶ core simd library の `i8x16_shl`/`i16x8_shl`/`i32x4_shl`/
/// `i64x2_shl` 等が実装内で行う）。
#derive(Eq, Debug)
pub(all) enum ShiftKind {
  Shl
  ShrS
  ShrU
}

///|
/// shift 種別の mnemonic 接尾辞（shape 名の後に続く "shl"/"shr_s"/"shr_u"）。
pub fn ShiftKind::name(self : ShiftKind) -> String {
  match self {
    Shl => "shl"
    ShrS => "shr_s"
    ShrU => "shr_u"
  }
}

///|
/// SIMD S4d/S4e: ベクタ shift の lane 幅（shape）。
///
/// S4b の `V128Shift` は i8x16 を暗黙に前提していたが、i16x8 の shift は
/// 同じ `ShiftKind` で lane 幅だけが異なる（マスク幅も `& 7` と `& 15` で
/// 違う）ため、IR は shape を明示的に持つ。S4d で i16x8 を加え、S4e で
/// i32x4 / i64x2（マスク幅は `& 31` / `& 63`）を加えた。
#derive(Eq, Debug)
pub(all) enum ShiftShape {
  I8x16
  I16x8
  I32x4
  I64x2
}

///|
/// shift の shape 名（wasm mnemonic の接頭辞 "i8x16"/"i16x8"/"i32x4"/
/// "i64x2"）。
pub fn ShiftShape::name(self : ShiftShape) -> String {
  match self {
    I8x16 => "i8x16"
    I16x8 => "i16x8"
    I32x4 => "i32x4"
    I64x2 => "i64x2"
  }
}

///|
/// shift の wasm mnemonic 全体（`"i8x16.shl"` / `"i16x8.shr_s"` /
/// `"i32x4.shl"` / `"i64x2.shr_u"` 等）。
/// dump・Verifier のエラー文言・lower の診断に使う。
pub fn ShiftShape::mnemonic(self : ShiftShape, kind : ShiftKind) -> String {
  self.name() + "." + kind.name()
}

///|
/// SIMD S4c: 整数比較の種別（i8x16/i16x8/i32x4 の 10 演算ずつ + i64x2 の
/// 符号付き 6 演算 = 36）。入力 2 つは v128、結果は v128 のマスク
/// （lane 幅は shape の幅で、各 lane が真なら全ビット 1、偽なら 0）。
/// i64x2 は unsigned 比較を持たない（`lt_s/gt_s/le_s/ge_s` のみ）。
#derive(Eq, Debug)
pub(all) enum V128CmpKind {
  // i8x16（10）
  I8x16Eq
  I8x16Ne
  I8x16LtS
  I8x16LtU
  I8x16GtS
  I8x16GtU
  I8x16LeS
  I8x16LeU
  I8x16GeS
  I8x16GeU
  // i16x8（10）
  I16x8Eq
  I16x8Ne
  I16x8LtS
  I16x8LtU
  I16x8GtS
  I16x8GtU
  I16x8LeS
  I16x8LeU
  I16x8GeS
  I16x8GeU
  // i32x4（10）
  I32x4Eq
  I32x4Ne
  I32x4LtS
  I32x4LtU
  I32x4GtS
  I32x4GtU
  I32x4LeS
  I32x4LeU
  I32x4GeS
  I32x4GeU
  // i64x2（6、符号付きのみ）
  I64x2Eq
  I64x2Ne
  I64x2LtS
  I64x2GtS
  I64x2LeS
  I64x2GeS
}

///|
/// 整数比較の shape 名（wasm mnemonic の接頭辞: "i8x16"/"i16x8"/"i32x4"/
/// "i64x2"）。
pub fn V128CmpKind::shape_name(self : V128CmpKind) -> String {
  match self {
    I8x16Eq
    | I8x16Ne
    | I8x16LtS
    | I8x16LtU
    | I8x16GtS
    | I8x16GtU
    | I8x16LeS
    | I8x16LeU
    | I8x16GeS
    | I8x16GeU => "i8x16"
    I16x8Eq
    | I16x8Ne
    | I16x8LtS
    | I16x8LtU
    | I16x8GtS
    | I16x8GtU
    | I16x8LeS
    | I16x8LeU
    | I16x8GeS
    | I16x8GeU => "i16x8"
    I32x4Eq
    | I32x4Ne
    | I32x4LtS
    | I32x4LtU
    | I32x4GtS
    | I32x4GtU
    | I32x4LeS
    | I32x4LeU
    | I32x4GeS
    | I32x4GeU => "i32x4"
    I64x2Eq | I64x2Ne | I64x2LtS | I64x2GtS | I64x2LeS | I64x2GeS => "i64x2"
  }
}

///|
/// 整数比較の演算子名（wasm mnemonic の `.` 以降: "eq"/"ne"/"lt_s"/"lt_u"/
/// "gt_s"/"gt_u"/"le_s"/"le_u"/"ge_s"/"ge_u"）。lower の実 API 名
/// `@simd.<shape>_<op>` の組み立てにも使う。
pub fn V128CmpKind::op_name(self : V128CmpKind) -> String {
  match self {
    I8x16Eq | I16x8Eq | I32x4Eq | I64x2Eq => "eq"
    I8x16Ne | I16x8Ne | I32x4Ne | I64x2Ne => "ne"
    I8x16LtS | I16x8LtS | I32x4LtS | I64x2LtS => "lt_s"
    I8x16LtU | I16x8LtU | I32x4LtU => "lt_u"
    I8x16GtS | I16x8GtS | I32x4GtS | I64x2GtS => "gt_s"
    I8x16GtU | I16x8GtU | I32x4GtU => "gt_u"
    I8x16LeS | I16x8LeS | I32x4LeS | I64x2LeS => "le_s"
    I8x16LeU | I16x8LeU | I32x4LeU => "le_u"
    I8x16GeS | I16x8GeS | I32x4GeS | I64x2GeS => "ge_s"
    I8x16GeU | I16x8GeU | I32x4GeU => "ge_u"
  }
}

///|
/// 整数比較の wasm mnemonic 全体（`"i8x16.eq"` 〜 `"i64x2.ge_s"`）。
/// dump・Verifier のエラー文言・Legacy の明示エラーに使う。
pub fn V128CmpKind::name(self : V128CmpKind) -> String {
  self.shape_name() + "." + self.op_name()
}

///|
/// SIMD S4f: narrow（飽和変換）の種別（4 命令）。入力 2 つは v128、結果は
/// v128。`i8x16.narrow_i16x8_s/u` と `i16x8.narrow_i32x4_s/u`。
/// 符号付き（S）は符号付きレンジへ、符号なし（U）は入力を符号付きとして
/// 0..最大値へ飽和する（実装は lower が呼ぶ core simd library が担う）。
#derive(Eq, Debug)
pub(all) enum V128NarrowKind {
  I8x16I16x8S
  I8x16I16x8U
  I16x8I32x4S
  I16x8I32x4U
}

///|
/// narrow の wasm mnemonic 全体（`"i8x16.narrow_i16x8_s"` 等）。
/// dump・Verifier のエラー文言・lower の診断に使う。
pub fn V128NarrowKind::name(self : V128NarrowKind) -> String {
  match self {
    I8x16I16x8S => "i8x16.narrow_i16x8_s"
    I8x16I16x8U => "i8x16.narrow_i16x8_u"
    I16x8I32x4S => "i16x8.narrow_i32x4_s"
    I16x8I32x4U => "i16x8.narrow_i32x4_u"
  }
}

///|
/// SIMD S4f: extend（整数幅拡張）の種別（12 命令）。入力 1 つ・出力 1 つとも
/// v128。入力の下位（Low）または上位（High）半分の lane を符号拡張（S）または
/// ゼロ拡張（U）する。`i16x8.extend_{low,high}_i8x16_{s,u}` /
/// `i32x4.extend_{low,high}_i16x8_{s,u}` /
/// `i64x2.extend_{low,high}_i32x4_{s,u}`。
#derive(Eq, Debug)
pub(all) enum V128ExtendKind {
  I16x8LowI8x16S
  I16x8HighI8x16S
  I16x8LowI8x16U
  I16x8HighI8x16U
  I32x4LowI16x8S
  I32x4HighI16x8S
  I32x4LowI16x8U
  I32x4HighI16x8U
  I64x2LowI32x4S
  I64x2HighI32x4S
  I64x2LowI32x4U
  I64x2HighI32x4U
}

///|
/// extend の wasm mnemonic 全体（`"i16x8.extend_low_i8x16_s"` 等）。
pub fn V128ExtendKind::name(self : V128ExtendKind) -> String {
  match self {
    I16x8LowI8x16S => "i16x8.extend_low_i8x16_s"
    I16x8HighI8x16S => "i16x8.extend_high_i8x16_s"
    I16x8LowI8x16U => "i16x8.extend_low_i8x16_u"
    I16x8HighI8x16U => "i16x8.extend_high_i8x16_u"
    I32x4LowI16x8S => "i32x4.extend_low_i16x8_s"
    I32x4HighI16x8S => "i32x4.extend_high_i16x8_s"
    I32x4LowI16x8U => "i32x4.extend_low_i16x8_u"
    I32x4HighI16x8U => "i32x4.extend_high_i16x8_u"
    I64x2LowI32x4S => "i64x2.extend_low_i32x4_s"
    I64x2HighI32x4S => "i64x2.extend_high_i32x4_s"
    I64x2LowI32x4U => "i64x2.extend_low_i32x4_u"
    I64x2HighI32x4U => "i64x2.extend_high_i32x4_u"
  }
}

///|
/// SIMD S4f: extmul（拡張乗算）の種別（12 命令）。入力 2 つ・出力 1 つとも
/// v128。2 入力の下位（Low）または上位（High）半分の lane を符号拡張（S）/
/// ゼロ拡張（U）してから乗算し、幅の広い lane に配置する（結果の下位ビットを
/// 保持。仕様上、結果幅に収まる）。`i16x8.extmul_{low,high}_i8x16_{s,u}` /
/// `i32x4.extmul_{low,high}_i16x8_{s,u}` /
/// `i64x2.extmul_{low,high}_i32x4_{s,u}`。
#derive(Eq, Debug)
pub(all) enum V128ExtMulKind {
  I16x8LowI8x16S
  I16x8HighI8x16S
  I16x8LowI8x16U
  I16x8HighI8x16U
  I32x4LowI16x8S
  I32x4HighI16x8S
  I32x4LowI16x8U
  I32x4HighI16x8U
  I64x2LowI32x4S
  I64x2HighI32x4S
  I64x2LowI32x4U
  I64x2HighI32x4U
}

///|
/// extmul の wasm mnemonic 全体（`"i16x8.extmul_low_i8x16_s"` 等）。
pub fn V128ExtMulKind::name(self : V128ExtMulKind) -> String {
  match self {
    I16x8LowI8x16S => "i16x8.extmul_low_i8x16_s"
    I16x8HighI8x16S => "i16x8.extmul_high_i8x16_s"
    I16x8LowI8x16U => "i16x8.extmul_low_i8x16_u"
    I16x8HighI8x16U => "i16x8.extmul_high_i8x16_u"
    I32x4LowI16x8S => "i32x4.extmul_low_i16x8_s"
    I32x4HighI16x8S => "i32x4.extmul_high_i16x8_s"
    I32x4LowI16x8U => "i32x4.extmul_low_i16x8_u"
    I32x4HighI16x8U => "i32x4.extmul_high_i16x8_u"
    I64x2LowI32x4S => "i64x2.extmul_low_i32x4_s"
    I64x2HighI32x4S => "i64x2.extmul_high_i32x4_s"
    I64x2LowI32x4U => "i64x2.extmul_low_i32x4_u"
    I64x2HighI32x4U => "i64x2.extmul_high_i32x4_u"
  }
}

///|
/// SIMD S4f: extadd_pairwise（隣接ペアの拡張加算）の種別（4 命令）。入力 1 つ・
/// 出力 1 つとも v128。入力の隣接 2 lane を符号拡張（S）/ゼロ拡張（U）して
/// 加算し、幅を倍にした lane に配置する。
/// `i16x8.extadd_pairwise_i8x16_s/u` / `i32x4.extadd_pairwise_i16x8_s/u`。
#derive(Eq, Debug)
pub(all) enum V128ExtAddKind {
  I16x8I8x16S
  I16x8I8x16U
  I32x4I16x8S
  I32x4I16x8U
}

///|
/// extadd_pairwise の wasm mnemonic 全体
/// （`"i16x8.extadd_pairwise_i8x16_s"` 等）。
pub fn V128ExtAddKind::name(self : V128ExtAddKind) -> String {
  match self {
    I16x8I8x16S => "i16x8.extadd_pairwise_i8x16_s"
    I16x8I8x16U => "i16x8.extadd_pairwise_i8x16_u"
    I32x4I16x8S => "i32x4.extadd_pairwise_i16x8_s"
    I32x4I16x8U => "i32x4.extadd_pairwise_i16x8_u"
  }
}

///|
/// SIMD S5a: f32x4 単項演算の種別（7 演算）。
/// abs / neg / sqrt と丸め（ceil / floor / trunc / nearest）。
/// 入出力はとも v128（4 lane の f32）。
#derive(Eq, Debug)
pub(all) enum F32UnOp {
  Abs
  Neg
  Sqrt
  Ceil
  Floor
  Trunc
  Nearest
}

///|
/// f32x4 単項演算の wasm mnemonic（dump・検証エラー文言・lower の表記）。
pub fn F32UnOp::mnemonic(self : F32UnOp) -> String {
  match self {
    Abs => "f32x4.abs"
    Neg => "f32x4.neg"
    Sqrt => "f32x4.sqrt"
    Ceil => "f32x4.ceil"
    Floor => "f32x4.floor"
    Trunc => "f32x4.trunc"
    Nearest => "f32x4.nearest"
  }
}

///|
/// SIMD S5a: f64x2 単項演算の種別（7 演算）。
/// abs / neg / sqrt と丸め（ceil / floor / trunc / nearest）。
/// 入出力はとも v128（2 lane の f64）。
#derive(Eq, Debug)
pub(all) enum F64UnOp {
  Abs
  Neg
  Sqrt
  Ceil
  Floor
  Trunc
  Nearest
}

///|
/// f64x2 単項演算の wasm mnemonic（dump・検証エラー文言・lower の表記）。
pub fn F64UnOp::mnemonic(self : F64UnOp) -> String {
  match self {
    Abs => "f64x2.abs"
    Neg => "f64x2.neg"
    Sqrt => "f64x2.sqrt"
    Ceil => "f64x2.ceil"
    Floor => "f64x2.floor"
    Trunc => "f64x2.trunc"
    Nearest => "f64x2.nearest"
  }
}

///|
/// SIMD S5a: f32x4 二項演算の種別（8 演算）。
/// add / sub / mul / div / min / max / pmin / pmax。
/// 入出力はとも v128（4 lane の f32）。NaN / ±0 / 丸めのため定数畳み込み・
/// 代数簡約の対象にはしない（純粋・movable だが R01-R05 はこの op を見ない）。
#derive(Eq, Debug)
pub(all) enum F32BinOp {
  Add
  Sub
  Mul
  Div
  Min
  Max
  Pmin
  Pmax
}

///|
/// f32x4 二項演算の wasm mnemonic（dump・検証エラー文言・lower の表記）。
pub fn F32BinOp::mnemonic(self : F32BinOp) -> String {
  match self {
    Add => "f32x4.add"
    Sub => "f32x4.sub"
    Mul => "f32x4.mul"
    Div => "f32x4.div"
    Min => "f32x4.min"
    Max => "f32x4.max"
    Pmin => "f32x4.pmin"
    Pmax => "f32x4.pmax"
  }
}

///|
/// SIMD S5a: f64x2 二項演算の種別（8 演算）。
/// add / sub / mul / div / min / max / pmin / pmax。
/// 入出力はとも v128（2 lane の f64）。
#derive(Eq, Debug)
pub(all) enum F64BinOp {
  Add
  Sub
  Mul
  Div
  Min
  Max
  Pmin
  Pmax
}

///|
/// f64x2 二項演算の wasm mnemonic（dump・検証エラー文言・lower の表記）。
pub fn F64BinOp::mnemonic(self : F64BinOp) -> String {
  match self {
    Add => "f64x2.add"
    Sub => "f64x2.sub"
    Mul => "f64x2.mul"
    Div => "f64x2.div"
    Min => "f64x2.min"
    Max => "f64x2.max"
    Pmin => "f64x2.pmin"
    Pmax => "f64x2.pmax"
  }
}

///|
/// SIMD S5b: f32x4 / f64x2 比較の演算子（6 演算）。
/// eq / ne / lt / gt / le / ge。shape は `OpKind::F32x4Cmp` /
/// `OpKind::F64x2Cmp` が持つ（`FloatCmpOp` 自体は shape を持たない）。
/// 結果は V128 の lane マスクで、NaN を含む lane は ne のみ真・他は偽。
/// `-0` と `+0` は eq/le/ge で真。NaN のため定数畳み込み・代数簡約はしない。
#derive(Eq, Debug)
pub(all) enum FloatCmpOp {
  Eq
  Ne
  Lt
  Gt
  Le
  Ge
}

///|
/// 比較演算子名（wasm mnemonic の `.` 以降: "eq"/"ne"/"lt"/"gt"/"le"/"ge"）。
pub fn FloatCmpOp::name(self : FloatCmpOp) -> String {
  match self {
    Eq => "eq"
    Ne => "ne"
    Lt => "lt"
    Gt => "gt"
    Le => "le"
    Ge => "ge"
  }
}

///|
/// f32x4 比較の wasm mnemonic 全体（`"f32x4.eq"` 等）。
/// dump・検証エラー文言・lower の表記に使う。
pub fn FloatCmpOp::f32x4_mnemonic(self : FloatCmpOp) -> String {
  "f32x4." + self.name()
}

///|
/// f64x2 比較の wasm mnemonic 全体（`"f64x2.eq"` 等）。
pub fn FloatCmpOp::f64x2_mnemonic(self : FloatCmpOp) -> String {
  "f64x2." + self.name()
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換 10 命令の種別
/// （demote / promote 2、convert 4、trunc_sat 4）。
///
/// - `F32x4DemoteF64x2Zero`: 下位 2 つの f64 lane を f32 へ nearest-even で
///   丸め、上位 2 lane は 0。
/// - `F64x2PromoteLowF32x4`: 下位 2 つの f32 lane を f64 へ正確に拡張。
/// - `I32x4TruncSatF32x4S/U` / `I32x4TruncSatF64x2SZero/UZero`: 飽和切り捨て
///   （trap なし。NaN → 0、±inf / 範囲外は飽和）。f64x2 系は上位 2 lane が 0。
/// - `F32x4ConvertI32x4S/U` / `F64x2ConvertLowI32x4S/U`: 整数 lane を
///   浮動小数点へ変換（f32x4 は ties-to-even、f64x2 は下位 2 lane を正確に）。
///
/// 入出力はとも v128。すべて pure（may_trap=false、副作用なし、movable）。
/// NaN / 丸め / 飽和のため定数畳み込み・代数簡約はしない（R01-R05 対象外）。
#derive(Eq, Debug)
pub(all) enum V128ConvertKind {
  F32x4DemoteF64x2Zero
  F64x2PromoteLowF32x4
  I32x4TruncSatF32x4S
  I32x4TruncSatF32x4U
  F32x4ConvertI32x4S
  F32x4ConvertI32x4U
  I32x4TruncSatF64x2SZero
  I32x4TruncSatF64x2UZero
  F64x2ConvertLowI32x4S
  F64x2ConvertLowI32x4U
}

///|
/// 変換の wasm mnemonic 全体（`"f32x4.demote_f64x2_zero"` /
/// `"f32x4.convert_i32x4_s"` / `"i32x4.trunc_sat_f64x2_u_zero"` 等）。
/// dump・検証エラー文言・lower の表記に使う。
pub fn V128ConvertKind::name(self : V128ConvertKind) -> String {
  match self {
    F32x4DemoteF64x2Zero => "f32x4.demote_f64x2_zero"
    F64x2PromoteLowF32x4 => "f64x2.promote_low_f32x4"
    I32x4TruncSatF32x4S => "i32x4.trunc_sat_f32x4_s"
    I32x4TruncSatF32x4U => "i32x4.trunc_sat_f32x4_u"
    F32x4ConvertI32x4S => "f32x4.convert_i32x4_s"
    F32x4ConvertI32x4U => "f32x4.convert_i32x4_u"
    I32x4TruncSatF64x2SZero => "i32x4.trunc_sat_f64x2_s_zero"
    I32x4TruncSatF64x2UZero => "i32x4.trunc_sat_f64x2_u_zero"
    F64x2ConvertLowI32x4S => "f64x2.convert_low_i32x4_s"
    F64x2ConvertLowI32x4U => "f64x2.convert_low_i32x4_u"
  }
}

///|
/// 二項演算（Phase 4: i32/i64 の全二項命令）。オペランドと結果は同じ幅
/// （i32 系は i32、i64 系は i64、f32 系は f32、f64 系は f64）で、結果は常に 1 値。
///
/// Phase 1 の `I32Add`/`I32Mul`、Phase 2a の除算を後方互換に含み、
/// Phase 4 で減算・剰余・論理・シフト・回転を、Phase 6 で float 算術を追加する。
/// `div_s/div_u/rem_s/rem_u` は may_trap（ゼロ除算。`div` は `MIN / -1` でも
/// trap し、`rem` は `MIN % -1` が 0 で trap しない。§4.3/§4.5）。
/// float の 7 種（add/sub/mul/div/min/max/copysign）は Wasm どおり trap しない
/// （NaN の伝播・±0 の規則は Phase 6 の e2e で固定する）。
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
  // f32（7）
  F32Add
  F32Sub
  F32Mul
  F32Div
  F32Min
  F32Max
  F32Copysign
  // f64（7）
  F64Add
  F64Sub
  F64Mul
  F64Div
  F64Min
  F64Max
  F64Copysign
  // SIMD（S1）: v128, v128 -> v128。
  V128Xor
  // SIMD（S4a）: v128 論理・swizzle（v128, v128 -> v128）。
  V128And
  V128AndNot
  V128Or
  I8x16Swizzle
  // SIMD（S4b）: i8x16 整数演算（v128, v128 -> v128）。
  I8x16Add
  I8x16AddSatS
  I8x16AddSatU
  I8x16Sub
  I8x16SubSatS
  I8x16SubSatU
  I8x16MinS
  I8x16MinU
  I8x16MaxS
  I8x16MaxU
  I8x16AvgrU
  // SIMD（S4d）: i16x8 整数演算（v128, v128 -> v128）。
  I16x8Q15MulrSatS
  I16x8Add
  I16x8AddSatS
  I16x8AddSatU
  I16x8Sub
  I16x8SubSatS
  I16x8SubSatU
  I16x8Mul
  I16x8MinS
  I16x8MinU
  I16x8MaxS
  I16x8MaxU
  I16x8AvgrU
  // SIMD（S4e）: i32x4 整数演算（v128, v128 -> v128）。
  I32x4Add
  I32x4Sub
  I32x4Mul
  I32x4MinS
  I32x4MinU
  I32x4MaxS
  I32x4MaxU
  // SIMD（S4e）: i64x2 整数演算（v128, v128 -> v128）。
  I64x2Add
  I64x2Sub
  I64x2Mul
}

///|
/// 二項演算が trap し得るか（design §4.5）。ゼロ除算を起こし得る
/// div/rem の 8 種のみ true。`rem_s` の `MIN % -1` は 0 を返し trap しないが、
/// 除数が 0 の場合は trap するため may_trap とする。
/// Phase 6 の float 二項演算（7 種 × 2 幅）は全て false。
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
    F32Add | F32Sub | F32Mul | F32Div | F32Min | F32Max | F32Copysign => false
    F64Add | F64Sub | F64Mul | F64Div | F64Min | F64Max | F64Copysign => false
    // SIMD（S1）: 純粋（trap なし）。
    V128Xor => false
    // SIMD（S4a）: 純粋（trap なし）。
    V128And | V128AndNot | V128Or | I8x16Swizzle => false
    // SIMD（S4b）: 純粋（trap なし）。
    I8x16Add
    | I8x16AddSatS
    | I8x16AddSatU
    | I8x16Sub
    | I8x16SubSatS
    | I8x16SubSatU
    | I8x16MinS
    | I8x16MinU
    | I8x16MaxS
    | I8x16MaxU
    | I8x16AvgrU => false
    // SIMD（S4d）: 純粋（trap なし）。
    I16x8Q15MulrSatS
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
    | I16x8AvgrU => false
    // SIMD（S4e）: 純粋（trap なし）。
    I32x4Add
    | I32x4Sub
    | I32x4Mul
    | I32x4MinS
    | I32x4MinU
    | I32x4MaxS
    | I32x4MaxU
    | I64x2Add
    | I64x2Sub
    | I64x2Mul => false
  }
}

///|
/// 二項演算が float 値を生成するか（design §4.5 の `nan` フラグ）。
///
/// `nan` は「NaN/±0 の自由度に関わるため定数折り畳みを制約する」フラグで、
/// 命令順序の制約には含めない（`orders_ops` は参照しない）。ここでは
/// float 値を生成する 14 種を保守的に true とする（abs/neg/copysign は
/// Wasm ではビット操作で決定的だが、値が float である以上 folding 側の
/// 判断材料として「float 演算」を一様に印付ける）。
fn BinOp::may_nan(self : BinOp) -> Bool {
  match self {
    F32Add
    | F32Sub
    | F32Mul
    | F32Div
    | F32Min
    | F32Max
    | F32Copysign
    | F64Add
    | F64Sub
    | F64Mul
    | F64Div
    | F64Min
    | F64Max
    | F64Copysign => true
    _ => false
  }
}

///|
/// SIMD 整数 lane 命令の shape（S2）。
///
/// `I8x16S`/`I8x16U`（および `I16x8S`/`I16x8U`）の符号区別は
/// extract_lane にのみ意味を持つ。replace/splat/bitmask/all_true は幅だけを
/// 使うため、S/U のどちらでも同じ型規則・同じ wasm 命令に写る
/// （decode/AST/Builder は i8x16/i16x8 について U を正準として発行する）。
#derive(Eq, Debug)
pub(all) enum V128LaneKind {
  I8x16S
  I8x16U
  I16x8S
  I16x8U
  I32x4
  I64x2
}

///|
/// shape ごとの lane 数（i8x16=16 / i16x8=8 / i32x4=4 / i64x2=2）。
pub fn V128LaneKind::lane_count(self : V128LaneKind) -> Int32 {
  match self {
    I8x16S | I8x16U => 16
    I16x8S | I16x8U => 8
    I32x4 => 4
    I64x2 => 2
  }
}

///|
/// lane のスカラー型（wasm の命令入力型）。i64x2 のみ I64、他は I32。
pub fn V128LaneKind::scalar_type(self : V128LaneKind) -> SType {
  match self {
    I8x16S | I8x16U | I16x8S | I16x8U | I32x4 => I32
    I64x2 => I64
  }
}

///|
/// extract_lane の結果型（i64x2 のみ I64、他は I32）。S/U は lower の
/// 符号拡張/ゼロ拡張だけに影響し、IR 上の結果型は同じ。
pub fn V128LaneKind::extract_result_type(self : V128LaneKind) -> SType {
  self.scalar_type()
}

///|
/// shape 名（wasm 命令の接頭辞と同じ小文字表記。S/U は区別しない）。
pub fn V128LaneKind::shape_name(self : V128LaneKind) -> String {
  match self {
    I8x16S | I8x16U => "i8x16"
    I16x8S | I16x8U => "i16x8"
    I32x4 => "i32x4"
    I64x2 => "i64x2"
  }
}

///|
/// extract_lane の wasm mnemonic（S/U を区別する）。統計キー・dump・
/// Legacy エラーの表記に使う。
pub fn V128LaneKind::extract_mnemonic(self : V128LaneKind) -> String {
  match self {
    I8x16S => "i8x16.extract_lane_s"
    I8x16U => "i8x16.extract_lane_u"
    I16x8S => "i16x8.extract_lane_s"
    I16x8U => "i16x8.extract_lane_u"
    I32x4 => "i32x4.extract_lane"
    I64x2 => "i64x2.extract_lane"
  }
}

///|
/// 単項演算（Phase 4: 計数・eqz・幅変換・符号拡張、Phase 6: float 単項・変換）。
/// 型遷移は §4.3 の `Un`。
///
/// 基本は同幅（`I32*: i32 -> i32`, `I64*: i64 -> i64`）。例外は
/// `I64Eqz: i64 -> i32`、`I32WrapI64: i64 -> i32`、`I64ExtendI32S/U: i32 -> i64`。
/// Phase 6 の変換 22 種も幅・浮動小数点型をまたぐ（例: `I32TruncF64S: f64 -> i32`、
/// `F32DemoteF64: f64 -> f32`、`I32ReinterpretF32: f32 -> i32`）。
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
  // f32 単項（7）
  F32Abs
  F32Neg
  F32Ceil
  F32Floor
  F32Trunc
  F32Nearest
  F32Sqrt
  // f64 単項（7）
  F64Abs
  F64Neg
  F64Ceil
  F64Floor
  F64Trunc
  F64Nearest
  F64Sqrt
  // 変換（22）: 整数 -> 浮動小数点（丸めは ties-to-even）
  F32ConvertI32S
  F32ConvertI32U
  F32ConvertI64S
  F32ConvertI64U
  F64ConvertI32S
  F64ConvertI32U
  F64ConvertI64S
  F64ConvertI64U
  // 変換（22）: 浮動小数点 -> 整数（NaN/範囲外は trap。may_trap=true）
  I32TruncF32S
  I32TruncF32U
  I32TruncF64S
  I32TruncF64U
  I64TruncF32S
  I64TruncF32U
  I64TruncF64S
  I64TruncF64U
  // Phase 14: scalar trunc_sat（saturating。NaN/範囲外で trap しない）
  I32TruncSatF32S
  I32TruncSatF32U
  I32TruncSatF64S
  I32TruncSatF64U
  I64TruncSatF32S
  I64TruncSatF32U
  I64TruncSatF64S
  I64TruncSatF64U
  // 変換（22）: 浮動小数点幅・ビット再解釈
  F32DemoteF64
  F64PromoteF32
  I32ReinterpretF32
  I64ReinterpretF64
  F32ReinterpretI32
  F64ReinterpretI64
  // SIMD（S4a）: v128 -> v128 の論理否定。
  V128Not
  // SIMD（S4b）: v128 -> v128 の i8x16 単項演算。
  I8x16Abs
  I8x16Neg
  I8x16Popcnt
  // SIMD（S4d）: v128 -> v128 の i16x8 単項演算。
  I16x8Abs
  I16x8Neg
  // SIMD（S4e）: v128 -> v128 の i32x4 / i64x2 単項演算。
  I32x4Abs
  I32x4Neg
  I64x2Abs
  I64x2Neg
}

///|
/// 単項演算が trap し得るか（design §4.5）。Phase 6 の trunc 変換 8 種のみ true
/// （NaN・範囲外は `trap:integer_overflow` / `trap:invalid_conversion_to_integer`。
/// Phase 6 の lower が rt ヘルパで明示 trap する）。他の float 単項・変換・
/// reinterpret は trap しない。
pub fn UnOp::may_trap(self : UnOp) -> Bool {
  match self {
    I32TruncF32S
    | I32TruncF32U
    | I32TruncF64S
    | I32TruncF64U
    | I64TruncF32S
    | I64TruncF32U
    | I64TruncF64S
    | I64TruncF64U => true
    I32Clz
    | I32Ctz
    | I32Popcnt
    | I32Eqz
    | I64Clz
    | I64Ctz
    | I64Popcnt
    | I64Eqz
    | I32WrapI64
    | I32Extend8S
    | I32Extend16S
    | I64Extend8S
    | I64Extend16S
    | I64Extend32S
    | I64ExtendI32S
    | I64ExtendI32U
    | F32Abs
    | F32Neg
    | F32Ceil
    | F32Floor
    | F32Trunc
    | F32Nearest
    | F32Sqrt
    | F64Abs
    | F64Neg
    | F64Ceil
    | F64Floor
    | F64Trunc
    | F64Nearest
    | F64Sqrt
    | F32ConvertI32S
    | F32ConvertI32U
    | F32ConvertI64S
    | F32ConvertI64U
    | F64ConvertI32S
    | F64ConvertI32U
    | F64ConvertI64S
    | F64ConvertI64U
    | I32TruncSatF32S
    | I32TruncSatF32U
    | I32TruncSatF64S
    | I32TruncSatF64U
    | I64TruncSatF32S
    | I64TruncSatF32U
    | I64TruncSatF64S
    | I64TruncSatF64U
    | F32DemoteF64
    | F64PromoteF32
    | I32ReinterpretF32
    | I64ReinterpretF64
    | F32ReinterpretI32
    | F64ReinterpretI64
    | V128Not
    | I8x16Abs
    | I8x16Neg
    | I8x16Popcnt
    | I16x8Abs
    | I16x8Neg
    | I32x4Abs
    | I32x4Neg
    | I64x2Abs
    | I64x2Neg => false
  }
}

///|
/// 単項演算が float 値を生成するか（design §4.5 の `nan` フラグ）。
///
/// `BinOp::may_nan` と同じく保守的な folding 制約であり、順序制約ではない。
/// 整数結果（trunc・reinterpret）は false。
fn UnOp::may_nan(self : UnOp) -> Bool {
  match self {
    F32Abs
    | F32Neg
    | F32Ceil
    | F32Floor
    | F32Trunc
    | F32Nearest
    | F32Sqrt
    | F64Abs
    | F64Neg
    | F64Ceil
    | F64Floor
    | F64Trunc
    | F64Nearest
    | F64Sqrt
    | F32ConvertI32S
    | F32ConvertI32U
    | F32ConvertI64S
    | F32ConvertI64U
    | F64ConvertI32S
    | F64ConvertI32U
    | F64ConvertI64S
    | F64ConvertI64U
    | F32DemoteF64
    | F64PromoteF32
    | F32ReinterpretI32
    | F64ReinterpretI64 => true
    _ => false
  }
}

///|
/// 比較演算（Phase 4: i32/i64 の整数比較、Phase 6: f32/f64 の比較）。
/// オペランドは同じ型・同じ幅で、結果は常に I32（0/1）。幅は variant 名の
/// 接頭辞で表す（§4.3 の `Cmp`）。float 比較は IEEE 754 どおりで、NaN との
/// `eq/lt/gt/le/ge` は false、`ne` は true（Phase 6 の e2e で固定）。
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
  // f32
  F32Eq
  F32Ne
  F32Lt
  F32Gt
  F32Le
  F32Ge
  // f64
  F64Eq
  F64Ne
  F64Lt
  F64Gt
  F64Le
  F64Ge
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
  // Phase 7-global: 定義 global の読み書き。`gidx` は global 索引、`ty` は
  // global の値型（I32/I64/F32/F64/V128）。型を op に保持して Func 単体で
  // 検証できるようにする（design §4.3 の型なし GlobalGet(Int, ValueId) を
  // 型付きに拡張）。get は値 1 出力、set は値 1 入力・出力なし。
  GlobalGet(Int32, SType, ValueId) // gidx, ty -> 出力 1
  GlobalSet(Int32, SType, ValueId) // gidx, ty, val -> 出力なし
  // SIMD（S1/S2）: 整数 lane 命令。lane 即値は Int32（decode で範囲検査済み。
  // Verifier/Builder も二重に検査する）。
  // extract: kind, lane, 入力 -> 出力 1（型は kind が決める）。
  ExtractLane(V128LaneKind, Int32, ValueId, ValueId)
  // replace: kind, lane, vec, scalar -> 出力 1（v128）。
  ReplaceLane(V128LaneKind, Int32, ValueId, ValueId, ValueId)
  // splat: kind, scalar -> 出力 1（v128）。
  Splat(V128LaneKind, ValueId, ValueId)
  // bitmask/all_true: kind, v128 -> 出力 1（i32）。
  Bitmask(V128LaneKind, ValueId, ValueId)
  AllTrue(V128LaneKind, ValueId, ValueId)
  // any_true: v128 -> 出力 1（i32）。
  AnyTrue(ValueId, ValueId)
  // SIMD S4a: v128 論理・bitselect・shuffle/swizzle。
  // V128Bitselect: a, b, mask -> 出力 1（v128）。意味は (a & mask) | (b & ~mask)。
  // I8x16Shuffle: lanes（16 要素、各 0..31）, a, b -> 出力 1（v128）。
  // 効果は pure（may_trap=false、副作用なし、movable）。
  V128Bitselect(ValueId, ValueId, ValueId, ValueId)
  I8x16Shuffle(Array[Int32], ValueId, ValueId, ValueId)
  // SIMD S4b/S4d/S4e: ベクタ shift。`shift`（i32）と `vec`（v128）を入力に
  // 出力 1（v128）。Wasm のスタック順は [vec, i32] で shift が上。`shape` は
  // i8x16（S4b）/i16x8（S4d）/i32x4・i64x2（S4e）で、`kind` は
  // Shl/ShrS/ShrU。shape は dump の wasm mnemonic（`i16x8.shl`）と lower の
  // core simd API（`@simd.i16x8_shl`）の選択に使う（i8x16 の dump は従来どおり）。
  // 効果は pure（may_trap=false、副作用なし、movable）。
  V128Shift(ShiftShape, ShiftKind, ValueId, ValueId, ValueId)
  // SIMD S4c: 整数比較。a, b（v128, v128）-> 出力 1（v128 のマスク）。
  // Wasm のスタック順は [a, b] で b が上。結果は lane ごとに全ビット 1/0
  // （スカラー比較の i32 0/1 とは異なる）。効果は pure（may_trap=false、
  // 副作用なし、movable、DCE 可能）。
  V128Cmp(V128CmpKind, ValueId, ValueId, ValueId)
  // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot（33 命令）。
  // 入出力はすべて v128、効果は pure（may_trap=false、副作用なし、movable、
  // DCE 可能）。2 入力（narrow / extmul / dot）は [a, b] の順（b が上）、
  // 1 入力（extend / extadd_pairwise）は [v]。dot は i32x4.dot_i16x8_s 固定。
  V128Narrow(V128NarrowKind, ValueId, ValueId, ValueId) // a, b -> out
  V128Extend(V128ExtendKind, ValueId, ValueId) // v -> out
  V128ExtMul(V128ExtMulKind, ValueId, ValueId, ValueId) // a, b -> out
  V128ExtAddPairwise(V128ExtAddKind, ValueId, ValueId) // v -> out
  V128Dot(ValueId, ValueId, ValueId) // a, b -> out
  // SIMD S5a: f32x4 / f64x2 浮動小数点命令 36 命令（既存の整数 SIMD op は不変）。
  // すべて pure（may_trap=false、副作用なし、movable）。NaN / 丸めのため
  // 定数畳み込み・代数簡約はしない（R01-R05 はこの op を書き換えない）。
  // - splat: scalar（F32 / F64）-> 出力 1（V128）。
  F32x4Splat(ValueId, ValueId) // scalar -> out
  F64x2Splat(ValueId, ValueId) // scalar -> out
  // - extract_lane: lane, v（V128）-> 出力 1（F32 / F64）。lane は
  //   f32x4 0..3 / f64x2 0..1（decode・Builder・Verifier で検査）。
  F32x4ExtractLane(Int32, ValueId, ValueId) // lane, v -> out
  F64x2ExtractLane(Int32, ValueId, ValueId) // lane, v -> out
  // - replace_lane: lane, v（V128）, scalar（F32 / F64）-> 出力 1（V128）。
  F32x4ReplaceLane(Int32, ValueId, ValueId, ValueId) // lane, v, scalar -> out
  F64x2ReplaceLane(Int32, ValueId, ValueId, ValueId) // lane, v, scalar -> out
  // - 単項（abs/neg/sqrt/ceil/floor/trunc/nearest）: op, v（V128）-> 出力 1（V128）。
  F32x4Un(F32UnOp, ValueId, ValueId) // op, v -> out
  F64x2Un(F64UnOp, ValueId, ValueId) // op, v -> out
  // - 二項（add/sub/mul/div/min/max/pmin/pmax）: op, a, b（V128）-> 出力 1（V128）。
  F32x4Bin(F32BinOp, ValueId, ValueId, ValueId) // op, a, b -> out
  F64x2Bin(F64BinOp, ValueId, ValueId, ValueId) // op, a, b -> out
  // SIMD S5b: f32x4 / f64x2 浮動小数点比較（12 命令）と変換（10 命令）。
  // すべて入出力 V128、pure（may_trap=false、副作用なし、movable）。
  // NaN / 丸め / 飽和のため定数畳み込み・代数簡約はしない（R01-R05 対象外）。
  // - 比較（eq/ne/lt/gt/le/ge）: op, a, b（V128）-> 出力 1（V128 の lane マスク）。
  F32x4Cmp(FloatCmpOp, ValueId, ValueId, ValueId) // op, a, b -> out
  F64x2Cmp(FloatCmpOp, ValueId, ValueId, ValueId) // op, a, b -> out
  // - 変換（demote/promote/convert 4/trunc_sat 4）: kind, v（V128）-> 出力 1（V128）。
  V128Convert(V128ConvertKind, ValueId, ValueId) // kind, v -> out
  // Phase 7-memory-1: memory 0 の基本 load/store（SIMD S3a の
  // v128.load/v128.store と S3b の widen/splat/zero load を含む）。
  // load は kind, memarg, addr -> 出力 1、
  // store は kind, memarg, addr, val -> 出力なし。効果は全種 may_trap
  // （境界検査）で、load は reads_memory、store は writes_memory
  // （memory-effects.md §1）。
  Load(LoadKind, MemArg, ValueId, ValueId)
  Store(StoreKind, MemArg, ValueId, ValueId)
  // SIMD S3b: lane load/store。
  // LoadLane: kind, memarg, lane, addr, vec -> 出力 1（v128）。
  // StoreLane: kind, memarg, lane, addr, vec -> 出力なし。
  // 効果は may_trap +（load は reads_memory / store は writes_memory）、
  // nan=false、pos 順序固定（memory-effects.md §1/§3）。
  LoadLane(LoadLaneKind, MemArg, Int32, ValueId, ValueId, ValueId)
  StoreLane(StoreLaneKind, MemArg, Int32, ValueId, ValueId)
  // Phase 8: atomic 命令（threads proposal の 67 命令）。すべて memory 0 固定。
  // - AtomicLoad: shape, memarg, addr(i32) -> 出力 1（shape.result_type()）。
  // - AtomicStore: shape, memarg, addr(i32), val(shape.result_type()) -> 出力なし。
  // - AtomicRmw: op, shape, memarg, addr(i32), val(shape.result_type()) ->
  //   出力 1（旧値。shape.result_type()）。
  // - AtomicCmpxchg: shape, memarg, addr(i32), expected, replacement ->
  //   出力 1（旧値。shape.result_type()）。
  // - AtomicWait: kind, memarg, addr(i32), expected(kind.expected_type()),
  //   timeout(i64) -> 出力 1（i32。1=not-equal / 2=timed-out）。
  // - AtomicNotify: memarg, addr(i32), count(i32) -> 出力 1（i32）。
  // - AtomicFence: 入力・出力なし。memory 無しのモジュールでも適格。
  //
  // 効果は sync=true、load/store/rmw/cmpxchg/wait/notify は may_trap、
  // load/rmw/cmpxchg/wait/notify は reads_memory、store/rmw/cmpxchg は
  // writes_memory、wait/notify は host_reentry。fence は sync のみ。
  // すべて orders_ops=true で DCE 不可（memory-effects.md §11）。
  AtomicLoad(AtomicShape, MemArg, ValueId, ValueId)
  AtomicStore(AtomicShape, MemArg, ValueId, ValueId)
  AtomicRmw(AtomicRmwOp, AtomicShape, MemArg, ValueId, ValueId, ValueId)
  AtomicCmpxchg(AtomicShape, MemArg, ValueId, ValueId, ValueId, ValueId)
  AtomicWait(AtomicWaitKind, MemArg, ValueId, ValueId, ValueId, ValueId)
  AtomicNotify(MemArg, ValueId, ValueId, ValueId)
  AtomicFence
  // Phase 7-bulk: memory.size / memory.grow / bulk memory（memory 0 固定）。
  // - MemorySize: memidx -> 出力 1（i32, pages）。
  // - MemoryGrow: memidx, delta（i32）-> 出力 1（i32, 旧 pages。-1 は失敗）。
  // - MemoryInit: dataidx, memidx, dst, src, len -> 出力なし。
  // - DataDrop: dataidx -> 出力なし。
  // - MemoryCopy: dst_mem, src_mem, dst, src, len -> 出力なし。
  // - MemoryFill: memidx, dst, val, len -> 出力なし。
  // 効果は memory-effects.md に従い、bulk 系は may_trap + memory 書き込み、
  // data.drop は data/elem セグメント状態を変えるため保守的に memory 書き込み
  // として順序固定する。grow は memory を書き換える副作用を持つ。
  MemorySize(Int32, ValueId)
  MemoryGrow(Int32, ValueId, ValueId)
  MemoryInit(Int32, Int32, ValueId, ValueId, ValueId)
  DataDrop(Int32)
  MemoryCopy(Int32, Int32, ValueId, ValueId, ValueId)
  MemoryFill(Int32, ValueId, ValueId, ValueId)
  // Phase 7-ref/table: 参照型命令と table 命令。
  // - RefIsNull: 参照値 -> 出力 1（i32 0/1）。
  // - RefFunc: 関数索引 -> 出力 1（funcref。Runtime では関数索引 Int）。
  // - TableGet: tableidx, 要素型, index(i32) -> 出力 1（要素型）。
  // - TableSet: tableidx, 要素型, index(i32), val(要素型) -> 出力なし。
  // - TableSize: tableidx -> 出力 1（i32）。
  // - TableGrow: tableidx, 要素型, init(要素型), delta(i32) -> 出力 1（i32）。
  // - TableFill: tableidx, 要素型, dst(i32), val(要素型), len(i32) -> 出力なし。
  // - TableCopy: dst_tableidx, src_tableidx, dst/src/len(i32) -> 出力なし。
  // - TableInit: elemidx, tableidx, dst/src/len(i32) -> 出力なし。
  // - ElemDrop: elemidx -> 出力なし。
  RefIsNull(ValueId, ValueId)
  RefFunc(Int32, ValueId)
  TableGet(Int32, SType, ValueId, ValueId)
  TableSet(Int32, SType, ValueId, ValueId)
  TableSize(Int32, ValueId)
  TableGrow(Int32, SType, ValueId, ValueId, ValueId)
  TableFill(Int32, SType, ValueId, ValueId, ValueId)
  TableCopy(Int32, Int32, ValueId, ValueId, ValueId)
  TableInit(Int32, Int32, ValueId, ValueId, ValueId)
  ElemDrop(Int32)
  // Phase 7-call: 同一モジュール内の定義関数への直接呼び出し（call_indirect と
  // imported 関数は対象外）。
  // - `func_idx` は呼び出し先の関数索引。
  // - `sig_id` / `slot` は Runtime の関数テーブル `rt.fn_sig_{sig_id}[slot]` を
  //   引くための情報（Lower が Func 単体でテーブルを引けるようにする。モジュールの
  //   canonical signature と slot は Root が算出する）。
  // - `param_types` / `result_types` を op に保持し、Func 単体で Verifier が
  //   検証できるようにする（参照型・多値結果を含む SType）。
  // - `args` は Wasm の引数順（左から右）。`results` は多値結果を含む配列。
  Call(
    Int32,
    Int32,
    Int32,
    Array[SType],
    Array[SType],
    Array[ValueId],
    Array[ValueId],
  )
  // Phase 7-indirect（PR #53 の Call と同じ設計）: funcref table 経由の間接呼び出し
  // （`call_indirect (type $t)`）。table は elem セグメントで初期化済みの
  // funcref table。
  // - `table_idx` は呼び出す table の索引、`type_idx` は呼び出し型の Wasm 型索引。
  // - `sig_id` は canonical signature（Lower が Runtime の
  //   `rt.fn_sig_{sig_id}[slot]` を引くため。type_idx との対応は Root が算出）。
  // - `param_types` / `result_types` を op に保持し、Func 単体で Verifier が
  //   検証できるようにする（参照型・多値結果を含む SType）。
  // - `index` は stack 上の table 要素索引（I32）。`args` は Wasm の引数順
  //   （左から右）。`results` は多値結果を含む配列。
  CallIndirect(
    Int32,
    Int32,
    Int32,
    Array[SType],
    Array[SType],
    ValueId,
    Array[ValueId],
    Array[ValueId],
  )
  // 構造（Phase 1 は型と Verifier 検査のみ）
  Block(Array[ValueId], Region, Array[ValueId]) // 入口引数, 領域, 出力
  Loop(Array[ValueId], Region, Array[ValueId])
  If(ValueId, Array[ValueId], Region, Region, Array[ValueId]) // cond, 入口引数, then, else, 出力
  LegacyTry(
    Array[ValueId],
    Region,
    Array[LegacyCatchRegion],
    Int32?,
    Array[ValueId],
  ) // 入口引数, try 本体, catch 節列, delegate skip 数, 出力
  BrIf(ValueId, BranchTarget, Array[ValueId]) // 非分岐時は継続。引数型は Br と同じ
}

///|
/// Legacy Wasm Exception Handling の catch / catch_all 領域。
pub(all) struct LegacyCatchRegion {
  tag : Int32?
  payload_types : Array[SType]
  region : Region
}

///|
/// 領域終端。領域は必ず 1 つの終端で終わる（design §4.2）。
/// `Return` は任意の領域で許される（ネスト return、design 改訂 P1-02）。
pub(all) enum Terminator {
  Yield(Array[ValueId]) // 通常出口。型 = Region.results
  Br(LabelId, Array[ValueId]) // Loop なら params / Block・If・Try なら results
  BrTable(ValueId, Array[BranchTarget], Array[ValueId]) // index 値、飛び先（先頭が default）
  Return(Array[ValueId]) // 型 = Func.results
  Throw(Int32, Array[SType], Array[ValueId]) // tag index, payload types, payload args
  Rethrow(LabelId) // enclosing catch label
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
    | Cmp(_, _, _, _)
    | ExtractLane(_, _, _, _)
    | ReplaceLane(_, _, _, _, _)
    | Splat(_, _, _)
    | Bitmask(_, _, _)
    | AllTrue(_, _, _)
    | AnyTrue(_, _)
    | V128Bitselect(_, _, _, _)
    | I8x16Shuffle(_, _, _, _)
    | V128Shift(_, _, _, _, _)
    | V128Cmp(_, _, _, _)
    | V128Narrow(_, _, _, _)
    | V128Extend(_, _, _)
    | V128ExtMul(_, _, _, _)
    | V128ExtAddPairwise(_, _, _)
    | V128Dot(_, _, _) => pure
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令は may_trap=false・副作用なし・
    // movable。float 値を生成/消費するため scalar float と同じく nan=true を
    // 付ける（順序制約はない: orders_ops は nan を見ない）。
    F32x4Splat(_, _)
    | F64x2Splat(_, _)
    | F32x4ExtractLane(_, _, _)
    | F64x2ExtractLane(_, _, _)
    | F32x4ReplaceLane(_, _, _, _)
    | F64x2ReplaceLane(_, _, _, _)
    | F32x4Un(_, _, _)
    | F64x2Un(_, _, _)
    | F32x4Bin(_, _, _, _)
    | F64x2Bin(_, _, _, _)
    | F32x4Cmp(_, _, _, _)
    | F64x2Cmp(_, _, _, _)
    | V128Convert(_, _, _) => { ..pure, nan: true, }
    // Phase 4: ゼロ除算を起こし得る div/rem のみ may_trap（§4.5）。
    // Phase 6: float 二項は trap しないが `nan` フラグを付ける（folding 制約）。
    Bin(op, _, _, _) =>
      if op.may_trap() {
        { ..pure, may_trap: true, }
      } else if op.may_nan() {
        { ..pure, nan: true, }
      } else {
        pure
      }
    // Phase 6: trunc 変換 8 種は may_trap。float 値を生成する単項は nan。
    Un(op, _, _) =>
      if op.may_trap() {
        { ..pure, may_trap: true, }
      } else if op.may_nan() {
        { ..pure, nan: true, }
      } else {
        pure
      }
    // 状態更新は元命令順に固定する（movable ではない）。
    LocalSet(_, _) | LocalTee(_, _, _) => { ..pure, writes_local: true, }
    // Phase 7-global: global.get は global 読み取り、global.set は書き込み。
    // どちらも may_trap=false・nan=false だが、ambient な global 状態の順序を
    // 保存するため reads_global/writes_global により orders_ops=true になる。
    GlobalGet(_, _, _) => { ..pure, reads_global: true, }
    GlobalSet(_, _, _) => { ..pure, writes_global: true, }
    // Phase 7-memory-1: メモリ op は全て may_trap（u32 境界検査で trap し得る）。
    // load は読み取りのみ、store は書き込みのみ。メモリには NaN/±0 の自由度が
    // ないため nan は false。may_trap/read/write により movable ではなく、
    // 既存の DFS pos 狭義単調検査で元命令順に固定される（design §4.5/§6.2）。
    Load(_, _, _, _) => { ..pure, may_trap: true, reads_memory: true, }
    Store(_, _, _, _) => { ..pure, may_trap: true, writes_memory: true, }
    // SIMD S3b: lane load/store も同じ効果（may_trap + read/write、nan=false）。
    LoadLane(_, _, _, _, _, _) =>
      { ..pure, may_trap: true, reads_memory: true, }
    StoreLane(_, _, _, _, _) => { ..pure, may_trap: true, writes_memory: true, }
    // Phase 8: atomic 命令は順序固定（sync=true）・DCE 不可。threads 仕様の
    // 逐次一貫性を single-thread runtime で近似するため、load/store/rmw/
    // cmpxchg/wait/notify は境界・整列検査の trap とメモリ読み書きを持つ。
    // wait/notify はホスト再入の可能性（wait のブロック・notify の起床）を
    // 効果として保守的に立てる。fence は trap/メモリ操作を持たず sync のみ
    // （memory 無しでも適格）。memory-effects.md §11。
    AtomicLoad(_, _, _, _) =>
      { ..pure, may_trap: true, reads_memory: true, sync: true, }
    AtomicStore(_, _, _, _) =>
      { ..pure, may_trap: true, writes_memory: true, sync: true, }
    AtomicRmw(_, _, _, _, _, _) | AtomicCmpxchg(_, _, _, _, _, _) =>
      {
        ..pure,
        may_trap: true,
        reads_memory: true,
        writes_memory: true,
        sync: true,
      }
    AtomicWait(_, _, _, _, _, _) | AtomicNotify(_, _, _, _) =>
      {
        ..pure,
        may_trap: true,
        reads_memory: true,
        host_reentry: true,
        sync: true,
      }
    AtomicFence => { ..pure, sync: true, }
    // Phase 7-bulk: memory.size は pages を読む（順序固定）。memory.grow は
    // メモリを書き換える（trap しない）。bulk 系は境界検査で trap し得る
    // メモリ書き込み。data.drop はセグメント状態を変えるため保守的に
    // writes_memory として順序固定する。
    MemorySize(_, _) => { ..pure, reads_memory: true, }
    MemoryGrow(_, _, _) => { ..pure, writes_memory: true, }
    MemoryInit(_, _, _, _, _) =>
      { ..pure, may_trap: true, reads_memory: true, writes_memory: true, }
    DataDrop(_) => { ..pure, writes_memory: true, }
    MemoryCopy(_, _, _, _, _) =>
      { ..pure, may_trap: true, reads_memory: true, writes_memory: true, }
    MemoryFill(_, _, _, _) => { ..pure, may_trap: true, writes_memory: true, }
    // Phase 7-ref/table: 参照型命令は pure。table 命令は table 読み書きと
    // OOB trap を持ち、grow は trap せず表を書き換える。ElemDrop はセグメント
    // 状態を変えるため保守的に writes_table として順序固定する。
    RefIsNull(_, _) | RefFunc(_, _) => pure
    TableGet(_, _, _, _) => { ..pure, may_trap: true, reads_table: true, }
    TableSet(_, _, _, _) => { ..pure, may_trap: true, writes_table: true, }
    TableSize(_, _) => { ..pure, reads_table: true, }
    TableGrow(_, _, _, _, _) =>
      { ..pure, reads_table: true, writes_table: true, }
    TableFill(_, _, _, _, _) => { ..pure, may_trap: true, writes_table: true, }
    TableCopy(_, _, _, _, _) =>
      { ..pure, may_trap: true, reads_table: true, writes_table: true, }
    TableInit(_, _, _, _, _) =>
      { ..pure, may_trap: true, reads_table: true, writes_table: true, }
    ElemDrop(_) => { ..pure, writes_table: true, }
    // Phase 7-call: 直接呼び出しは任意の callee が何をしうるか保守的に扱う。
    // calls/may_trap/メモリ・グローバル・テーブル読み書き/host_reentry/nan を
    // すべて true にし、元命令順の単一順序に固定する（orders_ops=true）。
    // DCE 不可（calls=true）、R01-R05 は書換え対象にしない。
    Call(_, _, _, _, _, _, _) =>
      {
        ..pure,
        may_trap: true,
        reads_memory: true,
        writes_memory: true,
        reads_global: true,
        writes_global: true,
        reads_table: true,
        writes_table: true,
        calls: true,
        host_reentry: true,
        nan: true,
      }
    // Phase 7-indirect: 間接呼び出しは直接 call と同じく、任意の callee が
    // 何をしうるか保守的に扱う。calls/may_trap/メモリ・グローバル・テーブル
    // 読み書き（table 参照自体も含む）/host_reentry/nan をすべて true にし、
    // 元命令順の単一順序に固定する（orders_ops=true）。DCE 不可（calls=true）、
    // R01-R05 は書換え対象にしない。
    CallIndirect(_, _, _, _, _, _, _, _) =>
      {
        ..pure,
        may_trap: true,
        reads_memory: true,
        writes_memory: true,
        reads_global: true,
        writes_global: true,
        reads_table: true,
        writes_table: true,
        calls: true,
        host_reentry: true,
        nan: true,
      }
    // 構造化制御は control エフェクトを持つ（design §6.2 改訂）。
    // 構成順の検査なので、内部領域の演算はこの演算の後（DFS）に続く。
    Block(_, _, _)
    | Loop(_, _, _)
    | If(_, _, _, _, _)
    | LegacyTry(_, _, _, _, _)
    | BrIf(_, _, _) => { ..pure, control: true, }
  }
}

///|
/// その演算が効果順序の検査対象か。
fn op_orders_ops(kind : OpKind) -> Bool {
  op_effect(kind).orders_ops()
}
