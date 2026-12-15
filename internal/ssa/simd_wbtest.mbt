///|
/// SIMD S1/S2 の IR 契約: `ConstLit::V128` / `BinOp::V128Xor` /
/// `OpKind::ExtractLane`（S2 で 6 shape）/ S2 の replace/splat/bitmask/
/// all_true/any_true / Builder / Verifier / dump。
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
/// S2 仕様変更: S1 では v128 の local は未対応（BadLocal）だったが、S2 で
/// 解禁する。可変 local は関数入口のゼロ初期化 `ConstLit::V128(0, 0)`
/// （dump では `init` 行）、不変 local は最初の local.get で同ゼロ値を持つ。
test "ssa simd: v128 local is zero-initialized (S2)" {
  let mutable = Builder::new_with_mutable_locals([], [], [V128], [0])
  mutable.local_get(0)
  mutable.fallthrough()
  let f = mutable.finish()
  expect_verify_ok(f, "simd-v128-mutable-local")
  assert_eq(dump(f).contains("  init l0 -> v0 : v128\n"), true)

  let immutable = Builder::new([], [V128], [V128])
  immutable.local_get(0)
  immutable.fallthrough()
  let f2 = immutable.finish()
  expect_verify_ok(f2, "simd-v128-immutable-local")
  assert_eq(dump(f2).contains("  init l0 -> v0 : v128\n"), true)
}

// ---------------------------------------------------------------------------
// S2: 整数 lane 命令（extract/replace/splat/bitmask/all_true/any_true）。
// ---------------------------------------------------------------------------

///|
test "ssa simd: builder integer lane ops dump golden (S2)" {
  let b = Builder::new([V128, I32, I64], [I32], [])
  b.local_get(0) // v0: v128
  b.local_get(1) // v1: i32
  b.replace_lane(I8x16U, 3) // v3 = i8x16.replace_lane 3 v0, v1
  b.local_get(1)
  b.splat(I16x8U) // v4 = i16x8.splat v1
  b.local_get(0)
  b.extract_lane(I8x16S, 15) // v5 = i8x16.extract_lane_s 15 v0
  b.local_get(0)
  b.bitmask(I8x16U) // v6 = i8x16.bitmask v0
  b.local_get(0)
  b.all_true(I64x2) // v7 = i64x2.all_true v0
  b.local_get(0)
  b.any_true() // v8 = v128.any_true v0
  b.local_get(0)
  b.extract_lane(I64x2, 1) // v9 = i64x2.extract_lane 1 v0
  b.local_get(0)
  b.local_get(2)
  b.replace_lane(I64x2, 0) // v10 = i64x2.replace_lane 0 v0, v2
  b.local_get(1)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s2-lane-golden")
  let expected = "func params=[v128, i32, i64] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2: param : i64\n" +
    "  v3 = i8x16.replace_lane 3 v0, v1 : v128\n" +
    "  v4 = i16x8.splat v1 : v128\n" +
    "  v5 = i8x16.extract_lane_s 15 v0 : i32\n" +
    "  v6 = i8x16.bitmask v0 : i32\n" +
    "  v7 = i64x2.all_true v0 : i32\n" +
    "  v8 = v128.any_true v0 : i32\n" +
    "  v9 = i64x2.extract_lane 1 v0 : i64\n" +
    "  v10 = i64x2.replace_lane 0 v0, v2 : v128\n" +
    "  yield v1\n"
  assert_eq(dump(f), expected)
}

///|
/// S2 §A: v128 の引数・戻り・local（可変/不変）・select を IR で許可する。
test "ssa simd: v128 param/result/local/select golden (S2)" {
  let b = Builder::new_with_mutable_locals([I32, V128], [V128], [V128], [2])
  b.local_get(2) // v2（合成ゼロ初期化）
  b.local_get(1) // v1
  b.local_get(0) // v0（select の条件）
  b.select() // v3 = select v0, v2, v1（v128）
  b.local_set(2)
  b.local_get(2)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-v128-boundary")
  let expected = "func params=[i32, v128] results=[v128] locals=[v128]\n" +
    "  v0: param : i32\n" +
    "  v1: param : v128\n" +
    "  init l2 -> v2 : v128\n" +
    "  op pos=0 local.get l2 -> v2 : v128\n" +
    "  op pos=3 select v0, v2, v1 -> v3 : v128\n" +
    "  op pos=4 local.set l2 v3\n" +
    "  op pos=5 local.get l2 -> v3 : v128\n" +
    "  yield v3\n"
  assert_eq(dump(f), expected)
}

///|
test "ssa simd: verifier accepts hand-built S2 lane IR" {
  let f = t_func(
    [],
    [I32],
    [V128, I32, I64, V128, V128, I32, V128],
    t_body(
      [I32],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Const(I32(7), t_v(1))),
        t_op(2, Const(I64(9L), t_v(2))),
        t_op(3, ReplaceLane(I8x16U, 15, t_v(0), t_v(1), t_v(3))),
        t_op(4, Splat(I16x8U, t_v(1), t_v(4))),
        t_op(5, ExtractLane(I8x16S, 15, t_v(0), t_v(5))),
        t_op(6, ReplaceLane(I64x2, 1, t_v(0), t_v(2), t_v(6))),
      ],
      Yield([t_v(5)]),
    ),
  )
  expect_verify_ok(f, "simd-s2-hand-built")
}

///|
test "ssa simd: verifier rejects replace_lane lane 16 (i8x16)" {
  let f = t_func(
    [],
    [V128],
    [V128, I32, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Const(I32(1), t_v(1))),
        t_op(2, ReplaceLane(I8x16U, 16, t_v(0), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-s2-replace-lane-16")
}

///|
test "ssa simd: verifier rejects replace_lane i64 scalar for i8x16" {
  let f = t_func(
    [],
    [V128],
    [V128, I64, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Const(I64(1L), t_v(1))),
        t_op(2, ReplaceLane(I8x16U, 0, t_v(0), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-s2-replace-scalar-i64")
}

///|
test "ssa simd: verifier rejects splat i32 scalar for i64x2" {
  let f = t_func(
    [],
    [V128],
    [I32, V128],
    t_body(
      [V128],
      [t_op(0, Const(I32(1), t_v(0))), t_op(1, Splat(I64x2, t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "simd-s2-splat-i64x2-i32")
}

///|
test "ssa simd: verifier rejects bitmask/all_true/any_true output types" {
  // bitmask の出力は i32（v128 出力は型不一致）。
  let bitmask = t_func(
    [],
    [V128],
    [V128, V128],
    t_body(
      [V128],
      [
        t_op(0, Const(V128(0L, 0L), t_v(0))),
        t_op(1, Bitmask(I16x8U, t_v(0), t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(bitmask, TypeMismatch, "simd-s2-bitmask-v128-out")
  // all_true の入力は v128（i32 入力は型不一致）。
  let all_true = t_func(
    [],
    [I32],
    [I32, I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(1), t_v(0))), t_op(1, AllTrue(I8x16U, t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(all_true, TypeMismatch, "simd-s2-all-true-i32-in")
  // any_true の出力は i32（i64 出力は型不一致）。
  let any_true = t_func(
    [],
    [I64],
    [V128, I64],
    t_body(
      [I64],
      [t_op(0, Const(V128(0L, 0L), t_v(0))), t_op(1, AnyTrue(t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(any_true, TypeMismatch, "simd-s2-any-true-i64-out")
}

///|
test "ssa simd: builder rejects replace_lane lane 8 (i16x8)" {
  let b = Builder::new([], [V128], [])
  b.const_v128(0L, 0L)
  b.const_i32(1)
  expect_build_error(TypeMismatch, "simd-s2-builder-replace-lane-8", fn() raise BuildError {
    b.replace_lane(I16x8U, 8)
  })
}

///|
test "ssa simd: builder rejects splat scalar type mismatch (i64x2 with i32)" {
  let b = Builder::new([], [V128], [])
  b.const_i32(1)
  expect_build_error(TypeMismatch, "simd-s2-builder-splat-i64x2", fn() raise BuildError {
    b.splat(I64x2)
  })
}

// ---------------------------------------------------------------------------
// S3a: v128.load / v128.store（16B メモリ op。効果は Phase 7 と同じ）。
// ---------------------------------------------------------------------------

///|
fn simd_s3a_memarg(align : Int32, offset : Int32) -> MemArg {
  { align, offset, }
}

///|
/// S3a の kind 表: 幅 16・結果/値型 V128・wasm mnemonic。
test "ssa simd S3a: v128.load/store kind table" {
  assert_eq(V128Load.width(), 16)
  assert_eq(V128Load.result_type(), V128)
  assert_eq(V128Load.mnemonic(), "v128.load")
  assert_eq(V128Store.width(), 16)
  assert_eq(V128Store.value_type(), V128)
  assert_eq(V128Store.mnemonic(), "v128.store")
}

///|
/// Builder の型・dump golden: load は addr(i32) → v128、store は
/// addr(i32) + value(v128) → 出力なし。dump 行は Phase 7 と同じ memarg 表記。
test "ssa simd S3a: builder load/store dump golden" {
  let load = Builder::new([I32], [V128], [])
  load.local_get(0)
  let out = load.load(V128Load, simd_s3a_memarg(4, 4))
  assert_eq(out.index, 1)
  load.fallthrough()
  let lf = load.finish()
  assert_eq(lf.values[out.index], V128)
  expect_verify_ok(lf, "simd-s3a-load")
  assert_eq(
    dump(lf),
    "func params=[i32] results=[v128] locals=[]\n  v0: param : i32\n  v1 = v128.load offset=4 align=4 addr=v0 : v128\n  yield v1\n",
  )

  let store = Builder::new([I32, V128], [], [])
  store.local_get(0)
  store.local_get(1)
  store.store(V128Store, simd_s3a_memarg(4, 0))
  store.fallthrough()
  let sf = store.finish()
  expect_verify_ok(sf, "simd-s3a-store")
  assert_eq(
    dump(sf),
    "func params=[i32, v128] results=[] locals=[]\n  v0: param : i32\n  v1: param : v128\n  store v128.store value=v1 addr=v0 offset=0 align=4\n  yield\n",
  )
}

///|
/// 効果フラグ: S3a の load/store も Phase 7 と同じ（may_trap + read/write、
/// nan=false、orders_ops=true で pos 順序固定）。
test "ssa simd S3a: op_effect trap/read/write flags" {
  let load = op_effect(Load(V128Load, simd_s3a_memarg(4, 4), t_v(0), t_v(1)))
  assert_true(load.may_trap)
  assert_true(load.reads_memory)
  assert_true(!load.writes_memory)
  assert_true(!load.writes_local)
  assert_true(!load.calls)
  assert_true(!load.control)
  assert_true(!load.nan)
  assert_true(load.orders_ops())

  let store = op_effect(Store(V128Store, simd_s3a_memarg(4, 0), t_v(0), t_v(1)))
  assert_true(store.may_trap)
  assert_true(store.writes_memory)
  assert_true(!store.reads_memory)
  assert_true(!store.writes_local)
  assert_true(!store.calls)
  assert_true(!store.control)
  assert_true(!store.nan)
  assert_true(store.orders_ops())
}

///|
/// Verifier: v128.load の addr は i32、出力は V128（負例は TypeMismatch）。
test "ssa simd S3a: verifier rejects load address/output type mismatch" {
  let bad_addr = t_func(
    [I64],
    [V128],
    [I64, V128],
    t_body(
      [V128],
      [t_op(0, Load(V128Load, simd_s3a_memarg(4, 0), t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "simd-s3a-load-addr")
  let bad_out = t_func(
    [I32],
    [I64],
    [I32, I64],
    t_body(
      [I64],
      [t_op(0, Load(V128Load, simd_s3a_memarg(4, 0), t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(bad_out, TypeMismatch, "simd-s3a-load-out")
}

///|
/// Verifier: v128.store の val は V128、addr は i32（負例は TypeMismatch）。
test "ssa simd S3a: verifier rejects store address/value type mismatch" {
  let bad_value = t_func(
    [I32, I32],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(0, Store(V128Store, simd_s3a_memarg(4, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_value, TypeMismatch, "simd-s3a-store-value")
  let bad_addr = t_func(
    [I64, V128],
    [],
    [I64, V128],
    t_body(
      [],
      [t_op(0, Store(V128Store, simd_s3a_memarg(4, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "simd-s3a-store-addr")
}

///|
/// Builder の型規則: addr/value の型不一致とスタック不足。
test "ssa simd S3a: builder rejects wrong types and underflow" {
  let i64_addr = Builder::new([I64], [V128], [])
  i64_addr.local_get(0)
  expect_build_error(TypeMismatch, "simd-s3a-load-i64-addr", fn() raise BuildError {
    let _ = i64_addr.load(V128Load, simd_s3a_memarg(4, 0))
  })

  let i32_value = Builder::new([I32, I32], [], [])
  i32_value.local_get(0)
  i32_value.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3a-store-i32-value", fn() raise BuildError {
    i32_value.store(V128Store, simd_s3a_memarg(4, 0))
  })

  let empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s3a-load-underflow", fn() raise BuildError {
    let _ = empty.load(V128Load, simd_s3a_memarg(4, 0))
  })

  let empty_store = Builder::new([], [], [])
  expect_build_error(StackUnderflow, "simd-s3a-store-underflow", fn() raise BuildError {
    empty_store.store(V128Store, simd_s3a_memarg(4, 0))
  })
}

///|
/// dump 契約の例（plan §実装 3）を行単位で固定する:
/// `v2 = v128.load offset=4 align=4 addr=v0 : v128` /
/// `store v128.store value=v2 addr=v0 offset=0 align=4`。
test "ssa simd S3a: dump rows match the contract examples" {
  let load = Builder::new([I32, I32], [V128], [])
  // v1（第 2 引数）は未使用のまま。out を例の v2 に合わせる。
  load.local_get(0) // v0
  let _ = load.load(V128Load, simd_s3a_memarg(4, 4)) // v2
  load.fallthrough()
  let lf = load.finish()
  expect_verify_ok(lf, "simd-s3a-contract-load")
  assert_true(
    dump(lf).contains("v2 = v128.load offset=4 align=4 addr=v0 : v128"),
  )

  let store = Builder::new([I32, V128], [], [])
  store.local_get(0) // v0
  store.const_v128(0L, 0L) // v2（addr → value の Wasm スタック順）
  store.store(V128Store, simd_s3a_memarg(4, 0))
  store.fallthrough()
  let sf = store.finish()
  expect_verify_ok(sf, "simd-s3a-contract-store")
  assert_true(
    dump(sf).contains("store v128.store value=v2 addr=v0 offset=0 align=4"),
  )
}

// ---------------------------------------------------------------------------
// S3b: 残り 20 メモリ命令（widen 6 / splat 4 / zero 2 / lane load 4 / lane store 4）。
// ---------------------------------------------------------------------------

///|
/// S3b の LoadKind 12 種（widen/splat/zero）。幅・結果型・mnemonic の期待表。
fn simd_s3b_load_table() -> Array[(LoadKind, Int32, String)] {
  [
    (V128Load8x8S, 8, "v128.load8x8_s"),
    (V128Load8x8U, 8, "v128.load8x8_u"),
    (V128Load16x4S, 8, "v128.load16x4_s"),
    (V128Load16x4U, 8, "v128.load16x4_u"),
    (V128Load32x2S, 8, "v128.load32x2_s"),
    (V128Load32x2U, 8, "v128.load32x2_u"),
    (V128Load8Splat, 1, "v128.load8_splat"),
    (V128Load16Splat, 2, "v128.load16_splat"),
    (V128Load32Splat, 4, "v128.load32_splat"),
    (V128Load64Splat, 8, "v128.load64_splat"),
    (V128Load32Zero, 4, "v128.load32_zero"),
    (V128Load64Zero, 8, "v128.load64_zero"),
  ]
}

///|
/// S3b の LoadLaneKind 4 種（幅・lane 数・mnemonic）。
fn simd_s3b_load_lane_table() -> Array[(LoadLaneKind, Int32, Int32, String)] {
  [
    (V128Load8Lane, 1, 16, "v128.load8_lane"),
    (V128Load16Lane, 2, 8, "v128.load16_lane"),
    (V128Load32Lane, 4, 4, "v128.load32_lane"),
    (V128Load64Lane, 8, 2, "v128.load64_lane"),
  ]
}

///|
/// S3b の StoreLaneKind 4 種（幅・lane 数・mnemonic）。
fn simd_s3b_store_lane_table() -> Array[(StoreLaneKind, Int32, Int32, String)] {
  [
    (V128Store8Lane, 1, 16, "v128.store8_lane"),
    (V128Store16Lane, 2, 8, "v128.store16_lane"),
    (V128Store32Lane, 4, 4, "v128.store32_lane"),
    (V128Store64Lane, 8, 2, "v128.store64_lane"),
  ]
}

///|
/// S3b の LoadKind 12 種: 幅（widen は全て 8B・splat は 1/2/4/8B・zero は
/// 4/8B）、結果型は V128、mnemonic は仕様名（load16x4/load32x2 であって
/// load16x8/load32x4 ではない）。
test "ssa simd S3b: load kind table (widen/splat/zero 12)" {
  let table = simd_s3b_load_table()
  assert_eq(table.length(), 12)
  for pair in table {
    let (kind, width, mnemonic) = pair
    assert_eq(kind.width(), width)
    assert_eq(kind.result_type(), V128)
    assert_eq(kind.mnemonic(), mnemonic)
  }
  // widen load 6 種はすべて 8B 読み（16B の v128 へ拡張する）。
  for
    kind in [
      V128Load8x8S,
      V128Load8x8U,
      V128Load16x4S,
      V128Load16x4U,
      V128Load32x2S,
      V128Load32x2U,
    ] {
    assert_eq(kind.width(), 8)
  }
}

///|
/// S3b の lane kind 表: 幅 1/2/4/8、lane 数 16/8/4/2、結果/値型 V128、
/// mnemonic。LoadLaneKind と StoreLaneKind を独立表で照合する。
test "ssa simd S3b: lane load/store kind tables" {
  for pair in simd_s3b_load_lane_table() {
    let (kind, width, lane_count, mnemonic) = pair
    assert_eq(kind.width(), width)
    assert_eq(kind.lane_count(), lane_count)
    assert_eq(kind.result_type(), V128)
    assert_eq(kind.mnemonic(), mnemonic)
  }
  for pair in simd_s3b_store_lane_table() {
    let (kind, width, lane_count, mnemonic) = pair
    assert_eq(kind.width(), width)
    assert_eq(kind.lane_count(), lane_count)
    assert_eq(kind.value_type(), V128)
    assert_eq(kind.mnemonic(), mnemonic)
  }
}

///|
/// Builder: 12 種の LoadKind を `load_extend` / `load_splat` / `load_zero` で
/// 発行でき、Load(kind, memarg, addr, out) の形・型・dump 行が一致する。
test "ssa simd S3b: builder load_extend/splat/zero emit Load and verify" {
  for pair in simd_s3b_load_table() {
    let (kind, width, mnemonic) = pair
    let b = Builder::new([I32], [V128], [])
    b.local_get(0)
    let out = match kind {
      V128Load8x8S
      | V128Load8x8U
      | V128Load16x4S
      | V128Load16x4U
      | V128Load32x2S
      | V128Load32x2U => b.load_extend(kind, simd_s3a_memarg(3, 4))
      V128Load8Splat | V128Load16Splat | V128Load32Splat | V128Load64Splat =>
        b.load_splat(kind, simd_s3a_memarg(3, 4))
      V128Load32Zero | V128Load64Zero =>
        b.load_zero(kind, simd_s3a_memarg(3, 4))
      _ => abort("unexpected S3b load kind in table: \{mnemonic}")
    }
    assert_eq(out.index, 1)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      Load(got, got_ma, addr, got_out) => {
        assert_eq(got, kind)
        assert_eq(got.width(), width)
        assert_eq(got_ma, simd_s3a_memarg(3, 4))
        assert_eq(addr.index, 0)
        assert_eq(got_out.index, 1)
      }
      _ => abort("simd S3b load: expected Load op for \{mnemonic}")
    }
    assert_eq(f.values[1], V128)
    expect_verify_ok(f, "simd-s3b-load-\{mnemonic}")
    assert_true(
      dump(f).contains("v1 = \{mnemonic} offset=4 align=3 addr=v0 : v128"),
    )
  }
}

///|
/// Builder: lane load 4 種。スタック `[addr, vec]` を vec → addr の順に pop し、
/// `LoadLane(kind, memarg, lane, addr, vec, out)` を発行して v128 を push する。
/// lane は最大値（lane_count-1）が受理され、全 kind が Verifier を通る。
test "ssa simd S3b: builder load_lane emits LoadLane and verifies" {
  for pair in simd_s3b_load_lane_table() {
    let (kind, width, lane_count, mnemonic) = pair
    let b = Builder::new([I32, V128], [V128], [])
    b.local_get(0) // addr v0
    b.local_get(1) // vec v1
    let out = b.load_lane(kind, simd_s3a_memarg(1, 8), lane_count - 1)
    assert_eq(out.index, 2)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      LoadLane(got, got_ma, lane, addr, vec, got_out) => {
        assert_eq(got, kind)
        assert_eq(got.width(), width)
        assert_eq(got.lane_count(), lane_count)
        assert_eq(got_ma, simd_s3a_memarg(1, 8))
        assert_eq(lane, lane_count - 1)
        assert_eq(addr.index, 0)
        assert_eq(vec.index, 1)
        assert_eq(got_out.index, 2)
      }
      _ => abort("simd S3b load_lane: expected LoadLane op for \{mnemonic}")
    }
    assert_eq(f.values[2], V128)
    expect_verify_ok(f, "simd-s3b-load-lane-\{mnemonic}")
  }
}

///|
/// Builder: lane store 4 種。スタック `[addr, vec]` から vec → addr を pop し、
/// `StoreLane(kind, memarg, lane, addr, vec)` を出力なしで発行する。
test "ssa simd S3b: builder store_lane emits StoreLane and verifies" {
  for pair in simd_s3b_store_lane_table() {
    let (kind, width, lane_count, mnemonic) = pair
    let b = Builder::new([I32, V128], [], [])
    b.local_get(0) // addr v0
    b.local_get(1) // vec v1
    b.store_lane(kind, simd_s3a_memarg(0, 16), lane_count - 1)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      StoreLane(got, got_ma, lane, addr, vec) => {
        assert_eq(got, kind)
        assert_eq(got.width(), width)
        assert_eq(got.lane_count(), lane_count)
        assert_eq(got_ma, simd_s3a_memarg(0, 16))
        assert_eq(lane, lane_count - 1)
        assert_eq(addr.index, 0)
        assert_eq(vec.index, 1)
      }
      _ => abort("simd S3b store_lane: expected StoreLane op for \{mnemonic}")
    }
    assert_eq(f.values.length(), 2)
    expect_verify_ok(f, "simd-s3b-store-lane-\{mnemonic}")
  }
}

///|
/// dump 契約（plan §5）の例を完全一致で固定する:
/// - `v3 = v128.load8x8_s offset=0 align=3 addr=v0 : v128`
/// - `v4 = v128.load8_lane 3 offset=0 align=0 addr=v0, v2 : v128`
/// - `store v128.store8_lane 2 value=v2 addr=v0 offset=0 align=0`
test "ssa simd S3b: dump golden matches the contract examples" {
  let ext_b = Builder::new([I32, I64, I64], [V128], [])
  ext_b.local_get(0) // v0
  let _ = ext_b.load_extend(V128Load8x8S, simd_s3a_memarg(3, 0)) // v3
  ext_b.fallthrough()
  let ef = ext_b.finish()
  expect_verify_ok(ef, "simd-s3b-contract-extend")
  assert_true(
    dump(ef).contains("v3 = v128.load8x8_s offset=0 align=3 addr=v0 : v128"),
  )

  let ll_b = Builder::new([I32, I32, V128, V128], [V128], [])
  ll_b.local_get(0) // v0
  ll_b.local_get(2) // v2
  let out = ll_b.load_lane(V128Load8Lane, simd_s3a_memarg(0, 0), 3) // v4
  assert_eq(out.index, 4)
  ll_b.fallthrough()
  let lf = ll_b.finish()
  expect_verify_ok(lf, "simd-s3b-contract-lane-load")
  assert_eq(
    dump(lf),
    "func params=[i32, i32, v128, v128] results=[v128] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2: param : v128\n  v3: param : v128\n  v4 = v128.load8_lane 3 offset=0 align=0 addr=v0, v2 : v128\n  yield v4\n",
  )

  let ls_b = Builder::new([I32, I32, V128], [], [])
  ls_b.local_get(0) // v0
  ls_b.local_get(2) // v2
  ls_b.store_lane(V128Store8Lane, simd_s3a_memarg(0, 0), 2)
  ls_b.fallthrough()
  let sf = ls_b.finish()
  expect_verify_ok(sf, "simd-s3b-contract-lane-store")
  assert_eq(
    dump(sf),
    "func params=[i32, i32, v128] results=[] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2: param : v128\n  store v128.store8_lane 2 value=v2 addr=v0 offset=0 align=0\n  yield\n",
  )
}

///|
/// dump: memarg の offset は u32 ビット保持（-1 = 4294967295）で符号なし 10 進、
/// lane load/store の lane も 10 進。widen/splat/zero は既存 Load 行と同形式。
test "ssa simd S3b: dump prints u32 memarg and lane" {
  let b = Builder::new([I32, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  let _ = b.load_lane(V128Load64Lane, simd_s3a_memarg(3, -1), 1)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s3b-dump-u32")
  assert_true(
    dump(f).contains(
      "v2 = v128.load64_lane 1 offset=4294967295 align=3 addr=v0, v1 : v128",
    ),
  )

  let s = Builder::new([I32, V128], [], [])
  s.local_get(0)
  s.local_get(1)
  s.store_lane(V128Store64Lane, simd_s3a_memarg(3, -1), 0)
  s.fallthrough()
  let sf = s.finish()
  expect_verify_ok(sf, "simd-s3b-dump-store-u32")
  assert_true(
    dump(sf).contains(
      "store v128.store64_lane 0 value=v1 addr=v0 offset=4294967295 align=3",
    ),
  )
}

///|
/// 効果フラグ: S3b の 12 LoadKind は may_trap + reads_memory、LoadLane も同じ、
/// StoreLane は may_trap + writes_memory。nan=false、orders_ops=true。
test "ssa simd S3b: op_effect trap/read/write flags" {
  for pair in simd_s3b_load_table() {
    let (kind, _, _) = pair
    let e = op_effect(Load(kind, simd_s3a_memarg(3, 0), t_v(0), t_v(1)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.writes_local)
    assert_true(!e.calls)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(e.orders_ops())
  }
  for pair in simd_s3b_load_lane_table() {
    let (kind, _, _, _) = pair
    let e = op_effect(
      LoadLane(kind, simd_s3a_memarg(0, 0), 0, t_v(0), t_v(1), t_v(2)),
    )
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.writes_local)
    assert_true(!e.calls)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(e.orders_ops())
  }
  for pair in simd_s3b_store_lane_table() {
    let (kind, _, _, _) = pair
    let e = op_effect(StoreLane(kind, simd_s3a_memarg(0, 0), 0, t_v(0), t_v(1)))
    assert_true(e.may_trap)
    assert_true(e.writes_memory)
    assert_true(!e.reads_memory)
    assert_true(!e.writes_local)
    assert_true(!e.calls)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(e.orders_ops())
  }
}

///|
/// Builder の負例: 群違いの LoadKind、lane 範囲外、addr/vec の型不一致、
/// スタック不足。すべて E_SSA_BUILD_TYPE_MISMATCH / E_SSA_BUILD_STACK_UNDERFLOW。
test "ssa simd S3b: builder rejects wrong kind group, lane range, types and underflow" {
  let empty = Builder::new([], [], [])
  expect_build_error(TypeMismatch, "simd-s3b-load-extend-wrong-kind", fn() raise BuildError {
    let _ = empty.load_extend(V128Load, simd_s3a_memarg(0, 0))
  })
  expect_build_error(TypeMismatch, "simd-s3b-load-splat-wrong-kind", fn() raise BuildError {
    let _ = empty.load_splat(V128Load8x8S, simd_s3a_memarg(0, 0))
  })
  expect_build_error(TypeMismatch, "simd-s3b-load-zero-wrong-kind", fn() raise BuildError {
    let _ = empty.load_zero(V128Load8Splat, simd_s3a_memarg(0, 0))
  })

  let lane_load = Builder::new([I32, V128], [V128], [])
  lane_load.local_get(0)
  lane_load.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3b-load-lane-range-16", fn() raise BuildError {
    let _ = lane_load.load_lane(V128Load8Lane, simd_s3a_memarg(0, 0), 16)
  })
  expect_build_error(TypeMismatch, "simd-s3b-load-lane-range-neg", fn() raise BuildError {
    let _ = lane_load.load_lane(V128Load64Lane, simd_s3a_memarg(0, 0), -1)
  })

  let lane_store = Builder::new([I32, V128], [], [])
  lane_store.local_get(0)
  lane_store.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3b-store-lane-range-8", fn() raise BuildError {
    lane_store.store_lane(V128Store16Lane, simd_s3a_memarg(0, 0), 8)
  })
  expect_build_error(TypeMismatch, "simd-s3b-store-lane-range-2", fn() raise BuildError {
    lane_store.store_lane(V128Store64Lane, simd_s3a_memarg(0, 0), 2)
  })

  let i64_addr = Builder::new([I64, V128], [V128], [])
  i64_addr.local_get(0)
  i64_addr.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3b-load-lane-i64-addr", fn() raise BuildError {
    let _ = i64_addr.load_lane(V128Load8Lane, simd_s3a_memarg(0, 0), 0)
  })

  let i32_vec = Builder::new([I32, I32], [V128], [])
  i32_vec.local_get(0)
  i32_vec.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3b-load-lane-i32-vec", fn() raise BuildError {
    let _ = i32_vec.load_lane(V128Load8Lane, simd_s3a_memarg(0, 0), 0)
  })

  let i32_val = Builder::new([I32, I32], [], [])
  i32_val.local_get(0)
  i32_val.local_get(1)
  expect_build_error(TypeMismatch, "simd-s3b-store-lane-i32-vec", fn() raise BuildError {
    i32_val.store_lane(V128Store8Lane, simd_s3a_memarg(0, 0), 0)
  })

  let underflow_load = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s3b-load-lane-underflow-load", fn() raise BuildError {
    let _ = underflow_load.load_lane(V128Load8Lane, simd_s3a_memarg(0, 0), 0)
  })
  let underflow_store = Builder::new([], [], [])
  expect_build_error(StackUnderflow, "simd-s3b-store-lane-underflow-store", fn() raise BuildError {
    underflow_store.store_lane(V128Store8Lane, simd_s3a_memarg(0, 0), 0)
  })
}

///|
/// Verifier: LoadLane の lane 範囲（負/上限外）、addr=i64、vec=i32、out=i32 を
/// 拒否し、エラーメッセージに mnemonic と範囲が入る。
test "ssa simd S3b: verifier rejects load_lane lane range and operand/output types" {
  let ma = simd_s3a_memarg(0, 0)
  let lane16 = t_func(
    [I32, V128],
    [V128],
    [I32, V128, V128],
    t_body(
      [V128],
      [t_op(0, LoadLane(V128Load8Lane, ma, 16, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let errors = verify(lane16)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(
    errors[0].message.contains("v128.load8_lane lane 16 out of range 0..15"),
  )

  let lane_neg = t_func(
    [I32, V128],
    [V128],
    [I32, V128, V128],
    t_body(
      [V128],
      [t_op(0, LoadLane(V128Load64Lane, ma, -1, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(lane_neg, TypeMismatch, "simd-s3b-v-load-lane-neg")

  let bad_addr = t_func(
    [I64, V128],
    [V128],
    [I64, V128, V128],
    t_body(
      [V128],
      [t_op(0, LoadLane(V128Load16Lane, ma, 0, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "simd-s3b-v-load-lane-addr")

  let bad_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, LoadLane(V128Load32Lane, ma, 0, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(bad_vec, TypeMismatch, "simd-s3b-v-load-lane-vec")

  let bad_out = t_func(
    [I32, V128],
    [V128],
    [I32, V128, I32],
    t_body(
      [V128],
      [t_op(0, LoadLane(V128Load16Lane, ma, 0, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(bad_out, TypeMismatch, "simd-s3b-v-load-lane-out")
}

///|
/// Verifier: StoreLane の lane 範囲、addr=i64、vec=i32 を拒否する。
test "ssa simd S3b: verifier rejects store_lane lane range and operand types" {
  let ma = simd_s3a_memarg(0, 0)
  let lane8 = t_func(
    [I32, V128],
    [],
    [I32, V128],
    t_body(
      [],
      [t_op(0, StoreLane(V128Store8Lane, ma, 16, t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  let errors = verify(lane8)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(
    errors[0].message.contains("v128.store8_lane lane 16 out of range 0..15"),
  )

  let lane_neg = t_func(
    [I32, V128],
    [],
    [I32, V128],
    t_body(
      [],
      [t_op(0, StoreLane(V128Store32Lane, ma, -1, t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(lane_neg, TypeMismatch, "simd-s3b-v-store-lane-neg")

  let bad_addr = t_func(
    [I64, V128],
    [],
    [I64, V128],
    t_body(
      [],
      [t_op(0, StoreLane(V128Store16Lane, ma, 0, t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "simd-s3b-v-store-lane-addr")

  let bad_vec = t_func(
    [I32, I32],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(0, StoreLane(V128Store64Lane, ma, 0, t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_vec, TypeMismatch, "simd-s3b-v-store-lane-vec")
}

///|
/// 効果順序: lane load/store も may_trap なので pos 逆転は E_SSA_EFFECT_ORDER。
test "ssa simd S3b: verifier rejects reversed load_lane/store_lane pos order" {
  let f = t_func(
    [I32, V128],
    [],
    [I32, V128, V128],
    t_body(
      [],
      [
        t_op(
          2,
          LoadLane(
            V128Load8Lane,
            simd_s3a_memarg(0, 0),
            0,
            t_v(0),
            t_v(1),
            t_v(2),
          ),
        ),
        t_op(
          1,
          StoreLane(V128Store8Lane, simd_s3a_memarg(0, 0), 0, t_v(0), t_v(1)),
        ),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "simd-s3b-v-reversed-order")
}

// ---------------------------------------------------------------------------
// SIMD S4a: v128 論理・bitselect・shuffle/swizzle（7 命令）。
// ---------------------------------------------------------------------------

///|
/// S4a の shuffle テスト用 lane 列（境界 0/31 を含む 16 要素）。
fn simd_s4a_lanes() -> Array[Int32] {
  let lanes : Array[Int32] = [
    0, 31, 15, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
  ]
  lanes
}

///|
test "ssa simd S4a: builder logical/bitselect/shuffle/swizzle dump golden" {
  let b = Builder::new([V128, V128, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(V128And)
  b.local_get(2)
  b.bin(V128Or)
  b.local_get(0)
  b.local_get(1)
  b.bin(V128AndNot)
  b.local_get(0)
  b.local_get(1)
  b.bin(I8x16Swizzle)
  b.local_get(2)
  b.un(V128Not)
  b.local_get(0)
  b.local_get(1)
  b.local_get(2)
  b.bitselect()
  b.local_get(0)
  b.local_get(2)
  b.shuffle(simd_s4a_lanes())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4a-golden")
  let expected = "func params=[v128, v128, v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2: param : v128\n" +
    "  v3 = v128.and v0, v1 : v128\n" +
    "  v4 = v128.or v3, v2 : v128\n" +
    "  v5 = v128.andnot v0, v1 : v128\n" +
    "  v6 = i8x16.swizzle v0, v1 : v128\n" +
    "  v7 = v128.not v2 : v128\n" +
    "  v8 = v128.bitselect v0, v1, v2 : v128\n" +
    "  v9 = i8x16.shuffle [0, 31, 15, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12] v0, v2 : v128\n" +
    "  yield v9\n"
  assert_eq(dump(f), expected)
}

///|
test "ssa simd S4a: builder rejects bad lane, length, operand types and underflow" {
  let lanes = simd_s4a_lanes()

  let i32_bin = Builder::new([I32, I32], [V128], [])
  i32_bin.local_get(0)
  i32_bin.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-bin-i32", fn() raise BuildError {
    i32_bin.bin(V128And)
  })

  let i32_un = Builder::new([I32], [V128], [])
  i32_un.local_get(0)
  expect_build_error(TypeMismatch, "simd-s4a-un-i32", fn() raise BuildError {
    i32_un.un(V128Not)
  })

  let bitselect_i32 = Builder::new([V128, V128, I32], [V128], [])
  bitselect_i32.local_get(0)
  bitselect_i32.local_get(1)
  bitselect_i32.local_get(2)
  expect_build_error(TypeMismatch, "simd-s4a-bitselect-mask-i32", fn() raise BuildError {
    bitselect_i32.bitselect()
  })

  let shuffle_underflow = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4a-shuffle-underflow", fn() raise BuildError {
    shuffle_underflow.shuffle(lanes)
  })

  let short : Array[Int32] = []
  for i = 0; i < 15; i = i + 1 {
    short.push(i)
  }
  let shuffle_short = Builder::new([V128, V128], [V128], [])
  shuffle_short.local_get(0)
  shuffle_short.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-shuffle-short", fn() raise BuildError {
    shuffle_short.shuffle(short)
  })

  let long : Array[Int32] = []
  for i = 0; i < 17; i = i + 1 {
    long.push(0)
  }
  let shuffle_long = Builder::new([V128, V128], [V128], [])
  shuffle_long.local_get(0)
  shuffle_long.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-shuffle-long", fn() raise BuildError {
    shuffle_long.shuffle(long)
  })

  let lane32 = lanes.copy()
  lane32[0] = 32
  let shuffle_32 = Builder::new([V128, V128], [V128], [])
  shuffle_32.local_get(0)
  shuffle_32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-shuffle-lane-32", fn() raise BuildError {
    shuffle_32.shuffle(lane32)
  })

  let lane_neg = lanes.copy()
  lane_neg[5] = -1
  let shuffle_neg = Builder::new([V128, V128], [V128], [])
  shuffle_neg.local_get(0)
  shuffle_neg.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-shuffle-lane-neg", fn() raise BuildError {
    shuffle_neg.shuffle(lane_neg)
  })

  let shuffle_i32 = Builder::new([I32, V128], [V128], [])
  shuffle_i32.local_get(0)
  shuffle_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4a-shuffle-a-i32", fn() raise BuildError {
    shuffle_i32.shuffle(lanes)
  })
}

///|
test "ssa simd S4a: verifier rejects logical/bin/un operand and result type mismatches" {
  let bins : Array[BinOp] = [V128And, V128AndNot, V128Or, I8x16Swizzle]
  for i, op in bins {
    // lhs が i32。
    let bad_lhs = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_lhs, TypeMismatch, "simd-s4a-bin-lhs-\{i}")
    // 結果が i32。
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body([I32], [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4a-bin-out-\{i}")
  }

  let bad_not_input = t_func(
    [I32],
    [V128],
    [I32, V128],
    t_body([V128], [t_op(0, Un(V128Not, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(bad_not_input, TypeMismatch, "simd-s4a-not-i32")

  let bad_not_out = t_func(
    [V128],
    [I32],
    [V128, I32],
    t_body([I32], [t_op(0, Un(V128Not, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(bad_not_out, TypeMismatch, "simd-s4a-not-out-i32")
}

///|
test "ssa simd S4a: verifier rejects bitselect/shuffle type and lane violations" {
  let lanes = simd_s4a_lanes()

  let bad_a = t_func(
    [I32, V128, V128],
    [V128],
    [I32, V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3)))],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(bad_a, TypeMismatch, "simd-s4a-bitselect-a-i32")
  let bad_b = t_func(
    [V128, I32, V128],
    [V128],
    [V128, I32, V128, V128],
    t_body(
      [V128],
      [t_op(0, V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3)))],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(bad_b, TypeMismatch, "simd-s4a-bitselect-b-i32")
  let bad_mask = t_func(
    [V128, V128, I32],
    [V128],
    [V128, V128, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3)))],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(
    bad_mask,
    TypeMismatch,
    "simd-s4a-bitselect-mask-i32",
  )
  let bad_bs_out = t_func(
    [V128, V128, V128],
    [I32],
    [V128, V128, V128, I32],
    t_body(
      [I32],
      [t_op(0, V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3)))],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(
    bad_bs_out,
    TypeMismatch,
    "simd-s4a-bitselect-out-i32",
  )

  let bad_shuffle_a = t_func(
    [I32, V128],
    [V128],
    [I32, V128, V128],
    t_body(
      [V128],
      [t_op(0, I8x16Shuffle(lanes, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(
    bad_shuffle_a,
    TypeMismatch,
    "simd-s4a-shuffle-a-i32",
  )
  let bad_shuffle_b = t_func(
    [V128, I32],
    [V128],
    [V128, I32, V128],
    t_body(
      [V128],
      [t_op(0, I8x16Shuffle(lanes, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(
    bad_shuffle_b,
    TypeMismatch,
    "simd-s4a-shuffle-b-i32",
  )

  let lane32 = lanes.copy()
  lane32[0] = 32
  let bad_shuffle_32 = t_func(
    [V128, V128],
    [V128],
    [V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, I8x16Shuffle(lane32, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let errors = verify(bad_shuffle_32)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(
    errors[0].message.contains(
      "i8x16.shuffle lane 32 at index 0 out of range 0..31",
    ),
  )

  let lane_neg = lanes.copy()
  lane_neg[15] = -1
  let bad_shuffle_neg = t_func(
    [V128, V128],
    [V128],
    [V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, I8x16Shuffle(lane_neg, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(
    bad_shuffle_neg,
    TypeMismatch,
    "simd-s4a-shuffle-lane-neg",
  )

  let short : Array[Int32] = []
  for i = 0; i < 15; i = i + 1 {
    short.push(i)
  }
  let bad_shuffle_short = t_func(
    [V128, V128],
    [V128],
    [V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, I8x16Shuffle(short, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(
    bad_shuffle_short,
    TypeMismatch,
    "simd-s4a-shuffle-short",
  )
}

///|
test "ssa simd S4a: op_effect is pure and movable for logical/bitselect/shuffle/swizzle" {
  let bins : Array[BinOp] = [V128And, V128AndNot, V128Or, I8x16Swizzle]
  for op in bins {
    assert_true(!op.may_trap())
    let e = op_effect(Bin(op, t_v(0), t_v(1), t_v(2)))
    assert_true(!e.may_trap)
    assert_true(!e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.writes_local)
    assert_true(!e.reads_global)
    assert_true(!e.writes_global)
    assert_true(!e.reads_table)
    assert_true(!e.writes_table)
    assert_true(!e.calls)
    assert_true(!e.host_reentry)
    assert_true(!e.sync)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(!e.orders_ops())
  }

  assert_true(!V128Not.may_trap())
  let not_eff = op_effect(Un(V128Not, t_v(0), t_v(1)))
  assert_true(!not_eff.may_trap)
  assert_true(!not_eff.reads_memory)
  assert_true(!not_eff.writes_memory)
  assert_true(!not_eff.writes_local)
  assert_true(!not_eff.calls)
  assert_true(!not_eff.control)
  assert_true(!not_eff.nan)
  assert_true(!not_eff.orders_ops())

  let ops : Array[OpKind] = [
    V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3)),
    I8x16Shuffle(simd_s4a_lanes(), t_v(0), t_v(1), t_v(3)),
  ]
  for kind in ops {
    let e = op_effect(kind)
    assert_true(!e.may_trap)
    assert_true(!e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.writes_local)
    assert_true(!e.reads_global)
    assert_true(!e.writes_global)
    assert_true(!e.reads_table)
    assert_true(!e.writes_table)
    assert_true(!e.calls)
    assert_true(!e.host_reentry)
    assert_true(!e.sync)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(!e.orders_ops())
  }
}

///|
/// 純粋 op（may_trap=false、副作用なし）は movable。子領域内の S4a の 7 命令
/// （pos=1..7）は、親の制御 op（Block, pos=9）の後でも効果順序違反にならない
/// （領域内の pos 単調性は 1..7 で満たす）。7 命令のいずれかが orders_ops なら
/// E_SSA_EFFECT_ORDER になる。
test "ssa simd S4a: verifier treats logical/bitselect/shuffle as pure movable across regions" {
  let lanes = simd_s4a_lanes()
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [
      t_op(1, Bin(V128And, t_v(0), t_v(1), t_v(3))),
      t_op(2, Bin(V128Or, t_v(0), t_v(1), t_v(4))),
      t_op(3, Bin(V128AndNot, t_v(0), t_v(1), t_v(5))),
      t_op(4, Bin(I8x16Swizzle, t_v(0), t_v(1), t_v(6))),
      t_op(5, Un(V128Not, t_v(2), t_v(7))),
      t_op(6, V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(8))),
      t_op(7, I8x16Shuffle(lanes, t_v(0), t_v(6), t_v(9))),
    ],
    Yield([]),
  )
  let f = t_func(
    [V128, V128, V128],
    [],
    [V128, V128, V128, V128, V128, V128, V128, V128, V128, V128],
    t_body([], [t_op(9, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4a-pure-movable")
}

///|
/// S4b の 17 命令（i8x16 単項 3・shift 3・二項 11）の期待 dump を小関数で
/// 明示する。stack 順 [vec, i32] は dump の `v3 = i8x16.shl v0, v2` で固定する。
test "ssa simd S4b: builder i8x16 arithmetic/shift dump golden" {
  let b = Builder::new([V128, V128, I32], [V128], [])
  b.local_get(0)
  b.un(I8x16Abs)
  b.local_get(0)
  b.un(I8x16Neg)
  b.local_get(0)
  b.un(I8x16Popcnt)
  b.local_get(0)
  b.local_get(2)
  b.v128_shift(Shl)
  b.local_get(0)
  b.local_get(2)
  b.v128_shift(ShrS)
  b.local_get(0)
  b.local_get(2)
  b.v128_shift(ShrU)
  let bins : Array[BinOp] = [
    I8x16Add,
    I8x16AddSatS,
    I8x16AddSatU,
    I8x16Sub,
    I8x16SubSatS,
    I8x16SubSatU,
    I8x16MinS,
    I8x16MinU,
    I8x16MaxS,
    I8x16MaxU,
    I8x16AvgrU,
  ]
  for op in bins {
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
  }
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4b-golden")
  let expected = "func params=[v128, v128, i32] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2: param : i32\n" +
    "  v3 = i8x16.abs v0 : v128\n" +
    "  v4 = i8x16.neg v0 : v128\n" +
    "  v5 = i8x16.popcnt v0 : v128\n" +
    "  v6 = i8x16.shl v0, v2 : v128\n" +
    "  v7 = i8x16.shr_s v0, v2 : v128\n" +
    "  v8 = i8x16.shr_u v0, v2 : v128\n" +
    "  v9 = i8x16.add v0, v1 : v128\n" +
    "  v10 = i8x16.add_sat_s v0, v1 : v128\n" +
    "  v11 = i8x16.add_sat_u v0, v1 : v128\n" +
    "  v12 = i8x16.sub v0, v1 : v128\n" +
    "  v13 = i8x16.sub_sat_s v0, v1 : v128\n" +
    "  v14 = i8x16.sub_sat_u v0, v1 : v128\n" +
    "  v15 = i8x16.min_s v0, v1 : v128\n" +
    "  v16 = i8x16.min_u v0, v1 : v128\n" +
    "  v17 = i8x16.max_s v0, v1 : v128\n" +
    "  v18 = i8x16.max_u v0, v1 : v128\n" +
    "  v19 = i8x16.avgr_u v0, v1 : v128\n" +
    "  yield v19\n"
  assert_eq(dump(f), expected)
}

///|
test "ssa simd S4b: dump rows match the contract examples" {
  let b = Builder::new([V128, V128, I32], [V128], [])
  b.local_get(0)
  b.un(I8x16Abs)
  b.local_get(0)
  b.local_get(1)
  b.bin(I8x16Add)
  b.local_get(0)
  b.local_get(2)
  b.v128_shift(Shl)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4b-contract-rows")
  let d = dump(f)
  assert_true(d.contains("v3 = i8x16.abs v0 : v128\n"))
  assert_true(d.contains("v4 = i8x16.add v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i8x16.shl v0, v2 : v128\n"))
}

///|
test "ssa simd S4b: builder rejects i8x16 operand type mismatches and underflow" {
  let un_i32 = Builder::new([I32], [V128], [])
  un_i32.local_get(0)
  expect_build_error(TypeMismatch, "simd-s4b-un-i32", fn() raise BuildError {
    un_i32.un(I8x16Abs)
  })

  let bin_i32 = Builder::new([I32, V128], [V128], [])
  bin_i32.local_get(0)
  bin_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4b-bin-i32", fn() raise BuildError {
    bin_i32.bin(I8x16Add)
  })

  // スタックは [vec(v128), shift(i32)]。vec が i32 なら vec の型検査で落ちる。
  let shift_vec_i32 = Builder::new([I32, I32], [V128], [])
  shift_vec_i32.local_get(0)
  shift_vec_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4b-shift-vec-i32", fn() raise BuildError {
    shift_vec_i32.v128_shift(Shl)
  })

  // shift が v128 なら shift の型検査で落ちる。
  let shift_count_v128 = Builder::new([V128, V128], [V128], [])
  shift_count_v128.local_get(0)
  shift_count_v128.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4b-shift-count-v128", fn() raise BuildError {
    shift_count_v128.v128_shift(ShrS)
  })

  let underflow = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4b-shift-underflow", fn() raise BuildError {
    underflow.v128_shift(ShrU)
  })

  // shift のみ（vec 欠落）もスタック不足。
  let one = Builder::new([I32], [V128], [])
  one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4b-shift-one", fn() raise BuildError {
    one.v128_shift(Shl)
  })
}

///|
test "ssa simd S4b: verifier rejects i8x16 bin/un operand and result type mismatches" {
  let bins : Array[BinOp] = [
    I8x16Add,
    I8x16AddSatS,
    I8x16AddSatU,
    I8x16Sub,
    I8x16SubSatS,
    I8x16SubSatU,
    I8x16MinS,
    I8x16MinU,
    I8x16MaxS,
    I8x16MaxU,
    I8x16AvgrU,
  ]
  for i, op in bins {
    let bad_lhs = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_lhs, TypeMismatch, "simd-s4b-bin-lhs-\{i}")
    let bad_rhs = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_rhs, TypeMismatch, "simd-s4b-bin-rhs-\{i}")
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body([I32], [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4b-bin-out-\{i}")
  }

  let uns : Array[UnOp] = [I8x16Abs, I8x16Neg, I8x16Popcnt]
  for i, op in uns {
    let bad_in = t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body([V128], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_in, TypeMismatch, "simd-s4b-un-in-\{i}")
    let bad_out = t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body([I32], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4b-un-out-\{i}")
  }
}

///|
test "ssa simd S4b: verifier rejects v128 shift operand and result type mismatches" {
  // vec が i32。
  let bad_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I8x16, Shl, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let vec_errors = verify(bad_vec)
  assert_true(vec_errors.length() > 0)
  assert_eq(vec_errors[0].code, TypeMismatch)
  assert_true(
    vec_errors[0].message.contains(
      "i8x16.shl vec: value 0 has type i32, expected v128",
    ),
  )

  // shift が v128。
  let bad_shift = t_func(
    [V128, V128],
    [V128],
    [V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I8x16, ShrS, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let shift_errors = verify(bad_shift)
  assert_true(shift_errors.length() > 0)
  assert_eq(shift_errors[0].code, TypeMismatch)
  assert_true(
    shift_errors[0].message.contains(
      "i8x16.shr_s shift: value 1 has type v128, expected i32",
    ),
  )

  // 出力が i32。
  let bad_out = t_func(
    [V128, I32],
    [I32],
    [V128, I32, I32],
    t_body(
      [I32],
      [t_op(0, V128Shift(I8x16, ShrU, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let out_errors = verify(bad_out)
  assert_true(out_errors.length() > 0)
  assert_eq(out_errors[0].code, TypeMismatch)
  assert_true(
    out_errors[0].message.contains(
      "i8x16.shr_u: output value 2 has type i32, expected v128",
    ),
  )
}

///|
fn simd_s4b_expect_pure(e : Effect) -> Unit raise {
  assert_true(!e.may_trap)
  assert_true(!e.reads_memory)
  assert_true(!e.writes_memory)
  assert_true(!e.writes_local)
  assert_true(!e.reads_global)
  assert_true(!e.writes_global)
  assert_true(!e.reads_table)
  assert_true(!e.writes_table)
  assert_true(!e.calls)
  assert_true(!e.host_reentry)
  assert_true(!e.sync)
  assert_true(!e.control)
  assert_true(!e.nan)
  assert_true(!e.orders_ops())
}

///|
test "ssa simd S4b: op_effect is pure and movable for i8x16 arithmetic and shift" {
  let bins : Array[BinOp] = [
    I8x16Add,
    I8x16AddSatS,
    I8x16AddSatU,
    I8x16Sub,
    I8x16SubSatS,
    I8x16SubSatU,
    I8x16MinS,
    I8x16MinU,
    I8x16MaxS,
    I8x16MaxU,
    I8x16AvgrU,
  ]
  for op in bins {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Bin(op, t_v(0), t_v(1), t_v(2))))
  }
  let uns : Array[UnOp] = [I8x16Abs, I8x16Neg, I8x16Popcnt]
  for op in uns {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Un(op, t_v(0), t_v(1))))
  }
  let shifts : Array[ShiftKind] = [Shl, ShrS, ShrU]
  for kind in shifts {
    simd_s4b_expect_pure(
      op_effect(V128Shift(I8x16, kind, t_v(2), t_v(0), t_v(3))),
    )
  }
}

///|
/// 純粋 op は movable。子領域内の S4b 17 命令（pos=1..17）は親の制御 op
/// （Block, pos=18）の後でも効果順序違反にならない。いずれかが orders_ops
/// なら E_SSA_EFFECT_ORDER になる。
test "ssa simd S4b: verifier treats i8x16 arithmetic and shift as pure movable across regions" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [
      t_op(1, Un(I8x16Abs, t_v(0), t_v(3))),
      t_op(2, Un(I8x16Neg, t_v(0), t_v(4))),
      t_op(3, Un(I8x16Popcnt, t_v(0), t_v(5))),
      t_op(4, V128Shift(I8x16, Shl, t_v(2), t_v(0), t_v(6))),
      t_op(5, V128Shift(I8x16, ShrS, t_v(2), t_v(0), t_v(7))),
      t_op(6, V128Shift(I8x16, ShrU, t_v(2), t_v(0), t_v(8))),
      t_op(7, Bin(I8x16Add, t_v(0), t_v(1), t_v(9))),
      t_op(8, Bin(I8x16AddSatS, t_v(0), t_v(1), t_v(10))),
      t_op(9, Bin(I8x16AddSatU, t_v(0), t_v(1), t_v(11))),
      t_op(10, Bin(I8x16Sub, t_v(0), t_v(1), t_v(12))),
      t_op(11, Bin(I8x16SubSatS, t_v(0), t_v(1), t_v(13))),
      t_op(12, Bin(I8x16SubSatU, t_v(0), t_v(1), t_v(14))),
      t_op(13, Bin(I8x16MinS, t_v(0), t_v(1), t_v(15))),
      t_op(14, Bin(I8x16MinU, t_v(0), t_v(1), t_v(16))),
      t_op(15, Bin(I8x16MaxS, t_v(0), t_v(1), t_v(17))),
      t_op(16, Bin(I8x16MaxU, t_v(0), t_v(1), t_v(18))),
      t_op(17, Bin(I8x16AvgrU, t_v(0), t_v(1), t_v(19))),
    ],
    Yield([]),
  )
  let values : Array[SType] = [V128, V128, I32]
  for _i = 0; _i < 17; _i = _i + 1 {
    values.push(V128)
  }
  let f = t_func(
    [V128, V128, I32],
    [],
    values,
    t_body([], [t_op(18, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4b-pure-movable")
}

///|
/// S4c の 36 kind（i8x16 10 / i16x8 10 / i32x4 10 / i64x2 6）を dump の並び順で
/// 返す。36 値の網羅は `test "ssa simd S4c: V128CmpKind has 36 distinct kinds
/// with shape/op/name"` と各テストのループで固定する。
fn simd_s4c_kinds() -> Array[V128CmpKind] {
  [
    I8x16Eq,
    I8x16Ne,
    I8x16LtS,
    I8x16LtU,
    I8x16GtS,
    I8x16GtU,
    I8x16LeS,
    I8x16LeU,
    I8x16GeS,
    I8x16GeU,
    I16x8Eq,
    I16x8Ne,
    I16x8LtS,
    I16x8LtU,
    I16x8GtS,
    I16x8GtU,
    I16x8LeS,
    I16x8LeU,
    I16x8GeS,
    I16x8GeU,
    I32x4Eq,
    I32x4Ne,
    I32x4LtS,
    I32x4LtU,
    I32x4GtS,
    I32x4GtU,
    I32x4LeS,
    I32x4LeU,
    I32x4GeS,
    I32x4GeU,
    I64x2Eq,
    I64x2Ne,
    I64x2LtS,
    I64x2GtS,
    I64x2LeS,
    I64x2GeS,
  ]
}

///|
/// S4c の wasm mnemonic 36 個（`name()` と dump の表記の正）。
fn simd_s4c_names() -> Array[String] {
  [
    "i8x16.eq", "i8x16.ne", "i8x16.lt_s", "i8x16.lt_u", "i8x16.gt_s", "i8x16.gt_u",
    "i8x16.le_s", "i8x16.le_u", "i8x16.ge_s", "i8x16.ge_u", "i16x8.eq", "i16x8.ne",
    "i16x8.lt_s", "i16x8.lt_u", "i16x8.gt_s", "i16x8.gt_u", "i16x8.le_s", "i16x8.le_u",
    "i16x8.ge_s", "i16x8.ge_u", "i32x4.eq", "i32x4.ne", "i32x4.lt_s", "i32x4.lt_u",
    "i32x4.gt_s", "i32x4.gt_u", "i32x4.le_s", "i32x4.le_u", "i32x4.ge_s", "i32x4.ge_u",
    "i64x2.eq", "i64x2.ne", "i64x2.lt_s", "i64x2.gt_s", "i64x2.le_s", "i64x2.ge_s",
  ]
}

///|
test "ssa simd S4c: V128CmpKind has 36 distinct kinds with shape/op/name" {
  let kinds = simd_s4c_kinds()
  let names = simd_s4c_names()
  assert_eq(kinds.length(), 36)
  assert_eq(names.length(), 36)
  for i = 0; i < 36; i = i + 1 {
    let kind = kinds[i]
    let name = names[i]
    assert_eq(kind.name(), name)
    // name = shape + "." + op。shape と op の単独表記も name から復元できる。
    let shape = kind.shape_name()
    let op = kind.op_name()
    assert_eq(shape + "." + op, name)
    assert_eq(name, kind.name())
    assert_true(
      shape == "i8x16" ||
      shape == "i16x8" ||
      shape == "i32x4" ||
      shape == "i64x2",
    )
    assert_eq(name.length(), shape.length() + 1 + op.length())
  }
  // i64x2 は signed のみ（unsigned 比較は kind に存在しない）。
  let signed : Array[V128CmpKind] = [
    I64x2Eq,
    I64x2Ne,
    I64x2LtS,
    I64x2GtS,
    I64x2LeS,
    I64x2GeS,
  ]
  for kind in signed {
    assert_eq(kind.shape_name(), "i64x2")
    assert_true(!kind.op_name().has_suffix("_u"))
  }
}

///|
/// S4c の 36 命令（v128, v128 -> v128）の dump golden。`v3 = i8x16.lt_s v0, v1
/// : v128` の形式で、i64x2 までを 1 関数に並べる。
test "ssa simd S4c: builder integer compares dump golden" {
  let b = Builder::new([V128, V128], [V128], [])
  for kind in simd_s4c_kinds() {
    b.local_get(0)
    b.local_get(1)
    b.v128_cmp(kind)
  }
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4c-golden")
  let names = simd_s4c_names()
  let sb = StringBuilder()
  sb.write_string("func params=[v128, v128] results=[v128] locals=[]\n")
  sb.write_string("  v0: param : v128\n")
  sb.write_string("  v1: param : v128\n")
  for i = 0; i < 36; i = i + 1 {
    sb.write_string("  v\{i + 2} = \{names[i]} v0, v1 : v128\n")
  }
  sb.write_string("  yield v37\n")
  assert_eq(dump(f), sb.to_string())
}

///|
test "ssa simd S4c: dump rows match the contract examples" {
  let b = Builder::new([V128, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_cmp(I8x16LtS)
  b.local_get(0)
  b.local_get(1)
  b.v128_cmp(I16x8LeU)
  b.local_get(0)
  b.local_get(1)
  b.v128_cmp(I32x4GeS)
  b.local_get(0)
  b.local_get(1)
  b.v128_cmp(I64x2GtS)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4c-contract-rows")
  let d = dump(f)
  assert_true(d.contains("v2 = i8x16.lt_s v0, v1 : v128\n"))
  assert_true(d.contains("v3 = i16x8.le_u v0, v1 : v128\n"))
  assert_true(d.contains("v4 = i32x4.ge_s v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i64x2.gt_s v0, v1 : v128\n"))
}

///|
test "ssa simd S4c: builder rejects integer compare operand type mismatches and underflow" {
  // a が i32。
  let a_i32 = Builder::new([I32, V128], [V128], [])
  a_i32.local_get(0)
  a_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4c-a-i32", fn() raise BuildError {
    a_i32.v128_cmp(I8x16Eq)
  })

  // b が i32。
  let b_i32 = Builder::new([V128, I32], [V128], [])
  b_i32.local_get(0)
  b_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4c-b-i32", fn() raise BuildError {
    b_i32.v128_cmp(I64x2GeS)
  })

  // オペランド 0 個・1 個はスタック不足（1 個は b だけ揃っている状態）。
  let empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4c-empty", fn() raise BuildError {
    empty.v128_cmp(I32x4LtU)
  })
  let one = Builder::new([V128], [V128], [])
  one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4c-one", fn() raise BuildError {
    one.v128_cmp(I16x8Ne)
  })
}

///|
test "ssa simd S4c: verifier rejects integer compare operand and result type mismatches" {
  let kinds = simd_s4c_kinds()
  for i, kind in kinds {
    // a が i32。
    let bad_a = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128Cmp(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_a, TypeMismatch, "simd-s4c-bad-a-\{i}")
    // b が i32。
    let bad_b = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Cmp(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_b, TypeMismatch, "simd-s4c-bad-b-\{i}")
    // 出力が i32（v128 マスクでない）。
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Cmp(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4c-bad-out-\{i}")
  }

  // エラー文言は wasm mnemonic と a/b/out の区別を含む。
  let msg_a = verify(
    t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128Cmp(I8x16LtS, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(msg_a.length() > 0)
  assert_true(
    msg_a[0].message.contains(
      "i8x16.lt_s a: value 0 has type i32, expected v128",
    ),
  )
  let msg_b = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Cmp(I64x2GeS, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(msg_b.length() > 0)
  assert_true(
    msg_b[0].message.contains(
      "i64x2.ge_s b: value 1 has type i32, expected v128",
    ),
  )
  let msg_out = verify(
    t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Cmp(I32x4GtU, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(msg_out.length() > 0)
  assert_true(
    msg_out[0].message.contains(
      "i32x4.gt_u: output value 2 has type i32, expected v128",
    ),
  )
}

///|
test "ssa simd S4c: op_effect is pure and movable for integer compares" {
  for kind in simd_s4c_kinds() {
    // S4b で追加した純粋性ヘルパ（may_trap/副作用なし、orders_ops=false）を再利用。
    simd_s4b_expect_pure(op_effect(V128Cmp(kind, t_v(0), t_v(1), t_v(2))))
  }
}

///|
/// 純粋 op は movable。子領域内の S4c 36 命令（pos=1..36）は親の制御 op
/// （Block, pos=37）の後でも効果順序違反にならない。いずれかが orders_ops なら
/// E_SSA_EFFECT_ORDER になる。
test "ssa simd S4c: verifier treats integer compares as pure movable across regions" {
  let kinds = simd_s4c_kinds()
  let child_ops : Array[Op] = []
  let mut pos : Int32 = 1
  let mut out_idx : Int32 = 2
  for kind in kinds {
    child_ops.push(t_op(pos, V128Cmp(kind, t_v(0), t_v(1), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [V128, V128]
  for _i = 0; _i < 36; _i = _i + 1 {
    values.push(V128)
  }
  let f = t_func(
    [V128, V128],
    [],
    values,
    t_body([], [t_op(37, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4c-pure-movable")
}

///|
/// S4d の 2 単項（i16x8.abs / neg）。
fn simd_s4d_uns() -> Array[UnOp] {
  [I16x8Abs, I16x8Neg]
}

///|
/// S4d の 13 二項（q15mulr_sat_s / add / add_sat_s / add_sat_u / sub /
/// sub_sat_s / sub_sat_u / mul / min_s / min_u / max_s / max_u / avgr_u）。
fn simd_s4d_bins() -> Array[BinOp] {
  [
    I16x8Q15MulrSatS,
    I16x8Add,
    I16x8AddSatS,
    I16x8AddSatU,
    I16x8Sub,
    I16x8SubSatS,
    I16x8SubSatU,
    I16x8Mul,
    I16x8MinS,
    I16x8MinU,
    I16x8MaxS,
    I16x8MaxU,
    I16x8AvgrU,
  ]
}

///|
/// S4d の wasm mnemonic 18 個（dump の表記の正。単項 2 → q15 → shift 3 →
/// 残り二項 12 の順）。
fn simd_s4d_names() -> Array[String] {
  [
    "i16x8.abs", "i16x8.neg", "i16x8.q15mulr_sat_s", "i16x8.shl", "i16x8.shr_s",
    "i16x8.shr_u", "i16x8.add", "i16x8.add_sat_s", "i16x8.add_sat_u", "i16x8.sub",
    "i16x8.sub_sat_s", "i16x8.sub_sat_u", "i16x8.mul", "i16x8.min_s", "i16x8.min_u",
    "i16x8.max_s", "i16x8.max_u", "i16x8.avgr_u",
  ]
}

///|
test "ssa simd S4d: ShiftShape has i8x16/i16x8 names and shift mnemonics" {
  let shapes : Array[ShiftShape] = [I8x16, I16x8]
  let shape_names : Array[String] = ["i8x16", "i16x8"]
  let kinds : Array[ShiftKind] = [Shl, ShrS, ShrU]
  let kind_names : Array[String] = ["shl", "shr_s", "shr_u"]
  for i, shape in shapes {
    assert_eq(shape.name(), shape_names[i])
    for j, kind in kinds {
      assert_eq(kind.name(), kind_names[j])
      assert_eq(shape.mnemonic(kind), shape_names[i] + "." + kind_names[j])
    }
  }
  // S4b の i8x16 表記は不変（既存 dump golden と同じ 3 行）。
  assert_eq(I8x16.mnemonic(Shl), "i8x16.shl")
  assert_eq(I8x16.mnemonic(ShrS), "i8x16.shr_s")
  assert_eq(I8x16.mnemonic(ShrU), "i8x16.shr_u")
  // i16x8 は同じ kind でも別 mnemonic になる（6 通りが相異なる）。
  let seen : Array[String] = []
  for shape in shapes {
    for kind in kinds {
      let name = shape.mnemonic(kind)
      assert_true(!seen.contains(name))
      seen.push(name)
    }
  }
  assert_eq(seen.length(), 6)
}

///|
/// S4d の 18 命令（i16x8 単項 2・二項 13・shift 3）の dump golden。
/// shift の stack 順 [vec, i32] は `v6 = i16x8.shl v0, v2` で、shape は
/// mnemonic の接頭辞で固定する。
test "ssa simd S4d: builder i16x8 arithmetic/shift dump golden" {
  let b = Builder::new([V128, V128, I32], [V128], [])
  for op in simd_s4d_uns() {
    b.local_get(0)
    b.un(op)
  }
  b.local_get(0)
  b.local_get(1)
  b.bin(I16x8Q15MulrSatS)
  for kind in [Shl, ShrS, ShrU] {
    b.local_get(0)
    b.local_get(2)
    b.v128_shift_w(I16x8, kind)
  }
  let rest : Array[BinOp] = [
    I16x8Add,
    I16x8AddSatS,
    I16x8AddSatU,
    I16x8Sub,
    I16x8SubSatS,
    I16x8SubSatU,
    I16x8Mul,
    I16x8MinS,
    I16x8MinU,
    I16x8MaxS,
    I16x8MaxU,
    I16x8AvgrU,
  ]
  for op in rest {
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
  }
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4d-golden")
  let expected = "func params=[v128, v128, i32] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2: param : i32\n" +
    "  v3 = i16x8.abs v0 : v128\n" +
    "  v4 = i16x8.neg v0 : v128\n" +
    "  v5 = i16x8.q15mulr_sat_s v0, v1 : v128\n" +
    "  v6 = i16x8.shl v0, v2 : v128\n" +
    "  v7 = i16x8.shr_s v0, v2 : v128\n" +
    "  v8 = i16x8.shr_u v0, v2 : v128\n" +
    "  v9 = i16x8.add v0, v1 : v128\n" +
    "  v10 = i16x8.add_sat_s v0, v1 : v128\n" +
    "  v11 = i16x8.add_sat_u v0, v1 : v128\n" +
    "  v12 = i16x8.sub v0, v1 : v128\n" +
    "  v13 = i16x8.sub_sat_s v0, v1 : v128\n" +
    "  v14 = i16x8.sub_sat_u v0, v1 : v128\n" +
    "  v15 = i16x8.mul v0, v1 : v128\n" +
    "  v16 = i16x8.min_s v0, v1 : v128\n" +
    "  v17 = i16x8.min_u v0, v1 : v128\n" +
    "  v18 = i16x8.max_s v0, v1 : v128\n" +
    "  v19 = i16x8.max_u v0, v1 : v128\n" +
    "  v20 = i16x8.avgr_u v0, v1 : v128\n" +
    "  yield v20\n"
  assert_eq(dump(f), expected)
  // 18 命令の mnemonic を dump 行からも確認する（順序は上の golden と同じ）。
  let names = simd_s4d_names()
  let d = dump(f)
  for i, name in names {
    assert_true(d.contains("v\{i + 3} = \{name} "))
  }
}

///|
/// S4b の既存 API `v128_shift(kind)` は i8x16 のまま、S4d の
/// `v128_shift_w(I16x8, kind)` は i16x8 を出す。両者が同じ関数内で共存しても
/// dump 行が混ざらないことを固定する（i8x16 の既存 golden 不変）。
test "ssa simd S4d: i8x16 shift rows stay unchanged next to i16x8 rows" {
  let b = Builder::new([V128, I32], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_shift(Shl)
  b.local_get(0)
  b.local_get(1)
  b.v128_shift_w(I8x16, ShrS)
  b.local_get(0)
  b.local_get(1)
  b.v128_shift_w(I16x8, Shl)
  b.local_get(0)
  b.local_get(1)
  b.v128_shift_w(I16x8, ShrU)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4d-shift-shapes")
  let d = dump(f)
  assert_true(d.contains("v2 = i8x16.shl v0, v1 : v128\n"))
  assert_true(d.contains("v3 = i8x16.shr_s v0, v1 : v128\n"))
  assert_true(d.contains("v4 = i16x8.shl v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i16x8.shr_u v0, v1 : v128\n"))
}

///|
test "ssa simd S4d: builder rejects i16x8 operand type mismatches and underflow" {
  let un_i32 = Builder::new([I32], [V128], [])
  un_i32.local_get(0)
  expect_build_error(TypeMismatch, "simd-s4d-un-i32", fn() raise BuildError {
    un_i32.un(I16x8Abs)
  })

  let bin_i32 = Builder::new([I32, V128], [V128], [])
  bin_i32.local_get(0)
  bin_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4d-bin-i32", fn() raise BuildError {
    bin_i32.bin(I16x8Add)
  })

  // スタックは [vec(v128), shift(i32)]。vec が i32 なら vec の型検査で落ちる。
  let shift_vec_i32 = Builder::new([I32, I32], [V128], [])
  shift_vec_i32.local_get(0)
  shift_vec_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4d-shift-vec-i32", fn() raise BuildError {
    shift_vec_i32.v128_shift_w(I16x8, Shl)
  })

  // shift が v128 なら shift の型検査で落ちる。
  let shift_count_v128 = Builder::new([V128, V128], [V128], [])
  shift_count_v128.local_get(0)
  shift_count_v128.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4d-shift-count-v128", fn() raise BuildError {
    shift_count_v128.v128_shift_w(I16x8, ShrS)
  })

  let underflow = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4d-shift-underflow", fn() raise BuildError {
    underflow.v128_shift_w(I16x8, ShrU)
  })

  // shift のみ（vec 欠落）もスタック不足。
  let one = Builder::new([I32], [V128], [])
  one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4d-shift-one", fn() raise BuildError {
    one.v128_shift_w(I16x8, Shl)
  })
}

///|
test "ssa simd S4d: verifier rejects i16x8 bin/un operand and result type mismatches" {
  for i, op in simd_s4d_bins() {
    let bad_lhs = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_lhs, TypeMismatch, "simd-s4d-bin-lhs-\{i}")
    let bad_rhs = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_rhs, TypeMismatch, "simd-s4d-bin-rhs-\{i}")
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body([I32], [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4d-bin-out-\{i}")
  }

  for i, op in simd_s4d_uns() {
    let bad_in = t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body([V128], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_in, TypeMismatch, "simd-s4d-un-in-\{i}")
    let bad_out = t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body([I32], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4d-un-out-\{i}")
  }
}

///|
test "ssa simd S4d: verifier rejects i16x8 shift operand and result type mismatches" {
  // vec が i32。文言は shape 付き wasm mnemonic になる。
  let bad_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I16x8, Shl, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let vec_errors = verify(bad_vec)
  assert_true(vec_errors.length() > 0)
  assert_eq(vec_errors[0].code, TypeMismatch)
  assert_true(
    vec_errors[0].message.contains(
      "i16x8.shl vec: value 0 has type i32, expected v128",
    ),
  )

  // shift が v128。
  let bad_shift = t_func(
    [V128, V128],
    [V128],
    [V128, V128, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I16x8, ShrS, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let shift_errors = verify(bad_shift)
  assert_true(shift_errors.length() > 0)
  assert_eq(shift_errors[0].code, TypeMismatch)
  assert_true(
    shift_errors[0].message.contains(
      "i16x8.shr_s shift: value 1 has type v128, expected i32",
    ),
  )

  // 出力が i32。
  let bad_out = t_func(
    [V128, I32],
    [I32],
    [V128, I32, I32],
    t_body(
      [I32],
      [t_op(0, V128Shift(I16x8, ShrU, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let out_errors = verify(bad_out)
  assert_true(out_errors.length() > 0)
  assert_eq(out_errors[0].code, TypeMismatch)
  assert_true(
    out_errors[0].message.contains(
      "i16x8.shr_u: output value 2 has type i32, expected v128",
    ),
  )

  // i8x16 の既存文言は shape 追加後も不変。
  let bad_i8_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I8x16, Shl, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let i8_errors = verify(bad_i8_vec)
  assert_true(i8_errors.length() > 0)
  assert_true(
    i8_errors[0].message.contains(
      "i8x16.shl vec: value 0 has type i32, expected v128",
    ),
  )
}

///|
test "ssa simd S4d: op_effect is pure and movable for i16x8 arithmetic and shift" {
  for op in simd_s4d_bins() {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Bin(op, t_v(0), t_v(1), t_v(2))))
  }
  for op in simd_s4d_uns() {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Un(op, t_v(0), t_v(1))))
  }
  let shapes : Array[ShiftShape] = [I8x16, I16x8]
  let kinds : Array[ShiftKind] = [Shl, ShrS, ShrU]
  for shape in shapes {
    for kind in kinds {
      simd_s4b_expect_pure(
        op_effect(V128Shift(shape, kind, t_v(2), t_v(0), t_v(3))),
      )
    }
  }
}

///|
/// 純粋 op は movable。子領域内の S4d 18 命令（pos=1..18）は親の制御 op
/// （Block, pos=19）の後でも効果順序違反にならない。
test "ssa simd S4d: verifier treats i16x8 arithmetic and shift as pure movable across regions" {
  let child_ops : Array[Op] = []
  let mut pos : Int32 = 1
  let mut out_idx : Int32 = 3
  for op in simd_s4d_uns() {
    child_ops.push(t_op(pos, Un(op, t_v(0), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  child_ops.push(t_op(pos, Bin(I16x8Q15MulrSatS, t_v(0), t_v(1), t_v(out_idx))))
  pos = pos + 1
  out_idx = out_idx + 1
  for kind in [Shl, ShrS, ShrU] {
    child_ops.push(
      t_op(pos, V128Shift(I16x8, kind, t_v(2), t_v(0), t_v(out_idx))),
    )
    pos = pos + 1
    out_idx = out_idx + 1
  }
  let rest : Array[BinOp] = [
    I16x8Add,
    I16x8AddSatS,
    I16x8AddSatU,
    I16x8Sub,
    I16x8SubSatS,
    I16x8SubSatU,
    I16x8Mul,
    I16x8MinS,
    I16x8MinU,
    I16x8MaxS,
    I16x8MaxU,
    I16x8AvgrU,
  ]
  for op in rest {
    child_ops.push(t_op(pos, Bin(op, t_v(0), t_v(1), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  assert_eq(child_ops.length(), 18)
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [V128, V128, I32]
  for _i = 0; _i < 18; _i = _i + 1 {
    values.push(V128)
  }
  let f = t_func(
    [V128, V128, I32],
    [],
    values,
    t_body([], [t_op(19, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4d-pure-movable")
}

// ---------------------------------------------------------------------------
// S4e: i32x4 / i64x2 整数演算 20 命令（比較は S4c）。
// ---------------------------------------------------------------------------

///|
/// S4e の 4 単項（i32x4.abs/neg、i64x2.abs/neg）。
fn simd_s4e_uns() -> Array[UnOp] {
  [I32x4Abs, I32x4Neg, I64x2Abs, I64x2Neg]
}

///|
/// S4e の 10 二項（i32x4 の add/sub/mul/min_s/min_u/max_s/max_u と
/// i64x2 の add/sub/mul）。
fn simd_s4e_bins() -> Array[BinOp] {
  [
    I32x4Add,
    I32x4Sub,
    I32x4Mul,
    I32x4MinS,
    I32x4MinU,
    I32x4MaxS,
    I32x4MaxU,
    I64x2Add,
    I64x2Sub,
    I64x2Mul,
  ]
}

///|
/// S4e の wasm mnemonic 20 個（dump の表記の正。i32x4 単項 2 → shift 3 →
/// 二項 7 → i64x2 単項 2 → shift 3 → 二項 3 の順）。
fn simd_s4e_names() -> Array[String] {
  [
    "i32x4.abs", "i32x4.neg", "i32x4.shl", "i32x4.shr_s", "i32x4.shr_u", "i32x4.add",
    "i32x4.sub", "i32x4.mul", "i32x4.min_s", "i32x4.min_u", "i32x4.max_s", "i32x4.max_u",
    "i64x2.abs", "i64x2.neg", "i64x2.shl", "i64x2.shr_s", "i64x2.shr_u", "i64x2.add",
    "i64x2.sub", "i64x2.mul",
  ]
}

///|
test "ssa simd S4e: ShiftShape has i32x4/i64x2 names and 12 distinct mnemonics" {
  let shapes : Array[ShiftShape] = [I8x16, I16x8, I32x4, I64x2]
  let shape_names : Array[String] = ["i8x16", "i16x8", "i32x4", "i64x2"]
  let kinds : Array[ShiftKind] = [Shl, ShrS, ShrU]
  let kind_names : Array[String] = ["shl", "shr_s", "shr_u"]
  for i, shape in shapes {
    assert_eq(shape.name(), shape_names[i])
    for j, kind in kinds {
      assert_eq(kind.name(), kind_names[j])
      assert_eq(shape.mnemonic(kind), shape_names[i] + "." + kind_names[j])
    }
  }
  // S4b/S4d の既存表記は不変。
  assert_eq(I8x16.mnemonic(Shl), "i8x16.shl")
  assert_eq(I16x8.mnemonic(ShrS), "i16x8.shr_s")
  // S4e の i32x4/i64x2 の wasm mnemonic（shift 3 ずつ）。
  assert_eq(ShiftShape::I32x4.mnemonic(Shl), "i32x4.shl")
  assert_eq(ShiftShape::I32x4.mnemonic(ShrS), "i32x4.shr_s")
  assert_eq(ShiftShape::I32x4.mnemonic(ShrU), "i32x4.shr_u")
  assert_eq(ShiftShape::I64x2.mnemonic(Shl), "i64x2.shl")
  assert_eq(ShiftShape::I64x2.mnemonic(ShrS), "i64x2.shr_s")
  assert_eq(ShiftShape::I64x2.mnemonic(ShrU), "i64x2.shr_u")
  // 4 shape × 3 kind = 12 通りがすべて相異なる。
  let seen : Array[String] = []
  for shape in shapes {
    for kind in kinds {
      let name = shape.mnemonic(kind)
      assert_true(!seen.contains(name))
      seen.push(name)
    }
  }
  assert_eq(seen.length(), 12)
}

///|
/// S4e の 20 命令（i32x4 単項 2・shift 3・二項 7、i64x2 単項 2・shift 3・
/// 二項 3）の dump golden。shift の stack 順 [vec, i32] は
/// `v5 = i32x4.shl v0, v2` で、shape は mnemonic の接頭辞で固定する。
test "ssa simd S4e: builder i32x4/i64x2 arithmetic and shift dump golden" {
  let b = Builder::new([V128, V128, I32], [V128], [])
  // i32x4 単項 2（v3, v4）。
  for op in [I32x4Abs, I32x4Neg] {
    b.local_get(0)
    b.un(op)
  }
  // i32x4 shift 3（v5, v6, v7）。
  for kind in [Shl, ShrS, ShrU] {
    b.local_get(0)
    b.local_get(2)
    b.v128_shift_w(I32x4, kind)
  }
  // i32x4 二項 7（v8..v14）。
  for
    op in [
      I32x4Add,
      I32x4Sub,
      I32x4Mul,
      I32x4MinS,
      I32x4MinU,
      I32x4MaxS,
      I32x4MaxU,
    ] {
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
  }
  // i64x2 単項 2（v15, v16）。
  for op in [I64x2Abs, I64x2Neg] {
    b.local_get(0)
    b.un(op)
  }
  // i64x2 shift 3（v17, v18, v19）。
  for kind in [Shl, ShrS, ShrU] {
    b.local_get(0)
    b.local_get(2)
    b.v128_shift_w(I64x2, kind)
  }
  // i64x2 二項 3（v20..v22）。
  for op in [I64x2Add, I64x2Sub, I64x2Mul] {
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
  }
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4e-golden")
  let expected = "func params=[v128, v128, i32] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2: param : i32\n" +
    "  v3 = i32x4.abs v0 : v128\n" +
    "  v4 = i32x4.neg v0 : v128\n" +
    "  v5 = i32x4.shl v0, v2 : v128\n" +
    "  v6 = i32x4.shr_s v0, v2 : v128\n" +
    "  v7 = i32x4.shr_u v0, v2 : v128\n" +
    "  v8 = i32x4.add v0, v1 : v128\n" +
    "  v9 = i32x4.sub v0, v1 : v128\n" +
    "  v10 = i32x4.mul v0, v1 : v128\n" +
    "  v11 = i32x4.min_s v0, v1 : v128\n" +
    "  v12 = i32x4.min_u v0, v1 : v128\n" +
    "  v13 = i32x4.max_s v0, v1 : v128\n" +
    "  v14 = i32x4.max_u v0, v1 : v128\n" +
    "  v15 = i64x2.abs v0 : v128\n" +
    "  v16 = i64x2.neg v0 : v128\n" +
    "  v17 = i64x2.shl v0, v2 : v128\n" +
    "  v18 = i64x2.shr_s v0, v2 : v128\n" +
    "  v19 = i64x2.shr_u v0, v2 : v128\n" +
    "  v20 = i64x2.add v0, v1 : v128\n" +
    "  v21 = i64x2.sub v0, v1 : v128\n" +
    "  v22 = i64x2.mul v0, v1 : v128\n" +
    "  yield v22\n"
  assert_eq(dump(f), expected)
  // 20 命令の mnemonic を dump 行からも確認する（順序は上の golden と同じ）。
  let names = simd_s4e_names()
  assert_eq(names.length(), 20)
  let d = dump(f)
  for i, name in names {
    assert_true(d.contains("v\{i + 3} = \{name} "))
  }
  // 契約の dump 例（docs/simd/s4e 契約）を直接固定する。
  assert_true(d.contains("v3 = i32x4.abs v0 : v128\n"))
  assert_true(d.contains("v22 = i64x2.mul v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i32x4.shl v0, v2 : v128\n"))
}

///|
/// 4 shape の shift が同じ関数内で共存しても dump 行が混ざらないことを固定する
/// （i8x16/i16x8 の既存 golden 不変）。
test "ssa simd S4e: i8x16/i16x8 shift rows stay unchanged next to i32x4/i64x2 rows" {
  let b = Builder::new([V128, I32], [V128], [])
  let cases : Array[(ShiftShape, ShiftKind)] = [
    (I8x16, Shl),
    (I16x8, ShrS),
    (I32x4, ShrU),
    (I64x2, Shl),
  ]
  for case in cases {
    let (shape, kind) = case
    b.local_get(0)
    b.local_get(1)
    b.v128_shift_w(shape, kind)
  }
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4e-shift-shapes")
  let d = dump(f)
  assert_true(d.contains("v2 = i8x16.shl v0, v1 : v128\n"))
  assert_true(d.contains("v3 = i16x8.shr_s v0, v1 : v128\n"))
  assert_true(d.contains("v4 = i32x4.shr_u v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i64x2.shl v0, v1 : v128\n"))
}

///|
test "ssa simd S4e: builder rejects i32x4/i64x2 operand type mismatches and underflow" {
  for i, op in simd_s4e_uns() {
    let un_i32 = Builder::new([I32], [V128], [])
    un_i32.local_get(0)
    expect_build_error(TypeMismatch, "simd-s4e-un-i32-\{i}", fn() raise BuildError {
      un_i32.un(op)
    })
  }
  for i, op in simd_s4e_bins() {
    let bin_i32 = Builder::new([I32, V128], [V128], [])
    bin_i32.local_get(0)
    bin_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4e-bin-i32-\{i}", fn() raise BuildError {
      bin_i32.bin(op)
    })
    let bin_i32_rhs = Builder::new([V128, I32], [V128], [])
    bin_i32_rhs.local_get(0)
    bin_i32_rhs.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4e-bin-rhs-i32-\{i}", fn() raise BuildError {
      bin_i32_rhs.bin(op)
    })
  }
  // スタックは [vec(v128), shift(i32)]。vec が i32 なら vec の型検査で落ちる。
  let shapes : Array[ShiftShape] = [I32x4, I64x2]
  for i, shape in shapes {
    let shift_vec_i32 = Builder::new([I32, I32], [V128], [])
    shift_vec_i32.local_get(0)
    shift_vec_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4e-shift-vec-i32-\{i}", fn() raise BuildError {
      shift_vec_i32.v128_shift_w(shape, Shl)
    })
    // shift が v128 なら shift の型検査で落ちる。
    let shift_count_v128 = Builder::new([V128, V128], [V128], [])
    shift_count_v128.local_get(0)
    shift_count_v128.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4e-shift-count-v128-\{i}", fn() raise BuildError {
      shift_count_v128.v128_shift_w(shape, ShrS)
    })
    // スタック空・shift のみ（vec 欠落）はスタック不足。
    let underflow = Builder::new([], [V128], [])
    expect_build_error(StackUnderflow, "simd-s4e-shift-underflow-\{i}", fn() raise BuildError {
      underflow.v128_shift_w(shape, ShrU)
    })
    let one = Builder::new([I32], [V128], [])
    one.local_get(0)
    expect_build_error(StackUnderflow, "simd-s4e-shift-one-\{i}", fn() raise BuildError {
      one.v128_shift_w(shape, Shl)
    })
  }
  // 単項のスタック不足は i32x4/i64x2 で共通。
  for i, op in simd_s4e_uns() {
    let underflow = Builder::new([], [V128], [])
    expect_build_error(StackUnderflow, "simd-s4e-un-underflow-\{i}", fn() raise BuildError {
      underflow.un(op)
    })
  }
}

///|
test "ssa simd S4e: verifier rejects i32x4/i64x2 bin/un operand and result type mismatches" {
  for i, op in simd_s4e_bins() {
    let bad_lhs = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_lhs, TypeMismatch, "simd-s4e-bin-lhs-\{i}")
    let bad_rhs = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_rhs, TypeMismatch, "simd-s4e-bin-rhs-\{i}")
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body([I32], [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4e-bin-out-\{i}")
  }

  for i, op in simd_s4e_uns() {
    let bad_in = t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body([V128], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_in, TypeMismatch, "simd-s4e-un-in-\{i}")
    let bad_out = t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body([I32], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(bad_out, TypeMismatch, "simd-s4e-un-out-\{i}")
  }
}

///|
test "ssa simd S4e: verifier rejects i32x4/i64x2 shift operand and result type mismatches" {
  let shapes : Array[ShiftShape] = [I32x4, I64x2]
  let shape_names : Array[String] = ["i32x4", "i64x2"]
  let kinds : Array[ShiftKind] = [Shl, ShrS, ShrU]
  let kind_names : Array[String] = ["shl", "shr_s", "shr_u"]
  for si, shape in shapes {
    for ki, kind in kinds {
      let what = shape_names[si] + "." + kind_names[ki]
      // vec が i32。文言は shape 付き wasm mnemonic になる。
      let bad_vec = t_func(
        [I32, I32],
        [V128],
        [I32, I32, V128],
        t_body(
          [V128],
          [t_op(0, V128Shift(shape, kind, t_v(1), t_v(0), t_v(2)))],
          Yield([t_v(2)]),
        ),
      )
      let vec_errors = verify(bad_vec)
      assert_true(vec_errors.length() > 0)
      assert_eq(vec_errors[0].code, TypeMismatch)
      assert_true(
        vec_errors[0].message.contains(
          "\{what} vec: value 0 has type i32, expected v128",
        ),
      )
      // shift が v128。
      let bad_shift = t_func(
        [V128, V128],
        [V128],
        [V128, V128, V128],
        t_body(
          [V128],
          [t_op(0, V128Shift(shape, kind, t_v(1), t_v(0), t_v(2)))],
          Yield([t_v(2)]),
        ),
      )
      let shift_errors = verify(bad_shift)
      assert_true(shift_errors.length() > 0)
      assert_eq(shift_errors[0].code, TypeMismatch)
      assert_true(
        shift_errors[0].message.contains(
          "\{what} shift: value 1 has type v128, expected i32",
        ),
      )
      // 出力が i32。
      let bad_out = t_func(
        [V128, I32],
        [I32],
        [V128, I32, I32],
        t_body(
          [I32],
          [t_op(0, V128Shift(shape, kind, t_v(1), t_v(0), t_v(2)))],
          Yield([t_v(2)]),
        ),
      )
      let out_errors = verify(bad_out)
      assert_true(out_errors.length() > 0)
      assert_eq(out_errors[0].code, TypeMismatch)
      assert_true(
        out_errors[0].message.contains(
          "\{what}: output value 2 has type i32, expected v128",
        ),
      )
    }
  }
  // i8x16/i16x8 の既存文言は shape 追加後も不変。
  let bad_i8_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I8x16, Shl, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let i8_errors = verify(bad_i8_vec)
  assert_true(i8_errors.length() > 0)
  assert_true(
    i8_errors[0].message.contains(
      "i8x16.shl vec: value 0 has type i32, expected v128",
    ),
  )
  let bad_i16_vec = t_func(
    [I32, I32],
    [V128],
    [I32, I32, V128],
    t_body(
      [V128],
      [t_op(0, V128Shift(I16x8, ShrU, t_v(1), t_v(0), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let i16_errors = verify(bad_i16_vec)
  assert_true(i16_errors.length() > 0)
  assert_true(
    i16_errors[0].message.contains(
      "i16x8.shr_u vec: value 0 has type i32, expected v128",
    ),
  )
}

///|
test "ssa simd S4e: op_effect is pure and movable for i32x4/i64x2 arithmetic and shift" {
  for op in simd_s4e_bins() {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Bin(op, t_v(0), t_v(1), t_v(2))))
  }
  for op in simd_s4e_uns() {
    assert_true(!op.may_trap())
    simd_s4b_expect_pure(op_effect(Un(op, t_v(0), t_v(1))))
  }
  let shapes : Array[ShiftShape] = [I8x16, I16x8, I32x4, I64x2]
  let kinds : Array[ShiftKind] = [Shl, ShrS, ShrU]
  for shape in shapes {
    for kind in kinds {
      simd_s4b_expect_pure(
        op_effect(V128Shift(shape, kind, t_v(2), t_v(0), t_v(3))),
      )
    }
  }
}

///|
/// 純粋 op は movable。子領域内の S4e 20 命令（pos=1..20）は親の制御 op
/// （Block, pos=21）の後でも効果順序違反にならない。
test "ssa simd S4e: verifier treats i32x4/i64x2 arithmetic and shift as pure movable across regions" {
  let child_ops : Array[Op] = []
  let mut pos : Int32 = 1
  let mut out_idx : Int32 = 3
  for op in simd_s4e_uns() {
    child_ops.push(t_op(pos, Un(op, t_v(0), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  for op in simd_s4e_bins() {
    child_ops.push(t_op(pos, Bin(op, t_v(0), t_v(1), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  let shapes : Array[ShiftShape] = [I32x4, I64x2]
  for shape in shapes {
    for kind in [Shl, ShrS, ShrU] {
      child_ops.push(
        t_op(pos, V128Shift(shape, kind, t_v(2), t_v(0), t_v(out_idx))),
      )
      pos = pos + 1
      out_idx = out_idx + 1
    }
  }
  assert_eq(child_ops.length(), 20)
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [V128, V128, I32]
  for _i = 0; _i < 20; _i = _i + 1 {
    values.push(V128)
  }
  let f = t_func(
    [V128, V128, I32],
    [],
    values,
    t_body([], [t_op(21, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4e-pure-movable")
}

// ---------------------------------------------------------------------------
// S4f: narrow / extend / extmul / extadd_pairwise / dot の 33 命令。
// ---------------------------------------------------------------------------

///|
/// S4f の narrow 4 kind（i8x16_s/u → i16x8_s/u）。
fn simd_s4f_narrow_kinds() -> Array[V128NarrowKind] {
  [I8x16I16x8S, I8x16I16x8U, I16x8I32x4S, I16x8I32x4U]
}

///|
/// S4f の extadd_pairwise 4 kind（i16x8_s/u → i32x4_s/u）。
fn simd_s4f_extadd_kinds() -> Array[V128ExtAddKind] {
  [I16x8I8x16S, I16x8I8x16U, I32x4I16x8S, I32x4I16x8U]
}

///|
/// S4f の extend 12 kind（i16x8 / i32x4 / i64x2 の low_s/high_s/low_u/high_u）。
fn simd_s4f_extend_kinds() -> Array[V128ExtendKind] {
  [
    I16x8LowI8x16S,
    I16x8HighI8x16S,
    I16x8LowI8x16U,
    I16x8HighI8x16U,
    I32x4LowI16x8S,
    I32x4HighI16x8S,
    I32x4LowI16x8U,
    I32x4HighI16x8U,
    I64x2LowI32x4S,
    I64x2HighI32x4S,
    I64x2LowI32x4U,
    I64x2HighI32x4U,
  ]
}

///|
/// S4f の extmul 12 kind（extend と同じ 12 variant 名）。
fn simd_s4f_extmul_kinds() -> Array[V128ExtMulKind] {
  [
    I16x8LowI8x16S,
    I16x8HighI8x16S,
    I16x8LowI8x16U,
    I16x8HighI8x16U,
    I32x4LowI16x8S,
    I32x4HighI16x8S,
    I32x4LowI16x8U,
    I32x4HighI16x8U,
    I64x2LowI32x4S,
    I64x2HighI32x4S,
    I64x2LowI32x4U,
    I64x2HighI32x4U,
  ]
}

///|
/// S4f の wasm mnemonic 33 個（dump の表記の正。narrow 4 → extadd_pairwise 4
/// → extend 12 → extmul 12 → dot 1 の順）。
fn simd_s4f_names() -> Array[String] {
  [
    "i8x16.narrow_i16x8_s", "i8x16.narrow_i16x8_u", "i16x8.narrow_i32x4_s", "i16x8.narrow_i32x4_u",
    "i16x8.extadd_pairwise_i8x16_s", "i16x8.extadd_pairwise_i8x16_u", "i32x4.extadd_pairwise_i16x8_s",
    "i32x4.extadd_pairwise_i16x8_u", "i16x8.extend_low_i8x16_s", "i16x8.extend_high_i8x16_s",
    "i16x8.extend_low_i8x16_u", "i16x8.extend_high_i8x16_u", "i32x4.extend_low_i16x8_s",
    "i32x4.extend_high_i16x8_s", "i32x4.extend_low_i16x8_u", "i32x4.extend_high_i16x8_u",
    "i64x2.extend_low_i32x4_s", "i64x2.extend_high_i32x4_s", "i64x2.extend_low_i32x4_u",
    "i64x2.extend_high_i32x4_u", "i16x8.extmul_low_i8x16_s", "i16x8.extmul_high_i8x16_s",
    "i16x8.extmul_low_i8x16_u", "i16x8.extmul_high_i8x16_u", "i32x4.extmul_low_i16x8_s",
    "i32x4.extmul_high_i16x8_s", "i32x4.extmul_low_i16x8_u", "i32x4.extmul_high_i16x8_u",
    "i64x2.extmul_low_i32x4_s", "i64x2.extmul_high_i32x4_s", "i64x2.extmul_low_i32x4_u",
    "i64x2.extmul_high_i32x4_u", "i32x4.dot_i16x8_s",
  ]
}

///|
test "ssa simd S4f: kind enums have 33 distinct wasm mnemonics with name()" {
  let names = simd_s4f_names()
  assert_eq(names.length(), 33)
  let actual : Array[String] = []
  for kind in simd_s4f_narrow_kinds() {
    actual.push(kind.name())
  }
  for kind in simd_s4f_extadd_kinds() {
    actual.push(kind.name())
  }
  for kind in simd_s4f_extend_kinds() {
    actual.push(kind.name())
  }
  for kind in simd_s4f_extmul_kinds() {
    actual.push(kind.name())
  }
  actual.push("i32x4.dot_i16x8_s")
  assert_eq(actual.length(), 33)
  for i, name in names {
    assert_eq(actual[i], name)
    assert_true(name.contains("."))
  }
  // 33 個が互いに異なる。
  for i = 0; i < 33; i = i + 1 {
    for j = i + 1; j < 33; j = j + 1 {
      assert_true(names[i] != names[j])
    }
  }
  // narrow/extmul の S/U と extend の low/high が variant ごとに区別される。
  assert_eq(simd_s4f_narrow_kinds()[0].name(), "i8x16.narrow_i16x8_s")
  assert_eq(simd_s4f_narrow_kinds()[3].name(), "i16x8.narrow_i32x4_u")
  assert_eq(simd_s4f_extend_kinds()[5].name(), "i32x4.extend_high_i16x8_s")
  assert_eq(simd_s4f_extend_kinds()[11].name(), "i64x2.extend_high_i32x4_u")
  assert_eq(simd_s4f_extmul_kinds()[8].name(), "i64x2.extmul_low_i32x4_s")
  assert_eq(simd_s4f_extmul_kinds()[9].name(), "i64x2.extmul_high_i32x4_s")
  assert_eq(simd_s4f_extadd_kinds()[2].name(), "i32x4.extadd_pairwise_i16x8_s")
}

///|
/// S4f の 33 命令の dump golden。2 入力は `vN = <mnemonic> v0, v1 : v128`、
/// 1 入力は `vN = <mnemonic> v0 : v128` で、33 命令を 1 関数に並べる。
test "ssa simd S4f: builder narrow/extend/extmul/extadd_pairwise/dot dump golden" {
  let b = Builder::new([V128, V128], [V128], [])
  for kind in simd_s4f_narrow_kinds() {
    b.local_get(0)
    b.local_get(1)
    b.v128_narrow(kind)
  }
  for kind in simd_s4f_extadd_kinds() {
    b.local_get(0)
    b.v128_extadd_pairwise(kind)
  }
  for kind in simd_s4f_extend_kinds() {
    b.local_get(0)
    b.v128_extend(kind)
  }
  for kind in simd_s4f_extmul_kinds() {
    b.local_get(0)
    b.local_get(1)
    b.v128_extmul(kind)
  }
  b.local_get(0)
  b.local_get(1)
  b.v128_dot()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4f-golden")
  let names = simd_s4f_names()
  let sb = StringBuilder()
  sb.write_string("func params=[v128, v128] results=[v128] locals=[]\n")
  sb.write_string("  v0: param : v128\n")
  sb.write_string("  v1: param : v128\n")
  // narrow 4（v2..v5、2 入力）。
  for i = 0; i < 4; i = i + 1 {
    sb.write_string("  v\{i + 2} = \{names[i]} v0, v1 : v128\n")
  }
  // extadd_pairwise 4（v6..v9、1 入力）。
  for i = 4; i < 8; i = i + 1 {
    sb.write_string("  v\{i + 2} = \{names[i]} v0 : v128\n")
  }
  // extend 12（v10..v21、1 入力）。
  for i = 8; i < 20; i = i + 1 {
    sb.write_string("  v\{i + 2} = \{names[i]} v0 : v128\n")
  }
  // extmul 12（v22..v33、2 入力）。
  for i = 20; i < 32; i = i + 1 {
    sb.write_string("  v\{i + 2} = \{names[i]} v0, v1 : v128\n")
  }
  // dot 1（v34、2 入力）。
  sb.write_string("  v34 = i32x4.dot_i16x8_s v0, v1 : v128\n")
  sb.write_string("  yield v34\n")
  assert_eq(dump(f), sb.to_string())
}

///|
test "ssa simd S4f: dump rows match the contract examples" {
  let b = Builder::new([V128, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_narrow(I8x16I16x8S)
  b.local_get(0)
  b.v128_extend(I16x8HighI8x16U)
  b.local_get(0)
  b.local_get(1)
  b.v128_extmul(I32x4LowI16x8U)
  b.local_get(0)
  b.v128_extadd_pairwise(I32x4I16x8S)
  b.local_get(0)
  b.local_get(1)
  b.v128_dot()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s4f-contract-rows")
  let d = dump(f)
  assert_true(d.contains("v2 = i8x16.narrow_i16x8_s v0, v1 : v128\n"))
  assert_true(d.contains("v3 = i16x8.extend_high_i8x16_u v0 : v128\n"))
  assert_true(d.contains("v4 = i32x4.extmul_low_i16x8_u v0, v1 : v128\n"))
  assert_true(d.contains("v5 = i32x4.extadd_pairwise_i16x8_s v0 : v128\n"))
  assert_true(d.contains("v6 = i32x4.dot_i16x8_s v0, v1 : v128\n"))
}

///|
test "ssa simd S4f: builder rejects operand type mismatches and underflow" {
  // narrow: a が i32 / b が i32 / オペランド不足。
  for kind in simd_s4f_narrow_kinds() {
    let a_i32 = Builder::new([I32, V128], [V128], [])
    a_i32.local_get(0)
    a_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4f-narrow-a-i32", fn() raise BuildError {
      a_i32.v128_narrow(kind)
    })
    let b_i32 = Builder::new([V128, I32], [V128], [])
    b_i32.local_get(0)
    b_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4f-narrow-b-i32", fn() raise BuildError {
      b_i32.v128_narrow(kind)
    })
  }
  let narrow_empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4f-narrow-empty", fn() raise BuildError {
    narrow_empty.v128_narrow(I8x16I16x8S)
  })
  let narrow_one = Builder::new([V128], [V128], [])
  narrow_one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4f-narrow-one", fn() raise BuildError {
    narrow_one.v128_narrow(I16x8I32x4U)
  })

  // extend: v が i32 / 入力なし。
  for kind in simd_s4f_extend_kinds() {
    let v_i32 = Builder::new([I32], [V128], [])
    v_i32.local_get(0)
    expect_build_error(TypeMismatch, "simd-s4f-extend-v-i32", fn() raise BuildError {
      v_i32.v128_extend(kind)
    })
  }
  let extend_empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4f-extend-empty", fn() raise BuildError {
    extend_empty.v128_extend(I16x8LowI8x16S)
  })

  // extmul: a が i32 / b が i32 / オペランド不足。
  for kind in simd_s4f_extmul_kinds() {
    let a_i32 = Builder::new([I32, V128], [V128], [])
    a_i32.local_get(0)
    a_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4f-extmul-a-i32", fn() raise BuildError {
      a_i32.v128_extmul(kind)
    })
    let b_i32 = Builder::new([V128, I32], [V128], [])
    b_i32.local_get(0)
    b_i32.local_get(1)
    expect_build_error(TypeMismatch, "simd-s4f-extmul-b-i32", fn() raise BuildError {
      b_i32.v128_extmul(kind)
    })
  }
  let extmul_empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4f-extmul-empty", fn() raise BuildError {
    extmul_empty.v128_extmul(I32x4LowI16x8S)
  })
  let extmul_one = Builder::new([V128], [V128], [])
  extmul_one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4f-extmul-one", fn() raise BuildError {
    extmul_one.v128_extmul(I64x2HighI32x4U)
  })

  // extadd_pairwise: v が i32 / 入力なし。
  for kind in simd_s4f_extadd_kinds() {
    let v_i32 = Builder::new([I32], [V128], [])
    v_i32.local_get(0)
    expect_build_error(TypeMismatch, "simd-s4f-extadd-v-i32", fn() raise BuildError {
      v_i32.v128_extadd_pairwise(kind)
    })
  }
  let extadd_empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4f-extadd-empty", fn() raise BuildError {
    extadd_empty.v128_extadd_pairwise(I16x8I8x16U)
  })

  // dot: a が i32 / b が i32 / オペランド不足。
  let dot_a_i32 = Builder::new([I32, V128], [V128], [])
  dot_a_i32.local_get(0)
  dot_a_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4f-dot-a-i32", fn() raise BuildError {
    dot_a_i32.v128_dot()
  })
  let dot_b_i32 = Builder::new([V128, I32], [V128], [])
  dot_b_i32.local_get(0)
  dot_b_i32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s4f-dot-b-i32", fn() raise BuildError {
    dot_b_i32.v128_dot()
  })
  let dot_empty = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s4f-dot-empty", fn() raise BuildError {
    dot_empty.v128_dot()
  })
  let dot_one = Builder::new([V128], [V128], [])
  dot_one.local_get(0)
  expect_build_error(StackUnderflow, "simd-s4f-dot-one", fn() raise BuildError {
    dot_one.v128_dot()
  })
}

///|
test "ssa simd S4f: verifier rejects narrow/extend/extmul/extadd_pairwise/dot type mismatches" {
  // narrow: a / b / out が i32。
  for i, kind in simd_s4f_narrow_kinds() {
    let bad_a = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128Narrow(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_a, TypeMismatch, "simd-s4f-narrow-bad-a-\{i}")
    let bad_b = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Narrow(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_b, TypeMismatch, "simd-s4f-narrow-bad-b-\{i}")
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Narrow(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(
      bad_out,
      TypeMismatch,
      "simd-s4f-narrow-bad-out-\{i}",
    )
  }
  // extend: v / out が i32。
  for i, kind in simd_s4f_extend_kinds() {
    let bad_v = t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Extend(kind, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    )
    expect_verify_first_code(bad_v, TypeMismatch, "simd-s4f-extend-bad-v-\{i}")
    let bad_out = t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Extend(kind, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    )
    expect_verify_first_code(
      bad_out,
      TypeMismatch,
      "simd-s4f-extend-bad-out-\{i}",
    )
  }
  // extmul: a / b / out が i32。
  for i, kind in simd_s4f_extmul_kinds() {
    let bad_a = t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtMul(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_a, TypeMismatch, "simd-s4f-extmul-bad-a-\{i}")
    let bad_b = t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtMul(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(bad_b, TypeMismatch, "simd-s4f-extmul-bad-b-\{i}")
    let bad_out = t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128ExtMul(kind, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(
      bad_out,
      TypeMismatch,
      "simd-s4f-extmul-bad-out-\{i}",
    )
  }
  // extadd_pairwise: v / out が i32。
  for i, kind in simd_s4f_extadd_kinds() {
    let bad_v = t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtAddPairwise(kind, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    )
    expect_verify_first_code(bad_v, TypeMismatch, "simd-s4f-extadd-bad-v-\{i}")
    let bad_out = t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body(
        [I32],
        [t_op(0, V128ExtAddPairwise(kind, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    )
    expect_verify_first_code(
      bad_out,
      TypeMismatch,
      "simd-s4f-extadd-bad-out-\{i}",
    )
  }
  // dot: a / b / out が i32。
  let dot_bad_a = t_func(
    [I32, V128],
    [V128],
    [I32, V128, V128],
    t_body([V128], [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
  )
  expect_verify_first_code(dot_bad_a, TypeMismatch, "simd-s4f-dot-bad-a")
  let dot_bad_b = t_func(
    [V128, I32],
    [V128],
    [V128, I32, V128],
    t_body([V128], [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
  )
  expect_verify_first_code(dot_bad_b, TypeMismatch, "simd-s4f-dot-bad-b")
  let dot_bad_out = t_func(
    [V128, V128],
    [I32],
    [V128, V128, I32],
    t_body([I32], [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
  )
  expect_verify_first_code(dot_bad_out, TypeMismatch, "simd-s4f-dot-bad-out")
}

///|
test "ssa simd S4f: verifier error messages use wasm mnemonics and operand roles" {
  // narrow a / b / out。
  let narrow_a = verify(
    t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128Narrow(I8x16I16x8S, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(narrow_a.length() > 0)
  assert_true(
    narrow_a[0].message.contains(
      "i8x16.narrow_i16x8_s a: value 0 has type i32, expected v128",
    ),
  )
  let narrow_b = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Narrow(I16x8I32x4U, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(narrow_b.length() > 0)
  assert_true(
    narrow_b[0].message.contains(
      "i16x8.narrow_i32x4_u b: value 1 has type i32, expected v128",
    ),
  )
  let narrow_out = verify(
    t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Narrow(I16x8I32x4S, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(narrow_out.length() > 0)
  assert_true(
    narrow_out[0].message.contains(
      "i16x8.narrow_i32x4_s: output value 2 has type i32, expected v128",
    ),
  )
  // extend v / out。
  let extend_v = verify(
    t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Extend(I16x8HighI8x16U, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extend_v.length() > 0)
  assert_true(
    extend_v[0].message.contains(
      "i16x8.extend_high_i8x16_u v: value 0 has type i32, expected v128",
    ),
  )
  let extend_out = verify(
    t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body(
        [I32],
        [t_op(0, V128Extend(I64x2LowI32x4S, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extend_out.length() > 0)
  assert_true(
    extend_out[0].message.contains(
      "i64x2.extend_low_i32x4_s: output value 1 has type i32, expected v128",
    ),
  )
  // extmul a / b / out。
  let extmul_a = verify(
    t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtMul(I32x4HighI16x8S, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(extmul_a.length() > 0)
  assert_true(
    extmul_a[0].message.contains(
      "i32x4.extmul_high_i16x8_s a: value 0 has type i32, expected v128",
    ),
  )
  let extmul_b = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtMul(I16x8LowI8x16U, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(extmul_b.length() > 0)
  assert_true(
    extmul_b[0].message.contains(
      "i16x8.extmul_low_i8x16_u b: value 1 has type i32, expected v128",
    ),
  )
  let extmul_out = verify(
    t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body(
        [I32],
        [t_op(0, V128ExtMul(I64x2HighI32x4U, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(extmul_out.length() > 0)
  assert_true(
    extmul_out[0].message.contains(
      "i64x2.extmul_high_i32x4_u: output value 2 has type i32, expected v128",
    ),
  )
  // extadd_pairwise v / out。
  let extadd_v = verify(
    t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body(
        [V128],
        [t_op(0, V128ExtAddPairwise(I32x4I16x8U, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extadd_v.length() > 0)
  assert_true(
    extadd_v[0].message.contains(
      "i32x4.extadd_pairwise_i16x8_u v: value 0 has type i32, expected v128",
    ),
  )
  let extadd_out = verify(
    t_func(
      [V128],
      [I32],
      [V128, I32],
      t_body(
        [I32],
        [t_op(0, V128ExtAddPairwise(I16x8I8x16S, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extadd_out.length() > 0)
  assert_true(
    extadd_out[0].message.contains(
      "i16x8.extadd_pairwise_i8x16_s: output value 1 has type i32, expected v128",
    ),
  )
  // dot a / b / out。
  let dot_a = verify(
    t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(dot_a.length() > 0)
  assert_true(
    dot_a[0].message.contains(
      "i32x4.dot_i16x8_s a: value 0 has type i32, expected v128",
    ),
  )
  let dot_b = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(dot_b.length() > 0)
  assert_true(
    dot_b[0].message.contains(
      "i32x4.dot_i16x8_s b: value 1 has type i32, expected v128",
    ),
  )
  let dot_out = verify(
    t_func(
      [V128, V128],
      [I32],
      [V128, V128, I32],
      t_body([I32], [t_op(0, V128Dot(t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    ),
  )
  assert_true(dot_out.length() > 0)
  assert_true(
    dot_out[0].message.contains(
      "i32x4.dot_i16x8_s: output value 2 has type i32, expected v128",
    ),
  )
}

///|
test "ssa simd S4f: op_effect is pure and movable for all 33 ops" {
  for kind in simd_s4f_narrow_kinds() {
    simd_s4b_expect_pure(op_effect(V128Narrow(kind, t_v(0), t_v(1), t_v(2))))
  }
  for kind in simd_s4f_extend_kinds() {
    simd_s4b_expect_pure(op_effect(V128Extend(kind, t_v(0), t_v(1))))
  }
  for kind in simd_s4f_extmul_kinds() {
    simd_s4b_expect_pure(op_effect(V128ExtMul(kind, t_v(0), t_v(1), t_v(2))))
  }
  for kind in simd_s4f_extadd_kinds() {
    simd_s4b_expect_pure(op_effect(V128ExtAddPairwise(kind, t_v(0), t_v(1))))
  }
  simd_s4b_expect_pure(op_effect(V128Dot(t_v(0), t_v(1), t_v(2))))
}

///|
/// 純粋 op は movable。子領域内の S4f 33 命令（pos=1..33）は親の制御 op
/// （Block, pos=34）の後でも効果順序違反にならない。
test "ssa simd S4f: verifier treats all 33 ops as pure movable across regions" {
  let child_ops : Array[Op] = []
  let mut pos : Int32 = 1
  let mut out_idx : Int32 = 2
  for kind in simd_s4f_narrow_kinds() {
    child_ops.push(t_op(pos, V128Narrow(kind, t_v(0), t_v(1), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  for kind in simd_s4f_extadd_kinds() {
    child_ops.push(t_op(pos, V128ExtAddPairwise(kind, t_v(0), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  for kind in simd_s4f_extend_kinds() {
    child_ops.push(t_op(pos, V128Extend(kind, t_v(0), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  for kind in simd_s4f_extmul_kinds() {
    child_ops.push(t_op(pos, V128ExtMul(kind, t_v(0), t_v(1), t_v(out_idx))))
    pos = pos + 1
    out_idx = out_idx + 1
  }
  child_ops.push(t_op(pos, V128Dot(t_v(0), t_v(1), t_v(out_idx))))
  assert_eq(child_ops.length(), 33)
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [V128, V128]
  for _i = 0; _i < 33; _i = _i + 1 {
    values.push(V128)
  }
  let f = t_func(
    [V128, V128],
    [],
    values,
    t_body([], [t_op(34, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s4f-pure-movable")
}

// ---------------------------------------------------------------------------
// S5a: f32x4 / f64x2 浮動小数点命令 36 命令。
// ---------------------------------------------------------------------------

///|
/// S5a の f32x4 単項演算 7 kind（abs/neg/sqrt/ceil/floor/trunc/nearest）。
fn simd_s5a_f32_un_ops() -> Array[F32UnOp] {
  [Abs, Neg, Sqrt, Ceil, Floor, Trunc, Nearest]
}

///|
/// S5a の f64x2 単項演算 7 kind（f32x4 と同じ順）。
fn simd_s5a_f64_un_ops() -> Array[F64UnOp] {
  [Abs, Neg, Sqrt, Ceil, Floor, Trunc, Nearest]
}

///|
/// S5a の f32x4 二項演算 8 kind（add/sub/mul/div/min/max/pmin/pmax）。
fn simd_s5a_f32_bin_ops() -> Array[F32BinOp] {
  [Add, Sub, Mul, Div, Min, Max, Pmin, Pmax]
}

///|
/// S5a の f64x2 二項演算 8 kind（f32x4 と同じ順）。
fn simd_s5a_f64_bin_ops() -> Array[F64BinOp] {
  [Add, Sub, Mul, Div, Min, Max, Pmin, Pmax]
}

///|
/// S5a の単項 mnemonic（f32x4 7 → f64x2 7 の順）。
fn simd_s5a_un_names() -> Array[String] {
  [
    "f32x4.abs", "f32x4.neg", "f32x4.sqrt", "f32x4.ceil", "f32x4.floor", "f32x4.trunc",
    "f32x4.nearest", "f64x2.abs", "f64x2.neg", "f64x2.sqrt", "f64x2.ceil", "f64x2.floor",
    "f64x2.trunc", "f64x2.nearest",
  ]
}

///|
/// S5a の二項 mnemonic（f32x4 8 → f64x2 8 の順）。
fn simd_s5a_bin_names() -> Array[String] {
  [
    "f32x4.add", "f32x4.sub", "f32x4.mul", "f32x4.div", "f32x4.min", "f32x4.max",
    "f32x4.pmin", "f32x4.pmax", "f64x2.add", "f64x2.sub", "f64x2.mul", "f64x2.div",
    "f64x2.min", "f64x2.max", "f64x2.pmin", "f64x2.pmax",
  ]
}

///|
test "ssa simd S5a: F32/F64 un/bin enums have 30 distinct wasm mnemonics" {
  let actual : Array[String] = []
  for op in simd_s5a_f32_un_ops() {
    actual.push(op.mnemonic())
  }
  for op in simd_s5a_f64_un_ops() {
    actual.push(op.mnemonic())
  }
  for op in simd_s5a_f32_bin_ops() {
    actual.push(op.mnemonic())
  }
  for op in simd_s5a_f64_bin_ops() {
    actual.push(op.mnemonic())
  }
  let names : Array[String] = []
  for name in simd_s5a_un_names() {
    names.push(name)
  }
  for name in simd_s5a_bin_names() {
    names.push(name)
  }
  assert_eq(actual.length(), 30)
  assert_eq(names.length(), 30)
  assert_eq(actual, names)
  // 30 個が互いに異なる。
  for i = 0; i < 30; i = i + 1 {
    for j = i + 1; j < 30; j = j + 1 {
      assert_true(names[i] != names[j])
    }
  }
  // shape と演算の対応を個別に確認する。
  assert_eq(simd_s5a_f32_un_ops()[0].mnemonic(), "f32x4.abs")
  assert_eq(simd_s5a_f32_un_ops()[6].mnemonic(), "f32x4.nearest")
  assert_eq(simd_s5a_f64_un_ops()[2].mnemonic(), "f64x2.sqrt")
  assert_eq(simd_s5a_f64_un_ops()[3].mnemonic(), "f64x2.ceil")
  assert_eq(simd_s5a_f32_bin_ops()[6].mnemonic(), "f32x4.pmin")
  assert_eq(simd_s5a_f32_bin_ops()[7].mnemonic(), "f32x4.pmax")
  assert_eq(simd_s5a_f64_bin_ops()[3].mnemonic(), "f64x2.div")
  assert_eq(simd_s5a_f64_bin_ops()[7].mnemonic(), "f64x2.pmax")
}

///|
test "ssa simd S5a: builder splat/extract_lane/replace_lane dump golden" {
  // splat: f32x4.splat / f64x2.splat。
  let splat = Builder::new([F32, F64], [V128, V128], [])
  splat.local_get(0)
  splat.v128_f32x4_splat()
  splat.local_get(1)
  splat.v128_f64x2_splat()
  splat.fallthrough()
  let sf = splat.finish()
  expect_verify_ok(sf, "simd-s5a-splat-golden")
  let splat_expected = "func params=[f32, f64] results=[v128, v128] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1: param : f64\n" +
    "  v2 = f32x4.splat v0 : v128\n" +
    "  v3 = f64x2.splat v1 : v128\n" +
    "  yield v2, v3\n"
  assert_eq(dump(sf), splat_expected)

  // extract_lane: 出力型が f32 / f64 になる。
  let extract = Builder::new([V128], [F32, F64], [])
  extract.local_get(0)
  extract.v128_f32x4_extract_lane(2)
  extract.local_get(0)
  extract.v128_f64x2_extract_lane(1)
  extract.fallthrough()
  let ef = extract.finish()
  expect_verify_ok(ef, "simd-s5a-extract-golden")
  let extract_expected = "func params=[v128] results=[f32, f64] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = f32x4.extract_lane 2 v0 : f32\n" +
    "  v2 = f64x2.extract_lane 1 v0 : f64\n" +
    "  yield v1, v2\n"
  assert_eq(dump(ef), extract_expected)

  // replace_lane: (value, replacement, lane) の順で描画する。
  let replace = Builder::new([V128, F32, F64], [V128, V128], [])
  replace.local_get(0)
  replace.local_get(1)
  replace.v128_f32x4_replace_lane(1)
  replace.local_get(0)
  replace.local_get(2)
  replace.v128_f64x2_replace_lane(0)
  replace.fallthrough()
  let rf = replace.finish()
  expect_verify_ok(rf, "simd-s5a-replace-golden")
  let replace_expected = "func params=[v128, f32, f64] results=[v128, v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : f32\n" +
    "  v2: param : f64\n" +
    "  v3 = f32x4.replace_lane 1 v0, v1 : v128\n" +
    "  v4 = f64x2.replace_lane 0 v0, v2 : v128\n" +
    "  yield v3, v4\n"
  assert_eq(dump(rf), replace_expected)
}

///|
test "ssa simd S5a: builder un/bin dump golden" {
  // 単項 14（f32x4 7 → f64x2 7）。
  let un = Builder::new([V128], [V128], [])
  for op in simd_s5a_f32_un_ops() {
    un.local_get(0)
    un.v128_f32x4_un(op)
  }
  for op in simd_s5a_f64_un_ops() {
    un.local_get(0)
    un.v128_f64x2_un(op)
  }
  un.fallthrough()
  let uf = un.finish()
  expect_verify_ok(uf, "simd-s5a-un-golden")
  let names = simd_s5a_un_names()
  let sb = StringBuilder()
  sb.write_string("func params=[v128] results=[v128] locals=[]\n")
  sb.write_string("  v0: param : v128\n")
  for i, name in names {
    sb.write_string("  v\{i + 1} = \{name} v0 : v128\n")
  }
  sb.write_string("  yield v14\n")
  assert_eq(dump(uf), sb.to_string())

  // 二項 16（f32x4 8 → f64x2 8）。
  let bin = Builder::new([V128, V128], [V128], [])
  for op in simd_s5a_f32_bin_ops() {
    bin.local_get(0)
    bin.local_get(1)
    bin.v128_f32x4_bin(op)
  }
  for op in simd_s5a_f64_bin_ops() {
    bin.local_get(0)
    bin.local_get(1)
    bin.v128_f64x2_bin(op)
  }
  bin.fallthrough()
  let bf = bin.finish()
  expect_verify_ok(bf, "simd-s5a-bin-golden")
  let bnames = simd_s5a_bin_names()
  let bsb = StringBuilder()
  bsb.write_string("func params=[v128, v128] results=[v128] locals=[]\n")
  bsb.write_string("  v0: param : v128\n")
  bsb.write_string("  v1: param : v128\n")
  for i, name in bnames {
    bsb.write_string("  v\{i + 2} = \{name} v0, v1 : v128\n")
  }
  bsb.write_string("  yield v17\n")
  assert_eq(dump(bf), bsb.to_string())
}

///|
test "ssa simd S5a: dump rows match the contract examples" {
  let b = Builder::new([V128, V128, F32, F64], [V128], [])
  // v0/v1 = v128, v2 = f32, v3 = f64。
  b.local_get(0)
  b.local_get(1)
  b.v128_f32x4_bin(Add)
  b.local_get(0)
  b.v128_f32x4_extract_lane(2)
  b.local_get(2)
  b.v128_f32x4_splat()
  b.local_get(0)
  b.local_get(2)
  b.v128_f32x4_replace_lane(1)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s5a-contract-rows")
  let d = dump(f)
  assert_true(d.contains("v4 = f32x4.add v0, v1 : v128\n"))
  assert_true(d.contains("v5 = f32x4.extract_lane 2 v0 : f32\n"))
  assert_true(d.contains("v6 = f32x4.splat v2 : v128\n"))
  assert_true(d.contains("v7 = f32x4.replace_lane 1 v0, v2 : v128\n"))
}

///|
test "ssa simd S5a: verifier accepts hand-built valid IR for all 10 op kinds" {
  // params: v0 v128, v1 v128, v2 f32, v3 f64。
  // values: v4 v128, v5 v128, v6 f32, v7 f64, v8 v128, v9 v128,
  //         v10 v128, v11 v128, v12 v128, v13 v128。
  let f = t_func(
    [V128, V128, F32, F64],
    [V128],
    [
      V128,
      V128,
      F32,
      F64,
      V128,
      V128,
      F32,
      F64,
      V128,
      V128,
      V128,
      V128,
      V128,
      V128,
    ],
    t_body(
      [V128],
      [
        t_op(0, F32x4Splat(t_v(2), t_v(4))),
        t_op(1, F64x2Splat(t_v(3), t_v(5))),
        t_op(2, F32x4ExtractLane(3, t_v(0), t_v(6))),
        t_op(3, F64x2ExtractLane(1, t_v(0), t_v(7))),
        t_op(4, F32x4ReplaceLane(3, t_v(0), t_v(2), t_v(8))),
        t_op(5, F64x2ReplaceLane(1, t_v(0), t_v(3), t_v(9))),
        t_op(6, F32x4Un(Abs, t_v(0), t_v(10))),
        t_op(7, F64x2Un(Nearest, t_v(0), t_v(11))),
        t_op(8, F32x4Bin(Pmin, t_v(0), t_v(1), t_v(12))),
        t_op(9, F64x2Bin(Pmax, t_v(0), t_v(1), t_v(13))),
      ],
      Yield([t_v(13)]),
    ),
  )
  expect_verify_ok(f, "simd-s5a-hand-built")
}

///|
test "ssa simd S5a: builder rejects out-of-range lanes" {
  // f32x4.extract_lane: 0..3。
  let e32 = Builder::new([V128], [F32], [])
  e32.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f32-lane4", fn() raise BuildError {
    e32.v128_f32x4_extract_lane(4)
  })
  let e32n = Builder::new([V128], [F32], [])
  e32n.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f32-lane-neg", fn() raise BuildError {
    e32n.v128_f32x4_extract_lane(-1)
  })
  let mut msg = ""
  let e32m = Builder::new([V128], [F32], [])
  e32m.local_get(0)
  try {
    e32m.v128_f32x4_extract_lane(4)
    abort("expected BuildError")
  } catch {
    BuildError(kind, m) => {
      assert_eq(kind, TypeMismatch)
      msg = m
    }
  }
  assert_true(msg.contains("f32x4.extract_lane lane 4 out of range 0..3"))

  // f64x2.extract_lane: 0..1。
  let e64 = Builder::new([V128], [F64], [])
  e64.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f64-lane2", fn() raise BuildError {
    e64.v128_f64x2_extract_lane(2)
  })
  let e64n = Builder::new([V128], [F64], [])
  e64n.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f64-lane-neg", fn() raise BuildError {
    e64n.v128_f64x2_extract_lane(-1)
  })

  // f32x4.replace_lane: 0..3。
  let r32 = Builder::new([V128, F32], [V128], [])
  r32.local_get(0)
  r32.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f32-lane4", fn() raise BuildError {
    r32.v128_f32x4_replace_lane(4)
  })
  let r32n = Builder::new([V128, F32], [V128], [])
  r32n.local_get(0)
  r32n.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f32-lane-neg", fn() raise BuildError {
    r32n.v128_f32x4_replace_lane(-1)
  })

  // f64x2.replace_lane: 0..1。
  let r64 = Builder::new([V128, F64], [V128], [])
  r64.local_get(0)
  r64.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f64-lane2", fn() raise BuildError {
    r64.v128_f64x2_replace_lane(2)
  })
  let r64n = Builder::new([V128, F64], [V128], [])
  r64n.local_get(0)
  r64n.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f64-lane-neg", fn() raise BuildError {
    r64n.v128_f64x2_replace_lane(-1)
  })
}

///|
test "ssa simd S5a: builder rejects operand type mismatches and underflow" {
  // splat: f32x4 は f32、f64x2 は f64 を要求する。
  let s32_bad = Builder::new([F64], [V128], [])
  s32_bad.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-splat-f32-from-f64", fn() raise BuildError {
    s32_bad.v128_f32x4_splat()
  })
  let s64_bad = Builder::new([F32], [V128], [])
  s64_bad.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-splat-f64-from-f32", fn() raise BuildError {
    s64_bad.v128_f64x2_splat()
  })
  let s32_bad2 = Builder::new([V128], [V128], [])
  s32_bad2.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-splat-f32-from-v128", fn() raise BuildError {
    s32_bad2.v128_f32x4_splat()
  })
  let s64_bad2 = Builder::new([V128], [V128], [])
  s64_bad2.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-splat-f64-from-v128", fn() raise BuildError {
    s64_bad2.v128_f64x2_splat()
  })

  // extract_lane: v が f32 / f64 / i32 では型不一致。
  let ex32 = Builder::new([F32], [F32], [])
  ex32.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f32-from-f32", fn() raise BuildError {
    ex32.v128_f32x4_extract_lane(0)
  })
  let ex64 = Builder::new([F64], [F64], [])
  ex64.local_get(0)
  expect_build_error(TypeMismatch, "simd-s5a-extract-f64-from-f64", fn() raise BuildError {
    ex64.v128_f64x2_extract_lane(0)
  })

  // replace_lane: vec / scalar の型不一致。
  let rp_vec = Builder::new([F32, F32], [V128], [])
  rp_vec.local_get(0)
  rp_vec.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f32-vec", fn() raise BuildError {
    rp_vec.v128_f32x4_replace_lane(0)
  })
  let rp_scalar = Builder::new([V128, F64], [V128], [])
  rp_scalar.local_get(0)
  rp_scalar.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f32-scalar-f64", fn() raise BuildError {
    rp_scalar.v128_f32x4_replace_lane(0)
  })
  let rp64_scalar = Builder::new([V128, F32], [V128], [])
  rp64_scalar.local_get(0)
  rp64_scalar.local_get(1)
  expect_build_error(TypeMismatch, "simd-s5a-replace-f64-scalar-f32", fn() raise BuildError {
    rp64_scalar.v128_f64x2_replace_lane(0)
  })

  // 単項: v が i32 では型不一致（14 演算すべて）。
  for op in simd_s5a_f32_un_ops() {
    let bad = Builder::new([I32], [V128], [])
    bad.local_get(0)
    expect_build_error(TypeMismatch, "simd-s5a-un-f32-from-i32", fn() raise BuildError {
      bad.v128_f32x4_un(op)
    })
  }
  for op in simd_s5a_f64_un_ops() {
    let bad = Builder::new([F32], [V128], [])
    bad.local_get(0)
    expect_build_error(TypeMismatch, "simd-s5a-un-f64-from-f32", fn() raise BuildError {
      bad.v128_f64x2_un(op)
    })
  }

  // 二項: a / b が i32 では型不一致（16 演算すべて、両側）。
  for op in simd_s5a_f32_bin_ops() {
    let bad_a = Builder::new([I32, V128], [V128], [])
    bad_a.local_get(0)
    bad_a.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5a-bin-f32-bad-a", fn() raise BuildError {
      bad_a.v128_f32x4_bin(op)
    })
    let bad_b = Builder::new([V128, I32], [V128], [])
    bad_b.local_get(0)
    bad_b.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5a-bin-f32-bad-b", fn() raise BuildError {
      bad_b.v128_f32x4_bin(op)
    })
  }
  for op in simd_s5a_f64_bin_ops() {
    let bad_a = Builder::new([I32, V128], [V128], [])
    bad_a.local_get(0)
    bad_a.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5a-bin-f64-bad-a", fn() raise BuildError {
      bad_a.v128_f64x2_bin(op)
    })
    let bad_b = Builder::new([V128, I32], [V128], [])
    bad_b.local_get(0)
    bad_b.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5a-bin-f64-bad-b", fn() raise BuildError {
      bad_b.v128_f64x2_bin(op)
    })
  }

  // オペランド不足は StackUnderflow。
  let empty_splat = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s5a-splat-empty", fn() raise BuildError {
    empty_splat.v128_f32x4_splat()
  })
  let empty_extract = Builder::new([], [F32], [])
  expect_build_error(StackUnderflow, "simd-s5a-extract-empty", fn() raise BuildError {
    empty_extract.v128_f64x2_extract_lane(0)
  })
  let one_replace = Builder::new([F32], [V128], [])
  one_replace.local_get(0)
  expect_build_error(StackUnderflow, "simd-s5a-replace-one", fn() raise BuildError {
    one_replace.v128_f32x4_replace_lane(0)
  })
  let empty_un = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s5a-un-empty", fn() raise BuildError {
    empty_un.v128_f64x2_un(Abs)
  })
  let one_bin = Builder::new([V128], [V128], [])
  one_bin.local_get(0)
  expect_build_error(StackUnderflow, "simd-s5a-bin-one", fn() raise BuildError {
    one_bin.v128_f32x4_bin(Add)
  })
}

///|
test "ssa simd S5a: verifier rejects type and lane violations with mnemonic messages" {
  // splat: scalar が v128 / f32（f64x2 は f64 期待）。
  let splat_bad = verify(
    t_func(
      [V128],
      [V128],
      [V128, V128],
      t_body([V128], [t_op(0, F32x4Splat(t_v(0), t_v(1)))], Yield([t_v(1)])),
    ),
  )
  assert_true(splat_bad.length() > 0)
  assert_eq(splat_bad[0].code, TypeMismatch)
  assert_true(
    splat_bad[0].message.contains(
      "f32x4.splat scalar: value 0 has type v128, expected f32",
    ),
  )
  let splat64_bad = verify(
    t_func(
      [F32],
      [V128],
      [F32, V128],
      t_body([V128], [t_op(0, F64x2Splat(t_v(0), t_v(1)))], Yield([t_v(1)])),
    ),
  )
  assert_true(splat64_bad.length() > 0)
  assert_eq(splat64_bad[0].code, TypeMismatch)
  assert_true(
    splat64_bad[0].message.contains(
      "f64x2.splat scalar: value 0 has type f32, expected f64",
    ),
  )

  // extract_lane: lane 範囲外（f32x4 4 / f64x2 2）と負値。
  let extract_lane_bad = verify(
    t_func(
      [V128],
      [F32],
      [V128, F32],
      t_body(
        [F32],
        [t_op(0, F32x4ExtractLane(4, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extract_lane_bad.length() > 0)
  assert_eq(extract_lane_bad[0].code, TypeMismatch)
  assert_true(
    extract_lane_bad[0].message.contains(
      "f32x4.extract_lane lane 4 out of range 0..3",
    ),
  )
  let extract64_lane_bad = verify(
    t_func(
      [V128],
      [F64],
      [V128, F64],
      t_body(
        [F64],
        [t_op(0, F64x2ExtractLane(2, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extract64_lane_bad.length() > 0)
  assert_eq(extract64_lane_bad[0].code, TypeMismatch)
  assert_true(
    extract64_lane_bad[0].message.contains(
      "f64x2.extract_lane lane 2 out of range 0..1",
    ),
  )
  let extract_neg_bad = verify(
    t_func(
      [V128],
      [F32],
      [V128, F32],
      t_body(
        [F32],
        [t_op(0, F32x4ExtractLane(-1, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extract_neg_bad.length() > 0)
  assert_eq(extract_neg_bad[0].code, TypeMismatch)
  assert_true(
    extract_neg_bad[0].message.contains(
      "f32x4.extract_lane lane -1 out of range 0..3",
    ),
  )

  // replace_lane: lane 範囲外（f32x4 4 / f64x2 2）。
  let replace_lane_bad = verify(
    t_func(
      [V128, F32],
      [V128],
      [V128, F32, V128],
      t_body(
        [V128],
        [t_op(0, F32x4ReplaceLane(4, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(replace_lane_bad.length() > 0)
  assert_eq(replace_lane_bad[0].code, TypeMismatch)
  assert_true(
    replace_lane_bad[0].message.contains(
      "f32x4.replace_lane lane 4 out of range 0..3",
    ),
  )
  let replace64_lane_bad = verify(
    t_func(
      [V128, F64],
      [V128],
      [V128, F64, V128],
      t_body(
        [V128],
        [t_op(0, F64x2ReplaceLane(2, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(replace64_lane_bad.length() > 0)
  assert_eq(replace64_lane_bad[0].code, TypeMismatch)
  assert_true(
    replace64_lane_bad[0].message.contains(
      "f64x2.replace_lane lane 2 out of range 0..1",
    ),
  )

  // extract_lane: 入力型・出力型の不正。
  let extract_in_bad = verify(
    t_func(
      [F32],
      [F32],
      [F32, F32],
      t_body(
        [F32],
        [t_op(0, F32x4ExtractLane(0, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extract_in_bad.length() > 0)
  assert_eq(extract_in_bad[0].code, TypeMismatch)
  assert_true(
    extract_in_bad[0].message.contains(
      "f32x4.extract_lane v: value 0 has type f32, expected v128",
    ),
  )
  let extract_out_bad = verify(
    t_func(
      [V128],
      [V128],
      [V128, V128],
      t_body(
        [V128],
        [t_op(0, F32x4ExtractLane(0, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(extract_out_bad.length() > 0)
  assert_eq(extract_out_bad[0].code, TypeMismatch)
  assert_true(
    extract_out_bad[0].message.contains(
      "f32x4.extract_lane: output value 1 has type v128, expected f32",
    ),
  )

  // replace_lane: scalar 型・vec 型の不正。
  let replace_scalar_bad = verify(
    t_func(
      [V128, F64],
      [V128],
      [V128, F64, V128],
      t_body(
        [V128],
        [t_op(0, F32x4ReplaceLane(0, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(replace_scalar_bad.length() > 0)
  assert_eq(replace_scalar_bad[0].code, TypeMismatch)
  assert_true(
    replace_scalar_bad[0].message.contains(
      "f32x4.replace_lane scalar: value 1 has type f64, expected f32",
    ),
  )
  let replace_vec_bad = verify(
    t_func(
      [F32, F32],
      [V128],
      [F32, F32, V128],
      t_body(
        [V128],
        [t_op(0, F64x2ReplaceLane(0, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(replace_vec_bad.length() > 0)
  assert_eq(replace_vec_bad[0].code, TypeMismatch)
  assert_true(
    replace_vec_bad[0].message.contains(
      "f64x2.replace_lane v: value 0 has type f32, expected v128",
    ),
  )

  // 単項: v 型・out 型の不正。
  let un_bad = verify(
    t_func(
      [I32],
      [V128],
      [I32, V128],
      t_body([V128], [t_op(0, F32x4Un(Abs, t_v(0), t_v(1)))], Yield([t_v(1)])),
    ),
  )
  assert_true(un_bad.length() > 0)
  assert_eq(un_bad[0].code, TypeMismatch)
  assert_true(
    un_bad[0].message.contains(
      "f32x4.abs v: value 0 has type i32, expected v128",
    ),
  )
  let un64_out_bad = verify(
    t_func(
      [V128],
      [F32],
      [V128, F32],
      t_body(
        [F32],
        [t_op(0, F64x2Un(Nearest, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(un64_out_bad.length() > 0)
  assert_eq(un64_out_bad[0].code, TypeMismatch)
  assert_true(
    un64_out_bad[0].message.contains(
      "f64x2.nearest: output value 1 has type f32, expected v128",
    ),
  )

  // 二項: a / b / out 型の不正。
  let bin_a_bad = verify(
    t_func(
      [I32, V128],
      [V128],
      [I32, V128, V128],
      t_body(
        [V128],
        [t_op(0, F32x4Bin(Add, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bin_a_bad.length() > 0)
  assert_eq(bin_a_bad[0].code, TypeMismatch)
  assert_true(
    bin_a_bad[0].message.contains(
      "f32x4.add a: value 0 has type i32, expected v128",
    ),
  )
  let bin_b_bad = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, F64x2Bin(Pmax, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bin_b_bad.length() > 0)
  assert_eq(bin_b_bad[0].code, TypeMismatch)
  assert_true(
    bin_b_bad[0].message.contains(
      "f64x2.pmax b: value 1 has type i32, expected v128",
    ),
  )
  let bin_out_bad = verify(
    t_func(
      [V128, V128],
      [F32],
      [V128, V128, F32],
      t_body(
        [F32],
        [t_op(0, F32x4Bin(Div, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bin_out_bad.length() > 0)
  assert_eq(bin_out_bad[0].code, TypeMismatch)
  assert_true(
    bin_out_bad[0].message.contains(
      "f32x4.div: output value 2 has type f32, expected v128",
    ),
  )
}

///|
/// S5a の float SIMD 10 op は pure（may_trap=false、副作用なし、nan=true）で
/// movable（orders_ops=false）。
fn simd_s5a_expect_float_pure(e : Effect) -> Unit raise {
  assert_true(!e.may_trap)
  assert_true(!e.reads_memory)
  assert_true(!e.writes_memory)
  assert_true(!e.writes_local)
  assert_true(!e.reads_global)
  assert_true(!e.writes_global)
  assert_true(!e.reads_table)
  assert_true(!e.writes_table)
  assert_true(!e.calls)
  assert_true(!e.host_reentry)
  assert_true(!e.sync)
  assert_true(!e.control)
  assert_true(e.nan)
  assert_true(!e.orders_ops())
}

///|
test "ssa simd S5a: op_effect is pure (nan=true) and movable for all 10 op kinds" {
  let ops : Array[OpKind] = [
    F32x4Splat(t_v(0), t_v(1)),
    F64x2Splat(t_v(0), t_v(1)),
    F32x4ExtractLane(0, t_v(0), t_v(1)),
    F64x2ExtractLane(1, t_v(0), t_v(1)),
    F32x4ReplaceLane(0, t_v(0), t_v(1), t_v(2)),
    F64x2ReplaceLane(1, t_v(0), t_v(1), t_v(2)),
    F32x4Un(Abs, t_v(0), t_v(1)),
    F64x2Un(Nearest, t_v(0), t_v(1)),
    F32x4Bin(Pmin, t_v(0), t_v(1), t_v(2)),
    F64x2Bin(Pmax, t_v(0), t_v(1), t_v(2)),
  ]
  assert_eq(ops.length(), 10)
  for kind in ops {
    simd_s5a_expect_float_pure(op_effect(kind))
  }
}

///|
/// 純粋 op は movable。子領域内の S5a 10 op（pos=1..10）は親の制御 op
/// （Block, pos=11）の後でも効果順序違反にならない。
test "ssa simd S5a: verifier treats all 10 ops as pure movable across regions" {
  let child_ops : Array[Op] = [
    t_op(1, F32x4Splat(t_v(0), t_v(4))),
    t_op(2, F64x2Splat(t_v(1), t_v(5))),
    t_op(3, F32x4ExtractLane(2, t_v(2), t_v(6))),
    t_op(4, F64x2ExtractLane(1, t_v(3), t_v(7))),
    t_op(5, F32x4ReplaceLane(1, t_v(2), t_v(0), t_v(8))),
    t_op(6, F64x2ReplaceLane(0, t_v(3), t_v(1), t_v(9))),
    t_op(7, F32x4Un(Abs, t_v(4), t_v(10))),
    t_op(8, F64x2Un(Sqrt, t_v(5), t_v(11))),
    t_op(9, F32x4Bin(Add, t_v(4), t_v(8), t_v(12))),
    t_op(10, F64x2Bin(Div, t_v(5), t_v(9), t_v(13))),
  ]
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [
    F32,
    F64,
    V128,
    V128,
    V128,
    V128,
    F32,
    F64,
    V128,
    V128,
    V128,
    V128,
    V128,
    V128,
  ]
  let f = t_func(
    [F32, F64, V128, V128],
    [],
    values,
    t_body([], [t_op(11, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s5a-pure-movable")
}

// ---------------------------------------------------------------------------
// S5b: f32x4 / f64x2 浮動小数点比較・変換 22 命令。
// ---------------------------------------------------------------------------

///|
/// S5b の比較演算子 6 種（eq/ne/lt/gt/le/ge）。
fn simd_s5b_cmp_ops() -> Array[FloatCmpOp] {
  [Eq, Ne, Lt, Gt, Le, Ge]
}

///|
/// S5b の変換 10 種（demote/promote 2 → trunc_sat_f32x4 2 →
/// convert_i32x4 2 → trunc_sat_f64x2 2 → convert_low_i32x4 2）。
fn simd_s5b_convert_kinds() -> Array[V128ConvertKind] {
  [
    F32x4DemoteF64x2Zero,
    F64x2PromoteLowF32x4,
    I32x4TruncSatF32x4S,
    I32x4TruncSatF32x4U,
    F32x4ConvertI32x4S,
    F32x4ConvertI32x4U,
    I32x4TruncSatF64x2SZero,
    I32x4TruncSatF64x2UZero,
    F64x2ConvertLowI32x4S,
    F64x2ConvertLowI32x4U,
  ]
}

///|
/// S5b の比較 12 mnemonic（f32x4 6 → f64x2 6 の順）。
fn simd_s5b_cmp_names() -> Array[String] {
  [
    "f32x4.eq", "f32x4.ne", "f32x4.lt", "f32x4.gt", "f32x4.le", "f32x4.ge", "f64x2.eq",
    "f64x2.ne", "f64x2.lt", "f64x2.gt", "f64x2.le", "f64x2.ge",
  ]
}

///|
/// S5b の変換 10 mnemonic（subopcode と同じ順）。
fn simd_s5b_convert_names() -> Array[String] {
  [
    "f32x4.demote_f64x2_zero", "f64x2.promote_low_f32x4", "i32x4.trunc_sat_f32x4_s",
    "i32x4.trunc_sat_f32x4_u", "f32x4.convert_i32x4_s", "f32x4.convert_i32x4_u",
    "i32x4.trunc_sat_f64x2_s_zero", "i32x4.trunc_sat_f64x2_u_zero", "f64x2.convert_low_i32x4_s",
    "f64x2.convert_low_i32x4_u",
  ]
}

///|
test "ssa simd S5b: FloatCmpOp/V128ConvertKind enums have 22 distinct wasm mnemonics" {
  let op_names : Array[String] = ["eq", "ne", "lt", "gt", "le", "ge"]
  let ops = simd_s5b_cmp_ops()
  assert_eq(ops.length(), 6)
  let actual : Array[String] = []
  for i, op in ops {
    assert_eq(op.name(), op_names[i])
    actual.push(op.f32x4_mnemonic())
  }
  for op in ops {
    actual.push(op.f64x2_mnemonic())
  }
  let kinds = simd_s5b_convert_kinds()
  assert_eq(kinds.length(), 10)
  for kind in kinds {
    actual.push(kind.name())
  }
  let names : Array[String] = []
  for name in simd_s5b_cmp_names() {
    names.push(name)
  }
  for name in simd_s5b_convert_names() {
    names.push(name)
  }
  assert_eq(actual.length(), 22)
  assert_eq(names.length(), 22)
  assert_eq(actual, names)
  // 22 個が互いに異なる。
  for i = 0; i < 22; i = i + 1 {
    for j = i + 1; j < 22; j = j + 1 {
      assert_true(names[i] != names[j])
    }
  }
  // shape と演算子の対応を個別に確認する。
  assert_eq(ops[0].f32x4_mnemonic(), "f32x4.eq")
  assert_eq(ops[5].f32x4_mnemonic(), "f32x4.ge")
  assert_eq(ops[1].f64x2_mnemonic(), "f64x2.ne")
  assert_eq(ops[4].f64x2_mnemonic(), "f64x2.le")
  assert_eq(kinds[0].name(), "f32x4.demote_f64x2_zero")
  assert_eq(kinds[1].name(), "f64x2.promote_low_f32x4")
  assert_eq(kinds[2].name(), "i32x4.trunc_sat_f32x4_s")
  assert_eq(kinds[3].name(), "i32x4.trunc_sat_f32x4_u")
  assert_eq(kinds[4].name(), "f32x4.convert_i32x4_s")
  assert_eq(kinds[5].name(), "f32x4.convert_i32x4_u")
  assert_eq(kinds[6].name(), "i32x4.trunc_sat_f64x2_s_zero")
  assert_eq(kinds[7].name(), "i32x4.trunc_sat_f64x2_u_zero")
  assert_eq(kinds[8].name(), "f64x2.convert_low_i32x4_s")
  assert_eq(kinds[9].name(), "f64x2.convert_low_i32x4_u")
}

///|
test "ssa simd S5b: builder cmp/convert dump golden" {
  // 比較 12（f32x4 6 → f64x2 6）。結果は v128 の lane マスク。
  let cmp = Builder::new([V128, V128], [V128], [])
  for op in simd_s5b_cmp_ops() {
    cmp.local_get(0)
    cmp.local_get(1)
    cmp.v128_f32x4_cmp(op)
  }
  for op in simd_s5b_cmp_ops() {
    cmp.local_get(0)
    cmp.local_get(1)
    cmp.v128_f64x2_cmp(op)
  }
  cmp.fallthrough()
  let cf = cmp.finish()
  expect_verify_ok(cf, "simd-s5b-cmp-golden")
  let cnames = simd_s5b_cmp_names()
  let csb = StringBuilder()
  csb.write_string("func params=[v128, v128] results=[v128] locals=[]\n")
  csb.write_string("  v0: param : v128\n")
  csb.write_string("  v1: param : v128\n")
  for i, name in cnames {
    csb.write_string("  v\{i + 2} = \{name} v0, v1 : v128\n")
  }
  csb.write_string("  yield v13\n")
  assert_eq(dump(cf), csb.to_string())

  // 変換 10（入力 v0、出力 v1..v10）。
  let conv = Builder::new([V128], [V128], [])
  for kind in simd_s5b_convert_kinds() {
    conv.local_get(0)
    conv.v128_convert(kind)
  }
  conv.fallthrough()
  let vf = conv.finish()
  expect_verify_ok(vf, "simd-s5b-convert-golden")
  let vnames = simd_s5b_convert_names()
  let vsb = StringBuilder()
  vsb.write_string("func params=[v128] results=[v128] locals=[]\n")
  vsb.write_string("  v0: param : v128\n")
  for i, name in vnames {
    vsb.write_string("  v\{i + 1} = \{name} v0 : v128\n")
  }
  vsb.write_string("  yield v10\n")
  assert_eq(dump(vf), vsb.to_string())
}

///|
test "ssa simd S5b: dump rows match the contract examples" {
  let b = Builder::new([V128, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_f32x4_cmp(Eq)
  b.local_get(0)
  b.v128_convert(F32x4ConvertI32x4S)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s5b-contract-rows")
  let d = dump(f)
  assert_true(d.contains("v2 = f32x4.eq v0, v1 : v128\n"))
  assert_true(d.contains("v3 = f32x4.convert_i32x4_s v0 : v128\n"))
}

///|
test "ssa simd S5b: builder stack order and operand/type checks" {
  // cmp は [a, b]（b が上）を pop し、IR では (a, b, out) の順に保持する。
  let b = Builder::new([V128, V128], [V128], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_f32x4_cmp(Ge)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "simd-s5b-order")
  match f.body.ops[0].kind {
    F32x4Cmp(got, a, b2, out) => {
      assert_eq(got, Ge)
      assert_eq(a.index, 0)
      assert_eq(b2.index, 1)
      assert_eq(out.index, 2)
    }
    _ => abort("simd-s5b-order: expected F32x4Cmp")
  }
  let c = Builder::new([V128], [V128], [])
  c.local_get(0)
  c.v128_convert(F64x2PromoteLowF32x4)
  c.fallthrough()
  let cf = c.finish()
  expect_verify_ok(cf, "simd-s5b-convert-order")
  match cf.body.ops[0].kind {
    V128Convert(kind, v, out) => {
      assert_eq(kind, F64x2PromoteLowF32x4)
      assert_eq(v.index, 0)
      assert_eq(out.index, 1)
    }
    _ => abort("simd-s5b-convert-order: expected V128Convert")
  }

  // 比較 12: a / b が v128 でなければ TypeMismatch。
  for op in simd_s5b_cmp_ops() {
    let bad32_a = Builder::new([I32, V128], [V128], [])
    bad32_a.local_get(0)
    bad32_a.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5b-cmp32-a", fn() raise BuildError {
      bad32_a.v128_f32x4_cmp(op)
    })
    let bad32_b = Builder::new([V128, I32], [V128], [])
    bad32_b.local_get(0)
    bad32_b.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5b-cmp32-b", fn() raise BuildError {
      bad32_b.v128_f32x4_cmp(op)
    })
    let bad64_a = Builder::new([F64, V128], [V128], [])
    bad64_a.local_get(0)
    bad64_a.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5b-cmp64-a", fn() raise BuildError {
      bad64_a.v128_f64x2_cmp(op)
    })
    let bad64_b = Builder::new([V128, F32], [V128], [])
    bad64_b.local_get(0)
    bad64_b.local_get(1)
    expect_build_error(TypeMismatch, "simd-s5b-cmp64-b", fn() raise BuildError {
      bad64_b.v128_f64x2_cmp(op)
    })
  }
  // 変換 10: 入力が v128 でなければ TypeMismatch。
  for kind in simd_s5b_convert_kinds() {
    let bad = Builder::new([I32], [V128], [])
    bad.local_get(0)
    expect_build_error(TypeMismatch, "simd-s5b-convert-v", fn() raise BuildError {
      bad.v128_convert(kind)
    })
  }
  // オペランド不足は StackUnderflow。
  let empty_cmp = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s5b-cmp-empty", fn() raise BuildError {
    empty_cmp.v128_f64x2_cmp(Eq)
  })
  let one_cmp = Builder::new([V128], [V128], [])
  one_cmp.local_get(0)
  expect_build_error(StackUnderflow, "simd-s5b-cmp-one", fn() raise BuildError {
    one_cmp.v128_f32x4_cmp(Ne)
  })
  let empty_conv = Builder::new([], [V128], [])
  expect_build_error(StackUnderflow, "simd-s5b-convert-empty", fn() raise BuildError {
    empty_conv.v128_convert(I32x4TruncSatF32x4S)
  })
}

///|
test "ssa simd S5b: verifier accepts hand-built valid IR for all 22 ops" {
  let ops : Array[Op] = []
  let values : Array[SType] = [V128, V128]
  for op in simd_s5b_cmp_ops() {
    let out = t_v(values.length())
    ops.push(t_op(ops.length(), F32x4Cmp(op, t_v(0), t_v(1), out)))
    values.push(V128)
  }
  for op in simd_s5b_cmp_ops() {
    let out = t_v(values.length())
    ops.push(t_op(ops.length(), F64x2Cmp(op, t_v(0), t_v(1), out)))
    values.push(V128)
  }
  for kind in simd_s5b_convert_kinds() {
    let out = t_v(values.length())
    ops.push(t_op(ops.length(), V128Convert(kind, t_v(0), out)))
    values.push(V128)
  }
  let last = t_v(values.length() - 1)
  let f = t_func(
    [V128, V128],
    [V128],
    values,
    t_body([V128], ops, Yield([last])),
  )
  expect_verify_ok(f, "simd-s5b-hand-built")
}

///|
test "ssa simd S5b: verifier rejects type violations with mnemonic messages" {
  // F32x4Cmp: a の型不一致。
  let bad_a = verify(
    t_func(
      [F32, V128],
      [V128],
      [F32, V128, V128],
      t_body(
        [V128],
        [t_op(0, F32x4Cmp(Ne, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bad_a.length() > 0)
  assert_eq(bad_a[0].code, TypeMismatch)
  assert_true(
    bad_a[0].message.contains("f32x4.ne a: value 0 has type f32, expected v128"),
  )
  // F64x2Cmp: b の型不一致。
  let bad_b = verify(
    t_func(
      [V128, I32],
      [V128],
      [V128, I32, V128],
      t_body(
        [V128],
        [t_op(0, F64x2Cmp(Ge, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bad_b.length() > 0)
  assert_eq(bad_b[0].code, TypeMismatch)
  assert_true(
    bad_b[0].message.contains("f64x2.ge b: value 1 has type i32, expected v128"),
  )
  // F64x2Cmp: 出力の型不一致。
  let bad_out = verify(
    t_func(
      [V128, V128],
      [F32],
      [V128, V128, F32],
      t_body(
        [F32],
        [t_op(0, F64x2Cmp(Lt, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    ),
  )
  assert_true(bad_out.length() > 0)
  assert_eq(bad_out[0].code, TypeMismatch)
  assert_true(
    bad_out[0].message.contains(
      "f64x2.lt: output value 2 has type f32, expected v128",
    ),
  )
  // V128Convert: 入力の型不一致。
  let bad_conv_in = verify(
    t_func(
      [F32],
      [V128],
      [F32, V128],
      t_body(
        [V128],
        [t_op(0, V128Convert(I32x4TruncSatF32x4S, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(bad_conv_in.length() > 0)
  assert_eq(bad_conv_in[0].code, TypeMismatch)
  assert_true(
    bad_conv_in[0].message.contains(
      "i32x4.trunc_sat_f32x4_s v: value 0 has type f32, expected v128",
    ),
  )
  // V128Convert: 出力の型不一致。
  let bad_conv_out = verify(
    t_func(
      [V128],
      [F32],
      [V128, F32],
      t_body(
        [F32],
        [t_op(0, V128Convert(F32x4DemoteF64x2Zero, t_v(0), t_v(1)))],
        Yield([t_v(1)]),
      ),
    ),
  )
  assert_true(bad_conv_out.length() > 0)
  assert_eq(bad_conv_out[0].code, TypeMismatch)
  assert_true(
    bad_conv_out[0].message.contains(
      "f32x4.demote_f64x2_zero: output value 1 has type f32, expected v128",
    ),
  )
}

///|
/// S5b の 3 op は pure（may_trap=false、副作用なし、nan=true）で movable
/// （orders_ops=false）。
fn simd_s5b_expect_pure(e : Effect) -> Unit raise {
  assert_true(!e.may_trap)
  assert_true(!e.reads_memory)
  assert_true(!e.writes_memory)
  assert_true(!e.writes_local)
  assert_true(!e.reads_global)
  assert_true(!e.writes_global)
  assert_true(!e.reads_table)
  assert_true(!e.writes_table)
  assert_true(!e.calls)
  assert_true(!e.host_reentry)
  assert_true(!e.sync)
  assert_true(!e.control)
  assert_true(e.nan)
  assert_true(!e.orders_ops())
}

///|
test "ssa simd S5b: op_effect is pure (nan=true) and movable for all 22 ops" {
  for op in simd_s5b_cmp_ops() {
    simd_s5b_expect_pure(op_effect(F32x4Cmp(op, t_v(0), t_v(1), t_v(2))))
    simd_s5b_expect_pure(op_effect(F64x2Cmp(op, t_v(0), t_v(1), t_v(2))))
  }
  for kind in simd_s5b_convert_kinds() {
    simd_s5b_expect_pure(op_effect(V128Convert(kind, t_v(0), t_v(1))))
  }
}

///|
/// 純粋 op は movable。子領域内の S5b 3 op は親の制御 op の後でも効果順序
/// 違反にならない。
test "ssa simd S5b: verifier treats all 3 op kinds as pure movable across regions" {
  let child_ops : Array[Op] = [
    t_op(1, F32x4Cmp(Eq, t_v(0), t_v(1), t_v(2))),
    t_op(2, F64x2Cmp(Le, t_v(0), t_v(1), t_v(3))),
    t_op(3, V128Convert(F64x2PromoteLowF32x4, t_v(2), t_v(4))),
  ]
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, child_ops, Yield([]))
  let values : Array[SType] = [V128, V128, V128, V128, V128]
  let f = t_func(
    [V128, V128],
    [],
    values,
    t_body([], [t_op(4, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "simd-s5b-pure-movable")
}
