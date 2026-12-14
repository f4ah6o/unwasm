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
