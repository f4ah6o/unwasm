///|
/// Phase 6（f32/f64 の全スカラー float 命令）の IR/Builder/Verifier/dump テスト。
/// 型遷移の正常系（bin 14 / un 36 / cmp 12 / const 2）と、f32/f64 混在・
/// 変換の入出力型・trunc の may_trap/効果順序の負例を Builder と手組み IR の
/// 両方で固定する（design §4.3/§4.5、phase6-plan §1/§2）。

///|
/// f32 の全二項命令（7）。
fn p6_f32_bin_ops() -> Array[BinOp] {
  [F32Add, F32Sub, F32Mul, F32Div, F32Min, F32Max, F32Copysign]
}

///|
/// f64 の全二項命令（7）。
fn p6_f64_bin_ops() -> Array[BinOp] {
  [F64Add, F64Sub, F64Mul, F64Div, F64Min, F64Max, F64Copysign]
}

///|
/// float の単項 14 と変換 22 の (op, 入力型, 出力型)。
fn p6_float_un_cases() -> Array[(UnOp, SType, SType)] {
  [
    // f32 単項
    (F32Abs, F32, F32),
    (F32Neg, F32, F32),
    (F32Ceil, F32, F32),
    (F32Floor, F32, F32),
    (F32Trunc, F32, F32),
    (F32Nearest, F32, F32),
    (F32Sqrt, F32, F32),
    // f64 単項
    (F64Abs, F64, F64),
    (F64Neg, F64, F64),
    (F64Ceil, F64, F64),
    (F64Floor, F64, F64),
    (F64Trunc, F64, F64),
    (F64Nearest, F64, F64),
    (F64Sqrt, F64, F64),
    // convert（整数 -> 浮動小数点）
    (F32ConvertI32S, I32, F32),
    (F32ConvertI32U, I32, F32),
    (F32ConvertI64S, I64, F32),
    (F32ConvertI64U, I64, F32),
    (F64ConvertI32S, I32, F64),
    (F64ConvertI32U, I32, F64),
    (F64ConvertI64S, I64, F64),
    (F64ConvertI64U, I64, F64),
    // trunc（浮動小数点 -> 整数。may_trap）
    (I32TruncF32S, F32, I32),
    (I32TruncF32U, F32, I32),
    (I32TruncF64S, F64, I32),
    (I32TruncF64U, F64, I32),
    (I64TruncF32S, F32, I64),
    (I64TruncF32U, F32, I64),
    (I64TruncF64S, F64, I64),
    (I64TruncF64U, F64, I64),
    // 浮動小数点幅変換・ビット再解釈
    (F32DemoteF64, F64, F32),
    (F64PromoteF32, F32, F64),
    (I32ReinterpretF32, F32, I32),
    (I64ReinterpretF64, F64, I64),
    (F32ReinterpretI32, I32, F32),
    (F64ReinterpretI64, I64, F64),
  ]
}

///|
/// float の比較 12 とオペランド型（結果は常に i32）。
fn p6_float_cmp_cases() -> Array[(CmpOp, SType)] {
  [
    (F32Eq, F32),
    (F32Ne, F32),
    (F32Lt, F32),
    (F32Gt, F32),
    (F32Le, F32),
    (F32Ge, F32),
    (F64Eq, F64),
    (F64Ne, F64),
    (F64Lt, F64),
    (F64Gt, F64),
    (F64Le, F64),
    (F64Ge, F64),
  ]
}

///|
/// trunc 変換 8 種（may_trap=true）。
fn p6_trunc_ops() -> Array[UnOp] {
  [
    I32TruncF32S,
    I32TruncF32U,
    I32TruncF64S,
    I32TruncF64U,
    I64TruncF32S,
    I64TruncF32U,
    I64TruncF64S,
    I64TruncF64U,
  ]
}

///|
/// 型の「反対側」を返す（負例の型不一致を作る）。
fn p6_wrong_type(ty : SType) -> SType {
  match ty {
    I32 => I64
    I64 => I32
    F32 => F64
    F64 => F32
    _ => I32
  }
}

///|
/// 1 演算だけの Func を手組みする（負例の型不一致用）。
fn p6_one_op_func(
  params : Array[SType],
  results : Array[SType],
  values : Array[SType],
  kind : OpKind,
  out : ValueId,
) -> Func {
  t_func(
    params,
    results,
    values,
    t_body(results, [t_op(0, kind)], Yield([out])),
  )
}

///|
test "phase6 builder float bin: all 14 ops type-check and verify" {
  let cases : Array[(BinOp, SType)] = []
  for op in p6_f32_bin_ops() {
    cases.push((op, F32))
  }
  for op in p6_f64_bin_ops() {
    cases.push((op, F64))
  }
  for i, c in cases {
    let (op, ty) = c
    let b = Builder::new([ty, ty], [ty], [])
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      Bin(got, lhs, rhs, out) => {
        assert_eq(got, op)
        assert_eq(lhs.index, 0)
        assert_eq(rhs.index, 1)
        assert_eq(f.values[out.index], ty)
      }
      _ => abort("phase6 bin #\{i}: expected Bin op")
    }
    expect_verify_ok(f, "phase6-bin-\{i}")
  }
}

///|
test "phase6 builder float un: all 36 ops type-check and verify" {
  for i, c in p6_float_un_cases() {
    let (op, in_ty, out_ty) = c
    let b = Builder::new([in_ty], [out_ty], [])
    b.local_get(0)
    b.un(op)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      Un(got, v, out) => {
        assert_eq(got, op)
        assert_eq(v.index, 0)
        assert_eq(f.values[out.index], out_ty)
      }
      _ => abort("phase6 un #\{i}: expected Un op")
    }
    expect_verify_ok(f, "phase6-un-\{i}")
  }
}

///|
test "phase6 builder float cmp: all 12 ops produce i32 and verify" {
  for i, c in p6_float_cmp_cases() {
    let (op, operand_ty) = c
    let b = Builder::new([operand_ty, operand_ty], [I32], [])
    b.local_get(0)
    b.local_get(1)
    b.cmp(op)
    b.fallthrough()
    let f = b.finish()
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      Cmp(got, lhs, rhs, out) => {
        assert_eq(got, op)
        assert_eq(lhs.index, 0)
        assert_eq(rhs.index, 1)
        assert_eq(f.values[out.index], I32)
      }
      _ => abort("phase6 cmp #\{i}: expected Cmp op")
    }
    expect_verify_ok(f, "phase6-cmp-\{i}")
  }
}

///|
test "phase6 builder float const: bits are preserved (NaN payload / -0.0)" {
  let b = Builder::new([], [F32, F32, F64, F64], [])
  b.const_f32_bits(0x7FC00001) // signaling/quiet NaN payload
  b.const_f32_bits(-2147483647 - 1) // -0.0
  b.const_f64_bits(0x7FF8000000000001L) // NaN payload
  b.const_f64_bits(-9223372036854775807L - 1L) // -0.0
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values[0], F32)
  assert_eq(f.values[1], F32)
  assert_eq(f.values[2], F64)
  assert_eq(f.values[3], F64)
  match f.body.ops[0].kind {
    Const(F32Bits(v), out) => {
      assert_eq(v, 0x7FC00001)
      assert_eq(out.index, 0)
    }
    _ => abort("expected F32Bits const")
  }
  match f.body.ops[1].kind {
    Const(F32Bits(v), _) => assert_eq(v, -2147483647 - 1)
    _ => abort("expected F32Bits const")
  }
  match f.body.ops[2].kind {
    Const(F64Bits(v), _) => assert_eq(v, 0x7FF8000000000001L)
    _ => abort("expected F64Bits const")
  }
  match f.body.ops[3].kind {
    Const(F64Bits(v), _) => assert_eq(v, -9223372036854775807L - 1L)
    _ => abort("expected F64Bits const")
  }
  expect_verify_ok(f, "phase6-const-bits")
  // dump はビットをそのまま小文字 hex で表す（NaN payload / -0.0 を失わない）。
  let text = dump(f)
  assert_true(text.contains("v0 = f32.const 0x7fc00001 : f32"))
  assert_true(text.contains("v1 = f32.const 0x80000000 : f32"))
  assert_true(text.contains("v2 = f64.const 0x7ff8000000000001 : f64"))
  assert_true(text.contains("v3 = f64.const 0x8000000000000000 : f64"))
}

///|
test "phase6 UnOp::may_trap classifies exactly the 8 trunc conversions" {
  let all : Array[UnOp] = []
  for c in p4_un_cases() {
    all.push(c.0)
  }
  for c in p6_float_un_cases() {
    all.push(c.0)
  }
  let traps : Array[UnOp] = []
  for op in all {
    if op.may_trap() {
      traps.push(op)
    }
  }
  assert_eq(traps.length(), 8)
  for op in p6_trunc_ops() {
    assert_true(op.may_trap())
  }
  for op in p6_float_un_cases() {
    let (un, _, _) = op
    let mut is_trunc = false
    for t in p6_trunc_ops() {
      if t == un {
        is_trunc = true
      }
    }
    if !is_trunc {
      assert_true(!un.may_trap())
    }
  }
}

///|
test "phase6 op_effect: trunc traps, float ops carry nan and stay movable" {
  let trunc = op_effect(Un(I32TruncF32S, t_v(0), t_v(1)))
  assert_true(trunc.may_trap)
  assert_true(!trunc.nan)
  assert_true(trunc.orders_ops())
  let sqrt = op_effect(Un(F32Sqrt, t_v(0), t_v(1)))
  assert_true(!sqrt.may_trap)
  assert_true(sqrt.nan)
  assert_true(!sqrt.orders_ops())
  let add = op_effect(Bin(F32Add, t_v(0), t_v(1), t_v(2)))
  assert_true(!add.may_trap)
  assert_true(add.nan)
  assert_true(!add.orders_ops())
  let min = op_effect(Bin(F64Min, t_v(0), t_v(1), t_v(2)))
  assert_true(min.nan)
  let cmp = op_effect(Cmp(F32Eq, t_v(0), t_v(1), t_v(2)))
  assert_true(!cmp.may_trap)
  assert_true(!cmp.nan)
  assert_true(!cmp.orders_ops())
  let reinterpret = op_effect(Un(I32ReinterpretF32, t_v(0), t_v(1)))
  assert_true(!reinterpret.may_trap)
  assert_true(!reinterpret.nan)
  let i32add = op_effect(Bin(I32Add, t_v(0), t_v(1), t_v(2)))
  assert_true(!i32add.nan)
}

///|
test "phase6 builder rejects float type mismatches" {
  let f32_on_i32 = Builder::new([I32, I32], [F32], [])
  f32_on_i32.local_get(0)
  f32_on_i32.local_get(1)
  expect_build_error(TypeMismatch, "phase6-bin-f32-on-i32", fn() raise BuildError {
    f32_on_i32.bin(F32Add)
  })
  let mixed = Builder::new([F32, F64], [F32], [])
  mixed.local_get(0)
  mixed.local_get(1)
  expect_build_error(TypeMismatch, "phase6-bin-mixed", fn() raise BuildError {
    mixed.bin(F32Add)
  })
  let un_wrong = Builder::new([F32], [I32], [])
  un_wrong.local_get(0)
  expect_build_error(TypeMismatch, "phase6-un-trunc-f64", fn() raise BuildError {
    un_wrong.un(I32TruncF64S)
  })
  let convert_wrong = Builder::new([F32], [F32], [])
  convert_wrong.local_get(0)
  expect_build_error(TypeMismatch, "phase6-un-convert-f32", fn() raise BuildError {
    convert_wrong.un(F32ConvertI32S)
  })
  let reinterpret_wrong = Builder::new([I32], [F32], [])
  reinterpret_wrong.local_get(0)
  expect_build_error(TypeMismatch, "phase6-un-reinterpret-i64", fn() raise BuildError {
    reinterpret_wrong.un(I64ReinterpretF64)
  })
  let cmp_mixed = Builder::new([F32, F64], [I32], [])
  cmp_mixed.local_get(0)
  cmp_mixed.local_get(1)
  expect_build_error(TypeMismatch, "phase6-cmp-mixed", fn() raise BuildError {
    cmp_mixed.cmp(F32Lt)
  })
}

///|
test "phase6 dump golden: f32 const/bin/convert/cmp/trunc rows" {
  let b = Builder::new([F32, I32], [I32], [])
  b.local_get(0)
  b.const_f32_bits(0x3FC00000)
  b.bin(F32Add)
  b.local_get(1)
  b.un(F32ConvertI32S)
  b.cmp(F32Lt)
  b.const_f32_bits(0x3F800000)
  b.un(I32TruncF32S)
  b.bin(I32Add)
  b.fallthrough()
  assert_eq(
    dump(b.finish()),
    "func params=[f32, i32] results=[i32] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1: param : i32\n" +
    "  v2 = f32.const 0x3fc00000 : f32\n" +
    "  v3 = f32.add v0, v2 : f32\n" +
    "  v4 = f32.convert_i32_s v1 : f32\n" +
    "  v5 = f32.lt v3, v4 : i32\n" +
    "  v6 = f32.const 0x3f800000 : f32\n" +
    "  v7 = i32.trunc_f32_s v6 : i32\n" +
    "  v8 = i32.add v5, v7 : i32\n" +
    "  yield v8\n",
  )
}

///|
test "phase6 dump golden: f64 const/un/bin and bit-exact hex" {
  let b = Builder::new([F64], [F64], [])
  b.local_get(0)
  b.un(F64Neg)
  b.const_f64_bits(0x3FF0000000000000L)
  b.bin(F64Copysign)
  b.fallthrough()
  assert_eq(
    dump(b.finish()),
    "func params=[f64] results=[f64] locals=[]\n" +
    "  v0: param : f64\n" +
    "  v1 = f64.neg v0 : f64\n" +
    "  v2 = f64.const 0x3ff0000000000000 : f64\n" +
    "  v3 = f64.copysign v1, v2 : f64\n" +
    "  yield v3\n",
  )
}

///|
test "phase6 builder mutable f32 local: zero init and set/get/tee verify" {
  let b = Builder::new_with_mutable_locals([], [F32], [F32], [0])
  b.const_f32_bits(0x3FC00000)
  b.local_set(0)
  b.local_get(0)
  b.un(F32Abs)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values[0], F32) // synthetic zero init
  assert_eq(f.values[1], F32) // f32.const
  assert_eq(f.values[2], F32) // f32.abs
  expect_verify_ok(f, "phase6-mutable-f32-local")
  assert_eq(
    dump(f),
    "func params=[] results=[f32] locals=[f32]\n" +
    "  init l0 -> v0 : f32\n" +
    "  v1 = f32.const 0x3fc00000 : f32\n" +
    "  op pos=1 local.set l0 v1\n" +
    "  op pos=2 local.get l0 -> v1 : f32\n" +
    "  v2 = f32.abs v1 : f32\n" +
    "  yield v2\n",
  )
}

///|
test "phase6 dump mnemonics: all float bin/un/cmp names" {
  let bin_cases : Array[(BinOp, String)] = [
    (F32Add, "f32.add"),
    (F32Sub, "f32.sub"),
    (F32Mul, "f32.mul"),
    (F32Div, "f32.div"),
    (F32Min, "f32.min"),
    (F32Max, "f32.max"),
    (F32Copysign, "f32.copysign"),
    (F64Add, "f64.add"),
    (F64Sub, "f64.sub"),
    (F64Mul, "f64.mul"),
    (F64Div, "f64.div"),
    (F64Min, "f64.min"),
    (F64Max, "f64.max"),
    (F64Copysign, "f64.copysign"),
  ]
  for pair in bin_cases {
    assert_eq(dump_bin(pair.0), pair.1)
  }
  let un_cases : Array[(UnOp, String)] = [
    (F32Abs, "f32.abs"),
    (F32Neg, "f32.neg"),
    (F32Ceil, "f32.ceil"),
    (F32Floor, "f32.floor"),
    (F32Trunc, "f32.trunc"),
    (F32Nearest, "f32.nearest"),
    (F32Sqrt, "f32.sqrt"),
    (F64Abs, "f64.abs"),
    (F64Neg, "f64.neg"),
    (F64Ceil, "f64.ceil"),
    (F64Floor, "f64.floor"),
    (F64Trunc, "f64.trunc"),
    (F64Nearest, "f64.nearest"),
    (F64Sqrt, "f64.sqrt"),
    (F32ConvertI32S, "f32.convert_i32_s"),
    (F32ConvertI32U, "f32.convert_i32_u"),
    (F32ConvertI64S, "f32.convert_i64_s"),
    (F32ConvertI64U, "f32.convert_i64_u"),
    (F64ConvertI32S, "f64.convert_i32_s"),
    (F64ConvertI32U, "f64.convert_i32_u"),
    (F64ConvertI64S, "f64.convert_i64_s"),
    (F64ConvertI64U, "f64.convert_i64_u"),
    (I32TruncF32S, "i32.trunc_f32_s"),
    (I32TruncF32U, "i32.trunc_f32_u"),
    (I32TruncF64S, "i32.trunc_f64_s"),
    (I32TruncF64U, "i32.trunc_f64_u"),
    (I64TruncF32S, "i64.trunc_f32_s"),
    (I64TruncF32U, "i64.trunc_f32_u"),
    (I64TruncF64S, "i64.trunc_f64_s"),
    (I64TruncF64U, "i64.trunc_f64_u"),
    (F32DemoteF64, "f32.demote_f64"),
    (F64PromoteF32, "f64.promote_f32"),
    (I32ReinterpretF32, "i32.reinterpret_f32"),
    (I64ReinterpretF64, "i64.reinterpret_f64"),
    (F32ReinterpretI32, "f32.reinterpret_i32"),
    (F64ReinterpretI64, "f64.reinterpret_i64"),
  ]
  for pair in un_cases {
    assert_eq(dump_un(pair.0), pair.1)
  }
  let cmp_cases : Array[(CmpOp, String)] = [
    (F32Eq, "f32.eq"),
    (F32Ne, "f32.ne"),
    (F32Lt, "f32.lt"),
    (F32Gt, "f32.gt"),
    (F32Le, "f32.le"),
    (F32Ge, "f32.ge"),
    (F64Eq, "f64.eq"),
    (F64Ne, "f64.ne"),
    (F64Lt, "f64.lt"),
    (F64Gt, "f64.gt"),
    (F64Le, "f64.le"),
    (F64Ge, "f64.ge"),
  ]
  for pair in cmp_cases {
    assert_eq(dump_cmp(pair.0), pair.1)
  }
}

///|
test "phase6 verify every float bin op rejects wrong operand/result types" {
  let cases : Array[(BinOp, SType)] = []
  for op in p6_f32_bin_ops() {
    cases.push((op, F32))
  }
  for op in p6_f64_bin_ops() {
    cases.push((op, F64))
  }
  for i, c in cases {
    let (op, ty) = c
    let wrong = p6_wrong_type(ty)
    let bad_operand = p6_one_op_func(
      [wrong, wrong],
      [ty],
      [wrong, wrong, ty],
      Bin(op, t_v(0), t_v(1), t_v(2)),
      t_v(2),
    )
    expect_verify_first_code(
      bad_operand,
      TypeMismatch,
      "phase6-verify-bin-in-\{i}",
    )
    let bad_result = p6_one_op_func(
      [ty, ty],
      [wrong],
      [ty, ty, wrong],
      Bin(op, t_v(0), t_v(1), t_v(2)),
      t_v(2),
    )
    expect_verify_first_code(
      bad_result,
      TypeMismatch,
      "phase6-verify-bin-out-\{i}",
    )
  }
}

///|
test "phase6 verify every float un op rejects wrong operand/result types" {
  for i, c in p6_float_un_cases() {
    let (op, in_ty, out_ty) = c
    let wrong_in = p6_wrong_type(in_ty)
    let bad_operand = p6_one_op_func(
      [wrong_in],
      [out_ty],
      [wrong_in, out_ty],
      Un(op, t_v(0), t_v(1)),
      t_v(1),
    )
    expect_verify_first_code(
      bad_operand,
      TypeMismatch,
      "phase6-verify-un-in-\{i}",
    )
    let wrong_out = p6_wrong_type(out_ty)
    let bad_result = p6_one_op_func(
      [in_ty],
      [wrong_out],
      [in_ty, wrong_out],
      Un(op, t_v(0), t_v(1)),
      t_v(1),
    )
    expect_verify_first_code(
      bad_result,
      TypeMismatch,
      "phase6-verify-un-out-\{i}",
    )
  }
}

///|
test "phase6 verify every float cmp op rejects wrong operand/non-i32 result" {
  for i, c in p6_float_cmp_cases() {
    let (op, operand_ty) = c
    let wrong = p6_wrong_type(operand_ty)
    let bad_operand = p6_one_op_func(
      [wrong, wrong],
      [I32],
      [wrong, wrong, I32],
      Cmp(op, t_v(0), t_v(1), t_v(2)),
      t_v(2),
    )
    expect_verify_first_code(
      bad_operand,
      TypeMismatch,
      "phase6-verify-cmp-in-\{i}",
    )
    let bad_result = p6_one_op_func(
      [operand_ty, operand_ty],
      [I64],
      [operand_ty, operand_ty, I64],
      Cmp(op, t_v(0), t_v(1), t_v(2)),
      t_v(2),
    )
    expect_verify_first_code(
      bad_result,
      TypeMismatch,
      "phase6-verify-cmp-out-\{i}",
    )
  }
}

///|
test "phase6 verify float const type mismatch is E_SSA_TYPE_MISMATCH" {
  let f = p6_one_op_func([], [F64], [F64], Const(F32Bits(0), t_v(0)), t_v(0))
  expect_verify_first_code(f, TypeMismatch, "phase6-verify-const")
}

///|
test "phase6 verify trunc effect order reversal is E_SSA_EFFECT_ORDER" {
  let f = t_func(
    [F32, F32],
    [I32],
    [F32, F32, I32, I32],
    t_body(
      [I32],
      [
        t_op(2, Un(I32TruncF32S, t_v(0), t_v(2))),
        t_op(1, Un(I32TruncF32S, t_v(1), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "phase6-verify-trunc-order")
}

///|
test "phase6 verify non-trunc float ops are movable across regions" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [
      t_op(1, Bin(F32Add, t_v(0), t_v(1), t_v(3))),
      t_op(2, Un(F64Sqrt, t_v(2), t_v(4))),
      t_op(3, Cmp(F64Lt, t_v(2), t_v(2), t_v(5))),
    ],
    Yield([]),
  )
  let f = t_func(
    [F32, F32, F64],
    [],
    [F32, F32, F64, F32, F64, I32],
    t_body([], [t_op(5, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "phase6-verify-float-movable")
}
