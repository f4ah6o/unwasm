///|
fn Reader::read_simd(
  self : Reader,
  sub : Int32,
  offset : Int32,
) -> Instr raise DecodeError {
  match sub {
    0x00 => V128Load(self.read_memarg())
    0x01..<=0x0A | 0x5C | 0x5D => SimdMem(sub, self.read_memarg(), -1)
    0x0B => V128Store(self.read_memarg())
    0x54..<=0x5B => {
      let ma = self.read_memarg()
      let lane = self.read_byte()
      let bits = 8 << ((sub - 0x54) & 3)
      if lane >= 128 / bits {
        raise DecodeError("invalid SIMD memory lane at byte \{self.pos - 1}")
      }
      SimdMem(sub, ma, lane)
    }
    0x0C | 0x0D => {
      let mut lo = 0L
      let mut hi = 0L
      for i in 0..<16 {
        let byte = self.read_byte()
        if sub == 0x0D && byte >= 32 {
          raise DecodeError(
            "invalid SIMD shuffle index at byte \{self.pos - 1}",
          )
        }
        if i < 8 {
          lo = lo | (byte.to_int64() << (i * 8))
        } else {
          hi = hi | (byte.to_int64() << ((i - 8) * 8))
        }
      }
      if sub == 0x0C {
        V128Const(lo, hi)
      } else {
        SimdShuffle(lo, hi)
      }
    }
    0x15..<=0x22 => {
      let (bits, _, _) = simd_lane_spec(sub)
      let lane = self.read_byte()
      if lane >= 128 / bits {
        raise DecodeError("invalid SIMD lane index at byte \{self.pos - 1}")
      }
      SimdLane(sub, lane)
    }
    0x0E..<=0x14 | 0x4D..<=0x53 => SimdOp(sub)
    _ =>
      match simd_numeric(sub) {
        Some(_) => SimdOp(sub)
        None =>
          raise DecodeError(
            "unsupported SIMD (0xFD sub-opcode \{sub}) at byte \{offset}",
          )
      }
  }
}

///|
fn simd_literal(lo : Int64, hi : Int64) -> String {
  "(\{lo}L, \{hi}L)"
}

///|
fn simd_lane_spec(op : Int32) -> (Int32, ValType, Bool) {
  match op {
    0x15 | 0x16 => (8, I32, false)
    0x17 => (8, I32, true)
    0x18 | 0x19 => (16, I32, false)
    0x1A => (16, I32, true)
    0x1B => (32, I32, false)
    0x1C => (32, I32, true)
    0x1D => (64, I64, false)
    0x1E => (64, I64, true)
    0x1F => (32, F32, false)
    0x20 => (32, F32, true)
    0x21 => (64, F64, false)
    _ => (64, F64, true)
  }
}

///|
fn simd_scalar_bits(arg : String, ty : ValType) -> String {
  match ty {
    I32 => "(\{arg}).to_int64()"
    I64 => arg
    F32 => "(\{arg}).reinterpret_as_int().to_int64()"
    F64 => "(\{arg}).reinterpret_as_int64()"
    _ => abort("not a SIMD scalar")
  }
}

///|
fn FuncEmitter::emit_simd_lane(
  self : FuncEmitter,
  op : Int32,
  lane : Int32,
) -> Unit raise TranspileError {
  let (bits, ty, replace) = simd_lane_spec(op)
  if replace {
    self.emit_bin(V128, fn(vec, arg) {
      "@rt.simd_put(\{vec}, \{bits}, \{lane}, \{simd_scalar_bits(arg, ty)})"
    })
  } else {
    self.emit_un(ty, fn(vec) {
      let get = "@rt.simd_get(\{vec}, \{bits}, \{lane})"
      match ty {
        I32 =>
          if op == 0x15 || op == 0x18 {
            "@rt.simd_sign(\{get}, \{bits}).to_int()"
          } else {
            "\{get}.to_int()"
          }
        I64 => get
        F32 => "Float::reinterpret_from_int(\{get}.to_int())"
        F64 => "\{get}.reinterpret_as_double()"
        _ => abort("not a SIMD scalar")
      }
    })
  }
}

///|
fn FuncEmitter::emit_simd_op(
  self : FuncEmitter,
  op : Int32,
) -> Unit raise TranspileError {
  match op {
    0x0E => self.emit_bin(V128, fn(a, b) { "@rt.simd_swizzle(\{a}, \{b})" })
    0x0F..<=0x14 => {
      let (bits, ty) = match op {
        0x0F => (8, I32)
        0x10 => (16, I32)
        0x11 => (32, I32)
        0x12 => (64, I64)
        0x13 => (32, F32)
        _ => (64, F64)
      }
      self.emit_un(V128, fn(a) {
        "@rt.simd_splat(\{bits}, \{simd_scalar_bits(a, ty)})"
      })
    }
    0x4D => self.emit_un(V128, fn(a) { "@rt.simd_not(\{a})" })
    0x4E..<=0x51 =>
      self.emit_bin(V128, fn(a, b) { "@rt.simd_bitop(\{a}, \{b}, \{op})" })
    0x52 => {
      let (mask, _) = self.pop_slot()
      let (b, _) = self.pop_slot()
      let (a, _) = self.pop_slot()
      self.push_val(V128, "@rt.simd_bitselect(\{a}, \{b}, \{mask})")
    }
    0x53 => self.emit_un(I32, fn(a) { "@rt.simd_any_true(\{a})" })
    _ =>
      match simd_numeric(op) {
        Some((name, 1, vt)) => self.emit_un(vt, fn(a) { "@rt.\{name}(\{a})" })
        Some((name, 2, vt)) =>
          self.emit_bin(vt, fn(a, b) { "@rt.\{name}(\{a}, \{b})" })
        _ => raise TranspileError("unsupported SIMD lowering \{op}")
      }
  }
}

///|
fn instrs_have_simd(instrs : Array[Instr]) -> Bool {
  instrs.any(fn(instr) {
    match instr {
      V128Const(_)
      | V128Load(_)
      | V128Store(_)
      | SimdMem(_)
      | SimdOp(_)
      | SimdLane(_)
      | SimdShuffle(_) => true
      Block(_, body) | Loop(_, body) => instrs_have_simd(body)
      If(_, yes, no) => instrs_have_simd(yes) || instrs_have_simd(no)
      LegacyTry(_, body, catches, _) =>
        instrs_have_simd(body) ||
        catches.any(fn(c) { instrs_have_simd(c.body) })
      _ => false
    }
  })
}

///|
fn module_has_simd(m : WasmModule) -> Bool {
  m.codes.any(fn(code) { instrs_have_simd(code.body) })
}

///|
fn FuncEmitter::emit_simd_mem(
  self : FuncEmitter,
  op : Int32,
  ma : MemArg,
  lane : Int32,
) -> Unit raise TranspileError {
  if lane < 0 {
    let (a, _, af, _, _) = self.pop_slot_full()
    let (addr, _) = self.emit_addr_opt(a, af, ma.offset)
    self.push_val(V128, "rt.mem.simd_load_special(\{addr}, \{op})")
  } else {
    let (v, _) = self.pop_slot()
    let (a, _, af, _, _) = self.pop_slot_full()
    let width = 8 << ((op - 0x54) & 3)
    let (addr, _) = self.emit_addr_opt(a, af, ma.offset)
    if op < 0x58 {
      self.push_val(
        V128,
        "rt.mem.simd_load_lane(\{addr}, \{v}, \{width}, \{lane})",
      )
    } else {
      self.flush_stack()
      self.line("rt.mem.simd_store_lane(\{addr}, \{v}, \{width}, \{lane})")
    }
  }
}
