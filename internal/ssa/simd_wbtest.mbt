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
