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

///|
/// SIMD S4c: 比較結果が lane 全ビット 1 / 0 のマスクであることを確認する
/// ための lane 抽出ヘルパ（i8x16/i16x8 は符号なし、i32x4 は Int、i64x2 は
/// Int64 で見る）。
fn s4c_i8_mask_ok(v : V128, i : Int32, truth : Bool) -> Bool {
  @simd.i8x16_extract_lane_u(v, i).reinterpret_as_int() ==
  (if truth { 255 } else { 0 })
}

///|
fn s4c_i16_mask_ok(v : V128, i : Int32, truth : Bool) -> Bool {
  @simd.i16x8_extract_lane_u(v, i).reinterpret_as_int() ==
  (if truth { 65535 } else { 0 })
}

///|
fn s4c_i32_mask_ok(v : V128, i : Int32, truth : Bool) -> Bool {
  @simd.i32x4_extract_lane(v, i).reinterpret_as_int() ==
  (if truth { -1 } else { 0 })
}

///|
fn s4c_i64_mask_ok(v : V128, i : Int32, truth : Bool) -> Bool {
  @simd.i64x2_extract_lane(v, i).reinterpret_as_int64() ==
  (if truth { -1L } else { 0L })
}

///|
/// 符号付き 8bit lane の独立モデル（0..255 の Int を -128..127 へ）。
fn s4c_s8(x : Int32) -> Int32 {
  if x >= 128 {
    x - 256
  } else {
    x
  }
}

///|
/// 符号付き 16bit lane の独立モデル（0..65535 の Int を -32768..32767 へ）。
fn s4c_s16(x : Int32) -> Int32 {
  if x >= 32768 {
    x - 65536
  } else {
    x
  }
}

///|
/// SIMD S4c: v128 整数比較 36 命令の境界検証（全 4 target で実行）。
///
/// 境界: i8x16 は -1/0・0x7F/0x80・等値、i16x8 は 0x7FFF/0x8000・-1/0、
/// i32x4 は 0x7FFFFFFF/0x80000000・-1/0、i64x2 は 0x7FFF.../0x8000...・-1/0。
/// 期待値はテスト内の独立なスカラー比較（signed/unsigned を Int/Int64 で
/// 計算）で求め、実 API の出力が各 lane 全ビット 1（真）/ 0（偽）のマスクに
/// なることを全 lane で照合する。
test "simd api: v128 integer comparisons produce all-bits masks at s/u boundaries" {
  // ---- i8x16 (16 lanes) ----
  // lane 0: -1 vs 0、lane 2: 等値 0x80、lane 4: 0x7F vs 0x80、
  // lane 8: 1 vs 0、lane 9: 0x80 vs 0x7F、lane 15: 等値 0x55。
  let a8 : Array[Int32] = [
    0xFF, 0x00, 0x80, 0x80, 0x7F, 0x00, 0xFF, 0xFE, 0x01, 0x80, 0x7F, 0x00, 0x7F,
    0x80, 0xFF, 0x55,
  ]
  let b8 : Array[Int32] = [
    0x00, 0x00, 0x80, 0x81, 0x80, 0x01, 0xFF, 0xFF, 0x00, 0x7F, 0x7F, 0x00, 0x80,
    0x7F, 0x00, 0x55,
  ]
  let va8 = @simd.i8x16_const(
    0xff, 0x00, 0x80, 0x80, 0x7f, 0x00, 0xff, 0xfe, 0x01, 0x80, 0x7f, 0x00, 0x7f,
    0x80, 0xff, 0x55,
  )
  let vb8 = @simd.i8x16_const(
    0x00, 0x00, 0x80, 0x81, 0x80, 0x01, 0xff, 0xff, 0x00, 0x7f, 0x7f, 0x00, 0x80,
    0x7f, 0x00, 0x55,
  )
  let eq8 = @simd.i8x16_eq(va8, vb8)
  let ne8 = @simd.i8x16_ne(va8, vb8)
  let lt_s8 = @simd.i8x16_lt_s(va8, vb8)
  let lt_u8 = @simd.i8x16_lt_u(va8, vb8)
  let gt_s8 = @simd.i8x16_gt_s(va8, vb8)
  let gt_u8 = @simd.i8x16_gt_u(va8, vb8)
  let le_s8 = @simd.i8x16_le_s(va8, vb8)
  let le_u8 = @simd.i8x16_le_u(va8, vb8)
  let ge_s8 = @simd.i8x16_ge_s(va8, vb8)
  let ge_u8 = @simd.i8x16_ge_u(va8, vb8)
  for i in 0..<16 {
    let x = a8[i]
    let y = b8[i]
    assert_true(s4c_i8_mask_ok(eq8, i, x == y))
    assert_true(s4c_i8_mask_ok(ne8, i, x != y))
    assert_true(s4c_i8_mask_ok(lt_s8, i, s4c_s8(x) < s4c_s8(y)))
    assert_true(s4c_i8_mask_ok(lt_u8, i, x < y))
    assert_true(s4c_i8_mask_ok(gt_s8, i, s4c_s8(x) > s4c_s8(y)))
    assert_true(s4c_i8_mask_ok(gt_u8, i, x > y))
    assert_true(s4c_i8_mask_ok(le_s8, i, s4c_s8(x) <= s4c_s8(y)))
    assert_true(s4c_i8_mask_ok(le_u8, i, x <= y))
    assert_true(s4c_i8_mask_ok(ge_s8, i, s4c_s8(x) >= s4c_s8(y)))
    assert_true(s4c_i8_mask_ok(ge_u8, i, x >= y))
  }
  // 境界の実測値（独立モデルとは別に固定）:
  // lane0 (-1 vs 0): signed は lt のみ真、unsigned は gt のみ真。
  assert_true(s4c_i8_mask_ok(lt_s8, 0, true))
  assert_true(s4c_i8_mask_ok(lt_u8, 0, false))
  assert_true(s4c_i8_mask_ok(gt_s8, 0, false))
  assert_true(s4c_i8_mask_ok(gt_u8, 0, true))
  assert_true(s4c_i8_mask_ok(eq8, 0, false))
  assert_true(s4c_i8_mask_ok(ne8, 0, true))
  // lane4 (0x7F vs 0x80): signed は gt、unsigned は lt。
  assert_true(s4c_i8_mask_ok(lt_s8, 4, false))
  assert_true(s4c_i8_mask_ok(lt_u8, 4, true))
  assert_true(s4c_i8_mask_ok(gt_s8, 4, true))
  assert_true(s4c_i8_mask_ok(gt_u8, 4, false))
  // lane15 (等値): eq/ne/le/ge のマスク。
  assert_true(s4c_i8_mask_ok(eq8, 15, true))
  assert_true(s4c_i8_mask_ok(ne8, 15, false))
  assert_true(s4c_i8_mask_ok(le_s8, 15, true))
  assert_true(s4c_i8_mask_ok(ge_u8, 15, true))

  // ---- i16x8 (8 lanes) ----
  // lane 0: -1 vs 0、lane 1: 0x7FFF vs 0x8000、lane 2: 等値 0x8000、
  // lane 4: 0x8000 vs 0x7FFF、lane 6: -1 vs 0x8000、lane 7: 等値 0x7FFF。
  let a16 : Array[Int32] = [
    0xFFFF, 0x7FFF, 0x8000, 0x0000, 0x8000, 0x0000, 0xFFFF, 0x7FFF,
  ]
  let b16 : Array[Int32] = [
    0x0000, 0x8000, 0x8000, 0x0001, 0x7FFF, 0x8000, 0x8000, 0x7FFF,
  ]
  let va16 = @simd.i16x8_const(
    0xffff, 0x7fff, 0x8000, 0x0000, 0x8000, 0x0000, 0xffff, 0x7fff,
  )
  let vb16 = @simd.i16x8_const(
    0x0000, 0x8000, 0x8000, 0x0001, 0x7fff, 0x8000, 0x8000, 0x7fff,
  )
  let eq16 = @simd.i16x8_eq(va16, vb16)
  let ne16 = @simd.i16x8_ne(va16, vb16)
  let lt_s16 = @simd.i16x8_lt_s(va16, vb16)
  let lt_u16 = @simd.i16x8_lt_u(va16, vb16)
  let gt_s16 = @simd.i16x8_gt_s(va16, vb16)
  let gt_u16 = @simd.i16x8_gt_u(va16, vb16)
  let le_s16 = @simd.i16x8_le_s(va16, vb16)
  let le_u16 = @simd.i16x8_le_u(va16, vb16)
  let ge_s16 = @simd.i16x8_ge_s(va16, vb16)
  let ge_u16 = @simd.i16x8_ge_u(va16, vb16)
  for i in 0..<8 {
    let x = a16[i]
    let y = b16[i]
    assert_true(s4c_i16_mask_ok(eq16, i, x == y))
    assert_true(s4c_i16_mask_ok(ne16, i, x != y))
    assert_true(s4c_i16_mask_ok(lt_s16, i, s4c_s16(x) < s4c_s16(y)))
    assert_true(s4c_i16_mask_ok(lt_u16, i, x < y))
    assert_true(s4c_i16_mask_ok(gt_s16, i, s4c_s16(x) > s4c_s16(y)))
    assert_true(s4c_i16_mask_ok(gt_u16, i, x > y))
    assert_true(s4c_i16_mask_ok(le_s16, i, s4c_s16(x) <= s4c_s16(y)))
    assert_true(s4c_i16_mask_ok(le_u16, i, x <= y))
    assert_true(s4c_i16_mask_ok(ge_s16, i, s4c_s16(x) >= s4c_s16(y)))
    assert_true(s4c_i16_mask_ok(ge_u16, i, x >= y))
  }
  // lane1 (0x7FFF vs 0x8000): signed は gt、unsigned は lt。
  assert_true(s4c_i16_mask_ok(gt_s16, 1, true))
  assert_true(s4c_i16_mask_ok(lt_u16, 1, true))
  assert_true(s4c_i16_mask_ok(lt_s16, 1, false))
  assert_true(s4c_i16_mask_ok(gt_u16, 1, false))
  // lane0 (-1 vs 0): signed lt、unsigned gt。
  assert_true(s4c_i16_mask_ok(lt_s16, 0, true))
  assert_true(s4c_i16_mask_ok(gt_u16, 0, true))
  assert_true(s4c_i16_mask_ok(eq16, 2, true))

  // ---- i32x4 (4 lanes) ----
  // lane 0: 0x7FFFFFFF vs 0x80000000、lane 1: -1 vs 0、lane 2: 等値 0x80000000、
  // lane 3: 0 vs 0x80000000。
  let a32 : Array[Int32] = [0x7FFFFFFF, -1, -2147483648, 0]
  let b32 : Array[Int32] = [-2147483648, 0, -2147483648, -2147483648]
  let va32 = @simd.i32x4_const(0x7fffffff, 0xffffffff, 0x80000000, 0x00000000)
  let vb32 = @simd.i32x4_const(0x80000000, 0x00000000, 0x80000000, 0x80000000)
  let eq32 = @simd.i32x4_eq(va32, vb32)
  let ne32 = @simd.i32x4_ne(va32, vb32)
  let lt_s32 = @simd.i32x4_lt_s(va32, vb32)
  let lt_u32 = @simd.i32x4_lt_u(va32, vb32)
  let gt_s32 = @simd.i32x4_gt_s(va32, vb32)
  let gt_u32 = @simd.i32x4_gt_u(va32, vb32)
  let le_s32 = @simd.i32x4_le_s(va32, vb32)
  let le_u32 = @simd.i32x4_le_u(va32, vb32)
  let ge_s32 = @simd.i32x4_ge_s(va32, vb32)
  let ge_u32 = @simd.i32x4_ge_u(va32, vb32)
  for i in 0..<4 {
    let x = a32[i]
    let y = b32[i]
    assert_true(s4c_i32_mask_ok(eq32, i, x == y))
    assert_true(s4c_i32_mask_ok(ne32, i, x != y))
    assert_true(s4c_i32_mask_ok(lt_s32, i, x < y))
    assert_true(
      s4c_i32_mask_ok(
        lt_u32,
        i,
        x.reinterpret_as_uint() < y.reinterpret_as_uint(),
      ),
    )
    assert_true(s4c_i32_mask_ok(gt_s32, i, x > y))
    assert_true(
      s4c_i32_mask_ok(
        gt_u32,
        i,
        x.reinterpret_as_uint() > y.reinterpret_as_uint(),
      ),
    )
    assert_true(s4c_i32_mask_ok(le_s32, i, x <= y))
    assert_true(
      s4c_i32_mask_ok(
        le_u32,
        i,
        x.reinterpret_as_uint() <= y.reinterpret_as_uint(),
      ),
    )
    assert_true(s4c_i32_mask_ok(ge_s32, i, x >= y))
    assert_true(
      s4c_i32_mask_ok(
        ge_u32,
        i,
        x.reinterpret_as_uint() >= y.reinterpret_as_uint(),
      ),
    )
  }
  // lane0 (0x7FFFFFFF vs 0x80000000): signed は gt、unsigned は lt。
  assert_true(s4c_i32_mask_ok(gt_s32, 0, true))
  assert_true(s4c_i32_mask_ok(lt_u32, 0, true))
  assert_true(s4c_i32_mask_ok(lt_s32, 0, false))
  assert_true(s4c_i32_mask_ok(gt_u32, 0, false))
  // lane1 (-1 vs 0): signed lt、unsigned gt。
  assert_true(s4c_i32_mask_ok(lt_s32, 1, true))
  assert_true(s4c_i32_mask_ok(gt_u32, 1, true))
  // lane2 (等値) は eq/le/ge が全ビット 1、ne/lt/gt が 0。
  assert_true(s4c_i32_mask_ok(eq32, 2, true))
  assert_true(s4c_i32_mask_ok(ne32, 2, false))
  assert_true(s4c_i32_mask_ok(le_s32, 2, true))
  assert_true(s4c_i32_mask_ok(ge_u32, 2, true))

  // ---- i64x2 (2 lanes、符号付き 6 命令) ----
  // lane 0: 0x7FFF... vs 0x8000...、lane 1: -1 vs 0。
  let va64 = @simd.i64x2_const(
    0x7fffffffffffffffL.reinterpret_as_uint64(),
    0xffffffffffffffffL.reinterpret_as_uint64(),
  )
  let vb64 = @simd.i64x2_const(
    0x8000000000000000L.reinterpret_as_uint64(),
    0x0000000000000000L.reinterpret_as_uint64(),
  )
  let a64 : Array[Int64] = [0x7fffffffffffffffL, -1L]
  let b64 : Array[Int64] = [-9223372036854775808L, 0L]
  let eq64 = @simd.i64x2_eq(va64, vb64)
  let ne64 = @simd.i64x2_ne(va64, vb64)
  let lt_s64 = @simd.i64x2_lt_s(va64, vb64)
  let gt_s64 = @simd.i64x2_gt_s(va64, vb64)
  let le_s64 = @simd.i64x2_le_s(va64, vb64)
  let ge_s64 = @simd.i64x2_ge_s(va64, vb64)
  for i in 0..<2 {
    let x = a64[i]
    let y = b64[i]
    assert_true(s4c_i64_mask_ok(eq64, i, x == y))
    assert_true(s4c_i64_mask_ok(ne64, i, x != y))
    assert_true(s4c_i64_mask_ok(lt_s64, i, x < y))
    assert_true(s4c_i64_mask_ok(gt_s64, i, x > y))
    assert_true(s4c_i64_mask_ok(le_s64, i, x <= y))
    assert_true(s4c_i64_mask_ok(ge_s64, i, x >= y))
  }
  // lane0 (0x7FFF... vs 0x8000...): 符号付きなので gt が真・lt が偽。
  assert_true(s4c_i64_mask_ok(gt_s64, 0, true))
  assert_true(s4c_i64_mask_ok(lt_s64, 0, false))
  assert_true(s4c_i64_mask_ok(ne64, 0, true))
  // lane1 (-1 vs 0): lt が真・gt が偽。
  assert_true(s4c_i64_mask_ok(lt_s64, 1, true))
  assert_true(s4c_i64_mask_ok(gt_s64, 1, false))
  assert_true(s4c_i64_mask_ok(le_s64, 1, true))
  assert_true(s4c_i64_mask_ok(ge_s64, 1, false))
  // 等値（自己比較）: マスクは全ビット 1 / 0。
  let self64 = @simd.i64x2_eq(va64, va64)
  for i in 0..<2 {
    assert_true(s4c_i64_mask_ok(self64, i, true))
    assert_true(s4c_i64_mask_ok(@simd.i64x2_ne(va64, va64), i, false))
    assert_true(s4c_i64_mask_ok(@simd.i64x2_le_s(va64, va64), i, true))
    assert_true(s4c_i64_mask_ok(@simd.i64x2_ge_s(va64, va64), i, true))
    assert_true(s4c_i64_mask_ok(@simd.i64x2_lt_s(va64, va64), i, false))
    assert_true(s4c_i64_mask_ok(@simd.i64x2_gt_s(va64, va64), i, false))
  }
}

///|
/// SIMD S4d: i16x8 lane を符号なし 0..65535 で取り出す（独立モデル用）。
fn s4d_lane_u(v : V128, i : Int32) -> Int32 {
  @simd.i16x8_extract_lane_u(v, i).reinterpret_as_int()
}

///|
/// SIMD S4d: i16x8 lane を符号付き -32768..32767 で取り出す。
fn s4d_lane_s(v : V128, i : Int32) -> Int32 {
  @simd.i16x8_extract_lane_s(v, i).reinterpret_as_int()
}

///|
/// 16bit の 2 の補数 wrap（Int の値を u16 の 0..65535 へ）。
fn s4d_u16(x : Int32) -> Int32 {
  x & 0xffff
}

///|
/// 飽和（閉区間 [lo, hi] への clamp）。
fn s4d_clamp(x : Int32, lo : Int32, hi : Int32) -> Int32 {
  if x < lo {
    lo
  } else if x > hi {
    hi
  } else {
    x
  }
}

///|
/// SIMD S4d: core simd の i16x8_shl / shr_s / shr_u が shift 量を自前で
/// `& 15`（mod 16）することを固定する。lower はこの前提で呼び出し側マスクを
/// 付けず `@simd.i16x8_shl(v, s)` を生成する。count 0/1/8/15/16/17/255 の
/// マスクと、各 lane の期待値をスカラー独立計算（wrap / 算術右シフト /
/// 論理右シフト）で全 4 target にわたり照合する。
test "simd api: i16x8 shift counts are masked modulo 16 by the library" {
  let v = @simd.i16x8_const(
    0x0001, 0x8001, 0x7fff, 0xffff, 0x0002, 0x4000, 0xc000, 0x00ff,
  )
  for c in [0, 1, 8, 15, 16, 17, 255] {
    let k : Int32 = c & 15
    // ライブラリ側のマスク（mod 16）を固定する。
    assert_true(@simd.i16x8_shl(v, c) == @simd.i16x8_shl(v, k))
    assert_true(@simd.i16x8_shr_s(v, c) == @simd.i16x8_shr_s(v, k))
    assert_true(@simd.i16x8_shr_u(v, c) == @simd.i16x8_shr_u(v, k))
    let shl = @simd.i16x8_shl(v, c)
    let shr_s = @simd.i16x8_shr_s(v, c)
    let shr_u = @simd.i16x8_shr_u(v, c)
    // 独立なスカラー計算と全 lane で比較する。
    for i in 0..<8 {
      let x = s4d_lane_u(v, i)
      assert_eq(s4d_lane_u(shl, i), s4d_u16(x << k))
      assert_eq(s4d_lane_u(shr_u, i), x >> k)
      assert_eq(s4d_lane_s(shr_s, i), s4c_s16(s4c_s16(x) >> k))
    }
  }
  // 具体値: lane0=0x0001 は shl 15 で 0x8000、shl 16 は恒等（count&15=0）、
  // shl 17 は count&15=1 で 0x0002、shl 255 は count&15=15 で 0x8000。
  assert_eq(s4d_lane_u(@simd.i16x8_shl(v, 15), 0), 0x8000)
  assert_eq(s4d_lane_u(@simd.i16x8_shl(v, 16), 0), 0x0001)
  assert_eq(s4d_lane_u(@simd.i16x8_shl(v, 17), 0), 0x0002)
  assert_eq(s4d_lane_u(@simd.i16x8_shl(v, 255), 0), 0x8000)
  // lane1=0x8001 (-32767): shr_s 15 は符号拡張で 0xffff、shr_s 16 は恒等、
  // shr_u 15 は 0x0001、shr_u 1 は 0x4000。
  assert_eq(s4d_lane_u(@simd.i16x8_shr_s(v, 15), 1), 0xffff)
  assert_eq(s4d_lane_u(@simd.i16x8_shr_s(v, 16), 1), 0x8001)
  assert_eq(s4d_lane_u(@simd.i16x8_shr_u(v, 15), 1), 0x0001)
  assert_eq(s4d_lane_u(@simd.i16x8_shr_u(v, 1), 1), 0x4000)
  // shift 0 は恒等。
  assert_true(@simd.i16x8_shl(v, 0) == v)
  assert_true(@simd.i16x8_shr_s(v, 0) == v)
  assert_true(@simd.i16x8_shr_u(v, 0) == v)
}

///|
/// SIMD S4d: i16x8 の単項 2・二項 13 命令の生成形が実 API として存在し、
/// wasm 仕様の境界（abs/neg の -32768、add/sub の wrap、飽和 32767/32768/
/// 65535/0、mul の wrap、min/max の s/u、avgr_u の 65535+65535、
/// q15mulr_sat_s の -32768*-32768→32767・丸め・負値境界）で独立なスカラー
/// モデルと一致することを全 4 target で固定する。
test "simd api: i16x8 integer ops match wasm boundary semantics" {
  // 単項: abs(-32768) = -32768 (0x8000)、neg(-32768) = -32768。
  let un = @simd.i16x8_const(
    0x8000, 0xffff, 0x7fff, 0x0000, 0x0001, 0xc000, 0x4000, 0x8123,
  )
  let abs = @simd.i16x8_abs(un)
  let neg = @simd.i16x8_neg(un)
  let abs_expect : Array[Int32] = [
    0x8000, 0x0001, 0x7fff, 0x0000, 0x0001, 0x4000, 0x4000, 0x7edd,
  ]
  let neg_expect : Array[Int32] = [
    0x8000, 0x0001, 0x8001, 0x0000, 0xffff, 0x4000, 0xc000, 0x7edd,
  ]
  for i in 0..<8 {
    assert_eq(s4d_lane_u(abs, i), abs_expect[i])
    assert_eq(s4d_lane_u(neg, i), neg_expect[i])
    // 独立モデル: abs/neg は 16bit の 2 の補数 wrap。
    let x = s4c_s16(s4d_lane_u(un, i))
    assert_eq(s4d_lane_s(abs, i), if x < 0 { s4c_s16(s4d_u16(-x)) } else { x })
    assert_eq(s4d_lane_s(neg, i), s4c_s16(s4d_u16(-x)))
  }

  // 二項: wrap / 飽和 / min/max / avgr の境界を 1 命令ずつ固定する。
  let a = @simd.i16x8_const(
    0x7fff, 0x8000, 0x0001, 0xffff, 0x8000, 0x7fff, 0x0100, 0x4000,
  )
  let b = @simd.i16x8_const(
    0x0001, 0xffff, 0x0002, 0x0001, 0x8000, 0x8000, 0x0100, 0x4000,
  )
  let add = @simd.i16x8_add(a, b)
  let add_sat_s = @simd.i16x8_add_sat_s(a, b)
  let add_sat_u = @simd.i16x8_add_sat_u(a, b)
  let sub = @simd.i16x8_sub(a, b)
  let sub_sat_s = @simd.i16x8_sub_sat_s(a, b)
  let sub_sat_u = @simd.i16x8_sub_sat_u(a, b)
  let mul = @simd.i16x8_mul(a, b)
  let min_s = @simd.i16x8_min_s(a, b)
  let min_u = @simd.i16x8_min_u(a, b)
  let max_s = @simd.i16x8_max_s(a, b)
  let max_u = @simd.i16x8_max_u(a, b)
  let avgr_u = @simd.i16x8_avgr_u(a, b)
  let q15 = @simd.i16x8_q15mulr_sat_s(a, b)
  for i in 0..<8 {
    let ua = s4d_lane_u(a, i)
    let ub = s4d_lane_u(b, i)
    let sa = s4c_s16(ua)
    let sb = s4c_s16(ub)
    // add/sub は 2 の補数 wrap。
    assert_eq(s4d_lane_u(add, i), s4d_u16(sa + sb))
    assert_eq(s4d_lane_u(sub, i), s4d_u16(sa - sb))
    // 飽和: signed は [-32768, 32767]、unsigned は [0, 65535]。
    assert_eq(
      s4d_lane_u(add_sat_s, i),
      s4d_u16(s4d_clamp(sa + sb, -32768, 32767)),
    )
    assert_eq(
      s4d_lane_u(sub_sat_s, i),
      s4d_u16(s4d_clamp(sa - sb, -32768, 32767)),
    )
    assert_eq(s4d_lane_u(add_sat_u, i), s4d_clamp(ua + ub, 0, 65535))
    assert_eq(s4d_lane_u(sub_sat_u, i), s4d_clamp(ua - ub, 0, 65535))
    // mul は下位 16bit の wrap。
    assert_eq(s4d_lane_u(mul, i), s4d_u16(sa * sb))
    // min/max は符号付き/符号なしで別命令。
    assert_eq(s4d_lane_u(min_s, i), s4d_u16(if sa < sb { sa } else { sb }))
    assert_eq(s4d_lane_u(max_s, i), s4d_u16(if sa > sb { sa } else { sb }))
    assert_eq(s4d_lane_u(min_u, i), if ua < ub { ua } else { ub })
    assert_eq(s4d_lane_u(max_u, i), if ua > ub { ua } else { ub })
    // avgr_u は (a + b + 1) >> 1（Int で桁あふれしない）。
    assert_eq(s4d_lane_u(avgr_u, i), (ua + ub + 1) >> 1)
    // q15mulr_sat_s は (sa*sb + 0x4000) >> 15 を [-32768, 32767] に飽和。
    assert_eq(
      s4d_lane_u(q15, i),
      s4d_u16(s4d_clamp((sa * sb + 0x4000) >> 15, -32768, 32767)),
    )
  }
  // 代表的な境界の具体値。
  assert_eq(s4d_lane_u(add, 0), 0x8000) // 0x7fff + 1 の wrap
  assert_eq(s4d_lane_u(add_sat_s, 0), 0x7fff) // 32767 + 1 → 32767
  assert_eq(s4d_lane_u(add_sat_s, 1), 0x8000) // -32768 + (-1) → -32768
  assert_eq(s4d_lane_u(add_sat_u, 3), 0xffff) // 65535 + 1 → 65535
  assert_eq(s4d_lane_u(sub, 1), 0x8001) // -32768 - (-1) = -32767
  assert_eq(s4d_lane_u(sub_sat_s, 5), 0x7fff) // 32767 - (-32768) → 32767
  assert_eq(s4d_lane_u(sub_sat_u, 3), 0xfffe) // 65535 - 1 = 65534
  assert_eq(s4d_lane_u(min_s, 1), 0x8000) // min_s(-32768, -1)
  assert_eq(s4d_lane_u(min_u, 1), 0x8000) // min_u(32768, 65535)
  assert_eq(s4d_lane_u(max_s, 1), 0xffff) // max_s(-32768, -1)
  assert_eq(s4d_lane_u(max_u, 1), 0xffff) // max_u(32768, 65535)
  assert_eq(s4d_lane_u(q15, 4), 0x7fff) // -32768 * -32768 → 32768 → 32767
  assert_eq(s4d_lane_u(q15, 5), 0x8001) // 32767 * -32768 → (…+0x4000)>>15 = -32767
  assert_eq(s4d_lane_u(q15, 1), 0x0001) // -32768 * -1 → (32768+16384)>>15 = 1
  assert_eq(s4d_lane_u(q15, 7), 0x2000) // 0x4000 * 0x4000 → 丸め 8192
  // 全 lane 0xFFFF の avgr_u は 0xFFFF のまま。
  let all_ff = @simd.i16x8_const(
    0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff,
  )
  let avg_ff = @simd.i16x8_avgr_u(all_ff, all_ff)
  for i in 0..<8 {
    assert_eq(s4d_lane_u(avg_ff, i), 0xffff)
  }
}

///|
/// SIMD S4e: i32x4 lane を 32bit ビット列（0..2^32-1）の UInt64 で取り出す
/// （独立モデル用）。
fn s4e_lane_u32(v : V128, i : Int32) -> UInt64 {
  @simd.i32x4_extract_lane(v, i).to_uint64()
}

///|
/// SIMD S4e: i64x2 lane を 64bit ビット列（UInt64）で取り出す。
fn s4e_lane_u64(v : V128, i : Int32) -> UInt64 {
  @simd.i64x2_extract_lane(v, i)
}

///|
/// 32bit の 2 の補数 wrap（UInt64 の下位 32bit）。
fn s4e_mask32(x : UInt64) -> UInt64 {
  x & 0xffffffffUL
}

///|
/// 32bit の符号付き解釈（Int64 へ符号拡張）。
fn s4e_s32(x : UInt64) -> Int64 {
  let y = s4e_mask32(x)
  if y >= 0x80000000UL {
    y.reinterpret_as_int64() - 0x100000000L
  } else {
    y.reinterpret_as_int64()
  }
}

///|
/// SIMD S4e: core simd の i32x4_shl / shr_s / shr_u が shift 量を自前で
/// `& 31`（mod 32）することを固定する。lower はこの前提で呼び出し側マスクを
/// 付けず `@simd.i32x4_shl(v, s)` を生成する。count 0/1/16/31/32/33/255 と
/// 各 lane の期待値をスカラー独立計算（wrap / 算術右シフト / 論理右シフト）で
/// 全 4 target にわたり照合する。
test "simd api: i32x4 shift counts are masked modulo 32 by the library" {
  let v = @simd.i32x4_const(0x80000001, 0x7fffffff, 0xffffffff, 0x00000001)
  for c in [0, 1, 16, 31, 32, 33, 255, -1] {
    let k : Int32 = c & 31
    // ライブラリ側のマスク（mod 32）を固定する。
    assert_true(@simd.i32x4_shl(v, c) == @simd.i32x4_shl(v, k))
    assert_true(@simd.i32x4_shr_s(v, c) == @simd.i32x4_shr_s(v, k))
    assert_true(@simd.i32x4_shr_u(v, c) == @simd.i32x4_shr_u(v, k))
    let shl = @simd.i32x4_shl(v, c)
    let shr_s = @simd.i32x4_shr_s(v, c)
    let shr_u = @simd.i32x4_shr_u(v, c)
    // 独立なスカラー計算と全 lane で比較する。
    for i in 0..<4 {
      let u = s4e_lane_u32(v, i)
      assert_eq(s4e_lane_u32(shl, i), s4e_mask32(u << k))
      assert_eq(s4e_lane_u32(shr_u, i), u >> k)
      let s = s4e_s32(u)
      assert_eq(
        s4e_lane_u32(shr_s, i),
        s4e_mask32((s >> k).reinterpret_as_uint64()),
      )
    }
  }
  // 具体値: lane0=0x80000001 は shl 31 で 0x80000000、shl 32 は恒等
  // （count&31=0）、shl 33 は count&31=1 で 0x00000002、shl 255 は
  // count&31=31 で 0x80000000。
  assert_eq(s4e_lane_u32(@simd.i32x4_shl(v, 31), 0), 0x80000000UL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shl(v, 32), 0), 0x80000001UL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shl(v, 33), 0), 0x00000002UL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shl(v, 255), 0), 0x80000000UL)
  // lane0=0x80000001 (-2147483647): shr_s 31 は 0xffffffff、shr_s 32 は恒等、
  // shr_u 31 は 0x00000001、shr_u 1 は 0x40000000。
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_s(v, 31), 0), 0xffffffffUL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_s(v, 32), 0), 0x80000001UL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_u(v, 31), 0), 0x00000001UL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_u(v, 1), 0), 0x40000000UL)
  // lane2=0xffffffff (-1): shr_s 1 は 0xffffffff、shr_u 1 は 0x7fffffff。
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_s(v, 1), 2), 0xffffffffUL)
  assert_eq(s4e_lane_u32(@simd.i32x4_shr_u(v, 1), 2), 0x7fffffffUL)
  // lane3=0x00000001: shl 31 は 0x80000000。
  assert_eq(s4e_lane_u32(@simd.i32x4_shl(v, 31), 3), 0x80000000UL)
  // shift 0 は恒等。
  assert_true(@simd.i32x4_shl(v, 0) == v)
  assert_true(@simd.i32x4_shr_s(v, 0) == v)
  assert_true(@simd.i32x4_shr_u(v, 0) == v)
}

///|
/// SIMD S4e: core simd の i64x2_shl / shr_s / shr_u が shift 量を自前で
/// `& 63`（mod 64）することを固定する。lower はこの前提で呼び出し側マスクを
/// 付けず `@simd.i64x2_shl(v, s)` を生成する。count 0/1/32/63/64/65/255 と
/// 各 lane の期待値をスカラー独立計算で全 4 target にわたり照合する。
test "simd api: i64x2 shift counts are masked modulo 64 by the library" {
  let v = @simd.i64x2_const(0x8000000000000001UL, 0x7fffffffffffffffUL)
  for c in [0, 1, 32, 63, 64, 65, 255, -1] {
    let k : Int32 = c & 63
    // ライブラリ側のマスク（mod 64）を固定する。
    assert_true(@simd.i64x2_shl(v, c) == @simd.i64x2_shl(v, k))
    assert_true(@simd.i64x2_shr_s(v, c) == @simd.i64x2_shr_s(v, k))
    assert_true(@simd.i64x2_shr_u(v, c) == @simd.i64x2_shr_u(v, k))
    let shl = @simd.i64x2_shl(v, c)
    let shr_s = @simd.i64x2_shr_s(v, c)
    let shr_u = @simd.i64x2_shr_u(v, c)
    // 独立なスカラー計算と全 lane で比較する。
    for i in 0..<2 {
      let u = s4e_lane_u64(v, i)
      assert_eq(s4e_lane_u64(shl, i), u << k)
      assert_eq(s4e_lane_u64(shr_u, i), u >> k)
      let s = u.reinterpret_as_int64()
      assert_eq(s4e_lane_u64(shr_s, i), (s >> k).reinterpret_as_uint64())
    }
  }
  // 具体値: lane0=0x8000000000000001 は shl 63 で 0x8000000000000000、
  // shl 64 は恒等（count&63=0）、shl 65 は count&63=1 で 0x0000000000000002、
  // shl 255 は count&63=63 で 0x8000000000000000。
  assert_eq(s4e_lane_u64(@simd.i64x2_shl(v, 63), 0), 0x8000000000000000UL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shl(v, 64), 0), 0x8000000000000001UL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shl(v, 65), 0), 0x0000000000000002UL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shl(v, 255), 0), 0x8000000000000000UL)
  // lane0 (-2^63+1): shr_s 63 は 0xffffffffffffffff、shr_s 64 は恒等、
  // shr_u 63 は 0x0000000000000001、shr_u 1 は 0x4000000000000000。
  assert_eq(s4e_lane_u64(@simd.i64x2_shr_s(v, 63), 0), 0xffffffffffffffffUL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shr_s(v, 64), 0), 0x8000000000000001UL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shr_u(v, 63), 0), 0x0000000000000001UL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shr_u(v, 1), 0), 0x4000000000000000UL)
  // lane1=0x7fffffffffffffff: shl 1 は 0xfffffffffffffffe、
  // shr_s 1 は 0x3fffffffffffffff。
  assert_eq(s4e_lane_u64(@simd.i64x2_shl(v, 1), 1), 0xfffffffffffffffeUL)
  assert_eq(s4e_lane_u64(@simd.i64x2_shr_s(v, 1), 1), 0x3fffffffffffffffUL)
  // shift 0 は恒等。
  assert_true(@simd.i64x2_shl(v, 0) == v)
  assert_true(@simd.i64x2_shr_s(v, 0) == v)
  assert_true(@simd.i64x2_shr_u(v, 0) == v)
}

///|
/// SIMD S4e: i32x4 の単項 2・二項 7 命令の生成形が実 API として存在し、
/// wasm 仕様の境界（abs/neg の INT_MIN、add/sub の wrap、mul の下位 32bit
/// wrap、min/max の s/u 境界）で独立なスカラーモデルと一致することを
/// 全 4 target で固定する。
test "simd api: i32x4 integer ops match wasm boundary semantics" {
  let a = @simd.i32x4_const(0x80000000, 0x7fffffff, 0xffffffff, 0x00000001)
  let b = @simd.i32x4_const(0xffffffff, 0x00000001, 0x00000000, 0x80000000)
  let abs = @simd.i32x4_abs(a)
  let neg = @simd.i32x4_neg(a)
  let add = @simd.i32x4_add(a, b)
  let sub = @simd.i32x4_sub(a, b)
  let mul = @simd.i32x4_mul(a, b)
  let min_s = @simd.i32x4_min_s(a, b)
  let min_u = @simd.i32x4_min_u(a, b)
  let max_s = @simd.i32x4_max_s(a, b)
  let max_u = @simd.i32x4_max_u(a, b)
  for i in 0..<4 {
    let ua = s4e_lane_u32(a, i)
    let ub = s4e_lane_u32(b, i)
    let sa = s4e_s32(ua)
    let sb = s4e_s32(ub)
    // abs/neg は 32bit の 2 の補数 wrap（INT_MIN は 0x80000000 のまま）。
    assert_eq(
      s4e_lane_u32(abs, i),
      s4e_mask32((if sa < 0L { -sa } else { sa }).reinterpret_as_uint64()),
    )
    assert_eq(s4e_lane_u32(neg, i), s4e_mask32((-sa).reinterpret_as_uint64()))
    // add/sub は 2 の補数 wrap、mul は下位 32bit の wrap。
    assert_eq(
      s4e_lane_u32(add, i),
      s4e_mask32((sa + sb).reinterpret_as_uint64()),
    )
    assert_eq(
      s4e_lane_u32(sub, i),
      s4e_mask32((sa - sb).reinterpret_as_uint64()),
    )
    assert_eq(
      s4e_lane_u32(mul, i),
      s4e_mask32((sa * sb).reinterpret_as_uint64()),
    )
    // min/max は符号付き/符号なしで別命令。
    assert_eq(
      s4e_lane_u32(min_s, i),
      s4e_mask32((if sa < sb { sa } else { sb }).reinterpret_as_uint64()),
    )
    assert_eq(
      s4e_lane_u32(max_s, i),
      s4e_mask32((if sa > sb { sa } else { sb }).reinterpret_as_uint64()),
    )
    assert_eq(s4e_lane_u32(min_u, i), s4e_mask32(if ua < ub { ua } else { ub }))
    assert_eq(s4e_lane_u32(max_u, i), s4e_mask32(if ua > ub { ua } else { ub }))
  }
  // 単項: INT_MIN の abs/neg は 0x80000000 のまま wrap する。
  assert_eq(s4e_lane_u32(abs, 0), 0x80000000UL)
  assert_eq(s4e_lane_u32(neg, 0), 0x80000000UL)
  assert_eq(s4e_lane_u32(abs, 1), 0x7fffffffUL)
  assert_eq(s4e_lane_u32(neg, 1), 0x80000001UL)
  assert_eq(s4e_lane_u32(abs, 2), 0x00000001UL)
  assert_eq(s4e_lane_u32(neg, 2), 0x00000001UL)
  assert_eq(s4e_lane_u32(abs, 3), 0x00000001UL)
  assert_eq(s4e_lane_u32(neg, 3), 0xffffffffUL)
  // add/sub/mul の wrap。
  assert_eq(s4e_lane_u32(add, 0), 0x7fffffffUL) // INT_MIN + -1
  assert_eq(s4e_lane_u32(add, 1), 0x80000000UL) // INT_MAX + 1
  assert_eq(s4e_lane_u32(sub, 0), 0x80000001UL) // INT_MIN - -1
  assert_eq(s4e_lane_u32(sub, 1), 0x7ffffffeUL) // INT_MAX - 1
  assert_eq(s4e_lane_u32(sub, 3), 0x80000001UL) // 1 - INT_MIN
  assert_eq(s4e_lane_u32(mul, 0), 0x80000000UL) // INT_MIN * -1
  assert_eq(s4e_lane_u32(mul, 1), 0x7fffffffUL) // INT_MAX * 1
  assert_eq(s4e_lane_u32(mul, 3), 0x80000000UL) // 1 * INT_MIN
  // min/max の s/u 境界（0x7fffffff/0x80000000、0xffffffff/0）。
  assert_eq(s4e_lane_u32(min_s, 0), 0x80000000UL) // min_s(INT_MIN, -1)
  assert_eq(s4e_lane_u32(min_u, 0), 0x80000000UL) // min_u(0x80000000, 0xffffffff)
  assert_eq(s4e_lane_u32(max_s, 0), 0xffffffffUL) // max_s(INT_MIN, -1)
  assert_eq(s4e_lane_u32(max_u, 0), 0xffffffffUL) // max_u(0x80000000, 0xffffffff)
  assert_eq(s4e_lane_u32(min_s, 1), 0x00000001UL) // min_s(INT_MAX, 1)
  assert_eq(s4e_lane_u32(max_s, 1), 0x7fffffffUL) // max_s(INT_MAX, 1)
  assert_eq(s4e_lane_u32(min_u, 1), 0x00000001UL) // min_u(0x7fffffff, 1)
  assert_eq(s4e_lane_u32(max_u, 1), 0x7fffffffUL) // max_u(0x7fffffff, 1)
  assert_eq(s4e_lane_u32(min_s, 2), 0xffffffffUL) // min_s(-1, 0)
  assert_eq(s4e_lane_u32(max_s, 2), 0x00000000UL) // max_s(-1, 0)
  assert_eq(s4e_lane_u32(min_s, 3), 0x80000000UL) // min_s(1, INT_MIN)
  assert_eq(s4e_lane_u32(min_u, 3), 0x00000001UL) // min_u(1, 0x80000000)
  assert_eq(s4e_lane_u32(max_s, 3), 0x00000001UL) // max_s(1, INT_MIN)
  assert_eq(s4e_lane_u32(max_u, 3), 0x80000000UL) // max_u(1, 0x80000000)
}

///|
/// SIMD S4e: i64x2 の単項 2・二項 3 命令の生成形が実 API として存在し、
/// wasm 仕様の境界（abs/neg の INT64_MIN、add/sub の wrap、mul の下位 64bit
/// wrap）で独立なスカラーモデルと一致することを全 4 target で固定する。
test "simd api: i64x2 integer ops match wasm boundary semantics" {
  let a = @simd.i64x2_const(0x8000000000000000UL, 0x7fffffffffffffffUL)
  let b = @simd.i64x2_const(0xffffffffffffffffUL, 0x0000000000000002UL)
  let abs = @simd.i64x2_abs(a)
  let neg = @simd.i64x2_neg(a)
  let add = @simd.i64x2_add(a, b)
  let sub = @simd.i64x2_sub(a, b)
  let mul = @simd.i64x2_mul(a, b)
  for i in 0..<2 {
    let ua = s4e_lane_u64(a, i)
    let ub = s4e_lane_u64(b, i)
    let sa = ua.reinterpret_as_int64()
    let sb = ub.reinterpret_as_int64()
    // abs/neg は 64bit の 2 の補数 wrap（INT64_MIN は 0x8000... のまま）。
    assert_eq(
      s4e_lane_u64(abs, i),
      (if sa < 0L { -sa } else { sa }).reinterpret_as_uint64(),
    )
    assert_eq(s4e_lane_u64(neg, i), (-sa).reinterpret_as_uint64())
    // add/sub は 2 の補数 wrap、mul は下位 64bit の wrap。
    assert_eq(s4e_lane_u64(add, i), (sa + sb).reinterpret_as_uint64())
    assert_eq(s4e_lane_u64(sub, i), (sa - sb).reinterpret_as_uint64())
    assert_eq(s4e_lane_u64(mul, i), (sa * sb).reinterpret_as_uint64())
  }
  // 単項: INT64_MIN の abs/neg は 0x8000000000000000 のまま wrap する。
  assert_eq(s4e_lane_u64(abs, 0), 0x8000000000000000UL)
  assert_eq(s4e_lane_u64(neg, 0), 0x8000000000000000UL)
  assert_eq(s4e_lane_u64(abs, 1), 0x7fffffffffffffffUL)
  assert_eq(s4e_lane_u64(neg, 1), 0x8000000000000001UL)
  // add/sub/mul の wrap。
  assert_eq(s4e_lane_u64(add, 0), 0x7fffffffffffffffUL) // INT64_MIN + -1
  assert_eq(s4e_lane_u64(add, 1), 0x8000000000000001UL) // INT64_MAX + 2
  assert_eq(s4e_lane_u64(sub, 0), 0x8000000000000001UL) // INT64_MIN - -1
  assert_eq(s4e_lane_u64(sub, 1), 0x7ffffffffffffffdUL) // INT64_MAX - 2
  assert_eq(s4e_lane_u64(mul, 0), 0x8000000000000000UL) // INT64_MIN * -1
  assert_eq(s4e_lane_u64(mul, 1), 0xfffffffffffffffeUL) // INT64_MAX * 2
}

///|
/// SIMD S4f: i8x16 lane を符号なし 0..255 で取り出す（独立モデル用）。
fn s4f_lane_u8(v : V128, i : Int32) -> Int32 {
  @simd.i8x16_extract_lane_u(v, i).reinterpret_as_int()
}

///|
/// SIMD S4f: i16x8 lane を符号なし 0..65535 で取り出す。
fn s4f_lane_u16(v : V128, i : Int32) -> Int32 {
  @simd.i16x8_extract_lane_u(v, i).reinterpret_as_int()
}

///|
/// SIMD S4f: i32x4 lane を 32bit ビット列（0..2^32-1）の UInt64 で取り出す。
fn s4f_lane_u32(v : V128, i : Int32) -> UInt64 {
  @simd.i32x4_extract_lane(v, i).to_uint64()
}

///|
/// SIMD S4f: i64x2 lane を 64bit ビット列（UInt64）で取り出す。
fn s4f_lane_u64(v : V128, i : Int32) -> UInt64 {
  @simd.i64x2_extract_lane(v, i)
}

///|
/// SIMD S4f: narrow 4 命令の生成形が実 API として存在し、wasm 仕様の飽和境界
/// （i16→i8: 127/128/-128/-129/65535/負値、i32→i16: 32767/32768/-32768/-32769/
/// 65535/65536/-1）と 2 入力の連結順（a が下位半分、b が上位半分）を全 4
/// target で固定する。
///
/// `_u` も入力を **符号付き** と解釈して [0, 255] / [0, 65535] に飽和する:
/// 負の入力（0xffff = -1 や 0x8000 = -32768 等）は 0、上限超過は最大値。
test "simd api: s4f narrow saturates signed input and concatenates a then b" {
  // i16 -> i8: a = 127, 128, -128, -129, -1(65535), 0, 255, 256
  //            b = 32767, -32768, -1, 126, 129, -127, 257, 65534
  let a16 = @simd.i16x8_const(
    0x007f, 0x0080, 0xff80, 0xff7f, 0xffff, 0x0000, 0x00ff, 0x0100,
  )
  let b16 = @simd.i16x8_const(
    0x7fff, 0x8000, 0xffff, 0x007e, 0x0081, 0xff81, 0x0101, 0xfffe,
  )
  let s = @simd.i8x16_narrow_i16x8_s(a16, b16)
  let u = @simd.i8x16_narrow_i16x8_u(a16, b16)
  let s_exp : Array[Int32] = [
    0x7f, 0x7f, 0x80, 0x80, 0xff, 0x00, 0x7f, 0x7f, 0x7f, 0x80, 0xff, 0x7e, 0x7f,
    0x81, 0x7f, 0xfe,
  ]
  let u_exp : Array[Int32] = [
    0x7f, 0x80, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x00, 0x00, 0x7e, 0x81,
    0x00, 0xff, 0x00,
  ]
  for i in 0..<16 {
    assert_eq(s4f_lane_u8(s, i), s_exp[i])
    assert_eq(s4f_lane_u8(u, i), u_exp[i])
  }
  // 飽和の符号解釈: 127 はそのまま、128 は _s で 127・_u で 128。
  assert_eq(s4f_lane_u8(s, 0), 0x7f)
  assert_eq(s4f_lane_u8(s, 1), 0x7f)
  assert_eq(s4f_lane_u8(u, 0), 0x7f)
  assert_eq(s4f_lane_u8(u, 1), 0x80)
  // -128 は _s で -128(0x80)、_u で 0。-129/-1(65535)/-32768 も _u は 0。
  assert_eq(s4f_lane_u8(s, 2), 0x80)
  assert_eq(s4f_lane_u8(s, 3), 0x80)
  assert_eq(s4f_lane_u8(s, 4), 0xff)
  assert_eq(s4f_lane_u8(u, 2), 0x00)
  assert_eq(s4f_lane_u8(u, 3), 0x00)
  assert_eq(s4f_lane_u8(u, 4), 0x00)
  assert_eq(s4f_lane_u8(u, 9), 0x00)
  // 256(0x0100)/32767/65534 は _u で 255。a の lane が下位半分、b が上位半分。
  assert_eq(s4f_lane_u8(u, 7), 0xff)
  assert_eq(s4f_lane_u8(u, 8), 0xff)
  assert_eq(s4f_lane_u8(u, 15), 0x00)
  assert_eq(s4f_lane_u8(s, 8), 0x7f)
  assert_eq(s4f_lane_u8(s, 13), 0x81)
  assert_eq(s4f_lane_u8(s, 15), 0xfe)

  // i32 -> i16: a = 32767, 32768, -32768, -32769
  //            b = 65535, 65536, 0, -1
  let a32 = @simd.i32x4_const(0x00007fff, 0x00008000, 0xffff8000, 0xffff7fff)
  let b32 = @simd.i32x4_const(0x0000ffff, 0x00010000, 0x00000000, 0xffffffff)
  let s32 = @simd.i16x8_narrow_i32x4_s(a32, b32)
  let u32 = @simd.i16x8_narrow_i32x4_u(a32, b32)
  let s32_exp : Array[Int32] = [
    0x7fff, 0x7fff, 0x8000, 0x8000, 0x7fff, 0x7fff, 0x0000, 0xffff,
  ]
  let u32_exp : Array[Int32] = [
    0x7fff, 0x8000, 0x0000, 0x0000, 0xffff, 0xffff, 0x0000, 0x0000,
  ]
  for i in 0..<8 {
    assert_eq(s4f_lane_u16(s32, i), s32_exp[i])
    assert_eq(s4f_lane_u16(u32, i), u32_exp[i])
  }
  // 32768 → _s は 32767、_u は 32768。65535 → _s は 32767、_u は 65535。
  assert_eq(s4f_lane_u16(s32, 1), 0x7fff)
  assert_eq(s4f_lane_u16(u32, 1), 0x8000)
  assert_eq(s4f_lane_u16(s32, 4), 0x7fff)
  assert_eq(s4f_lane_u16(u32, 4), 0xffff)
  // -32768/-32769/-1 は _s で -32768(0x8000)/-32768/-1(0xffff)、_u で 0。
  assert_eq(s4f_lane_u16(s32, 2), 0x8000)
  assert_eq(s4f_lane_u16(s32, 3), 0x8000)
  assert_eq(s4f_lane_u16(s32, 7), 0xffff)
  assert_eq(s4f_lane_u16(u32, 2), 0x0000)
  assert_eq(s4f_lane_u16(u32, 3), 0x0000)
  assert_eq(s4f_lane_u16(u32, 7), 0x0000)
}

///|
/// SIMD S4f: extend 12 命令の生成形が実 API として存在し、下位（low）/上位
/// （high）半分の lane を符号拡張（s）/ゼロ拡張（u）することを全 4 target で
/// 固定する（負値の 0x80/0x8000/0x80000000 と 0xff/0xffff/0xffffffff を含む）。
test "simd api: s4f extend low and high sign and zero extension" {
  // i8x16 -> i16x8: low は lane 0..7、high は lane 8..15。
  let v8 = @simd.i8x16_const(
    0x80, 0x7f, 0xff, 0x00, 0x01, 0xfe, 0x81, 0x02, 0x7f, 0x80, 0x00, 0xff, 0xfe,
    0x01, 0x02, 0x81,
  )
  let low_s = @simd.i16x8_extend_low_i8x16_s(v8)
  let high_s = @simd.i16x8_extend_high_i8x16_s(v8)
  let low_u = @simd.i16x8_extend_low_i8x16_u(v8)
  let high_u = @simd.i16x8_extend_high_i8x16_u(v8)
  let low_s_exp : Array[Int32] = [
    0xff80, 0x007f, 0xffff, 0x0000, 0x0001, 0xfffe, 0xff81, 0x0002,
  ]
  let high_s_exp : Array[Int32] = [
    0x007f, 0xff80, 0x0000, 0xffff, 0xfffe, 0x0001, 0x0002, 0xff81,
  ]
  let low_u_exp : Array[Int32] = [
    0x0080, 0x007f, 0x00ff, 0x0000, 0x0001, 0x00fe, 0x0081, 0x0002,
  ]
  let high_u_exp : Array[Int32] = [
    0x007f, 0x0080, 0x0000, 0x00ff, 0x00fe, 0x0001, 0x0002, 0x0081,
  ]
  for i in 0..<8 {
    assert_eq(s4f_lane_u16(low_s, i), low_s_exp[i])
    assert_eq(s4f_lane_u16(high_s, i), high_s_exp[i])
    assert_eq(s4f_lane_u16(low_u, i), low_u_exp[i])
    assert_eq(s4f_lane_u16(high_u, i), high_u_exp[i])
  }
  // 0x80(-128) の符号拡張は 0xff80、ゼロ拡張は 0x0080。
  assert_eq(s4f_lane_u16(low_s, 0), 0xff80)
  assert_eq(s4f_lane_u16(low_u, 0), 0x0080)
  assert_eq(s4f_lane_u16(high_s, 1), 0xff80)
  assert_eq(s4f_lane_u16(high_u, 1), 0x0080)

  // i16x8 -> i32x4: low は lane 0..3、high は lane 4..7。
  let v16 = @simd.i16x8_const(
    0x8000, 0x7fff, 0xffff, 0x0000, 0x7fff, 0x8000, 0xfffe, 0x0001,
  )
  let low_s32 = @simd.i32x4_extend_low_i16x8_s(v16)
  let high_s32 = @simd.i32x4_extend_high_i16x8_s(v16)
  let low_u32 = @simd.i32x4_extend_low_i16x8_u(v16)
  let high_u32 = @simd.i32x4_extend_high_i16x8_u(v16)
  let low_s32_exp : Array[UInt64] = [
    0xffff8000UL, 0x00007fffUL, 0xffffffffUL, 0x00000000UL,
  ]
  let high_s32_exp : Array[UInt64] = [
    0x00007fffUL, 0xffff8000UL, 0xfffffffeUL, 0x00000001UL,
  ]
  let low_u32_exp : Array[UInt64] = [
    0x00008000UL, 0x00007fffUL, 0x0000ffffUL, 0x00000000UL,
  ]
  let high_u32_exp : Array[UInt64] = [
    0x00007fffUL, 0x00008000UL, 0x0000fffeUL, 0x00000001UL,
  ]
  for i in 0..<4 {
    assert_eq(s4f_lane_u32(low_s32, i), low_s32_exp[i])
    assert_eq(s4f_lane_u32(high_s32, i), high_s32_exp[i])
    assert_eq(s4f_lane_u32(low_u32, i), low_u32_exp[i])
    assert_eq(s4f_lane_u32(high_u32, i), high_u32_exp[i])
  }
  // 0x8000(-32768) の符号拡張は 0xffff8000、ゼロ拡張は 0x00008000。
  assert_eq(s4f_lane_u32(low_s32, 0), 0xffff8000UL)
  assert_eq(s4f_lane_u32(low_u32, 0), 0x00008000UL)
  assert_eq(s4f_lane_u32(high_s32, 1), 0xffff8000UL)
  assert_eq(s4f_lane_u32(high_u32, 1), 0x00008000UL)

  // i32x4 -> i64x2: low は lane 0..1、high は lane 2..3。
  let v32 = @simd.i32x4_const(0x80000000, 0x7fffffff, 0xffffffff, 0x00000001)
  let low_s64 = @simd.i64x2_extend_low_i32x4_s(v32)
  let high_s64 = @simd.i64x2_extend_high_i32x4_s(v32)
  let low_u64 = @simd.i64x2_extend_low_i32x4_u(v32)
  let high_u64 = @simd.i64x2_extend_high_i32x4_u(v32)
  assert_eq(s4f_lane_u64(low_s64, 0), 0xffffffff80000000UL)
  assert_eq(s4f_lane_u64(low_s64, 1), 0x000000007fffffffUL)
  assert_eq(s4f_lane_u64(high_s64, 0), 0xffffffffffffffffUL)
  assert_eq(s4f_lane_u64(high_s64, 1), 0x0000000000000001UL)
  assert_eq(s4f_lane_u64(low_u64, 0), 0x0000000080000000UL)
  assert_eq(s4f_lane_u64(low_u64, 1), 0x000000007fffffffUL)
  assert_eq(s4f_lane_u64(high_u64, 0), 0x00000000ffffffffUL)
  assert_eq(s4f_lane_u64(high_u64, 1), 0x0000000000000001UL)
}

///|
/// SIMD S4f: extmul 12 命令の生成形が実 API として存在し、2 入力の下位/上位
/// 半分どうしを符号拡張（s）/ゼロ拡張（u）して乗算した結果が 2 倍幅に収まる
/// ことを全 4 target で固定する（-128*-128、255*255、-32768*-32768、
/// 65535*65535、0xFFFFFFFF*0xFFFFFFFF、0x80000000*0x80000000 を含む）。
test "simd api: s4f extmul widening products are exact across boundaries" {
  // i8x16 -> i16x8
  let a8 = @simd.i8x16_const(
    0x80, 0x7f, 0xff, 0x00, 0x01, 0x81, 0xfe, 0x02, 0x80, 0xff, 0x7f, 0x01, 0x00,
    0x80, 0x7e, 0x81,
  )
  let b8 = @simd.i8x16_const(
    0x80, 0x7f, 0xff, 0x00, 0x02, 0x80, 0xfe, 0x01, 0x7f, 0xff, 0x7f, 0x02, 0x80,
    0x80, 0x81, 0x7f,
  )
  let low_s = @simd.i16x8_extmul_low_i8x16_s(a8, b8)
  let high_s = @simd.i16x8_extmul_high_i8x16_s(a8, b8)
  let low_u = @simd.i16x8_extmul_low_i8x16_u(a8, b8)
  let high_u = @simd.i16x8_extmul_high_i8x16_u(a8, b8)
  let low_s_exp : Array[Int32] = [
    0x4000, 0x3f01, 0x0001, 0x0000, 0x0002, 0x3f80, 0x0004, 0x0002,
  ]
  let high_s_exp : Array[Int32] = [
    0xc080, 0x0001, 0x3f01, 0x0002, 0x0000, 0x4000, 0xc17e, 0xc0ff,
  ]
  let low_u_exp : Array[Int32] = [
    0x4000, 0x3f01, 0xfe01, 0x0000, 0x0002, 0x4080, 0xfc04, 0x0002,
  ]
  let high_u_exp : Array[Int32] = [
    0x3f80, 0xfe01, 0x3f01, 0x0002, 0x0000, 0x4000, 0x3f7e, 0x3fff,
  ]
  for i in 0..<8 {
    assert_eq(s4f_lane_u16(low_s, i), low_s_exp[i])
    assert_eq(s4f_lane_u16(high_s, i), high_s_exp[i])
    assert_eq(s4f_lane_u16(low_u, i), low_u_exp[i])
    assert_eq(s4f_lane_u16(high_u, i), high_u_exp[i])
  }
  // -128 * -128 = 16384、255 * 255 = 65025。
  assert_eq(s4f_lane_u16(low_s, 0), 0x4000)
  assert_eq(s4f_lane_u16(low_u, 2), 0xfe01)
  // 符号付きの負積（-128 * 127 = -16256）は 2 の補数 0xc080。
  assert_eq(s4f_lane_u16(high_s, 0), 0xc080)

  // i16x8 -> i32x4
  let a16 = @simd.i16x8_const(
    0x8000, 0x7fff, 0xffff, 0x0000, 0x0001, 0x8000, 0xfffe, 0x0002,
  )
  let b16 = @simd.i16x8_const(
    0x8000, 0x7fff, 0xffff, 0x0000, 0x8000, 0x8000, 0xfffe, 0x0001,
  )
  let low_s32 = @simd.i32x4_extmul_low_i16x8_s(a16, b16)
  let high_s32 = @simd.i32x4_extmul_high_i16x8_s(a16, b16)
  let low_u32 = @simd.i32x4_extmul_low_i16x8_u(a16, b16)
  let high_u32 = @simd.i32x4_extmul_high_i16x8_u(a16, b16)
  let low_s32_exp : Array[UInt64] = [
    0x40000000UL, 0x3fff0001UL, 0x00000001UL, 0x00000000UL,
  ]
  let high_s32_exp : Array[UInt64] = [
    0xffff8000UL, 0x40000000UL, 0x00000004UL, 0x00000002UL,
  ]
  let low_u32_exp : Array[UInt64] = [
    0x40000000UL, 0x3fff0001UL, 0xfffe0001UL, 0x00000000UL,
  ]
  let high_u32_exp : Array[UInt64] = [
    0x00008000UL, 0x40000000UL, 0xfffc0004UL, 0x00000002UL,
  ]
  for i in 0..<4 {
    assert_eq(s4f_lane_u32(low_s32, i), low_s32_exp[i])
    assert_eq(s4f_lane_u32(high_s32, i), high_s32_exp[i])
    assert_eq(s4f_lane_u32(low_u32, i), low_u32_exp[i])
    assert_eq(s4f_lane_u32(high_u32, i), high_u32_exp[i])
  }
  // -32768 * -32768 = 1073741824 (0x40000000)、65535 * 65535 = 0xfffe0001。
  assert_eq(s4f_lane_u32(low_s32, 0), 0x40000000UL)
  assert_eq(s4f_lane_u32(low_u32, 2), 0xfffe0001UL)
  // 1 * -32768 = -32768（符号付きは 0xffff8000、ゼロ拡張は 0x00008000）。
  assert_eq(s4f_lane_u32(high_s32, 0), 0xffff8000UL)
  assert_eq(s4f_lane_u32(high_u32, 0), 0x00008000UL)

  // i32x4 -> i64x2
  let a32 = @simd.i32x4_const(0xffffffff, 0x80000000, 0x7fffffff, 0xffffffff)
  let b32 = @simd.i32x4_const(0xffffffff, 0x80000000, 0xffffffff, 0x00000001)
  let low_s64 = @simd.i64x2_extmul_low_i32x4_s(a32, b32)
  let high_s64 = @simd.i64x2_extmul_high_i32x4_s(a32, b32)
  let low_u64 = @simd.i64x2_extmul_low_i32x4_u(a32, b32)
  let high_u64 = @simd.i64x2_extmul_high_i32x4_u(a32, b32)
  // 0xFFFFFFFF*0xFFFFFFFF: 符号付き (-1)*(-1)=1、ゼロ拡張 0xFFFFFFFE00000001。
  assert_eq(s4f_lane_u64(low_s64, 0), 0x0000000000000001UL)
  assert_eq(s4f_lane_u64(low_u64, 0), 0xfffffffe00000001UL)
  // 0x80000000*0x80000000 = 0x4000000000000000（s/u 同じ絶対値）。
  assert_eq(s4f_lane_u64(low_s64, 1), 0x4000000000000000UL)
  assert_eq(s4f_lane_u64(low_u64, 1), 0x4000000000000000UL)
  // 0x7FFFFFFF * -1: 符号付き -2147483647、ゼロ拡張 0x7FFFFFFE80000001。
  assert_eq(s4f_lane_u64(high_s64, 0), 0xffffffff80000001UL)
  assert_eq(s4f_lane_u64(high_u64, 0), 0x7ffffffe80000001UL)
  // -1 * 1: 符号付き -1、ゼロ拡張 0x00000000FFFFFFFF。
  assert_eq(s4f_lane_u64(high_s64, 1), 0xffffffffffffffffUL)
  assert_eq(s4f_lane_u64(high_u64, 1), 0x00000000ffffffffUL)
}

///|
/// SIMD S4f: extadd_pairwise 4 命令の生成形が実 API として存在し、隣接 2 lane
/// を符号拡張（s）/ゼロ拡張（u）して加算することを全 4 target で固定する
/// （負値の和と 255+255 / 65535+65535 の上限を含む）。
test "simd api: s4f extadd_pairwise sign and zero extension" {
  // i8x16 -> i16x8
  let a8 = @simd.i8x16_const(
    0xff, 0xff, 0x80, 0x80, 0x7f, 0x01, 0x00, 0x80, 0xff, 0x01, 0xfe, 0xff, 0x7f,
    0x7f, 0x80, 0x7f,
  )
  let s = @simd.i16x8_extadd_pairwise_i8x16_s(a8)
  let u = @simd.i16x8_extadd_pairwise_i8x16_u(a8)
  let s_exp : Array[Int32] = [
    0xfffe, 0xff00, 0x0080, 0xff80, 0x0000, 0xfffd, 0x00fe, 0xffff,
  ]
  let u_exp : Array[Int32] = [
    0x01fe, 0x0100, 0x0080, 0x0080, 0x0100, 0x01fd, 0x00fe, 0x00ff,
  ]
  for i in 0..<8 {
    assert_eq(s4f_lane_u16(s, i), s_exp[i])
    assert_eq(s4f_lane_u16(u, i), u_exp[i])
  }
  // -1 + -1 = -2、-128 + -128 = -256、255 + 255 = 510、-1 + 1 = 0。
  assert_eq(s4f_lane_u16(s, 0), 0xfffe)
  assert_eq(s4f_lane_u16(s, 1), 0xff00)
  assert_eq(s4f_lane_u16(u, 0), 0x01fe)
  assert_eq(s4f_lane_u16(s, 4), 0x0000)

  // i16x8 -> i32x4
  let a16 = @simd.i16x8_const(
    0xffff, 0xffff, 0x8000, 0x8000, 0x7fff, 0x0001, 0x0000, 0x8000,
  )
  let s32 = @simd.i32x4_extadd_pairwise_i16x8_s(a16)
  let u32 = @simd.i32x4_extadd_pairwise_i16x8_u(a16)
  let s32_exp : Array[UInt64] = [
    0xfffffffeUL, 0xffff0000UL, 0x00008000UL, 0xffff8000UL,
  ]
  let u32_exp : Array[UInt64] = [
    0x0001fffeUL, 0x00010000UL, 0x00008000UL, 0x00008000UL,
  ]
  for i in 0..<4 {
    assert_eq(s4f_lane_u32(s32, i), s32_exp[i])
    assert_eq(s4f_lane_u32(u32, i), u32_exp[i])
  }
  // -1 + -1 = -2、-32768 + -32768 = -65536、-32768 + 32767 = -1。
  assert_eq(s4f_lane_u32(s32, 0), 0xfffffffeUL)
  assert_eq(s4f_lane_u32(s32, 1), 0xffff0000UL)
  assert_eq(s4f_lane_u32(s32, 3), 0xffff8000UL)
  // 65535 + 65535 = 131070 (0x0001fffe)、32768 + 32768 = 65536 (0x00010000)。
  assert_eq(s4f_lane_u32(u32, 0), 0x0001fffeUL)
  assert_eq(s4f_lane_u32(u32, 1), 0x00010000UL)
}

///|
/// SIMD S4f: i32x4.dot_i16x8_s の生成形が実 API として存在し、i16 の隣接
/// 2 lane 積和を i32 lane へ入れる（飽和なし、2 の補数 wrap）ことを全 4 target
/// で固定する。-32768 * -32768 * 2 = 2^31 の wrap（0x80000000）と負値を含む。
test "simd api: s4f dot_i16x8_s wraps and handles negatives" {
  let a = @simd.i16x8_const(
    0x8000, 0x8000, 0x8000, 0x7fff, 0xffff, 0x0001, 0x7fff, 0x8000,
  )
  let b = @simd.i16x8_const(
    0x8000, 0x8000, 0x7fff, 0x7fff, 0x0001, 0xffff, 0x7fff, 0x0001,
  )
  let r = @simd.i32x4_dot_i16x8_s(a, b)
  let exp : Array[UInt64] = [
    0x80000000UL, 0xffff8001UL, 0xfffffffeUL, 0x3ffe8001UL,
  ]
  for i in 0..<4 {
    assert_eq(s4f_lane_u32(r, i), exp[i])
  }
  // lane0: (-32768 * -32768) * 2 = 2^31 → 0x80000000 に wrap（飽和しない）。
  assert_eq(s4f_lane_u32(r, 0), 0x80000000UL)
  // lane1: (-32768 * 32767) + (32767 * 32767) = -32767 → 0xffff8001。
  assert_eq(s4f_lane_u32(r, 1), 0xffff8001UL)
  // lane2: (-1 * 1) + (1 * -1) = -2 → 0xfffffffe。
  assert_eq(s4f_lane_u32(r, 2), 0xfffffffeUL)
  // lane3: (32767 * 32767) + (-32768 * 1) = 1073643521 → 0x3ffe8001。
  assert_eq(s4f_lane_u32(r, 3), 0x3ffe8001UL)
}

///|
/// SIMD S5a: f32x4 lane のビット列を UInt64（下位 32bit）で取り出す。
fn s5a_f32_bits_at(v : V128, i : Int32) -> UInt64 {
  @simd.i32x4_extract_lane(v, i).to_uint64()
}

///|
/// SIMD S5a: f64x2 lane のビット列を UInt64 で取り出す。
fn s5a_f64_bits_at(v : V128, i : Int32) -> UInt64 {
  @simd.i64x2_extract_lane(v, i)
}

///|
/// SIMD S5a: splat / extract_lane / replace_lane が浮動小数点のビット列を
/// 1 lane も失わないこと（±0、subnormal、±inf を含む）を全 lane で固定する。
/// 実 API の引数順は splat(x) / extract_lane(v, lane) /
/// replace_lane(v, x, lane)（value → replacement → lane）。
test "simd api: s5a splat/extract/replace keep float bits on all lanes" {
  // f32x4.splat はスカラーを 4 lane へ複製する。
  let f32_s = @simd.f32x4_splat(Float::reinterpret_from_int(0xbfc00000))
  for i in 0..<4 {
    assert_eq(s5a_f32_bits_at(f32_s, i), 0xbfc00000UL)
    assert_eq(
      @simd.f32x4_extract_lane(f32_s, i).reinterpret_as_int(),
      -1077936128,
    )
  }
  // f64x2.splat はスカラーを 2 lane へ複製する。
  let f64_s = @simd.f64x2_splat(-1.5)
  for i in 0..<2 {
    assert_eq(s5a_f64_bits_at(f64_s, i), 0xbff8000000000000UL)
    assert_eq(@simd.f64x2_extract_lane(f64_s, i), -1.5)
  }
  // extract_lane: 全 lane のビット列（+0 / -0 / 1.5 / +inf）を固定する。
  let f32_v = @simd.f32x4_const(
    Float::reinterpret_from_int(0x00000000),
    Float::reinterpret_from_int(0x80000000),
    Float::reinterpret_from_int(0x3fc00000),
    Float::reinterpret_from_int(0x7f800000),
  )
  let f32_in : Array[UInt64] = [
    0x00000000UL, 0x80000000UL, 0x3fc00000UL, 0x7f800000UL,
  ]
  for i in 0..<4 {
    assert_eq(s5a_f32_bits_at(f32_v, i), f32_in[i])
    assert_eq(
      @simd.f32x4_extract_lane(f32_v, i).reinterpret_as_uint().to_uint64(),
      f32_in[i],
    )
  }
  let f64_v = @simd.f64x2_const(
    (-9223372036854775808L).reinterpret_as_double(),
    1.5,
  )
  let f64_in : Array[UInt64] = [0x8000000000000000UL, 0x3ff8000000000000UL]
  for i in 0..<2 {
    assert_eq(s5a_f64_bits_at(f64_v, i), f64_in[i])
    assert_eq(
      @simd.f64x2_extract_lane(f64_v, i).reinterpret_as_uint64(),
      f64_in[i],
    )
  }
  // replace_lane: 全 lane について置換値が入り、他の lane が不変であること。
  let repl32 = Float::reinterpret_from_int(0x40200000) // 2.5f
  for lane in 0..<4 {
    let r = @simd.f32x4_replace_lane(f32_v, repl32, lane)
    for i in 0..<4 {
      let exp = if i == lane { 0x40200000UL } else { f32_in[i] }
      assert_eq(s5a_f32_bits_at(r, i), exp)
    }
    assert_eq(@simd.f32x4_extract_lane(r, lane), 2.5)
  }
  let repl64 = 2.5
  for lane in 0..<2 {
    let r = @simd.f64x2_replace_lane(f64_v, repl64, lane)
    for i in 0..<2 {
      let exp = if i == lane { 0x4004000000000000UL } else { f64_in[i] }
      assert_eq(s5a_f64_bits_at(r, i), exp)
    }
    assert_eq(@simd.f64x2_extract_lane(r, lane), 2.5)
  }
}

///|
/// SIMD S5a: min/max は NaN を伝播し ±0 の符号を wasm 仕様（min(-0,+0)=-0、
/// max(-0,+0)=+0）で返す。pmin/pmax は疑似 min/max で、NaN や ties では
/// 第 1 オペランド（a）が勝つ（pmin(a,b) = b < a ? b : a、pmax(a,b) =
/// a < b ? b : a）。両者の挙動差を f32x4 / f64x2 で固定する。
test "simd api: s5a min/max NaN propagation vs pmin/pmax first operand" {
  // f32x4: a = [1.0, NaN, +0, -0], b = [NaN, 1.0, -0, +0]
  let nan32 = Float::reinterpret_from_int(0x7fc00001)
  let a32 = @simd.f32x4_const(
    1.0,
    nan32,
    Float::reinterpret_from_int(0x00000000),
    Float::reinterpret_from_int(0x80000000),
  )
  let b32 = @simd.f32x4_const(
    nan32,
    1.0,
    Float::reinterpret_from_int(0x80000000),
    Float::reinterpret_from_int(0x00000000),
  )
  let mn = @simd.f32x4_min(a32, b32)
  let mx = @simd.f32x4_max(a32, b32)
  let pmn = @simd.f32x4_pmin(a32, b32)
  let pmx = @simd.f32x4_pmax(a32, b32)
  // min/max は NaN を含む lane が NaN（lane0: a=1.0, b=NaN / lane1: a=NaN）。
  assert_true(@simd.f32x4_extract_lane(mn, 0).is_nan())
  assert_true(@simd.f32x4_extract_lane(mn, 1).is_nan())
  assert_true(@simd.f32x4_extract_lane(mx, 0).is_nan())
  assert_true(@simd.f32x4_extract_lane(mx, 1).is_nan())
  // ±0: min は -0、max は +0（どちらの順でも）。
  assert_eq(s5a_f32_bits_at(mn, 2), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(mn, 3), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(mx, 2), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(mx, 3), 0x00000000UL)
  // pmin/pmax: b が NaN の lane0 は a=1.0、a が NaN の lane1 は a=NaN。
  assert_eq(s5a_f32_bits_at(pmn, 0), 0x3f800000UL)
  assert_eq(s5a_f32_bits_at(pmx, 0), 0x3f800000UL)
  assert_true(@simd.f32x4_extract_lane(pmn, 1).is_nan())
  assert_true(@simd.f32x4_extract_lane(pmx, 1).is_nan())
  // pmin/pmax の ±0 ties は第 1 オペランド: lane2 a=+0、lane3 a=-0。
  assert_eq(s5a_f32_bits_at(pmn, 2), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(pmx, 2), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(pmn, 3), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(pmx, 3), 0x80000000UL)

  // f64x2: NaN 伝播と pmin/pmax の第 1 オペランド勝ち。
  let nan64 = 0x7ff8000000000001L.reinterpret_as_double()
  let a64 = @simd.f64x2_const(nan64, 1.5)
  let b64 = @simd.f64x2_const(1.5, nan64)
  let mn64 = @simd.f64x2_min(a64, b64)
  let mx64 = @simd.f64x2_max(a64, b64)
  let pmn64 = @simd.f64x2_pmin(a64, b64)
  let pmx64 = @simd.f64x2_pmax(a64, b64)
  assert_true(@simd.f64x2_extract_lane(mn64, 0).is_nan())
  assert_true(@simd.f64x2_extract_lane(mn64, 1).is_nan())
  assert_true(@simd.f64x2_extract_lane(mx64, 0).is_nan())
  assert_true(@simd.f64x2_extract_lane(mx64, 1).is_nan())
  // pmin/pmax: lane0 は a=NaN なので NaN、lane1 は b=NaN なので a=1.5 が勝つ。
  assert_true(@simd.f64x2_extract_lane(pmn64, 0).is_nan())
  assert_true(@simd.f64x2_extract_lane(pmx64, 0).is_nan())
  assert_eq(@simd.f64x2_extract_lane(pmn64, 1), 1.5)
  assert_eq(@simd.f64x2_extract_lane(pmx64, 1), 1.5)
  // f64x2 の ±0: min(-0,+0)=-0、max(-0,+0)=+0、pmin/pmax は a の符号。
  let neg_zero64 = (-9223372036854775808L).reinterpret_as_double()
  let z64 = @simd.f64x2_const(neg_zero64, 0.0)
  let z64b = @simd.f64x2_const(0.0, neg_zero64)
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_min(z64, z64b), 0),
    0x8000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_min(z64, z64b), 1),
    0x8000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_max(z64, z64b), 0),
    0x0000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_max(z64, z64b), 1),
    0x0000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_pmin(z64, z64b), 0),
    0x8000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_pmax(z64, z64b), 0),
    0x8000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_pmin(z64, z64b), 1),
    0x0000000000000000UL,
  )
  assert_eq(
    s5a_f64_bits_at(@simd.f64x2_pmax(z64, z64b), 1),
    0x0000000000000000UL,
  )
}

///|
/// SIMD S5a: rounding（nearest の ties-to-even、ceil/floor/trunc の負値・±0）、
/// abs/neg の符号、sqrt（-0 と負数）、除算の ±inf / NaN（trap なし）を固定する。
test "simd api: s5a rounding ties-to-even, abs/neg signs, sqrt and div" {
  // nearest: ties to even。0.5→+0、-0.5→-0、1.5→2、2.5→2、-1.5→-2、-2.5→-2。
  let n1 = @simd.f32x4_nearest(@simd.f32x4_const(0.5, -0.5, 1.5, 2.5))
  assert_eq(s5a_f32_bits_at(n1, 0), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(n1, 1), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(n1, 2), 0x40000000UL)
  assert_eq(s5a_f32_bits_at(n1, 3), 0x40000000UL)
  let n2 = @simd.f32x4_nearest(@simd.f32x4_const(-1.5, -2.5, 3.5, 0.0))
  assert_eq(@simd.f32x4_extract_lane(n2, 0), -2.0)
  assert_eq(@simd.f32x4_extract_lane(n2, 1), -2.0)
  assert_eq(@simd.f32x4_extract_lane(n2, 2), 4.0)
  assert_eq(s5a_f32_bits_at(n2, 3), 0x00000000UL)
  // f64x2 nearest: 2.5→2、-2.5→-2、0.5→0、-0.5→-0。
  let n64 = @simd.f64x2_nearest(@simd.f64x2_const(2.5, -2.5))
  assert_eq(s5a_f64_bits_at(n64, 0), 0x4000000000000000UL)
  assert_eq(s5a_f64_bits_at(n64, 1), 0xc000000000000000UL)
  let n64b = @simd.f64x2_nearest(@simd.f64x2_const(0.5, -0.5))
  assert_eq(s5a_f64_bits_at(n64b, 0), 0x0000000000000000UL)
  assert_eq(s5a_f64_bits_at(n64b, 1), 0x8000000000000000UL)
  // ceil / floor / trunc: 負値と正値。
  let src = @simd.f32x4_const(-1.5, -2.5, 1.5, 2.5)
  let ce = @simd.f32x4_ceil(src)
  let fl = @simd.f32x4_floor(src)
  let tr = @simd.f32x4_trunc(src)
  assert_eq(@simd.f32x4_extract_lane(ce, 0), -1.0)
  assert_eq(@simd.f32x4_extract_lane(ce, 1), -2.0)
  assert_eq(@simd.f32x4_extract_lane(ce, 2), 2.0)
  assert_eq(@simd.f32x4_extract_lane(ce, 3), 3.0)
  assert_eq(@simd.f32x4_extract_lane(fl, 0), -2.0)
  assert_eq(@simd.f32x4_extract_lane(fl, 1), -3.0)
  assert_eq(@simd.f32x4_extract_lane(fl, 2), 1.0)
  assert_eq(@simd.f32x4_extract_lane(fl, 3), 2.0)
  assert_eq(@simd.f32x4_extract_lane(tr, 0), -1.0)
  assert_eq(@simd.f32x4_extract_lane(tr, 1), -2.0)
  assert_eq(@simd.f32x4_extract_lane(tr, 2), 1.0)
  assert_eq(@simd.f32x4_extract_lane(tr, 3), 2.0)
  // abs/neg の符号: abs(-0)=+0、neg(+0)=-0。
  let sign_src = @simd.f32x4_const(
    Float::reinterpret_from_int(0x80000000),
    -2.5,
    Float::reinterpret_from_int(0x00000000),
    -1.5,
  )
  let ab = @simd.f32x4_abs(sign_src)
  let ng = @simd.f32x4_neg(sign_src)
  assert_eq(s5a_f32_bits_at(ab, 0), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(ab, 1), 0x40200000UL)
  assert_eq(s5a_f32_bits_at(ab, 2), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(ab, 3), 0x3fc00000UL)
  assert_eq(s5a_f32_bits_at(ng, 0), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(ng, 1), 0x40200000UL)
  assert_eq(s5a_f32_bits_at(ng, 2), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(ng, 3), 0x3fc00000UL)
  // sqrt(-0) = -0、sqrt(4)=2、sqrt(2.25)=1.5、sqrt(1)=1。
  let sq = @simd.f32x4_sqrt(
    @simd.f32x4_const(Float::reinterpret_from_int(0x80000000), 4.0, 2.25, 1.0),
  )
  assert_eq(s5a_f32_bits_at(sq, 0), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(sq, 1), 0x40000000UL)
  assert_eq(s5a_f32_bits_at(sq, 2), 0x3fc00000UL)
  assert_eq(s5a_f32_bits_at(sq, 3), 0x3f800000UL)
  // f64x2 abs/neg の ±0 と sqrt(-0)。
  let sign64 = @simd.f64x2_const(
    (-9223372036854775808L).reinterpret_as_double(),
    0.0,
  )
  assert_eq(s5a_f64_bits_at(@simd.f64x2_abs(sign64), 0), 0x0000000000000000UL)
  assert_eq(s5a_f64_bits_at(@simd.f64x2_neg(sign64), 1), 0x8000000000000000UL)
  assert_eq(s5a_f64_bits_at(@simd.f64x2_sqrt(sign64), 0), 0x8000000000000000UL)
  // 除算は 0 除算で trap せず ±inf / NaN を返す。
  let num = @simd.f32x4_const(1.0, 1.0, -1.0, 0.0)
  let den = @simd.f32x4_const(
    Float::reinterpret_from_int(0x00000000),
    Float::reinterpret_from_int(0x80000000),
    Float::reinterpret_from_int(0x00000000),
    Float::reinterpret_from_int(0x00000000),
  )
  let dv = @simd.f32x4_div(num, den)
  assert_eq(s5a_f32_bits_at(dv, 0), 0x7f800000UL)
  assert_eq(s5a_f32_bits_at(dv, 1), 0xff800000UL)
  assert_eq(s5a_f32_bits_at(dv, 2), 0xff800000UL)
  assert_true(@simd.f32x4_extract_lane(dv, 3).is_nan())
  let dv64 = @simd.f64x2_div(
    @simd.f64x2_const(1.0, 0.0),
    @simd.f64x2_const(0.0, 0.0),
  )
  assert_eq(s5a_f64_bits_at(dv64, 0), 0x7ff0000000000000UL)
  assert_true(@simd.f64x2_extract_lane(dv64, 1).is_nan())
}

///|
/// SIMD S6b: emitter が chunk 先頭へ生成する quieting ヘルパ
/// （`_w2m_quiet_f32x4`）と同じビット演算。NaN lane（abs > 0x7f800000）に
/// だけ quiet bit 0x00400000 を OR し、非 NaN・±0・inf・qNaN はビット不変。
fn s6b_quiet_f32x4(v : V128) -> V128 {
  let abs = @simd.v128_and_(
    v,
    @simd.i32x4_const(0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff),
  )
  let nan = @simd.i32x4_gt_u(
    abs,
    @simd.i32x4_const(0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000),
  )
  let q = @simd.v128_and_(
    nan,
    @simd.i32x4_const(0x00400000, 0x00400000, 0x00400000, 0x00400000),
  )
  @simd.v128_or_(v, q)
}

///|
/// SIMD S6b: emitter が chunk 先頭へ生成する quieting ヘルパ
/// （`_w2m_quiet_f64x2`）と同じビット演算。NaN lane（abs >
/// 0x7ff0000000000000）にだけ quiet bit 0x0008000000000000 を OR する。
fn s6b_quiet_f64x2(v : V128) -> V128 {
  let abs = @simd.v128_and_(
    v,
    @simd.i64x2_const(0x7fffffffffffffff, 0x7fffffffffffffff),
  )
  let nan = @simd.i64x2_gt_s(
    abs,
    @simd.i64x2_const(0x7ff0000000000000, 0x7ff0000000000000),
  )
  let q = @simd.v128_and_(
    nan,
    @simd.i64x2_const(0x0008000000000000, 0x0008000000000000),
  )
  @simd.v128_or_(v, q)
}

///|
/// SIMD S6b: quieting ヘルパのビット意味を直接検査する。signaling NaN は
/// quiet bit を立て（符号・payload は保持）、非 NaN（±0・±inf・有限値・
/// subnormal）と qNaN のビットは一切変えない。冪等（quiet(quiet(v)) =
/// quiet(v)）。
test "simd api: s6b quiet helper sets quiet bit only on NaN lanes" {
  // f32x4: +sNaN / -sNaN / qNaN / +0。
  let v = @simd.i32x4_const(0x7fa00000, 0xffa00000, 0x7fc00000, 0x00000000)
  let q = s6b_quiet_f32x4(v)
  assert_eq(s5a_f32_bits_at(q, 0), 0x7fe00000UL)
  assert_eq(s5a_f32_bits_at(q, 1), 0xffe00000UL)
  assert_eq(s5a_f32_bits_at(q, 2), 0x7fc00000UL)
  assert_eq(s5a_f32_bits_at(q, 3), 0x00000000UL)
  // 全 lane sNaN（payload 付き）: 全 lane の quiet bit が立ち payload は残る。
  let all_snan = @simd.i32x4_const(
    0x7fa00000, 0xffa00000, 0x7fa00001, 0xffa00001,
  )
  let all_q = s6b_quiet_f32x4(all_snan)
  assert_eq(s5a_f32_bits_at(all_q, 0), 0x7fe00000UL)
  assert_eq(s5a_f32_bits_at(all_q, 1), 0xffe00000UL)
  assert_eq(s5a_f32_bits_at(all_q, 2), 0x7fe00001UL)
  assert_eq(s5a_f32_bits_at(all_q, 3), 0xffe00001UL)
  // 非 NaN と qNaN はビット不変: -0 / +inf / -inf / qNaN payload。
  let keep = @simd.i32x4_const(0x80000000, 0x7f800000, 0xff800000, 0x7fc00001)
  assert_true(s6b_quiet_f32x4(keep) == keep)
  // 有限値・最大有限値・最小 subnormal も不変。
  let keep2 = @simd.i32x4_const(0x3fc00000, 0xbfc00000, 0x7f7fffff, 0x00000001)
  assert_true(s6b_quiet_f32x4(keep2) == keep2)
  assert_true(s6b_quiet_f32x4(q) == q)

  // f64x2: +sNaN / -sNaN。
  let v64 = @simd.i64x2_const(0x7ff4000000000000, 0xfff4000000000000)
  let q64 = s6b_quiet_f64x2(v64)
  assert_eq(s5a_f64_bits_at(q64, 0), 0x7ffc000000000000UL)
  assert_eq(s5a_f64_bits_at(q64, 1), 0xfffc000000000000UL)
  // qNaN payload と +inf は不変。
  let keep64 = @simd.i64x2_const(0x7ff8000000000001, 0x7ff0000000000000)
  assert_true(s6b_quiet_f64x2(keep64) == keep64)
  // -0 と最大有限値は不変。
  let keep64b = @simd.i64x2_const(0x8000000000000000, 0x7fefffffffffffff)
  assert_true(s6b_quiet_f64x2(keep64b) == keep64b)
  assert_true(s6b_quiet_f64x2(q64) == q64)
}

///|
/// SIMD S6b: min/max の結果をヘルパへ通すと、signaling NaN を含む lane は
/// NaN かつ quiet bit セットになり、非 NaN lane（±0・inf・有限値）は正しい
/// 結果ビットのまま不変になる。NaN の payload/符号は target 差を許容する。
test "simd api: s6b min/max quiet signaling NaN and keep non-NaN bits" {
  // f32x4: a=[+sNaN, 1.5, +inf, -0]、b=[2.5, +sNaN, 1.5, +0]。
  let a = @simd.i32x4_const(0x7fa00000, 0x3fc00000, 0x7f800000, 0x80000000)
  let b = @simd.i32x4_const(0x40200000, 0x7fa00000, 0x3fc00000, 0x00000000)
  let mn = s6b_quiet_f32x4(@simd.f32x4_min(a, b))
  let mx = s6b_quiet_f32x4(@simd.f32x4_max(a, b))
  let both : Array[V128] = [mn, mx]
  for r in both {
    for i in 0..<2 {
      let bits = s5a_f32_bits_at(r, i)
      assert_true((bits & 0x7fffffffUL) > 0x7f800000UL)
      assert_true((bits & 0x00400000UL) != 0UL)
    }
  }
  // min: min(+inf, 1.5)=1.5、min(-0, +0)=-0。
  assert_eq(s5a_f32_bits_at(mn, 2), 0x3fc00000UL)
  assert_eq(s5a_f32_bits_at(mn, 3), 0x80000000UL)
  // max: max(+inf, 1.5)=+inf、max(-0, +0)=+0。
  assert_eq(s5a_f32_bits_at(mx, 2), 0x7f800000UL)
  assert_eq(s5a_f32_bits_at(mx, 3), 0x00000000UL)
  // 非 NaN のみの入力ではヘルパがビットを変えない。
  let n1 = @simd.i32x4_const(0x3f800000, 0x40000000, 0x7f800000, 0x80000000)
  let n2 = @simd.i32x4_const(0x40400000, 0x3f800000, 0x3f000000, 0x00000000)
  let mn_n = @simd.f32x4_min(n1, n2)
  let mx_n = @simd.f32x4_max(n1, n2)
  assert_true(s6b_quiet_f32x4(mn_n) == mn_n)
  assert_true(s6b_quiet_f32x4(mx_n) == mx_n)
  assert_eq(s5a_f32_bits_at(mn_n, 0), 0x3f800000UL)
  assert_eq(s5a_f32_bits_at(mn_n, 1), 0x3f800000UL)
  assert_eq(s5a_f32_bits_at(mn_n, 2), 0x3f000000UL)
  assert_eq(s5a_f32_bits_at(mn_n, 3), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(mx_n, 0), 0x40400000UL)
  assert_eq(s5a_f32_bits_at(mx_n, 1), 0x40000000UL)
  assert_eq(s5a_f32_bits_at(mx_n, 2), 0x7f800000UL)
  assert_eq(s5a_f32_bits_at(mx_n, 3), 0x00000000UL)

  // f64x2: 両 lane に sNaN が現れる組み合わせ。
  let a64 = @simd.i64x2_const(0x7ff4000000000000, 0x4004000000000000)
  let b64 = @simd.i64x2_const(0x3ff0000000000000, 0x7ff4000000000000)
  let mn64 = s6b_quiet_f64x2(@simd.f64x2_min(a64, b64))
  let mx64 = s6b_quiet_f64x2(@simd.f64x2_max(a64, b64))
  let both64 : Array[V128] = [mn64, mx64]
  for r in both64 {
    for i in 0..<2 {
      let bits = s5a_f64_bits_at(r, i)
      assert_true((bits & 0x7fffffffffffffffUL) > 0x7ff0000000000000UL)
      assert_true((bits & 0x0008000000000000UL) != 0UL)
    }
  }
  // 非 NaN のみの f64x2 min/max はビット不変。
  let z1 = @simd.i64x2_const(0x8000000000000000, 0x7ff0000000000000)
  let z2 = @simd.i64x2_const(0x0000000000000000, 0x3ff8000000000000)
  let mn64_n = @simd.f64x2_min(z1, z2)
  let mx64_n = @simd.f64x2_max(z1, z2)
  assert_true(s6b_quiet_f64x2(mn64_n) == mn64_n)
  assert_true(s6b_quiet_f64x2(mx64_n) == mx64_n)
  assert_eq(s5a_f64_bits_at(mn64_n, 0), 0x8000000000000000UL)
  assert_eq(s5a_f64_bits_at(mn64_n, 1), 0x3ff8000000000000UL)
  assert_eq(s5a_f64_bits_at(mx64_n, 0), 0x0000000000000000UL)
  assert_eq(s5a_f64_bits_at(mx64_n, 1), 0x7ff0000000000000UL)
}

///|
/// SIMD S6b: rounding（ceil/floor/trunc/nearest）の結果をヘルパへ通すと、
/// signaling NaN lane は quiet bit が立ち（NaN のまま）、非 NaN lane
/// （±0・±inf・有限値）は target 共通のビット結果のまま不変になる。
test "simd api: s6b rounding quiet signaling NaN and keep non-NaN bits" {
  // f32x4: [+sNaN, -sNaN, -0, +inf]。
  let in32 = @simd.i32x4_const(0x7fa00000, 0xffa00000, 0x80000000, 0x7f800000)
  let raws32 : Array[V128] = [
    @simd.f32x4_ceil(in32),
    @simd.f32x4_floor(in32),
    @simd.f32x4_trunc(in32),
    @simd.f32x4_nearest(in32),
  ]
  for raw in raws32 {
    let q = s6b_quiet_f32x4(raw)
    for i in 0..<2 {
      let bits = s5a_f32_bits_at(q, i)
      assert_true((bits & 0x7fffffffUL) > 0x7f800000UL)
      assert_true((bits & 0x00400000UL) != 0UL)
    }
    assert_eq(s5a_f32_bits_at(q, 2), 0x80000000UL)
    assert_eq(s5a_f32_bits_at(q, 3), 0x7f800000UL)
  }
  // 非 NaN 入力では core 結果のビットがヘルパで不変。
  let finite = @simd.i32x4_const(0x3fc00000, 0xbfc00000, 0x7f7fffff, 0x00000001)
  let raws_f : Array[V128] = [
    @simd.f32x4_ceil(finite),
    @simd.f32x4_floor(finite),
    @simd.f32x4_trunc(finite),
    @simd.f32x4_nearest(finite),
  ]
  for raw in raws_f {
    assert_true(s6b_quiet_f32x4(raw) == raw)
    for i in 0..<4 {
      assert_true(!((s5a_f32_bits_at(raw, i) & 0x7fffffffUL) > 0x7f800000UL))
    }
  }
  // f64x2: [+sNaN, -sNaN] と [-0, +inf]。
  let in64 = @simd.i64x2_const(0x7ff4000000000000, 0xfff4000000000000)
  let raws64 : Array[V128] = [
    @simd.f64x2_ceil(in64),
    @simd.f64x2_floor(in64),
    @simd.f64x2_trunc(in64),
    @simd.f64x2_nearest(in64),
  ]
  for raw in raws64 {
    let q = s6b_quiet_f64x2(raw)
    for i in 0..<2 {
      let bits = s5a_f64_bits_at(q, i)
      assert_true((bits & 0x7fffffffffffffffUL) > 0x7ff0000000000000UL)
      assert_true((bits & 0x0008000000000000UL) != 0UL)
    }
  }
  let finite64 = @simd.i64x2_const(0x8000000000000000, 0x7ff0000000000000)
  let raws64_f : Array[V128] = [
    @simd.f64x2_ceil(finite64),
    @simd.f64x2_floor(finite64),
    @simd.f64x2_trunc(finite64),
    @simd.f64x2_nearest(finite64),
  ]
  for raw in raws64_f {
    assert_true(s6b_quiet_f64x2(raw) == raw)
    for i in 0..<2 {
      assert_true(
        !((s5a_f64_bits_at(raw, i) & 0x7fffffffffffffffUL) >
        0x7ff0000000000000UL),
      )
    }
  }
}

///|
/// SIMD S6b: emitter が生成する pmin/pmax ヘルパ（`_w2m_pmin_f32x4` 等）と同じ
/// 比較 + bitselect。`pmin(a, b) = if b < a then b else a`、
/// `pmax(a, b) = if b > a then b else a`。NaN 比較は false なので a が選ばれ、
/// signaling NaN のビット（符号・payload）も quiet 化されず保持される。
fn s6b_pmin_f32x4(a : V128, b : V128) -> V128 {
  let m = @simd.f32x4_lt(b, a)
  @simd.v128_bitselect(b, a, m)
}

///|
/// SIMD S6b: 生成される `_w2m_pmax_f32x4` と同じ比較 + bitselect。
fn s6b_pmax_f32x4(a : V128, b : V128) -> V128 {
  let m = @simd.f32x4_gt(b, a)
  @simd.v128_bitselect(b, a, m)
}

///|
/// SIMD S6b: 生成される `_w2m_pmin_f64x2` と同じ比較 + bitselect。
fn s6b_pmin_f64x2(a : V128, b : V128) -> V128 {
  let m = @simd.f64x2_lt(b, a)
  @simd.v128_bitselect(b, a, m)
}

///|
/// SIMD S6b: 生成される `_w2m_pmax_f64x2` と同じ比較 + bitselect。
fn s6b_pmax_f64x2(a : V128, b : V128) -> V128 {
  let m = @simd.f64x2_gt(b, a)
  @simd.v128_bitselect(b, a, m)
}

///|
/// SIMD S6b: pmin/pmax ヘルパのビット意味を直接検査する。
/// - sNaN が第 1 オペランド: NaN 比較 false により a が選ばれ、sNaN ビットが
///   そのまま残る（符号・payload 保持、quiet 化しない）。
/// - sNaN が第 2 オペランド: 比較 false により a が選ばれる。
/// - qNaN: どちらの位置でも a が選ばれる（b が qNaN なら a）。
/// - ±0 の tie: 比較 false なので a の符号がそのまま残る。
/// - 通常値: `b < a` / `b > a` の真偽に従って b または a を選ぶ。
test "simd api: s6b pmin/pmax helper preserves sNaN bits and picks a on ties" {
  // f32x4: A=[+sNaN, 1.5, -sNaN payload1, -0]、B=[2.5, -sNaN, +sNaN payload2, +0]。
  let a = @simd.i32x4_const(0x7fa00000, 0x3fc00000, 0xffa00001, 0x80000000)
  let b = @simd.i32x4_const(0x40200000, 0xffa00000, 0x7fa00002, 0x00000000)
  let pmn = s6b_pmin_f32x4(a, b)
  let pmx = s6b_pmax_f32x4(a, b)
  // 全 lane で a が返る（NaN 比較 false / tie は a）。
  assert_true(pmn == a)
  assert_true(pmx == a)
  assert_eq(s5a_f32_bits_at(pmn, 0), 0x7fa00000UL)
  assert_eq(s5a_f32_bits_at(pmn, 1), 0x3fc00000UL)
  assert_eq(s5a_f32_bits_at(pmn, 2), 0xffa00001UL)
  assert_eq(s5a_f32_bits_at(pmn, 3), 0x80000000UL)

  // qNaN と通常値: A=[qNaN, 3.0, 1.5, -2.5]、B=[4.0, qNaN, -1.5, 2.5]。
  let qa = @simd.i32x4_const(0x7fc00001, 0x40400000, 0x3fc00000, 0xc0200000)
  let qb = @simd.i32x4_const(0x40800000, 0x7fc00002, 0xbfc00000, 0x40200000)
  let qmn = s6b_pmin_f32x4(qa, qb)
  let qmx = s6b_pmax_f32x4(qa, qb)
  // pmin: lane0 a=qNaN / lane1 b=qNaN → a、lane2 b<a → b、lane3 → a。
  assert_eq(s5a_f32_bits_at(qmn, 0), 0x7fc00001UL)
  assert_eq(s5a_f32_bits_at(qmn, 1), 0x40400000UL)
  assert_eq(s5a_f32_bits_at(qmn, 2), 0xbfc00000UL)
  assert_eq(s5a_f32_bits_at(qmn, 3), 0xc0200000UL)
  // pmax: lane0 a=qNaN / lane1 b=qNaN → a、lane2 → a、lane3 b>a → b。
  assert_eq(s5a_f32_bits_at(qmx, 0), 0x7fc00001UL)
  assert_eq(s5a_f32_bits_at(qmx, 1), 0x40400000UL)
  assert_eq(s5a_f32_bits_at(qmx, 2), 0x3fc00000UL)
  assert_eq(s5a_f32_bits_at(qmx, 3), 0x40200000UL)

  // ±0 の tie: a=+0/-0 の符号が pmin/pmax ともそのまま残る。
  let za = @simd.i32x4_const(0x00000000, 0x00000000, 0x80000000, 0x80000000)
  let zb = @simd.i32x4_const(0x80000000, 0x00000000, 0x00000000, 0x80000000)
  assert_true(s6b_pmin_f32x4(za, zb) == za)
  assert_true(s6b_pmax_f32x4(za, zb) == za)

  // f64x2: A=[+sNaN, -sNaN payload1]、B=[2.5, +sNaN payload2] → 両方 a。
  let a64 = @simd.i64x2_const(0x7ff4000000000000, 0xfff4000000000001)
  let b64 = @simd.i64x2_const(0x4004000000000000, 0x7ff4000000000002)
  let pmn64 = s6b_pmin_f64x2(a64, b64)
  let pmx64 = s6b_pmax_f64x2(a64, b64)
  assert_true(pmn64 == a64)
  assert_true(pmx64 == a64)
  assert_eq(s5a_f64_bits_at(pmn64, 0), 0x7ff4000000000000UL)
  assert_eq(s5a_f64_bits_at(pmn64, 1), 0xfff4000000000001UL)

  // f64x2: A=[1.5, -0]、B=[-sNaN, +0] → lane0 は a、lane1 は tie で a=-0。
  let a64b = @simd.i64x2_const(0x3ff8000000000000, 0x8000000000000000)
  let b64b = @simd.i64x2_const(0xfff4000000000000, 0x0000000000000000)
  assert_true(s6b_pmin_f64x2(a64b, b64b) == a64b)
  assert_true(s6b_pmax_f64x2(a64b, b64b) == a64b)

  // f64x2: qNaN と通常値。A=[qNaN, -2.5]、B=[4.0, 1.5]。
  let qa64 = @simd.i64x2_const(0x7ff8000000000001, 0xc004000000000000)
  let qb64 = @simd.i64x2_const(0x4010000000000000, 0x3ff8000000000000)
  let qmn64 = s6b_pmin_f64x2(qa64, qb64)
  let qmx64 = s6b_pmax_f64x2(qa64, qb64)
  assert_eq(s5a_f64_bits_at(qmn64, 0), 0x7ff8000000000001UL)
  assert_eq(s5a_f64_bits_at(qmn64, 1), 0xc004000000000000UL)
  assert_eq(s5a_f64_bits_at(qmx64, 0), 0x7ff8000000000001UL)
  assert_eq(s5a_f64_bits_at(qmx64, 1), 0x3ff8000000000000UL)
}

///|
/// SIMD S6b: neg は符号ビットの XOR で実装される（JS target の core simd neg は
/// signaling NaN を quiet 化するため）。sNaN の payload と quiet bit を保ったまま
/// 符号だけが反転することをビットで固定する。
test "simd s6b: neg bit semantics preserve signaling NaN payloads" {
  let sign32 = @simd.i32x4_const(0x80000000, 0x80000000, 0x80000000, 0x80000000)
  let v32 = @simd.i32x4_const(0x7fa00000, 0x80000000, 0x00000000, 0xbf800000)
  let r32 = @simd.v128_xor(v32, sign32)
  assert_eq(s5a_f32_bits_at(r32, 0), 0xffa00000UL)
  assert_eq(s5a_f32_bits_at(r32, 1), 0x00000000UL)
  assert_eq(s5a_f32_bits_at(r32, 2), 0x80000000UL)
  assert_eq(s5a_f32_bits_at(r32, 3), 0x3f800000UL)
  let sign64 = @simd.i64x2_const(0x8000000000000000, 0x8000000000000000)
  let v64 = @simd.i64x2_const(0x7ff4000000000001, 0x0000000000000000)
  let r64 = @simd.v128_xor(v64, sign64)
  assert_eq(s5a_f64_bits_at(r64, 0), 0xfff4000000000001UL)
  assert_eq(s5a_f64_bits_at(r64, 1), 0x8000000000000000UL)
}
