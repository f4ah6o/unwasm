///|
/// Pure MoonBit scalarized 128-bit SIMD runtime fallback helpers.
///
/// Emitted into `rt/simd_scalar.mbt` when `TranspileConfig.simd_mode` is
/// `SimdMode::Scalar` or `SimdMode::Auto`, providing `@simd`-free V128
/// operations over four 32-bit integer lanes (`w0`, `w1`, `w2`, `w3`).
fn emit_rt_simd_scalar() -> String {
  (
    #|///|
    #|pub(all) struct SimdV128 {
    #|  w0 : Int
    #|  w1 : Int
    #|  w2 : Int
    #|  w3 : Int
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_const(a : Int, b : Int, c : Int, d : Int) -> SimdV128 {
    #|  { w0: a, w1: b, w2: c, w3: d }
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_const(lo : Int64, hi : Int64) -> SimdV128 {
    #|  {
    #|    w0: lo.to_int(),
    #|    w1: (lo >> 32).to_int(),
    #|    w2: hi.to_int(),
    #|    w3: (hi >> 32).to_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_not(a : SimdV128) -> SimdV128 {
    #|  { w0: a.w0.lnot(), w1: a.w1.lnot(), w2: a.w2.lnot(), w3: a.w3.lnot() }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_and(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 & b.w0, w1: a.w1 & b.w1, w2: a.w2 & b.w2, w3: a.w3 & b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_andnot(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: a.w0 & b.w0.lnot(),
    #|    w1: a.w1 & b.w1.lnot(),
    #|    w2: a.w2 & b.w2.lnot(),
    #|    w3: a.w3 & b.w3.lnot(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_or(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 | b.w0, w1: a.w1 | b.w1, w2: a.w2 | b.w2, w3: a.w3 | b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_xor(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 ^ b.w0, w1: a.w1 ^ b.w1, w2: a.w2 ^ b.w2, w3: a.w3 ^ b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_bitselect(a : SimdV128, b : SimdV128, m : SimdV128) -> SimdV128 {
    #|  simd_v128_or(simd_v128_and(a, m), simd_v128_andnot(b, m))
    #|}
    #|
    #|///|
    #|pub fn simd_v128_any_true(a : SimdV128) -> Int {
    #|  if (a.w0 | a.w1 | a.w2 | a.w3) != 0 { 1 } else { 0 }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_splat(v : Int) -> SimdV128 {
    #|  { w0: v, w1: v, w2: v, w3: v }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_extract_lane(a : SimdV128, lane : Int) -> Int {
    #|  match lane {
    #|    0 => a.w0
    #|    1 => a.w1
    #|    2 => a.w2
    #|    _ => a.w3
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_replace_lane(a : SimdV128, lane : Int, v : Int) -> SimdV128 {
    #|  match lane {
    #|    0 => { w0: v, w1: a.w1, w2: a.w2, w3: a.w3 }
    #|    1 => { w0: a.w0, w1: v, w2: a.w2, w3: a.w3 }
    #|    2 => { w0: a.w0, w1: a.w1, w2: v, w3: a.w3 }
    #|    _ => { w0: a.w0, w1: a.w1, w2: a.w2, w3: v }
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_add(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 + b.w0, w1: a.w1 + b.w1, w2: a.w2 + b.w2, w3: a.w3 + b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_sub(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 - b.w0, w1: a.w1 - b.w1, w2: a.w2 - b.w2, w3: a.w3 - b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_mul(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  { w0: a.w0 * b.w0, w1: a.w1 * b.w1, w2: a.w2 * b.w2, w3: a.w3 * b.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_neg(a : SimdV128) -> SimdV128 {
    #|  { w0: 0 - a.w0, w1: 0 - a.w1, w2: 0 - a.w2, w3: 0 - a.w3 }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_splat(v : Float) -> SimdV128 {
    #|  let b = v.reinterpret_as_int()
    #|  { w0: b, w1: b, w2: b, w3: b }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_extract_lane(a : SimdV128, lane : Int) -> Float {
    #|  Float::reinterpret_from_int(simd_i32x4_extract_lane(a, lane))
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_replace_lane(a : SimdV128, lane : Int, v : Float) -> SimdV128 {
    #|  simd_i32x4_replace_lane(a, lane, v.reinterpret_as_int())
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_add(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: (Float::reinterpret_from_int(a.w0) + Float::reinterpret_from_int(b.w0)).reinterpret_as_int(),
    #|    w1: (Float::reinterpret_from_int(a.w1) + Float::reinterpret_from_int(b.w1)).reinterpret_as_int(),
    #|    w2: (Float::reinterpret_from_int(a.w2) + Float::reinterpret_from_int(b.w2)).reinterpret_as_int(),
    #|    w3: (Float::reinterpret_from_int(a.w3) + Float::reinterpret_from_int(b.w3)).reinterpret_as_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_sub(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: (Float::reinterpret_from_int(a.w0) - Float::reinterpret_from_int(b.w0)).reinterpret_as_int(),
    #|    w1: (Float::reinterpret_from_int(a.w1) - Float::reinterpret_from_int(b.w1)).reinterpret_as_int(),
    #|    w2: (Float::reinterpret_from_int(a.w2) - Float::reinterpret_from_int(b.w2)).reinterpret_as_int(),
    #|    w3: (Float::reinterpret_from_int(a.w3) - Float::reinterpret_from_int(b.w3)).reinterpret_as_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_mul(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: (Float::reinterpret_from_int(a.w0) * Float::reinterpret_from_int(b.w0)).reinterpret_as_int(),
    #|    w1: (Float::reinterpret_from_int(a.w1) * Float::reinterpret_from_int(b.w1)).reinterpret_as_int(),
    #|    w2: (Float::reinterpret_from_int(a.w2) * Float::reinterpret_from_int(b.w2)).reinterpret_as_int(),
    #|    w3: (Float::reinterpret_from_int(a.w3) * Float::reinterpret_from_int(b.w3)).reinterpret_as_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_div(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: (Float::reinterpret_from_int(a.w0) / Float::reinterpret_from_int(b.w0)).reinterpret_as_int(),
    #|    w1: (Float::reinterpret_from_int(a.w1) / Float::reinterpret_from_int(b.w1)).reinterpret_as_int(),
    #|    w2: (Float::reinterpret_from_int(a.w2) / Float::reinterpret_from_int(b.w2)).reinterpret_as_int(),
    #|    w3: (Float::reinterpret_from_int(a.w3) / Float::reinterpret_from_int(b.w3)).reinterpret_as_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_neg(a : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: a.w0 ^ -2147483648,
    #|    w1: a.w1 ^ -2147483648,
    #|    w2: a.w2 ^ -2147483648,
    #|    w3: a.w3 ^ -2147483648,
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_abs(a : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: a.w0 & 0x7FFFFFFF,
    #|    w1: a.w1 & 0x7FFFFFFF,
    #|    w2: a.w2 & 0x7FFFFFFF,
    #|    w3: a.w3 & 0x7FFFFFFF,
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_eq(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 == b.w0 { -1 } else { 0 },
    #|    w1: if a.w1 == b.w1 { -1 } else { 0 },
    #|    w2: if a.w2 == b.w2 { -1 } else { 0 },
    #|    w3: if a.w3 == b.w3 { -1 } else { 0 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_ne(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 != b.w0 { -1 } else { 0 },
    #|    w1: if a.w1 != b.w1 { -1 } else { 0 },
    #|    w2: if a.w2 != b.w2 { -1 } else { 0 },
    #|    w3: if a.w3 != b.w3 { -1 } else { 0 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_lt_s(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 < b.w0 { -1 } else { 0 },
    #|    w1: if a.w1 < b.w1 { -1 } else { 0 },
    #|    w2: if a.w2 < b.w2 { -1 } else { 0 },
    #|    w3: if a.w3 < b.w3 { -1 } else { 0 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_gt_s(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 > b.w0 { -1 } else { 0 },
    #|    w1: if a.w1 > b.w1 { -1 } else { 0 },
    #|    w2: if a.w2 > b.w2 { -1 } else { 0 },
    #|    w3: if a.w3 > b.w3 { -1 } else { 0 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_min_s(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 < b.w0 { a.w0 } else { b.w0 },
    #|    w1: if a.w1 < b.w1 { a.w1 } else { b.w1 },
    #|    w2: if a.w2 < b.w2 { a.w2 } else { b.w2 },
    #|    w3: if a.w3 < b.w3 { a.w3 } else { b.w3 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_max_s(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  {
    #|    w0: if a.w0 > b.w0 { a.w0 } else { b.w0 },
    #|    w1: if a.w1 > b.w1 { a.w1 } else { b.w1 },
    #|    w2: if a.w2 > b.w2 { a.w2 } else { b.w2 },
    #|    w3: if a.w3 > b.w3 { a.w3 } else { b.w3 },
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shl(a : SimdV128, shift : Int) -> SimdV128 {
    #|  let k = shift & 31
    #|  { w0: a.w0 << k, w1: a.w1 << k, w2: a.w2 << k, w3: a.w3 << k }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shr_s(a : SimdV128, shift : Int) -> SimdV128 {
    #|  let k = shift & 31
    #|  { w0: a.w0 >> k, w1: a.w1 >> k, w2: a.w2 >> k, w3: a.w3 >> k }
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shr_u(a : SimdV128, shift : Int) -> SimdV128 {
    #|  let k = shift & 31
    #|  {
    #|    w0: (a.w0.reinterpret_as_uint() >> k).reinterpret_as_int(),
    #|    w1: (a.w1.reinterpret_as_uint() >> k).reinterpret_as_int(),
    #|    w2: (a.w2.reinterpret_as_uint() >> k).reinterpret_as_int(),
    #|    w3: (a.w3.reinterpret_as_uint() >> k).reinterpret_as_int(),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_splat(v : Int64) -> SimdV128 {
    #|  simd_i64x2_const(v, v)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_extract_lane(a : SimdV128, lane : Int) -> Int64 {
    #|  let lo = if lane == 0 { a.w0 } else { a.w2 }
    #|  let hi = if lane == 0 { a.w1 } else { a.w3 }
    #|  lo.reinterpret_as_uint().to_uint64().reinterpret_as_int64() |
    #|  (hi.to_int64() << 32)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_replace_lane(a : SimdV128, lane : Int, v : Int64) -> SimdV128 {
    #|  let lo = v.to_int()
    #|  let hi = (v >> 32).to_int()
    #|  if lane == 0 {
    #|    { w0: lo, w1: hi, w2: a.w2, w3: a.w3 }
    #|  } else {
    #|    { w0: a.w0, w1: a.w1, w2: lo, w3: hi }
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_add(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    simd_i64x2_extract_lane(a, 0) + simd_i64x2_extract_lane(b, 0),
    #|    simd_i64x2_extract_lane(a, 1) + simd_i64x2_extract_lane(b, 1),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_sub(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    simd_i64x2_extract_lane(a, 0) - simd_i64x2_extract_lane(b, 0),
    #|    simd_i64x2_extract_lane(a, 1) - simd_i64x2_extract_lane(b, 1),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_mul(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    simd_i64x2_extract_lane(a, 0) * simd_i64x2_extract_lane(b, 0),
    #|    simd_i64x2_extract_lane(a, 1) * simd_i64x2_extract_lane(b, 1),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_neg(a : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    0L - simd_i64x2_extract_lane(a, 0),
    #|    0L - simd_i64x2_extract_lane(a, 1),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_splat(v : Double) -> SimdV128 {
    #|  simd_i64x2_splat(v.reinterpret_as_int64())
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_extract_lane(a : SimdV128, lane : Int) -> Double {
    #|  simd_i64x2_extract_lane(a, lane).reinterpret_as_double()
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_replace_lane(a : SimdV128, lane : Int, v : Double) -> SimdV128 {
    #|  simd_i64x2_replace_lane(a, lane, v.reinterpret_as_int64())
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_add(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    (simd_f64x2_extract_lane(a, 0) + simd_f64x2_extract_lane(b, 0)).reinterpret_as_int64(),
    #|    (simd_f64x2_extract_lane(a, 1) + simd_f64x2_extract_lane(b, 1)).reinterpret_as_int64(),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_sub(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    (simd_f64x2_extract_lane(a, 0) - simd_f64x2_extract_lane(b, 0)).reinterpret_as_int64(),
    #|    (simd_f64x2_extract_lane(a, 1) - simd_f64x2_extract_lane(b, 1)).reinterpret_as_int64(),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_mul(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    (simd_f64x2_extract_lane(a, 0) * simd_f64x2_extract_lane(b, 0)).reinterpret_as_int64(),
    #|    (simd_f64x2_extract_lane(a, 1) * simd_f64x2_extract_lane(b, 1)).reinterpret_as_int64(),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_div(a : SimdV128, b : SimdV128) -> SimdV128 {
    #|  simd_i64x2_const(
    #|    (simd_f64x2_extract_lane(a, 0) / simd_f64x2_extract_lane(b, 0)).reinterpret_as_int64(),
    #|    (simd_f64x2_extract_lane(a, 1) / simd_f64x2_extract_lane(b, 1)).reinterpret_as_int64(),
    #|  )
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_neg(a : SimdV128) -> SimdV128 {
    #|  { w0: a.w0, w1: a.w1 ^ -2147483648, w2: a.w2, w3: a.w3 ^ -2147483648 }
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_abs(a : SimdV128) -> SimdV128 {
    #|  { w0: a.w0, w1: a.w1 & 0x7FFFFFFF, w2: a.w2, w3: a.w3 & 0x7FFFFFFF }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_load_scalar(mem : Memory, addr : Int) -> SimdV128 {
    #|  let base = mem.check_v128(addr)
    #|  {
    #|    w0: mem.load_i32_unchecked(base),
    #|    w1: mem.load_i32_unchecked(base + 4),
    #|    w2: mem.load_i32_unchecked(base + 8),
    #|    w3: mem.load_i32_unchecked(base + 12),
    #|  }
    #|}
    #|
    #|///|
    #|pub fn simd_v128_store_scalar(mem : Memory, addr : Int, v : SimdV128) -> Unit {
    #|  let base = mem.check_v128(addr)
    #|  mem.store_i32_unchecked(base, v.w0)
    #|  mem.store_i32_unchecked(base + 4, v.w1)
    #|  mem.store_i32_unchecked(base + 8, v.w2)
    #|  mem.store_i32_unchecked(base + 12, v.w3)
    #|}
    #|
  )
}
