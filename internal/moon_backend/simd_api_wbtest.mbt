///|
/// SIMD S1: lower が生成する `@simd` 呼び出しの実 API 前提を固定する。
///
/// このテストは「生成コードと同じ呼び出し形」を直接実行し、
/// 1. `i32x4_const` の引数が LE の 32bit lane 順であること
/// 2. `v128_xor` が 128bit 全体のビット XOR であること
/// 3. `i32x4_extract_lane` の `UInt32` 戻り値を `reinterpret_as_int` で
///    wasm i32 のビット表現へ再解釈できること
/// を全ターゲット（native/js/wasm/wasm-gc）で検査する。

///|
test "simd api: i32x4_const lanes are little-endian 32bit words" {
  // lane 0 = bits[31:0], lane 1 = bits[63:32], lane 2 = bits[95:64],
  // lane 3 = bits[127:96]。
  let v = @simd.i32x4_const(0x01234567, 0x89abcdef, 0xffffffff, 0x00000000)
  assert_eq(@simd.i32x4_extract_lane(v, 0).reinterpret_as_int(), 0x01234567)
  assert_eq(@simd.i32x4_extract_lane(v, 1).reinterpret_as_int(), -1985229329)
  assert_eq(@simd.i32x4_extract_lane(v, 2).reinterpret_as_int(), -1)
  assert_eq(@simd.i32x4_extract_lane(v, 3).reinterpret_as_int(), 0)
}

///|
test "simd api: v128_xor is a full 128-bit bitwise xor" {
  let a = @simd.i32x4_const(0x01234567, 0x89abcdef, 0xffffffff, 0x00000000)
  let b = @simd.i32x4_const(0x00000001, 0x00000002, 0x00000003, 0x00000004)
  let c = @simd.v128_xor(a, b)
  assert_eq(@simd.i32x4_extract_lane(c, 0).reinterpret_as_int(), 19088742)
  assert_eq(@simd.i32x4_extract_lane(c, 1).reinterpret_as_int(), -1985229331)
  assert_eq(@simd.i32x4_extract_lane(c, 2).reinterpret_as_int(), -4)
  assert_eq(@simd.i32x4_extract_lane(c, 3).reinterpret_as_int(), 4)
  // 自己逆元（a xor a == 0、a xor 0 == a）。
  let z = @simd.v128_xor(a, a)
  assert_eq(@simd.i32x4_extract_lane(z, 0).reinterpret_as_int(), 0)
  assert_true(@simd.v128_xor(a, z) == a)
}

///|
test "simd api: extract_lane reinterpret preserves i32 bits" {
  // 0x80000000 は Int32 では INT_MIN。UInt32 → Int32 の再解釈で
  // 0x80000000 のビットがそのまま残ることを固定する。
  let v = @simd.i32x4_const(0x80000000, 0x7fffffff, 0xdeadbeef, 0x00000001)
  assert_eq(@simd.i32x4_extract_lane(v, 0).reinterpret_as_int(), -2147483648)
  assert_eq(@simd.i32x4_extract_lane(v, 1).reinterpret_as_int(), 2147483647)
  // 0xdeadbeef = 3735928559 (unsigned) の Int32 ビット表現。
  assert_eq(@simd.i32x4_extract_lane(v, 2).reinterpret_as_int(), -559038737)
}

///|
test "simd api: i64x2 view matches i32x4 view of the same 16 bytes" {
  // printer の `i32x4_const(w0,w1,w2,w3)` と IR の `(lo, hi)` の対応を
  // UInt64 ビューで固定する（lo = w0 | w1<<32, hi = w2 | w3<<32）。
  let lo = 0x0123456789abcdefL
  let hi = 0xfedcba9876543210L
  let by_i32 = @simd.i32x4_const(0x89abcdef, 0x01234567, 0x76543210, 0xfedcba98)
  let by_i64 = @simd.i64x2_const(
    lo.reinterpret_as_uint64(),
    hi.reinterpret_as_uint64(),
  )
  assert_true(by_i32 == by_i64)
}

///|
/// S4b の extreme 検証用に i8x16 lane を符号なし 0..255 で取り出す。
fn simd_s4b_lane(v : V128, i : Int32) -> Int32 {
  @simd.i8x16_extract_lane_u(v, i).reinterpret_as_int()
}

///|
/// SIMD S4b: core simd の i8x16_shl / shr_s / shr_u が shift 量を自前で
/// `& 7`（mod 8）することを固定する。lower はこの前提で呼び出し側マスクを
/// 付けず `@simd.i8x16_shl(v, s)` を生成する。count 8/9/255 のマスクを
/// 全 4 target で検証する。
test "simd api: i8x16 shift counts are masked modulo 8 by the library" {
  let v = @simd.i8x16_const(
    0x01, 0x02, 0x7f, 0x80, 0xff, 0x40, 0xc0, 0x55, 0xaa, 0x10, 0xf0, 0x08, 0x81,
    0x3f, 0xfe, 0x00,
  )
  for c in [0, 7, 8, 9, 255] {
    let k : Int32 = c & 7
    assert_true(@simd.i8x16_shl(v, c) == @simd.i8x16_shl(v, k))
    assert_true(@simd.i8x16_shr_s(v, c) == @simd.i8x16_shr_s(v, k))
    assert_true(@simd.i8x16_shr_u(v, c) == @simd.i8x16_shr_u(v, k))
  }
  // 8 -> 0（恒等）、9 -> 1、255 -> 7。
  assert_true(@simd.i8x16_shl(v, 8) == v)
  assert_true(@simd.i8x16_shl(v, 9) == @simd.i8x16_shl(v, 1))
  assert_true(@simd.i8x16_shl(v, 255) == @simd.i8x16_shl(v, 7))
  assert_true(@simd.i8x16_shr_u(v, 8) == v)
  assert_true(@simd.i8x16_shr_s(v, 9) == @simd.i8x16_shr_s(v, 1))
  assert_true(@simd.i8x16_shr_u(v, 255) == @simd.i8x16_shr_u(v, 7))
  // 具体値: lane0=0x01 の shl 7 は 0x80、shl 8 は恒等（0x01）、shl 255 は
  // count&7=7 で 0x80。lane3=0x80 (-128) の shr_s 7 は 0xff、shr_s 8 は
  // 恒等（0x80）、shr_u 7 は 0x01、shr_u 8 は恒等（0x80）。
  assert_eq(simd_s4b_lane(@simd.i8x16_shl(v, 7), 0), 128)
  assert_eq(simd_s4b_lane(@simd.i8x16_shl(v, 8), 0), 1)
  assert_eq(simd_s4b_lane(@simd.i8x16_shl(v, 255), 0), 128)
  assert_eq(simd_s4b_lane(@simd.i8x16_shr_s(v, 7), 3), 255)
  assert_eq(simd_s4b_lane(@simd.i8x16_shr_s(v, 8), 3), 128)
  assert_eq(simd_s4b_lane(@simd.i8x16_shr_u(v, 7), 3), 1)
  assert_eq(simd_s4b_lane(@simd.i8x16_shr_u(v, 8), 3), 128)
}

///|
/// SIMD S4b: i8x16 の単項 3・二項 11 命令の生成形が実 API として存在し、
/// wasm 仕様の境界（-128 の abs/neg、popcnt、wrap、飽和 127/128/255/0、
/// min/max s/u、avgr_u の 255+255）で期待値を返すことを固定する。
test "simd api: i8x16 integer ops match wasm boundary semantics" {
  let a = @simd.i8x16_const(
    0x7f, 0x80, 0xff, 0x00, 0x7f, 0x80, 0x01, 0xff, 0x40, 0xc0, 0x7e, 0x81, 0xfe,
    0x02, 0x00, 0xff,
  )
  let b = @simd.i8x16_const(
    0x01, 0x80, 0xff, 0x01, 0x01, 0x80, 0x02, 0x01, 0xc0, 0x40, 0x02, 0x7f, 0xff,
    0xfe, 0xff, 0x00,
  )
  // 単項: abs(-128) = -128 (0x80)、neg(-128) = -128、popcnt(0xff)=8。
  let abs = @simd.i8x16_abs(a)
  assert_eq(simd_s4b_lane(abs, 0), 127)
  assert_eq(simd_s4b_lane(abs, 1), 128)
  assert_eq(simd_s4b_lane(abs, 2), 1)
  assert_eq(simd_s4b_lane(abs, 3), 0)
  let neg = @simd.i8x16_neg(a)
  assert_eq(simd_s4b_lane(neg, 0), 129)
  assert_eq(simd_s4b_lane(neg, 1), 128)
  assert_eq(simd_s4b_lane(neg, 2), 1)
  assert_eq(simd_s4b_lane(neg, 3), 0)
  let pop = @simd.i8x16_popcnt(a)
  assert_eq(simd_s4b_lane(pop, 0), 7)
  assert_eq(simd_s4b_lane(pop, 1), 1)
  assert_eq(simd_s4b_lane(pop, 2), 8)
  assert_eq(simd_s4b_lane(pop, 3), 0)
  // 二項: wrap・飽和境界。
  let add = @simd.i8x16_add(a, b)
  assert_eq(simd_s4b_lane(add, 0), 128)
  assert_eq(simd_s4b_lane(add, 1), 0)
  assert_eq(simd_s4b_lane(add, 2), 254)
  assert_eq(simd_s4b_lane(add, 3), 1)
  let add_s_s = @simd.i8x16_add_sat_s(a, b)
  assert_eq(simd_s4b_lane(add_s_s, 0), 127)
  assert_eq(simd_s4b_lane(add_s_s, 1), 128)
  assert_eq(simd_s4b_lane(add_s_s, 2), 254)
  assert_eq(simd_s4b_lane(add_s_s, 3), 1)
  let add_s_u = @simd.i8x16_add_sat_u(a, b)
  assert_eq(simd_s4b_lane(add_s_u, 0), 128)
  assert_eq(simd_s4b_lane(add_s_u, 1), 255)
  assert_eq(simd_s4b_lane(add_s_u, 2), 255)
  assert_eq(simd_s4b_lane(add_s_u, 3), 1)
  let sub = @simd.i8x16_sub(a, b)
  assert_eq(simd_s4b_lane(sub, 0), 126)
  assert_eq(simd_s4b_lane(sub, 1), 0)
  assert_eq(simd_s4b_lane(sub, 2), 0)
  assert_eq(simd_s4b_lane(sub, 3), 255)
  let sub_s_s = @simd.i8x16_sub_sat_s(a, b)
  assert_eq(simd_s4b_lane(sub_s_s, 0), 126)
  assert_eq(simd_s4b_lane(sub_s_s, 1), 0)
  assert_eq(simd_s4b_lane(sub_s_s, 2), 0)
  assert_eq(simd_s4b_lane(sub_s_s, 3), 255)
  let sub_s_u = @simd.i8x16_sub_sat_u(a, b)
  assert_eq(simd_s4b_lane(sub_s_u, 0), 126)
  assert_eq(simd_s4b_lane(sub_s_u, 1), 0)
  assert_eq(simd_s4b_lane(sub_s_u, 2), 0)
  assert_eq(simd_s4b_lane(sub_s_u, 3), 0)
  // min/max の s/u 境界。
  let min_s = @simd.i8x16_min_s(a, b)
  assert_eq(simd_s4b_lane(min_s, 0), 1)
  assert_eq(simd_s4b_lane(min_s, 1), 128)
  assert_eq(simd_s4b_lane(min_s, 2), 255)
  assert_eq(simd_s4b_lane(min_s, 3), 0)
  let min_u = @simd.i8x16_min_u(a, b)
  assert_eq(simd_s4b_lane(min_u, 0), 1)
  assert_eq(simd_s4b_lane(min_u, 1), 128)
  assert_eq(simd_s4b_lane(min_u, 2), 255)
  assert_eq(simd_s4b_lane(min_u, 3), 0)
  assert_eq(simd_s4b_lane(min_u, 7), 1)
  let max_s = @simd.i8x16_max_s(a, b)
  assert_eq(simd_s4b_lane(max_s, 0), 127)
  assert_eq(simd_s4b_lane(max_s, 1), 128)
  assert_eq(simd_s4b_lane(max_s, 2), 255)
  assert_eq(simd_s4b_lane(max_s, 3), 1)
  let max_u = @simd.i8x16_max_u(a, b)
  assert_eq(simd_s4b_lane(max_u, 0), 127)
  assert_eq(simd_s4b_lane(max_u, 1), 128)
  assert_eq(simd_s4b_lane(max_u, 2), 255)
  assert_eq(simd_s4b_lane(max_u, 3), 1)
  // avgr_u は (a+b+1)>>1。255+255 は 255、127+1 は 64。
  let avg = @simd.i8x16_avgr_u(a, b)
  assert_eq(simd_s4b_lane(avg, 0), 64)
  assert_eq(simd_s4b_lane(avg, 1), 128)
  assert_eq(simd_s4b_lane(avg, 2), 255)
  assert_eq(simd_s4b_lane(avg, 3), 1)
  let all_ff = @simd.i8x16_const(
    0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
    0xff, 0xff, 0xff,
  )
  let avg_ff = @simd.i8x16_avgr_u(all_ff, all_ff)
  for i in 0..<16 {
    assert_eq(simd_s4b_lane(avg_ff, i), 255)
  }
}
