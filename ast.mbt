///|
#derive(Eq, Debug, Hash)
pub(all) enum ValType {
  I32
  I64
  F32
  F64
  V128
  FuncRef
  ExternRef
}

///|
#derive(Eq, Debug)
pub(all) struct FuncType {
  params : Array[ValType]
  results : Array[ValType]
}

///|
#derive(Eq, Debug)
pub(all) enum BlockType {
  Empty
  Val(ValType)
  TypeIdx(Int32)
}

///|
#derive(Eq, Debug)
pub(all) struct Limits {
  min : Int32
  max : Int32?
  is_memory64 : Bool
  shared : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum ImportDesc {
  Func(Int32) // type index
  Table(ValType, Limits)
  Memory(Limits)
  Global(ValType, Bool) // valtype, mutable
}

///|
#derive(Eq, Debug)
pub(all) struct Import {
  module_name : String
  name : String
  desc : ImportDesc
}

///|
#derive(Eq, Debug)
pub(all) enum ExportKind {
  Func
  Table
  Memory
  Global
  Tag
}

///|
#derive(Eq, Debug)
pub(all) struct Export {
  name : String
  kind : ExportKind
  index : Int32
}

///|
#derive(Debug)
pub(all) struct GlobalDef {
  val_type : ValType
  is_mut : Bool
  init : Array[Instr]
}

///|
#derive(Debug)
pub(all) struct TableDef {
  elem_type : ValType
  limits : Limits
}

///|
#derive(Debug)
pub(all) enum ElemMode {
  Passive
  Active(Int32, Array[Instr]) // table_idx, offset_expr
  Declarative
}

///|
#derive(Debug)
pub(all) struct ElemSeg {
  mode : ElemMode
  elem_type : ValType
  func_indices : Array[Int32] // -1 for ref.null
}

///|
#derive(Debug)
pub(all) enum DataMode {
  Passive
  Active(Int32, Array[Instr]) // mem_idx, offset_expr
}

///|
#derive(Debug)
pub(all) struct DataSeg {
  mode : DataMode
  data : Bytes
}

///|
#derive(Eq, Debug)
pub(all) struct MemArg {
  align : Int32
  offset : Int32
}

///|
/// SIMD 整数 lane 命令の shape（S2）。
///
/// `I8x16S`/`I8x16U`（および `I16x8S`/`I16x8U`）の符号区別は
/// `extract_lane_s`/`extract_lane_u` にのみ意味を持つ。replace/splat/bitmask/
/// all_true では幅だけを使い、decode は `I8x16U`/`I16x8U` を正準として発行する
/// （IR も同じ規則）。extract の shape は `i8x16.extract_lane_s` 等の
/// wasm mnemonic と 1 対 1 で、他命令では S/U を区別しない。
#derive(Eq, Debug)
pub(all) enum LaneShape {
  I8x16S
  I8x16U
  I16x8S
  I16x8U
  I32x4
  I64x2
}

///|
/// SIMD S3b: 拡張 load の種別（widen load 6 命令）。
/// `v128.load8x8_s/u` / `v128.load16x4_s/u` / `v128.load32x2_s/u` に対応し、
/// 6 命令すべて 8 バイトを読んで 16 バイトの v128 へ拡張する。
#derive(Eq, Debug)
pub(all) enum ExtendKind {
  I8x8S
  I8x8U
  I16x4S
  I16x4U
  I32x2S
  I32x2U
}

///|
/// SIMD S3b: メモリ命令の lane 幅（8/16/32/64 bit）。
/// `v128.loadN_splat` / `v128.loadN_zero` / `v128.loadN_lane` /
/// `v128.storeN_lane` の幅を表す（zero は W32/W64 のみ decode される）。
#derive(Eq, Debug)
pub(all) enum LaneWidth {
  W8
  W16
  W32
  W64
}

///|
/// SIMD S4b: i8x16 単項演算の種別（`i8x16.abs` / `i8x16.neg` /
/// `i8x16.popcnt`）。入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I8x16UnOp {
  Abs
  Neg
  Popcnt
}

///|
/// SIMD S4b/S4d/S4e: ベクタ shift の種別（`shl` / `shr_s` / `shr_u`）。
/// lane 幅は variant（`I8x16Shift` / `I16x8Shift` / `I32x4Shift` /
/// `I64x2Shift`）が表す。シフト量は i32 で、Wasm 仕様どおり lane 幅でマスク
/// される（i8x16 は `count & 7`、i16x8 は `count & 15`、i32x4 は
/// `count & 31`、i64x2 は `count & 63`。core simd library の `i8x16_shl` /
/// `i16x8_shl` / `i32x4_shl` / `i64x2_shl` 等が実装内で行う）。
#derive(Eq, Debug)
pub(all) enum ShiftKind {
  Shl
  ShrS
  ShrU
}

///|
/// SIMD S4b: i8x16 二項整数演算の種別（`i8x16.add` 〜 `i8x16.avgr_u` の
/// 11 命令）。入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I8x16BinOp {
  Add
  AddSatS
  AddSatU
  Sub
  SubSatS
  SubSatU
  MinS
  MinU
  MaxS
  MaxU
  AvgrU
}

///|
/// SIMD S4d: i16x8 単項演算の種別（`i16x8.abs` / `i16x8.neg`）。
/// 入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I16x8UnOp {
  Abs
  Neg
}

///|
/// SIMD S4d: i16x8 二項整数演算の種別（`i16x8.q15mulr_sat_s` 〜
/// `i16x8.avgr_u` の 13 命令）。入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I16x8BinOp {
  Q15MulrSatS
  Add
  AddSatS
  AddSatU
  Sub
  SubSatS
  SubSatU
  Mul
  MinS
  MinU
  MaxS
  MaxU
  AvgrU
}

///|
/// SIMD S4e: i32x4 単項演算の種別（`i32x4.abs` / `i32x4.neg`）。
/// 入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I32x4UnOp {
  Abs
  Neg
}

///|
/// SIMD S4e: i32x4 二項整数演算の種別（`i32x4.add` 〜 `i32x4.max_u` の
/// 7 命令）。入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I32x4BinOp {
  Add
  Sub
  Mul
  MinS
  MinU
  MaxS
  MaxU
}

///|
/// SIMD S4e: i64x2 単項演算の種別（`i64x2.abs` / `i64x2.neg`）。
/// 入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I64x2UnOp {
  Abs
  Neg
}

///|
/// SIMD S4e: i64x2 二項整数演算の種別（`i64x2.add` / `i64x2.sub` /
/// `i64x2.mul` の 3 命令）。入力・出力とも v128。
#derive(Eq, Debug)
pub(all) enum I64x2BinOp {
  Add
  Sub
  Mul
}

///|
/// SIMD S4c: 整数比較の種別（i8x16/i16x8/i32x4 の 10 演算ずつ + i64x2 の
/// 符号付き 6 演算 = 36）。入力 2 つは v128、結果は v128 のマスク（lane
/// ごとに全ビット 1/0）。i64x2 は unsigned 比較を持たない。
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
/// SIMD S4f: narrow（飽和変換）の種別（4 命令）。入力 2 つは v128、結果は
/// v128。`i8x16.narrow_i16x8_s/u` と `i16x8.narrow_i32x4_s/u`。
/// 符号付き（S）は符号付きレンジへ、符号なし（U）は入力を符号付きとして
/// 0..最大値へ飽和する。
#derive(Eq, Debug)
pub(all) enum V128NarrowKind {
  I8x16I16x8S
  I8x16I16x8U
  I16x8I32x4S
  I16x8I32x4U
}

///|
/// SIMD S4f: extend（整数幅拡張）の種別（12 命令）。入力 1 つ・出力 1 つとも
/// v128。入力の下位（Low）または上位（High）半分の lane を符号拡張（S）/
/// ゼロ拡張（U）する。root に既存の `ExtendKind`（S3b widen load 用）が
/// あるため、衝突を避けて `V128ExtendKind` とする。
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
/// SIMD S4f: extmul（拡張乗算）の種別（12 命令）。入力 2 つ・出力 1 つとも
/// v128。2 入力の下位（Low）または上位（High）半分の lane を符号拡張（S）/
/// ゼロ拡張（U）してから乗算する。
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
/// SIMD S4f: extadd_pairwise（隣接ペアの拡張加算）の種別（4 命令）。入力 1 つ・
/// 出力 1 つとも v128。入力の隣接 2 lane を符号拡張（S）/ゼロ拡張（U）して
/// 加算し、幅を倍にした lane に配置する。
#derive(Eq, Debug)
pub(all) enum V128ExtAddKind {
  I16x8I8x16S
  I16x8I8x16U
  I32x4I16x8S
  I32x4I16x8U
}

///|
/// SIMD S5a: 浮動小数点ベクタ命令の shape（`f32x4` / `f64x2`）。
///
/// lane 数は f32x4 = 4、f64x2 = 2。splat / extract_lane / replace_lane /
/// 単項演算 / 二項演算のすべてで共有する。
#derive(Eq, Debug)
pub(all) enum V128FloatShape {
  F32x4
  F64x2
}

///|
/// SIMD S5a: f32x4 / f64x2 単項演算の種別（7 演算）。
/// abs / neg / sqrt と丸め（ceil / floor / trunc / nearest）。shape は
/// `V128FloatUn(V128FloatShape, FloatUnOp)` が持つ。
#derive(Eq, Debug)
pub(all) enum FloatUnOp {
  Abs
  Neg
  Sqrt
  Ceil
  Floor
  Trunc
  Nearest
}

///|
/// SIMD S5a: f32x4 / f64x2 二項演算の種別（8 演算）。
/// add / sub / mul / div / min / max / pmin / pmax。shape は
/// `V128FloatBin(V128FloatShape, FloatBinOp)` が持つ。
#derive(Eq, Debug)
pub(all) enum FloatBinOp {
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
/// SIMD S5b: f32x4 / f64x2 比較の演算子（6 演算）。
/// eq / ne / lt / gt / le / ge。shape は
/// `V128FloatCmp(V128FloatShape, FloatCmpOp)` が持つ。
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
/// SIMD S5b: 浮動小数点 SIMD の変換 10 命令の種別
/// （demote / promote 2、convert 4、trunc_sat 4）。
///
/// variant 名は wasm 命令の `形状.演算` をそのまま写す（mnemonic は
/// `instr_mnemonic` が 1 対 1 に対応させる）。入出力はとも v128。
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
#derive(Debug)
pub(all) enum Instr {
  // Control
  Unreachable
  Nop
  Block(BlockType, Array[Instr])
  Loop(BlockType, Array[Instr])
  If(BlockType, Array[Instr], Array[Instr])
  Br(Int32)
  BrIf(Int32)
  BrTable(Array[Int32], Int32)
  Return
  Call(Int32)
  CallIndirect(Int32, Int32) // type_idx, table_idx
  LegacyTry(BlockType, Array[Instr], Array[LegacyCatch], Int32?)
  Throw(Int32)
  Rethrow(Int32)

  // Reference
  RefNull(ValType)
  RefIsNull
  RefFunc(Int32)

  // Parametric
  Drop
  Select(Array[ValType]?)

  // Variable
  LocalGet(Int32)
  LocalSet(Int32)
  LocalTee(Int32)
  GlobalGet(Int32)
  GlobalSet(Int32)

  // Table
  TableGet(Int32)
  TableSet(Int32)
  TableInit(Int32, Int32) // elem_idx, table_idx
  ElemDrop(Int32)
  TableCopy(Int32, Int32) // dst, src
  TableGrow(Int32)
  TableSize(Int32)
  TableFill(Int32)

  // Memory
  I32Load(MemArg)
  I64Load(MemArg)
  F32Load(MemArg)
  F64Load(MemArg)
  I32Load8S(MemArg)
  I32Load8U(MemArg)
  I32Load16S(MemArg)
  I32Load16U(MemArg)
  I64Load8S(MemArg)
  I64Load8U(MemArg)
  I64Load16S(MemArg)
  I64Load16U(MemArg)
  I64Load32S(MemArg)
  I64Load32U(MemArg)
  I32Store(MemArg)
  I64Store(MemArg)
  F32Store(MemArg)
  F64Store(MemArg)
  I32Store8(MemArg)
  I32Store16(MemArg)
  I64Store8(MemArg)
  I64Store16(MemArg)
  I64Store32(MemArg)
  MemorySize(Int32)
  MemoryGrow(Int32)
  MemoryInit(Int32, Int32) // data_idx, mem_idx
  DataDrop(Int32)
  MemoryCopy(Int32, Int32) // dst, src
  MemoryFill(Int32)

  // Constants
  I32Const(Int32)
  I64Const(Int64)
  F32Const(Float)
  F64Const(Double)

  // i32 comparisons
  I32Eqz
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

  // i64 comparisons
  I64Eqz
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

  // f32 comparisons
  F32Eq
  F32Ne
  F32Lt
  F32Gt
  F32Le
  F32Ge

  // f64 comparisons
  F64Eq
  F64Ne
  F64Lt
  F64Gt
  F64Le
  F64Ge

  // i32 numeric
  I32Clz
  I32Ctz
  I32Popcnt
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

  // i64 numeric
  I64Clz
  I64Ctz
  I64Popcnt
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

  // f32 numeric
  F32Abs
  F32Neg
  F32Ceil
  F32Floor
  F32Trunc
  F32Nearest
  F32Sqrt
  F32Add
  F32Sub
  F32Mul
  F32Div
  F32Min
  F32Max
  F32Copysign

  // f64 numeric
  F64Abs
  F64Neg
  F64Ceil
  F64Floor
  F64Trunc
  F64Nearest
  F64Sqrt
  F64Add
  F64Sub
  F64Mul
  F64Div
  F64Min
  F64Max
  F64Copysign

  // Conversions
  I32WrapI64
  I32TruncF32S
  I32TruncF32U
  I32TruncF64S
  I32TruncF64U
  I64ExtendI32S
  I64ExtendI32U
  I64TruncF32S
  I64TruncF32U
  I64TruncF64S
  I64TruncF64U
  F32ConvertI32S
  F32ConvertI32U
  F32ConvertI64S
  F32ConvertI64U
  F32DemoteF64
  F64ConvertI32S
  F64ConvertI32U
  F64ConvertI64S
  F64ConvertI64U
  F64PromoteF32
  I32ReinterpretF32
  I64ReinterpretF64
  F32ReinterpretI32
  F64ReinterpretI64

  // Sign-extension (0xC0..0xC4)
  I32Extend8S
  I32Extend16S
  I64Extend8S
  I64Extend16S
  I64Extend32S

  // Saturating float-to-int (0xFC 0..7)
  I32TruncSatF32S
  I32TruncSatF32U
  I32TruncSatF64S
  I32TruncSatF64U
  I64TruncSatF32S
  I64TruncSatF32U
  I64TruncSatF64S
  I64TruncSatF64U

  // Threads / Atomics (0xFE)
  MemoryAtomicNotify(MemArg)
  MemoryAtomicWait32(MemArg)
  MemoryAtomicWait64(MemArg)
  AtomicFence
  I32AtomicLoad(MemArg)
  I64AtomicLoad(MemArg)
  I32AtomicLoad8U(MemArg)
  I32AtomicLoad16U(MemArg)
  I64AtomicLoad8U(MemArg)
  I64AtomicLoad16U(MemArg)
  I64AtomicLoad32U(MemArg)
  I32AtomicStore(MemArg)
  I64AtomicStore(MemArg)
  I32AtomicStore8(MemArg)
  I32AtomicStore16(MemArg)
  I64AtomicStore8(MemArg)
  I64AtomicStore16(MemArg)
  I64AtomicStore32(MemArg)
  I32AtomicRmwAdd(MemArg)
  I64AtomicRmwAdd(MemArg)
  I32AtomicRmw8AddU(MemArg)
  I32AtomicRmw16AddU(MemArg)
  I64AtomicRmw8AddU(MemArg)
  I64AtomicRmw16AddU(MemArg)
  I64AtomicRmw32AddU(MemArg)
  I32AtomicRmwSub(MemArg)
  I64AtomicRmwSub(MemArg)
  I32AtomicRmw8SubU(MemArg)
  I32AtomicRmw16SubU(MemArg)
  I64AtomicRmw8SubU(MemArg)
  I64AtomicRmw16SubU(MemArg)
  I64AtomicRmw32SubU(MemArg)
  I32AtomicRmwAnd(MemArg)
  I64AtomicRmwAnd(MemArg)
  I32AtomicRmw8AndU(MemArg)
  I32AtomicRmw16AndU(MemArg)
  I64AtomicRmw8AndU(MemArg)
  I64AtomicRmw16AndU(MemArg)
  I64AtomicRmw32AndU(MemArg)
  I32AtomicRmwOr(MemArg)
  I64AtomicRmwOr(MemArg)
  I32AtomicRmw8OrU(MemArg)
  I32AtomicRmw16OrU(MemArg)
  I64AtomicRmw8OrU(MemArg)
  I64AtomicRmw16OrU(MemArg)
  I64AtomicRmw32OrU(MemArg)
  I32AtomicRmwXor(MemArg)
  I64AtomicRmwXor(MemArg)
  I32AtomicRmw8XorU(MemArg)
  I32AtomicRmw16XorU(MemArg)
  I64AtomicRmw8XorU(MemArg)
  I64AtomicRmw16XorU(MemArg)
  I64AtomicRmw32XorU(MemArg)
  I32AtomicRmwXchg(MemArg)
  I64AtomicRmwXchg(MemArg)
  I32AtomicRmw8XchgU(MemArg)
  I32AtomicRmw16XchgU(MemArg)
  I64AtomicRmw8XchgU(MemArg)
  I64AtomicRmw16XchgU(MemArg)
  I64AtomicRmw32XchgU(MemArg)
  I32AtomicRmwCmpxchg(MemArg)
  I64AtomicRmwCmpxchg(MemArg)
  I32AtomicRmw8CmpxchgU(MemArg)
  I32AtomicRmw16CmpxchgU(MemArg)
  I64AtomicRmw8CmpxchgU(MemArg)
  I64AtomicRmw16CmpxchgU(MemArg)
  I64AtomicRmw32CmpxchgU(MemArg)

  // SIMD (0xFD)。S1 は最小縦断の 3 命令のみ（v128.const → v128.xor →
  // i32x4.extract_lane）。`V128Const` の 2 引数はリトルエンディアンの 2 ワードで、
  // w0 = 16 バイトの先頭 8 バイト、w1 = 後半 8 バイト（ビット保持）。
  V128Const(Int64, Int64)
  V128Xor

  // SIMD (0xFD) S2: 整数 lane 命令。lane 即値の範囲は shape ごとに
  // i8x16 0..15 / i16x8 0..7 / i32x4 0..3 / i64x2 0..1（decode で検査済み）。
  // extract の shape は wasm の `i8x16.extract_lane_s` 等と 1 対 1
  // （`i32x4.extract_lane` は `V128ExtractLane(I32x4, lane)`）。
  V128ExtractLane(LaneShape, Int32)
  V128ReplaceLane(LaneShape, Int32)
  V128Splat(LaneShape)
  V128Bitmask(LaneShape)
  V128AllTrue(LaneShape)
  V128AnyTrue

  // SIMD (0xFD) S3a: 16B メモリ load/store。memarg は基本 load/store と同じ
  // `MemArg`（align は log2 指数、offset は u32 ビット保持）。幅込みの境界
  // 検査と trap は SSA IR/lower が担う。
  V128Load(MemArg)
  V128Store(MemArg)

  // SIMD (0xFD) S3b: 残り 20 メモリ命令。memarg に加え、lane 系
  // （load/store lane）は 1 バイトの lane 即値を持つ（引数順は width, lane,
  // memarg）。lane 範囲は decode で検査済み（8→0..15 / 16→0..7 /
  // 32→0..3 / 64→0..1）。
  V128LoadExtend(ExtendKind, MemArg)
  V128LoadSplat(LaneWidth, MemArg)
  V128LoadZero(LaneWidth, MemArg)
  V128LoadLane(LaneWidth, Int32, MemArg)
  V128StoreLane(LaneWidth, Int32, MemArg)

  // SIMD (0xFD) S4a: v128 論理・bitselect・shuffle/swizzle（7 命令）。
  // `I8x16Shuffle` の 16 lane index は decode で 0..31 を検査済み。
  V128Not
  V128And
  V128AndNot
  V128Or
  V128Bitselect
  I8x16Shuffle(Array[Int32])
  I8x16Swizzle

  // SIMD (0xFD) S4b: i8x16 整数演算 17 命令（比較 10 命令は対象外）。
  // 単項 3（abs/neg/popcnt）、shift 3（shl/shr_s/shr_u）、二項 11
  // （add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/min_s/min_u/max_s/
  // max_u/avgr_u）。既存 variant は不変。
  I8x16Unary(I8x16UnOp)
  I8x16Shift(ShiftKind)
  I8x16Bin(I8x16BinOp)

  // SIMD (0xFD) S4c: 整数比較 36 命令。
  // i8x16（0x23-0x2C）/ i16x8（0x2D-0x36）/ i32x4（0x37-0x40）は
  // eq/ne/lt_s/lt_u/gt_s/gt_u/le_s/le_u/ge_s/ge_u の 10、i64x2（0xD6-0xDB）
  // は eq/ne/lt_s/gt_s/le_s/ge_s の符号付き 6。入力 v128, v128 ->
  // 結果は v128 のマスク。既存 variant は不変。
  V128Cmp(V128CmpKind)

  // SIMD (0xFD) S4d: i16x8 整数演算 18 命令（比較 10 命令は S4c で実装済み）。
  // 単項 2（abs/neg）、shift 3（shl/shr_s/shr_u。`ShiftKind` は S4b と共通で
  // lane 幅は variant が表す）、二項 13（q15mulr_sat_s / add / add_sat_s /
  // add_sat_u / sub / sub_sat_s / sub_sat_u / mul / min_s / min_u / max_s /
  // max_u / avgr_u）。既存 variant は不変。
  I16x8Unary(I16x8UnOp)
  I16x8Shift(ShiftKind)
  I16x8Bin(I16x8BinOp)

  // SIMD (0xFD) S4e: i32x4 / i64x2 整数演算 20 命令（比較は S4c で実装済み）。
  // i32x4 は単項 2（abs/neg）、shift 3（shl/shr_s/shr_u。`ShiftKind` は共通で
  // lane 幅は variant が表す）、二項 7（add/sub/mul/min_s/min_u/max_s/max_u）。
  // i64x2 は単項 2（abs/neg）、shift 3、二項 3（add/sub/mul。仕様上
  // min/max はない）。既存 variant は不変。
  I32x4Unary(I32x4UnOp)
  I32x4Shift(ShiftKind)
  I32x4Bin(I32x4BinOp)
  I64x2Unary(I64x2UnOp)
  I64x2Shift(ShiftKind)
  I64x2Bin(I64x2BinOp)

  // SIMD (0xFD) S4f: narrow / extend / extmul / extadd_pairwise / dot の
  // 33 命令（S4 の最後の整数 SIMD）。既存 variant は不変。
  // narrow（4）: i8x16.narrow_i16x8_s/u（0x65/0x66）、
  // i16x8.narrow_i32x4_s/u（0x85/0x86）。2 入力 v128 -> v128。
  // extend（12）: i16x8.extend_{low,high}_i8x16_{s,u}（0x87-0x8A）、
  // i32x4.extend_{low,high}_i16x8_{s,u}（0xA7-0xAA）、
  // i64x2.extend_{low,high}_i32x4_{s,u}（0xC7-0xCA）。1 入力 v128 -> v128。
  // extmul（12）: i16x8.extmul_{low,high}_i8x16_{s,u}（0x9C-0x9F）、
  // i32x4.extmul_{low,high}_i16x8_{s,u}（0xBC-0xBF）、
  // i64x2.extmul_{low,high}_i32x4_{s,u}（0xDC-0xDF）。2 入力 v128 -> v128。
  // extadd_pairwise（4）: i16x8.extadd_pairwise_i8x16_{s,u}（0x7C/0x7D）、
  // i32x4.extadd_pairwise_i16x8_{s,u}（0x7E/0x7F）。1 入力 v128 -> v128。
  // dot（1）: i32x4.dot_i16x8_s（0xBA）。2 入力 v128 -> v128。
  V128Narrow(V128NarrowKind)
  V128Extend(V128ExtendKind)
  V128ExtMul(V128ExtMulKind)
  V128ExtAddPairwise(V128ExtAddKind)
  V128DotI16x8S

  // SIMD (0xFD) S5a: f32x4 / f64x2 浮動小数点命令 36 命令（splat 2、lane 4、
  // 単項 14、二項 16）。既存の整数 SIMD variant は不変。lane 即値の範囲は
  // f32x4 0..3 / f64x2 0..1（decode で検査済み）。
  // splat: scalar（f32/f64）-> v128。
  V128SplatF(V128FloatShape)
  // extract: v128 -> scalar（f32/f64）。replace: (v128, scalar) -> v128。
  V128ExtractLaneF(V128FloatShape, Int32)
  V128ReplaceLaneF(V128FloatShape, Int32)
  // 単項（abs/neg/sqrt/ceil/floor/trunc/nearest）: v128 -> v128。
  V128FloatUn(V128FloatShape, FloatUnOp)
  // 二項（add/sub/mul/div/min/max/pmin/pmax）: v128, v128 -> v128。
  V128FloatBin(V128FloatShape, FloatBinOp)

  // SIMD (0xFD) S5b: 浮動小数点比較・変換 22 命令。既存 variant は不変。
  // 比較 12: f32x4.eq/ne/lt/gt/le/ge（0x41-0x46）、
  // f64x2.eq/ne/lt/gt/le/ge（0x47-0x4C）。2 入力 v128 -> v128（lane マスク）。
  V128FloatCmp(V128FloatShape, FloatCmpOp)
  // 変換 10: f32x4.demote_f64x2_zero（0x5E）、f64x2.promote_low_f32x4（0x5F）、
  // i32x4.trunc_sat_f32x4_s/u（0xF8/0xF9）、f32x4.convert_i32x4_s/u（0xFA/0xFB）、
  // i32x4.trunc_sat_f64x2_s_zero/u_zero（0xFC/0xFD）、
  // f64x2.convert_low_i32x4_s/u（0xFE/0xFF）。1 入力 v128 -> v128。
  V128Convert(V128ConvertKind)
}

///|
#derive(Debug)
pub(all) struct FuncBody {
  locals : Array[ValType] // non-parameter locals, flattened
  body : Array[Instr]
}

///|
pub(all) struct CustomSection {
  name : String
  data : Bytes
}

///|
#derive(Debug)
pub(all) struct LegacyCatch {
  tag : Int32?
  body : Array[Instr]
}

///|
pub(all) struct WasmModule {
  types : Array[FuncType]
  imports : Array[Import]
  func_type_indices : Array[Int32] // for defined functions only
  tables : Array[TableDef]
  memories : Array[Limits]
  globals : Array[GlobalDef]
  tags : Array[Int32] // defined exception tag type indices
  exports : Array[Export]
  start : Int32?
  elems : Array[ElemSeg]
  codes : Array[FuncBody]
  datas : Array[DataSeg]
  customs : Array[CustomSection]
  func_names : Map[Int32, String]
}

///|
#derive(Debug)
pub(all) suberror DecodeError {
  DecodeError(String)
}

///|
pub impl Show for DecodeError with fn output(self, logger) {
  match self {
    DecodeError(msg) => logger.write_string(msg)
  }
}

///|
#derive(Debug)
pub(all) suberror TranspileError {
  TranspileError(String)
}

///|
pub impl Show for TranspileError with fn output(self, logger) {
  match self {
    TranspileError(msg) => logger.write_string(msg)
  }
}
