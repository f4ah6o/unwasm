///|
/// Phase 4（i32/i64 の全算術）の IR/Builder/Verifier/dump テスト。
/// 型遷移の正常系（全 bin/un/cmp）と、幅違い・型不一致・効果順序の負例を
/// Builder と手組み IR の両方で固定する（design §4.3/§4.5/§6.1、plan §2）。

///|
/// i32 の全二項命令（15）。
fn p4_i32_bin_ops() -> Array[BinOp] {
  [
    I32Add,
    I32Sub,
    I32Mul,
    I32DivS,
    I32DivU,
    I32RemS,
    I32RemU,
    I32And,
    I32Or,
    I32Xor,
    I32Shl,
    I32ShrS,
    I32ShrU,
    I32Rotl,
    I32Rotr,
  ]
}

///|
/// i64 の全二項命令（15）。
fn p4_i64_bin_ops() -> Array[BinOp] {
  [
    I64Add,
    I64Sub,
    I64Mul,
    I64DivS,
    I64DivU,
    I64RemS,
    I64RemU,
    I64And,
    I64Or,
    I64Xor,
    I64Shl,
    I64ShrS,
    I64ShrU,
    I64Rotl,
    I64Rotr,
  ]
}

///|
/// 全単項命令（16）と (オペランド型, 結果型)。
fn p4_un_cases() -> Array[(UnOp, SType, SType)] {
  [
    (I32Clz, I32, I32),
    (I32Ctz, I32, I32),
    (I32Popcnt, I32, I32),
    (I32Eqz, I32, I32),
    (I64Clz, I64, I64),
    (I64Ctz, I64, I64),
    (I64Popcnt, I64, I64),
    (I64Eqz, I64, I32),
    (I32WrapI64, I64, I32),
    (I32Extend8S, I32, I32),
    (I32Extend16S, I32, I32),
    (I64Extend8S, I64, I64),
    (I64Extend16S, I64, I64),
    (I64Extend32S, I64, I64),
    (I64ExtendI32S, I32, I64),
    (I64ExtendI32U, I32, I64),
  ]
}

///|
/// 全比較命令（20）とオペランド型（結果は常に i32）。
fn p4_cmp_cases() -> Array[(CmpOp, SType)] {
  [
    (I32Eq, I32),
    (I32Ne, I32),
    (I32LtS, I32),
    (I32LtU, I32),
    (I32GtS, I32),
    (I32GtU, I32),
    (I32LeS, I32),
    (I32LeU, I32),
    (I32GeS, I32),
    (I32GeU, I32),
    (I64Eq, I64),
    (I64Ne, I64),
    (I64LtS, I64),
    (I64LtU, I64),
    (I64GtS, I64),
    (I64GtU, I64),
    (I64LeS, I64),
    (I64LeU, I64),
    (I64GeS, I64),
    (I64GeU, I64),
  ]
}

///|
test "phase4 builder bin: all 30 ops type-check and verify" {
  for i, op in p4_i32_bin_ops() {
    let b = Builder::new([I32, I32], [I32], [])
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
        assert_eq(f.values[out.index], I32)
      }
      _ => abort("phase4 bin i32 #\{i}: expected Bin op")
    }
    expect_verify_ok(f, "phase4-bin-i32-\{i}")
  }
  for i, op in p4_i64_bin_ops() {
    let b = Builder::new([I64, I64], [I64], [])
    b.local_get(0)
    b.local_get(1)
    b.bin(op)
    b.fallthrough()
    let f = b.finish()
    match f.body.ops[0].kind {
      Bin(got, _, _, out) => {
        assert_eq(got, op)
        assert_eq(f.values[out.index], I64)
      }
      _ => abort("phase4 bin i64 #\{i}: expected Bin op")
    }
    expect_verify_ok(f, "phase4-bin-i64-\{i}")
  }
}

///|
test "phase4 builder un: all 16 ops type-check and verify" {
  for i, c in p4_un_cases() {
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
      _ => abort("phase4 un #\{i}: expected Un op")
    }
    expect_verify_ok(f, "phase4-un-\{i}")
  }
}

///|
test "phase4 builder cmp: all 20 ops produce i32 and verify" {
  for i, c in p4_cmp_cases() {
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
      _ => abort("phase4 cmp #\{i}: expected Cmp op")
    }
    expect_verify_ok(f, "phase4-cmp-\{i}")
  }
}

///|
test "phase4 BinOp::may_trap classifies exactly div/rem" {
  let trap_ops : Array[BinOp] = [
    I32DivS,
    I32DivU,
    I32RemS,
    I32RemU,
    I64DivS,
    I64DivU,
    I64RemS,
    I64RemU,
  ]
  let all_ops : Array[BinOp] = p4_i32_bin_ops() + p4_i64_bin_ops()
  let mut trap_count = 0
  for op in all_ops {
    if op.may_trap() {
      trap_count = trap_count + 1
    }
  }
  assert_eq(trap_count, 8)
  for op in trap_ops {
    assert_true(op.may_trap())
  }
}

///|
test "phase4 builder bin_div accepts div/rem and rejects pure ops" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin_div(I32RemS)
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Bin(I32RemS, _, _, out) => assert_eq(f.values[out.index], I32)
    _ => abort("expected Bin I32RemS")
  }
  expect_verify_ok(f, "phase4-bin-div-rem")
  let pure = Builder::new([I32, I32], [I32], [])
  pure.local_get(0)
  pure.local_get(1)
  expect_build_error(TypeMismatch, "phase4-bin-div-add", fn() raise BuildError {
    pure.bin_div(I32Add)
  })
}

///|
test "phase4 builder i64.const lowers to Int64 const and verifies" {
  let b = Builder::new([], [I64], [])
  b.const_i64(-2L)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values[0], I64)
  match f.body.ops[0].kind {
    Const(I64(v), out) => {
      assert_eq(v, -2L)
      assert_eq(out.index, 0)
    }
    _ => abort("expected Const I64")
  }
  expect_verify_ok(f, "phase4-i64-const")
  assert_true(dump(f).contains("v0 = const -2L : i64"))
}

///|
test "phase4 builder bin width mismatch is E_SSA_BUILD_TYPE_MISMATCH" {
  let i32_op_on_i64 = Builder::new([], [I32], [])
  i32_op_on_i64.const_i64(1L)
  i32_op_on_i64.const_i64(2L)
  expect_build_error(TypeMismatch, "phase4-bin-i32-on-i64", fn() raise BuildError {
    i32_op_on_i64.bin(I32Add)
  })
  let i64_op_on_i32 = Builder::new([], [I64], [])
  i64_op_on_i32.const_i32(1)
  i64_op_on_i32.const_i32(2)
  expect_build_error(TypeMismatch, "phase4-bin-i64-on-i32", fn() raise BuildError {
    i64_op_on_i32.bin(I64Shl)
  })
}

///|
test "phase4 builder un operand width mismatch is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.const_i64(1L)
  expect_build_error(TypeMismatch, "phase4-un-operand", fn() raise BuildError {
    b.un(I32Clz)
  })
  let c = Builder::new([], [I32], [])
  c.const_i32(1)
  expect_build_error(TypeMismatch, "phase4-wrap-operand", fn() raise BuildError {
    c.un(I32WrapI64)
  })
}

///|
test "phase4 builder cmp rejects mixed operand widths" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i64(2L)
  expect_build_error(TypeMismatch, "phase4-cmp-mixed", fn() raise BuildError {
    b.cmp(I32LtS)
  })
  let c = Builder::new([], [I32], [])
  c.const_i32(1)
  c.const_i32(2)
  expect_build_error(TypeMismatch, "phase4-cmp-i64-on-i32", fn() raise BuildError {
    c.cmp(I64LtS)
  })
}

///|
test "phase4 builder un/cmp stack underflow is E_SSA_BUILD_STACK_UNDERFLOW" {
  let b = Builder::new([], [I32], [])
  expect_build_error(StackUnderflow, "phase4-un-underflow", fn() raise BuildError {
    b.un(I32Clz)
  })
  let c = Builder::new([], [I32], [])
  c.const_i32(1)
  expect_build_error(StackUnderflow, "phase4-cmp-underflow", fn() raise BuildError {
    c.cmp(I32Eq)
  })
}

///|
test "phase4 builder i64 cmp i64 operands produce i32" {
  let b = Builder::new([I64, I64], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.cmp(I64LtU)
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Cmp(I64LtU, lhs, rhs, out) => {
      assert_eq(lhs.index, 0)
      assert_eq(rhs.index, 1)
      assert_eq(f.values[out.index], I32)
    }
    _ => abort("expected Cmp I64LtU")
  }
  expect_verify_ok(f, "phase4-cmp-i64")
}

///|
test "phase4 dump golden: bin arithmetic / un rows" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(I32Sub)
  b.local_get(0)
  b.un(I32Clz)
  b.bin(I32Shl)
  b.fallthrough()
  assert_eq(
    dump(b.finish()),
    "func params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i32\n" +
    "  v2 = i32.sub v0, v1 : i32\n" +
    "  v3 = i32.clz v0 : i32\n" +
    "  v4 = i32.shl v2, v3 : i32\n" +
    "  yield v4\n",
  )
}

///|
test "phase4 dump golden: un/cmp rows" {
  let b = Builder::new([I64, I64], [I32], [])
  b.local_get(0)
  b.un(I64Eqz)
  b.local_get(1)
  b.un(I32WrapI64)
  b.cmp(I32LtS)
  b.fallthrough()
  assert_eq(
    dump(b.finish()),
    "func params=[i64, i64] results=[i32] locals=[]\n" +
    "  v0: param : i64\n" +
    "  v1: param : i64\n" +
    "  v2 = i64.eqz v0 : i32\n" +
    "  v3 = i32.wrap_i64 v1 : i32\n" +
    "  v4 = i32.lt_s v2, v3 : i32\n" +
    "  yield v4\n",
  )
}

///|
test "phase4 dump mnemonics: all bin/un/cmp names" {
  let bin_cases : Array[(BinOp, String)] = [
    (I32Add, "i32.add"),
    (I32Sub, "i32.sub"),
    (I32Mul, "i32.mul"),
    (I32DivS, "i32.div_s"),
    (I32DivU, "i32.div_u"),
    (I32RemS, "i32.rem_s"),
    (I32RemU, "i32.rem_u"),
    (I32And, "i32.and"),
    (I32Or, "i32.or"),
    (I32Xor, "i32.xor"),
    (I32Shl, "i32.shl"),
    (I32ShrS, "i32.shr_s"),
    (I32ShrU, "i32.shr_u"),
    (I32Rotl, "i32.rotl"),
    (I32Rotr, "i32.rotr"),
    (I64Add, "i64.add"),
    (I64Sub, "i64.sub"),
    (I64Mul, "i64.mul"),
    (I64DivS, "i64.div_s"),
    (I64DivU, "i64.div_u"),
    (I64RemS, "i64.rem_s"),
    (I64RemU, "i64.rem_u"),
    (I64And, "i64.and"),
    (I64Or, "i64.or"),
    (I64Xor, "i64.xor"),
    (I64Shl, "i64.shl"),
    (I64ShrS, "i64.shr_s"),
    (I64ShrU, "i64.shr_u"),
    (I64Rotl, "i64.rotl"),
    (I64Rotr, "i64.rotr"),
  ]
  for pair in bin_cases {
    assert_eq(dump_bin(pair.0), pair.1)
  }
  let un_cases : Array[(UnOp, String)] = [
    (I32Clz, "i32.clz"),
    (I32Ctz, "i32.ctz"),
    (I32Popcnt, "i32.popcnt"),
    (I32Eqz, "i32.eqz"),
    (I64Clz, "i64.clz"),
    (I64Ctz, "i64.ctz"),
    (I64Popcnt, "i64.popcnt"),
    (I64Eqz, "i64.eqz"),
    (I32WrapI64, "i32.wrap_i64"),
    (I32Extend8S, "i32.extend8_s"),
    (I32Extend16S, "i32.extend16_s"),
    (I64Extend8S, "i64.extend8_s"),
    (I64Extend16S, "i64.extend16_s"),
    (I64Extend32S, "i64.extend32_s"),
    (I64ExtendI32S, "i64.extend_i32_s"),
    (I64ExtendI32U, "i64.extend_i32_u"),
  ]
  for pair in un_cases {
    assert_eq(dump_un(pair.0), pair.1)
  }
  let cmp_cases : Array[(CmpOp, String)] = [
    (I32Eq, "i32.eq"),
    (I32Ne, "i32.ne"),
    (I32LtS, "i32.lt_s"),
    (I32LtU, "i32.lt_u"),
    (I32GtS, "i32.gt_s"),
    (I32GtU, "i32.gt_u"),
    (I32LeS, "i32.le_s"),
    (I32LeU, "i32.le_u"),
    (I32GeS, "i32.ge_s"),
    (I32GeU, "i32.ge_u"),
    (I64Eq, "i64.eq"),
    (I64Ne, "i64.ne"),
    (I64LtS, "i64.lt_s"),
    (I64LtU, "i64.lt_u"),
    (I64GtS, "i64.gt_s"),
    (I64GtU, "i64.gt_u"),
    (I64LeS, "i64.le_s"),
    (I64LeU, "i64.le_u"),
    (I64GeS, "i64.ge_s"),
    (I64GeU, "i64.ge_u"),
  ]
  for pair in cmp_cases {
    assert_eq(dump_cmp(pair.0), pair.1)
  }
}

///|
test "phase4 verify bin operand width mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I64, I64],
    [I64],
    [I64, I64, I64],
    t_body(
      [I64],
      [t_op(0, Bin(I32Add, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-bin-operand")
}

///|
test "phase4 verify bin output width mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I32, I32],
    [I64],
    [I32, I32, I64],
    t_body(
      [I64],
      [t_op(0, Bin(I32Add, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-bin-output")
}

///|
test "phase4 verify un operand type mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I64],
    [I32],
    [I64, I32],
    t_body([I32], [t_op(0, Un(I32Clz, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-un-operand")
}

///|
test "phase4 verify un result type mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I32],
    [I64],
    [I32, I64],
    t_body([I64], [t_op(0, Un(I32Clz, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-un-result")
}

///|
test "phase4 verify wrap/extend transitions are checked" {
  let wrap = t_func(
    [I32],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(0, Un(I32WrapI64, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(wrap, TypeMismatch, "phase4-verify-wrap-operand")
  let extended = t_func(
    [I32],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(0, Un(I64ExtendI32S, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(
    extended,
    TypeMismatch,
    "phase4-verify-extend-result",
  )
  let eqz = t_func(
    [I64],
    [I64],
    [I64, I64],
    t_body([I64], [t_op(0, Un(I64Eqz, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_first_code(eqz, TypeMismatch, "phase4-verify-eqz-result")
}

///|
test "phase4 verify cmp operand width mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I32, I64],
    [I32],
    [I32, I64, I32],
    t_body(
      [I32],
      [t_op(0, Cmp(I32Eq, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-cmp-operand")
}

///|
test "phase4 verify cmp result must be i32" {
  let f = t_func(
    [I32, I32],
    [I64],
    [I32, I32, I64],
    t_body(
      [I64],
      [t_op(0, Cmp(I32Eq, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "phase4-verify-cmp-result")
}

///|
test "phase4 verify i64 cmp with i64 operands yields i32 cleanly" {
  let f = t_func(
    [I64, I64],
    [I32],
    [I64, I64, I32],
    t_body(
      [I32],
      [t_op(0, Cmp(I64LtU, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_ok(f, "phase4-verify-cmp-i64")
}

///|
test "phase4 verify i64 eqz yields i32 cleanly" {
  let f = t_func(
    [I64],
    [I32],
    [I64, I32],
    t_body([I32], [t_op(0, Un(I64Eqz, t_v(0), t_v(1)))], Yield([t_v(1)])),
  )
  expect_verify_ok(f, "phase4-verify-eqz-i64")
}

///|
test "phase4 verify rem effect order reversal is E_SSA_EFFECT_ORDER" {
  let f = t_func(
    [I32, I32],
    [I32],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(3, Bin(I32RemS, t_v(0), t_v(1), t_v(2))),
        t_op(2, Bin(I32RemU, t_v(0), t_v(1), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "phase4-verify-rem-order")
}

///|
test "phase4 verify pure bin/un/cmp are movable across regions" {
  // 子領域内の純粋 op（pos=1）は親の制御 op（pos=5）の後でも効果順序違反に
  // ならない（may_trap でないため）。領域内の pos 単調性は満たす。
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [
      t_op(1, Bin(I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, Cmp(I32LtS, t_v(0), t_v(1), t_v(3))),
      t_op(3, Un(I32Clz, t_v(0), t_v(4))),
    ],
    Yield([]),
  )
  let f = t_func(
    [I32, I32],
    [],
    [I32, I32, I32, I32, I32],
    t_body([], [t_op(5, Block([], child, []))], Yield([])),
  )
  expect_verify_ok(f, "phase4-verify-pure-movable")
}

///|
test "phase4 verify every bin op rejects opposite-width operands" {
  let cases : Array[(BinOp, SType, SType)] = [] // op, wrong operand, result
  for op in p4_i32_bin_ops() {
    cases.push((op, I64, I32))
  }
  for op in p4_i64_bin_ops() {
    cases.push((op, I32, I64))
  }
  for i, c in cases {
    let (op, wrong_ty, result_ty) = c
    let f = t_func(
      [wrong_ty, wrong_ty],
      [result_ty],
      [wrong_ty, wrong_ty, result_ty],
      t_body(
        [result_ty],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-bin-width-\{i}")
  }
}

///|
test "phase4 verify every bin op rejects a wrong result type" {
  let cases : Array[(BinOp, SType, SType)] = [] // op, operand, wrong result
  for op in p4_i32_bin_ops() {
    cases.push((op, I32, I64))
  }
  for op in p4_i64_bin_ops() {
    cases.push((op, I64, I32))
  }
  for i, c in cases {
    let (op, operand_ty, wrong_ty) = c
    let f = t_func(
      [operand_ty, operand_ty],
      [wrong_ty],
      [operand_ty, operand_ty, wrong_ty],
      t_body(
        [wrong_ty],
        [t_op(0, Bin(op, t_v(0), t_v(1), t_v(2)))],
        Yield([t_v(2)]),
      ),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-bin-out-\{i}")
  }
}

///|
test "phase4 verify every un op rejects a wrong operand type" {
  let cases : Array[(UnOp, SType, SType)] = [] // op, wrong operand, result
  for case in p4_un_cases() {
    let (op, in_ty, out_ty) = case
    let wrong = match in_ty {
      SType::I32 => SType::I64
      _ => SType::I32
    }
    cases.push((op, wrong, out_ty))
  }
  for i, c in cases {
    let (op, wrong_ty, result_ty) = c
    let f = t_func(
      [wrong_ty],
      [result_ty],
      [wrong_ty, result_ty],
      t_body([result_ty], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-un-in-\{i}")
  }
}

///|
test "phase4 verify every un op rejects a wrong result type" {
  let cases : Array[(UnOp, SType, SType)] = [] // op, operand, wrong result
  for case in p4_un_cases() {
    let (op, in_ty, out_ty) = case
    let wrong = match out_ty {
      SType::I32 => SType::I64
      _ => SType::I32
    }
    cases.push((op, in_ty, wrong))
  }
  for i, c in cases {
    let (op, operand_ty, wrong_ty) = c
    let f = t_func(
      [operand_ty],
      [wrong_ty],
      [operand_ty, wrong_ty],
      t_body([wrong_ty], [t_op(0, Un(op, t_v(0), t_v(1)))], Yield([t_v(1)])),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-un-out-\{i}")
  }
}

///|
test "phase4 verify every cmp op rejects opposite-width operands" {
  let cases : Array[(CmpOp, SType)] = [] // op, wrong operand
  for case in p4_cmp_cases() {
    let (op, operand_ty) = case
    let wrong = match operand_ty {
      SType::I32 => SType::I64
      _ => SType::I32
    }
    cases.push((op, wrong))
  }
  for i, c in cases {
    let (op, wrong_ty) = c
    let f = t_func(
      [wrong_ty, wrong_ty],
      [I32],
      [wrong_ty, wrong_ty, I32],
      t_body([I32], [t_op(0, Cmp(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-cmp-in-\{i}")
  }
}

///|
test "phase4 verify every cmp op rejects a non-i32 result" {
  for i, c in p4_cmp_cases() {
    let (op, operand_ty) = c
    let f = t_func(
      [operand_ty, operand_ty],
      [I64],
      [operand_ty, operand_ty, I64],
      t_body([I64], [t_op(0, Cmp(op, t_v(0), t_v(1), t_v(2)))], Yield([t_v(2)])),
    )
    expect_verify_first_code(f, TypeMismatch, "phase4-verify-cmp-out-\{i}")
  }
}
