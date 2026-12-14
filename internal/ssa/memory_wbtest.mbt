///|
/// Phase 7-memory-1（基本 load/store の SSA）whitebox テスト。
/// 対象: `types.mbt`（MemArg/LoadKind/StoreKind/OpKind/効果）、`builder.mbt`、
/// `verify.mbt`、`dump.mbt`。契約は `docs/ssa/memory-effects.md` §1。

///|
fn m7_memarg(align : Int32, offset : Int32) -> MemArg {
  { align, offset, }
}

///|
fn m7_load_kinds() -> Array[LoadKind] {
  [
    I32Load,
    I64Load,
    F32Load,
    F64Load,
    I32Load8S,
    I32Load8U,
    I32Load16S,
    I32Load16U,
    I64Load8S,
    I64Load8U,
    I64Load16S,
    I64Load16U,
    I64Load32S,
    I64Load32U,
  ]
}

///|
fn m7_store_kinds() -> Array[StoreKind] {
  [
    I32Store,
    I64Store,
    F32Store,
    F64Store,
    I32Store8,
    I32Store16,
    I64Store8,
    I64Store16,
    I64Store32,
  ]
}

///|
fn m7_positions(f : Func) -> Array[Int32] {
  let out : Array[Int32] = []
  for op in f.body.ops {
    out.push(op.pos)
  }
  out
}

///|
fn m7_expect_positions(
  f : Func,
  expected : Array[Int32],
  label : String,
) -> Unit {
  let actual = m7_positions(f)
  if actual.length() != expected.length() {
    abort(
      "fixture \{label}: pos arity \{actual.length()} != expected \{expected.length()}",
    )
  }
  for i, want in expected {
    if actual[i] != want {
      abort("fixture \{label}: pos[\{i}] = \{actual[i]} != expected \{want}")
    }
  }
}

///|
/// 基本 load 14 種: 幅・結果型・Builder の IR 形・Verifier が全て一致すること。
test "phase7 memory builder: all 14 loads type-check and verify" {
  for i, kind in m7_load_kinds() {
    let ma = m7_memarg(2, 4)
    let result_ty = kind.result_type()
    let b = Builder::new([I32], [result_ty], [])
    b.local_get(0)
    let out = b.load(kind, ma)
    assert_eq(out.index, 1)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      Load(got, got_ma, addr, value) => {
        assert_eq(got, kind)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(value.index, 1)
      }
      _ => abort("phase7 load #\{i}: expected Load op")
    }
    assert_eq(f.values[out.index], result_ty)
    // 幅は独立した表でも照合する（variant 名との対応の取り違えを防ぐ）。
    let expected_width = match kind {
      I32Load | F32Load | I64Load32S | I64Load32U => 4
      I64Load | F64Load => 8
      I32Load8S | I32Load8U | I64Load8S | I64Load8U => 1
      I32Load16S | I32Load16U | I64Load16S | I64Load16U => 2
      // v128.load は S3a のテスト（simd_wbtest.mbt）が担当する。
      V128Load => abort("phase7 load #\{i}: unexpected v128.load fixture")
      // S3b の widen/splat/zero load 12 種は simd_wbtest.mbt の S3b テストが
      // 担当する（このテストの 14 種リストには含めない）。
      V128Load8x8S
      | V128Load8x8U
      | V128Load16x4S
      | V128Load16x4U
      | V128Load32x2S
      | V128Load32x2U
      | V128Load8Splat
      | V128Load16Splat
      | V128Load32Splat
      | V128Load64Splat
      | V128Load32Zero
      | V128Load64Zero =>
        abort("phase7 load #\{i}: unexpected S3b v128 load fixture")
    }
    assert_eq(kind.width(), expected_width)
    // i32.load 系は I32、i64.load 系は I64（f32/f64 はその型）。
    match kind {
      I32Load | I32Load8S | I32Load8U | I32Load16S | I32Load16U =>
        assert_eq(result_ty, I32)
      I64Load
      | I64Load8S
      | I64Load8U
      | I64Load16S
      | I64Load16U
      | I64Load32S
      | I64Load32U => assert_eq(result_ty, I64)
      F32Load => assert_eq(result_ty, F32)
      F64Load => assert_eq(result_ty, F64)
      V128Load => abort("phase7 load #\{i}: unexpected v128.load fixture")
      V128Load8x8S
      | V128Load8x8U
      | V128Load16x4S
      | V128Load16x4U
      | V128Load32x2S
      | V128Load32x2U
      | V128Load8Splat
      | V128Load16Splat
      | V128Load32Splat
      | V128Load64Splat
      | V128Load32Zero
      | V128Load64Zero =>
        abort("phase7 load #\{i}: unexpected S3b v128 load fixture")
    }
    expect_verify_ok(f, "phase7-load-\{i}")
  }
}

///|
/// 基本 store 9 種: 値型（sub-width は元型）・出力なし・Verifier の一致。
test "phase7 memory builder: all 9 stores type-check and verify" {
  for i, kind in m7_store_kinds() {
    let ma = m7_memarg(0, 8)
    let value_ty = kind.value_type()
    let b = Builder::new([I32], [], [])
    b.local_get(0) // addr
    match value_ty {
      I32 => b.const_i32(7)
      I64 => b.const_i64(0x1122334455667788L)
      F32 => b.const_f32_bits(0x3F800000)
      F64 => b.const_f64_bits(0x3FF0000000000000L)
      _ => abort("phase7 store #\{i}: unexpected value type")
    }
    b.store(kind, ma)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 2) // 値の const + store（addr は param v0）
    match f.body.ops[1].kind {
      Store(got, got_ma, addr, value) => {
        assert_eq(got, kind)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(value.index, 1)
      }
      _ => abort("phase7 store #\{i}: expected Store op")
    }
    assert_eq(f.values[1], value_ty)
    let expected_width = match kind {
      I32Store | I64Store32 => 4
      I64Store => 8
      F32Store => 4
      F64Store => 8
      I32Store8 | I64Store8 => 1
      I32Store16 | I64Store16 => 2
      // v128.store は S3a のテスト（simd_wbtest.mbt）が担当する。
      V128Store => abort("phase7 store #\{i}: unexpected v128.store fixture")
    }
    assert_eq(kind.width(), expected_width)
    expect_verify_ok(f, "phase7-store-\{i}")
  }
}

///|
/// dump golden: load 行は `v<out> = <mnemonic> offset=<u32> align=<u32> addr=v<addr> : <ty>`
/// （pos は表示しない。schema v1 の行追加のみ。design §7.4）。
test "phase7 dump golden: i32.load line" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  let _ = b.load(I32Load, m7_memarg(2, 4))
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = i32.load offset=4 align=2 addr=v0 : i32\n  yield v1\n",
  )
}

///|
/// dump golden: store 行は `store <mnemonic> value=v<val> addr=v<addr> offset=<u32> align=<u32>`
/// （出力なし・pos 表示なし）。
test "phase7 dump golden: i32.store8 line" {
  let b = Builder::new([I32, I32], [], [])
  b.local_get(0)
  b.local_get(1)
  b.store(I32Store8, m7_memarg(0, 0))
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[i32, i32] results=[] locals=[]\n  v0: param : i32\n  v1: param : i32\n  store i32.store8 value=v1 addr=v0 offset=0 align=0\n  yield\n",
  )
}

///|
/// MemArg.offset は u32 ビット保持（0xFFFFFFFF = -1）で、dump は符号なし 10 進。
test "phase7 dump: memarg offset is printed as u32" {
  let b = Builder::new([], [I32], [])
  b.const_i32(0)
  let _ = b.load(I32Load, m7_memarg(3, -1))
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[] results=[i32] locals=[]\n  v0 = const 0 : i32\n  v1 = i32.load offset=4294967295 align=3 addr=v0 : i32\n  yield v1\n",
  )
}

///|
/// 入れ子領域（block）でも load/store 行のインデント・region 行が v1 のまま
/// 追加されること（既存の block 行は byte 不変）。
test "phase7 dump: load is indented inside a block region" {
  let b = Builder::new([I32], [I32], [])
  b.block([], [I32])
  b.local_get(0)
  let _ = b.load(I32Load, m7_memarg(2, 0))
  b.end_block()
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  op pos=0 block entry=[] out=[v2]\n    region label=L0 params=[] results=[i32 : v1]\n      v1 = i32.load offset=0 align=2 addr=v0 : i32\n      yield v1\n  yield v2\n",
  )
}

///|
/// 効果フラグ: load は may_trap + reads_memory、store は may_trap + writes_memory、
/// nan は false。両方 `orders_ops` が true（pos 順序固定の根拠。design §4.5/§6.2）。
test "phase7 op_effect: load/store trap and order ops" {
  for kind in m7_load_kinds() {
    let e = op_effect(Load(kind, m7_memarg(2, 0), t_v(0), t_v(1)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.writes_local)
    assert_true(!e.calls)
    assert_true(!e.control)
    assert_true(!e.nan)
    assert_true(e.orders_ops())
  }
  for kind in m7_store_kinds() {
    let e = op_effect(Store(kind, m7_memarg(2, 0), t_v(0), t_v(1)))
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
/// 評価順 / pos: Wasm の `[addr, val] → store` の後続 load は、Builder が
/// 命令列どおりの狭義単調 pos を払い出し、Verifier の効果順序検査を通る。
test "phase7 builder: store then load keeps strict pos order" {
  let b = Builder::new([], [I32], [])
  b.const_i32(0) // pos 0: addr
  b.const_i32(11) // pos 1: value
  b.store(I32Store, m7_memarg(2, 0)) // pos 2
  b.const_i32(0) // pos 3: addr
  let _ = b.load(I32Load, m7_memarg(2, 0)) // pos 4
  b.fallthrough()
  let f = b.finish()
  m7_expect_positions(f, [0, 1, 2, 3, 4], "phase7-store-load-order")
  match f.body.ops[2].kind {
    Store(_, _, addr, value) => {
      assert_eq(addr.index, 0)
      assert_eq(value.index, 1)
    }
    _ => abort("phase7-store-load-order: expected Store at index 2")
  }
  match f.body.ops[4].kind {
    Load(_, _, addr, out) => {
      assert_eq(addr.index, 2) // pos 3 の const
      assert_eq(out.index, 3)
    }
    _ => abort("phase7-store-load-order: expected Load at index 4")
  }
  expect_verify_ok(f, "phase7-store-load-order")
}

///|
/// Builder の型規則: addr は I32、store の val は kind の値型
/// （sub-width も元の i32/i64）。違反は E_SSA_BUILD_TYPE_MISMATCH。
test "phase7 builder: load rejects non-i32 address and underflow" {
  let i64_addr = Builder::new([I64], [I32], [])
  i64_addr.local_get(0)
  expect_build_error(TypeMismatch, "phase7-load-i64-addr", fn() raise BuildError {
    let _ = i64_addr.load(I32Load, m7_memarg(2, 0))
  })
  let empty = Builder::new([], [I32], [])
  expect_build_error(StackUnderflow, "phase7-load-underflow", fn() raise BuildError {
    let _ = empty.load(I32Load, m7_memarg(2, 0))
  })
  let f32_addr = Builder::new([F32], [I32], [])
  f32_addr.local_get(0)
  expect_build_error(TypeMismatch, "phase7-load-f32-addr", fn() raise BuildError {
    let _ = f32_addr.load(F32Load, m7_memarg(2, 0))
  })
}

///|
/// Builder の型規則（store）: val → addr の順に pop し、val は kind の値型。
test "phase7 builder: store rejects wrong value and address types" {
  // i32.store に i64 値。
  let i64_value = Builder::new([I32, I64], [], [])
  i64_value.local_get(0)
  i64_value.local_get(1)
  expect_build_error(TypeMismatch, "phase7-store-i64-value", fn() raise BuildError {
    i64_value.store(I32Store, m7_memarg(2, 0))
  })
  // i32.store の addr が i64（スタック順: i64 addr → i32 value）。
  let i64_addr = Builder::new([I64, I32], [], [])
  i64_addr.local_get(0)
  i64_addr.local_get(1)
  expect_build_error(TypeMismatch, "phase7-store-i64-addr", fn() raise BuildError {
    i64_addr.store(I32Store, m7_memarg(2, 0))
  })
  // sub-width store の値型は元の幅（i32.store8 に i64 / i64.store32 に i32）。
  let i32_kind_i64_val = Builder::new([I32, I64], [], [])
  i32_kind_i64_val.local_get(0)
  i32_kind_i64_val.local_get(1)
  expect_build_error(TypeMismatch, "phase7-store8-i64-value", fn() raise BuildError {
    i32_kind_i64_val.store(I32Store8, m7_memarg(0, 0))
  })
  let i64_kind_i32_val = Builder::new([I32, I32], [], [])
  i64_kind_i32_val.local_get(0)
  i64_kind_i32_val.local_get(1)
  expect_build_error(TypeMismatch, "phase7-store32-i32-value", fn() raise BuildError {
    i64_kind_i32_val.store(I64Store32, m7_memarg(2, 0))
  })
  let empty = Builder::new([], [], [])
  expect_build_error(StackUnderflow, "phase7-store-underflow", fn() raise BuildError {
    empty.store(I32Store, m7_memarg(2, 0))
  })
}

///|
/// Verifier: load の addr 型・出力型（負例）。手組み IR で値の型だけを壊す。
test "phase7 verify rejects load address and output type mismatch" {
  let bad_addr = t_func(
    [I64],
    [I32],
    [I64, I32],
    t_body(
      [I32],
      [t_op(0, Load(I32Load, m7_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "phase7-verify-load-addr")
  let bad_out = t_func(
    [I32],
    [I32],
    [I32, I64],
    t_body(
      [I32],
      [t_op(0, Load(I32Load, m7_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([t_v(0)]),
    ),
  )
  expect_verify_first_code(bad_out, TypeMismatch, "phase7-verify-load-out")
}

///|
/// Verifier: store の addr 型・val 型（負例）。sub-width も元の幅を要求する。
test "phase7 verify rejects store address and value type mismatch" {
  let bad_addr = t_func(
    [I64, I32],
    [],
    [I64, I32],
    t_body(
      [],
      [t_op(0, Store(I32Store, m7_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_addr, TypeMismatch, "phase7-verify-store-addr")
  let bad_value = t_func(
    [I32, I64],
    [],
    [I32, I64],
    t_body(
      [],
      [t_op(0, Store(I32Store8, m7_memarg(0, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(bad_value, TypeMismatch, "phase7-verify-store-value")
}

///|
/// Verifier: may_trap のため、効果演算の pos 逆転は E_SSA_EFFECT_ORDER になる
/// （store → load の順序が pos で固定されることの負例）。
test "phase7 verify rejects reversed load/store pos order" {
  let f = t_func(
    [I32],
    [],
    [I32, I32, I32],
    t_body(
      [],
      [
        t_op(2, Load(I32Load, m7_memarg(2, 0), t_v(0), t_v(1))),
        t_op(1, Load(I32Load, m7_memarg(2, 0), t_v(0), t_v(2))),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "phase7-verify-reversed-order")
}
