///|
/// Builder（Phase 1 API）の正常系と負例（fixtures.md §1.3 の E_SSA_BUILD_*）。

///|
test "builder const/fallthrough builds Yield terminator" {
  let b = Builder::new([], [I32], [])
  b.const_i32(42)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values.length(), 1)
  assert_eq(f.body.results, [I32])
  assert_eq(f.body.value_result_count, 1)
  match f.body.term {
    Yield(args) => assert_eq(args, [t_v(0)])
    _ => abort("expected Yield")
  }
  expect_verify_ok(f, "builder-const-yield")
}

///|
test "builder explicit return keeps Return terminator" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.return_()
  let f = b.finish()
  match f.body.term {
    Return(args) => assert_eq(args, [t_v(0)])
    _ => abort("expected Return")
  }
  expect_verify_ok(f, "builder-return")
}

///|
test "builder add/mul builds flat ops with increasing pos" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(I32Add)
  b.const_i32(5)
  b.bin(I32Mul)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values.length(), 5)
  assert_eq(f.body.ops.length(), 3)
  assert_eq(f.body.ops[0].pos, 2)
  assert_eq(f.body.ops[1].pos, 3)
  assert_eq(f.body.ops[2].pos, 4)
  expect_verify_ok(f, "builder-add-mul")
}

///|
test "builder unreachable stops the region" {
  let b = Builder::new([], [I32], [])
  b.unreachable_()
  assert_true(b.is_terminated())
  let f = b.finish()
  match f.body.term {
    Unreachable => ()
    _ => abort("expected Unreachable")
  }
  expect_verify_ok(f, "builder-unreachable")
}

///|
test "builder B01 stack underflow is E_SSA_BUILD_STACK_UNDERFLOW" {
  let b = Builder::new([], [I32], [])
  expect_build_error(StackUnderflow, "B01", fn() raise BuildError {
    b.bin(I32Add)
  })
}

///|
test "builder B02 operand type mismatch is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i64(2L)
  expect_build_error(TypeMismatch, "B02a", fn() raise BuildError {
    b.bin(I32Add)
  })
}

///|
test "builder missing results at fallthrough is E_SSA_BUILD_RET_ARITY" {
  let b = Builder::new([], [I32], [])
  expect_build_error(ReturnArity, "fallthrough-underflow", fn() raise BuildError {
    b.fallthrough()
  })
}

///|
test "builder B04 local index out of range is E_SSA_BUILD_BAD_LOCAL" {
  let b = Builder::new([], [I32], [])
  expect_build_error(BadLocal, "B04", fn() raise BuildError { b.local_get(5) })
}

///|
/// Phase 2a: 不変の非パラメータ local.get は関数入口のゼロ値 Const を参照する
/// （LocalGet op は発行しない。plan §1.1）。
test "builder immutable non-parameter local.get materializes a zero init" {
  let b = Builder::new([], [I32], [I32])
  b.local_get(0)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.local_inits.length(), 1)
  assert_eq(f.local_inits[0].0, 0)
  assert_eq(f.local_inits[0].1.index, 0)
  assert_eq(f.body.ops.length(), 1)
  assert_eq(f.body.ops[0].pos, -1)
  match f.body.ops[0].kind {
    Const(I32(0), out) => assert_eq(out.index, 0)
    _ => abort("expected synthetic zero const")
  }
  match f.body.term {
    Yield(args) => assert_eq(args, [t_v(0)])
    _ => abort("expected Yield")
  }
  expect_verify_ok(f, "builder-immutable-local-zero")
  assert_true(dump(f).contains("  init l0 -> v0 : i32"))
}

///|
test "builder mutable local zero init / local.set / local.get" {
  let b = Builder::new_with_mutable_locals([], [I32], [I32], [0])
  b.const_i32(5)
  b.local_set(0)
  b.local_get(0)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.mutable_locals, [0])
  assert_eq(f.local_inits.length(), 1)
  assert_eq(f.local_inits[0].0, 0)
  assert_eq(f.body.ops.length(), 4)
  assert_eq(f.body.ops[0].pos, -1)
  assert_eq(
    dump(f),
    "func params=[] results=[i32] locals=[i32]\n" +
    "  init l0 -> v0 : i32\n" +
    "  v1 = const 5 : i32\n" +
    "  op pos=1 local.set l0 v1\n" +
    "  op pos=2 local.get l0 -> v1 : i32\n" +
    "  yield v1\n",
  )
  expect_verify_ok(f, "builder-mutable-local")
}

///|
test "builder mutable param local.tee updates state and pushes a fresh value" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.const_i32(7)
  b.local_tee(0)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.local_inits.length(), 0)
  assert_eq(f.values.length(), 3)
  match f.body.ops[1].kind {
    LocalTee(idx, v, out) => {
      assert_eq(idx, 0)
      assert_eq(v.index, 1)
      assert_eq(out.index, 2)
      assert_eq(f.values[out.index], I32)
    }
    _ => abort("expected LocalTee")
  }
  match f.body.term {
    Yield(args) => assert_eq(args, [t_v(2)])
    _ => abort("expected Yield")
  }
  expect_verify_ok(f, "builder-local-tee")
}

///|
test "builder mutable param local.set then local.get uses the updated state" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.local_get(0)
  b.const_i32(1)
  b.local_set(0)
  b.local_get(0)
  b.bin(I32Add)
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    LocalGet(0, out) => assert_eq(out.index, 0)
    _ => abort("expected LocalGet of the parameter")
  }
  match f.body.ops[3].kind {
    LocalGet(0, out) => assert_eq(out.index, 1)
    _ => abort("expected LocalGet of the updated state")
  }
  expect_verify_ok(f, "builder-mutable-param")
}

///|
test "builder select pops cond/b/a and defines a fresh value" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i32(2)
  b.const_i32(0)
  b.select()
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[3].kind {
    Select(cond, a, bb, out) => {
      assert_eq(cond.index, 2)
      assert_eq(a.index, 0)
      assert_eq(bb.index, 1)
      assert_eq(out.index, 3)
      assert_eq(f.values[out.index], I32)
    }
    _ => abort("expected Select")
  }
  expect_verify_ok(f, "builder-select")
  assert_true(dump(f).contains("op pos=3 select v2, v0, v1 -> v3 : i32"))
}

///|
test "builder drop consumes a value and keeps the defining op" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.drop()
  b.const_i32(2)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.body.ops.length(), 3)
  match f.body.ops[1].kind {
    Drop(v) => assert_eq(v.index, 0)
    _ => abort("expected Drop")
  }
  expect_verify_ok(f, "builder-drop")
  assert_true(dump(f).contains("op pos=1 drop v0"))
}

///|
test "builder bin division builds a one-value Bin and i64 operands are typed" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin_div(I32DivS)
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Bin(I32DivS, lhs, rhs, out) => {
      assert_eq(lhs.index, 0)
      assert_eq(rhs.index, 1)
      assert_eq(f.values[out.index], I32)
    }
    _ => abort("expected Bin I32DivS")
  }
  expect_verify_ok(f, "builder-div-s")
  assert_true(dump(f).contains("v2 = i32.div_s v0, v1 : i32"))
  let b64 = Builder::new([], [I64], [])
  b64.const_i64(9L)
  b64.const_i64(3L)
  b64.bin(I64DivU)
  b64.fallthrough()
  expect_verify_ok(b64.finish(), "builder-div-u-i64")
}

///|
test "builder local.set of an immutable local is E_SSA_BUILD_BAD_LOCAL" {
  let b = Builder::new([], [], [I32])
  b.const_i32(1)
  expect_build_error(BadLocal, "set-immutable", fn() raise BuildError {
    b.local_set(0)
  })
}

///|
test "builder local.set of an out-of-range local is E_SSA_BUILD_BAD_LOCAL" {
  let b = Builder::new([], [], [])
  b.const_i32(1)
  expect_build_error(BadLocal, "set-range", fn() raise BuildError {
    b.local_set(3)
  })
}

///|
test "builder select with mismatched branch types is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i64(2L)
  b.const_i32(0)
  expect_build_error(TypeMismatch, "select-branch", fn() raise BuildError {
    b.select()
  })
}

///|
test "builder select with non-i32 condition is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.const_i32(2)
  b.const_i64(0L)
  expect_build_error(TypeMismatch, "select-cond", fn() raise BuildError {
    b.select()
  })
}

///|
test "builder division with mismatched operands is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I64], [])
  b.const_i32(1)
  b.const_i64(2L)
  expect_build_error(TypeMismatch, "div-operands", fn() raise BuildError {
    b.bin(I64DivS)
  })
}

///|
test "builder mutable_locals must be ascending and unique" {
  let b = Builder::new_with_mutable_locals([I32, I32], [], [], [1, 0])
  b.fallthrough()
  expect_build_error(BadLocal, "mut-order", fn() raise BuildError {
    let _ = b.finish()
  })
}

///|
test "builder mutable local index out of range is E_SSA_BUILD_BAD_LOCAL" {
  let b = Builder::new_with_mutable_locals([], [], [], [0])
  b.unreachable_()
  expect_build_error(BadLocal, "mut-range", fn() raise BuildError {
    let _ = b.finish()
  })
}

///|
test "builder reference local zero value is null sentinel" {
  let b = Builder::new_with_mutable_locals([], [], [FuncRef], [0])
  b.unreachable_()
  let f = b.finish()
  assert_eq(f.local_inits.length(), 1)
  assert_eq(f.local_inits[0].0, 0)
  match f.body.ops[0].kind {
    Const(lit, out) => {
      assert_eq(lit, NullRef(FuncRef))
      assert_eq(out, f.local_inits[0].1)
    }
    _ => abort("expected synthetic NullRef init op")
  }
}

///|
test "builder multiple mutable locals get ascending init lines and pos" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [I32, I32], [1, 2])
  b.local_get(1)
  b.local_get(2)
  b.bin(I32Add)
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.local_inits.length(), 2)
  assert_eq(f.local_inits[0].0, 1)
  assert_eq(f.local_inits[1].0, 2)
  assert_eq(f.body.ops[0].pos, -1)
  assert_eq(f.body.ops[1].pos, -2)
  assert_true(
    dump(f).contains("  init l1 -> v1 : i32\n  init l2 -> v2 : i32\n"),
  )
  expect_verify_ok(f, "builder-two-mutable")
}

///|
test "builder i64 mutable local zero init is 0L" {
  let b = Builder::new_with_mutable_locals([], [I64], [I64], [0])
  b.local_get(0)
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Const(lit, out) => {
      assert_eq(lit, ConstLit::I64(0L))
      assert_eq(out.index, 0)
    }
    _ => abort("expected synthetic zero const")
  }
  expect_verify_ok(f, "builder-i64-mutable")
}

///|
test "builder B05 return arity underflow is E_SSA_BUILD_RET_ARITY" {
  let b = Builder::new([], [I32], [])
  expect_build_error(ReturnArity, "B05b", fn() raise BuildError { b.return_() })
}

///|
test "builder instruction after terminator is E_SSA_BUILD_AFTER_TERMINATOR" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.return_()
  expect_build_error(AfterTerminator, "after-return", fn() raise BuildError {
    b.const_i32(2)
  })
  expect_build_error(AfterTerminator, "after-return-unreachable", fn() raise BuildError {
    b.unreachable_()
  })
}

///|
test "builder finish without terminator is E_SSA_BUILD_TERM_MISSING" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  expect_build_error(MissingTerminator, "finish-no-term", fn() raise BuildError {
    let _ = b.finish()
  })
}

///|
test "builder error Show includes the code name" {
  let b = Builder::new([], [I32], [])
  try {
    b.bin(I32Add)
    abort("expected BuildError")
  } catch {
    BuildError(kind, msg) => {
      assert_eq(kind, StackUnderflow)
      assert_true(msg.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
      assert_true(msg.contains("underflow"))
    }
  }
}

///|
test "builder i64 const and unit function verify clean" {
  let b = Builder::new([], [I64], [])
  b.const_i64(-1L)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-i64")
  let u = Builder::new([], [], [])
  u.fallthrough()
  expect_verify_ok(u.finish(), "builder-unit")
}
