///|
/// Pure MoonBit scalar SIMD runtime helpers emitted to `rt/simd_scalar.mbt`.
/// Used by scalarized SIMD chunks on JS and wasm-gc targets to avoid boxing
/// 128-bit V128 values.
fn emit_rt_simd_scalar() -> String {
  (
    #|///|
    #|pub fn simd_splat_i8(v : Int) -> Int {
    #|  let b = v & 0xFF
    #|  b | (b << 8) | (b << 16) | (b << 24)
    #|}
    #|
    #|///|
    #|pub fn simd_splat_i16(v : Int) -> Int {
    #|  let w = v & 0xFFFF
    #|  w | (w << 16)
    #|}
    #|
    #|///|
    #|pub fn simd_pack_i64(lo : Int, hi : Int) -> Int64 {
    #|  lo.reinterpret_as_uint().to_uint64().reinterpret_as_int64() |
    #|  (hi.to_int64() << 32)
    #|}
    #|
    #|///|
    #|pub fn simd_i32_abs(v : Int) -> Int {
    #|  if v < 0 { 0 - v } else { v }
    #|}
    #|
    #|///|
    #|pub fn simd_i32_min_s(a : Int, b : Int) -> Int {
    #|  if a < b { a } else { b }
    #|}
    #|
    #|///|
    #|pub fn simd_i32_max_s(a : Int, b : Int) -> Int {
    #|  if a > b { a } else { b }
    #|}
    #|
    #|///|
    #|pub fn simd_i32_min_u(a : Int, b : Int) -> Int {
    #|  if a.reinterpret_as_uint() < b.reinterpret_as_uint() { a } else { b }
    #|}
    #|
    #|///|
    #|pub fn simd_i32_max_u(a : Int, b : Int) -> Int {
    #|  if a.reinterpret_as_uint() > b.reinterpret_as_uint() { a } else { b }
    #|}
    #|
    #|///|
    #|pub fn simd_shr_u32(v : Int, s : Int) -> Int {
    #|  (v.reinterpret_as_uint() >> (s & 31)).reinterpret_as_int()
    #|}
    #|
    #|///|
    #|pub fn simd_i8x4_eq(a : Int, b : Int) -> Int {
    #|  let x = a ^ b
    #|  let m0 = if (x & 0xFF) == 0 { 0xFF } else { 0 }
    #|  let m1 = if (x & 0xFF00) == 0 { 0xFF00 } else { 0 }
    #|  let m2 = if (x & 0xFF0000) == 0 { 0xFF0000 } else { 0 }
    #|  let m3 = if (x & -16777216) == 0 { -16777216 } else { 0 }
    #|  m0 | m1 | m2 | m3
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_bitmask(w0 : Int, w1 : Int, w2 : Int, w3 : Int) -> Int {
    #|  let mut r = 0
    #|  if (w0 & 0x80) != 0 { r = r | 1 }
    #|  if (w0 & 0x8000) != 0 { r = r | 2 }
    #|  if (w0 & 0x800000) != 0 { r = r | 4 }
    #|  if w0 < 0 { r = r | 8 }
    #|  if (w1 & 0x80) != 0 { r = r | 16 }
    #|  if (w1 & 0x8000) != 0 { r = r | 32 }
    #|  if (w1 & 0x800000) != 0 { r = r | 64 }
    #|  if w1 < 0 { r = r | 128 }
    #|  if (w2 & 0x80) != 0 { r = r | 256 }
    #|  if (w2 & 0x8000) != 0 { r = r | 512 }
    #|  if (w2 & 0x800000) != 0 { r = r | 1024 }
    #|  if w2 < 0 { r = r | 2048 }
    #|  if (w3 & 0x80) != 0 { r = r | 4096 }
    #|  if (w3 & 0x8000) != 0 { r = r | 8192 }
    #|  if (w3 & 0x800000) != 0 { r = r | 16384 }
    #|  if w3 < 0 { r = r | 32768 }
    #|  r
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_dot_i32(a : Int, b : Int) -> Int {
    #|  let al = (a << 16) >> 16
    #|  let ah = a >> 16
    #|  let bl = (b << 16) >> 16
    #|  let bh = b >> 16
    #|  al * bl + ah * bh
    #|}
    #|
    #|pub fn simd_i32x4_bitmask(w0 : Int, w1 : Int, w2 : Int, w3 : Int) -> Int {
    #|  let mut r = 0
    #|  if w0 < 0 { r = r | 1 }
    #|  if w1 < 0 { r = r | 2 }
    #|  if w2 < 0 { r = r | 4 }
    #|  if w3 < 0 { r = r | 8 }
    #|  r
    #|}
    #|
  )
}
