///|
/// SIMD S1 の IR 契約: `ConstLit::V128` / `BinOp::V128Xor` /
/// `OpKind::ExtractLane` / Builder / Verifier / dump。
///
/// V128 はリトルエンディアン 2 ワード（w0 = 先頭 8 バイト、w1 = 後半 8 バイト）で
/// ビット保持する。dump は 128bit 値を 32 桁 hex（w1 が上位）で表す。

///|
test "ssa simd: builder v128.const/xor/extract_lane dump golden" {
  let b = Builder::new([], [I32], [])
  b.const_v128(0x0123456789ABCDEFL, 0x0FEDCBA987654321L)
  // 全ビット 1 の下位ワード（負の Int64）もビット保持されること。
  b.const_v128(-1L, 0L)
  b.bin(V128Xor)
  b.extract_lane(I32x4, 3)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s1-golden")
  let expected = "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x0fedcba9876543210123456789abcdef : v128\n" +
    "  v1 = v128.const 0x0000000000000000ffffffffffffffff : v128\n" +
    "  v2 = v128.xor v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 3 v2 : i32\n" +
    "  yield v3\n"
  assert_eq(dump(f), expected)
}

///|
fn simd_determinism_func() -> Func raise BuildError {
  let b = Builder::new([], [I32], [])
  b.const_v128(0x0011223344556677L, -0x7766554433221101L)
  b.const_v128(0x0102030405060708L, 0x090A0B0C0D0E0F10L)
  b.bin(V128Xor)
  b.extract_lane(I32x4, 0)
  b.fallthrough()
  b.finish()
}

///|
test "ssa simd: dump は決定論的（同一構築で byte 一致）" {
  let build = simd_determinism_func
  let a = build()
  let c = build()
  expect_verify_ok(a, "simd-determinism")
  assert_eq(dump(a), dump(c))
  assert_true(dump(a).contains("v2 = v128.xor v0, v1 : v128"))
  assert_true(dump(a).contains("v3 = i32x4.extract_lane 0 v2 : i32"))
}

///|
test "ssa simd: verifier accepts hand-built const/xor/extract IR" {
  let f = t_func(
    [],
    [I32],
    [V128, V128, V128, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(V128(0x0807060504030201L, 0x100F0E0D0C0B0A09L), t_v(0))),
        t_op(1, Const(V128(0L, 0L), t_v(1))),
        t_op(2, Bin(V128Xor, t_v(0), t_v(1), t_v(2))),
        t_op(3, ExtractLane(I32x4, 1, t_v(2), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_ok(f, "simd-hand-built")
}

///|
test "ssa simd: verifier rejects xor with i32 operand (lhs)" {
  let f = t_func(
    [],
    [V128],
    [I32, V128, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(I32(1), t_v(0))),
        t_op(1, Const(V128(0L, 0L), t_v(1))),
        t_op(2, Bin(V128Xor, t_v(0), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-xor-i32-lhs")
}

///|
test "ssa simd: verifier rejects xor with i32 operand (rhs)" {
  let f = t_func(
    [],
    [V128],
    [V128, I32, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Const(I32(1), t_v(1))),
        t_op(2, Bin(V128Xor, t_v(0), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-xor-i32-rhs")
}

///|
test "ssa simd: verifier rejects xor with non-v128 result" {
  let f = t_func(
    [],
    [I32],
    [V128, V128, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Const(V128(0L, 0L), t_v(1))),
        t_op(2, Bin(V128Xor, t_v(0), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-xor-i32-result")
}

///|
test "ssa simd: verifier rejects extract_lane lane 4" {
  let f = t_func(
    [],
    [I32],
    [V128, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, ExtractLane(I32x4, 4, t_v(0), t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-extract-lane-4")
}

///|
test "ssa simd: verifier rejects extract_lane with negative lane" {
  let f = t_func(
    [],
    [I32],
    [V128, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, ExtractLane(I32x4, -1, t_v(0), t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-extract-lane-negative")
}

///|
test "ssa simd: verifier rejects extract_lane i32 input" {
  let f = t_func(
    [],
    [I32],
    [I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(7), t_v(0))),
        t_op(1, ExtractLane(I32x4, 0, t_v(0), t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-extract-i32-input")
}

///|
test "ssa simd: verifier rejects extract_lane v128 output" {
  let f = t_func(
    [],
    [V128],
    [V128, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, ExtractLane(I32x4, 0, t_v(0), t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-extract-v128-output")
}

///|
test "ssa simd: verifier rejects v128 const typed as i32" {
  let f = t_func(
    [],
    [I32],
    [I32],
    t_body([I32], [t_op(0, Const(V128(0L, 0L), t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-const-i32-out")
}

///|
test "ssa simd: builder rejects extract_lane lane 4" {
  let b = Builder::new([], [I32], [])
  b.const_v128(0L, 0L)
  expect_build_error(TypeMismatch, "simd-builder-lane-4", fn() raise BuildError {
    b.extract_lane(I32x4, 4)
  })
}

///|
test "ssa simd: builder rejects v128.xor on i32 operands" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i32(2)
  expect_build_error(TypeMismatch, "simd-builder-xor-i32", fn() raise BuildError {
    b.bin(V128Xor)
  })
}

///|
test "ssa simd: builder rejects extract_lane stack underflow" {
  let b = Builder::new([], [I32], [])
  expect_build_error(StackUnderflow, "simd-builder-underflow", fn() raise BuildError {
    b.extract_lane(I32x4, 0)
  })
}

///|
/// S1 では v128 の local は未対応（S2 で拡張）。Builder はゼロ初期化を
/// 合成できないため、黙って 0 を作らず E_SSA_BUILD_BAD_LOCAL で失敗する。
test "ssa simd: v128 local is unsupported and fails explicitly" {
  let mutable = Builder::new_with_mutable_locals([], [], [V128], [0])
  expect_build_error(BadLocal, "simd-v128-mutable-local", fn() raise BuildError {
    let _ = mutable.finish()
  })
  let immutable = Builder::new([], [I32], [V128])
  expect_build_error(BadLocal, "simd-v128-immutable-local", fn() raise BuildError {
    immutable.local_get(0)
  })
}
