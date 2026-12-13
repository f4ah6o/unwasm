///|
// Fixed-width numeric SIMD opcodes in the pinned DuckDB-Wasm threads profile.
// The eval code below uses scalar MoonBit primitives; it never calls Wasm SIMD.
fn simd_numeric(op : Int32) -> (String, Int32, ValType)? {
  match op {
    0x23 => Some(("simd_i8x16_eq", 2, V128))
    0x24 => Some(("simd_i8x16_ne", 2, V128))
    0x25 => Some(("simd_i8x16_lt_s", 2, V128))
    0x26 => Some(("simd_i8x16_lt_u", 2, V128))
    0x27 => Some(("simd_i8x16_gt_s", 2, V128))
    0x2D => Some(("simd_i16x8_eq", 2, V128))
    0x2E => Some(("simd_i16x8_ne", 2, V128))
    0x2F => Some(("simd_i16x8_lt_s", 2, V128))
    0x30 => Some(("simd_i16x8_lt_u", 2, V128))
    0x31 => Some(("simd_i16x8_gt_s", 2, V128))
    0x37 => Some(("simd_i32x4_eq", 2, V128))
    0x38 => Some(("simd_i32x4_ne", 2, V128))
    0x39 => Some(("simd_i32x4_lt_s", 2, V128))
    0x3A => Some(("simd_i32x4_lt_u", 2, V128))
    0x3B => Some(("simd_i32x4_gt_s", 2, V128))
    0x3C => Some(("simd_i32x4_gt_u", 2, V128))
    0x3F => Some(("simd_i32x4_ge_s", 2, V128))
    0x40 => Some(("simd_i32x4_ge_u", 2, V128))
    0x42 => Some(("simd_f32x4_ne", 2, V128))
    0x43 => Some(("simd_f32x4_lt", 2, V128))
    0x47 => Some(("simd_f64x2_eq", 2, V128))
    0x48 => Some(("simd_f64x2_ne", 2, V128))
    0x49 => Some(("simd_f64x2_lt", 2, V128))
    0x4A => Some(("simd_f64x2_gt", 2, V128))
    0x4C => Some(("simd_f64x2_ge", 2, V128))
    0x5F => Some(("simd_f64x2_promote_low_f32x4", 1, V128))
    0x63 => Some(("simd_i8x16_all_true", 1, I32))
    0x66 => Some(("simd_i8x16_narrow_i16x8_u", 2, V128))
    0x67 => Some(("simd_f32x4_ceil", 1, V128))
    0x68 => Some(("simd_f32x4_floor", 1, V128))
    0x69 => Some(("simd_f32x4_trunc", 1, V128))
    0x6B => Some(("simd_i8x16_shl", 2, V128))
    0x6C => Some(("simd_i8x16_shr_s", 2, V128))
    0x6D => Some(("simd_i8x16_shr_u", 2, V128))
    0x6E => Some(("simd_i8x16_add", 2, V128))
    0x71 => Some(("simd_i8x16_sub", 2, V128))
    0x74 => Some(("simd_f64x2_ceil", 1, V128))
    0x75 => Some(("simd_f64x2_floor", 1, V128))
    0x76 => Some(("simd_i8x16_min_s", 2, V128))
    0x77 => Some(("simd_i8x16_min_u", 2, V128))
    0x78 => Some(("simd_i8x16_max_s", 2, V128))
    0x79 => Some(("simd_i8x16_max_u", 2, V128))
    0x7A => Some(("simd_f64x2_trunc", 1, V128))
    0x80 => Some(("simd_i16x8_abs", 1, V128))
    0x81 => Some(("simd_i16x8_neg", 1, V128))
    0x83 => Some(("simd_i16x8_all_true", 1, I32))
    0x86 => Some(("simd_i16x8_narrow_i32x4_u", 2, V128))
    0x87 => Some(("simd_i16x8_extend_low_i8x16_s", 1, V128))
    0x88 => Some(("simd_i16x8_extend_high_i8x16_s", 1, V128))
    0x89 => Some(("simd_i16x8_extend_low_i8x16_u", 1, V128))
    0x8A => Some(("simd_i16x8_extend_high_i8x16_u", 1, V128))
    0x8B => Some(("simd_i16x8_shl", 2, V128))
    0x8C => Some(("simd_i16x8_shr_s", 2, V128))
    0x8E => Some(("simd_i16x8_add", 2, V128))
    0x91 => Some(("simd_i16x8_sub", 2, V128))
    0x95 => Some(("simd_i16x8_mul", 2, V128))
    0x96 => Some(("simd_i16x8_min_s", 2, V128))
    0x97 => Some(("simd_i16x8_min_u", 2, V128))
    0x98 => Some(("simd_i16x8_max_s", 2, V128))
    0x99 => Some(("simd_i16x8_max_u", 2, V128))
    0x9E => Some(("simd_i16x8_extmul_low_i8x16_u", 2, V128))
    0x9F => Some(("simd_i16x8_extmul_high_i8x16_u", 2, V128))
    0xA0 => Some(("simd_i32x4_abs", 1, V128))
    0xA1 => Some(("simd_i32x4_neg", 1, V128))
    0xA4 => Some(("simd_i32x4_bitmask", 1, I32))
    0xA7 => Some(("simd_i32x4_extend_low_i16x8_s", 1, V128))
    0xA8 => Some(("simd_i32x4_extend_high_i16x8_s", 1, V128))
    0xA9 => Some(("simd_i32x4_extend_low_i16x8_u", 1, V128))
    0xAA => Some(("simd_i32x4_extend_high_i16x8_u", 1, V128))
    0xAB => Some(("simd_i32x4_shl", 2, V128))
    0xAC => Some(("simd_i32x4_shr_s", 2, V128))
    0xAD => Some(("simd_i32x4_shr_u", 2, V128))
    0xAE => Some(("simd_i32x4_add", 2, V128))
    0xB1 => Some(("simd_i32x4_sub", 2, V128))
    0xB5 => Some(("simd_i32x4_mul", 2, V128))
    0xB6 => Some(("simd_i32x4_min_s", 2, V128))
    0xB7 => Some(("simd_i32x4_min_u", 2, V128))
    0xB8 => Some(("simd_i32x4_max_s", 2, V128))
    0xB9 => Some(("simd_i32x4_max_u", 2, V128))
    0xC0 => Some(("simd_i64x2_abs", 1, V128))
    0xC7 => Some(("simd_i64x2_extend_low_i32x4_s", 1, V128))
    0xC8 => Some(("simd_i64x2_extend_high_i32x4_s", 1, V128))
    0xC9 => Some(("simd_i64x2_extend_low_i32x4_u", 1, V128))
    0xCA => Some(("simd_i64x2_extend_high_i32x4_u", 1, V128))
    0xCB => Some(("simd_i64x2_shl", 2, V128))
    0xCC => Some(("simd_i64x2_shr_s", 2, V128))
    0xCD => Some(("simd_i64x2_shr_u", 2, V128))
    0xCE => Some(("simd_i64x2_add", 2, V128))
    0xD1 => Some(("simd_i64x2_sub", 2, V128))
    0xD5 => Some(("simd_i64x2_mul", 2, V128))
    0xD6 => Some(("simd_i64x2_eq", 2, V128))
    0xD7 => Some(("simd_i64x2_ne", 2, V128))
    0xD8 => Some(("simd_i64x2_lt_s", 2, V128))
    0xD9 => Some(("simd_i64x2_gt_s", 2, V128))
    0xDB => Some(("simd_i64x2_ge_s", 2, V128))
    0xE0 => Some(("simd_f32x4_abs", 1, V128))
    0xE1 => Some(("simd_f32x4_neg", 1, V128))
    0xE4 => Some(("simd_f32x4_add", 2, V128))
    0xE5 => Some(("simd_f32x4_sub", 2, V128))
    0xE6 => Some(("simd_f32x4_mul", 2, V128))
    0xE7 => Some(("simd_f32x4_div", 2, V128))
    0xEB => Some(("simd_f32x4_pmax", 2, V128))
    0xEC => Some(("simd_f64x2_abs", 1, V128))
    0xED => Some(("simd_f64x2_neg", 1, V128))
    0xEF => Some(("simd_f64x2_sqrt", 1, V128))
    0xF0 => Some(("simd_f64x2_add", 2, V128))
    0xF1 => Some(("simd_f64x2_sub", 2, V128))
    0xF2 => Some(("simd_f64x2_mul", 2, V128))
    0xF3 => Some(("simd_f64x2_div", 2, V128))
    0xF7 => Some(("simd_f64x2_pmax", 2, V128))
    0xFA => Some(("simd_f32x4_convert_i32x4_s", 1, V128))
    0xFB => Some(("simd_f32x4_convert_i32x4_u", 1, V128))
    _ => None
  }
}

///|
fn emit_rt_simd_numeric() -> String {
  (
    #|///|
    #|pub fn simd_i8x16_eq(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if x.reinterpret_as_uint64() == y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if x.reinterpret_as_uint64() != y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_lt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if simd_sign(x, 8) < simd_sign(y, 8) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_lt_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_gt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if simd_sign(x, 8) > simd_sign(y, 8) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_eq(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if x.reinterpret_as_uint64() == y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if x.reinterpret_as_uint64() != y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_lt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if simd_sign(x, 16) < simd_sign(y, 16) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_lt_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_gt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if simd_sign(x, 16) > simd_sign(y, 16) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_eq(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() == y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() != y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_lt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if simd_sign(x, 32) < simd_sign(y, 32) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_lt_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_gt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if simd_sign(x, 32) > simd_sign(y, 32) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_gt_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() > y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_ge_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if simd_sign(x, 32) >= simd_sign(y, 32) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_ge_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() >= y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if Float::reinterpret_from_int(x.to_int()) != Float::reinterpret_from_int(y.to_int()) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_lt(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if Float::reinterpret_from_int(x.to_int()) < Float::reinterpret_from_int(y.to_int()) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_eq(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() == y.reinterpret_as_double() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() != y.reinterpret_as_double() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_lt(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() < y.reinterpret_as_double() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_gt(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() > y.reinterpret_as_double() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_ge(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() >= y.reinterpret_as_double() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_promote_low_f32x4(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  (Float::reinterpret_from_int(simd_get(a, 32, 0).to_int()).to_double().reinterpret_as_int64(), Float::reinterpret_from_int(simd_get(a, 32, 1).to_int()).to_double().reinterpret_as_int64())
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_all_true(a : (Int64, Int64)) -> Int {
    #|  simd_all(a, 8)
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_narrow_i16x8_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_narrow(a, b, 8, false)
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_ceil(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (Float::from_double(f64_ceil(Float::reinterpret_from_int(x.to_int()).to_double()))).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_floor(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (Float::from_double(f64_floor(Float::reinterpret_from_int(x.to_int()).to_double()))).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_trunc(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (Float::from_double(f64_trunc(Float::reinterpret_from_int(x.to_int()).to_double()))).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_shl(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 8, fn(x) { x << (n & 7) })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_shr_s(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 8, fn(x) { simd_sign(x, 8) >> (n & 7) })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_shr_u(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 8, fn(x) { (x.reinterpret_as_uint64() >> (n & 7)).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { x + y })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { x - y })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_ceil(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (f64_ceil(x.reinterpret_as_double())).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_floor(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (f64_floor(x.reinterpret_as_double())).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_min_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if simd_sign(x, 8) < simd_sign(y, 8) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_min_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_max_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if simd_sign(x, 8) > simd_sign(y, 8) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i8x16_max_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 8, fn(x, y) { if x.reinterpret_as_uint64() > y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_trunc(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (f64_trunc(x.reinterpret_as_double())).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_abs(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 16, fn(x) { let v = simd_sign(x, 16); if v < 0L { -v } else { v } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_neg(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 16, fn(x) { -x })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_all_true(a : (Int64, Int64)) -> Int {
    #|  simd_all(a, 16)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_narrow_i32x4_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_narrow(a, b, 16, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extend_low_i8x16_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 8, false, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extend_high_i8x16_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 8, true, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extend_low_i8x16_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 8, false, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extend_high_i8x16_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 8, true, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_shl(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 16, fn(x) { x << (n & 15) })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_shr_s(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 16, fn(x) { simd_sign(x, 16) >> (n & 15) })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { x + y })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { x - y })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_mul(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { x * y })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_min_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if simd_sign(x, 16) < simd_sign(y, 16) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_min_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_max_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if simd_sign(x, 16) > simd_sign(y, 16) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_max_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 16, fn(x, y) { if x.reinterpret_as_uint64() > y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extmul_low_i8x16_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(simd_extend(a, 8, false, false), simd_extend(b, 8, false, false), 16, fn(x, y) { x * y })
    #|}
    #|
    #|///|
    #|pub fn simd_i16x8_extmul_high_i8x16_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(simd_extend(a, 8, true, false), simd_extend(b, 8, true, false), 16, fn(x, y) { x * y })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_abs(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { let v = simd_sign(x, 32); if v < 0L { -v } else { v } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_neg(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { -x })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_bitmask(a : (Int64, Int64)) -> Int {
    #|  simd_bitmask(a, 32)
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_extend_low_i16x8_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 16, false, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_extend_high_i16x8_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 16, true, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_extend_low_i16x8_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 16, false, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_extend_high_i16x8_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 16, true, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shl(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { x << (n & 31) })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shr_s(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { simd_sign(x, 32) >> (n & 31) })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_shr_u(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (x.reinterpret_as_uint64() >> (n & 31)).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { x + y })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { x - y })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_mul(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { x * y })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_min_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if simd_sign(x, 32) < simd_sign(y, 32) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_min_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() < y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_max_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if simd_sign(x, 32) > simd_sign(y, 32) { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i32x4_max_u(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if x.reinterpret_as_uint64() > y.reinterpret_as_uint64() { x } else { y } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_abs(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { let v = simd_sign(x, 64); if v < 0L { -v } else { v } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_extend_low_i32x4_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 32, false, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_extend_high_i32x4_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 32, true, true)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_extend_low_i32x4_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 32, false, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_extend_high_i32x4_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_extend(a, 32, true, false)
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_shl(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { x << (n & 63) })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_shr_s(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { simd_sign(x, 64) >> (n & 63) })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_shr_u(a : (Int64, Int64), n : Int) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (x.reinterpret_as_uint64() >> (n & 63)).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { x + y })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { x - y })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_mul(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { x * y })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_eq(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_uint64() == y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_ne(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_uint64() != y.reinterpret_as_uint64() { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_lt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if simd_sign(x, 64) < simd_sign(y, 64) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_gt_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if simd_sign(x, 64) > simd_sign(y, 64) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_i64x2_ge_s(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if simd_sign(x, 64) >= simd_sign(y, 64) { -1L } else { 0L } })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_abs(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (f32_abs(Float::reinterpret_from_int(x.to_int()))).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_neg(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (f32_neg(Float::reinterpret_from_int(x.to_int()))).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { (Float::reinterpret_from_int(x.to_int()) + Float::reinterpret_from_int(y.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { (Float::reinterpret_from_int(x.to_int()) - Float::reinterpret_from_int(y.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_mul(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { (Float::reinterpret_from_int(x.to_int()) * Float::reinterpret_from_int(y.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_div(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { (Float::reinterpret_from_int(x.to_int()) / Float::reinterpret_from_int(y.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_pmax(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 32, fn(x, y) { if Float::reinterpret_from_int(x.to_int()) < Float::reinterpret_from_int(y.to_int()) { y } else { x } })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_abs(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (f64_abs(x.reinterpret_as_double())).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_neg(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (f64_neg(x.reinterpret_as_double())).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_sqrt(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 64, fn(x) { (x.reinterpret_as_double().sqrt()).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_add(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { (x.reinterpret_as_double() + y.reinterpret_as_double()).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_sub(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { (x.reinterpret_as_double() - y.reinterpret_as_double()).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_mul(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { (x.reinterpret_as_double() * y.reinterpret_as_double()).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_div(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { (x.reinterpret_as_double() / y.reinterpret_as_double()).reinterpret_as_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f64x2_pmax(a : (Int64, Int64), b : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_zip(a, b, 64, fn(x, y) { if x.reinterpret_as_double() < y.reinterpret_as_double() { y } else { x } })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_convert_i32x4_s(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (Float::from_int(x.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
    #|///|
    #|pub fn simd_f32x4_convert_i32x4_u(a : (Int64, Int64)) -> (Int64, Int64) {
    #|  simd_map(a, 32, fn(x) { (f32_convert_i32_u(x.to_int())).reinterpret_as_int().to_int64() })
    #|}
    #|
  )
}
