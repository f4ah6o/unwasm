///|
/// 生成 MoonBit コードの型（契約 §7.1）。
///
/// Phase 1 で実際に lower されるのは `Int` / `Int64` / `Unit`。
/// Phase 4 で `Bool` を追加した（比較・eqz の結果型。i32 値へは
/// `@rt.b2i(...)` で変換する）。
/// `Float` / `Double` は Phase 2 以降の演算・リテラル整備に備えて型のみ定義する。
/// `Tuple` は複数値結果（契約 §8.1）の描画用。`Ref` 等は未定義（必要になった
/// Phase で追加する。文字列型・生テキスト型は追加しない）。
pub(all) enum MType {
  Unit
  Bool
  Int
  Int64
  Float
  Double
  // 128bit SIMD 値（MoonBit builtin `V128`）。S1 の lower は関数境界では
  // 生成しない（v128 の引数・戻り・local は S2 以降）。
  V128
  Tuple(Array[MType])
  // 参照型（table 要素・将来の参照 lower 用。Phase 3 の lower は生成しない）。
  // 描画は MoonBit の `Ref[T]` 表記に合わせる。
  Ref(MType)
  // SIMD S7b: メモリのデータ配列（`FixedArray[Byte]`）。v128 メモリ式を
  // 関数先頭で `_w2m_mem_data` に束縛する可変変数の型注釈にのみ使う。
  FixedArrayByte
}

///|
/// リテラル。演算を文字列で持たないため、定数は必ずこの型付きノードで表す。
/// - `MI32` / `MI64` は 10 進表記（i64 は `L` 接尾辞）で描画する。
/// - `MStr` は診断文字列（`abort` のメッセージ等）専用。演算コードを文字列で
///   合成する用途には使わない。
/// - `MUnit` は `()`。
/// - `MF32Bits` / `MF64Bits` は浮動小数点定数を **ビット** で保持する
///   （Phase 6。design §7.3）。描画は `Float::reinterpret_from_int(<bits>)` /
///   `(<bits>L).reinterpret_as_double()` のビット復元で行い、十進小数へ変換
///   しない（NaN payload・-0.0 を失わない）。`<bits>` は整数リテラルであり、
///   浮動小数点値の十進表記ではない。
pub(all) enum MLit {
  MI32(Int32)
  MI64(Int64)
  MStr(String)
  MUnit
  // wasm `f32.const` / `f64.const`。Int32/Int64 のビット列をそのまま保持する。
  MF32Bits(Int32)
  MF64Bits(Int64)
  // wasm `v128.const` の 16 バイトを、リトルエンディアンの 2 個の 64bit
  // ワード `(lo, hi)` でビット保持する。描画は `@simd.i32x4_const` の
  // 4 個の UInt32 lane へ分解する（16B をそのまま保持し、NaN payload 等も
  // 失わない）。
  V128Bits(Int64, Int64)
}

///|
/// 二項演算子。優先順位は `bin_prec` を唯一の情報源とする。
/// `Ne` は Select の条件（i32 を Bool へ変換する `x != 0`）のために追加した
/// （設計 §7.2 の `MBinOp` は演算子を列挙しない。比較演算はプリミティブな
/// MoonBit 演算子として 1 段低い優先順位で描画する）。
///
/// Phase 4 で算術・論理・シフトの演算子を追加した。`Div` / `Rem` は符号付きの
/// MoonBit 演算子（`/` / `%`）で、符号なし除算・剰余は lower が
/// `@rt.i32_div_u` 等の Runtime ヘルパを呼ぶ（オペランドの `Int`/`Int64` 型から
/// 符号なし演算を復元できないため、AST には符号なし除算ノードを置かない）。
///
/// `ShrU32` / `ShrU64` は wasm の論理右シフト 1 命令を 1 ノードで描画するための
/// 幅付きノードである。論理右シフトは「符号なし整数への再解釈 + シフト +
/// 再解釈」が必要で、MoonBit の `>>` 1 演算子では表せないため、i32/i64 で
/// 描画形が異なることを variant 名で明示する（下位ビットのマスクも含む）。
///
/// Phase 6 で float の二項命令を追加した。整数の `Add`/`Mul` 等は整数専用で
/// あり流用しない（型の取り違えを variant 名で防ぐ）。f32/f64 は MoonBit の
/// `Float`/`Double` で同じ中置演算子を使うが、lower の 1 対 1 対応と
/// 診断のために幅付き variant を持つ:
/// - `F32Add`/`F64Add` 等は Legacy `emit_bin` と同じ外側括弧付きの中置式
///   `(a + b)`（Legacy との式文字列一致のため。整数の最小括弧規則とは異なる）
/// - `F32Min`/`F32Max`/`F32Copysign` 等は `@rt.f32_*` 呼び出し（NaN・符号
///   付きゼロの wasm 意味論を持つヘルパ）
pub(all) enum MBinOp {
  Add
  Mul
  Sub
  Ne
  Div
  Rem
  And
  Or
  Xor
  Shl
  ShrS
  ShrU32
  ShrU64
  // Phase 6: f32 の二項演算
  F32Add
  F32Sub
  F32Mul
  F32Div
  F32Min
  F32Max
  F32Copysign
  // Phase 6: f64 の二項演算
  F64Add
  F64Sub
  F64Mul
  F64Div
  F64Min
  F64Max
  F64Copysign
  // v128 のビット XOR。MoonBit に v128 の中置演算子は無いため、Printer は
  // `@simd.v128_xor(l, r)` の関数呼び出しとして描画する（bin_body_str で
  // 個別に描画し、`bin_str` は使わない）。
  V128Xor
  // SIMD S4a: v128 のビット演算（and / andnot / or）。MoonBit の実 API 名は
  // `and` / `or` が予約語と衝突するため末尾アンダースコア付きの
  // `v128_and_` / `v128_or_` である（`v128_andnot` はアンダースコア無し）。
  // すべて `@simd.*` 呼び出しとして描画する（中置演算子は無い）。
  V128And
  V128AndNot
  V128Or
  // SIMD S4a: i8x16.swizzle（value, indices）。index は u8 lane で、
  // 16 以上は 0 を選ぶ（MoonBit simd ライブラリの仕様）。描画は
  // `@simd.i8x16_swizzle(value, indices)`。
  I8x16Swizzle
  // SIMD S4b: i8x16 の二項整数演算 11 命令（v128, v128 -> v128）。
  // 描画はすべて `@simd.i8x16_*` 呼び出し（実 API 名は variant 名の
  // 小文字表記と一致する）。飽和・符号なし・avgr_u は variant 名で区別する。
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
  // SIMD S4d: i16x8 の二項整数演算 13 命令（v128, v128 -> v128）。
  // 描画はすべて `@simd.i16x8_*` 呼び出し（実 API 名は variant 名の
  // 小文字表記と一致する）。q15mulr_sat_s は wasm の飽和丸め Q15 乗算、
  // mul は下位 16bit の wrap、add/sub は 2 の補数 wrap。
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
  // SIMD S4e: i32x4 の二項整数演算 7 命令（v128, v128 -> v128）。
  // 描画は `@simd.i32x4_*` 呼び出し。add/sub は 2 の補数 wrap、mul は
  // 下位 32bit の wrap、min/max は符号付き/符号なしで variant を分ける。
  I32x4Add
  I32x4Sub
  I32x4Mul
  I32x4MinS
  I32x4MinU
  I32x4MaxS
  I32x4MaxU
  // SIMD S4e: i64x2 の二項整数演算 3 命令（v128, v128 -> v128）。
  // 描画は `@simd.i64x2_*` 呼び出し。add/sub は 2 の補数 wrap、mul は
  // 下位 64bit の wrap。i64x2 には仕様上 min/max/sat はない。
  I64x2Add
  I64x2Sub
  I64x2Mul
}

///|
/// 単項演算（Phase 4）。SSI の `UnOp` と variant 名を一致させ、lower は
/// 1 対 1 で対応させる。描画は Legacy `emitter_func.mbt` の各命令 arm と同じ
/// 式形をとる:
/// - `Clz`/`Ctz`/`Popcnt`/`Extend8S` 等は `@rt.*` ヘルパ呼び出し
/// - `Eqz` は `x == 0` / `x == 0L`（Bool。i32 値へは `@rt.b2i` で変換）
/// - `Wrap`/`ExtendI32S` は `to_int()` / `to_int64()`、`ExtendI32U` は
///   `reinterpret_as_uint().to_uint64().reinterpret_as_int64()` の連鎖
///   （Legacy の `I32WrapI64` / `I64ExtendI32S` / `I64ExtendI32U` と同じ）。
///
/// Phase 6 の float 命令も Legacy `emitter_func.mbt` の各 arm と同じ式形で
/// 描画する（設計 §7.3）:
/// - abs/neg/nearest は `@rt.f32_*` / `@rt.f64_*`（ビット演算・ties-to-even）
/// - ceil/floor/trunc は f32 のみ `Float::from_double(@rt.f64_*(a.to_double()))`
///   （f64 は `@rt.f64_*` を直接呼ぶ）。wasm の «整数へ丸める» 意味論を rt が持つ。
/// - sqrt は `a.sqrt()`、promote/demote は `.to_double()` /
///   `Float::from_double(...)`、reinterpret はビット復元/再解釈。
/// - 整数→float の convert は `Float::from_int(a)` / `a.to_double()` /
///   `@rt.f32_convert_i64_u(a)` 等（u64→f32 の丸めは rt ヘルパ）。
/// - float→整数の trunc は `@rt.i32_trunc_f64_s(a.to_double())` 等
///   （NaN・範囲外は rt が明示 trap する。IR の may_trap を保つ）。
pub(all) enum MUnOp {
  I32Clz
  I32Ctz
  I32Popcnt
  I32Eqz
  I64Clz
  I64Ctz
  I64Popcnt
  I64Eqz
  I32WrapI64
  I32Extend8S
  I32Extend16S
  I64Extend8S
  I64Extend16S
  I64Extend32S
  I64ExtendI32S
  I64ExtendI32U
  // Phase 6: f32 の単項算術
  F32Abs
  F32Neg
  F32Ceil
  F32Floor
  F32Trunc
  F32Nearest
  F32Sqrt
  // Phase 6: f64 の単項算術
  F64Abs
  F64Neg
  F64Ceil
  F64Floor
  F64Trunc
  F64Nearest
  F64Sqrt
  // Phase 6: 整数 → float 変換（丸めは ties-to-even）
  F32ConvertI32S
  F32ConvertI32U
  F32ConvertI64S
  F32ConvertI64U
  F64ConvertI32S
  F64ConvertI32U
  F64ConvertI64S
  F64ConvertI64U
  // Phase 6: float → 整数の trunc 変換（NaN・範囲外は trap）
  I32TruncF32S
  I32TruncF32U
  I32TruncF64S
  I32TruncF64U
  I64TruncF32S
  I64TruncF32U
  I64TruncF64S
  I64TruncF64U
  // Phase 14: scalar trunc_sat（saturating、trap しない）
  I32TruncSatF32S
  I32TruncSatF32U
  I32TruncSatF64S
  I32TruncSatF64U
  I64TruncSatF32S
  I64TruncSatF32U
  I64TruncSatF64S
  I64TruncSatF64U
  // Phase 6: 幅変換（demote/promote）
  F32DemoteF64
  F64PromoteF32
  // Phase 6: ビット再解釈（幅不変）
  I32ReinterpretF32
  I64ReinterpretF64
  F32ReinterpretI32
  F64ReinterpretI64
  // SIMD S4a: v128.not。描画は `@simd.v128_not(a)`。
  V128Not
  // SIMD S4b: i8x16 の単項整数演算 3 命令（v128 -> v128）。
  // 描画は `@simd.i8x16_abs(a)` / `i8x16_neg(a)` / `i8x16_popcnt(a)`。
  I8x16Abs
  I8x16Neg
  I8x16Popcnt
  // SIMD S4d: i16x8 の単項整数演算 2 命令（v128 -> v128）。
  // 描画は `@simd.i16x8_abs(a)` / `i16x8_neg(a)`。wasm 仕様の abs/neg は
  // -32768 を 2 の補数 wrap で 0x8000 のまま返す（lane 幅を超える
  // 符号反転・絶対値は wrap する）。
  I16x8Abs
  I16x8Neg
  // SIMD S4e: i32x4 / i64x2 の単項整数演算 4 命令（v128 -> v128）。
  // 描画は `@simd.i32x4_abs(a)` 等。wasm 仕様の abs/neg は INT_MIN /
  // INT64_MIN を 2 の補数 wrap でそのまま返す。
  I32x4Abs
  I32x4Neg
  I64x2Abs
  I64x2Neg
}

///|
/// SIMD S4b/S4d/S4e: v128 シフト命令の種別（`shl` / `shr_s` / `shr_u`）。
/// シフトは (v128, i32) -> v128 で二項整数演算（v128, v128）とは
/// オペランド型が異なるため、`MBinOp` ではなく形状付き専用ノード
/// （`MExpr::SimdI8x16Shift` / `MExpr::SimdI16x8Shift` /
/// `MExpr::SimdI32x4Shift` / `MExpr::SimdI64x2Shift`）で持つ。
/// variant 名は root / @ssa の `ShiftKind` と一致する。
/// シフト量の mod は lane 幅ごとに MoonBit simd ライブラリの実装
/// （`i8x16_*` は `shift & 7`、`i16x8_*` は `shift & 15`、`i32x4_*` は
/// `shift & 31`、`i64x2_*` は `shift & 63`）が行うため、
/// 生成式では呼び出し側のマスクを付けず i32 値をそのまま第 2 引数へ渡す。
pub(all) enum MShiftKind {
  Shl
  ShrS
  ShrU
}

///|
/// 比較演算（Phase 4）。結果は Bool（`MType::Bool`）。i32 値が必要な lower は
/// `@rt.b2i(<cmp>)` で 0/1 に変換する（Legacy と同じ）。
///
/// variant 名は SSI の `CmpOp` と一致させ、幅と符号の区別を variant 名で持つ
/// （unsigned 比較の描画が `reinterpret_as_uint()` / `reinterpret_as_uint64()`
/// で異なるため、Printer は variant 名から幅を決める）。
///
/// Phase 6 で float 比較（eq/ne/lt/gt/le/ge）を追加した。MoonBit の
/// `Float`/`Double` の比較は IEEE 754 準拠（NaN との eq/lt/... は false、
/// ne は true）なので、Legacy と同じ `a < b` 形で描画し、i32 化は lower が
/// `@rt.b2i(...)` で行う。
pub(all) enum MCmpOp {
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
  // Phase 6: f32 比較
  F32Eq
  F32Ne
  F32Lt
  F32Gt
  F32Le
  F32Ge
  // Phase 6: f64 比較
  F64Eq
  F64Ne
  F64Lt
  F64Gt
  F64Le
  F64Ge
}

///|
/// SIMD S4c: v128 の整数比較 36 命令の種別。
///
/// 結果は Bool ではなく **V128 の lane マスク**（真なら lane の全ビット 1、
/// 偽なら 0）で、lane 幅は形状（i8x16 / i16x8 / i32x4 / i64x2）が決める。
/// そのためスカラー比較の `MCmpOp` とは別の型にする。
///
/// variant 名は「形状 + 比較演算子 + 符号」をそのまま持つ。`Eq` / `Ne` は
/// 符号なし・符号付きの区別が無いため形状 + 演算子だけ、`Lt`/`Gt`/`Le`/`Ge`
/// は `S` / `U` を付ける（wasm の `_s` / `_u` と一致）。i64x2 は wasm 仕様が
/// 符号付きの 6 命令（eq/ne/lt_s/gt_s/le_s/ge_s）だけを持つため、`U` 系の
/// variant は存在しない。
///
/// Printer は variant を実 API 名（`@simd.i8x16_eq` / `@simd.i16x8_lt_u` /
/// `@simd.i64x2_ge_s` 等、`tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に
/// 写す。文字列の合成で演算を組み立てない（`v128_cmp_api` が唯一の対応表）。
pub(all) enum MV128CmpKind {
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
  I64x2Eq
  I64x2Ne
  I64x2LtS
  I64x2GtS
  I64x2LeS
  I64x2GeS
}

///|
/// SIMD S4f: narrow 4 命令（i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u）の
/// 種別。2 入力（a, b: V128）の lane を 1 本へ詰める飽和変換で、a の lane が
/// 出力の下位半分、b の lane が上位半分に配置される（Wasm のスタック順
/// a → b の連結順）。
///
/// 飽和の符号解釈は Wasm 仕様どおり:
/// - `_s`: 入力 lane を **符号付き** と解釈し、出力幅の符号付き範囲
///   （i16→i8 は [-128, 127]、i32→i16 は [-32768, 32767]）へ飽和する。
/// - `_u`: 入力 lane を **符号付き** と解釈し、出力幅の符号なし範囲
///   （[0, 255] / [0, 65535]）へ飽和する。負の入力は 0、上限超過は最大値。
///   core simd の `narrow_i16_to_i8_u` / `narrow_i32_to_i16_u` は
///   `i16_signed` / `reinterpret_as_int` で入力を符号付きに解釈してから
///   `if signed < 0 { 0 } else if signed > 255 { 0xff } ...` としており、
///   Wasm 仕様の `i8x16.narrow_i16x8_u`（符号付き入力を 0..255 に飽和）と
///   一致する。core の 2 入力版 `i8x16_narrow_i16x8_s(value, other)` は
///   `i < 8` で `value` の lane i、`i >= 8` で `other` の lane i-8 を読むため、
///   生成形 `@simd.i8x16_narrow_i16x8_s(a, b)` の引数順 a → b は Wasm の
///   オペランド順と一致する。
///
/// Printer は variant を実 API 名（`@simd.i8x16_narrow_i16x8_s` 等、
/// `tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に写す
/// （`v128_narrow_api` が唯一の対応表）。
pub(all) enum MV128NarrowKind {
  I8x16I16x8S
  I8x16I16x8U
  I16x8I32x4S
  I16x8I32x4U
}

///|
/// SIMD S4f: extend 12 命令（i16x8/i32x4/i64x2 の extend_low/high_i*_s/u）の
/// 種別。入力 1 本（v: V128）の下位半分（low）または上位半分（high）の lane を
/// 1 段広い lane へ符号拡張（`_s`）またはゼロ拡張（`_u`）する。
/// 出力 lane 数は入力の半分（i16x8 は 8、i32x4 は 4、i64x2 は 2）。
/// 例: `I16x8LowI8x16S` は i8x16 の lane 0..7 を符号拡張して i16x8。
/// Printer は実 API 名（`@simd.i16x8_extend_low_i8x16_s` 等）へ 1 対 1 に写す
/// （`v128_extend_api` が唯一の対応表）。
pub(all) enum MV128ExtendKind {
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
/// SIMD S4f: extmul 12 命令（i16x8/i32x4/i64x2 の extmul_low/high_i*_s/u）の
/// 種別。2 入力（a, b: V128）の下位半分（low）または上位半分（high）の lane を
/// 広い幅へ拡張して乗算する。`_s` は符号拡張、`_u` はゼロ拡張で、結果 lane は
/// 入力 lane の 2 倍幅（i8→i16 / i16→i32 / i32→i64）。結果は 2 倍幅に収まる
/// ため Wasm 仕様どおり wrap しない（例: `-128 * -128 = 16384`、`255 * 255 =
/// 65025`、`-32768 * -32768 = 1073741824`、`0xFFFFFFFF * 0xFFFFFFFF =
/// 0xFFFFFFFE00000001`）。
/// Printer は実 API 名（`@simd.i16x8_extmul_low_i8x16_s` 等）へ 1 対 1 に写す
/// （`v128_extmul_api` が唯一の対応表）。
pub(all) enum MV128ExtMulKind {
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
/// SIMD S4f: extadd_pairwise 4 命令（i16x8.extadd_pairwise_i8x16_s/u、
/// i32x4.extadd_pairwise_i16x8_s/u）の種別。入力 1 本（v: V128）の隣接 2 lane
/// `(2i, 2i+1)` を 1 段広い幅へ拡張して加算し、出力 lane i を作る。
/// `_s` は符号拡張、`_u` はゼロ拡張。`_u` の和は 0..510（i8→i16）/
/// 0..131070（i16→i32）で、結果幅に収まる（wrap しない）。
/// `_s` の和は -256..254（i8→i16）/ -65536..65534（i16→i32）。
/// Printer は実 API 名（`@simd.i16x8_extadd_pairwise_i8x16_s` 等）へ 1 対 1 に
/// 写す（`v128_extadd_api` が唯一の対応表）。
pub(all) enum MV128ExtAddKind {
  I16x8I8x16S
  I16x8I8x16U
  I32x4I16x8S
  I32x4I16x8U
}

///|
/// SIMD S5a: 浮動小数点 SIMD の形状（f32x4 / f64x2）。
///
/// f32x4 は 32bit float lane 4 本（MoonBit の `Float`）、f64x2 は 64bit
/// float lane 2 本（MoonBit の `Double`）を持つ。splat / extract_lane /
/// replace_lane は lane 型が形状で決まる（スカラー型 F32 / F64 と lane 数
/// 4 / 2 は形状が一意に決める）ため、この 2 値の形状で区別する。
pub(all) enum MV128FloatShape {
  F32x4
  F64x2
}

///|
/// SIMD S5a: 浮動小数点 SIMD の単項演算 14 命令の種別
/// （abs / neg / sqrt / ceil / floor / trunc / nearest × 2 形状）。
///
/// variant 名は「形状 + 演算」をそのまま持ち、Printer は variant を実 API 名
/// （`@simd.f32x4_abs` / `@simd.f32x4_nearest` / `@simd.f64x2_sqrt` 等、
/// `tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に写す
/// （`v128_float_un_api` が唯一の対応表）。文字列の合成で演算を組み立てない。
///
/// 意味論は core simd library の実装（`~/.moon/lib/core/simd/simd_float.mbt`）
/// が Wasm 仕様と一致する:
/// - `abs`: 符号ビットを 0 にする（`-0` → `+0`、NaN は payload を保ったまま
///   符号を落とす `x.abs()`）。
/// - `neg`: 符号ビットを反転する（`+0` → `-0`、`x.neg` ではなく `-x`）。
/// - `sqrt`: `x.sqrt()`。`sqrt(-0) = -0`、負数は NaN、`-inf` は NaN。
/// - `ceil` / `floor` / `trunc`: それぞれ `x.ceil()` / `x.floor()` /
///   `x.trunc()`。`-0` を保存し、整数値はそのまま（NaN / ±inf もそのまま）。
/// - `nearest`: ties-to-even（core の `f32_nearest_even` / `f64_nearest_even`
///   は floor/ceil との距離比較で偶数側を選ぶ。±0 と非有限値はそのまま返す）。
///
/// すべて pure（may_trap=false、movable）で、未使用なら lower が式ごと落とす。
/// NaN・丸めのため定数畳み込み・代数簡約はしない。
pub(all) enum MV128FloatUnKind {
  F32x4Abs
  F32x4Neg
  F32x4Sqrt
  F32x4Ceil
  F32x4Floor
  F32x4Trunc
  F32x4Nearest
  F64x2Abs
  F64x2Neg
  F64x2Sqrt
  F64x2Ceil
  F64x2Floor
  F64x2Trunc
  F64x2Nearest
}

///|
/// SIMD S5a: 浮動小数点 SIMD の二項演算 16 命令の種別
/// （add / sub / mul / div / min / max / pmin / pmax × 2 形状）。
///
/// variant 名は「形状 + 演算」をそのまま持ち、Printer は variant を実 API 名
/// （`@simd.f32x4_add` / `@simd.f32x4_pmin` / `@simd.f64x2_pmax` 等、
/// `tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に写す
/// （`v128_float_bin_api` が唯一の対応表）。文字列の合成で演算を
/// 組み立てない。
///
/// 意味論は core simd library の実装（`~/.moon/lib/core/simd/simd_float.mbt`）
/// が Wasm 仕様と一致する:
/// - `add` / `sub` / `mul` / `div`: lane ごとの IEEE 754 算術。0 除算は trap
///   せず ±inf / NaN を返す（`x / y` 等を lane ごとに適用）。
/// - `min` / `max`: **NaN を伝播**する。どちらかの lane が NaN なら NaN
///   （先に NaN だったオペランドの値）を返す。符号付きゼロは
///   `min(-0, +0) = -0`、`max(-0, +0) = +0`（core の `f32_min` / `f32_max` は
///   `value == other` のときビット OR / AND で符号を決め、Wasm 仕様の
///   `min` / `max` と一致する）。
/// - `pmin` / `pmax`: 疑似 min/max。core の `f32_pmin(value, other)` は
///   `if other < value { other } else { value }`、`f32_pmax(value, other)` は
///   `if value < other { other } else { value }` で、Wasm 仕様の
///   `pmin(a, b) = b < a ? b : a`、`pmax(a, b) = a < b ? b : a` と一致する。
///   比較が偽になる NaN や ±0 の ties では **第 1 オペランド（a）が勝つ**。
///   これが `min` / `max` の NaN 伝播・±0 規則との挙動差になる。
///
/// すべて pure（may_trap=false、movable）で、未使用なら lower が式ごと落とす。
/// NaN・丸めのため定数畳み込み・代数簡約はしない。
pub(all) enum MV128FloatBinKind {
  F32x4Add
  F32x4Sub
  F32x4Mul
  F32x4Div
  F32x4Min
  F32x4Max
  F32x4Pmin
  F32x4Pmax
  F64x2Add
  F64x2Sub
  F64x2Mul
  F64x2Div
  F64x2Min
  F64x2Max
  F64x2Pmin
  F64x2Pmax
}

///|
/// SIMD S5b: 浮動小数点 SIMD の比較 12 命令の種別
/// （eq / ne / lt / gt / le / ge × f32x4 / f64x2）。
///
/// variant 名は「形状 + 演算子」をそのまま持ち、Printer は variant を実 API 名
/// （`@simd.f32x4_eq` / `@simd.f32x4_ne` / `@simd.f64x2_ge` 等、
/// `tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に写す
/// （`v128_float_cmp_api` が唯一の対応表）。文字列の合成で演算を組み立てない。
///
/// 意味論は core simd library の実装（`~/.moon/lib/core/simd/simd_float.mbt`）
/// が Wasm 仕様と一致する:
/// - 結果は V128 の lane マスク（比較が真なら lane の全ビット 1、偽なら
///   0）。`SimdCmp` の整数比較と同じく、Bool や i32 0/1 にはしない。
///   core の `f32x4_compare` / `f64x2_compare` は lane ごとに Bool を
///   `bool_to_u32_mask` / `bool_to_u64_mask` で全ビットマスクへ直す。
/// - NaN を含む lane は eq / lt / gt / le / ge がすべて偽、ne のみ真
///   （`x == y` / `x < y` 等の IEEE 754 比較をそのまま使う）。
/// - `-0` と `+0` は eq / le / ge で真（IEEE 754 の数値比較で符号を区別
///   しない）。
/// - lt / gt / le / ge は IEEE 754 の大小順序（NaN は偽）。
///
/// すべて pure（may_trap=false、movable）で、未使用なら lower が式ごと落とす。
/// NaN・±0 のため定数畳み込み・代数簡約はしない。
pub(all) enum MV128FloatCmpKind {
  F32x4Eq
  F32x4Ne
  F32x4Lt
  F32x4Gt
  F32x4Le
  F32x4Ge
  F64x2Eq
  F64x2Ne
  F64x2Lt
  F64x2Gt
  F64x2Le
  F64x2Ge
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換 10 命令の種別。
///
/// variant 名は wasm 命令の `形状.演算` をそのまま持ち、Printer は variant を
/// 実 API 名（`@simd.f32x4_demote_f64x2_zero` /
/// `@simd.i32x4_trunc_sat_f32x4_s` / `@simd.f64x2_convert_low_i32x4_u` 等、
/// `tools/simd_spec/moonbit_api.tsv` が正）へ 1 対 1 に写す
/// （`v128_float_convert_api` が唯一の対応表）。文字列の合成で演算を
/// 組み立てない。
///
/// 意味論は core simd library の実装（`~/.moon/lib/core/simd/simd_float.mbt`）
/// が Wasm 仕様と一致する:
/// - `F32x4DemoteF64x2Zero`（f32x4.demote_f64x2_zero）: 下位 2 つの f64 lane を
///   f32 へ round-to-nearest-even で丸め（`@float.Float::from_double`）、上位
///   2 lane は 0。オーバーフローは ±inf、subnormal は f32 の subnormal へ
///   丸められる。NaN は NaN のまま（ペイロードは core / target の intrinsic
///   依存で、wasm 仕様は任意の NaN を許容）。
/// - `F64x2PromoteLowF32x4`（f64x2.promote_low_f32x4）: 下位 2 つの f32 lane を
///   f64 へ正確に拡張（`x.to_double()`）。NaN は NaN のまま（符号・ペイロード
///   は target 依存だが NaN 性は保つ）。上位 2 lane は破棄。
/// - `I32x4TruncSatF32x4S` / `I32x4TruncSatF32x4U`
///   （i32x4.trunc_sat_f32x4_s / _u）と
///   `I32x4TruncSatF64x2SZero` / `I32x4TruncSatF64x2UZero`
///   （i32x4.trunc_sat_f64x2_s_zero / _u_zero）: 飽和切り捨て（trap なし）。
///   core は `f32_trunc_sat_s` / `f32_trunc_sat_u` / `f64_trunc_sat_s` /
///   `f64_trunc_sat_u` で、NaN → 0、+inf → 対応最大（s は 0x7FFFFFFF、
///   u は 0xFFFFFFFF）、-inf → 対応最小（s は 0x80000000、u は 0）、範囲外の
///   有限値は飽和、`_u` は負の有限値 → 0、小数は 0 方向へ切り捨てる。
///   f64x2 系は下位 2 lane を変換し、上位 2 lane は 0（`i32x4_const(..., 0,
///   0)`）。
/// - `F32x4ConvertI32x4S` / `F32x4ConvertI32x4U`
///   （f32x4.convert_i32x4_s / _u）: i32 lane 4 本を符号付き / 符号無しとして
///   f32 へ丸める（ties-to-even。core は `Float::from_int` / `Float::from_uint`）。
/// - `F64x2ConvertLowI32x4S` / `F64x2ConvertLowI32x4U`
///   （f64x2.convert_low_i32x4_s / _u）: 下位 2 つの i32 lane を符号付き /
///   符号無しとして f64 へ正確に変換（core は `.to_double()`）。上位 2 lane は
///   破棄。
///
/// すべて pure（may_trap=false、movable）で、未使用なら lower が式ごと落とす。
/// NaN・丸め・飽和のため定数畳み込み・代数簡約はしない。
pub(all) enum MV128FloatConvertKind {
  F32x4DemoteF64x2Zero
  F64x2PromoteLowF32x4
  I32x4TruncSatF32x4S
  I32x4TruncSatF32x4U
  I32x4TruncSatF64x2SZero
  I32x4TruncSatF64x2UZero
  F32x4ConvertI32x4S
  F32x4ConvertI32x4U
  F64x2ConvertLowI32x4S
  F64x2ConvertLowI32x4U
}

///|
/// SIMD の整数 lane 幅（S2）。`replace_lane` / `splat` / `bitmask` /
/// `all_true` は signed/unsigned の区別が無いため、この幅だけで形状を持つ。
/// extract の signed/unsigned は `MLaneExtractKind` で区別する。
pub(all) enum MLaneKind {
  I8x16
  I16x8
  I32x4
  I64x2
}

///|
/// `extract_lane` の形状（幅 + 符号扱い）。wasm は同じ幅に
/// `i8x16.extract_lane_s` / `i8x16.extract_lane_u` の 2 命令を持つため、
/// 幅と符号を別の variant で持つ（文字列で符号を切り替えない）。
/// `I32x4` / `I64x2` は符号無しの 1 命令だけなので variant も 1 個。
pub(all) enum MLaneExtractKind {
  I8x16S
  I8x16U
  I16x8S
  I16x8U
  I32x4
  I64x2
}

///|
/// メモリアクセスのアドレス式モード（Phase 10）。
///
/// - `AddrMemAddr`: 従来どおり `@rt.mem_addr(addr, offset)` を経由する。
/// - `AddrDirect`: 実効アドレスを `addr`（offset=0）または `addr + offset`
///   （offset>0、`@rt.mem_addr` が trap しないと証明済み）として直接描画する。
pub(all) enum MMemAddrMode {
  AddrMemAddr
  AddrDirect
}

///|
/// メモリアクセスの境界検査モード（Phase 10）。
///
/// - `AccessChecked`: 従来どおり checked wrapper / `check_v128` / `check_bytes`。
/// - `AccessUnchecked`: BCE 証明済みで検査を省略し、`*_unchecked` または
///   `@simd.*` に実効アドレスを直接渡す。
pub(all) enum MMemCheckMode {
  AccessChecked
  AccessUnchecked
}

///|
/// メモリアクセスの即値（Phase 7-memory-1 / Phase 10）。
///
/// - `offset` は wasm の u32 オフセットの**ビット**を `Int32` で保持する
///   （0xFFFFFFFF は `-1`）。Printer は Legacy `emitter_func.mbt` の
///   `@rt.mem_addr(base, offset)` と同じく符号付き `Int` の十進リテラルと
///   して描画し、`mem_addr` 側が `reinterpret_as_uint()` で u32 へ戻す。
/// - `align` は decode 時の妥当性検査専用で実行時効果を持たない
///   （非アトミックの非アラインは trap しない）。Printer は描画しない。
///   AST には lower の情報落ちを避けるため保持する。
/// - `addr_mode` / `check_mode` は Phase 10 のアドレス簡約・BCE の結果。
///   既定は従来の `AddrMemAddr` / `AccessChecked`（生成形は Phase 7 と同一）。
pub(all) struct MMemArg {
  align : Int32
  offset : Int32
  addr_mode : MMemAddrMode
  check_mode : MMemCheckMode
}

///|
/// 基本 load 27 命令の形状（Phase 7-memory-1 の 14 + SIMD S3a の 1 +
/// SIMD S3b の 12）。結果型・符号・アクセス幅を variant 名で持つ
/// （メソッド名の文字列合成はしない）。
///
/// - `I32` / `I64` / `F32` / `F64`: フル幅 load。結果は `Int` / `Int64` /
///   `Float` / `Double`。
/// - `I32S8` 等: `i32.load8_s` / `i32.load16_u` 等。結果は `Int`。
/// - `I64S8` 等: `i64.load8_s` / `i64.load32_u` 等。結果は `Int64`。
/// - `V128`（SIMD S3a）: `v128.load`。結果は `V128`、アクセス幅は 16B。
///   Printer は `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(...))` として
///   描画する（境界検査は 16B 幅込みで rt の `Memory::check_v128` が行う）。
/// - `V128Load8x8S` 等（SIMD S3b）: `v128.load8x8_s` / `v128.load8x8_u` /
///   `v128.load16x4_s` / `v128.load16x4_u` / `v128.load32x2_s` /
///   `v128.load32x2_u`。結果は `V128`、アクセス幅は 6 命令すべて 8B。
///   符号拡張の有無は variant 名（`S` / `U`）で持つ。
/// - `V128Load8Splat` 等（SIMD S3b）: `v128.load{8,16,32,64}_splat`。結果は
///   `V128`、アクセス幅は 1/2/4/8B。
/// - `V128Load32Zero` / `V128Load64Zero`（SIMD S3b）: `v128.load32_zero` /
///   `v128.load64_zero`。結果は `V128`、アクセス幅は 4/8B。
///   SIMD S3b の 12 命令は Printer が
///   `@simd.<api>(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>))`
///   として描画する（境界検査は幅込みで rt の `Memory::check_bytes` が行う）。
pub(all) enum MMemLoadKind {
  I32
  I64
  F32
  F64
  I32S8
  I32U8
  I32S16
  I32U16
  I64S8
  I64U8
  I64S16
  I64U16
  I64S32
  I64U32
  V128
  // SIMD S3b: 拡張 load（8B を lane 幅へ拡張。符号は S/U で区別）。
  V128Load8x8S
  V128Load8x8U
  V128Load16x4S
  V128Load16x4U
  V128Load32x2S
  V128Load32x2U
  // SIMD S3b: splat load。
  V128Load8Splat
  V128Load16Splat
  V128Load32Splat
  V128Load64Splat
  // SIMD S3b: zero load（下位 lane のみ読み、上位をゼロにする）。
  V128Load32Zero
  V128Load64Zero
}

///|
/// 基本 store 10 命令の形状（Phase 7-memory-1 の 9 + SIMD S3a の 1）。
/// 値の型と書き込み幅を variant 名で持つ。
///
/// - `I32` / `I64` / `F32` / `F64`: フル幅 store。
/// - `I32_8` / `I32_16`: `i32.store8` / `i32.store16`。値は `Int`。
/// - `I64_8` / `I64_16` / `I64_32`: `i64.store8` / `i64.store16` /
///   `i64.store32`。値は `Int64` で、Printer が Legacy と同じ
///   `.to_int()`（下位 32bit の truncate）を付ける。
/// - `V128`（SIMD S3a）: `v128.store`。値は `V128`、書き込み幅は 16B。
///   Printer は
///   `@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(...), value)` として
///   描画する（境界検査は 16B 幅込みで rt の `Memory::check_v128` が行う）。
pub(all) enum MMemStoreKind {
  I32
  I64
  F32
  F64
  I32_8
  I32_16
  I64_8
  I64_16
  I64_32
  V128
}

///|
/// SIMD S3b: メモリ lane load / lane store の lane 幅（`v128.load8_lane` /
/// `v128.store8_lane` 等）。幅を variant で保持し、アクセス幅（1/2/4/8B）と
/// lane 範囲（16/8/4/2 個）は Printer が variant から導く。lane 即値は
/// `MemLoadLane` / `MemStoreLane` の `Int32` フィールドに保持する。
pub(all) enum MMemLaneKind {
  Lane8
  Lane16
  Lane32
  Lane64
}

///|
/// 式。演算は構造化ノードのみで表現する（`Raw(String)` 等の文字列式は禁止）。
///
/// - Phase 1: `Lit` / `Var` / `Bin` / `Abort`。
/// - Phase 2a: `Call`（除算 Runtime ヘルパ）と `If`（値返し if。Select）。
/// - Phase 3: `Tuple`（多値 return）/`Field`/`Index`/`Break`/`Continue`。
///   `Break`/`Continue` のラベル名は `~` を付けない基底名で保持し、Printer が
///   MoonBit のラベル参照 `break <lbl>~` / `continue <lbl>~` へ描画する。
///   これらは文位置専用（式の子としては描画できない）。
///   `MethodCall` は将来のメソッド呼び出し用（Printer は実装済み。lower は未使用）。
/// - Phase 4: `Un`（計数・eqz・幅変換・符号拡張）と `Cmp`（比較。結果は Bool）。
///   比較結果を i32 0/1 として使う lower は `@rt.b2i(...)` 呼び出しで包む。
/// - SIMD S1/S2: `SimdExtract` / `SimdReplace` / `SimdSplat` / `SimdBitmask` /
///   `SimdAllTrue` / `SimdAnyTrue`。形状は `MLaneKind` / `MLaneExtractKind`、
///   lane 即値は `Int32` で保持し、`@simd.*` 呼び出しとして描画する。
/// - Phase 7-memory-1: `MemLoad` / `MemStore`。アドレス式と即値 `MMemArg` を
///   構造で保持し、`rt.mem.*(@rt.mem_addr(addr, offset))` として描画する
///   （`mem` は関数引数 `rt : @rt.Runtime` のフィールド、`mem_addr` は
///   `@rt` パッケージの自由関数。Legacy `emit_mem_load` と同じ形）。
///   store はアドレス → 値の順（Wasm のスタック順）に引数を並べる。
/// - Phase 7-call: 同一モジュール内の定義関数への直接呼び出しは、既存の
///   `Call` / `Field` / `Index` / `Var` を組み合わせて
///   `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)` として描画する
///   （callee が `Var` 以外のとき Printer が括弧で包む）。新しい variant は
///   追加しない。
pub(all) enum MExpr {
  Lit(MLit)
  Var(String)
  Bin(MBinOp, MExpr, MExpr)
  Un(MUnOp, MExpr)
  Cmp(MCmpOp, MExpr, MExpr)
  Abort(MExpr)
  // 自由関数呼び出し: callee, args（@rt.* / 同一パッケージ関数 / Runtime の
  // 関数テーブル要素）。Phase 7-call の直接呼び出しと Phase 7-indirect の
  // 間接呼び出し（`rt.fn_sig_<sig_id>[<slot>]`）は callee が `Var` 以外に
  // なるため、Printer が callee を括弧で包む（例: `(rt.fn_sig_0[1])(rt, p_0)`）。
  Call(MExpr, Array[MExpr])
  If(MExpr, MExpr, MExpr) // 値返し if: 条件, then, else
  MethodCall(MExpr, String, Array[MExpr]) // レシーバ, メソッド名, 引数
  Tuple(Array[MExpr]) // 多値（2 個以上）。0 個は `()`、1 個は描画不可
  Field(MExpr, String) // フィールド参照
  Index(MExpr, MExpr) // 配列・メモリアクセス
  Break(String, MExpr?) // ラベル付き break。値返しは Wasm の多値ブロック結果用
  Continue(String) // ラベル付き continue
  // SIMD S2: 整数 lane 命令。形状と lane 即値を構造で保持し、文字列演算の
  // 組み立ては行わない。
  //
  // extract: 入力 v128 と lane 即値を保持する。描画は
  // `@simd.i8x16_extract_lane_s(v, lane).reinterpret_as_int()` 等で、
  // ライブラリの `UInt32`（i64x2 は `UInt64`）戻り値を i32/i64 の
  // ビット表現へ再解釈する。
  SimdExtract(MLaneExtractKind, MExpr, Int32)
  // replace: v128 とスカラー（i32/i64）と lane 即値。描画は
  // `@simd.i8x16_replace_lane(v, x.reinterpret_as_uint(), lane)` 等。
  SimdReplace(MLaneKind, MExpr, MExpr, Int32)
  // splat: スカラー（i32/i64）を全 lane へ複製する。描画は
  // `@simd.i8x16_splat(x.to_byte())` / i32x4 は `.reinterpret_as_uint()` 等。
  SimdSplat(MLaneKind, MExpr)
  // bitmask: 各 lane の MSB を集約した i32 を返す。描画は
  // `@simd.i8x16_bitmask(v)`（戻り値 Int32 = Int をそのまま使う）。
  SimdBitmask(MLaneKind, MExpr)
  // all_true: 全 lane 非ゼロ。結果は Bool で、i32 化は lower が
  // 既存の `@rt.b2i(...)` 経路で行う（`eqz` / `Cmp` と同じ）。
  SimdAllTrue(MLaneKind, MExpr)
  // v128.any_true: いずれかのビットが非ゼロ。結果は Bool（all_true と同じ）。
  SimdAnyTrue(MExpr)
  // SIMD S4a: v128.bitselect(a, b, mask)。Wasm のスタック順（a, b, mask）を
  // そのまま構造で保持し、描画は `@simd.v128_bitselect(a, b, mask)`。
  // ライブラリの意味は `(a & mask) | (b & ~mask)` で、Wasm の
  // `v128.bitselect` の `(v1 & c) | (v2 & ~c)` と一致する。
  SimdBitselect(MExpr, MExpr, MExpr)
  // SIMD S4a: i8x16.shuffle(a, b, lanes[16])。lanes は 0..31 の 16 個の
  // 即値で、0..15 は a、16..31 は b の lane を選ぶ。描画は
  // `@simd.i8x16_shuffle(a, b, i0, ..., i15)`（16 個の Int32 引数）。
  SimdShuffle(Array[Int32], MExpr, MExpr)
  // SIMD S4b: i8x16 のシフト 3 命令（vec: V128, shift: i32 -> V128）。
  // Wasm のスタック順（vec, shift。shift が上）をそのまま構造で保持し、
  // 描画は `@simd.i8x16_shl(vec, shift)` / `i8x16_shr_s` / `i8x16_shr_u`。
  // シフト量は i32 のビット表現（MoonBit `Int`）のまま渡し、mod 8 の
  // マスクはライブラリ側（`i8x16_shl` 等の実装内 `shift & 7`）に任せる。
  SimdI8x16Shift(MShiftKind, MExpr, MExpr)
  // SIMD S4d: i16x8 のシフト 3 命令（vec: V128, shift: i32 -> V128）。
  // 形状をノードで持つ（既存の i8x16 用 `SimdI8x16Shift` は不変）。
  // Wasm のスタック順（vec, shift。shift が上）をそのまま構造で保持し、
  // 描画は `@simd.i16x8_shl(vec, shift)` / `i16x8_shr_s` / `i16x8_shr_u`。
  // シフト量は i32 のビット表現（MoonBit `Int`）のまま渡し、mod 16 の
  // マスクはライブラリ側（`i16x8_shl` 等の実装内 `shift & 15`）に任せる。
  SimdI16x8Shift(MShiftKind, MExpr, MExpr)
  // SIMD S4e: i32x4 のシフト 3 命令（vec: V128, shift: i32 -> V128）。
  // 形状をノードで持つ。描画は `@simd.i32x4_shl(vec, shift)` /
  // `i32x4_shr_s` / `i32x4_shr_u`。Wasm のスタック順（vec, shift）をその
  // まま保持し、mod 32 のマスクはライブラリ側（`i32x4_shl` 等の実装内
  // `shift & 31`）に任せる。
  SimdI32x4Shift(MShiftKind, MExpr, MExpr)
  // SIMD S4e: i64x2 のシフト 3 命令（vec: V128, shift: i32 -> V128）。
  // 描画は `@simd.i64x2_shl(vec, shift)` / `i64x2_shr_s` / `i64x2_shr_u`。
  // mod 64 のマスクはライブラリ側（実装内 `shift & 63`）に任せる。
  SimdI64x2Shift(MShiftKind, MExpr, MExpr)
  // SIMD S4c: v128 の整数比較 36 命令（a: V128, b: V128 -> V128）。
  // Wasm のスタック順（a が下、b が上）をそのまま a → b の順で保持し、
  // 描画は `@simd.<api>(a, b)`。結果は V128 の lane マスクであり、Bool や
  // i32 への変換（`@rt.b2i` 等）は付けない。比較は非結合の呼び出し形なので
  // 引数は `expr_str(a, 0, false)` / `expr_str(b, 0, false)` で描画する。
  SimdCmp(MV128CmpKind, MExpr, MExpr)
  // SIMD S4f: narrow 4 命令（a, b: V128 -> V128）。a の lane が出力の下位
  // 半分、b の lane が上位半分。飽和の符号解釈は `MV128NarrowKind` を参照。
  // 描画は `@simd.i8x16_narrow_i16x8_s(a, b)` 等の 2 引数呼び出しで、
  // 引数は Wasm のスタック順 a → b のまま評価する。
  SimdNarrow(MV128NarrowKind, MExpr, MExpr)
  // SIMD S4f: extend 12 命令（v: V128 -> V128）。入力 1 本の下位/上位半分の
  // lane を符号/ゼロ拡張する。描画は
  // `@simd.i16x8_extend_low_i8x16_s(v)` 等の 1 引数呼び出し。
  SimdExtend(MV128ExtendKind, MExpr)
  // SIMD S4f: extmul 12 命令（a, b: V128 -> V128）。2 入力の下位/上位半分
  // どうしを拡張して乗算する。描画は
  // `@simd.i16x8_extmul_low_i8x16_s(a, b)` 等の 2 引数呼び出し。
  SimdExtMul(MV128ExtMulKind, MExpr, MExpr)
  // SIMD S4f: extadd_pairwise 4 命令（v: V128 -> V128）。隣接 2 lane を拡張
  // して加算する。描画は
  // `@simd.i16x8_extadd_pairwise_i8x16_s(v)` 等の 1 引数呼び出し。
  SimdExtAddPairwise(MV128ExtAddKind, MExpr)
  // SIMD S4f: i32x4.dot_i16x8_s(a, b)（1 命令、a, b: V128 -> V128）。
  // i16 lane の隣接ペア積和を i32 lane へ入れる（飽和なし、2 の補数 wrap）。
  // 描画は `@simd.i32x4_dot_i16x8_s(a, b)` の 2 引数呼び出し。
  SimdDot(MExpr, MExpr)
  // SIMD S5a: 浮動小数点 SIMD の splat（1 命令 × 2 形状）。
  // スカラー（F32 は `Float`、F64 は `Double`）を全 lane へ複製する。
  // 描画は `@simd.f32x4_splat(x)` / `@simd.f64x2_splat(x)` の 1 引数
  // 呼び出し。整数 splat の `SimdSplat` とはスカラー型も変換も異なる
  // （浮動小数点 splat は値を再解釈・切り詰めせずそのまま渡す）ため別ノード。
  SimdFloatSplat(MV128FloatShape, MExpr)
  // SIMD S5a: 浮動小数点 SIMD の extract_lane（2 命令）。
  // 入力 v128 と lane 即値を保持し、描画は
  // `@simd.f32x4_extract_lane(v, lane)` / `@simd.f64x2_extract_lane(v, lane)`。
  // 戻り値は `@float.Float`（MoonBit `Float`）/ `Double` そのもので、
  // 整数 lane の extract と違い `.reinterpret_as_int()` 等の再解釈は付けない。
  SimdFloatExtractLane(MV128FloatShape, MExpr, Int32)
  // SIMD S5a: 浮動小数点 SIMD の replace_lane（2 命令）。
  // 子は (v128, スカラー, lane 即値) の順に保持する。実 API は
  // `(value, replacement, lane)` の順で、Wasm のスタック順（value が下、
  // replacement が上）と同じ v → x → lane の順に描画する:
  // `@simd.f32x4_replace_lane(v, x, lane)` / `f64x2_replace_lane(v, x, lane)`。
  SimdFloatReplaceLane(MV128FloatShape, MExpr, MExpr, Int32)
  // SIMD S5a: 浮動小数点 SIMD の単項演算 14 命令
  // （abs / neg / sqrt / ceil / floor / trunc / nearest）。
  // 描画は `@simd.f32x4_abs(v)` 等の 1 引数呼び出し。
  // 意味論の詳細（nearest の ties-to-even、abs/neg の符号）は
  // `MV128FloatUnKind` の doc を参照。
  SimdFloatUn(MV128FloatUnKind, MExpr)
  // SIMD S5a: 浮動小数点 SIMD の二項演算 16 命令
  // （add / sub / mul / div / min / max / pmin / pmax）。
  // 描画は `@simd.f32x4_add(a, b)` 等の 2 引数呼び出しで、引数は Wasm の
  // スタック順 a → b。min/max の NaN 伝播と pmin/pmax の擬似 min/max の
  // 挙動差は `MV128FloatBinKind` の doc を参照。
  SimdFloatBin(MV128FloatBinKind, MExpr, MExpr)
  // SIMD S5b: 浮動小数点 SIMD の比較 12 命令（a, b: V128 -> V128）。
  // 結果は V128 の lane マスク（全ビット 1 / 0）で、Bool や int 化はしない。
  // 描画は `@simd.f32x4_eq(a, b)` / `@simd.f64x2_ge(a, b)` 等の 2 引数
  // 呼び出し（Wasm のスタック順 a → b）。NaN / ±0 の意味論は
  // `MV128FloatCmpKind` の doc を参照。
  SimdFloatCmp(MV128FloatCmpKind, MExpr, MExpr)
  // SIMD S5b: 浮動小数点 SIMD の変換 10 命令（v: V128 -> V128）。
  // 結果は変換後の V128（比較のような Bool / int 化はしない）。
  // 描画は `@simd.f32x4_demote_f64x2_zero(v)` /
  // `@simd.i32x4_trunc_sat_f32x4_s(v)` 等の 1 引数呼び出し。飽和・丸め・
  // ゼロ拡張の意味論は `MV128FloatConvertKind` の doc を参照。
  SimdFloatConvert(MV128FloatConvertKind, MExpr)
  // Phase 7-memory-1: 基本 load。形状・即値・アドレス式を保持し、
  // `rt.mem.load_*(@rt.mem_addr(addr, offset))` として描画する。
  MemLoad(MMemLoadKind, MMemArg, MExpr)
  // Phase 7-memory-1: 基本 store。形状・即値・アドレス式・値式を保持し、
  // `rt.mem.store_*(@rt.mem_addr(addr, offset), val)` として描画する
  // （アドレス → 値の順。sub-width の i64 は Legacy と同じ `.to_int()`）。
  MemStore(MMemStoreKind, MMemArg, MExpr, MExpr)
  // SIMD S3b: lane load。形状・即値・lane 即値・アドレス式・ベクタ式を保持し、
  // `@simd.v128_load<幅>_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr,
  // offset), <幅>B), vec, lane)` として描画する。実 API の引数順は
  // bytes → offset → value → lane で、生成式は addr → vec → lane の順に
  // 評価される（lane は即値）。
  MemLoadLane(MMemLaneKind, MMemArg, Int32, MExpr, MExpr)
  // SIMD S3b: lane store。形状・即値・lane 即値・アドレス式・ベクタ式を保持し、
  // `@simd.v128_store<幅>_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr,
  // offset), <幅>B), vec, lane)` として描画する。評価順は addr → vec → lane。
  MemStoreLane(MMemLaneKind, MMemArg, Int32, MExpr, MExpr)
  // Phase 7-global: 定義 global の読み出し（`global.get`）。global index と
  // 値型（`I32` / `I64` / `F32` / `F64` / `V128`）を保持し、`rt.g_<idx>` を
  // 原子的な式として描画する。型は生成コードの `Runtime` フィールド
  // `mut g_<idx>` と一致する（lower が型検証する）。
  GlobalGet(Int32, MType)
  // Legacy EH: タグ参照 / 例外値構築 / 例外転送 / タグ照合 / ペイロード展開
  EhTagRef(Int32)
  EhThrown(MExpr, Array[(MType, MExpr)], MExpr)
  EhThrownForward(String, String, MExpr)
  EhTagMatchIndex(String)
  EhUnpackPayload(String, Int32, MType)
}

///|
/// `let mut` 用の束縛（契約 §7.2）。1 つの文に複数の束縛を持てる。
/// `ty` は生成コードの型注釈、`expr` は初期化式（リテラル・変数・呼び出し等）。
pub(all) struct MBind {
  name : String
  ty : MType
  expr : MExpr
}

///|
/// 文。Phase 1 は平坦な let 列 + 終端のみ。
/// Phase 2a で `LetMut`（可変 local の宣言）と `Assign`（local.set / local.tee）を
/// 追加した。Phase 3 で構造化制御（`If` / `While` / `LabeledWhile` /
/// `LabeledBlock`）を追加した。
///
/// `LabeledWhile` / `LabeledBlock` のラベル名は `~` を付けない基底名で保持し、
/// Printer が `<lbl>~: while true {` / `<lbl>~: {` へ描画する。
pub(all) enum MStmt {
  Let(String, MExpr)
  LetMut(Array[MBind])
  Assign(MExpr, MExpr) // 代入先（変数・Index）, 値
  Expr(MExpr) // 式文（Unit 型の式のみ: abort / break / continue 等）
  If(MExpr, Array[MStmt], Array[MStmt]) // 文 if（cond, then, else）
  IfOnly(MExpr, Array[MStmt]) // else なし文 if（cond, then）
  Match(MExpr, Array[(Array[Int32], Array[MStmt])], Array[MStmt]) // 整数 match（br_table 用）
  While(MExpr, Array[MStmt]) // 通常 while（ラベルなし）
  LabeledWhile(String, Array[MStmt]) // <lbl>~: while true { ... }
  LabeledBlock(String, Array[MStmt]) // <lbl>~: { ... }
  Return(MExpr?)
  // Phase 7-global: 定義 global への書き込み（`global.set`）。global index・
  // 値型（`I32` / `I64` / `F32` / `F64` / `V128`）・代入する値式を保持し、
  // `rt.g_<idx> = <value>` の代入文として描画する。GlobalSet は副作用を
  // 持つため lower は削除せず ops 順のまま出力する。
  GlobalSet(Int32, MType, MExpr)
  Raise(MExpr)
  TryThrown(Array[MStmt], String, String, String, Array[MStmt])
}

///|
/// 1 関数分の生成 AST。
/// `doc` は `"// wasm func #N: name"` 等の行コメント（改行は含めない）。
/// `result` の `Unit` は戻り値なし、`Tuple` は複数値結果を表す。
pub(all) struct MFunc {
  doc : Array[String]
  name : String
  params : Array[(String, MType)]
  result : MType
  body : Array[MStmt]
}

///|
/// 型の描画。複数値タプルは既存生成コードと同じ `(Int, Int64)` 形式
/// （`emitter_rt.mbt` の `results_to_mbt` と同じ区切り）。
fn mtype_str(ty : MType) -> String {
  match ty {
    Unit => "Unit"
    Bool => "Bool"
    Int => "Int"
    Int64 => "Int64"
    Float => "Float"
    Double => "Double"
    V128 => "V128"
    FixedArrayByte => "FixedArray[Byte]"
    Ref(inner) => "Ref[" + mtype_str(inner) + "]"
    Tuple(items) => {
      let sb = StringBuilder()
      sb.write_char('(')
      for i, item in items {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(mtype_str(item))
      }
      sb.write_char(')')
      sb.to_string()
    }
  }
}

///|
/// 文字列リテラルのエスケープ。`\n` / `\t` / `\r` / `\\` / `"` のみ扱う。
/// 診断文字列は ASCII の wasm trap メッセージのみなので、これで足りる。
fn escape_str(s : String) -> String {
  let sb = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    match c {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\t' => sb.write_string("\\t")
      '\r' => sb.write_string("\\r")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// リテラルの描画。i64 は `L` 接尾辞を付ける（例: `42L`, `-2L`）。
fn lit_str(lit : MLit) -> String {
  match lit {
    MI32(v) => v.to_string()
    MI64(v) => v.to_string() + "L"
    MStr(s) => "\"" + escape_str(s) + "\""
    MUnit => "()"
    // 浮動小数点定数はビット復元で描画する（design §7.3）。
    // - f32: Legacy `F32Const` と同じ `Float::reinterpret_from_int(<bits>)`
    // - f64: Legacy `F64Const` と同じ `(<bits>L).reinterpret_as_double()`
    // `<bits>` は整数リテラル（10 進表記）であり、浮動小数点の十進表記では
    // ない。NaN payload・-0.0・非正規化数もそのまま復元される。
    MF32Bits(bits) => "Float::reinterpret_from_int(" + bits.to_string() + ")"
    MF64Bits(bits) => "(" + bits.to_string() + "L).reinterpret_as_double()"
    V128Bits(lo, hi) => v128_lit_str(lo, hi)
  }
}

///|
/// `UInt32` の 32bit 値を 16 進 8 桁（小文字・ゼロ埋め）で描画する。
/// `v128.const` の lane は常に同じ桁数で出す（生成コードの決定性）。
fn hex32_str(value : UInt32) -> String {
  let hex = value.to_string(radix=16)
  let sb = StringBuilder()
  sb.write_string("0x")
  for i = hex.length(); i < 8; i = i + 1 {
    sb.write_char('0')
  }
  sb.write_string(hex)
  sb.to_string()
}

///|
/// `v128.const` の 16 バイト（LE 2 ワード）→ `@simd.i32x4_const` 呼び出し。
/// lane は LE 順: w0 = bits[31:0], w1 = bits[63:32], w2 = bits[95:64],
/// w3 = bits[127:96]。`>> 32` の算術シフトは下位 32bit の切り出しにだけ
/// 使うため、符号の影響を受けない（`to_uint` が下位 32bit を取る）。
fn v128_lit_str(lo : Int64, hi : Int64) -> String {
  "@simd.i32x4_const(" +
  hex32_str(lo.to_uint()) +
  ", " +
  hex32_str((lo >> 32).to_uint()) +
  ", " +
  hex32_str(hi.to_uint()) +
  ", " +
  hex32_str((hi >> 32).to_uint()) +
  ")"
}

///|
/// 二項演算の優先順位（大きいほど強く結合）。
///
/// MoonBit の算術・ビット演算・比較の優先順位（強い順、C 系と同じ）:
/// 乗除剰余 > 加減 > シフト > 比較 > `&` > `^` > `|`。
/// 比較（`Ne`）は `Cmp` ノードと同じ `PREC_CMP` を使う。
/// 演算子を追加するときはこの表だけを更新する。
///
/// 注意: ビット演算（`&` `^` `|`）は比較より**弱い**。`a & b != 0` は
/// MoonBit では `a & (b != 0)` と解釈される（ambiguous_precedence 警告も出る）。
/// 旧表はビット演算を比較より強く扱っていたため、Phase 11 の式復元が
/// `Bin(Ne, Bin(And, ...), 0)` を括弧なしで描画し、生成コードが型エラーに
/// なっていた（`if v_2 & 1 != 0`）。比較をビット演算より強い位置に置くことで、
/// 比較のオペランドのビット演算には括弧が付き、ビット演算のオペランドの
/// 比較には（MoonBit の実際の結合に一致するので）括弧が付かない。
///
/// なお MoonBit は異なる演算子族の混在（例 `a * b & c`）に
/// ambiguous_precedence 警告を出す。lower の 1 演算 = 1 文の経路では
/// 混在式は現れないが、式復元は純粋式を畳むため混在し得る。Printer は
/// ここで優先順位に従って最小限の括弧を付ける。
fn bin_prec(op : MBinOp) -> Int32 {
  match op {
    // float の加減乗除は bin_body_str が Legacy と同じ外側括弧を常に付ける
    // ため、この優先順位は実際には使われない（網羅性のため保持）。
    Mul | Div | Rem | F32Mul | F32Div | F64Mul | F64Div => 7
    Add | Sub | F32Add | F32Sub | F64Add | F64Sub => 6
    Shl | ShrS | ShrU32 | ShrU64 => 5
    Ne => 4
    And => 3
    Xor => 2
    Or => 1
    // v128 のビット演算・shuffle/swizzle と float の min・max・copysign は
    // bin_body_str で呼び出し形として描画する（この表は通らない）。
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
    | I64x2Mul
    | F32Min
    | F32Max
    | F32Copysign
    | F64Min
    | F64Max
    | F64Copysign =>
      abort("moon_ast: this binary op has no infix form (use the call form)")
  }
}

///|
/// 比較（`Cmp` ノード）と `Ne` の優先順位。シフトより弱く、ビット演算より強い。
const PREC_CMP : Int32 = 4

///|
/// メソッド呼び出しのレシーバ・関数呼び出しの引数など、原子式を要求する位置の
/// 優先順位。これ以上の優先順位を持つ式は括弧を付けない。
const PREC_ATOM : Int32 = 8

///|
fn bin_str(op : MBinOp) -> String {
  match op {
    Add => "+"
    Mul => "*"
    Sub => "-"
    Div => "/"
    Rem => "%"
    And => "&"
    Or => "|"
    Xor => "^"
    Shl => "<<"
    ShrS => ">>"
    // ShrU32 / ShrU64 は bin_body_str で個別に描画する（符号なし再解釈を含む）。
    ShrU32 => ">>"
    ShrU64 => ">>"
    Ne => "!="
    F32Add | F64Add => "+"
    F32Sub | F64Sub => "-"
    F32Mul | F64Mul => "*"
    F32Div | F64Div => "/"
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
    | I64x2Mul
    | F32Min
    | F32Max
    | F32Copysign
    | F64Min
    | F64Max
    | F64Copysign =>
      abort("moon_ast: this binary op has no infix form (use the call form)")
  }
}

///|
/// ラベル宣言・参照の MoonBit 表記。AST は基底名 `lbl` を保持し、
/// Printer が必ず `~` を付ける（部分適用で不整合を作らない）。
fn label_str(lbl : String) -> String {
  lbl + "~"
}

///|
/// メソッド呼び出しチェーン（`.to_int()` / `.reinterpret_as_uint()` 等）の
/// レシーバ描画。
/// - 二項演算等は原子式として扱い、必要なら括弧を付ける
///   （例: `(a + b).to_int()`）。
/// - 数値リテラルは `5.to_int()` の解釈揺れを避けるため常に括弧で包む。
fn recv_str(e : MExpr) -> String {
  match e {
    Lit(_) => "(" + expr_str(e, 0, false) + ")"
    _ => expr_str(e, PREC_ATOM, false)
  }
}

///|
/// 比較・eqz のオペランド描画。比較は非結合で、MoonBit は演算子族の混在
/// （例 `a + b == c`）に ambiguous_precedence 警告を出すため、二項演算の
/// オペランドは保守的に括弧で包む（`(a + b) == c`）。
fn cmp_operand_str(e : MExpr) -> String {
  expr_str(e, PREC_ATOM, false)
}

///|
/// 比較記号（Eq/Ne/Lt/Gt/Le/Ge）。符号なし比較の描画でも使う。
fn cmp_sym(op : MCmpOp) -> String {
  match op {
    I32Eq | I64Eq | F32Eq | F64Eq => "=="
    I32Ne | I64Ne | F32Ne | F64Ne => "!="
    I32LtS | I32LtU | I64LtS | I64LtU | F32Lt | F64Lt => "<"
    I32GtS | I32GtU | I64GtS | I64GtU | F32Gt | F64Gt => ">"
    I32LeS | I32LeU | I64LeS | I64LeU | F32Le | F64Le => "<="
    I32GeS | I32GeU | I64GeS | I64GeU | F32Ge | F64Ge => ">="
  }
}

///|
/// 符号なし比較か（unsigned は両オペランドを `reinterpret_as_uint(64)` する）。
fn is_unsigned_cmp(op : MCmpOp) -> Bool {
  match op {
    I32LtU | I32GtU | I32LeU | I32GeU | I64LtU | I64GtU | I64LeU | I64GeU =>
      true
    _ => false
  }
}

///|
/// i64 の比較か（符号なし比較の再解釈メソッドの選択に使う）。
fn is_i64_cmp(op : MCmpOp) -> Bool {
  match op {
    I64Eq
    | I64Ne
    | I64LtS
    | I64LtU
    | I64GtS
    | I64GtU
    | I64LeS
    | I64LeU
    | I64GeS
    | I64GeU => true
    _ => false
  }
}

///|
/// 比較の描画（Bool 式）。Legacy `emitter_func.mbt` の比較 arm と同じ式形:
/// - signed: `a < b` / `a == b`
/// - unsigned: `a.reinterpret_as_uint() < b.reinterpret_as_uint()`（i64 は
///   `reinterpret_as_uint64()`）
fn cmp_body_str(op : MCmpOp, lhs : MExpr, rhs : MExpr) -> String {
  if is_unsigned_cmp(op) {
    let l = recv_str(lhs)
    let r = recv_str(rhs)
    if is_i64_cmp(op) {
      l +
      ".reinterpret_as_uint64() " +
      cmp_sym(op) +
      " " +
      r +
      ".reinterpret_as_uint64()"
    } else {
      l +
      ".reinterpret_as_uint() " +
      cmp_sym(op) +
      " " +
      r +
      ".reinterpret_as_uint()"
    }
  } else {
    cmp_operand_str(lhs) + " " + cmp_sym(op) + " " + cmp_operand_str(rhs)
  }
}

///|
/// 単項演算の描画。戻り値は (式文字列, その式の優先順位)。
/// `Eqz` だけ比較（`PREC_CMP`）で、他は原子式（`PREC_ATOM`）。
fn un_body_str(op : MUnOp, operand : MExpr) -> (String, Int32) {
  match op {
    I32Clz => ("@rt.i32_clz(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I32Ctz => ("@rt.i32_ctz(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I32Popcnt =>
      ("@rt.i32_popcnt(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I32Eqz => (cmp_operand_str(operand) + " == 0", PREC_CMP)
    I64Clz => ("@rt.i64_clz(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Ctz => ("@rt.i64_ctz(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Popcnt =>
      ("@rt.i64_popcnt(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Eqz => (cmp_operand_str(operand) + " == 0L", PREC_CMP)
    I32WrapI64 => (recv_str(operand) + ".to_int()", PREC_ATOM)
    I32Extend8S =>
      ("@rt.i32_extend8_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I32Extend16S =>
      ("@rt.i32_extend16_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Extend8S =>
      ("@rt.i64_extend8_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Extend16S =>
      ("@rt.i64_extend16_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64Extend32S =>
      ("@rt.i64_extend32_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64ExtendI32S => (recv_str(operand) + ".to_int64()", PREC_ATOM)
    I64ExtendI32U =>
      (
        recv_str(operand) +
        ".reinterpret_as_uint().to_uint64().reinterpret_as_int64()",
        PREC_ATOM,
      )
    // Phase 6: f32 単項算術（Legacy の各 arm と同じ式形）。
    F32Abs => ("@rt.f32_abs(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32Neg => ("@rt.f32_neg(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32Ceil =>
      (
        "Float::from_double(@rt.f64_ceil(" +
        recv_str(operand) +
        ".to_double()))",
        PREC_ATOM,
      )
    F32Floor =>
      (
        "Float::from_double(@rt.f64_floor(" +
        recv_str(operand) +
        ".to_double()))",
        PREC_ATOM,
      )
    F32Trunc =>
      (
        "Float::from_double(@rt.f64_trunc(" +
        recv_str(operand) +
        ".to_double()))",
        PREC_ATOM,
      )
    F32Nearest =>
      ("@rt.f32_nearest(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32Sqrt => (recv_str(operand) + ".sqrt()", PREC_ATOM)
    // Phase 6: f64 単項算術。
    F64Abs => ("@rt.f64_abs(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Neg => ("@rt.f64_neg(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Ceil => ("@rt.f64_ceil(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Floor =>
      ("@rt.f64_floor(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Trunc =>
      ("@rt.f64_trunc(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Nearest =>
      ("@rt.f64_nearest(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64Sqrt => (recv_str(operand) + ".sqrt()", PREC_ATOM)
    // Phase 6: 整数 → float 変換。Legacy と同じヘルパ/メソッドを選ぶ。
    F32ConvertI32S =>
      ("Float::from_int(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32ConvertI32U =>
      ("@rt.f32_convert_i32_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32ConvertI64S =>
      ("@rt.f32_convert_i64_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F32ConvertI64U =>
      ("@rt.f32_convert_i64_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64ConvertI32S => (recv_str(operand) + ".to_double()", PREC_ATOM)
    F64ConvertI32U =>
      ("@rt.f64_convert_i32_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64ConvertI64S => (recv_str(operand) + ".to_double()", PREC_ATOM)
    F64ConvertI64U =>
      ("@rt.f64_convert_i64_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    // Phase 6: float → 整数の trunc。f32 は f64 経由（Legacy と同じ）。
    I32TruncF32S =>
      ("@rt.i32_trunc_f64_s(" + recv_str(operand) + ".to_double())", PREC_ATOM)
    I32TruncF32U =>
      ("@rt.i32_trunc_f64_u(" + recv_str(operand) + ".to_double())", PREC_ATOM)
    I32TruncF64S =>
      ("@rt.i32_trunc_f64_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I32TruncF64U =>
      ("@rt.i32_trunc_f64_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64TruncF32S =>
      ("@rt.i64_trunc_f64_s(" + recv_str(operand) + ".to_double())", PREC_ATOM)
    I64TruncF32U =>
      ("@rt.i64_trunc_f64_u(" + recv_str(operand) + ".to_double())", PREC_ATOM)
    I64TruncF64S =>
      ("@rt.i64_trunc_f64_s(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    I64TruncF64U =>
      ("@rt.i64_trunc_f64_u(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    // Phase 14: scalar trunc_sat。f32 は f64 経由で既存 sat ヘルパを呼ぶ。
    I32TruncSatF32S =>
      (
        "@rt.i32_trunc_sat_f64_s(" + recv_str(operand) + ".to_double())",
        PREC_ATOM,
      )
    I32TruncSatF32U =>
      (
        "@rt.i32_trunc_sat_f64_u(" + recv_str(operand) + ".to_double())",
        PREC_ATOM,
      )
    I32TruncSatF64S =>
      (
        "@rt.i32_trunc_sat_f64_s(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
    I32TruncSatF64U =>
      (
        "@rt.i32_trunc_sat_f64_u(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
    I64TruncSatF32S =>
      (
        "@rt.i64_trunc_sat_f64_s(" + recv_str(operand) + ".to_double())",
        PREC_ATOM,
      )
    I64TruncSatF32U =>
      (
        "@rt.i64_trunc_sat_f64_u(" + recv_str(operand) + ".to_double())",
        PREC_ATOM,
      )
    I64TruncSatF64S =>
      (
        "@rt.i64_trunc_sat_f64_s(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
    I64TruncSatF64U =>
      (
        "@rt.i64_trunc_sat_f64_u(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
    // Phase 6: 幅変換。
    F32DemoteF64 =>
      ("Float::from_double(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    F64PromoteF32 => (recv_str(operand) + ".to_double()", PREC_ATOM)
    // Phase 6: ビット再解釈。
    I32ReinterpretF32 =>
      (recv_str(operand) + ".reinterpret_as_int()", PREC_ATOM)
    I64ReinterpretF64 =>
      (recv_str(operand) + ".reinterpret_as_int64()", PREC_ATOM)
    F32ReinterpretI32 =>
      (
        "Float::reinterpret_from_int(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
    F64ReinterpretI64 =>
      (recv_str(operand) + ".reinterpret_as_double()", PREC_ATOM)
    // SIMD S4a: v128.not は `@simd.v128_not(a)` の呼び出し（原子的な式）。
    V128Not =>
      ("@simd.v128_not(" + expr_str(operand, 0, false) + ")", PREC_ATOM)
    // SIMD S4b/S4d/S4e: i8x16 / i16x8 / i32x4 / i64x2 の単項整数演算
    // （abs / neg / popcnt）。
    // 実 API 名は variant 名の小文字表記と一致し、`@simd.<shape>_*` 呼び出し
    // として描画する。
    I8x16Abs
    | I8x16Neg
    | I8x16Popcnt
    | I16x8Abs
    | I16x8Neg
    | I32x4Abs
    | I32x4Neg
    | I64x2Abs
    | I64x2Neg =>
      (
        "@simd." + simd_un_api(op) + "(" + expr_str(operand, 0, false) + ")",
        PREC_ATOM,
      )
  }
}

///|
/// SIMD S4b/S4d/S4e: v128 整数単項演算の実 API 名
/// （`@simd.<api>(v)` の `<api>`）。実 API は wasm mnemonic の `.` を `_`
/// にした名前（`i8x16_abs` / `i16x8_neg` / `i32x4_abs` / `i64x2_neg` 等）。
fn simd_un_api(op : MUnOp) -> String {
  match op {
    I8x16Abs => "i8x16_abs"
    I8x16Neg => "i8x16_neg"
    I8x16Popcnt => "i8x16_popcnt"
    I16x8Abs => "i16x8_abs"
    I16x8Neg => "i16x8_neg"
    I32x4Abs => "i32x4_abs"
    I32x4Neg => "i32x4_neg"
    I64x2Abs => "i64x2_abs"
    I64x2Neg => "i64x2_neg"
    _ => abort("moon_ast: not a v128 integer unary op")
  }
}

///|
/// SIMD S4b/S4d/S4e: v128 整数二項演算の実 API 名
/// （`@simd.<api>(a, b)` の `<api>`）。実 API は wasm mnemonic の `.` を `_`
/// にした名前（`i8x16_add_sat_s` / `i16x8_q15mulr_sat_s` / `i32x4_min_s` /
/// `i64x2_mul` 等）。
fn simd_bin_api(op : MBinOp) -> String {
  match op {
    I8x16Add => "i8x16_add"
    I8x16AddSatS => "i8x16_add_sat_s"
    I8x16AddSatU => "i8x16_add_sat_u"
    I8x16Sub => "i8x16_sub"
    I8x16SubSatS => "i8x16_sub_sat_s"
    I8x16SubSatU => "i8x16_sub_sat_u"
    I8x16MinS => "i8x16_min_s"
    I8x16MinU => "i8x16_min_u"
    I8x16MaxS => "i8x16_max_s"
    I8x16MaxU => "i8x16_max_u"
    I8x16AvgrU => "i8x16_avgr_u"
    I16x8Q15MulrSatS => "i16x8_q15mulr_sat_s"
    I16x8Add => "i16x8_add"
    I16x8AddSatS => "i16x8_add_sat_s"
    I16x8AddSatU => "i16x8_add_sat_u"
    I16x8Sub => "i16x8_sub"
    I16x8SubSatS => "i16x8_sub_sat_s"
    I16x8SubSatU => "i16x8_sub_sat_u"
    I16x8Mul => "i16x8_mul"
    I16x8MinS => "i16x8_min_s"
    I16x8MinU => "i16x8_min_u"
    I16x8MaxS => "i16x8_max_s"
    I16x8MaxU => "i16x8_max_u"
    I16x8AvgrU => "i16x8_avgr_u"
    I32x4Add => "i32x4_add"
    I32x4Sub => "i32x4_sub"
    I32x4Mul => "i32x4_mul"
    I32x4MinS => "i32x4_min_s"
    I32x4MinU => "i32x4_min_u"
    I32x4MaxS => "i32x4_max_s"
    I32x4MaxU => "i32x4_max_u"
    I64x2Add => "i64x2_add"
    I64x2Sub => "i64x2_sub"
    I64x2Mul => "i64x2_mul"
    _ => abort("moon_ast: not a v128 integer binary op")
  }
}

///|
/// 二項演算の描画。戻り値は (式文字列, その式の優先順位)。
/// 論理右シフト（`ShrU32` / `ShrU64`）だけは「符号なし再解釈 + シフト +
/// 再解釈」の 1 命令を wasm の下位ビットマスク込みで描画し、原子式として扱う。
fn bin_body_str(op : MBinOp, lhs : MExpr, rhs : MExpr) -> (String, Int32) {
  match op {
    // v128 xor は MoonBit に中置演算子が無いため `@simd.v128_xor` の呼び出し
    // として描画する（原子的な式。外側の括弧は不要）。
    V128Xor =>
      (
        "@simd.v128_xor(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    // SIMD S4a: v128 のビット演算。実 API 名は `and` / `or` だけ末尾に
    // アンダースコアが付く（`v128_and_` / `v128_or_`）。
    V128And =>
      (
        "@simd.v128_and_(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    V128AndNot =>
      (
        "@simd.v128_andnot(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    V128Or =>
      (
        "@simd.v128_or_(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    // SIMD S4a: i8x16.swizzle は value（lhs）と indices（rhs）の 2 引数。
    I8x16Swizzle =>
      (
        "@simd.i8x16_swizzle(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    // SIMD S4b/S4d: i8x16 の二項整数演算 11 命令と i16x8 の二項整数演算
    // 13 命令（add/sub と飽和・mul・min/max・avgr_u・q15mulr_sat_s）。
    // 実 API 名は `<shape>_*` で、いずれも原子式の関数呼び出し。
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
    | I64x2Mul =>
      (
        "@simd." +
        simd_bin_api(op) +
        "(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    ShrU32 =>
      (
        "(" +
        recv_str(lhs) +
        ".reinterpret_as_uint() >> (" +
        cmp_operand_str(rhs) +
        " & 31)).reinterpret_as_int()",
        PREC_ATOM,
      )
    ShrU64 => {
      let shift_str = match rhs {
        Lit(MI64(k)) => (k & 63L).to_int().to_string()
        _ => "(" + recv_str(rhs) + ".to_int() & 63)"
      }
      (
        "(" +
        recv_str(lhs) +
        ".reinterpret_as_uint64() >> " +
        shift_str +
        ").reinterpret_as_int64()",
        PREC_ATOM,
      )
    }
    // Phase 6: float の加減乗除は Legacy `emit_bin` の生成形
    // `(\{a} + \{b})` と**同じ外側括弧**を付けて描画する。Legacy はすべての
    // 二項式を明示的に括弧で包み、その文字列を後続式へインライン展開する
    // ため、入れ子でも `((a + b) * c)` と一致する。整数二項の最小括弧規則
    // とは意図的に変えている（Legacy との式文字列一致を優先）。
    F32Add | F32Sub | F32Mul | F32Div | F64Add | F64Sub | F64Mul | F64Div => {
      let prec = bin_prec(op)
      (
        "(" +
        expr_str(lhs, prec, false) +
        " " +
        bin_str(op) +
        " " +
        expr_str(rhs, prec, true) +
        ")",
        PREC_ATOM,
      )
    }
    // Phase 6: float の min/max/copysign は wasm の NaN・符号付きゼロ規則を
    // 持つ rt ヘルパ呼び出しとして描画する（Legacy と同じ形）。
    F32Min =>
      (
        "@rt.f32_min(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    F32Max =>
      (
        "@rt.f32_max(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    F32Copysign =>
      (
        "@rt.f32_copysign(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    F64Min =>
      (
        "@rt.f64_min(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    F64Max =>
      (
        "@rt.f64_max(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    F64Copysign =>
      (
        "@rt.f64_copysign(" +
        expr_str(lhs, 0, false) +
        ", " +
        expr_str(rhs, 0, false) +
        ")",
        PREC_ATOM,
      )
    _ => {
      let prec = bin_prec(op)
      let l = expr_str(lhs, prec, false)
      let r = expr_str(rhs, prec, true)
      (l + " " + bin_str(op) + " " + r, prec)
    }
  }
}

///|
/// lane 幅の wasm 命令接頭辞（`i8x16` 等）。
fn lane_kind_str(kind : MLaneKind) -> String {
  match kind {
    I8x16 => "i8x16"
    I16x8 => "i16x8"
    I32x4 => "i32x4"
    I64x2 => "i64x2"
  }
}

///|
/// lane 幅ごとの lane 数（S2 の整数 lane は 16/8/4/2）。
fn lane_kind_count(kind : MLaneKind) -> Int32 {
  match kind {
    I8x16 => 16
    I16x8 => 8
    I32x4 => 4
    I64x2 => 2
  }
}

///|
/// extract 形状の (API 名, lane 数, i64 を返すか)。API 名は
/// `@simd.<name>(v, lane)` の `<name>` 部分。
fn extract_kind_info(kind : MLaneExtractKind) -> (String, Int32, Bool) {
  match kind {
    I8x16S => ("i8x16_extract_lane_s", 16, false)
    I8x16U => ("i8x16_extract_lane_u", 16, false)
    I16x8S => ("i16x8_extract_lane_s", 8, false)
    I16x8U => ("i16x8_extract_lane_u", 8, false)
    I32x4 => ("i32x4_extract_lane", 4, false)
    I64x2 => ("i64x2_extract_lane", 2, true)
  }
}

///|
/// lane 即値の範囲検査。lower は事前に LowerError を返す契約だが、AST を
/// 直接組み立てるテストや将来の経路が不正なコードを黙って出さないよう、
/// Printer でも範囲外は明示的に失敗させる。
fn check_lane_range(lane : Int32, count : Int32, what : String) -> Unit {
  if lane < 0 || lane >= count {
    abort("moon_ast: \{what} lane \{lane} is out of range 0..\{count - 1}")
  }
}

///|
/// extract_lane の描画。戻り値の `UInt32` / `UInt64` を i32 / i64 の
/// ビット表現へ再解釈する（i8x16/i16x8 の `_s` はライブラリが符号拡張した
/// ビットを返すため、reinterpret で wasm の i32 結果になる）。
fn simd_extract_str(
  kind : MLaneExtractKind,
  value : MExpr,
  lane : Int32,
) -> String {
  let (api, count, is_i64) = extract_kind_info(kind)
  check_lane_range(lane, count, api)
  "@simd." +
  api +
  "(" +
  expr_str(value, 0, false) +
  ", " +
  lane.to_string() +
  ")" +
  (if is_i64 { ".reinterpret_as_int64()" } else { ".reinterpret_as_int()" })
}

///|
/// replace_lane の描画。i8x16/i16x8/i32x4 の replacement は `UInt32`
/// （i32 からのビット再解釈）、i64x2 は `UInt64`（i64 からのビット再解釈）。
fn simd_replace_str(
  kind : MLaneKind,
  value : MExpr,
  replacement : MExpr,
  lane : Int32,
) -> String {
  check_lane_range(
    lane,
    lane_kind_count(kind),
    lane_kind_str(kind) + ".replace_lane",
  )
  let repl = match kind {
    I64x2 => recv_str(replacement) + ".reinterpret_as_uint64()"
    _ => recv_str(replacement) + ".reinterpret_as_uint()"
  }
  "@simd." +
  lane_kind_str(kind) +
  "_replace_lane(" +
  expr_str(value, 0, false) +
  ", " +
  repl +
  ", " +
  lane.to_string() +
  ")"
}

///|
/// splat の描画。i8x16 は `Byte`、i16x8 は `UInt16` を要求するため
/// スカラーの下位ビットへ切り詰め、i32x4/i64x2 はビット再解釈する。
fn simd_splat_str(kind : MLaneKind, value : MExpr) -> String {
  let arg = match kind {
    I8x16 => recv_str(value) + ".to_byte()"
    I16x8 => recv_str(value) + ".to_uint16()"
    I32x4 => recv_str(value) + ".reinterpret_as_uint()"
    I64x2 => recv_str(value) + ".reinterpret_as_uint64()"
  }
  "@simd." + lane_kind_str(kind) + "_splat(" + arg + ")"
}

///|
/// SIMD S4a: shuffle の 16 lane 即値を `", "` 区切りの引数列へ描画する。
/// lane 数と範囲（0..31）は lower が LowerError で保証するが、AST を直接
/// 組み立てるテスト・将来経路が不正なコードを黙って出さないよう Printer でも
/// abort する（S2 の `check_lane_range` と同じ方針）。
fn simd_shuffle_lanes_str(lanes : Array[Int32]) -> String {
  if lanes.length() != 16 {
    abort(
      "moon_ast: i8x16.shuffle requires exactly 16 lane indices, got \{lanes.length()}",
    )
  }
  let sb = StringBuilder()
  for i, lane in lanes {
    check_lane_range(lane, 32, "i8x16.shuffle")
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(lane.to_string())
  }
  sb.to_string()
}

///|
/// SIMD S4a: v128.bitselect(a, b, mask) の描画。実 API の引数順
/// `v128_bitselect(value, other, mask)` は Wasm のスタック順（a, b, mask）と
/// 一致し、意味は `(a & mask) | (b & ~mask)`。AST の子も a → b → mask の
/// 順で保持する。
fn simd_bitselect_str(a : MExpr, b : MExpr, mask : MExpr) -> String {
  "@simd.v128_bitselect(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ", " +
  expr_str(mask, 0, false) +
  ")"
}

///|
/// SIMD S4a: i8x16.shuffle(a, b, lanes...) の描画。実 API は
/// `i8x16_shuffle(value, other, i0, ..., i15)` で、lane は 0..15 が a、
/// 16..31 が b を選ぶ。
fn simd_shuffle_str(lanes : Array[Int32], a : MExpr, b : MExpr) -> String {
  "@simd.i8x16_shuffle(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ", " +
  simd_shuffle_lanes_str(lanes) +
  ")"
}

///|
/// SIMD S4b: i8x16 シフトの実 API 名。wasm mnemonic の `.` を `_` にした
/// `i8x16_shl` / `i8x16_shr_s` / `i8x16_shr_u`。
fn i8x16_shift_api(kind : MShiftKind) -> String {
  match kind {
    Shl => "i8x16_shl"
    ShrS => "i8x16_shr_s"
    ShrU => "i8x16_shr_u"
  }
}

///|
/// SIMD S4b: i8x16 シフト 3 命令の生成形。
///
/// `@simd.i8x16_shl(vec, shift)` / `i8x16_shr_s` / `i8x16_shr_u`
///
/// - 実 API は `(value : V128, shift : Int32) -> V128`。Wasm のスタック順
///   （vec, shift）と一致する。
/// - Wasm 仕様のシフト量は `shift & 7`（mod 8）だが、MoonBit simd の実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt`）が各関数の冒頭で
///   `let shift = shift & 7` を行い、doc にも "modulo lane width" と明記
///   しているため、呼び出し側で `& 7` を重ねず i32 値をそのまま渡す
///   （`tools/simd_spec/moonbit_api.tsv` の adaptation 列も「ライブラリ側で
///   幅 mod」）。
fn simd_i8x16_shift_str(
  kind : MShiftKind,
  value : MExpr,
  shift : MExpr,
) -> String {
  "@simd." +
  i8x16_shift_api(kind) +
  "(" +
  expr_str(value, 0, false) +
  ", " +
  expr_str(shift, 0, false) +
  ")"
}

///|
/// SIMD S4d: i16x8 シフトの実 API 名。wasm mnemonic の `.` を `_` にした
/// `i16x8_shl` / `i16x8_shr_s` / `i16x8_shr_u`。
fn i16x8_shift_api(kind : MShiftKind) -> String {
  match kind {
    Shl => "i16x8_shl"
    ShrS => "i16x8_shr_s"
    ShrU => "i16x8_shr_u"
  }
}

///|
/// SIMD S4d: i16x8 シフト 3 命令の生成形。
///
/// `@simd.i16x8_shl(vec, shift)` / `i16x8_shr_s` / `i16x8_shr_u`
///
/// - 実 API は `(value : V128, shift : Int32) -> V128`。Wasm のスタック順
///   （vec, shift）と一致する。
/// - Wasm 仕様のシフト量は `shift & 15`（mod 16）だが、MoonBit simd の実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt` の `i16x8_shl` /
///   `i16x8_shr_u` / `i16x8_shr_s` 冒頭の `let shift = shift & 15`）が行い、
///   doc にも "modulo lane width" と明記しているため、呼び出し側で `& 15`
///   を重ねず i32 値をそのまま渡す（i8x16 と同じ方針。
///   `tools/simd_spec/moonbit_api.tsv` の adaptation 列も「ライブラリ側で
///   幅 mod」）。
fn simd_i16x8_shift_str(
  kind : MShiftKind,
  value : MExpr,
  shift : MExpr,
) -> String {
  "@simd." +
  i16x8_shift_api(kind) +
  "(" +
  expr_str(value, 0, false) +
  ", " +
  expr_str(shift, 0, false) +
  ")"
}

///|
/// SIMD S4e: i32x4 シフトの実 API 名。wasm mnemonic の `.` を `_` にした
/// `i32x4_shl` / `i32x4_shr_s` / `i32x4_shr_u`。
fn i32x4_shift_api(kind : MShiftKind) -> String {
  match kind {
    Shl => "i32x4_shl"
    ShrS => "i32x4_shr_s"
    ShrU => "i32x4_shr_u"
  }
}

///|
/// SIMD S4e: i32x4 シフト 3 命令の生成形。
///
/// `@simd.i32x4_shl(vec, shift)` / `i32x4_shr_s` / `i32x4_shr_u`
///
/// - 実 API は `(value : V128, shift : Int32) -> V128`。Wasm のスタック順
///   （vec, shift）と一致する。
/// - Wasm 仕様のシフト量は `shift & 31`（mod 32）だが、MoonBit simd の実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt` の `i32x4_shl` /
///   `i32x4_shr_u` / `i32x4_shr_s` 冒頭の `let shift = shift & 31`）が行い、
///   doc にも "modulo lane width" と明記しているため、呼び出し側で `& 31`
///   を重ねず i32 値をそのまま渡す（i8x16/i16x8 と同じ方針。
///   `tools/simd_spec/moonbit_api.tsv` の adaptation 列も「ライブラリ側で
///   幅 mod」）。
fn simd_i32x4_shift_str(
  kind : MShiftKind,
  value : MExpr,
  shift : MExpr,
) -> String {
  "@simd." +
  i32x4_shift_api(kind) +
  "(" +
  expr_str(value, 0, false) +
  ", " +
  expr_str(shift, 0, false) +
  ")"
}

///|
/// SIMD S4e: i64x2 シフトの実 API 名。wasm mnemonic の `.` を `_` にした
/// `i64x2_shl` / `i64x2_shr_s` / `i64x2_shr_u`。
fn i64x2_shift_api(kind : MShiftKind) -> String {
  match kind {
    Shl => "i64x2_shl"
    ShrS => "i64x2_shr_s"
    ShrU => "i64x2_shr_u"
  }
}

///|
/// SIMD S4e: i64x2 シフト 3 命令の生成形。
///
/// `@simd.i64x2_shl(vec, shift)` / `i64x2_shr_s` / `i64x2_shr_u`
///
/// - 実 API は `(value : V128, shift : Int32) -> V128`。Wasm のスタック順
///   （vec, shift）と一致する。
/// - Wasm 仕様のシフト量は `shift & 63`（mod 64）だが、MoonBit simd の実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt` の `i64x2_shl` /
///   `i64x2_shr_u` / `i64x2_shr_s` 冒頭の `let shift = shift & 63`）が行い、
///   doc にも "modulo lane width" と明記しているため、呼び出し側で `& 63`
///   を重ねず i32 値をそのまま渡す（i8x16/i16x8/i32x4 と同じ方針。
///   `tools/simd_spec/moonbit_api.tsv` の adaptation 列も「ライブラリ側で
///   幅 mod」）。
fn simd_i64x2_shift_str(
  kind : MShiftKind,
  value : MExpr,
  shift : MExpr,
) -> String {
  "@simd." +
  i64x2_shift_api(kind) +
  "(" +
  expr_str(value, 0, false) +
  ", " +
  expr_str(shift, 0, false) +
  ")"
}

///|
/// SIMD S4c: v128 整数比較 36 命令の実 API 名（`@simd.<api>(a, b)` の
/// `<api>`）。`tools/simd_spec/moonbit_api.tsv` の moonbit_api 列が正で、
/// wasm mnemonic の `.` を `_` にした名前と一致する。形状・演算子・符号は
/// variant 名で区別し、API 名は文字列結合で組み立てずこの表から引く。
fn v128_cmp_api(kind : MV128CmpKind) -> String {
  match kind {
    I8x16Eq => "i8x16_eq"
    I8x16Ne => "i8x16_ne"
    I8x16LtS => "i8x16_lt_s"
    I8x16LtU => "i8x16_lt_u"
    I8x16GtS => "i8x16_gt_s"
    I8x16GtU => "i8x16_gt_u"
    I8x16LeS => "i8x16_le_s"
    I8x16LeU => "i8x16_le_u"
    I8x16GeS => "i8x16_ge_s"
    I8x16GeU => "i8x16_ge_u"
    I16x8Eq => "i16x8_eq"
    I16x8Ne => "i16x8_ne"
    I16x8LtS => "i16x8_lt_s"
    I16x8LtU => "i16x8_lt_u"
    I16x8GtS => "i16x8_gt_s"
    I16x8GtU => "i16x8_gt_u"
    I16x8LeS => "i16x8_le_s"
    I16x8LeU => "i16x8_le_u"
    I16x8GeS => "i16x8_ge_s"
    I16x8GeU => "i16x8_ge_u"
    I32x4Eq => "i32x4_eq"
    I32x4Ne => "i32x4_ne"
    I32x4LtS => "i32x4_lt_s"
    I32x4LtU => "i32x4_lt_u"
    I32x4GtS => "i32x4_gt_s"
    I32x4GtU => "i32x4_gt_u"
    I32x4LeS => "i32x4_le_s"
    I32x4LeU => "i32x4_le_u"
    I32x4GeS => "i32x4_ge_s"
    I32x4GeU => "i32x4_ge_u"
    I64x2Eq => "i64x2_eq"
    I64x2Ne => "i64x2_ne"
    I64x2LtS => "i64x2_lt_s"
    I64x2GtS => "i64x2_gt_s"
    I64x2LeS => "i64x2_le_s"
    I64x2GeS => "i64x2_ge_s"
  }
}

///|
/// SIMD S4c: v128 整数比較の生成形。
///
/// `@simd.i8x16_eq(a, b)` 等の 2 引数呼び出し。実 API はすべて
/// `(value : V128, other : V128) -> V128` で、結果は lane マスクの V128。
/// 引数は Wasm のスタック順 a → b のまま評価し、int 化・`reinterpret`・
/// 括弧の追加はしない（呼び出しは原子式）。
fn simd_cmp_str(kind : MV128CmpKind, a : MExpr, b : MExpr) -> String {
  "@simd." +
  v128_cmp_api(kind) +
  "(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S4f: narrow 4 命令の実 API 名（`@simd.<api>(a, b)` の `<api>`）。
/// `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列が正で、wasm mnemonic の
/// `.` を `_` にした名前と一致する。形状（入力幅 → 出力幅）と飽和の符号解釈は
/// variant 名で区別し、API 名は文字列結合で組み立てずこの表から引く。
fn v128_narrow_api(kind : MV128NarrowKind) -> String {
  match kind {
    I8x16I16x8S => "i8x16_narrow_i16x8_s"
    I8x16I16x8U => "i8x16_narrow_i16x8_u"
    I16x8I32x4S => "i16x8_narrow_i32x4_s"
    I16x8I32x4U => "i16x8_narrow_i32x4_u"
  }
}

///|
/// SIMD S4f: narrow 4 命令の生成形。
///
/// `@simd.i8x16_narrow_i16x8_s(a, b)` / `i8x16_narrow_i16x8_u(a, b)` /
/// `i16x8_narrow_i32x4_s(a, b)` / `i16x8_narrow_i32x4_u(a, b)` の 2 引数
/// 呼び出し。実 API はすべて `(value : V128, other : V128) -> V128` で、
/// a の lane が出力の下位半分、b の lane が上位半分に配置される（core の
/// `i8x16_narrow_i16x8_s` は `i < 8` で `value` の lane i、`i >= 8` で
/// `other` の lane i-8 を読む）。引数は Wasm のスタック順 a → b のまま評価し、
/// 括弧の追加・再解釈・ラッパは付けない（呼び出しは原子式）。
/// 飽和の符号解釈は `MV128NarrowKind` の doc を参照（`_u` も入力を符号付きと
/// 解釈して 0..max に飽和する）。
fn simd_narrow_str(kind : MV128NarrowKind, a : MExpr, b : MExpr) -> String {
  "@simd." +
  v128_narrow_api(kind) +
  "(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S4f: extend 12 命令の実 API 名（`@simd.<api>(v)` の `<api>`）。
/// `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列が正で、wasm mnemonic の
/// `.` を `_` にした名前と一致する。形状（入力幅 → 出力幅）・low/high・
/// 符号/ゼロ拡張は variant 名で区別し、API 名はこの表から引く。
fn v128_extend_api(kind : MV128ExtendKind) -> String {
  match kind {
    I16x8LowI8x16S => "i16x8_extend_low_i8x16_s"
    I16x8HighI8x16S => "i16x8_extend_high_i8x16_s"
    I16x8LowI8x16U => "i16x8_extend_low_i8x16_u"
    I16x8HighI8x16U => "i16x8_extend_high_i8x16_u"
    I32x4LowI16x8S => "i32x4_extend_low_i16x8_s"
    I32x4HighI16x8S => "i32x4_extend_high_i16x8_s"
    I32x4LowI16x8U => "i32x4_extend_low_i16x8_u"
    I32x4HighI16x8U => "i32x4_extend_high_i16x8_u"
    I64x2LowI32x4S => "i64x2_extend_low_i32x4_s"
    I64x2HighI32x4S => "i64x2_extend_high_i32x4_s"
    I64x2LowI32x4U => "i64x2_extend_low_i32x4_u"
    I64x2HighI32x4U => "i64x2_extend_high_i32x4_u"
  }
}

///|
/// SIMD S4f: extend 12 命令の生成形。
///
/// `@simd.i16x8_extend_low_i8x16_s(v)` 等の 1 引数呼び出し。実 API はすべて
/// `(value : V128) -> V128`。low は入力の下位半分の lane（i16x8 は lane 0..7、
/// i32x4 は 0..3、i64x2 は 0..1）、high は上位半分を読み、`_s` は符号拡張、
/// `_u` はゼロ拡張する（core `simd_int_extend.mbt` の実装で確認）。
/// 引数は入力 1 本をそのまま渡す（再解釈・括弧の追加はしない）。
fn simd_extend_str(kind : MV128ExtendKind, value : MExpr) -> String {
  "@simd." + v128_extend_api(kind) + "(" + expr_str(value, 0, false) + ")"
}

///|
/// SIMD S4f: extmul 12 命令の実 API 名（`@simd.<api>(a, b)` の `<api>`）。
/// `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列が正で、wasm mnemonic の
/// `.` を `_` にした名前と一致する。形状（入力幅 → 出力幅）・low/high・
/// 符号/ゼロ拡張は variant 名で区別し、API 名はこの表から引く。
fn v128_extmul_api(kind : MV128ExtMulKind) -> String {
  match kind {
    I16x8LowI8x16S => "i16x8_extmul_low_i8x16_s"
    I16x8HighI8x16S => "i16x8_extmul_high_i8x16_s"
    I16x8LowI8x16U => "i16x8_extmul_low_i8x16_u"
    I16x8HighI8x16U => "i16x8_extmul_high_i8x16_u"
    I32x4LowI16x8S => "i32x4_extmul_low_i16x8_s"
    I32x4HighI16x8S => "i32x4_extmul_high_i16x8_s"
    I32x4LowI16x8U => "i32x4_extmul_low_i16x8_u"
    I32x4HighI16x8U => "i32x4_extmul_high_i16x8_u"
    I64x2LowI32x4S => "i64x2_extmul_low_i32x4_s"
    I64x2HighI32x4S => "i64x2_extmul_high_i32x4_s"
    I64x2LowI32x4U => "i64x2_extmul_low_i32x4_u"
    I64x2HighI32x4U => "i64x2_extmul_high_i32x4_u"
  }
}

///|
/// SIMD S4f: extmul 12 命令の生成形。
///
/// `@simd.i16x8_extmul_low_i8x16_s(a, b)` 等の 2 引数呼び出し。実 API はすべて
/// `(value : V128, other : V128) -> V128` で、2 入力の下位半分（low）または
/// 上位半分（high）の lane を拡張して乗算する。`_s` は符号拡張、`_u` は
/// ゼロ拡張（core 実装は `extend` + `mul` で、結果は 2 倍幅に収まるため
/// wrap しない）。引数は Wasm のスタック順 a → b のまま評価する。
fn simd_extmul_str(kind : MV128ExtMulKind, a : MExpr, b : MExpr) -> String {
  "@simd." +
  v128_extmul_api(kind) +
  "(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S4f: extadd_pairwise 4 命令の実 API 名（`@simd.<api>(v)` の `<api>`）。
/// `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列が正で、wasm mnemonic の
/// `.` を `_` にした名前と一致する。形状（入力幅 → 出力幅）と符号/ゼロ拡張は
/// variant 名で区別し、API 名はこの表から引く。
fn v128_extadd_api(kind : MV128ExtAddKind) -> String {
  match kind {
    I16x8I8x16S => "i16x8_extadd_pairwise_i8x16_s"
    I16x8I8x16U => "i16x8_extadd_pairwise_i8x16_u"
    I32x4I16x8S => "i32x4_extadd_pairwise_i16x8_s"
    I32x4I16x8U => "i32x4_extadd_pairwise_i16x8_u"
  }
}

///|
/// SIMD S4f: extadd_pairwise 4 命令の生成形。
///
/// `@simd.i16x8_extadd_pairwise_i8x16_s(v)` 等の 1 引数呼び出し。実 API は
/// すべて `(value : V128) -> V128` で、入力の隣接 2 lane `(2i, 2i+1)` を
/// 1 段広い幅へ拡張して加算し、出力 lane i を作る。`_s` は符号拡張、
/// `_u` はゼロ拡張（core 実装で確認。`_u` の和は結果幅に収まる）。
/// 引数は入力 1 本をそのまま渡す。
fn simd_extadd_pairwise_str(kind : MV128ExtAddKind, value : MExpr) -> String {
  "@simd." + v128_extadd_api(kind) + "(" + expr_str(value, 0, false) + ")"
}

///|
/// SIMD S4f: i32x4.dot_i16x8_s の生成形（固定 1 命令）。
///
/// `@simd.i32x4_dot_i16x8_s(a, b)` の 2 引数呼び出し。実 API は
/// `i32x4_dot_i16x8_s(value : V128, other : V128) -> V128`（core の
/// `i16_pair_dot` が隣接 2 lane の signed i16 積和を `reinterpret_as_uint()`
/// で u32 ビットへ入れる。飽和なしで 2 の補数 wrap）。引数は Wasm の
/// スタック順 a → b のまま評価する。
fn simd_dot_str(a : MExpr, b : MExpr) -> String {
  "@simd.i32x4_dot_i16x8_s(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S5a: 浮動小数点 SIMD の形状名（wasm 命令接頭辞）。実 API 名の
/// `<shape>_*` 部分と一致する（`f32x4` / `f64x2`）。
fn v128_float_shape_str(shape : MV128FloatShape) -> String {
  match shape {
    F32x4 => "f32x4"
    F64x2 => "f64x2"
  }
}

///|
/// SIMD S5a: 浮動小数点 SIMD の形状ごとの lane 数（f32x4 は 4、f64x2 は 2）。
/// extract_lane / replace_lane の lane 範囲検査の唯一の情報源。
fn v128_float_shape_lane_count(shape : MV128FloatShape) -> Int32 {
  match shape {
    F32x4 => 4
    F64x2 => 2
  }
}

///|
/// SIMD S5a: 浮動小数点 SIMD の単項演算の実 API 名
/// （`@simd.<api>(v)` の `<api>`）。`tools/simd_spec/moonbit_api.tsv` の
/// moonbit_api 列が正で、wasm mnemonic の `.` を `_` にした名前と一致する。
/// 形状と演算は variant 名で区別し、API 名は文字列結合で組み立てずこの表から
/// 引く。
fn v128_float_un_api(kind : MV128FloatUnKind) -> String {
  match kind {
    F32x4Abs => "f32x4_abs"
    F32x4Neg => "f32x4_neg"
    F32x4Sqrt => "f32x4_sqrt"
    F32x4Ceil => "f32x4_ceil"
    F32x4Floor => "f32x4_floor"
    F32x4Trunc => "f32x4_trunc"
    F32x4Nearest => "f32x4_nearest"
    F64x2Abs => "f64x2_abs"
    F64x2Neg => "f64x2_neg"
    F64x2Sqrt => "f64x2_sqrt"
    F64x2Ceil => "f64x2_ceil"
    F64x2Floor => "f64x2_floor"
    F64x2Trunc => "f64x2_trunc"
    F64x2Nearest => "f64x2_nearest"
  }
}

///|
/// SIMD S5a: 浮動小数点 SIMD の二項演算の実 API 名
/// （`@simd.<api>(a, b)` の `<api>`）。`tools/simd_spec/moonbit_api.tsv` の
/// moonbit_api 列が正で、wasm mnemonic の `.` を `_` にした名前と一致する
/// （`pmin` / `pmax` はアンダースコア無しの `f32x4_pmin` 等）。
fn v128_float_bin_api(kind : MV128FloatBinKind) -> String {
  match kind {
    F32x4Add => "f32x4_add"
    F32x4Sub => "f32x4_sub"
    F32x4Mul => "f32x4_mul"
    F32x4Div => "f32x4_div"
    F32x4Min => "f32x4_min"
    F32x4Max => "f32x4_max"
    F32x4Pmin => "f32x4_pmin"
    F32x4Pmax => "f32x4_pmax"
    F64x2Add => "f64x2_add"
    F64x2Sub => "f64x2_sub"
    F64x2Mul => "f64x2_mul"
    F64x2Div => "f64x2_div"
    F64x2Min => "f64x2_min"
    F64x2Max => "f64x2_max"
    F64x2Pmin => "f64x2_pmin"
    F64x2Pmax => "f64x2_pmax"
  }
}

///|
/// SIMD S5b: 浮動小数点 SIMD の比較の実 API 名
/// （`@simd.<api>(a, b)` の `<api>`）。`tools/simd_spec/moonbit_api.tsv` の
/// moonbit_api 列が正で、wasm mnemonic の `.` を `_` にした名前と一致する。
fn v128_float_cmp_api(kind : MV128FloatCmpKind) -> String {
  match kind {
    F32x4Eq => "f32x4_eq"
    F32x4Ne => "f32x4_ne"
    F32x4Lt => "f32x4_lt"
    F32x4Gt => "f32x4_gt"
    F32x4Le => "f32x4_le"
    F32x4Ge => "f32x4_ge"
    F64x2Eq => "f64x2_eq"
    F64x2Ne => "f64x2_ne"
    F64x2Lt => "f64x2_lt"
    F64x2Gt => "f64x2_gt"
    F64x2Le => "f64x2_le"
    F64x2Ge => "f64x2_ge"
  }
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換の実 API 名
/// （`@simd.<api>(v)` の `<api>`）。`tools/simd_spec/moonbit_api.tsv` の
/// moonbit_api 列が正で、wasm mnemonic の `.` を `_` にした名前と一致する。
fn v128_float_convert_api(kind : MV128FloatConvertKind) -> String {
  match kind {
    F32x4DemoteF64x2Zero => "f32x4_demote_f64x2_zero"
    F64x2PromoteLowF32x4 => "f64x2_promote_low_f32x4"
    I32x4TruncSatF32x4S => "i32x4_trunc_sat_f32x4_s"
    I32x4TruncSatF32x4U => "i32x4_trunc_sat_f32x4_u"
    I32x4TruncSatF64x2SZero => "i32x4_trunc_sat_f64x2_s_zero"
    I32x4TruncSatF64x2UZero => "i32x4_trunc_sat_f64x2_u_zero"
    F32x4ConvertI32x4S => "f32x4_convert_i32x4_s"
    F32x4ConvertI32x4U => "f32x4_convert_i32x4_u"
    F64x2ConvertLowI32x4S => "f64x2_convert_low_i32x4_s"
    F64x2ConvertLowI32x4U => "f64x2_convert_low_i32x4_u"
  }
}

///|
/// SIMD S5a: 浮動小数点 splat の生成形。
///
/// `@simd.f32x4_splat(x)` / `@simd.f64x2_splat(x)` の 1 引数呼び出し。実 API は
/// `f32x4_splat(value : @float.Float) -> V128` / `f64x2_splat(value : Double) ->
/// V128` で、スカラーを全 lane へ複製する。整数 splat と違い再解釈・切り詰め
/// は不要なので、F32 式 / F64 式をそのまま渡す。式の描画は Phase 6 の規則
/// （F32 リテラルは `Float::reinterpret_from_int(<bits>)`、F64 リテラルは
/// `(<bits>L).reinterpret_as_double()`、加減乗除は外側括弧付きの中置式）に
/// 従い、スカラー側の型は F32 → `Float`、F64 → `Double` で lower が検証する。
fn simd_float_splat_str(shape : MV128FloatShape, value : MExpr) -> String {
  "@simd." +
  v128_float_shape_str(shape) +
  "_splat(" +
  expr_str(value, 0, false) +
  ")"
}

///|
/// SIMD S5a: 浮動小数点 extract_lane の生成形。
///
/// `@simd.f32x4_extract_lane(v, lane)` / `@simd.f64x2_extract_lane(v, lane)` の
/// 2 引数呼び出し。実 API は `(value : V128, lane : Int32) -> @float.Float`
/// （f64x2 は `Double`）で、lane 即値は Int リテラルとして渡す。戻り値は
/// `Float` / `Double` そのものなので、整数 lane の extract と違い
/// `.reinterpret_as_int()` は付けない。lane 範囲（f32x4 は 0..3、f64x2 は
/// 0..1）は lower が LowerError で保証するが、AST を直接組み立てるテスト・
/// 将来経路が不正なコードを黙って出さないよう Printer でも `check_lane_range`
/// で abort する（S2 の整数 lane と同じ方針）。
fn simd_float_extract_str(
  shape : MV128FloatShape,
  value : MExpr,
  lane : Int32,
) -> String {
  let shape_name = v128_float_shape_str(shape)
  check_lane_range(
    lane,
    v128_float_shape_lane_count(shape),
    shape_name + ".extract_lane",
  )
  "@simd." +
  shape_name +
  "_extract_lane(" +
  expr_str(value, 0, false) +
  ", " +
  lane.to_string() +
  ")"
}

///|
/// SIMD S5a: 浮動小数点 replace_lane の生成形。
///
/// **`@simd.f32x4_replace_lane(v, x, lane)` / `@simd.f64x2_replace_lane(v, x,
/// lane)` の順**で描画する。実 API のシグネチャは
/// `replace_lane(value : V128, replacement : @float.Float, lane : Int32) -> V128`
/// （f64x2 は `Double`）で、Wasm のスタック順（value が下、replacement が上）と
/// 同じ v → x の順のあとに lane 即値が来る。AST の子も `(v, x, lane)` の順で
/// 保持するため、`value → replacement → lane` の評価順を入れ替えない。
/// スカラーは浮動小数点なので再解釈・切り詰めは付けず、そのまま渡す
/// （整数 replace の `.reinterpret_as_uint()` とは異なる）。lane 範囲は
/// lower が LowerError で検証し、Printer でも `check_lane_range` で abort する。
fn simd_float_replace_str(
  shape : MV128FloatShape,
  value : MExpr,
  replacement : MExpr,
  lane : Int32,
) -> String {
  let shape_name = v128_float_shape_str(shape)
  check_lane_range(
    lane,
    v128_float_shape_lane_count(shape),
    shape_name + ".replace_lane",
  )
  "@simd." +
  shape_name +
  "_replace_lane(" +
  expr_str(value, 0, false) +
  ", " +
  expr_str(replacement, 0, false) +
  ", " +
  lane.to_string() +
  ")"
}

///|
/// SIMD S5a: 浮動小数点 SIMD の単項演算の生成形。
///
/// `@simd.f32x4_abs(v)` / `@simd.f32x4_nearest(v)` / `@simd.f64x2_sqrt(v)` 等の
/// 1 引数呼び出し。実 API はすべて `(value : V128) -> V128`。V128 をそのまま
/// 渡し、再解釈・括弧・ラッパは付けない（呼び出しは原子式）。NaN・丸めの
/// 意味論は core 実装側（`MV128FloatUnKind` の doc 参照）が担う。
fn simd_float_un_str(kind : MV128FloatUnKind, value : MExpr) -> String {
  "@simd." + v128_float_un_api(kind) + "(" + expr_str(value, 0, false) + ")"
}

///|
/// SIMD S5a: 浮動小数点 SIMD の二項演算の生成形。
///
/// `@simd.f32x4_add(a, b)` / `@simd.f32x4_pmin(a, b)` / `@simd.f64x2_max(a, b)`
/// 等の 2 引数呼び出し。実 API はすべて `(value : V128, other : V128) -> V128`
/// で、引数は Wasm のスタック順 a → b をそのまま評価する（pmin/pmax は
/// 非対称で、NaN や ±0 の ties では a が勝つ。`MV128FloatBinKind` の doc
/// 参照）。NaN・符号付きゼロの意味論は core 実装側が担い、rt ヘルパや
/// スカラー演算への分解はしない（1 命令 = 1 呼び出し）。
fn simd_float_bin_str(kind : MV128FloatBinKind, a : MExpr, b : MExpr) -> String {
  "@simd." +
  v128_float_bin_api(kind) +
  "(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S5b: 浮動小数点 SIMD の比較の生成形。
///
/// `@simd.f32x4_eq(a, b)` / `@simd.f64x2_ge(a, b)` 等の 2 引数呼び出し。実 API
/// はすべて `(value : V128, other : V128) -> V128` で、引数は Wasm のスタック
/// 順 a → b をそのまま評価する。結果は V128 の lane マスク（全ビット 1 / 0）
/// なので、`@rt.b2i` 等の int 化・再解釈・ラッパは付けない（1 命令 = 1 呼び
/// 出し）。NaN / ±0 / 大小の意味論は core 実装側（`MV128FloatCmpKind` の doc
/// 参照）が担う。
fn simd_float_cmp_str(kind : MV128FloatCmpKind, a : MExpr, b : MExpr) -> String {
  "@simd." +
  v128_float_cmp_api(kind) +
  "(" +
  expr_str(a, 0, false) +
  ", " +
  expr_str(b, 0, false) +
  ")"
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換の生成形。
///
/// `@simd.f32x4_demote_f64x2_zero(v)` /
/// `@simd.i32x4_trunc_sat_f32x4_s(v)` 等の 1 引数呼び出し。実 API はすべて
/// `(value : V128) -> V128`。V128 をそのまま渡し、再解釈・括弧・ラッパは
/// 付けない（呼び出しは原子式）。飽和・丸め・ゼロ拡張の意味論は core 実装側
/// （`MV128FloatConvertKind` の doc 参照）が担う。
fn simd_float_convert_str(
  kind : MV128FloatConvertKind,
  value : MExpr,
) -> String {
  "@simd." +
  v128_float_convert_api(kind) +
  "(" +
  expr_str(value, 0, false) +
  ")"
}

///|
/// 基本 load の Runtime メソッド名（Phase 7-memory-1）。Legacy
/// `emitter_func.mbt` の `emit_mem_load` に渡す checked method 名と一致させる
/// （`*_unchecked` は Phase 9/10 まで使わない）。
fn mem_load_method(kind : MMemLoadKind) -> String {
  match kind {
    I32 => "load_i32"
    I64 => "load_i64"
    F32 => "load_f32"
    F64 => "load_f64"
    I32S8 => "load_i8_s"
    I32U8 => "load_i8_u"
    I32S16 => "load_i16_s"
    I32U16 => "load_i16_u"
    I64S8 => "load_i64_8_s"
    I64U8 => "load_i64_8_u"
    I64S16 => "load_i64_16_s"
    I64U16 => "load_i64_16_u"
    I64S32 => "load_i64_32_s"
    I64U32 => "load_i64_32_u"
    // SIMD load（S3a の v128.load と S3b の拡張 load/splat/zero）は
    // `Memory::load_*` ではなく `@simd.v128_load*` の生成形を持つ。
    // ここに来るのは Printer の内部不整合。
    V128 =>
      abort(
        "moon_ast: v128.load must be rendered as @simd.v128_load, not a rt.mem method",
      )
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
    | V128Load64Zero =>
      abort(
        "moon_ast: simd load must be rendered as @simd.v128_load*, not a rt.mem method",
      )
  }
}

///|
/// 基本 store の Runtime メソッド名（Phase 7-memory-1）。Legacy
/// `emitter_func.mbt` の `emit_mem_store` に渡す checked method 名と一致させる。
fn mem_store_method(kind : MMemStoreKind) -> String {
  match kind {
    I32 => "store_i32"
    I64 => "store_i64"
    F32 => "store_f32"
    F64 => "store_f64"
    I32_8 => "store_8"
    I32_16 => "store_16"
    I64_8 => "store_8"
    I64_16 => "store_16"
    I64_32 => "store_i32"
    // v128.store は `Memory::store_*` ではなく `@simd.v128_store` の生成形を
    // 持つ（`mem_v128_store_str`）。ここに来るのは Printer の内部不整合。
    V128 =>
      abort(
        "moon_ast: v128.store must be rendered as @simd.v128_store, not a rt.mem method",
      )
  }
}

///|
/// `@rt.mem_addr(<addr>, <offset>)` の描画（Phase 7-memory-1）。SSA lower は
/// offset 0 でも `mem_addr` を残す（Legacy `emit_addr_opt` は offset 0 で
/// 省略するが、意味は同じで、実効アドレスの u64 計算と 0x7FFFFFF0 上限の
/// 検査を常に通すため）。`offset` は u32 ビットを保持した `Int32` を
/// 符号付き `Int` リテラルとして出す（Legacy と同じ）。
fn mem_addr_str(memarg : MMemArg, addr : MExpr) -> String {
  "@rt.mem_addr(" +
  expr_str(addr, 0, false) +
  ", " +
  memarg.offset.to_string() +
  ")"
}

///|
/// Phase 10: 実効アドレス式の描画。
/// - `AddrMemAddr`: 従来どおり `@rt.mem_addr(addr, offset)`。
/// - `AddrDirect`: offset=0 なら `addr`、offset>0 なら `addr + offset`。
///   `AddrDirect` は lower 側の計画で「加算が wrap せず `mem_addr` が trap
///   しない」または「checked wrapper の境界検査が `mem_addr` の trap を
///   包含する」と証明済みのときだけ選ばれる。
fn mem_effective_addr_str(memarg : MMemArg, addr : MExpr) -> String {
  match memarg.addr_mode {
    AddrMemAddr => mem_addr_str(memarg, addr)
    AddrDirect =>
      if memarg.offset == 0 {
        expr_str(addr, 0, false)
      } else {
        let sum : MExpr = Bin(Add, addr, Lit(MI32(memarg.offset)))
        expr_str(sum, 0, false)
      }
  }
}

///|
/// Phase 10: 基本 load の `*_unchecked` メソッド名（BCE 証明済みのときだけ使う）。
fn mem_load_method_unchecked(kind : MMemLoadKind) -> String {
  match kind {
    I32 => "load_i32_unchecked"
    I64 => "load_i64_unchecked"
    F32 => "load_f32_unchecked"
    F64 => "load_f64_unchecked"
    I32S8 => "load_i8_s_unchecked"
    I32U8 => "load_i8_u_unchecked"
    I32S16 => "load_i16_s_unchecked"
    I32U16 => "load_i16_u_unchecked"
    I64S8 => "load_i64_8_s_unchecked"
    I64U8 => "load_i64_8_u_unchecked"
    I64S16 => "load_i64_16_s_unchecked"
    I64U16 => "load_i64_16_u_unchecked"
    I64S32 => "load_i64_32_s_unchecked"
    I64U32 => "load_i64_32_u_unchecked"
    _ =>
      abort(
        "moon_ast: SIMD load has no scalar unchecked method (expects @simd path)",
      )
  }
}

///|
/// Phase 10: 基本 store の `*_unchecked` メソッド名（BCE 証明済みのときだけ使う）。
fn mem_store_method_unchecked(kind : MMemStoreKind) -> String {
  match kind {
    I32 => "store_i32_unchecked"
    I64 => "store_i64_unchecked"
    F32 => "store_f32_unchecked"
    F64 => "store_f64_unchecked"
    I32_8 | I64_8 => "store_8_unchecked"
    I32_16 | I64_16 => "store_16_unchecked"
    I64_32 => "store_i32_unchecked"
    V128 =>
      abort(
        "moon_ast: v128.store has no scalar unchecked method (expects @simd path)",
      )
  }
}

///|
/// store の値式の描画。i64 の sub-width store（`i64.store8/16/32`）は
/// Legacy と同じく `.to_int()` で下位 32bit へ truncate する。
fn mem_store_value_str(kind : MMemStoreKind, value : MExpr) -> String {
  // 式展開された値（Bin/If/Lit 等）を `.to_int()` に直結すると
  // 優先順位・型エラーを起こすため、メソッドレシーバとして括弧付きで描画する。
  match kind {
    I64_8 | I64_16 | I64_32 => recv_str(value) + ".to_int()"
    _ => expr_str(value, 0, false)
  }
}

///|
/// SIMD S3a: `v128.load` の生成形（確定）。
///
/// `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)))`
///
/// - 実アクセスは `@simd.v128_load`（`FixedArray[Byte]` + `Int32` offset）。
/// - `Memory::check_v128(addr : Int) -> Int32` は 16B 幅込みの境界検査
///   （`byte_len - 16` を上限に OOB なら trap）を行い、成功時は実効アドレスを
///   `Int32` で返す。
/// - 実効アドレス計算（`mem_addr`）と境界検査は引数評価の左→右で
///   データ参照より先に行われる（bounds は 16B 幅）。
fn mem_v128_load_str(memarg : MMemArg, addr : MExpr) -> String {
  let eff = mem_effective_addr_str(memarg, addr)
  match memarg.check_mode {
    AccessChecked =>
      "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(" + eff + "))"
    AccessUnchecked => "@simd.v128_load(_w2m_mem_data, " + eff + ")"
  }
}

///|
/// SIMD S3a: `v128.store` の生成形（確定）。
///
/// `@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)), value)`
///
/// 引数は「データ → 検査済みアドレス → 値」の順に並べる。MoonBit の関数引数は
/// 左→右評価なので、アドレスの trap が値の評価より先に起きる（Wasm の
/// operand 評価順: addr → value）。
fn mem_v128_store_str(memarg : MMemArg, addr : MExpr, value : MExpr) -> String {
  let eff = mem_effective_addr_str(memarg, addr)
  let addr_str = match memarg.check_mode {
    AccessChecked => "rt.mem.check_v128(" + eff + ")"
    AccessUnchecked => eff
  }
  "@simd.v128_store(_w2m_mem_data, " +
  addr_str +
  ", " +
  expr_str(value, 0, false) +
  ")"
}

///|
/// SIMD S3b: 拡張 load / splat / zero の実 API 名と `check_bytes` に渡す
/// アクセス幅（バイト）。wasm 仕様どおり、拡張 load 6 命令
/// （load8x8_s/u・load16x4_s/u・load32x2_s/u）はすべて 8B、splat は 1/2/4/8B、
/// zero は 4/8B を読む。SIMD S3b 以外の kind は Printer の内部不整合。
fn mem_simd_load_info(kind : MMemLoadKind) -> (String, Int32) {
  match kind {
    V128Load8x8S => ("v128_load8x8_s", 8)
    V128Load8x8U => ("v128_load8x8_u", 8)
    V128Load16x4S => ("v128_load16x4_s", 8)
    V128Load16x4U => ("v128_load16x4_u", 8)
    V128Load32x2S => ("v128_load32x2_s", 8)
    V128Load32x2U => ("v128_load32x2_u", 8)
    V128Load8Splat => ("v128_load8_splat", 1)
    V128Load16Splat => ("v128_load16_splat", 2)
    V128Load32Splat => ("v128_load32_splat", 4)
    V128Load64Splat => ("v128_load64_splat", 8)
    V128Load32Zero => ("v128_load32_zero", 4)
    V128Load64Zero => ("v128_load64_zero", 8)
    _ => abort("moon_ast: not a SIMD S3b load kind")
  }
}

///|
/// SIMD S3b: 拡張 load / splat / zero の生成形（確定）。
///
/// `@simd.<api>(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>))`
///
/// - 実アクセスは `@simd.<api>`（`FixedArray[Byte]` + `Int32` offset）。
/// - `Memory::check_bytes(addr : Int, width : Int) -> Int32` は幅込みの境界
///   検査（`byte_len - width` を上限に OOB なら trap）を行い、成功時は実効
///   アドレスを `Int32` で返す。
/// - offset 0 でも `@rt.mem_addr` を残す（実効アドレス計算と 0x7FFFFFF0 上限の
///   検査を常に通す）。align は実行時効果を持たないため描画しない。
fn mem_simd_load_str(
  api : String,
  width : Int32,
  memarg : MMemArg,
  addr : MExpr,
) -> String {
  let eff = mem_effective_addr_str(memarg, addr)
  let addr_str = match memarg.check_mode {
    AccessChecked =>
      "rt.mem.check_bytes(" + eff + ", " + width.to_string() + ")"
    AccessUnchecked => eff
  }
  "@simd." + api + "(_w2m_mem_data, " + addr_str + ")"
}

///|
/// SIMD S3b: lane 幅ごとの (アクセス幅 B, lane 数, API 名のビット表記)。
/// lane 数は `v128.load8_lane` なら 16、16 なら 8、32 なら 4、64 なら 2。
fn mem_lane_info(kind : MMemLaneKind) -> (Int32, Int32, String) {
  match kind {
    Lane8 => (1, 16, "8")
    Lane16 => (2, 8, "16")
    Lane32 => (4, 4, "32")
    Lane64 => (8, 2, "64")
  }
}

///|
/// SIMD S3b: lane load の生成形（確定）。
///
/// `@simd.v128_load<8|16|32|64>_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>), vec, lane)`
///
/// 実 API の引数順は bytes → offset → value → lane。生成式の引数は
/// データ → 検査済みアドレス → ベクタ → lane の順に並び、addr → vec → lane の
/// 順で評価される（lane は即値）。Printer でも lane 範囲を検査し、不正な AST を
/// 黙って出力しない。
fn mem_lane_load_str(
  kind : MMemLaneKind,
  memarg : MMemArg,
  lane : Int32,
  addr : MExpr,
  vec : MExpr,
) -> String {
  let (width, count, bits) = mem_lane_info(kind)
  let api = "v128_load" + bits + "_lane"
  check_lane_range(lane, count, api)
  let eff = mem_effective_addr_str(memarg, addr)
  let addr_str = match memarg.check_mode {
    AccessChecked =>
      "rt.mem.check_bytes(" + eff + ", " + width.to_string() + ")"
    AccessUnchecked => eff
  }
  "@simd." +
  api +
  "(_w2m_mem_data, " +
  addr_str +
  ", " +
  expr_str(vec, 0, false) +
  ", " +
  lane.to_string() +
  ")"
}

///|
/// SIMD S3b: lane store の生成形（確定）。
///
/// `@simd.v128_store<8|16|32|64>_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>), vec, lane)`
///
/// 実 API の引数順・評価順は lane load と同じ（bytes → offset → value → lane、
/// addr → vec → lane）。境界検査が addr 側に付くため、addr の trap が vec の
/// 評価より先に起きる。
fn mem_lane_store_str(
  kind : MMemLaneKind,
  memarg : MMemArg,
  lane : Int32,
  addr : MExpr,
  vec : MExpr,
) -> String {
  let (width, count, bits) = mem_lane_info(kind)
  let api = "v128_store" + bits + "_lane"
  check_lane_range(lane, count, api)
  let eff = mem_effective_addr_str(memarg, addr)
  let addr_str = match memarg.check_mode {
    AccessChecked =>
      "rt.mem.check_bytes(" + eff + ", " + width.to_string() + ")"
    AccessUnchecked => eff
  }
  "@simd." +
  api +
  "(_w2m_mem_data, " +
  addr_str +
  ", " +
  expr_str(vec, 0, false) +
  ", " +
  lane.to_string() +
  ")"
}

///|
/// Phase 7-global: global ノードの型・添字の検査。lower は型検証と LowerError を
/// 契約するが、AST を直接組み立てるテスト・将来経路が不正なコードを黙って
/// 出さないよう、Printer でも負の添字と対象外の型を明示的に失敗させる。
/// 対象型は `I32` / `I64` / `F32` / `F64` / `V128`（wasm の scalar + v128）。
fn check_global_node(idx : Int32, ty : MType) -> Unit {
  if idx < 0 {
    abort("moon_ast: global index \{idx} is negative")
  }
  match ty {
    Int | Int64 | Float | Double | V128 => ()
    _ =>
      abort(
        "moon_ast: global #\{idx} has unsupported type \{mtype_str(ty)} (expected i32/i64/f32/f64/v128)",
      )
  }
}

///|
/// Phase 7-global: `global.get` の生成形（`rt.g_<idx>`）。`rt` は関数引数
/// `rt : @rt.Runtime`、`g_<idx>` は `Runtime` の mutable フィールド。
/// フィールド参照なので原子的な式として描画する（外側の括弧は付けない）。
fn global_get_str(idx : Int32, ty : MType) -> String {
  check_global_node(idx, ty)
  "rt.g_" + idx.to_string()
}

///|
/// 子式の描画。必要最小限の括弧だけを付ける（契約 §7.3）。
///
/// 規則:
/// - `parent_prec` より弱い結合の子には括弧を付ける。
/// - 右子が同じ優先順位のときは結合方向の曖昧さを避けるため常に括弧を付ける
///   （左結合演算子でも `a - (b - c)` / `a + (b + c)` は括弧を残す保守側）。
/// - 負の数値リテラルは演算子のオペランド位置では括弧で包む。
/// - `Var` / `Abort` / 呼び出し / フィールド / インデックス / タプルは原子式
///   （呼び出し相当）として扱い、外側の括弧を付けない。
/// - タプルは 2 個以上のみ描画可能。0 個は `()`、1 個は MoonBit に対応表記が
///   無いため明示的に abort する（黙って括弧だけにしない）。
fn expr_str(e : MExpr, parent_prec : Int32, is_right : Bool) -> String {
  match e {
    Lit(lit) => {
      let s = lit_str(lit)
      let need = match lit {
        MI32(v) => v < 0 && parent_prec > 0
        MI64(v) => v < 0L && parent_prec > 0
        _ => false
      }
      if need {
        "(" + s + ")"
      } else {
        s
      }
    }
    Var(name) => name
    Abort(msg) => "abort(" + expr_str(msg, 0, false) + ")"
    Bin(op, lhs, rhs) => {
      let (body, prec) = bin_body_str(op, lhs, rhs)
      let need = prec < parent_prec || (is_right && prec == parent_prec)
      if need {
        "(" + body + ")"
      } else {
        body
      }
    }
    // 単項演算（計数・eqz・幅変換・符号拡張）。eqz だけ Bool 式（比較と同じ
    // 優先順位）で、他はヘルパ呼び出し / メソッド連鎖の原子式。
    Un(op, operand) => {
      let (body, prec) = un_body_str(op, operand)
      let need = prec < parent_prec || (is_right && prec == parent_prec)
      if need {
        "(" + body + ")"
      } else {
        body
      }
    }
    // 比較（Bool 式）。比較は非結合なので、子に比較が来る場合は両側とも
    // 括弧を付ける（cmp_operand_str が原子式として描画する）。
    Cmp(op, lhs, rhs) => {
      let body = cmp_body_str(op, lhs, rhs)
      let need = PREC_CMP < parent_prec || (is_right && PREC_CMP == parent_prec)
      if need {
        "(" + body + ")"
      } else {
        body
      }
    }
    // 自由関数呼び出し（`@rt.i32_div_s(a, b)` 等）。callee は識別子パス
    // （`Var("@rt.i32_div_s")`）を渡す。演算文字列の組み立ては行わない。
    // 呼び出しは原子的な式として描画し、外側の括弧は付けない。
    // Phase 7-call / Phase 7-indirect: callee が識別子以外（`Index(Field(Var("rt"),
    // "fn_sig_0"), slot)` 等の関数値）のときは括弧で包む。Legacy の直接呼び出し・
    // 間接呼び出しと同じ `(rt.fn_sig_0[1])(rt, ...)` 表記になる。
    Call(callee, args) => {
      let sb = StringBuilder()
      match callee {
        Var(_) => sb.write_string(expr_str(callee, PREC_ATOM, false))
        _ => {
          sb.write_string("(")
          sb.write_string(expr_str(callee, 0, false))
          sb.write_string(")")
        }
      }
      sb.write_char('(')
      for i, arg in args {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(expr_str(arg, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    // メソッド呼び出し（`recv.name(args)`）。レシーバは原子的な式だけを
    // そのまま置き、複合式は括弧で包む。
    MethodCall(recv, name, args) => {
      let sb = StringBuilder()
      sb.write_string(recv_str(recv))
      sb.write_char('.')
      sb.write_string(name)
      sb.write_char('(')
      for i, arg in args {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(expr_str(arg, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    // 値返し if。文脈（二項演算のオペランド等）では保守的に括弧で包む。
    If(cond, then_expr, else_expr) => {
      let body = "if " +
        expr_str(cond, 0, false) +
        " { " +
        expr_str(then_expr, 0, false) +
        " } else { " +
        expr_str(else_expr, 0, false) +
        " }"
      if parent_prec > 0 {
        "(" + body + ")"
      } else {
        body
      }
    }
    Tuple(items) =>
      match items.length() {
        0 => "()"
        1 =>
          abort(
            "moon_ast: a 1-element Tuple is not representable in MoonBit (use the element directly)",
          )
        _ => {
          let sb = StringBuilder()
          sb.write_char('(')
          for i, item in items {
            if i > 0 {
              sb.write_string(", ")
            }
            sb.write_string(expr_str(item, 0, false))
          }
          sb.write_char(')')
          sb.to_string()
        }
      }
    Field(base, name) => expr_str(base, PREC_ATOM, false) + "." + name
    Index(base, index) =>
      expr_str(base, PREC_ATOM, false) + "[" + expr_str(index, 0, false) + "]"
    // break / continue は文位置専用。式の子（parent_prec > 0）としては
    // MoonBit に対応表記が無いため明示的に失敗させる。
    Break(lbl, value) => {
      if parent_prec > 0 {
        abort("moon_ast: break is only representable in statement position")
      }
      match value {
        None => "break " + label_str(lbl)
        Some(expr) => "break " + label_str(lbl) + " " + expr_str(expr, 0, false)
      }
    }
    Continue(lbl) => {
      if parent_prec > 0 {
        abort("moon_ast: continue is only representable in statement position")
      }
      "continue " + label_str(lbl)
    }
    // SIMD S2 の整数 lane 命令はすべて `@simd.*` の関数呼び出しとして描画する
    // （原子的な式なので外側の括弧は付けない）。lane の妥当性は lower が
    // LowerError で保証し、Printer も範囲外では abort する。
    SimdExtract(kind, value, lane) => simd_extract_str(kind, value, lane)
    SimdReplace(kind, value, replacement, lane) =>
      simd_replace_str(kind, value, replacement, lane)
    SimdSplat(kind, value) => simd_splat_str(kind, value)
    // bitmask は Int32（MoonBit の `Int` と同じ 32bit 符号付き）をそのまま
    // 返すため、再解釈や型変換を付けない。
    SimdBitmask(kind, value) =>
      "@simd." +
      lane_kind_str(kind) +
      "_bitmask(" +
      expr_str(value, 0, false) +
      ")"
    // all_true / any_true は Bool 式。i32 0/1 への変換は lower が
    // `@rt.b2i(...)` で行う（eqz / Cmp と同じ経路）。
    SimdAllTrue(kind, value) =>
      "@simd." +
      lane_kind_str(kind) +
      "_all_true(" +
      expr_str(value, 0, false) +
      ")"
    SimdAnyTrue(value) =>
      "@simd.v128_any_true(" + expr_str(value, 0, false) + ")"
    // SIMD S4a: bitselect の 3 引数と shuffle の 16 lane。
    // 引数は Wasm のスタック順 a → b → mask（bitselect）、a → b → lane
    // （shuffle）で描画し、評価順を入れ替えない。
    SimdBitselect(a, b, mask) => simd_bitselect_str(a, b, mask)
    SimdShuffle(lanes, a, b) => simd_shuffle_str(lanes, a, b)
    // SIMD S4b: i8x16 シフト。vec → shift の順で描画する（Wasm スタック順）。
    SimdI8x16Shift(kind, value, shift) =>
      simd_i8x16_shift_str(kind, value, shift)
    // SIMD S4d: i16x8 シフト。形状はノードで固定され、vec → shift の順で
    // 描画する（Wasm スタック順）。
    SimdI16x8Shift(kind, value, shift) =>
      simd_i16x8_shift_str(kind, value, shift)
    // SIMD S4e: i32x4 / i64x2 シフト。形状はノードで固定され、vec → shift
    // の順で描画する（Wasm スタック順）。
    SimdI32x4Shift(kind, value, shift) =>
      simd_i32x4_shift_str(kind, value, shift)
    SimdI64x2Shift(kind, value, shift) =>
      simd_i64x2_shift_str(kind, value, shift)
    // SIMD S4c: v128 整数比較。a → b の順で `@simd.<api>(a, b)` を描画する
    // （結果は V128 のマスクで、int 化しない）。
    SimdCmp(kind, a, b) => simd_cmp_str(kind, a, b)
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot。
    // すべて `@simd.*` の原子的な呼び出しとして描画する。2 入力は a → b、
    // 1 入力は v の順で、int 化・再解釈・ラッパは付けない。
    SimdNarrow(kind, a, b) => simd_narrow_str(kind, a, b)
    SimdExtend(kind, value) => simd_extend_str(kind, value)
    SimdExtMul(kind, a, b) => simd_extmul_str(kind, a, b)
    SimdExtAddPairwise(kind, value) => simd_extadd_pairwise_str(kind, value)
    SimdDot(a, b) => simd_dot_str(a, b)
    // SIMD S5a: 浮動小数点 SIMD の splat / lane / 単項 / 二項。
    // すべて `@simd.*` の原子的な呼び出しとして描画する。
    // - splat: スカラー F32/F64 をそのまま渡す（`Float::reinterpret_from_int`
    //   等の Phase 6 リテラル描画は子の `expr_str` が行う）。
    // - extract_lane: `(v, lane)`、戻り値は Float / Double そのまま。
    // - replace_lane: 実 API の `(value, replacement, lane)` 順で
    //   `(v, x, lane)` をそのまま描画する。
    // - un / bin: `@simd.<shape>_<op>(...)`。min/max と pmin/pmax の差は
    //   core 実装が持ち、Printer は 1 命令 1 呼び出しを確定させるだけ。
    SimdFloatSplat(shape, value) => simd_float_splat_str(shape, value)
    SimdFloatExtractLane(shape, value, lane) =>
      simd_float_extract_str(shape, value, lane)
    SimdFloatReplaceLane(shape, value, replacement, lane) =>
      simd_float_replace_str(shape, value, replacement, lane)
    SimdFloatUn(kind, value) => simd_float_un_str(kind, value)
    SimdFloatBin(kind, a, b) => simd_float_bin_str(kind, a, b)
    // SIMD S5b: 浮動小数点 SIMD の比較 12 命令と変換 10 命令。
    // 比較は `(a, b)` の 2 引数、変換は `(v)` の 1 引数で、結果はどちらも
    // V128 のまま（比較マスクも int 化しない）。
    SimdFloatCmp(kind, a, b) => simd_float_cmp_str(kind, a, b)
    SimdFloatConvert(kind, value) => simd_float_convert_str(kind, value)
    // Phase 7-memory-1: 基本 load。`rt.mem.load_*(@rt.mem_addr(addr, offset))`
    // は原子的な呼び出し式として描画する（`mem` は関数引数 `rt` のフィールド、
    // `mem_addr` は `@rt` パッケージの自由関数。Legacy と同じ形）。
    // addr は `mem_addr` の第 1 引数、offset は u32 ビットの Int リテラル。
    // SIMD S3a の `V128` は `@simd.v128_load(...)`、SIMD S3b の 12 kind は
    // `@simd.v128_load*` + `check_bytes` の確定形へ分岐する。
    MemLoad(kind, memarg, addr) =>
      match kind {
        V128 => mem_v128_load_str(memarg, addr)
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
        | V128Load64Zero => {
          let (api, width) = mem_simd_load_info(kind)
          mem_simd_load_str(api, width, memarg, addr)
        }
        _ => {
          let mem_method = match memarg.check_mode {
            AccessChecked => mem_load_method(kind)
            AccessUnchecked => mem_load_method_unchecked(kind)
          }
          "rt.mem." +
          mem_method +
          "(" +
          mem_effective_addr_str(memarg, addr) +
          ")"
        }
      }
    // Phase 7-memory-1: 基本 store。引数はアドレス → 値の順に並べる
    // （Wasm のスタック順。MoonBit は関数引数を左から評価するため、
    // アドレス側の trap が値側より先に起きる）。SIMD S3a の `V128` は
    // `@simd.v128_store(...)` の確定形へ分岐する。
    MemStore(kind, memarg, addr, value) =>
      match kind {
        V128 => mem_v128_store_str(memarg, addr, value)
        _ => {
          let mem_method = match memarg.check_mode {
            AccessChecked => mem_store_method(kind)
            AccessUnchecked => mem_store_method_unchecked(kind)
          }
          "rt.mem." +
          mem_method +
          "(" +
          mem_effective_addr_str(memarg, addr) +
          ", " +
          mem_store_value_str(kind, value) +
          ")"
        }
      }
    // SIMD S3b: lane load / lane store。addr → vec → lane の順に引数を並べ、
    // lane は即値として渡す（実 API の引数順 bytes → offset → value → lane）。
    MemLoadLane(kind, memarg, lane, addr, vec) =>
      mem_lane_load_str(kind, memarg, lane, addr, vec)
    MemStoreLane(kind, memarg, lane, addr, vec) =>
      mem_lane_store_str(kind, memarg, lane, addr, vec)
    // Phase 7-global: `global.get` は `rt.g_<idx>` のフィールド参照として
    // 描画する（原子的な式。括弧・評価順は既存規則のまま）。
    GlobalGet(idx, ty) => global_get_str(idx, ty)
    EhTagRef(tag) => "rt.eh_tags[" + tag.to_string() + "]"
    EhThrown(tag_expr, payloads, skip_expr) => {
      let sb = StringBuilder()
      sb.write_string("@rt.Thrown(")
      sb.write_string(expr_str(tag_expr, 0, false))
      sb.write_string(", [")
      for i, pair in payloads {
        if i > 0 {
          sb.write_string(", ")
        }
        let (ty, val) = pair
        let ctor = eh_payload_ctor(ty)
        sb.write_string("@rt." + ctor + "(" + expr_str(val, 0, false) + ")")
      }
      sb.write_string("], ")
      sb.write_string(expr_str(skip_expr, 0, false))
      sb.write_char(')')
      sb.to_string()
    }
    EhThrownForward(tag_var, args_var, skip_expr) =>
      "@rt.Thrown(" +
      tag_var +
      ", " +
      args_var +
      ", " +
      expr_str(skip_expr, 0, false) +
      ")"
    EhTagMatchIndex(tag_var) =>
      "if " +
      tag_var +
      ".index >= 0 && " +
      tag_var +
      ".index < rt.eh_tags.length() && physical_equal(" +
      tag_var +
      ".identity, rt.eh_tags[" +
      tag_var +
      ".index].identity) { " +
      tag_var +
      ".index } else { -1 }"
    EhUnpackPayload(args_var, index, ty) => {
      let ctor = eh_payload_ctor(ty)
      "match " +
      args_var +
      "[" +
      index.to_string() +
      "] { @rt." +
      ctor +
      "(v) => v; _ => abort(\"exception payload mismatch\") }"
    }
  }
}

///|
fn eh_payload_ctor(ty : MType) -> String {
  match ty {
    Int => "PayloadI32"
    Int64 => "PayloadI64"
    Float => "PayloadF32"
    Double => "PayloadF64"
    _ => "PayloadI32"
  }
}

///|
fn indent_str(n : Int32) -> String {
  let capped = if n <= 0 { 0 } else if n > 24 { 24 } else { n }
  let sb = StringBuilder(capacity=capped)
  for i = 0; i < capped; i = i + 1 {
    sb.write_char(' ')
  }
  sb.to_string()
}

///|
fn expr_can_raise_wasm(e : MExpr) -> Bool {
  match e {
    Lit(_)
    | Var(_)
    | Continue(_)
    | GlobalGet(_, _)
    | EhTagRef(_)
    | EhTagMatchIndex(_)
    | EhUnpackPayload(_, _, _) => false
    Un(_, a)
    | Abort(a)
    | Field(a, _)
    | SimdExtract(_, a, _)
    | SimdSplat(_, a)
    | SimdBitmask(_, a)
    | SimdAllTrue(_, a)
    | SimdAnyTrue(a)
    | SimdExtend(_, a)
    | SimdExtAddPairwise(_, a)
    | SimdFloatSplat(_, a)
    | SimdFloatExtractLane(_, a, _)
    | SimdFloatUn(_, a)
    | SimdFloatConvert(_, a)
    | MemLoad(_, _, a)
    | EhThrownForward(_, _, a) => expr_can_raise_wasm(a)
    Bin(_, a, b)
    | Cmp(_, a, b)
    | Index(a, b)
    | SimdReplace(_, a, b, _)
    | SimdShuffle(_, a, b)
    | SimdI8x16Shift(_, a, b)
    | SimdI16x8Shift(_, a, b)
    | SimdI32x4Shift(_, a, b)
    | SimdI64x2Shift(_, a, b)
    | SimdCmp(_, a, b)
    | SimdNarrow(_, a, b)
    | SimdExtMul(_, a, b)
    | SimdDot(a, b)
    | SimdFloatReplaceLane(_, a, b, _)
    | SimdFloatBin(_, a, b)
    | SimdFloatCmp(_, a, b)
    | MemStore(_, _, a, b)
    | MemLoadLane(_, _, _, a, b)
    | MemStoreLane(_, _, _, a, b) =>
      expr_can_raise_wasm(a) || expr_can_raise_wasm(b)
    If(c, t, f) | SimdBitselect(c, t, f) =>
      expr_can_raise_wasm(c) || expr_can_raise_wasm(t) || expr_can_raise_wasm(f)
    Break(_, Some(v)) => expr_can_raise_wasm(v)
    Break(_, None) => false
    Call(callee, args) => {
      match callee {
        Var(name) =>
          if !name.has_prefix("@rt.") &&
            !name.has_prefix("@simd.") &&
            !name.has_prefix("_w2m_") {
            return true
          }
        _ => return true
      }
      for a in args {
        if expr_can_raise_wasm(a) {
          return true
        }
      }
      false
    }
    MethodCall(recv, _, args) => {
      if expr_can_raise_wasm(recv) {
        return true
      }
      for a in args {
        if expr_can_raise_wasm(a) {
          return true
        }
      }
      false
    }
    Tuple(items) => {
      for it in items {
        if expr_can_raise_wasm(it) {
          return true
        }
      }
      false
    }
    EhThrown(t, payloads, s) => {
      if expr_can_raise_wasm(t) || expr_can_raise_wasm(s) {
        return true
      }
      for p in payloads {
        if expr_can_raise_wasm(p.1) {
          return true
        }
      }
      false
    }
  }
}

///|
priv enum RaiseFrameKind {
  RaiseRoot
  RaiseOr
  RaiseTryBody(Array[MStmt])
}

///|
priv struct RaiseFrame {
  stmts : Array[MStmt]
  mut idx : Int32
  kind : RaiseFrameKind
}

///|
fn stmts_can_raise_wasm(root : Array[MStmt]) -> Bool {
  let frames : Array[RaiseFrame] = [{ stmts: root, idx: 0, kind: RaiseRoot, }]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.stmts.length() {
      let done = frames.pop().unwrap()
      match done.kind {
        RaiseRoot => return false
        RaiseOr | RaiseTryBody(_) => ()
      }
      continue
    }
    let stmt = frame.stmts[frame.idx]
    frame.idx += 1
    let mut raised = false
    match stmt {
      Raise(_) => raised = true
      Let(_, e) | Expr(e) | GlobalSet(_, _, e) =>
        raised = expr_can_raise_wasm(e)
      Return(Some(e)) => raised = expr_can_raise_wasm(e)
      Return(None) => ()
      LetMut(binds) =>
        for b in binds {
          if expr_can_raise_wasm(b.expr) {
            raised = true
            break
          }
        }
      Assign(l, r) => raised = expr_can_raise_wasm(l) || expr_can_raise_wasm(r)
      If(c, t, f) =>
        if expr_can_raise_wasm(c) {
          raised = true
        } else {
          frames.push({ stmts: f, idx: 0, kind: RaiseOr, })
          frames.push({ stmts: t, idx: 0, kind: RaiseOr, })
        }
      IfOnly(c, t) =>
        if expr_can_raise_wasm(c) {
          raised = true
        } else {
          frames.push({ stmts: t, idx: 0, kind: RaiseOr, })
        }
      Match(s, arms, def_s) =>
        if expr_can_raise_wasm(s) {
          raised = true
        } else {
          frames.push({ stmts: def_s, idx: 0, kind: RaiseOr, })
          for i = arms.length() - 1; i >= 0; i = i - 1 {
            frames.push({ stmts: arms[i].1, idx: 0, kind: RaiseOr, })
          }
        }
      While(c, b) =>
        if expr_can_raise_wasm(c) {
          raised = true
        } else {
          frames.push({ stmts: b, idx: 0, kind: RaiseOr, })
        }
      LabeledWhile(_, b) | LabeledBlock(_, b) =>
        frames.push({ stmts: b, idx: 0, kind: RaiseOr, })
      TryThrown(t, _, _, _, h) =>
        frames.push({ stmts: t, idx: 0, kind: RaiseTryBody(h), })
    }
    while raised {
      let done = frames.pop().unwrap()
      match done.kind {
        RaiseRoot => return true
        RaiseOr => ()
        RaiseTryBody(h) => {
          raised = false
          frames.push({ stmts: h, idx: 0, kind: RaiseOr, })
        }
      }
    }
  }
  false
}

///|
priv enum PrintWork {
  PStmts(Array[MStmt], Int32, Int32)
  PText(String)
}

///|
/// 文の並びを 1 段深いインデントで反復描画する。
fn stmt_lines_block(
  sb : StringBuilder,
  root_stmts : Array[MStmt],
  root_indent : Int32,
) -> Unit {
  let work : Array[PrintWork] = [PStmts(root_stmts, 0, root_indent)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      PText(text) => {
        let _ = work.pop()
        sb.write_string(text)
      }
      PStmts(stmts, idx, indent) => {
        if idx >= stmts.length() {
          let _ = work.pop()
          continue
        }
        work[top] = PStmts(stmts, idx + 1, indent)
        let stmt = stmts[idx]
        let pad = indent_str(indent)
        match stmt {
          Let(name, expr) =>
            sb.write_string(
              pad + "let " + name + " = " + expr_str(expr, 0, false) + "\n",
            )
          // 可変 bind: 1 bind = 1 行（`let mut <name> : <T> = <expr>`）。
          // 空配列は何も出さない（決定論的）。
          LetMut(binds) =>
            for b in binds {
              sb.write_string(
                pad +
                "let mut " +
                b.name +
                " : " +
                mtype_str(b.ty) +
                " = " +
                expr_str(b.expr, 0, false) +
                "\n",
              )
            }
          Assign(lhs, rhs) =>
            sb.write_string(
              pad +
              expr_str(lhs, 0, false) +
              " = " +
              expr_str(rhs, 0, false) +
              "\n",
            )
          Expr(expr) => sb.write_string(pad + expr_str(expr, 0, false) + "\n")
          If(cond, then_stmts, else_stmts) => {
            sb.write_string(pad + "if " + expr_str(cond, 0, false) + " {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(else_stmts, 0, indent + 2))
            work.push(PText(pad + "} else {\n"))
            work.push(PStmts(then_stmts, 0, indent + 2))
          }
          IfOnly(cond, then_stmts) => {
            sb.write_string(pad + "if " + expr_str(cond, 0, false) + " {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(then_stmts, 0, indent + 2))
          }
          Match(scrut, arms, default_stmts) => {
            sb.write_string(pad + "match " + expr_str(scrut, 0, false) + " {\n")
            let arm_pad = indent_str(indent + 2)
            work.push(PText(pad + "}\n"))
            work.push(PText(arm_pad + "}\n"))
            work.push(PStmts(default_stmts, 0, indent + 4))
            work.push(PText(arm_pad + "_ => {\n"))
            for i = arms.length() - 1; i >= 0; i = i - 1 {
              let (cases, body) = arms[i]
              let hdr = StringBuilder()
              hdr.write_string(arm_pad)
              for j, c in cases {
                if j > 0 {
                  hdr.write_string(" | ")
                }
                hdr.write_string(c.to_string())
              }
              hdr.write_string(" => {\n")
              work.push(PText(arm_pad + "}\n"))
              work.push(PStmts(body, 0, indent + 4))
              work.push(PText(hdr.to_string()))
            }
          }
          While(cond, body) => {
            sb.write_string(pad + "while " + expr_str(cond, 0, false) + " {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          LabeledWhile(lbl, body) => {
            sb.write_string(pad + label_str(lbl) + ": while true {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          LabeledBlock(lbl, body) => {
            sb.write_string(pad + label_str(lbl) + ": {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          Return(None) => sb.write_string(pad + "return\n")
          Return(Some(expr)) =>
            sb.write_string(pad + "return " + expr_str(expr, 0, false) + "\n")
          // Phase 7-global: `global.set` は `rt.g_<idx> = <value>` の代入文として
          // 描画する。右辺は文脈なしの式（`expr_str(value, 0, false)`）で、
          // 評価順・括弧規則は既存の代入文と同じ。
          GlobalSet(idx, ty, value) =>
            sb.write_string(
              pad +
              global_get_str(idx, ty) +
              " = " +
              expr_str(value, 0, false) +
              "\n",
            )
          Raise(expr) =>
            sb.write_string(pad + "raise " + expr_str(expr, 0, false) + "\n")
          TryThrown(try_body, tag_var, args_var, skip_var, handler) =>
            if !stmts_can_raise_wasm(try_body) {
              work.push(PStmts(try_body, 0, indent))
            } else {
              sb.write_string(pad + "try {\n")
              work.push(PText(pad + "}\n"))
              work.push(
                PText(pad + "  _ => abort(\"unreachable exception\")\n"),
              )
              work.push(PText(pad + "  }\n"))
              work.push(PStmts(handler, 0, indent + 4))
              work.push(
                PText(
                  pad +
                  "} catch {\n" +
                  pad +
                  "  @rt.Thrown(" +
                  tag_var +
                  ", " +
                  args_var +
                  ", " +
                  skip_var +
                  ") => {\n",
                ),
              )
              work.push(PStmts(try_body, 0, indent + 2))
            }
        }
      }
    }
  }
}

///|
/// Pretty Printer。AST から決定的にソース文字列を生成する唯一の場所。
///
/// 出力形式（生成フォーマット契約）:
/// - `doc` の各行 → `///|` → 1 行シグネチャ
///   `pub fn <name>(rt : @rt.Runtime, p_0 : T, ...) -> R {`
/// - 本体は 2 スペース、末尾 `}` + 改行 1 個。
/// - 関数間の空行は出さない（呼び出し側の連結規則に合わせる）。
pub fn print_func(f : MFunc) -> String {
  print_func_with_raise(f, None)
}

///|
pub fn print_func_with_raise(f : MFunc, raise_ty : String?) -> String {
  let sb = StringBuilder()
  for line in f.doc {
    sb.write_string(line + "\n")
  }
  sb.write_string("///|\n")
  sb.write_string("pub fn " + f.name + "(rt : @rt.Runtime")
  for pair in f.params {
    let (name, ty) = pair
    sb.write_string(", " + name + " : " + mtype_str(ty))
  }
  let raise_suffix = match raise_ty {
    Some(ty) => " raise " + ty
    None => ""
  }
  sb.write_string(") -> " + mtype_str(f.result) + raise_suffix + " {\n")
  stmt_lines_block(sb, f.body, 2)
  sb.write_string("}\n")
  sb.to_string()
}
