///|
fn emit_rt_simd() -> String {
  (
    #|///|
    #|pub fn Memory::load_v128_unchecked(self : Memory, addr : Int) -> (Int64, Int64) {
    #|  (self.load_i64_unchecked(addr), self.load_i64_unchecked(addr + 8))
    #|}
    #|
    #|///|
    #|pub fn Memory::load_v128(self : Memory, addr : Int) -> (Int64, Int64) {
    #|  let limit = self.byte_len - 16
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.load_v128_unchecked(addr)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_v128_unchecked(self : Memory, addr : Int, vec : (Int64, Int64)) -> Unit {
    #|  self.store_i64_unchecked(addr, vec.0)
    #|  self.store_i64_unchecked(addr + 8, vec.1)
    #|}
    #|
    #|///|
    #|pub fn Memory::store_v128(self : Memory, addr : Int, vec : (Int64, Int64)) -> Unit {
    #|  let limit = self.byte_len - 16
    #|  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {
    #|    abort("wasm trap: out of bounds memory access")
    #|  }
    #|  self.store_v128_unchecked(addr, vec)
    #|}
    #|
    #|///|
    #|fn simd_mask(bits : Int) -> Int64 {
    #|  if bits == 64 { -1L } else { (1L << bits) - 1L }
    #|}
    #|
    #|///|
    #|pub fn simd_get(vec : (Int64, Int64), bits : Int, lane : Int) -> Int64 {
    #|  let offset = lane * bits
    #|  let half = if offset < 64 { vec.0 } else { vec.1 }
    #|  (half >> (offset & 63)) & simd_mask(bits)
    #|}
    #|
    #|///|
    #|pub fn simd_sign(value : Int64, bits : Int) -> Int64 {
    #|  let shift = 64 - bits
    #|  (value << shift) >> shift
    #|}
    #|
    #|///|
    #|pub fn simd_put(vec : (Int64, Int64), bits : Int, lane : Int, value : Int64) -> (Int64, Int64) {
    #|  let offset = lane * bits
    #|  let shift = offset & 63
    #|  let mask = simd_mask(bits)
    #|  let value = (value & mask) << shift
    #|  let keep = (mask << shift).lnot()
    #|  if offset < 64 {
    #|    ((vec.0 & keep) | value, vec.1)
    #|  } else {
    #|    (vec.0, (vec.1 & keep) | value)
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_splat(bits : Int, value : Int64) -> (Int64, Int64) {
    #|  let mut half = 0L
    #|  let v = value & simd_mask(bits)
    #|  for shift = 0; shift < 64; shift = shift + bits { half = half | (v << shift) }
    #|  (half, half)
    #|}
    #|
    #|///|
    #|pub fn simd_shuffle(a : (Int64, Int64), b : (Int64, Int64), indices : (Int64, Int64)) -> (Int64, Int64) {
    #|  let mut result = (0L, 0L)
    #|  for i in 0..<16 {
    #|    let idx = simd_get(indices, 8, i).to_int()
    #|    let byte = if idx < 16 { simd_get(a, 8, idx) } else { simd_get(b, 8, idx - 16) }
    #|    result = simd_put(result, 8, i, byte)
    #|  }
    #|  result
    #|}
    #|
    #|///|
    #|pub fn simd_swizzle(a : (Int64, Int64), indices : (Int64, Int64)) -> (Int64, Int64) {
    #|  let mut result = (0L, 0L)
    #|  for i in 0..<16 {
    #|    let idx = simd_get(indices, 8, i).to_int()
    #|    if idx < 16 { result = simd_put(result, 8, i, simd_get(a, 8, idx)) }
    #|  }
    #|  result
    #|}
    #|
    #|///|
    #|pub fn simd_not(a : (Int64, Int64)) -> (Int64, Int64) { (a.0.lnot(), a.1.lnot()) }
    #|
    #|///|
    #|pub fn simd_bitop(a : (Int64, Int64), b : (Int64, Int64), op : Int) -> (Int64, Int64) {
    #|  match op {
    #|    0x4E => (a.0 & b.0, a.1 & b.1)
    #|    0x4F => (a.0 & b.0.lnot(), a.1 & b.1.lnot())
    #|    0x50 => (a.0 | b.0, a.1 | b.1)
    #|    _ => (a.0 ^ b.0, a.1 ^ b.1)
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_bitselect(a : (Int64, Int64), b : (Int64, Int64), mask : (Int64, Int64)) -> (Int64, Int64) {
    #|  ((a.0 & mask.0) | (b.0 & mask.0.lnot()), (a.1 & mask.1) | (b.1 & mask.1.lnot()))
    #|}
    #|
    #|///|
    #|pub fn simd_any_true(a : (Int64, Int64)) -> Int { if (a.0 | a.1) != 0L { 1 } else { 0 } }
    #|
    #|
    #|///|
    #|pub fn Memory::simd_load_special(self : Memory, addr : Int, op : Int) -> (Int64, Int64) {
    #|  match op {
    #|    0x07 => simd_splat(8, self.load_i8_u(addr).to_int64())
    #|    0x08 => simd_splat(16, self.load_i16_u(addr).to_int64())
    #|    0x09 => simd_splat(32, self.load_i32(addr).to_int64())
    #|    0x0A => simd_splat(64, self.load_i64(addr))
    #|    0x5C => (self.load_i32(addr).reinterpret_as_uint().to_int64(), 0L)
    #|    0x5D => (self.load_i64(addr), 0L)
    #|    _ => {
    #|      let bits = 8 << ((op - 1) / 2)
    #|      let raw = (self.load_i64(addr), 0L)
    #|      simd_extend(raw, bits, false, (op & 1) != 0)
    #|    }
    #|  }
    #|}
    #|
    #|///|
    #|pub fn Memory::simd_load_lane(self : Memory, addr : Int, v : (Int64, Int64), bits : Int, lane : Int) -> (Int64, Int64) {
    #|  let x = match bits {
    #|    8 => self.load_i8_u(addr).to_int64()
    #|    16 => self.load_i16_u(addr).to_int64()
    #|    32 => self.load_i32(addr).to_int64()
    #|    _ => self.load_i64(addr)
    #|  }
    #|  simd_put(v, bits, lane, x)
    #|}
    #|
    #|///|
    #|pub fn Memory::simd_store_lane(self : Memory, addr : Int, v : (Int64, Int64), bits : Int, lane : Int) -> Unit {
    #|  let x = simd_get(v, bits, lane)
    #|  match bits {
    #|    8 => self.store_8(addr, x.to_int())
    #|    16 => self.store_16(addr, x.to_int())
    #|    32 => self.store_i32(addr, x.to_int())
    #|    _ => self.store_i64(addr, x)
    #|  }
    #|}
    #|
    #|///|
    #|fn simd_extend(v : (Int64, Int64), bits : Int, high : Bool, signed : Bool) -> (Int64, Int64) {
    #|  let start = if high { 64 / bits } else { 0 }
    #|  let mut result = (0L, 0L)
    #|  for i in 0..<(64 / bits) {
    #|    let x = simd_get(v, bits, start + i)
    #|    result = simd_put(result, bits * 2, i, if signed { simd_sign(x, bits) } else { x })
    #|  }
    #|  result
    #|}
    #|
    #|///|
    #|fn simd_map(v : (Int64, Int64), bits : Int, f : (Int64) -> Int64) -> (Int64, Int64) {
    #|  let mut r = (0L, 0L)
    #|  for i in 0..<(128 / bits) {
    #|    r = simd_put(r, bits, i, f(simd_get(v, bits, i)))
    #|  }
    #|  r
    #|}
    #|
    #|///|
    #|fn simd_zip(a : (Int64, Int64), b : (Int64, Int64), bits : Int, f : (Int64, Int64) -> Int64) -> (Int64, Int64) {
    #|  let mut r = (0L, 0L)
    #|  for i in 0..<(128 / bits) {
    #|    r = simd_put(r, bits, i, f(simd_get(a, bits, i), simd_get(b, bits, i)))
    #|  }
    #|  r
    #|}
    #|
    #|///|
    #|fn simd_all(v : (Int64, Int64), bits : Int) -> Int {
    #|  for i in 0..<(128 / bits) { if simd_get(v, bits, i) == 0L { return 0 } }
    #|  1
    #|}
    #|
    #|///|
    #|fn simd_bitmask(v : (Int64, Int64), bits : Int) -> Int {
    #|  let mut r = 0
    #|  for i in 0..<(128 / bits) {
    #|    if simd_sign(simd_get(v, bits, i), bits) < 0L { r = r | (1 << i) }
    #|  }
    #|  r
    #|}
    #|
    #|///|
    #|fn simd_clamp(x : Int64, bits : Int, signed : Bool) -> Int64 {
    #|  let lo = if signed { -(1L << (bits - 1)) } else { 0L }
    #|  let hi = if signed { (1L << (bits - 1)) - 1L } else { simd_mask(bits) }
    #|  if x < lo { lo } else if x > hi { hi } else { x }
    #|}
    #|
    #|///|
    #|fn simd_narrow(a : (Int64, Int64), b : (Int64, Int64), bits : Int, signed : Bool) -> (Int64, Int64) {
    #|  let mut r = (0L, 0L)
    #|  let n = 64 / bits
    #|  for i in 0..<(n * 2) {
    #|    let source = if i < n { a } else { b }
    #|    let x = simd_sign(simd_get(source, bits * 2, i % n), bits * 2)
    #|    r = simd_put(r, bits, i, simd_clamp(x, bits, signed))
    #|  }
    #|  r
    #|}
  )
}
