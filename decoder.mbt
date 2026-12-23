///|
priv struct Reader {
  data : Bytes
  mut pos : Int32
  len : Int32
}

///|
fn Reader::new(data : Bytes) -> Reader {
  { data, pos: 0, len: data.length(), }
}

///|
fn Reader::read_byte(self : Reader) -> Int32 raise DecodeError {
  if self.pos >= self.len {
    raise DecodeError("unexpected EOF at \{self.pos}")
  }
  let b = self.data[self.pos].to_int()
  self.pos += 1
  b
}

///|
fn Reader::read_bytes(self : Reader, n : Int32) -> Bytes raise DecodeError {
  if n < 0 || self.pos + n > self.len {
    raise DecodeError("unexpected EOF reading \{n} bytes at \{self.pos}")
  }
  let out = FixedArray::make(n, b'\x00')
  for i = 0; i < n; i = i + 1 {
    out[i] = self.data[self.pos + i]
  }
  self.pos += n
  Bytes::from_array(out)
}

///|
fn Reader::read_u32(self : Reader) -> Int32 raise DecodeError {
  let mut result = 0
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F) << shift)
    if (b & 0x80) == 0 {
      return result
    }
    shift += 7
    if shift > 35 {
      raise DecodeError("u32 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_i32(self : Reader) -> Int32 raise DecodeError {
  let mut result = 0
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F) << shift)
    shift += 7
    if (b & 0x80) == 0 {
      if shift < 32 && (b & 0x40) != 0 {
        result = result | (-1 << shift)
      }
      return result
    }
    if shift > 35 {
      raise DecodeError("i32 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_i64(self : Reader) -> Int64 raise DecodeError {
  let mut result : Int64 = 0L
  let mut shift = 0
  while true {
    let b = self.read_byte()
    result = result | ((b & 0x7F).to_int64() << shift)
    shift += 7
    if (b & 0x80) == 0 {
      if shift < 64 && (b & 0x40) != 0 {
        result = result | (-1L << shift)
      }
      return result
    }
    if shift > 70 {
      raise DecodeError("i64 LEB128 overflow at \{self.pos}")
    }
  }
  result
}

///|
fn Reader::read_f32(self : Reader) -> Float raise DecodeError {
  let b0 = self.read_byte()
  let b1 = self.read_byte()
  let b2 = self.read_byte()
  let b3 = self.read_byte()
  let bits = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
  Float::reinterpret_from_int(bits)
}

///|
fn Reader::read_f64(self : Reader) -> Double raise DecodeError {
  let b0 = self.read_byte().to_int64()
  let b1 = self.read_byte().to_int64()
  let b2 = self.read_byte().to_int64()
  let b3 = self.read_byte().to_int64()
  let b4 = self.read_byte().to_int64()
  let b5 = self.read_byte().to_int64()
  let b6 = self.read_byte().to_int64()
  let b7 = self.read_byte().to_int64()
  let bits = b0 |
    (b1 << 8) |
    (b2 << 16) |
    (b3 << 24) |
    (b4 << 32) |
    (b5 << 40) |
    (b6 << 48) |
    (b7 << 56)
  bits.reinterpret_as_double()
}

///|
/// `bytes` の `offset` から 8 バイトをリトルエンディアンの `Int64` として読む
/// （v128.const の 16 バイト → 2 ワード。ビット保持で、符号解釈はしない）。
fn read_v128_word_le(bytes : Bytes, offset : Int32) -> Int64 {
  let mut w : Int64 = 0L
  for i = 0; i < 8; i = i + 1 {
    w = w | (bytes[offset + i].to_int().to_int64() << (i * 8))
  }
  w
}

///|
fn Reader::read_string(self : Reader) -> String raise DecodeError {
  let n = self.read_u32()
  let buf = StringBuilder(capacity=n)
  let end = self.pos + n
  if end > self.len {
    raise DecodeError("unexpected EOF reading string of len \{n}")
  }
  while self.pos < end {
    let b0 = self.data[self.pos].to_int()
    self.pos += 1
    if b0 < 0x80 {
      buf.write_char(b0.unsafe_to_char())
    } else if (b0 & 0xE0) == 0xC0 && self.pos < end {
      let b1 = self.data[self.pos].to_int()
      self.pos += 1
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else if (b0 & 0xF0) == 0xE0 && self.pos + 1 < end {
      let b1 = self.data[self.pos].to_int()
      let b2 = self.data[self.pos + 1].to_int()
      self.pos += 2
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else if (b0 & 0xF8) == 0xF0 && self.pos + 2 < end {
      let b1 = self.data[self.pos].to_int()
      let b2 = self.data[self.pos + 1].to_int()
      let b3 = self.data[self.pos + 2].to_int()
      self.pos += 3
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(cp.unsafe_to_char())
    } else {
      buf.write_char('?')
    }
  }
  buf.to_string()
}

///|
fn decode_valtype(b : Int32) -> ValType raise DecodeError {
  match b {
    0x7F => I32
    0x7E => I64
    0x7D => F32
    0x7C => F64
    0x7B => V128
    0x70 => FuncRef
    0x6F => ExternRef
    _ => raise DecodeError("unknown valtype: \{b}")
  }
}

///|
fn Reader::read_valtype(self : Reader) -> ValType raise DecodeError {
  decode_valtype(self.read_byte())
}

///|
fn Reader::read_blocktype(self : Reader) -> BlockType raise DecodeError {
  let saved = self.pos
  let b = self.read_byte()
  if b == 0x40 {
    return Empty
  }
  if b == 0x7F ||
    b == 0x7E ||
    b == 0x7D ||
    b == 0x7C ||
    b == 0x7B ||
    b == 0x70 ||
    b == 0x6F {
    return Val(decode_valtype(b))
  }
  self.pos = saved
  let idx = self.read_i32()
  if idx < 0 {
    raise DecodeError("invalid negative blocktype \{idx} at \{saved}")
  }
  TypeIdx(idx)
}

///|
fn Reader::read_limits(self : Reader) -> Limits raise DecodeError {
  let flags = self.read_byte()
  let has_max = (flags & 1) != 0
  let shared = (flags & 2) != 0
  let is_memory64 = (flags & 4) != 0
  let min = self.read_u32()
  let max = if has_max { Some(self.read_u32()) } else { None }
  { min, max, is_memory64, shared, }
}

///|
fn Reader::read_memarg(self : Reader) -> MemArg raise DecodeError {
  let align = self.read_u32()
  let offset = self.read_u32()
  { align, offset, }
}

///|
/// SIMD の lane 即値（1 バイト固定）。`lane_count` は shape ごとの lane 数
/// （i8x16=16 / i16x8=8 / i32x4=4 / i64x2=2）。範囲外は即値欠落と同じく
/// 明示 `DecodeError` にする（Builder/Verifier 側でも二重に検査する）。
fn Reader::read_lane(
  self : Reader,
  mnemonic : String,
  lane_count : Int32,
) -> Int32 raise DecodeError {
  let lane = self.read_byte()
  if lane < 0 || lane >= lane_count {
    raise DecodeError(
      "\{mnemonic} lane \{lane} out of range 0..\{lane_count - 1} at \{self.pos}",
    )
  }
  lane
}

///|
fn Reader::read_expr(self : Reader) -> Array[Instr] raise DecodeError {
  let (instrs, terminal) = self.read_instrs(0)
  if terminal != 0x0B {
    raise DecodeError("unexpected else in expr at \{self.pos}")
  }
  instrs
}

///|
/// 制御構造（block/loop/if/try）の入れ子の上限。
/// デコーダは反復走査にし、lower も構造 op の fast path でスタック消費を
/// 抑えたが、SSA 検証・lower の一部は入れ子を再帰で辿る。1 MB スタックの
/// debug ネイティブビルド（Windows 既定相当）で全制御形状が 288 段まで
/// 完走し 304 段で落ちる実測に基づき、安全率を見て 256 を上限とする。
/// DuckDB base の最大深さは 153 段なので既存モジュールは拒否しない。
const MAX_CONTROL_NESTING_DEPTH : Int32 = 256

///|
/// 反復デコーダの制御フレーム。
priv enum DecodeFrameKind {
  FRoot
  FBlock(BlockType)
  FLoop(BlockType)
  FIfThen(BlockType)
  FIfElse(BlockType, Array[Instr])
  FTryBody(BlockType)
  FTryCatch(BlockType, Array[Instr], Array[LegacyCatch], Int32)
  FTryCatchAll(BlockType, Array[Instr], Array[LegacyCatch])
}

///|
priv struct DecodeFrame {
  out : Array[Instr]
  stops : Int32
  kind : DecodeFrameKind
}

///|
/// 制御構造を明示的なフレームスタックで読む反復デコーダ。
/// `stops` のビット: 1 = `else` で停止、2 = `catch`/`delegate`/`catch_all`
/// で停止（try 本体・catch 本体用）。以前の再帰実装と同じ終端・エラー文言を
/// 返し、入れ子の深さでネイティブスタックを消費しない。
fn Reader::read_instrs(
  self : Reader,
  stops : Int32,
) -> (Array[Instr], Int32) raise DecodeError {
  let frames : Array[DecodeFrame] = [{ out: [], stops, kind: FRoot, }]
  while true {
    let op = self.read_byte()
    let top = frames[frames.length() - 1]
    if op == 0x0B {
      let done = frames.pop().unwrap()
      match done.kind {
        FRoot => return (done.out, 0x0B)
        FBlock(bt) => frames[frames.length() - 1].out.push(Block(bt, done.out))
        FLoop(bt) => frames[frames.length() - 1].out.push(Loop(bt, done.out))
        FIfThen(bt) =>
          frames[frames.length() - 1].out.push(If(bt, done.out, []))
        FIfElse(bt, then_body) =>
          frames[frames.length() - 1].out.push(If(bt, then_body, done.out))
        FTryBody(bt) =>
          frames[frames.length() - 1].out.push(
            LegacyTry(bt, done.out, [], None),
          )
        FTryCatch(bt, body, catches, tag) => {
          catches.push({ tag: Some(tag), body: done.out, })
          frames[frames.length() - 1].out.push(
            LegacyTry(bt, body, catches, None),
          )
        }
        FTryCatchAll(bt, body, catches) => {
          catches.push({ tag: None, body: done.out, })
          frames[frames.length() - 1].out.push(
            LegacyTry(bt, body, catches, None),
          )
        }
      }
      continue
    }
    if op == 0x05 && (top.stops & 1) != 0 {
      let done = frames.pop().unwrap()
      match done.kind {
        FIfThen(bt) =>
          frames.push({ out: [], stops: 0, kind: FIfElse(bt, done.out), })
        _ => raise DecodeError("unexpected else at \{self.pos}")
      }
      continue
    }
    if (op == 0x07 || op == 0x18 || op == 0x19) && (top.stops & 2) != 0 {
      let done = frames.pop().unwrap()
      match done.kind {
        FTryBody(bt) =>
          if op == 0x18 {
            let delegate = self.read_u32()
            frames[frames.length() - 1].out.push(
              LegacyTry(bt, done.out, [], Some(delegate)),
            )
          } else if op == 0x07 {
            let tag = self.read_u32()
            frames.push({
              out: [],
              stops: 2,
              kind: FTryCatch(bt, done.out, [], tag),
            })
          } else {
            frames.push({
              out: [],
              stops: 0,
              kind: FTryCatchAll(bt, done.out, []),
            })
          }
        FTryCatch(bt, body, catches, tag) =>
          if op == 0x07 {
            catches.push({ tag: Some(tag), body: done.out, })
            let next_tag = self.read_u32()
            frames.push({
              out: [],
              stops: 2,
              kind: FTryCatch(bt, body, catches, next_tag),
            })
          } else if op == 0x19 {
            catches.push({ tag: Some(tag), body: done.out, })
            frames.push({
              out: [],
              stops: 0,
              kind: FTryCatchAll(bt, body, catches),
            })
          } else {
            raise DecodeError("invalid delegate after catch at \{self.pos}")
          }
        _ => raise DecodeError("unexpected control terminator at \{self.pos}")
      }
      continue
    }
    if op == 0x02 || op == 0x03 || op == 0x04 || op == 0x06 {
      let bt = self.read_blocktype()
      if op == 0x02 {
        frames.push({ out: [], stops: 0, kind: FBlock(bt), })
      } else if op == 0x03 {
        frames.push({ out: [], stops: 0, kind: FLoop(bt), })
      } else if op == 0x04 {
        frames.push({ out: [], stops: 1, kind: FIfThen(bt), })
      } else {
        frames.push({ out: [], stops: 2, kind: FTryBody(bt), })
      }
      continue
    }
    let instr : Instr = match op {
      0x00 => Unreachable
      0x01 => Nop
      0x08 => Throw(self.read_u32())
      0x09 => Rethrow(self.read_u32())
      0x0C => Br(self.read_u32())
      0x0D => BrIf(self.read_u32())
      0x0E => {
        let cnt = self.read_u32()
        let targets : Array[Int32] = Array(capacity=cnt)
        for _i = 0; _i < cnt; _i = _i + 1 {
          targets.push(self.read_u32())
        }
        let def = self.read_u32()
        BrTable(targets, def)
      }
      0x0F => Return
      0x10 => Call(self.read_u32())
      0x11 => {
        let tidx = self.read_u32()
        let tbl = self.read_u32()
        CallIndirect(tidx, tbl)
      }
      0x1A => Drop
      0x1B => Select(None)
      0x1C => {
        let cnt = self.read_u32()
        let ts : Array[ValType] = Array(capacity=cnt)
        for _i = 0; _i < cnt; _i = _i + 1 {
          ts.push(self.read_valtype())
        }
        Select(Some(ts))
      }
      0x20 => LocalGet(self.read_u32())
      0x21 => LocalSet(self.read_u32())
      0x22 => LocalTee(self.read_u32())
      0x23 => GlobalGet(self.read_u32())
      0x24 => GlobalSet(self.read_u32())
      0x25 => TableGet(self.read_u32())
      0x26 => TableSet(self.read_u32())
      0x28 => I32Load(self.read_memarg())
      0x29 => I64Load(self.read_memarg())
      0x2A => F32Load(self.read_memarg())
      0x2B => F64Load(self.read_memarg())
      0x2C => I32Load8S(self.read_memarg())
      0x2D => I32Load8U(self.read_memarg())
      0x2E => I32Load16S(self.read_memarg())
      0x2F => I32Load16U(self.read_memarg())
      0x30 => I64Load8S(self.read_memarg())
      0x31 => I64Load8U(self.read_memarg())
      0x32 => I64Load16S(self.read_memarg())
      0x33 => I64Load16U(self.read_memarg())
      0x34 => I64Load32S(self.read_memarg())
      0x35 => I64Load32U(self.read_memarg())
      0x36 => I32Store(self.read_memarg())
      0x37 => I64Store(self.read_memarg())
      0x38 => F32Store(self.read_memarg())
      0x39 => F64Store(self.read_memarg())
      0x3A => I32Store8(self.read_memarg())
      0x3B => I32Store16(self.read_memarg())
      0x3C => I64Store8(self.read_memarg())
      0x3D => I64Store16(self.read_memarg())
      0x3E => I64Store32(self.read_memarg())
      0x3F => MemorySize(self.read_u32())
      0x40 => MemoryGrow(self.read_u32())
      0x41 => I32Const(self.read_i32())
      0x42 => I64Const(self.read_i64())
      0x43 => F32Const(self.read_f32())
      0x44 => F64Const(self.read_f64())
      0x45 => I32Eqz
      0x46 => I32Eq
      0x47 => I32Ne
      0x48 => I32LtS
      0x49 => I32LtU
      0x4A => I32GtS
      0x4B => I32GtU
      0x4C => I32LeS
      0x4D => I32LeU
      0x4E => I32GeS
      0x4F => I32GeU
      0x50 => I64Eqz
      0x51 => I64Eq
      0x52 => I64Ne
      0x53 => I64LtS
      0x54 => I64LtU
      0x55 => I64GtS
      0x56 => I64GtU
      0x57 => I64LeS
      0x58 => I64LeU
      0x59 => I64GeS
      0x5A => I64GeU
      0x5B => F32Eq
      0x5C => F32Ne
      0x5D => F32Lt
      0x5E => F32Gt
      0x5F => F32Le
      0x60 => F32Ge
      0x61 => F64Eq
      0x62 => F64Ne
      0x63 => F64Lt
      0x64 => F64Gt
      0x65 => F64Le
      0x66 => F64Ge
      0x67 => I32Clz
      0x68 => I32Ctz
      0x69 => I32Popcnt
      0x6A => I32Add
      0x6B => I32Sub
      0x6C => I32Mul
      0x6D => I32DivS
      0x6E => I32DivU
      0x6F => I32RemS
      0x70 => I32RemU
      0x71 => I32And
      0x72 => I32Or
      0x73 => I32Xor
      0x74 => I32Shl
      0x75 => I32ShrS
      0x76 => I32ShrU
      0x77 => I32Rotl
      0x78 => I32Rotr
      0x79 => I64Clz
      0x7A => I64Ctz
      0x7B => I64Popcnt
      0x7C => I64Add
      0x7D => I64Sub
      0x7E => I64Mul
      0x7F => I64DivS
      0x80 => I64DivU
      0x81 => I64RemS
      0x82 => I64RemU
      0x83 => I64And
      0x84 => I64Or
      0x85 => I64Xor
      0x86 => I64Shl
      0x87 => I64ShrS
      0x88 => I64ShrU
      0x89 => I64Rotl
      0x8A => I64Rotr
      0x8B => F32Abs
      0x8C => F32Neg
      0x8D => F32Ceil
      0x8E => F32Floor
      0x8F => F32Trunc
      0x90 => F32Nearest
      0x91 => F32Sqrt
      0x92 => F32Add
      0x93 => F32Sub
      0x94 => F32Mul
      0x95 => F32Div
      0x96 => F32Min
      0x97 => F32Max
      0x98 => F32Copysign
      0x99 => F64Abs
      0x9A => F64Neg
      0x9B => F64Ceil
      0x9C => F64Floor
      0x9D => F64Trunc
      0x9E => F64Nearest
      0x9F => F64Sqrt
      0xA0 => F64Add
      0xA1 => F64Sub
      0xA2 => F64Mul
      0xA3 => F64Div
      0xA4 => F64Min
      0xA5 => F64Max
      0xA6 => F64Copysign
      0xA7 => I32WrapI64
      0xA8 => I32TruncF32S
      0xA9 => I32TruncF32U
      0xAA => I32TruncF64S
      0xAB => I32TruncF64U
      0xAC => I64ExtendI32S
      0xAD => I64ExtendI32U
      0xAE => I64TruncF32S
      0xAF => I64TruncF32U
      0xB0 => I64TruncF64S
      0xB1 => I64TruncF64U
      0xB2 => F32ConvertI32S
      0xB3 => F32ConvertI32U
      0xB4 => F32ConvertI64S
      0xB5 => F32ConvertI64U
      0xB6 => F32DemoteF64
      0xB7 => F64ConvertI32S
      0xB8 => F64ConvertI32U
      0xB9 => F64ConvertI64S
      0xBA => F64ConvertI64U
      0xBB => F64PromoteF32
      0xBC => I32ReinterpretF32
      0xBD => I64ReinterpretF64
      0xBE => F32ReinterpretI32
      0xBF => F64ReinterpretI64
      0xC0 => I32Extend8S
      0xC1 => I32Extend16S
      0xC2 => I64Extend8S
      0xC3 => I64Extend16S
      0xC4 => I64Extend32S
      0xD0 => RefNull(self.read_valtype())
      0xD1 => RefIsNull
      0xD2 => RefFunc(self.read_u32())
      0xFC => {
        let sub = self.read_u32()
        match sub {
          0 => I32TruncSatF32S
          1 => I32TruncSatF32U
          2 => I32TruncSatF64S
          3 => I32TruncSatF64U
          4 => I64TruncSatF32S
          5 => I64TruncSatF32U
          6 => I64TruncSatF64S
          7 => I64TruncSatF64U
          8 => {
            let didx = self.read_u32()
            let midx = self.read_u32()
            MemoryInit(didx, midx)
          }
          9 => DataDrop(self.read_u32())
          10 => {
            let dst = self.read_u32()
            let src = self.read_u32()
            MemoryCopy(dst, src)
          }
          11 => MemoryFill(self.read_u32())
          12 => {
            let eidx = self.read_u32()
            let tidx = self.read_u32()
            TableInit(eidx, tidx)
          }
          13 => ElemDrop(self.read_u32())
          14 => {
            let dst = self.read_u32()
            let src = self.read_u32()
            TableCopy(dst, src)
          }
          15 => TableGrow(self.read_u32())
          16 => TableSize(self.read_u32())
          17 => TableFill(self.read_u32())
          _ =>
            raise DecodeError(
              "unsupported 0xFC sub-opcode \{sub} at \{self.pos}",
            )
        }
      }
      0xFE => {
        let sub = self.read_u32()
        match sub {
          0x00 => MemoryAtomicNotify(self.read_memarg())
          0x01 => MemoryAtomicWait32(self.read_memarg())
          0x02 => MemoryAtomicWait64(self.read_memarg())
          0x03 => {
            let flags = self.read_byte()
            if flags != 0 {
              raise DecodeError(
                "atomic.fence expects 0x00 immediate, got \{flags} at \{self.pos}",
              )
            }
            AtomicFence
          }
          0x10 => I32AtomicLoad(self.read_memarg())
          0x11 => I64AtomicLoad(self.read_memarg())
          0x12 => I32AtomicLoad8U(self.read_memarg())
          0x13 => I32AtomicLoad16U(self.read_memarg())
          0x14 => I64AtomicLoad8U(self.read_memarg())
          0x15 => I64AtomicLoad16U(self.read_memarg())
          0x16 => I64AtomicLoad32U(self.read_memarg())
          0x17 => I32AtomicStore(self.read_memarg())
          0x18 => I64AtomicStore(self.read_memarg())
          0x19 => I32AtomicStore8(self.read_memarg())
          0x1A => I32AtomicStore16(self.read_memarg())
          0x1B => I64AtomicStore8(self.read_memarg())
          0x1C => I64AtomicStore16(self.read_memarg())
          0x1D => I64AtomicStore32(self.read_memarg())
          0x1E => I32AtomicRmwAdd(self.read_memarg())
          0x1F => I64AtomicRmwAdd(self.read_memarg())
          0x20 => I32AtomicRmw8AddU(self.read_memarg())
          0x21 => I32AtomicRmw16AddU(self.read_memarg())
          0x22 => I64AtomicRmw8AddU(self.read_memarg())
          0x23 => I64AtomicRmw16AddU(self.read_memarg())
          0x24 => I64AtomicRmw32AddU(self.read_memarg())
          0x25 => I32AtomicRmwSub(self.read_memarg())
          0x26 => I64AtomicRmwSub(self.read_memarg())
          0x27 => I32AtomicRmw8SubU(self.read_memarg())
          0x28 => I32AtomicRmw16SubU(self.read_memarg())
          0x29 => I64AtomicRmw8SubU(self.read_memarg())
          0x2A => I64AtomicRmw16SubU(self.read_memarg())
          0x2B => I64AtomicRmw32SubU(self.read_memarg())
          0x2C => I32AtomicRmwAnd(self.read_memarg())
          0x2D => I64AtomicRmwAnd(self.read_memarg())
          0x2E => I32AtomicRmw8AndU(self.read_memarg())
          0x2F => I32AtomicRmw16AndU(self.read_memarg())
          0x30 => I64AtomicRmw8AndU(self.read_memarg())
          0x31 => I64AtomicRmw16AndU(self.read_memarg())
          0x32 => I64AtomicRmw32AndU(self.read_memarg())
          0x33 => I32AtomicRmwOr(self.read_memarg())
          0x34 => I64AtomicRmwOr(self.read_memarg())
          0x35 => I32AtomicRmw8OrU(self.read_memarg())
          0x36 => I32AtomicRmw16OrU(self.read_memarg())
          0x37 => I64AtomicRmw8OrU(self.read_memarg())
          0x38 => I64AtomicRmw16OrU(self.read_memarg())
          0x39 => I64AtomicRmw32OrU(self.read_memarg())
          0x3A => I32AtomicRmwXor(self.read_memarg())
          0x3B => I64AtomicRmwXor(self.read_memarg())
          0x3C => I32AtomicRmw8XorU(self.read_memarg())
          0x3D => I32AtomicRmw16XorU(self.read_memarg())
          0x3E => I64AtomicRmw8XorU(self.read_memarg())
          0x3F => I64AtomicRmw16XorU(self.read_memarg())
          0x40 => I64AtomicRmw32XorU(self.read_memarg())
          0x41 => I32AtomicRmwXchg(self.read_memarg())
          0x42 => I64AtomicRmwXchg(self.read_memarg())
          0x43 => I32AtomicRmw8XchgU(self.read_memarg())
          0x44 => I32AtomicRmw16XchgU(self.read_memarg())
          0x45 => I64AtomicRmw8XchgU(self.read_memarg())
          0x46 => I64AtomicRmw16XchgU(self.read_memarg())
          0x47 => I64AtomicRmw32XchgU(self.read_memarg())
          0x48 => I32AtomicRmwCmpxchg(self.read_memarg())
          0x49 => I64AtomicRmwCmpxchg(self.read_memarg())
          0x4A => I32AtomicRmw8CmpxchgU(self.read_memarg())
          0x4B => I32AtomicRmw16CmpxchgU(self.read_memarg())
          0x4C => I64AtomicRmw8CmpxchgU(self.read_memarg())
          0x4D => I64AtomicRmw16CmpxchgU(self.read_memarg())
          0x4E => I64AtomicRmw32CmpxchgU(self.read_memarg())
          _ =>
            raise DecodeError(
              "unsupported 0xFE sub-opcode \{sub} at \{self.pos}",
            )
        }
      }
      0xFD => {
        // subopcode は符号なし LEB128（0xFC/0xFE と同じ経路。1 バイト固定ではない）。
        let sub = self.read_u32()
        match sub {
          // SIMD S3a: v128.load / v128.store。memarg は Phase 7 の基本
          // load/store と同じ align/offset の u32 LEB で、欠落・切断は
          // `read_memarg` が DecodeError にする。
          0x00 => V128Load(self.read_memarg())
          0x0B => V128Store(self.read_memarg())
          // SIMD S3b: メモリ残り 20 命令。memarg は `read_memarg`、
          // lane 即値は memarg の直後に 1 バイトで、範囲外・欠落は
          // `read_lane`/`read_memarg` が明示 DecodeError にする。
          // widen load 6 命令（すべて 8B 読み）。
          0x01 => V128LoadExtend(I8x8S, self.read_memarg())
          0x02 => V128LoadExtend(I8x8U, self.read_memarg())
          0x03 => V128LoadExtend(I16x4S, self.read_memarg())
          0x04 => V128LoadExtend(I16x4U, self.read_memarg())
          0x05 => V128LoadExtend(I32x2S, self.read_memarg())
          0x06 => V128LoadExtend(I32x2U, self.read_memarg())
          // splat load 4 命令（1/2/4/8B 読み）。
          0x07 => V128LoadSplat(W8, self.read_memarg())
          0x08 => V128LoadSplat(W16, self.read_memarg())
          0x09 => V128LoadSplat(W32, self.read_memarg())
          0x0A => V128LoadSplat(W64, self.read_memarg())
          // lane load 4 命令（memarg の後に lane 即値。8→16 lane ... 64→2 lane）。
          0x54 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.load8_lane", 16)
            V128LoadLane(W8, lane, ma)
          }
          0x55 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.load16_lane", 8)
            V128LoadLane(W16, lane, ma)
          }
          0x56 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.load32_lane", 4)
            V128LoadLane(W32, lane, ma)
          }
          0x57 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.load64_lane", 2)
            V128LoadLane(W64, lane, ma)
          }
          // lane store 4 命令（同じく memarg の後に lane 即値）。
          0x58 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.store8_lane", 16)
            V128StoreLane(W8, lane, ma)
          }
          0x59 => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.store16_lane", 8)
            V128StoreLane(W16, lane, ma)
          }
          0x5A => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.store32_lane", 4)
            V128StoreLane(W32, lane, ma)
          }
          0x5B => {
            let ma = self.read_memarg()
            let lane = self.read_lane("v128.store64_lane", 2)
            V128StoreLane(W64, lane, ma)
          }
          // zero load 2 命令（4/8B 読み、上位はゼロ埋め）。
          0x5C => V128LoadZero(W32, self.read_memarg())
          0x5D => V128LoadZero(W64, self.read_memarg())
          0x0C => {
            let bytes = self.read_bytes(16)
            let w0 = read_v128_word_le(bytes, 0)
            let w1 = read_v128_word_le(bytes, 8)
            V128Const(w0, w1)
          }
          // S2: 整数 lane 命令（23 mnemonics）。lane 即値は 1 バイトで、
          // shape ごとの範囲を `read_lane` が検査する。
          // splat: i8x16/i16x8/i32x4/i64x2
          0x0F => V128Splat(I8x16U)
          0x10 => V128Splat(I16x8U)
          0x11 => V128Splat(I32x4)
          0x12 => V128Splat(I64x2)
          // extract: i8x16_s / i8x16_u
          0x15 =>
            V128ExtractLane(I8x16S, self.read_lane("i8x16.extract_lane_s", 16))
          0x16 =>
            V128ExtractLane(I8x16U, self.read_lane("i8x16.extract_lane_u", 16))
          // replace: i8x16
          0x17 =>
            V128ReplaceLane(I8x16U, self.read_lane("i8x16.replace_lane", 16))
          // extract: i16x8_s / i16x8_u
          0x18 =>
            V128ExtractLane(I16x8S, self.read_lane("i16x8.extract_lane_s", 8))
          0x19 =>
            V128ExtractLane(I16x8U, self.read_lane("i16x8.extract_lane_u", 8))
          // replace: i16x8
          0x1A =>
            V128ReplaceLane(I16x8U, self.read_lane("i16x8.replace_lane", 8))
          // extract/replace: i32x4
          0x1B =>
            V128ExtractLane(I32x4, self.read_lane("i32x4.extract_lane", 4))
          0x1C =>
            V128ReplaceLane(I32x4, self.read_lane("i32x4.replace_lane", 4))
          // extract/replace: i64x2
          0x1D =>
            V128ExtractLane(I64x2, self.read_lane("i64x2.extract_lane", 2))
          0x1E =>
            V128ReplaceLane(I64x2, self.read_lane("i64x2.replace_lane", 2))
          // bool: any_true / all_true
          0x53 => V128AnyTrue
          0x63 => V128AllTrue(I8x16U)
          0x83 => V128AllTrue(I16x8U)
          0xA3 => V128AllTrue(I32x4)
          0xC3 => V128AllTrue(I64x2)
          // bitmask
          0x64 => V128Bitmask(I8x16U)
          0x84 => V128Bitmask(I16x8U)
          0xA4 => V128Bitmask(I32x4)
          0xC4 => V128Bitmask(I64x2)
          0x51 => V128Xor
          // SIMD S4a: i8x16.shuffle / i8x16.swizzle。
          // shuffle は 16 バイトの lane index を読み、各 0..31 を検査する。
          // 16B 欠落・切断は `read_bytes(16)` が DecodeError にする。
          0x0D => {
            let bytes = self.read_bytes(16)
            let lanes : Array[Int32] = []
            for i = 0; i < 16; i = i + 1 {
              let lane = bytes[i].to_int()
              if lane < 0 || lane > 31 {
                raise DecodeError(
                  "i8x16.shuffle lane \{lane} out of range 0..31 at \{self.pos}",
                )
              }
              lanes.push(lane)
            }
            I8x16Shuffle(lanes)
          }
          0x0E => I8x16Swizzle
          // SIMD S4a: v128 論理・bitselect（0x4D..0x50, 0x52。0x51 xor は S1）。
          0x4D => V128Not
          0x4E => V128And
          0x4F => V128AndNot
          0x50 => V128Or
          0x52 => V128Bitselect
          // SIMD S4b: i8x16 整数演算 17 命令。
          // 単項 3（abs/neg/popcnt）。
          0x60 => I8x16Unary(Abs)
          0x61 => I8x16Unary(Neg)
          0x62 => I8x16Unary(Popcnt)
          // shift 3（shl/shr_s/shr_u）。shift 量は実行時の i32 で即値なし。
          0x6B => I8x16Shift(Shl)
          0x6C => I8x16Shift(ShrS)
          0x6D => I8x16Shift(ShrU)
          // 二項 11（add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/
          // min_s/min_u/max_s/max_u/avgr_u）。
          0x6E => I8x16Bin(Add)
          0x6F => I8x16Bin(AddSatS)
          0x70 => I8x16Bin(AddSatU)
          0x71 => I8x16Bin(Sub)
          0x72 => I8x16Bin(SubSatS)
          0x73 => I8x16Bin(SubSatU)
          0x76 => I8x16Bin(MinS)
          0x77 => I8x16Bin(MinU)
          0x78 => I8x16Bin(MaxS)
          0x79 => I8x16Bin(MaxU)
          0x7B => I8x16Bin(AvgrU)
          // SIMD S4c: 整数比較 36 命令。結果は v128 のマスク（lane ごとに
          // 全ビット 1/0）。i8x16/i16x8/i32x4 は eq/ne/lt_s/lt_u/gt_s/gt_u/
          // le_s/le_u/ge_s/ge_u の 10 ずつ、i64x2 は符号付き 6 のみ。
          // i8x16（0x23-0x2C）。
          0x23 => V128Cmp(I8x16Eq)
          0x24 => V128Cmp(I8x16Ne)
          0x25 => V128Cmp(I8x16LtS)
          0x26 => V128Cmp(I8x16LtU)
          0x27 => V128Cmp(I8x16GtS)
          0x28 => V128Cmp(I8x16GtU)
          0x29 => V128Cmp(I8x16LeS)
          0x2A => V128Cmp(I8x16LeU)
          0x2B => V128Cmp(I8x16GeS)
          0x2C => V128Cmp(I8x16GeU)
          // i16x8（0x2D-0x36）。
          0x2D => V128Cmp(I16x8Eq)
          0x2E => V128Cmp(I16x8Ne)
          0x2F => V128Cmp(I16x8LtS)
          0x30 => V128Cmp(I16x8LtU)
          0x31 => V128Cmp(I16x8GtS)
          0x32 => V128Cmp(I16x8GtU)
          0x33 => V128Cmp(I16x8LeS)
          0x34 => V128Cmp(I16x8LeU)
          0x35 => V128Cmp(I16x8GeS)
          0x36 => V128Cmp(I16x8GeU)
          // i32x4（0x37-0x40）。
          0x37 => V128Cmp(I32x4Eq)
          0x38 => V128Cmp(I32x4Ne)
          0x39 => V128Cmp(I32x4LtS)
          0x3A => V128Cmp(I32x4LtU)
          0x3B => V128Cmp(I32x4GtS)
          0x3C => V128Cmp(I32x4GtU)
          0x3D => V128Cmp(I32x4LeS)
          0x3E => V128Cmp(I32x4LeU)
          0x3F => V128Cmp(I32x4GeS)
          0x40 => V128Cmp(I32x4GeU)
          // i64x2（0xD6-0xDB、符号付きのみ）。subopcode は u32 LEB128 なので
          // バイト列は 0xD6 0x01 等になる。
          0xD6 => V128Cmp(I64x2Eq)
          0xD7 => V128Cmp(I64x2Ne)
          0xD8 => V128Cmp(I64x2LtS)
          0xD9 => V128Cmp(I64x2GtS)
          0xDA => V128Cmp(I64x2LeS)
          0xDB => V128Cmp(I64x2GeS)
          // SIMD S4d: i16x8 整数演算 18 命令（比較 10 は S4c で実装済み）。
          // subopcode 0x80 以上は u32 LEB128 なので、バイト列は 0x80 0x01 等
          // の 2 バイトになる（`read_u32` が復号する）。
          // 単項 2（abs/neg）。
          0x80 => I16x8Unary(Abs)
          0x81 => I16x8Unary(Neg)
          // q15mulr_sat_s（二項 1）。
          0x82 => I16x8Bin(Q15MulrSatS)
          // shift 3（shl/shr_s/shr_u）。shift 量は実行時の i32 で即値なし。
          0x8B => I16x8Shift(Shl)
          0x8C => I16x8Shift(ShrS)
          0x8D => I16x8Shift(ShrU)
          // 二項 12（add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/mul/
          // min_s/min_u/max_s/max_u/avgr_u。q15mulr_sat_s は 0x82）。
          0x8E => I16x8Bin(Add)
          0x8F => I16x8Bin(AddSatS)
          0x90 => I16x8Bin(AddSatU)
          0x91 => I16x8Bin(Sub)
          0x92 => I16x8Bin(SubSatS)
          0x93 => I16x8Bin(SubSatU)
          0x95 => I16x8Bin(Mul)
          0x96 => I16x8Bin(MinS)
          0x97 => I16x8Bin(MinU)
          0x98 => I16x8Bin(MaxS)
          0x99 => I16x8Bin(MaxU)
          0x9B => I16x8Bin(AvgrU)
          // SIMD S4e: i32x4 / i64x2 整数演算 20 命令（比較は S4c で実装済み）。
          // subopcode 0x80 以上は u32 LEB128 なので、バイト列は 0xA0 0x01 等
          // の 2 バイトになる（`read_u32` が復号する）。
          // i32x4 単項 2（abs/neg）。
          0xA0 => I32x4Unary(Abs)
          0xA1 => I32x4Unary(Neg)
          // i32x4 shift 3（shl/shr_s/shr_u）。shift 量は実行時の i32 で即値なし。
          0xAB => I32x4Shift(Shl)
          0xAC => I32x4Shift(ShrS)
          0xAD => I32x4Shift(ShrU)
          // i32x4 二項 7（add/sub/mul/min_s/min_u/max_s/max_u）。
          0xAE => I32x4Bin(Add)
          0xB1 => I32x4Bin(Sub)
          0xB5 => I32x4Bin(Mul)
          0xB6 => I32x4Bin(MinS)
          0xB7 => I32x4Bin(MinU)
          0xB8 => I32x4Bin(MaxS)
          0xB9 => I32x4Bin(MaxU)
          // i64x2 単項 2（abs/neg）。
          0xC0 => I64x2Unary(Abs)
          0xC1 => I64x2Unary(Neg)
          // i64x2 shift 3（shl/shr_s/shr_u）。
          0xCB => I64x2Shift(Shl)
          0xCC => I64x2Shift(ShrS)
          0xCD => I64x2Shift(ShrU)
          // i64x2 二項 3（add/sub/mul。仕様上 min/max はない）。
          0xCE => I64x2Bin(Add)
          0xD1 => I64x2Bin(Sub)
          0xD5 => I64x2Bin(Mul)
          // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot の
          // 33 命令（S4 の最後の整数 SIMD）。subopcode は u32 LEB128。
          // narrow（4）: i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u。
          0x65 => V128Narrow(I8x16I16x8S)
          0x66 => V128Narrow(I8x16I16x8U)
          0x85 => V128Narrow(I16x8I32x4S)
          0x86 => V128Narrow(I16x8I32x4U)
          // extadd_pairwise（4）: 隣接 2 lane を幅倍に拡張して加算。
          0x7C => V128ExtAddPairwise(I16x8I8x16S)
          0x7D => V128ExtAddPairwise(I16x8I8x16U)
          0x7E => V128ExtAddPairwise(I32x4I16x8S)
          0x7F => V128ExtAddPairwise(I32x4I16x8U)
          // extend（12）: 下位/上位半分の lane を符号/ゼロ拡張。
          0x87 => V128Extend(I16x8LowI8x16S)
          0x88 => V128Extend(I16x8HighI8x16S)
          0x89 => V128Extend(I16x8LowI8x16U)
          0x8A => V128Extend(I16x8HighI8x16U)
          0xA7 => V128Extend(I32x4LowI16x8S)
          0xA8 => V128Extend(I32x4HighI16x8S)
          0xA9 => V128Extend(I32x4LowI16x8U)
          0xAA => V128Extend(I32x4HighI16x8U)
          0xC7 => V128Extend(I64x2LowI32x4S)
          0xC8 => V128Extend(I64x2HighI32x4S)
          0xC9 => V128Extend(I64x2LowI32x4U)
          0xCA => V128Extend(I64x2HighI32x4U)
          // extmul（12）: 2 入力の下位/上位半分を拡張して乗算。
          0x9C => V128ExtMul(I16x8LowI8x16S)
          0x9D => V128ExtMul(I16x8HighI8x16S)
          0x9E => V128ExtMul(I16x8LowI8x16U)
          0x9F => V128ExtMul(I16x8HighI8x16U)
          0xBC => V128ExtMul(I32x4LowI16x8S)
          0xBD => V128ExtMul(I32x4HighI16x8S)
          0xBE => V128ExtMul(I32x4LowI16x8U)
          0xBF => V128ExtMul(I32x4HighI16x8U)
          0xDC => V128ExtMul(I64x2LowI32x4S)
          0xDD => V128ExtMul(I64x2HighI32x4S)
          0xDE => V128ExtMul(I64x2LowI32x4U)
          0xDF => V128ExtMul(I64x2HighI32x4U)
          // dot（1）: i32x4.dot_i16x8_s。
          0xBA => V128DotI16x8S
          // SIMD S5a: f32x4 / f64x2 浮動小数点命令 36 命令。
          // splat 2（f32x4 0x13 / f64x2 0x14）。
          0x13 => V128SplatF(F32x4)
          0x14 => V128SplatF(F64x2)
          // lane 4（extract 0x1F/0x21、replace 0x20/0x22）。lane 即値は 1 バイトで、
          // f32x4 は 0..3、f64x2 は 0..1。範囲外・欠落は `read_lane` が DecodeError。
          0x1F =>
            V128ExtractLaneF(F32x4, self.read_lane("f32x4.extract_lane", 4))
          0x20 =>
            V128ReplaceLaneF(F32x4, self.read_lane("f32x4.replace_lane", 4))
          0x21 =>
            V128ExtractLaneF(F64x2, self.read_lane("f64x2.extract_lane", 2))
          0x22 =>
            V128ReplaceLaneF(F64x2, self.read_lane("f64x2.replace_lane", 2))
          // 丸め（f32x4: ceil 0x67 / floor 0x68 / trunc 0x69 / nearest 0x6A、
          // f64x2: ceil 0x74 / floor 0x75 / trunc 0x7A / nearest 0x94）。
          0x67 => V128FloatUn(F32x4, Ceil)
          0x68 => V128FloatUn(F32x4, Floor)
          0x69 => V128FloatUn(F32x4, Trunc)
          0x6A => V128FloatUn(F32x4, Nearest)
          0x74 => V128FloatUn(F64x2, Ceil)
          0x75 => V128FloatUn(F64x2, Floor)
          0x7A => V128FloatUn(F64x2, Trunc)
          0x94 => V128FloatUn(F64x2, Nearest)
          // f32x4 単項（abs 0xE0 / neg 0xE1 / sqrt 0xE3）と二項
          // （add 0xE4 / sub 0xE5 / mul 0xE6 / div 0xE7 / min 0xE8 /
          // max 0xE9 / pmin 0xEA / pmax 0xEB）。
          0xE0 => V128FloatUn(F32x4, Abs)
          0xE1 => V128FloatUn(F32x4, Neg)
          0xE3 => V128FloatUn(F32x4, Sqrt)
          0xE4 => V128FloatBin(F32x4, Add)
          0xE5 => V128FloatBin(F32x4, Sub)
          0xE6 => V128FloatBin(F32x4, Mul)
          0xE7 => V128FloatBin(F32x4, Div)
          0xE8 => V128FloatBin(F32x4, Min)
          0xE9 => V128FloatBin(F32x4, Max)
          0xEA => V128FloatBin(F32x4, Pmin)
          0xEB => V128FloatBin(F32x4, Pmax)
          // f64x2 単項（abs 0xEC / neg 0xED / sqrt 0xEF）と二項
          // （add 0xF0 / sub 0xF1 / mul 0xF2 / div 0xF3 / min 0xF4 /
          // max 0xF5 / pmin 0xF6 / pmax 0xF7）。
          0xEC => V128FloatUn(F64x2, Abs)
          0xED => V128FloatUn(F64x2, Neg)
          0xEF => V128FloatUn(F64x2, Sqrt)
          0xF0 => V128FloatBin(F64x2, Add)
          0xF1 => V128FloatBin(F64x2, Sub)
          0xF2 => V128FloatBin(F64x2, Mul)
          0xF3 => V128FloatBin(F64x2, Div)
          0xF4 => V128FloatBin(F64x2, Min)
          0xF5 => V128FloatBin(F64x2, Max)
          0xF6 => V128FloatBin(F64x2, Pmin)
          0xF7 => V128FloatBin(F64x2, Pmax)
          // SIMD S5b: f32x4 / f64x2 浮動小数点比較・変換 22 命令。
          // 比較 12（f32x4.eq/ne/lt/gt/le/ge 0x41-0x46、
          // f64x2.eq/ne/lt/gt/le/ge 0x47-0x4C）。
          0x41 => V128FloatCmp(F32x4, Eq)
          0x42 => V128FloatCmp(F32x4, Ne)
          0x43 => V128FloatCmp(F32x4, Lt)
          0x44 => V128FloatCmp(F32x4, Gt)
          0x45 => V128FloatCmp(F32x4, Le)
          0x46 => V128FloatCmp(F32x4, Ge)
          0x47 => V128FloatCmp(F64x2, Eq)
          0x48 => V128FloatCmp(F64x2, Ne)
          0x49 => V128FloatCmp(F64x2, Lt)
          0x4A => V128FloatCmp(F64x2, Gt)
          0x4B => V128FloatCmp(F64x2, Le)
          0x4C => V128FloatCmp(F64x2, Ge)
          // 変換 10（demote 0x5E / promote 0x5F / trunc_sat_f32x4 0xF8, 0xF9 /
          // convert_i32x4 0xFA, 0xFB / trunc_sat_f64x2 0xFC, 0xFD /
          // convert_low_i32x4 0xFE, 0xFF）。
          0x5E => V128Convert(F32x4DemoteF64x2Zero)
          0x5F => V128Convert(F64x2PromoteLowF32x4)
          0xF8 => V128Convert(I32x4TruncSatF32x4S)
          0xF9 => V128Convert(I32x4TruncSatF32x4U)
          0xFA => V128Convert(F32x4ConvertI32x4S)
          0xFB => V128Convert(F32x4ConvertI32x4U)
          0xFC => V128Convert(I32x4TruncSatF64x2SZero)
          0xFD => V128Convert(I32x4TruncSatF64x2UZero)
          0xFE => V128Convert(F64x2ConvertLowI32x4S)
          0xFF => V128Convert(F64x2ConvertLowI32x4U)
          _ =>
            raise DecodeError(
              "unsupported 0xFD sub-opcode \{sub} at \{self.pos}",
            )
        }
      }
      _ => raise DecodeError("unsupported opcode 0x\{op} at \{self.pos}")
    }
    frames[frames.length() - 1].out.push(instr)
  }
  ([], 0x0B)
}

///|
fn parse_name_section(data : Bytes, func_names : Map[Int32, String]) -> Unit {
  let r = Reader::new(data)
  while r.pos < r.len {
    try {
      let sub_id = r.read_byte()
      let sub_len = r.read_u32()
      let sub_end = r.pos + sub_len
      if sub_id == 1 {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let idx = r.read_u32()
          let nm = r.read_string()
          func_names[idx] = nm
        }
      }
      r.pos = sub_end
    } catch {
      _ => break
    }
  }
}

///|
pub fn decode(bytes : Bytes) -> WasmModule raise DecodeError {
  if bytes.length() < 8 ||
    bytes[0] != b'\x00' ||
    bytes[1] != b'\x61' ||
    bytes[2] != b'\x73' ||
    bytes[3] != b'\x6D' ||
    bytes[4] != b'\x01' ||
    bytes[5] != b'\x00' ||
    bytes[6] != b'\x00' ||
    bytes[7] != b'\x00' {
    raise DecodeError("invalid WebAssembly magic/version header")
  }
  let r = Reader::new(bytes)
  r.pos = 8
  let types : Array[FuncType] = []
  let imports : Array[Import] = []
  let func_type_indices : Array[Int32] = []
  let tables : Array[TableDef] = []
  let memories : Array[Limits] = []
  let globals : Array[GlobalDef] = []
  let tags : Array[Int32] = []
  let exports : Array[Export] = []
  let mut start : Int32? = None
  let elems : Array[ElemSeg] = []
  let codes : Array[FuncBody] = []
  let datas : Array[DataSeg] = []
  let customs : Array[CustomSection] = []
  let func_names : Map[Int32, String] = Map([])

  while r.pos < r.len {
    let sec_id = r.read_byte()
    let sec_len = r.read_u32()
    let sec_end = r.pos + sec_len
    match sec_id {
      0 => {
        let cname = r.read_string()
        let payload = r.read_bytes(sec_end - r.pos)
        if cname == "name" {
          parse_name_section(payload, func_names)
        } else {
          customs.push({ name: cname, data: payload, })
        }
      }
      1 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let form = r.read_byte()
          if form != 0x60 {
            raise DecodeError("expected functype 0x60, got \{form}")
          }
          let np = r.read_u32()
          let params : Array[ValType] = Array(capacity=np)
          for _j = 0; _j < np; _j = _j + 1 {
            params.push(r.read_valtype())
          }
          let nr = r.read_u32()
          let results : Array[ValType] = Array(capacity=nr)
          for _j = 0; _j < nr; _j = _j + 1 {
            results.push(r.read_valtype())
          }
          types.push({ params, results, })
        }
      }
      2 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let module_name = r.read_string()
          let name = r.read_string()
          let kind = r.read_byte()
          let desc : ImportDesc = match kind {
            0 => Func(r.read_u32())
            1 => {
              let et = r.read_valtype()
              let lim = r.read_limits()
              Table(et, lim)
            }
            2 => Memory(r.read_limits())
            3 => {
              let vt = r.read_valtype()
              let is_mut = r.read_byte() != 0
              Global(vt, is_mut)
            }
            _ => raise DecodeError("unknown import kind \{kind}")
          }
          imports.push({ module_name, name, desc, })
        }
      }
      3 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          func_type_indices.push(r.read_u32())
        }
      }
      4 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let elem_type = r.read_valtype()
          let limits = r.read_limits()
          tables.push({ elem_type, limits, })
        }
      }
      5 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          memories.push(r.read_limits())
        }
      }
      6 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let val_type = r.read_valtype()
          let is_mut = r.read_byte() != 0
          let init = r.read_expr()
          globals.push({ val_type, is_mut, init, })
        }
      }
      7 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let name = r.read_string()
          let k = r.read_byte()
          let kind : ExportKind = match k {
            0 => Func
            1 => Table
            2 => Memory
            3 => Global
            4 => Tag
            _ => raise DecodeError("unknown export kind \{k}")
          }
          let index = r.read_u32()
          exports.push({ name, kind, index, })
        }
      }
      8 => start = Some(r.read_u32())
      9 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let flags = r.read_u32()
          let (mode, elem_type, func_indices) : (
            ElemMode,
            ValType,
            Array[Int32],
          ) = match flags {
            0 => {
              let offset = r.read_expr()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Active(0, offset), FuncRef, idxs)
            }
            1 => {
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Passive, FuncRef, idxs)
            }
            2 => {
              let tidx = r.read_u32()
              let offset = r.read_expr()
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Active(tidx, offset), FuncRef, idxs)
            }
            3 => {
              let _ek = r.read_byte()
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                idxs.push(r.read_u32())
              }
              (Declarative, FuncRef, idxs)
            }
            4 | 5 | 6 | 7 => {
              let mode : ElemMode = if flags == 4 {
                Active(0, r.read_expr())
              } else if flags == 5 {
                Passive
              } else if flags == 6 {
                let tidx = r.read_u32()
                Active(tidx, r.read_expr())
              } else {
                Declarative
              }
              let et = if flags == 4 { FuncRef } else { r.read_valtype() }
              let n = r.read_u32()
              let idxs : Array[Int32] = Array(capacity=n)
              for _j = 0; _j < n; _j = _j + 1 {
                let expr = r.read_expr()
                let fidx = match expr {
                  [RefFunc(f)] => f
                  _ => -1
                }
                idxs.push(fidx)
              }
              (mode, et, idxs)
            }
            _ => raise DecodeError("unknown elem segment flags \{flags}")
          }
          elems.push({ mode, elem_type, func_indices, })
        }
      }
      10 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let body_size = r.read_u32()
          let body_end = r.pos + body_size
          let local_decl_cnt = r.read_u32()
          let locals : Array[ValType] = []
          for _j = 0; _j < local_decl_cnt; _j = _j + 1 {
            let n = r.read_u32()
            let vt = r.read_valtype()
            for _k = 0; _k < n; _k = _k + 1 {
              locals.push(vt)
            }
          }
          let body = r.read_expr()
          if r.pos != body_end {
            raise DecodeError(
              "function body size mismatch: pos=\{r.pos}, end=\{body_end}",
            )
          }
          codes.push({ locals, body, })
        }
      }
      11 => {
        let cnt = r.read_u32()
        for _i = 0; _i < cnt; _i = _i + 1 {
          let flags = r.read_u32()
          let mode : DataMode = match flags {
            0 => Active(0, r.read_expr())
            1 => Passive
            2 => {
              let midx = r.read_u32()
              Active(midx, r.read_expr())
            }
            _ => raise DecodeError("unknown data segment flags \{flags}")
          }
          let dlen = r.read_u32()
          let seg = r.read_bytes(dlen)
          datas.push({ mode, data: seg, })
        }
      }
      12 => {
        let _dc = r.read_u32()
      }
      13 => {
        let count = r.read_u32()
        for _i = 0; _i < count; _i = _i + 1 {
          if r.read_byte() != 0 {
            raise DecodeError("unsupported exception tag attribute at \{r.pos}")
          }
          let tidx = r.read_u32()
          if tidx < 0 ||
            tidx >= types.length() ||
            !types[tidx].results.is_empty() {
            raise DecodeError("invalid exception tag type index \{tidx}")
          }
          tags.push(tidx)
        }
        if r.pos != sec_end {
          raise DecodeError("exception tag section size mismatch")
        }
      }
      _ => raise DecodeError("unsupported section id \{sec_id}")
    }
    r.pos = sec_end
  }

  for exp in exports {
    if exp.kind == Tag && (exp.index < 0 || exp.index >= tags.length()) {
      raise DecodeError("invalid exported exception tag index \{exp.index}")
    }
  }

  {
    types,
    imports,
    func_type_indices,
    tables,
    memories,
    globals,
    tags,
    exports,
    start,
    elems,
    codes,
    datas,
    customs,
    func_names,
  }
}
