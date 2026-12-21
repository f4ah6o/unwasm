///|
/// SIMD lane/整数命令の shape 名（wasm 命令の接頭辞と同じ小文字表記）。
/// extract の S/U は命令名の末尾で区別するため、ここでは幅だけを返す。
fn lane_shape_name(shape : LaneShape) -> String {
  match shape {
    I8x16S | I8x16U => "i8x16"
    I16x8S | I16x8U => "i16x8"
    I32x4 => "i32x4"
    I64x2 => "i64x2"
  }
}

///|
/// extract_lane の wasm mnemonic（S/U を区別する）。
fn lane_shape_extract_mnemonic(shape : LaneShape) -> String {
  match shape {
    I8x16S => "i8x16.extract_lane_s"
    I8x16U => "i8x16.extract_lane_u"
    I16x8S => "i16x8.extract_lane_s"
    I16x8U => "i16x8.extract_lane_u"
    I32x4 => "i32x4.extract_lane"
    I64x2 => "i64x2.extract_lane"
  }
}

///|
/// S3b の拡張 load（widen load）の wasm mnemonic 接尾辞
/// （`v128.load8x8_s` の `8x8_s` 部分）。
fn extend_kind_suffix(kind : ExtendKind) -> String {
  match kind {
    I8x8S => "8x8_s"
    I8x8U => "8x8_u"
    I16x4S => "16x4_s"
    I16x4U => "16x4_u"
    I32x2S => "32x2_s"
    I32x2U => "32x2_u"
  }
}

///|
/// S3b のメモリ命令の lane 幅の wasm mnemonic 表記（8/16/32/64）。
fn lane_width_name(width : LaneWidth) -> String {
  match width {
    W8 => "8"
    W16 => "16"
    W32 => "32"
    W64 => "64"
  }
}

///|
/// S4b の i8x16 単項演算の wasm mnemonic 接尾辞（`i8x16.abs` の `abs` 部分）。
fn i8x16_un_op_name(op : I8x16UnOp) -> String {
  match op {
    Abs => "abs"
    Neg => "neg"
    Popcnt => "popcnt"
  }
}

///|
/// S4b のベクタ shift の wasm mnemonic 接尾辞（`i8x16.shl` の `shl` 部分）。
fn shift_kind_suffix(kind : ShiftKind) -> String {
  match kind {
    Shl => "shl"
    ShrS => "shr_s"
    ShrU => "shr_u"
  }
}

///|
/// S4b の i8x16 二項整数演算の wasm mnemonic 接尾辞（`i8x16.add_sat_s` の
/// `add_sat_s` 部分）。
fn i8x16_bin_op_name(op : I8x16BinOp) -> String {
  match op {
    Add => "add"
    AddSatS => "add_sat_s"
    AddSatU => "add_sat_u"
    Sub => "sub"
    SubSatS => "sub_sat_s"
    SubSatU => "sub_sat_u"
    MinS => "min_s"
    MinU => "min_u"
    MaxS => "max_s"
    MaxU => "max_u"
    AvgrU => "avgr_u"
  }
}

///|
/// S4d の i16x8 単項演算の wasm mnemonic 接尾辞（`i16x8.abs` の `abs` 部分）。
fn i16x8_un_op_name(op : I16x8UnOp) -> String {
  match op {
    Abs => "abs"
    Neg => "neg"
  }
}

///|
/// S4d の i16x8 二項整数演算の wasm mnemonic 接尾辞（`i16x8.add_sat_s` の
/// `add_sat_s` 部分）。
fn i16x8_bin_op_name(op : I16x8BinOp) -> String {
  match op {
    Q15MulrSatS => "q15mulr_sat_s"
    Add => "add"
    AddSatS => "add_sat_s"
    AddSatU => "add_sat_u"
    Sub => "sub"
    SubSatS => "sub_sat_s"
    SubSatU => "sub_sat_u"
    Mul => "mul"
    MinS => "min_s"
    MinU => "min_u"
    MaxS => "max_s"
    MaxU => "max_u"
    AvgrU => "avgr_u"
  }
}

///|
/// S4e の i32x4 単項演算の wasm mnemonic 接尾辞（`i32x4.abs` の `abs` 部分）。
fn i32x4_un_op_name(op : I32x4UnOp) -> String {
  match op {
    Abs => "abs"
    Neg => "neg"
  }
}

///|
/// S4e の i32x4 二項整数演算の wasm mnemonic 接尾辞（`i32x4.min_s` の
/// `min_s` 部分）。
fn i32x4_bin_op_name(op : I32x4BinOp) -> String {
  match op {
    Add => "add"
    Sub => "sub"
    Mul => "mul"
    MinS => "min_s"
    MinU => "min_u"
    MaxS => "max_s"
    MaxU => "max_u"
  }
}

///|
/// S4e の i64x2 単項演算の wasm mnemonic 接尾辞（`i64x2.abs` の `abs` 部分）。
fn i64x2_un_op_name(op : I64x2UnOp) -> String {
  match op {
    Abs => "abs"
    Neg => "neg"
  }
}

///|
/// S4e の i64x2 二項整数演算の wasm mnemonic 接尾辞（`i64x2.mul` の `mul`
/// 部分）。
fn i64x2_bin_op_name(op : I64x2BinOp) -> String {
  match op {
    Add => "add"
    Sub => "sub"
    Mul => "mul"
  }
}

///|
/// S4c の整数比較の shape 名（wasm 命令の接頭辞 "i8x16"/"i16x8"/"i32x4"/
/// "i64x2"）。
fn v128_cmp_shape_name(kind : V128CmpKind) -> String {
  match kind {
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
/// S4c の整数比較の演算子名（`i8x16.lt_s` の `lt_s` 部分）。
fn v128_cmp_op_name(kind : V128CmpKind) -> String {
  match kind {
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
/// S4c の整数比較の wasm mnemonic 全体（`i8x16.eq` 〜 `i64x2.ge_s`）。
fn v128_cmp_mnemonic(kind : V128CmpKind) -> String {
  v128_cmp_shape_name(kind) + "." + v128_cmp_op_name(kind)
}

///|
/// S4f の narrow（飽和変換）の wasm mnemonic 全体
/// （`i8x16.narrow_i16x8_s` 〜 `i16x8.narrow_i32x4_u`）。
fn v128_narrow_mnemonic(kind : V128NarrowKind) -> String {
  match kind {
    I8x16I16x8S => "i8x16.narrow_i16x8_s"
    I8x16I16x8U => "i8x16.narrow_i16x8_u"
    I16x8I32x4S => "i16x8.narrow_i32x4_s"
    I16x8I32x4U => "i16x8.narrow_i32x4_u"
  }
}

///|
/// S4f の extend（整数幅拡張）の wasm mnemonic 全体
/// （`i16x8.extend_low_i8x16_s` 等 12 命令）。
fn v128_extend_mnemonic(kind : V128ExtendKind) -> String {
  match kind {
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
/// S4f の extmul（拡張乗算）の wasm mnemonic 全体
/// （`i16x8.extmul_low_i8x16_s` 等 12 命令）。
fn v128_extmul_mnemonic(kind : V128ExtMulKind) -> String {
  match kind {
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
/// S4f の extadd_pairwise（隣接ペアの拡張加算）の wasm mnemonic 全体
/// （`i16x8.extadd_pairwise_i8x16_s` 〜 `i32x4.extadd_pairwise_i16x8_u`）。
fn v128_extadd_mnemonic(kind : V128ExtAddKind) -> String {
  match kind {
    I16x8I8x16S => "i16x8.extadd_pairwise_i8x16_s"
    I16x8I8x16U => "i16x8.extadd_pairwise_i8x16_u"
    I32x4I16x8S => "i32x4.extadd_pairwise_i16x8_s"
    I32x4I16x8U => "i32x4.extadd_pairwise_i16x8_u"
  }
}

///|
/// S5a の浮動小数点ベクタ命令の shape 名（wasm 命令の接頭辞 "f32x4"/"f64x2"）。
fn v128_float_shape_name(shape : V128FloatShape) -> String {
  match shape {
    F32x4 => "f32x4"
    F64x2 => "f64x2"
  }
}

///|
/// S5a の浮動小数点ベクタ単項演算の wasm mnemonic 接尾辞
/// （`f32x4.abs` の `abs` 部分）。
fn float_un_op_name(op : FloatUnOp) -> String {
  match op {
    Abs => "abs"
    Neg => "neg"
    Sqrt => "sqrt"
    Ceil => "ceil"
    Floor => "floor"
    Trunc => "trunc"
    Nearest => "nearest"
  }
}

///|
/// S5a の浮動小数点ベクタ二項演算の wasm mnemonic 接尾辞
/// （`f32x4.add` の `add` 部分）。
fn float_bin_op_name(op : FloatBinOp) -> String {
  match op {
    Add => "add"
    Sub => "sub"
    Mul => "mul"
    Div => "div"
    Min => "min"
    Max => "max"
    Pmin => "pmin"
    Pmax => "pmax"
  }
}

///|
/// S5b の浮動小数点ベクタ比較の wasm mnemonic 接尾辞
/// （`f32x4.eq` の `eq` 部分）。
fn float_cmp_op_name(op : FloatCmpOp) -> String {
  match op {
    Eq => "eq"
    Ne => "ne"
    Lt => "lt"
    Gt => "gt"
    Le => "le"
    Ge => "ge"
  }
}

///|
/// S5b の浮動小数点ベクタ変換 10 命令の wasm mnemonic 全体
/// （`f32x4.demote_f64x2_zero` 〜 `f64x2.convert_low_i32x4_u`）。
fn v128_convert_mnemonic(kind : V128ConvertKind) -> String {
  match kind {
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
/// Wasm 命令の mnemonic（統計・フォールバック理由・strict エラー用）。
///
/// `ast.mbt` の `Instr` 全 variant に対応する。SIMD は S1 の 3 命令
/// （`v128.const`/`v128.xor`/`i32x4.extract_lane`）、S2 の整数 lane 命令 23、
/// S3a の `v128.load`/`v128.store`、S3b のメモリ 20 命令を含む
/// （`i32x4.extract_lane` は S1 の
/// `I32x4ExtractLane` から S2 の `V128ExtractLane(I32x4, lane)` へ統合した）。
/// フォールバック理由キーの
/// `<mnemonic>@<instr_index>` と `ssa_op_counts` のキーはこの表に従う。
fn instr_mnemonic(instr : Instr) -> String {
  match instr {
    Unreachable => "unreachable"
    Nop => "nop"
    Block(_, _) => "block"
    Loop(_, _) => "loop"
    If(_, _, _) => "if"
    Br(_) => "br"
    BrIf(_) => "br_if"
    BrTable(_, _) => "br_table"
    Return => "return"
    Call(_) => "call"
    CallIndirect(_, _) => "call_indirect"
    LegacyTry(_, _, _, _) => "try"
    Throw(_) => "throw"
    Rethrow(_) => "rethrow"
    RefNull(_) => "ref.null"
    RefIsNull => "ref.is_null"
    RefFunc(_) => "ref.func"
    Drop => "drop"
    Select(_) => "select"
    LocalGet(_) => "local.get"
    LocalSet(_) => "local.set"
    LocalTee(_) => "local.tee"
    GlobalGet(_) => "global.get"
    GlobalSet(_) => "global.set"
    TableGet(_) => "table.get"
    TableSet(_) => "table.set"
    TableInit(_, _) => "table.init"
    ElemDrop(_) => "elem.drop"
    TableCopy(_, _) => "table.copy"
    TableGrow(_) => "table.grow"
    TableSize(_) => "table.size"
    TableFill(_) => "table.fill"
    I32Load(_) => "i32.load"
    I64Load(_) => "i64.load"
    F32Load(_) => "f32.load"
    F64Load(_) => "f64.load"
    I32Load8S(_) => "i32.load8_s"
    I32Load8U(_) => "i32.load8_u"
    I32Load16S(_) => "i32.load16_s"
    I32Load16U(_) => "i32.load16_u"
    I64Load8S(_) => "i64.load8_s"
    I64Load8U(_) => "i64.load8_u"
    I64Load16S(_) => "i64.load16_s"
    I64Load16U(_) => "i64.load16_u"
    I64Load32S(_) => "i64.load32_s"
    I64Load32U(_) => "i64.load32_u"
    I32Store(_) => "i32.store"
    I64Store(_) => "i64.store"
    F32Store(_) => "f32.store"
    F64Store(_) => "f64.store"
    I32Store8(_) => "i32.store8"
    I32Store16(_) => "i32.store16"
    I64Store8(_) => "i64.store8"
    I64Store16(_) => "i64.store16"
    I64Store32(_) => "i64.store32"
    MemorySize(_) => "memory.size"
    MemoryGrow(_) => "memory.grow"
    MemoryInit(_, _) => "memory.init"
    DataDrop(_) => "data.drop"
    MemoryCopy(_, _) => "memory.copy"
    MemoryFill(_) => "memory.fill"
    I32Const(_) => "i32.const"
    I64Const(_) => "i64.const"
    F32Const(_) => "f32.const"
    F64Const(_) => "f64.const"
    I32Eqz => "i32.eqz"
    I32Eq => "i32.eq"
    I32Ne => "i32.ne"
    I32LtS => "i32.lt_s"
    I32LtU => "i32.lt_u"
    I32GtS => "i32.gt_s"
    I32GtU => "i32.gt_u"
    I32LeS => "i32.le_s"
    I32LeU => "i32.le_u"
    I32GeS => "i32.ge_s"
    I32GeU => "i32.ge_u"
    I64Eqz => "i64.eqz"
    I64Eq => "i64.eq"
    I64Ne => "i64.ne"
    I64LtS => "i64.lt_s"
    I64LtU => "i64.lt_u"
    I64GtS => "i64.gt_s"
    I64GtU => "i64.gt_u"
    I64LeS => "i64.le_s"
    I64LeU => "i64.le_u"
    I64GeS => "i64.ge_s"
    I64GeU => "i64.ge_u"
    F32Eq => "f32.eq"
    F32Ne => "f32.ne"
    F32Lt => "f32.lt"
    F32Gt => "f32.gt"
    F32Le => "f32.le"
    F32Ge => "f32.ge"
    F64Eq => "f64.eq"
    F64Ne => "f64.ne"
    F64Lt => "f64.lt"
    F64Gt => "f64.gt"
    F64Le => "f64.le"
    F64Ge => "f64.ge"
    I32Clz => "i32.clz"
    I32Ctz => "i32.ctz"
    I32Popcnt => "i32.popcnt"
    I32Add => "i32.add"
    I32Sub => "i32.sub"
    I32Mul => "i32.mul"
    I32DivS => "i32.div_s"
    I32DivU => "i32.div_u"
    I32RemS => "i32.rem_s"
    I32RemU => "i32.rem_u"
    I32And => "i32.and"
    I32Or => "i32.or"
    I32Xor => "i32.xor"
    I32Shl => "i32.shl"
    I32ShrS => "i32.shr_s"
    I32ShrU => "i32.shr_u"
    I32Rotl => "i32.rotl"
    I32Rotr => "i32.rotr"
    I64Clz => "i64.clz"
    I64Ctz => "i64.ctz"
    I64Popcnt => "i64.popcnt"
    I64Add => "i64.add"
    I64Sub => "i64.sub"
    I64Mul => "i64.mul"
    I64DivS => "i64.div_s"
    I64DivU => "i64.div_u"
    I64RemS => "i64.rem_s"
    I64RemU => "i64.rem_u"
    I64And => "i64.and"
    I64Or => "i64.or"
    I64Xor => "i64.xor"
    I64Shl => "i64.shl"
    I64ShrS => "i64.shr_s"
    I64ShrU => "i64.shr_u"
    I64Rotl => "i64.rotl"
    I64Rotr => "i64.rotr"
    F32Abs => "f32.abs"
    F32Neg => "f32.neg"
    F32Ceil => "f32.ceil"
    F32Floor => "f32.floor"
    F32Trunc => "f32.trunc"
    F32Nearest => "f32.nearest"
    F32Sqrt => "f32.sqrt"
    F32Add => "f32.add"
    F32Sub => "f32.sub"
    F32Mul => "f32.mul"
    F32Div => "f32.div"
    F32Min => "f32.min"
    F32Max => "f32.max"
    F32Copysign => "f32.copysign"
    F64Abs => "f64.abs"
    F64Neg => "f64.neg"
    F64Ceil => "f64.ceil"
    F64Floor => "f64.floor"
    F64Trunc => "f64.trunc"
    F64Nearest => "f64.nearest"
    F64Sqrt => "f64.sqrt"
    F64Add => "f64.add"
    F64Sub => "f64.sub"
    F64Mul => "f64.mul"
    F64Div => "f64.div"
    F64Min => "f64.min"
    F64Max => "f64.max"
    F64Copysign => "f64.copysign"
    I32WrapI64 => "i32.wrap_i64"
    I32TruncF32S => "i32.trunc_f32_s"
    I32TruncF32U => "i32.trunc_f32_u"
    I32TruncF64S => "i32.trunc_f64_s"
    I32TruncF64U => "i32.trunc_f64_u"
    I64ExtendI32S => "i64.extend_i32_s"
    I64ExtendI32U => "i64.extend_i32_u"
    I64TruncF32S => "i64.trunc_f32_s"
    I64TruncF32U => "i64.trunc_f32_u"
    I64TruncF64S => "i64.trunc_f64_s"
    I64TruncF64U => "i64.trunc_f64_u"
    F32ConvertI32S => "f32.convert_i32_s"
    F32ConvertI32U => "f32.convert_i32_u"
    F32ConvertI64S => "f32.convert_i64_s"
    F32ConvertI64U => "f32.convert_i64_u"
    F32DemoteF64 => "f32.demote_f64"
    F64ConvertI32S => "f64.convert_i32_s"
    F64ConvertI32U => "f64.convert_i32_u"
    F64ConvertI64S => "f64.convert_i64_s"
    F64ConvertI64U => "f64.convert_i64_u"
    F64PromoteF32 => "f64.promote_f32"
    I32ReinterpretF32 => "i32.reinterpret_f32"
    I64ReinterpretF64 => "i64.reinterpret_f64"
    F32ReinterpretI32 => "f32.reinterpret_i32"
    F64ReinterpretI64 => "f64.reinterpret_i64"
    I32Extend8S => "i32.extend8s"
    I32Extend16S => "i32.extend16s"
    I64Extend8S => "i64.extend8s"
    I64Extend16S => "i64.extend16s"
    I64Extend32S => "i64.extend32s"
    I32TruncSatF32S => "i32.trunc_sat_f32_s"
    I32TruncSatF32U => "i32.trunc_sat_f32_u"
    I32TruncSatF64S => "i32.trunc_sat_f64_s"
    I32TruncSatF64U => "i32.trunc_sat_f64_u"
    I64TruncSatF32S => "i64.trunc_sat_f32_s"
    I64TruncSatF32U => "i64.trunc_sat_f32_u"
    I64TruncSatF64S => "i64.trunc_sat_f64_s"
    I64TruncSatF64U => "i64.trunc_sat_f64_u"
    MemoryAtomicNotify(_) => "memory.atomic.notify"
    MemoryAtomicWait32(_) => "memory.atomic.wait32"
    MemoryAtomicWait64(_) => "memory.atomic.wait64"
    AtomicFence => "atomic.fence"
    I32AtomicLoad(_) => "i32.atomic.load"
    I64AtomicLoad(_) => "i64.atomic.load"
    I32AtomicLoad8U(_) => "i32.atomic.load8_u"
    I32AtomicLoad16U(_) => "i32.atomic.load16_u"
    I64AtomicLoad8U(_) => "i64.atomic.load8_u"
    I64AtomicLoad16U(_) => "i64.atomic.load16_u"
    I64AtomicLoad32U(_) => "i64.atomic.load32_u"
    I32AtomicStore(_) => "i32.atomic.store"
    I64AtomicStore(_) => "i64.atomic.store"
    I32AtomicStore8(_) => "i32.atomic.store8"
    I32AtomicStore16(_) => "i32.atomic.store16"
    I64AtomicStore8(_) => "i64.atomic.store8"
    I64AtomicStore16(_) => "i64.atomic.store16"
    I64AtomicStore32(_) => "i64.atomic.store32"
    I32AtomicRmwAdd(_) => "i32.atomic.rmw.add"
    I64AtomicRmwAdd(_) => "i64.atomic.rmw.add"
    I32AtomicRmw8AddU(_) => "i32.atomic.rmw8.add_u"
    I32AtomicRmw16AddU(_) => "i32.atomic.rmw16.add_u"
    I64AtomicRmw8AddU(_) => "i64.atomic.rmw8.add_u"
    I64AtomicRmw16AddU(_) => "i64.atomic.rmw16.add_u"
    I64AtomicRmw32AddU(_) => "i64.atomic.rmw32.add_u"
    I32AtomicRmwSub(_) => "i32.atomic.rmw.sub"
    I64AtomicRmwSub(_) => "i64.atomic.rmw.sub"
    I32AtomicRmw8SubU(_) => "i32.atomic.rmw8.sub_u"
    I32AtomicRmw16SubU(_) => "i32.atomic.rmw16.sub_u"
    I64AtomicRmw8SubU(_) => "i64.atomic.rmw8.sub_u"
    I64AtomicRmw16SubU(_) => "i64.atomic.rmw16.sub_u"
    I64AtomicRmw32SubU(_) => "i64.atomic.rmw32.sub_u"
    I32AtomicRmwAnd(_) => "i32.atomic.rmw.and"
    I64AtomicRmwAnd(_) => "i64.atomic.rmw.and"
    I32AtomicRmw8AndU(_) => "i32.atomic.rmw8.and_u"
    I32AtomicRmw16AndU(_) => "i32.atomic.rmw16.and_u"
    I64AtomicRmw8AndU(_) => "i64.atomic.rmw8.and_u"
    I64AtomicRmw16AndU(_) => "i64.atomic.rmw16.and_u"
    I64AtomicRmw32AndU(_) => "i64.atomic.rmw32.and_u"
    I32AtomicRmwOr(_) => "i32.atomic.rmw.or"
    I64AtomicRmwOr(_) => "i64.atomic.rmw.or"
    I32AtomicRmw8OrU(_) => "i32.atomic.rmw8.or_u"
    I32AtomicRmw16OrU(_) => "i32.atomic.rmw16.or_u"
    I64AtomicRmw8OrU(_) => "i64.atomic.rmw8.or_u"
    I64AtomicRmw16OrU(_) => "i64.atomic.rmw16.or_u"
    I64AtomicRmw32OrU(_) => "i64.atomic.rmw32.or_u"
    I32AtomicRmwXor(_) => "i32.atomic.rmw.xor"
    I64AtomicRmwXor(_) => "i64.atomic.rmw.xor"
    I32AtomicRmw8XorU(_) => "i32.atomic.rmw8.xor_u"
    I32AtomicRmw16XorU(_) => "i32.atomic.rmw16.xor_u"
    I64AtomicRmw8XorU(_) => "i64.atomic.rmw8.xor_u"
    I64AtomicRmw16XorU(_) => "i64.atomic.rmw16.xor_u"
    I64AtomicRmw32XorU(_) => "i64.atomic.rmw32.xor_u"
    I32AtomicRmwXchg(_) => "i32.atomic.rmw.xchg"
    I64AtomicRmwXchg(_) => "i64.atomic.rmw.xchg"
    I32AtomicRmw8XchgU(_) => "i32.atomic.rmw8.xchg_u"
    I32AtomicRmw16XchgU(_) => "i32.atomic.rmw16.xchg_u"
    I64AtomicRmw8XchgU(_) => "i64.atomic.rmw8.xchg_u"
    I64AtomicRmw16XchgU(_) => "i64.atomic.rmw16.xchg_u"
    I64AtomicRmw32XchgU(_) => "i64.atomic.rmw32.xchg_u"
    I32AtomicRmwCmpxchg(_) => "i32.atomic.rmw.cmpxchg"
    I64AtomicRmwCmpxchg(_) => "i64.atomic.rmw.cmpxchg"
    I32AtomicRmw8CmpxchgU(_) => "i32.atomic.rmw8.cmpxchg_u"
    I32AtomicRmw16CmpxchgU(_) => "i32.atomic.rmw16.cmpxchg_u"
    I64AtomicRmw8CmpxchgU(_) => "i64.atomic.rmw8.cmpxchg_u"
    I64AtomicRmw16CmpxchgU(_) => "i64.atomic.rmw16.cmpxchg_u"
    I64AtomicRmw32CmpxchgU(_) => "i64.atomic.rmw32.cmpxchg_u"
    V128Const(_, _) => "v128.const"
    V128Xor => "v128.xor"
    V128ExtractLane(shape, _) => lane_shape_extract_mnemonic(shape)
    V128ReplaceLane(shape, _) => lane_shape_name(shape) + ".replace_lane"
    V128Splat(shape) => lane_shape_name(shape) + ".splat"
    V128Bitmask(shape) => lane_shape_name(shape) + ".bitmask"
    V128AllTrue(shape) => lane_shape_name(shape) + ".all_true"
    V128AnyTrue => "v128.any_true"
    // SIMD S3a: 16B メモリ load/store。
    V128Load(_) => "v128.load"
    V128Store(_) => "v128.store"
    // SIMD S3b: 拡張 load / splat / zero / lane load / lane store（20 命令）。
    V128LoadExtend(kind, _) => "v128.load" + extend_kind_suffix(kind)
    V128LoadSplat(width, _) => "v128.load" + lane_width_name(width) + "_splat"
    V128LoadZero(width, _) => "v128.load" + lane_width_name(width) + "_zero"
    V128LoadLane(width, _, _) => "v128.load" + lane_width_name(width) + "_lane"
    V128StoreLane(width, _, _) =>
      "v128.store" + lane_width_name(width) + "_lane"
    // SIMD S4a: v128 論理・bitselect・shuffle/swizzle（7 命令）。
    V128Not => "v128.not"
    V128And => "v128.and"
    V128AndNot => "v128.andnot"
    V128Or => "v128.or"
    V128Bitselect => "v128.bitselect"
    I8x16Shuffle(_) => "i8x16.shuffle"
    I8x16Swizzle => "i8x16.swizzle"
    // SIMD S4b: i8x16 整数演算 17 命令（比較以外）。
    I8x16Unary(op) => "i8x16." + i8x16_un_op_name(op)
    I8x16Shift(kind) => "i8x16." + shift_kind_suffix(kind)
    I8x16Bin(op) => "i8x16." + i8x16_bin_op_name(op)
    // SIMD S4c: 整数比較 36 命令。
    V128Cmp(kind) => v128_cmp_mnemonic(kind)
    // SIMD S4d: i16x8 整数演算 18 命令（比較以外）。
    I16x8Unary(op) => "i16x8." + i16x8_un_op_name(op)
    I16x8Shift(kind) => "i16x8." + shift_kind_suffix(kind)
    I16x8Bin(op) => "i16x8." + i16x8_bin_op_name(op)
    // SIMD S4e: i32x4 / i64x2 整数演算 20 命令（比較以外）。
    I32x4Unary(op) => "i32x4." + i32x4_un_op_name(op)
    I32x4Shift(kind) => "i32x4." + shift_kind_suffix(kind)
    I32x4Bin(op) => "i32x4." + i32x4_bin_op_name(op)
    I64x2Unary(op) => "i64x2." + i64x2_un_op_name(op)
    I64x2Shift(kind) => "i64x2." + shift_kind_suffix(kind)
    I64x2Bin(op) => "i64x2." + i64x2_bin_op_name(op)
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot の 33 命令。
    V128Narrow(kind) => v128_narrow_mnemonic(kind)
    V128Extend(kind) => v128_extend_mnemonic(kind)
    V128ExtMul(kind) => v128_extmul_mnemonic(kind)
    V128ExtAddPairwise(kind) => v128_extadd_mnemonic(kind)
    V128DotI16x8S => "i32x4.dot_i16x8_s"
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令 36 命令。
    V128SplatF(shape) => v128_float_shape_name(shape) + ".splat"
    V128ExtractLaneF(shape, _) => v128_float_shape_name(shape) + ".extract_lane"
    V128ReplaceLaneF(shape, _) => v128_float_shape_name(shape) + ".replace_lane"
    V128FloatUn(shape, op) =>
      v128_float_shape_name(shape) + "." + float_un_op_name(op)
    V128FloatBin(shape, op) =>
      v128_float_shape_name(shape) + "." + float_bin_op_name(op)
    // SIMD S5b: f32x4 / f64x2 比較 12 命令と変換 10 命令。
    V128FloatCmp(shape, op) =>
      v128_float_shape_name(shape) + "." + float_cmp_op_name(op)
    V128Convert(kind) => v128_convert_mnemonic(kind)
  }
}
