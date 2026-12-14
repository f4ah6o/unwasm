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
test "builder non-parameter local.get is rejected in phase 1" {
  let b = Builder::new([I32], [I32], [I32])
  expect_build_error(BadLocal, "non-param-local", fn() raise BuildError {
    b.local_get(1)
  })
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
