///|
/// 決定的な IR dump（design §7.4 スキーマ v1）。
///
/// 平坦関数（Phase 1 の全対象）の行は凍結されており、root の golden と
/// byte 一致させる必要がある（param 行・const/bin 行・終端行の形式を変えない）。
/// 構造 op は追加行として「op pos=N block ...」の後に深さ +1 の region 行、
/// その中に op 行・終端行を出力する。
priv struct DumpState {
  f : Func
  sb : StringBuilder
}

///|
fn dump_type(ty : SType) -> String {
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
fn hex_u32(v : Int32) -> String {
  let x = v.to_int64() & 0xFFFFFFFFL
  pad_left(x.reinterpret_as_uint64().to_string(radix=16), 8)
}

///|
fn hex_u64(v : Int64) -> String {
  pad_left(v.reinterpret_as_uint64().to_string(radix=16), 16)
}

///|
fn pad_left(s : String, width : Int32) -> String {
  let sb = StringBuilder()
  let mut i = s.length()
  while i < width {
    sb.write_char('0')
    i = i + 1
  }
  sb.write_string(s)
  sb.to_string()
}

///|
fn dump_lit(lit : ConstLit) -> String {
  match lit {
    I32(v) => "\{v}"
    I64(v) => "\{v}L"
    F32Bits(v) => "0x" + hex_u32(v)
    F64Bits(v) => "0x" + hex_u64(v)
    // 128bit 値を 32 桁の hex で表す（w1 = 上位 8 バイトを先、w0 = 下位 8 バイトを後）。
    V128(w0, w1) => "0x" + hex_u64(w1) + hex_u64(w0)
    NullRef(ty) =>
      match ty {
        FuncRef => "null.func"
        ExternRef => "null.extern"
        _ => "null"
      }
  }
}

///|
fn dump_bin(op : BinOp) -> String {
  match op {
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
    F32Add => "f32.add"
    F32Sub => "f32.sub"
    F32Mul => "f32.mul"
    F32Div => "f32.div"
    F32Min => "f32.min"
    F32Max => "f32.max"
    F32Copysign => "f32.copysign"
    F64Add => "f64.add"
    F64Sub => "f64.sub"
    F64Mul => "f64.mul"
    F64Div => "f64.div"
    F64Min => "f64.min"
    F64Max => "f64.max"
    F64Copysign => "f64.copysign"
    V128Xor => "v128.xor"
    V128And => "v128.and"
    V128AndNot => "v128.andnot"
    V128Or => "v128.or"
    I8x16Swizzle => "i8x16.swizzle"
    // SIMD S4b: i8x16 整数二項演算（wasm mnemonic）。
    I8x16Add => "i8x16.add"
    I8x16AddSatS => "i8x16.add_sat_s"
    I8x16AddSatU => "i8x16.add_sat_u"
    I8x16Sub => "i8x16.sub"
    I8x16SubSatS => "i8x16.sub_sat_s"
    I8x16SubSatU => "i8x16.sub_sat_u"
    I8x16MinS => "i8x16.min_s"
    I8x16MinU => "i8x16.min_u"
    I8x16MaxS => "i8x16.max_s"
    I8x16MaxU => "i8x16.max_u"
    I8x16AvgrU => "i8x16.avgr_u"
    // SIMD S4d: i16x8 整数二項演算（wasm mnemonic）。
    I16x8Q15MulrSatS => "i16x8.q15mulr_sat_s"
    I16x8Add => "i16x8.add"
    I16x8AddSatS => "i16x8.add_sat_s"
    I16x8AddSatU => "i16x8.add_sat_u"
    I16x8Sub => "i16x8.sub"
    I16x8SubSatS => "i16x8.sub_sat_s"
    I16x8SubSatU => "i16x8.sub_sat_u"
    I16x8Mul => "i16x8.mul"
    I16x8MinS => "i16x8.min_s"
    I16x8MinU => "i16x8.min_u"
    I16x8MaxS => "i16x8.max_s"
    I16x8MaxU => "i16x8.max_u"
    I16x8AvgrU => "i16x8.avgr_u"
    // SIMD S4e: i32x4 / i64x2 整数二項演算（wasm mnemonic）。
    I32x4Add => "i32x4.add"
    I32x4Sub => "i32x4.sub"
    I32x4Mul => "i32x4.mul"
    I32x4MinS => "i32x4.min_s"
    I32x4MinU => "i32x4.min_u"
    I32x4MaxS => "i32x4.max_s"
    I32x4MaxU => "i32x4.max_u"
    I64x2Add => "i64x2.add"
    I64x2Sub => "i64x2.sub"
    I64x2Mul => "i64x2.mul"
  }
}

///|
/// 単項演算の wasm mnemonic（Phase 4。dump 追加行の `vN = <mnemonic> vM` 部分）。
fn dump_un(op : UnOp) -> String {
  match op {
    I32Clz => "i32.clz"
    I32Ctz => "i32.ctz"
    I32Popcnt => "i32.popcnt"
    I32Eqz => "i32.eqz"
    I64Clz => "i64.clz"
    I64Ctz => "i64.ctz"
    I64Popcnt => "i64.popcnt"
    I64Eqz => "i64.eqz"
    I32WrapI64 => "i32.wrap_i64"
    I32Extend8S => "i32.extend8_s"
    I32Extend16S => "i32.extend16_s"
    I64Extend8S => "i64.extend8_s"
    I64Extend16S => "i64.extend16_s"
    I64Extend32S => "i64.extend32_s"
    I64ExtendI32S => "i64.extend_i32_s"
    I64ExtendI32U => "i64.extend_i32_u"
    F32Abs => "f32.abs"
    F32Neg => "f32.neg"
    F32Ceil => "f32.ceil"
    F32Floor => "f32.floor"
    F32Trunc => "f32.trunc"
    F32Nearest => "f32.nearest"
    F32Sqrt => "f32.sqrt"
    F64Abs => "f64.abs"
    F64Neg => "f64.neg"
    F64Ceil => "f64.ceil"
    F64Floor => "f64.floor"
    F64Trunc => "f64.trunc"
    F64Nearest => "f64.nearest"
    F64Sqrt => "f64.sqrt"
    F32ConvertI32S => "f32.convert_i32_s"
    F32ConvertI32U => "f32.convert_i32_u"
    F32ConvertI64S => "f32.convert_i64_s"
    F32ConvertI64U => "f32.convert_i64_u"
    F64ConvertI32S => "f64.convert_i32_s"
    F64ConvertI32U => "f64.convert_i32_u"
    F64ConvertI64S => "f64.convert_i64_s"
    F64ConvertI64U => "f64.convert_i64_u"
    I32TruncF32S => "i32.trunc_f32_s"
    I32TruncF32U => "i32.trunc_f32_u"
    I32TruncF64S => "i32.trunc_f64_s"
    I32TruncF64U => "i32.trunc_f64_u"
    I64TruncF32S => "i64.trunc_f32_s"
    I64TruncF32U => "i64.trunc_f32_u"
    I64TruncF64S => "i64.trunc_f64_s"
    I64TruncF64U => "i64.trunc_f64_u"
    I32TruncSatF32S => "i32.trunc_sat_f32_s"
    I32TruncSatF32U => "i32.trunc_sat_f32_u"
    I32TruncSatF64S => "i32.trunc_sat_f64_s"
    I32TruncSatF64U => "i32.trunc_sat_f64_u"
    I64TruncSatF32S => "i64.trunc_sat_f32_s"
    I64TruncSatF32U => "i64.trunc_sat_f32_u"
    I64TruncSatF64S => "i64.trunc_sat_f64_s"
    I64TruncSatF64U => "i64.trunc_sat_f64_u"
    F32DemoteF64 => "f32.demote_f64"
    F64PromoteF32 => "f64.promote_f32"
    I32ReinterpretF32 => "i32.reinterpret_f32"
    I64ReinterpretF64 => "i64.reinterpret_f64"
    F32ReinterpretI32 => "f32.reinterpret_i32"
    F64ReinterpretI64 => "f64.reinterpret_i64"
    V128Not => "v128.not"
    // SIMD S4b: i8x16 単項演算。
    I8x16Abs => "i8x16.abs"
    I8x16Neg => "i8x16.neg"
    I8x16Popcnt => "i8x16.popcnt"
    // SIMD S4d: i16x8 単項演算。
    I16x8Abs => "i16x8.abs"
    I16x8Neg => "i16x8.neg"
    // SIMD S4e: i32x4 / i64x2 単項演算。
    I32x4Abs => "i32x4.abs"
    I32x4Neg => "i32x4.neg"
    I64x2Abs => "i64x2.abs"
    I64x2Neg => "i64x2.neg"
  }
}

///|
/// 比較演算の wasm mnemonic（Phase 4）。
fn dump_cmp(op : CmpOp) -> String {
  match op {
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
  }
}

///|
fn dump_value(id : ValueId) -> String {
  "v\{id.index}"
}

///|
/// memarg の即値（u32 ビット保持の Int32）を符号なし 10 進で描画する。
/// wasm テキストと同じ表記で、0xFFFFFFFF は `4294967295` になる。
fn dump_u32(v : Int32) -> String {
  (v.to_int64() & 0xFFFFFFFFL).to_string()
}

///|
fn dump_values(values : Array[ValueId]) -> String {
  let sb = StringBuilder()
  for i, v in values {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(dump_value(v))
  }
  sb.to_string()
}

///|
/// shuffle の 16 lane index を `0, 17, ...` 形式で描画する（括弧は呼び出し側）。
fn dump_lanes(lanes : Array[Int32]) -> String {
  let sb = StringBuilder()
  for i, lane in lanes {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(lane.to_string())
  }
  sb.to_string()
}

///|
fn dump_args(values : Array[ValueId]) -> String {
  if values.length() == 0 {
    ""
  } else {
    " " + dump_values(values)
  }
}

///|
fn dump_types(types : Array[SType]) -> String {
  let sb = StringBuilder()
  for i, ty in types {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(dump_type(ty))
  }
  sb.to_string()
}

///|
/// `params=[i32 : v6]` 形式（型 : 値 ID）。
fn dump_typed_values(types : Array[SType], values : Array[ValueId]) -> String {
  let sb = StringBuilder()
  for i, ty in types {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(dump_type(ty))
    if i < values.length() {
      sb.write_string(" : ")
      sb.write_string(dump_value(values[i]))
    }
  }
  sb.to_string()
}

///|
/// region の results の値 ID は通常出口（Yield）の引数から取る。
/// Yield 以外の終端では型のみ表示する。
fn region_result_values(region : Region) -> Array[ValueId] {
  match region.term {
    Yield(args) =>
      if args.length() == region.results.length() {
        args
      } else {
        []
      }
    _ => []
  }
}

///|
fn dump_label(label : LabelId?) -> String {
  match label {
    Some(l) => "L\{l.index}"
    None => "none"
  }
}

///|
fn dump_target(target : BranchTarget) -> String {
  match target {
    Label(l) => "L\{l.index}"
    Function => "fn"
  }
}

///|
fn dump_targets(targets : Array[BranchTarget]) -> String {
  let sb = StringBuilder()
  for i, target in targets {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(dump_target(target))
  }
  sb.to_string()
}

///|
fn DumpState::indent(self : DumpState, depth : Int32) -> Unit {
  let mut i = 0
  while i < depth {
    self.sb.write_string("  ")
    i = i + 1
  }
}

///|
fn DumpState::op(self : DumpState, op : Op, depth : Int32) -> Unit {
  match op.kind {
    Const(lit, out) =>
      // 合成ゼロ初期化（pos<0）は `init` 行として dump(f) が先に描画する。
      if op.pos >= 0 {
        self.indent(depth)
        // Phase 6: float 定数は wasm mnemonic で描画する（i32/i64 の `const` 行は
        // Phase 1 の golden を壊さないため不変）。
        let what = match lit {
          V128(_, _) => "v128.const"
          F32Bits(_) => "f32.const"
          F64Bits(_) => "f64.const"
          _ => "const"
        }
        self.sb.write_string("\{dump_value(out)} = \{what} \{dump_lit(lit)} : ")
        self.sb.write_string(dump_type(self.f.values[out.index]))
        self.sb.write_char('\n')
      }
    Bin(binop, lhs, rhs, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{dump_bin(binop)} \{dump_value(lhs)}, \{dump_value(rhs)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    Un(unop, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{dump_un(unop)} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    Cmp(cmpop, lhs, rhs, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{dump_cmp(cmpop)} \{dump_value(lhs)}, \{dump_value(rhs)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    LocalGet(idx, out) => {
      self.indent(depth)
      self.sb.write_string(
        "op pos=\{op.pos} local.get l\{idx} -> \{dump_value(out)} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    LocalSet(idx, v) => {
      self.indent(depth)
      self.sb.write_string(
        "op pos=\{op.pos} local.set l\{idx} \{dump_value(v)}\n",
      )
    }
    LocalTee(idx, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "op pos=\{op.pos} local.tee l\{idx} \{dump_value(v)} -> \{dump_value(out)}\n",
      )
    }
    Select(cond, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "op pos=\{op.pos} select \{dump_value(cond)}, \{dump_value(a)}, \{dump_value(b)} -> \{dump_value(out)} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    Drop(v) => {
      self.indent(depth)
      self.sb.write_string("op pos=\{op.pos} drop \{dump_value(v)}\n")
    }
    // Phase 7-global: 行追加のみ（design §7.4）。pos は表示せず、
    // get は `v<out> = global.get <gidx> : <ty>`、set は
    // `store global.set <gidx> value=v<val> : <ty>` の決定的形式。
    GlobalGet(gidx, ty, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = global.get \{gidx} : \{dump_type(ty)}\n",
      )
    }
    GlobalSet(gidx, ty, val) => {
      self.indent(depth)
      self.sb.write_string(
        "store global.set \{gidx} value=\{dump_value(val)} : \{dump_type(ty)}\n",
      )
    }
    ExtractLane(kind, lane, input, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.extract_mnemonic()} \{lane} \{dump_value(input)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    ReplaceLane(kind, lane, vec, scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.shape_name()}.replace_lane \{lane} \{dump_value(vec)}, \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    Splat(kind, scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.shape_name()}.splat \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    Bitmask(kind, input, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.shape_name()}.bitmask \{dump_value(input)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AllTrue(kind, input, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.shape_name()}.all_true \{dump_value(input)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AnyTrue(input, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = v128.any_true \{dump_value(input)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S4a: bitselect は a, b, mask の順、shuffle は lanes を `[..]` で
    // 先に描画し、続けて a, b を描画する。
    V128Bitselect(a, b, mask, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = v128.bitselect \{dump_value(a)}, \{dump_value(b)}, \{dump_value(mask)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    I8x16Shuffle(lanes, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = i8x16.shuffle [\{dump_lanes(lanes)}] \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S4b/S4d/S4e: ベクタ shift。Wasm のスタック順は [vec, i32] だが、
    // dump は `v5 = i8x16.shl v0, v2 : v128` の形で vec, shift の順に描画する。
    // shape は i8x16（S4b）・i16x8（S4d）・i32x4/i64x2（S4e）を wasm
    // mnemonic で区別する（i8x16 の既存 dump 行は不変）。
    V128Shift(shape, kind, shift, vec, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{shape.mnemonic(kind)} \{dump_value(vec)}, \{dump_value(shift)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S4c: 整数比較。wasm mnemonic 全体（`i8x16.lt_s` 等）を使い、
    // `v3 = i8x16.lt_s v0, v1 : v128` の決定的形式で描画する。結果は v128 の
    // マスクなので、dump 上の型は v128 のまま（i32 にしない）。
    V128Cmp(kind, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot。
    // wasm mnemonic 形式で、2 入力は `a, b`、1 入力は `v` の順に描画する。
    V128Narrow(kind, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    V128Extend(kind, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    V128ExtMul(kind, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    V128ExtAddPairwise(kind, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    V128Dot(a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = i32x4.dot_i16x8_s \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令。wasm mnemonic 形式で、
    // splat は `vN = f32x4.splat vM : v128`、
    // extract_lane は `vN = f32x4.extract_lane L vM : f32`、
    // replace_lane は `vN = f32x4.replace_lane L vM, vK : v128`、
    // 単項は `vN = f32x4.abs vM : v128`、二項は `vN = f32x4.add vM, vK : v128`。
    F32x4Splat(scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f32x4.splat \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2Splat(scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f64x2.splat \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F32x4ExtractLane(lane, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f32x4.extract_lane \{lane} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2ExtractLane(lane, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f64x2.extract_lane \{lane} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F32x4ReplaceLane(lane, v, scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f32x4.replace_lane \{lane} \{dump_value(v)}, \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2ReplaceLane(lane, v, scalar, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = f64x2.replace_lane \{lane} \{dump_value(v)}, \{dump_value(scalar)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F32x4Un(op, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.mnemonic()} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2Un(op, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.mnemonic()} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F32x4Bin(op, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.mnemonic()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2Bin(op, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.mnemonic()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // SIMD S5b: f32x4 / f64x2 比較・変換。wasm mnemonic 形式で、
    // 比較は `vN = f32x4.eq vA, vB : v128`、
    // 変換は `vN = f32x4.convert_i32x4_s vM : v128`。
    F32x4Cmp(op, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.f32x4_mnemonic()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    F64x2Cmp(op, a, b, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{op.f64x2_mnemonic()} \{dump_value(a)}, \{dump_value(b)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    V128Convert(kind, v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.name()} \{dump_value(v)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    // Phase 7-memory-1: 行追加のみ（design §7.4）。pos は表示せず、memarg は
    // wasm テキストと同じ `offset=`/`align=`（u32 10進）で描画する。
    Load(kind, memarg, addr, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.mnemonic()} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    Store(kind, memarg, addr, val) => {
      self.indent(depth)
      self.sb.write_string(
        "store \{kind.mnemonic()} value=\{dump_value(val)} addr=\{dump_value(addr)} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)}\n",
      )
    }
    // SIMD S3b: lane load/store。widen/splat/zero load は上の `Load` 行が
    // `LoadKind::mnemonic()` をそのまま描画する。
    // lane load: `v4 = v128.load8_lane 3 offset=0 align=0 addr=v0, v2 : v128`
    // lane store: `store v128.store8_lane 2 value=v2 addr=v0 offset=0 align=0`
    LoadLane(kind, memarg, lane, addr, vec, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.mnemonic()} \{lane} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)}, \{dump_value(vec)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    StoreLane(kind, memarg, lane, addr, vec) => {
      self.indent(depth)
      self.sb.write_string(
        "store \{kind.mnemonic()} \{lane} value=\{dump_value(vec)} addr=\{dump_value(addr)} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)}\n",
      )
    }
    // Phase 8: atomic 命令。format は既存 load/store と同じく offset/align を
    // u32 10 進で描画し、load/rmw/cmpxchg/wait/notify は `vN = <mnemonic> ... : <ty>`、
    // store は `store <mnemonic> value=... addr=... offset=... align=...`、
    // fence は `atomic.fence` の 1 行。
    AtomicLoad(shape, memarg, addr, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{shape.load_mnemonic()} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AtomicStore(shape, memarg, addr, val) => {
      self.indent(depth)
      self.sb.write_string(
        "store \{shape.store_mnemonic()} value=\{dump_value(val)} addr=\{dump_value(addr)} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)}\n",
      )
    }
    AtomicRmw(op, shape, memarg, addr, val, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{shape.rmw_mnemonic(op)} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)}, \{dump_value(val)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AtomicCmpxchg(shape, memarg, addr, expected, replacement, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{shape.cmpxchg_mnemonic()} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)}, expected=\{dump_value(expected)}, replacement=\{dump_value(replacement)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AtomicWait(kind, memarg, addr, expected, timeout, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = \{kind.mnemonic()} offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)}, expected=\{dump_value(expected)}, timeout=\{dump_value(timeout)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AtomicNotify(memarg, addr, count, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = memory.atomic.notify offset=\{dump_u32(memarg.offset)} align=\{dump_u32(memarg.align)} addr=\{dump_value(addr)}, count=\{dump_value(count)} : ",
      )
      self.sb.write_string(dump_type(self.f.values[out.index]))
      self.sb.write_char('\n')
    }
    AtomicFence => {
      self.indent(depth)
      self.sb.write_string("atomic.fence\n")
    }
    // Phase 7-bulk: memory.size/grow と bulk memory。決定的形式で描画する。
    MemorySize(memidx, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = memory.size \{memidx} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    MemoryGrow(memidx, delta, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = memory.grow \{memidx} delta=\{dump_value(delta)} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    MemoryInit(dataidx, memidx, dst, src, len) => {
      self.indent(depth)
      self.sb.write_string(
        "memory.init data=\{dataidx} mem=\{memidx} dst=\{dump_value(dst)} src=\{dump_value(src)} len=\{dump_value(len)}\n",
      )
    }
    DataDrop(dataidx) => {
      self.indent(depth)
      self.sb.write_string("data.drop \{dataidx}\n")
    }
    MemoryCopy(dst_mem, src_mem, dst, src, len) => {
      self.indent(depth)
      self.sb.write_string(
        "memory.copy dst_mem=\{dst_mem} src_mem=\{src_mem} dst=\{dump_value(dst)} src=\{dump_value(src)} len=\{dump_value(len)}\n",
      )
    }
    MemoryFill(memidx, dst, val, len) => {
      self.indent(depth)
      self.sb.write_string(
        "memory.fill mem=\{memidx} dst=\{dump_value(dst)} val=\{dump_value(val)} len=\{dump_value(len)}\n",
      )
    }
    // Phase 7-ref/table: 参照型と table 命令。決定的形式で描画する。
    RefIsNull(v, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = ref.is_null \{dump_value(v)} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    RefFunc(fidx, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = ref.func \{fidx} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    TableGet(tidx, ty, index, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = table.get \{tidx} index=\{dump_value(index)} : \{dump_type(ty)}\n",
      )
    }
    TableSet(tidx, ty, index, val) => {
      self.indent(depth)
      self.sb.write_string(
        "store table.set \{tidx} index=\{dump_value(index)} value=\{dump_value(val)} : \{dump_type(ty)}\n",
      )
    }
    TableSize(tidx, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = table.size \{tidx} : \{dump_type(self.f.values[out.index])}\n",
      )
    }
    TableGrow(tidx, ty, init_v, delta, out) => {
      self.indent(depth)
      self.sb.write_string(
        "\{dump_value(out)} = table.grow \{tidx} init=\{dump_value(init_v)} delta=\{dump_value(delta)} : \{dump_type(ty)}\n",
      )
    }
    TableFill(tidx, ty, dst, val, len) => {
      self.indent(depth)
      self.sb.write_string(
        "table.fill \{tidx} dst=\{dump_value(dst)} val=\{dump_value(val)} len=\{dump_value(len)} : \{dump_type(ty)}\n",
      )
    }
    TableCopy(dst_tidx, src_tidx, dst, src, len) => {
      self.indent(depth)
      self.sb.write_string(
        "table.copy dst_table=\{dst_tidx} src_table=\{src_tidx} dst=\{dump_value(dst)} src=\{dump_value(src)} len=\{dump_value(len)}\n",
      )
    }
    TableInit(eidx, tidx, dst, src, len) => {
      self.indent(depth)
      self.sb.write_string(
        "table.init elem=\{eidx} table=\{tidx} dst=\{dump_value(dst)} src=\{dump_value(src)} len=\{dump_value(len)}\n",
      )
    }
    ElemDrop(eidx) => {
      self.indent(depth)
      self.sb.write_string("elem.drop \{eidx}\n")
    }
    // Phase 7-call: 行追加のみ（design §7.4）。決定的形式:
    //   1 結果: `v3 = call 5 : (v128, v128) -> v128`
    //   0 結果: `call 5 : (i32) -> ()`
    //   多結果（不正 IR の防御描画）: `v3, v4 = call 5 : (i32) -> (i32, i64)`
    // func_idx と型列だけを描画する（args/sig_id/slot は出さない）。
    Call(func_idx, _, _, param_types, result_types, _, results) => {
      self.indent(depth)
      if results.length() > 0 {
        for i, v in results {
          if i > 0 {
            self.sb.write_string(", ")
          }
          self.sb.write_string(dump_value(v))
        }
        self.sb.write_string(" = ")
      }
      self.sb.write_string("call \{func_idx} : (")
      self.sb.write_string(dump_types(param_types))
      self.sb.write_string(") -> ")
      if result_types.length() == 1 {
        self.sb.write_string(dump_type(result_types[0]))
      } else {
        self.sb.write_string("(")
        self.sb.write_string(dump_types(result_types))
        self.sb.write_string(")")
      }
      self.sb.write_char('\n')
    }
    // Phase 7-indirect: 行追加のみ（design §7.4、直接 Call の dump と整合）。
    // 決定的形式:
    //   1 結果: `v4 = call_indirect 0 type=2 : (v128) -> v128`
    //   0 結果: `call_indirect 0 type=2 : (i32) -> ()`
    //   多結果（不正 IR の防御描画）: `v1, v2 = call_indirect 0 type=2 : (i32) -> (i32, i64)`
    // table_idx と type_idx と型列だけを描画する（index/args/sig_id は出さない）。
    CallIndirect(
      table_idx,
      type_idx,
      _,
      param_types,
      result_types,
      _,
      _,
      results,
    ) => {
      self.indent(depth)
      if results.length() > 0 {
        for i, v in results {
          if i > 0 {
            self.sb.write_string(", ")
          }
          self.sb.write_string(dump_value(v))
        }
        self.sb.write_string(" = ")
      }
      self.sb.write_string("call_indirect \{table_idx} type=\{type_idx} : (")
      self.sb.write_string(dump_types(param_types))
      self.sb.write_string(") -> ")
      if result_types.length() == 1 {
        self.sb.write_string(dump_type(result_types[0]))
      } else {
        self.sb.write_string("(")
        self.sb.write_string(dump_types(result_types))
        self.sb.write_string(")")
      }
      self.sb.write_char('\n')
    }
    LegacyTry(_, _, _, _, _)
    | Block(_, _, _)
    | Loop(_, _, _)
    | If(_, _, _, _, _) => ()
    BrIf(cond, target, args) => {
      self.indent(depth)
      self.sb.write_string(
        "op pos=\{op.pos} br_if cond=\{dump_value(cond)} target=\{dump_target(target)} args=[\{dump_values(args)}]\n",
      )
    }
  }
}

///|
priv enum DumpWork {
  DRegion(Region, Int32)
  DOps(Array[Op], Int32, Int32)
  DTerm(Terminator, Int32)
}

///|
fn DumpState::term(self : DumpState, term : Terminator, depth : Int32) -> Unit {
  self.indent(depth)
  match term {
    Yield(args) => self.sb.write_string("yield\{dump_args(args)}\n")
    Br(label, args) =>
      self.sb.write_string("br L\{label.index}\{dump_args(args)}\n")
    BrTable(index, targets, args) =>
      self.sb.write_string(
        "br_table [\{dump_targets(targets)}] \{dump_value(index)}\{dump_args(args)}\n",
      )
    Return(args) => self.sb.write_string("return\{dump_args(args)}\n")
    Throw(tag, _, args) =>
      self.sb.write_string("throw tag=\{tag} [\{dump_values(args)}]\n")
    Rethrow(label) =>
      self.sb.write_string("rethrow \{dump_label(Some(label))}\n")
    Unreachable => self.sb.write_string("unreachable\n")
  }
}

///|
fn DumpState::ops(
  self : DumpState,
  root_ops : Array[Op],
  root_depth : Int32,
) -> Unit {
  let work : Array[DumpWork] = [DOps(root_ops, 0, root_depth)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      DTerm(term, depth) => {
        let _ = work.pop()
        self.term(term, depth)
      }
      DRegion(region, depth) => {
        let _ = work.pop()
        self.indent(depth)
        self.sb.write_string(
          "region label=\{dump_label(region.label)} params=[",
        )
        self.sb.write_string(
          dump_typed_values(region.params, region.param_values),
        )
        self.sb.write_string("] results=[")
        self.sb.write_string(
          dump_typed_values(region.results, region_result_values(region)),
        )
        self.sb.write_string("]")
        // 状態（mutable local）を持つ関数では、params/results のどこまでが Wasm の
        // ブロック型でどこからが状態かが自明でないため vp=/vr= を付す（design §7.4）。
        if self.f.mutable_locals.length() > 0 {
          self.sb.write_string(" vp=\{region.value_param_count}")
          self.sb.write_string(" vr=\{region.value_result_count}")
        }
        self.sb.write_char('\n')
        work.push(DTerm(region.term, depth + 1))
        work.push(DOps(region.ops, 0, depth + 1))
      }
      DOps(ops, idx, depth) => {
        if idx >= ops.length() {
          let _ = work.pop()
          continue
        }
        work[top] = DOps(ops, idx + 1, depth)
        let op = ops[idx]
        match op.kind {
          LegacyTry(entry, body, catches, delegate_skip, out) => {
            self.indent(depth)
            let del_str = match delegate_skip {
              Some(skip) => " delegate_skip=\{skip}"
              None => ""
            }
            self.sb.write_string(
              "op pos=\{op.pos} legacy_try entry=[\{dump_values(entry)}]\{del_str} out=[\{dump_values(out)}]\n",
            )
            for i = catches.length() - 1; i >= 0; i = i - 1 {
              work.push(DRegion(catches[i].region, depth + 1))
            }
            work.push(DRegion(body, depth + 1))
          }
          Block(entry, region, out) => {
            self.indent(depth)
            self.sb.write_string(
              "op pos=\{op.pos} block entry=[\{dump_values(entry)}] out=[\{dump_values(out)}]\n",
            )
            work.push(DRegion(region, depth + 1))
          }
          Loop(entry, region, out) => {
            self.indent(depth)
            self.sb.write_string(
              "op pos=\{op.pos} loop entry=[\{dump_values(entry)}] out=[\{dump_values(out)}]\n",
            )
            work.push(DRegion(region, depth + 1))
          }
          If(cond, entry, then_region, else_region, out) => {
            self.indent(depth)
            self.sb.write_string(
              "op pos=\{op.pos} if cond=\{dump_value(cond)} entry=[\{dump_values(entry)}] out=[\{dump_values(out)}]\n",
            )
            work.push(DRegion(else_region, depth + 1))
            work.push(DRegion(then_region, depth + 1))
          }
          _ => self.op(op, depth)
        }
      }
    }
  }
}

///|
/// 決定的な IR dump。同一 IR から常に同一文字列（design §7.4）。
/// 関数ヘッダ（`// func #<fidx> <name>`）は呼び出し側（Root）が付与する。
pub fn dump(f : Func) -> String {
  let sb = StringBuilder()
  sb.write_string("func params=[")
  sb.write_string(dump_types(f.params))
  sb.write_string("] results=[")
  sb.write_string(dump_types(f.results))
  sb.write_string("] locals=[")
  sb.write_string(dump_types(f.locals))
  sb.write_string("]\n")
  for i, ty in f.params {
    sb.write_string("  v\{i}: param : \{dump_type(ty)}\n")
  }
  // 合成ゼロ初期化（可変・不変非パラメータ local）。pos は表示しない。
  for pair in f.local_inits {
    let idx = pair.0
    let out = pair.1
    sb.write_string("  init l\{idx} -> \{dump_value(out)} : ")
    sb.write_string(dump_type(f.values[out.index]))
    sb.write_char('\n')
  }
  let state = { f, sb, }
  state.ops(f.body.ops, 1)
  state.term(f.body.term, 1)
  sb.to_string()
}
