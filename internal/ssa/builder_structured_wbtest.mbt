///|
/// Phase 3: 構造化制御（block / loop / if / br / br_if / br_table）の Builder
/// 正常系・負例。design §5.3-5.5、§6.4 の構造負例（Builder 側）。

///|
test "builder P01 block self-label br exits with results" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i32(7)
  b.br(0)
  b.end_block()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-block-self-br")
  assert_eq(
    dump(f),
    "func params=[] results=[i32] locals=[]\n" +
    "  op pos=0 block entry=[] out=[v1]\n" +
    "    region label=L0 params=[] results=[i32]\n" +
    "      v0 = const 7 : i32\n" +
    "      br L0 v0\n" +
    "  yield v1\n",
  )
}

///|
test "builder P02 block fallthrough yields its result" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i32(5)
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-block-yield")
  assert_eq(
    dump(f),
    "func params=[] results=[i32] locals=[]\n" +
    "  op pos=0 block entry=[] out=[v1]\n" +
    "    region label=L0 params=[] results=[i32 : v0]\n" +
    "      v0 = const 5 : i32\n" +
    "      yield v0\n" +
    "  yield v1\n",
  )
}

///|
test "builder block params become the region operand stack" {
  let b = Builder::new([], [I32], [])
  b.const_i32(5)
  b.block([I32], [I32])
  b.const_i32(1)
  b.bin(I32Add)
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  // const v0, block param_values v1, const v2, add v3, block out v4
  match f.body.ops[1].kind {
    Block(entry, region, out) => {
      assert_eq(entry, [t_v(0)])
      assert_eq(region.param_values, [t_v(1)])
      assert_eq(out, [t_v(4)])
      match region.term {
        Yield(args) => assert_eq(args, [t_v(3)])
        _ => abort("expected Yield")
      }
    }
    _ => abort("expected Block")
  }
  expect_verify_ok(f, "builder-block-params")
}

///|
test "builder multi-value block produces two outputs" {
  let b = Builder::new([], [I32, I64], [])
  b.block([], [I32, I64])
  b.const_i32(1)
  b.const_i64(2L)
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Block(_, region, out) => {
      assert_eq(region.results, [I32, I64])
      assert_eq(out, [t_v(2), t_v(3)])
      match region.term {
        Yield(args) => assert_eq(args, [t_v(0), t_v(1)])
        _ => abort("expected Yield")
      }
    }
    _ => abort("expected Block")
  }
  match f.body.term {
    Yield(args) => assert_eq(args, [t_v(2), t_v(3)])
    _ => abort("expected Yield")
  }
  expect_verify_ok(f, "builder-multi-value-block")
}

///|
test "builder loop continue does not reach the parent" {
  let b = Builder::new([], [], [])
  b.loop_([], [])
  b.br(0)
  b.end_loop()
  assert_true(b.is_terminated())
  let f = b.finish()
  match f.body.term {
    Unreachable => ()
    _ => abort("expected Unreachable for the body")
  }
  expect_verify_ok(f, "builder-loop-continue")
}

///|
test "builder loop br_if continue keeps the fallthrough path" {
  let b = Builder::new([], [], [])
  b.loop_([], [])
  b.const_i32(1)
  b.br_if(0)
  b.end_loop()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  match f.body.ops[0].kind {
    Loop(_, region, _) =>
      match region.ops[1].kind {
        BrIf(cond, target, args) => {
          assert_eq(cond, t_v(0))
          match target {
            Label(l) => assert_eq(l.index, 0)
            Function => abort("expected the loop label")
          }
          assert_eq(args, [])
        }
        _ => abort("expected BrIf")
      }
    _ => abort("expected Loop")
  }
  expect_verify_ok(f, "builder-loop-br-if")
}

///|
test "builder nested block inside loop continues the outer loop" {
  let b = Builder::new([], [], [])
  b.loop_([], [])
  b.block([], [])
  b.const_i32(1)
  b.br_if(1)
  b.end_block()
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-nested-loop-block")
  // loop > block > const/br_if
  match f.body.ops[0].kind {
    Loop(_, loop_region, _) =>
      match loop_region.ops[0].kind {
        Block(_, block_region, _) =>
          match block_region.ops[1].kind {
            BrIf(_, target, _) =>
              match target {
                Label(l) => assert_eq(l.index, 0)
                Function => abort("expected the loop label")
              }
            _ => abort("expected BrIf in the block")
          }
        _ => abort("expected Block in the loop")
      }
    _ => abort("expected Loop")
  }
}

///|
test "builder if builds two arms that share the if label" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.if_([], [I32])
  b.const_i32(1)
  b.else_()
  b.const_i32(2)
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-arms")
  assert_eq(
    dump(f),
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  op pos=1 if cond=v0 entry=[] out=[v3]\n" +
    "    region label=L0 params=[] results=[i32 : v1]\n" +
    "      v1 = const 1 : i32\n" +
    "      yield v1\n" +
    "    region label=L0 params=[] results=[i32 : v2]\n" +
    "      v2 = const 2 : i32\n" +
    "      yield v2\n" +
    "  yield v3\n",
  )
}

///|
test "builder if without else synthesizes a pass-through else region" {
  let b = Builder::new([I32], [], [])
  b.local_get(0)
  b.if_([], [])
  b.const_i32(1)
  b.drop()
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-no-else")
  match f.body.ops[0].kind {
    If(_, entry, then_region, else_region, out) => {
      assert_eq(entry, [])
      assert_eq(out, [])
      assert_eq(then_region.ops.length(), 2)
      assert_eq(else_region.ops.length(), 0)
      match else_region.term {
        Yield(args) => assert_eq(args, [])
        _ => abort("expected a pass-through Yield")
      }
      assert_true(then_region.label is Some(_))
      match (then_region.label, else_region.label) {
        (Some(a), Some(c)) => assert_eq(a.index, c.index)
        _ => abort("expected the shared if label")
      }
      // どちらの arm も同じ Wasm の if ラベルを指す。
      assert_eq(then_region.label.unwrap().index, 0)
    }
    _ => abort("expected If")
  }
}

///|
test "builder if condition must be i32" {
  let b = Builder::new([], [I32], [])
  b.const_i64(1L)
  expect_build_error(TypeMismatch, "if-cond", fn() raise BuildError {
    b.if_([], [])
  })
}

///|
test "builder block entry underflow is E_SSA_BUILD_STACK_UNDERFLOW" {
  let b = Builder::new([], [], [])
  expect_build_error(StackUnderflow, "block-entry", fn() raise BuildError {
    b.block([I32], [])
  })
}

///|
test "builder br depth out of range is E_SSA_BUILD_BAD_BRANCH" {
  let b = Builder::new([], [], [])
  b.block([], [])
  expect_build_error(BadBranch, "br-depth", fn() raise BuildError { b.br(2) })
}

///|
test "builder br argument type mismatch is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i64(1L)
  expect_build_error(TypeMismatch, "br-type", fn() raise BuildError { b.br(0) })
}

///|
test "builder br_if argument type mismatch is E_SSA_BUILD_TYPE_MISMATCH" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i64(1L)
  b.const_i32(0)
  expect_build_error(TypeMismatch, "br-if-type", fn() raise BuildError {
    b.br_if(0)
  })
}

///|
test "builder br_if to the function label is a conditional return" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(1)
  b.local_get(0)
  b.br_if(0)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-br-if-function")
  match f.body.ops[0].kind {
    BrIf(cond, target, args) => {
      assert_eq(cond, t_v(0))
      match target {
        Function => ()
        Label(_) => abort("expected the function label")
      }
      assert_eq(args, [t_v(1)])
    }
    _ => abort("expected BrIf")
  }
  assert_true(dump(f).contains("op pos=2 br_if cond=v0 target=fn args=[v1]"))
}

///|
test "builder br_table mixes a block label and the function label" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i32(7)
  b.const_i32(0)
  b.br_table([0, 1])
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-br-table")
  match f.body.ops[0].kind {
    Block(_, region, out) => {
      assert_eq(out, [t_v(2)])
      match region.term {
        BrTable(index, targets, args) => {
          assert_eq(index, t_v(1))
          assert_eq(targets.length(), 2)
          match targets[0] {
            Label(l) => assert_eq(l.index, 0)
            Function => abort("expected the block label first")
          }
          match targets[1] {
            Function => ()
            Label(_) => abort("expected the function label second")
          }
          assert_eq(args, [t_v(0)])
        }
        _ => abort("expected BrTable")
      }
    }
    _ => abort("expected Block")
  }
  assert_true(dump(f).contains("br_table [L0, fn] v1 v0"))
}

///|
test "builder br_table depth out of range is E_SSA_BUILD_BAD_BRANCH" {
  let b = Builder::new([], [], [])
  b.block([], [])
  b.const_i32(0)
  expect_build_error(BadBranch, "br-table-depth", fn() raise BuildError {
    b.br_table([2])
  })
}

///|
test "builder then arm early return keeps the else reachable" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.const_i32(1)
  b.if_([], [I32])
  b.const_i32(10)
  b.return_()
  b.else_()
  b.const_i32(20)
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-return")
  match f.body.ops[1].kind {
    If(_, _, then_region, else_region, out) => {
      assert_eq(out.length(), 1)
      match then_region.term {
        Return(args) => assert_eq(args, [t_v(2)])
        _ => abort("expected Return in the then arm")
      }
      match else_region.term {
        Yield(args) => assert_eq(args, [t_v(3)])
        _ => abort("expected Yield in the else arm")
      }
    }
    _ => abort("expected If")
  }
}

///|
test "builder block that returns makes the parent unreachable" {
  let b = Builder::new([], [], [])
  b.block([], [])
  b.return_()
  b.end_block()
  assert_true(b.is_terminated())
  expect_build_error(AfterTerminator, "after-returning-block", fn() raise BuildError {
    b.const_i32(1)
  })
  let f = b.finish()
  expect_verify_ok(f, "builder-returning-block")
  match f.body.term {
    Unreachable => ()
    _ => abort("expected Unreachable for the body")
  }
}

///|
test "builder if without else is reachable when the then arm returns" {
  let b = Builder::new([], [], [])
  b.const_i32(1)
  b.if_([], [])
  b.return_()
  b.end_if()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-return-no-else")
}

///|
test "builder state threads through a block and back to the parent" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.local_get(0)
  b.block([], [])
  b.const_i32(9)
  b.local_set(0)
  b.end_block()
  b.local_get(0)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-state-block")
  assert_eq(
    dump(f),
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  op pos=0 local.get l0 -> v0 : i32\n" +
    "  op pos=1 block entry=[v0] out=[v3]\n" +
    "    region label=L0 params=[i32 : v1] results=[i32 : v2] vp=0 vr=0\n" +
    "      v2 = const 9 : i32\n" +
    "      op pos=3 local.set l0 v2\n" +
    "      yield v2\n" +
    "  op pos=4 local.get l0 -> v3 : i32\n" +
    "  yield v3\n",
  )
}

///|
test "builder if arms join the state in the out state slot" {
  let b = Builder::new_with_mutable_locals([], [I32], [I32], [0])
  b.const_i32(1)
  b.if_([], [])
  b.const_i32(10)
  b.local_set(0)
  b.else_()
  b.const_i32(20)
  b.local_set(0)
  b.end_if()
  b.local_get(0)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-state-if-join")
  // body.ops[0] は合成ゼロ初期化（init l0 -> v0）。
  match f.body.ops[2].kind {
    If(_, entry, _, _, out) => {
      // state init v0, then state param v2, else state param v4, out state v6
      assert_eq(entry, [t_v(0)])
      assert_eq(out, [t_v(6)])
    }
    _ => abort("expected If")
  }
  match f.body.ops[3].kind {
    LocalGet(0, out) => assert_eq(out, t_v(6))
    _ => abort("expected LocalGet of the joined state")
  }
}

///|
test "builder br_if to the function label appends the current state values" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [I32], [0])
  // state init v0 (local 0), value for Func.results v1, cond v0
  b.const_i32(42)
  b.local_get(0)
  b.br_if(0)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-br-if-function-state")
  match f.body.ops[2].kind {
    BrIf(cond, target, args) => {
      assert_eq(cond, t_v(0))
      match target {
        Function => ()
        Label(_) => abort("expected the function label")
      }
      // Func.results ++ 現在の状態値列
      assert_eq(args, [t_v(1), t_v(0)])
    }
    _ => abort("expected BrIf")
  }
}

///|
test "builder block self-label br_if escapes while the fallthrough continues" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i32(5)
  b.const_i32(1)
  b.br_if(0)
  b.const_i32(9)
  b.end_block()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-block-br-if")
  match f.body.ops[0].kind {
    Block(_, region, _) =>
      match region.ops[2].kind {
        BrIf(_, target, args) => {
          match target {
            Label(l) => assert_eq(l.index, 0)
            Function => abort("expected the block label")
          }
          assert_eq(args, [t_v(0)])
        }
        _ => abort("expected BrIf")
      }
    _ => abort("expected Block")
  }
}

///|
test "builder end without an open region is E_SSA_BUILD_BAD_REGION" {
  let b = Builder::new([], [], [])
  expect_build_error(BadRegion, "end-no-frame", fn() raise BuildError {
    b.end_block()
  })
}

///|
test "builder end with a mismatched region kind is E_SSA_BUILD_BAD_REGION" {
  let b = Builder::new([], [], [])
  b.block([], [])
  expect_build_error(BadRegion, "end-kind", fn() raise BuildError {
    b.end_loop()
  })
}

///|
test "builder else without an if is E_SSA_BUILD_BAD_REGION" {
  let b = Builder::new([], [], [])
  b.block([], [])
  expect_build_error(BadRegion, "else-no-if", fn() raise BuildError {
    b.else_()
  })
}

///|
test "builder duplicated else is E_SSA_BUILD_BAD_REGION" {
  let b = Builder::new([], [], [])
  b.const_i32(1)
  b.if_([], [])
  b.else_()
  expect_build_error(BadRegion, "else-twice", fn() raise BuildError {
    b.else_()
  })
}

///|
test "builder finish with an open region is E_SSA_BUILD_BAD_REGION" {
  let b = Builder::new([], [], [])
  b.block([], [])
  expect_build_error(BadRegion, "finish-open", fn() raise BuildError {
    let _ = b.finish()
  })
}

///|
test "builder structured dump is deterministic" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [I32], [1])
  b.const_i32(3)
  b.local_set(1)
  b.block([], [])
  b.const_i32(1)
  b.if_([], [])
  b.local_get(0)
  b.local_set(1)
  b.else_()
  b.const_i32(2)
  b.local_set(1)
  b.end_if()
  b.end_block()
  b.local_get(1)
  b.fallthrough()
  let f1 = b.finish()
  let b2 = Builder::new_with_mutable_locals([I32], [I32], [I32], [1])
  b2.const_i32(3)
  b2.local_set(1)
  b2.block([], [])
  b2.const_i32(1)
  b2.if_([], [])
  b2.local_get(0)
  b2.local_set(1)
  b2.else_()
  b2.const_i32(2)
  b2.local_set(1)
  b2.end_if()
  b2.end_block()
  b2.local_get(1)
  b2.fallthrough()
  let f2 = b2.finish()
  expect_verify_ok(f1, "builder-deterministic")
  assert_eq(dump(f1), dump(f2))
  assert_eq(dump(f1), dump(f1))
}

///|
/// 子孫からの脱出分岐（ここでは inner block から if ラベルへの Br）は if の
/// 正常出口なので、if の後続は到達可能（design §5.5 の脱出経路）。
test "builder nested block escaping the if label keeps the parent reachable" {
  let b = Builder::new([I32], [], [])
  b.local_get(0)
  b.if_([], [])
  b.block([], [])
  b.br(1)
  b.end_block()
  assert_true(b.is_terminated())
  b.end_if()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-nested-if-escape")
  match f.body.ops[0].kind {
    If(_, _, then_region, else_region, _) => {
      match then_region.ops[0].kind {
        Block(_, inner, _) =>
          match inner.term {
            Br(label, args) => {
              assert_eq(label.index, 0)
              assert_eq(args, [])
            }
            _ => abort("expected Br to the if label")
          }
        _ => abort("expected Block in the then arm")
      }
      match else_region.term {
        Yield(args) => assert_eq(args, [])
        _ => abort("expected the synthesized else Yield")
      }
    }
    _ => abort("expected If")
  }
}

///|
/// inner block から outer block ラベルへの脱出は outer block の正常出口。
/// outer の term が Unreachable でも後続は到達可能。
test "builder nested block escaping the outer block label keeps the parent reachable" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.block([], [])
  b.const_i32(7)
  b.br(1)
  b.end_block()
  b.end_block()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-nested-block-escape")
  match f.body.ops[0].kind {
    Block(_, outer, out) => {
      assert_eq(out, [t_v(1)])
      match outer.term {
        Unreachable => ()
        _ => abort("expected the outer block to be Unreachable")
      }
      match outer.ops[0].kind {
        Block(_, inner, _) =>
          match inner.term {
            Br(_, args) => assert_eq(args, [t_v(0)])
            _ => abort("expected Br to the outer block label")
          }
        _ => abort("expected the inner Block")
      }
    }
    _ => abort("expected the outer Block")
  }
}

///|
/// 条件付き脱出（nested br_if で outer block ラベルへ）も正常出口の経路になる。
test "builder nested br_if escape marks the outer block reachable" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.block([], [])
  b.const_i32(3)
  b.const_i32(1)
  b.br_if(1)
  b.end_block()
  b.unreachable_()
  b.end_block()
  assert_false(b.is_terminated())
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-nested-br-if-escape")
  match f.body.ops[0].kind {
    Block(_, outer, _) => {
      match outer.term {
        Unreachable => ()
        _ => abort("expected the outer block to be Unreachable")
      }
      match outer.ops[0].kind {
        Block(_, inner, _) =>
          match inner.ops[2].kind {
            BrIf(_, target, args) => {
              match target {
                Label(l) => assert_eq(l.index, 0)
                Function => abort("expected the outer block label")
              }
              assert_eq(args, [t_v(0)])
            }
            _ => abort("expected BrIf in the inner block")
          }
        _ => abort("expected the inner Block")
      }
    }
    _ => abort("expected the outer Block")
  }
}

///|
/// loop の多値 params（continue で次反復へ値を運ぶ）。
test "builder loop params are carried by a self br continue" {
  let b = Builder::new([], [I32], [])
  b.const_i32(1)
  b.loop_([I32], [I32])
  b.const_i32(2)
  b.br(0)
  b.end_loop()
  assert_true(b.is_terminated())
  let f = b.finish()
  expect_verify_ok(f, "builder-loop-params")
  match f.body.ops[1].kind {
    Loop(entry, region, out) => {
      assert_eq(entry, [t_v(0)])
      assert_eq(region.params, [I32])
      assert_eq(out, [t_v(3)])
      match region.term {
        Br(label, args) => {
          assert_eq(label.index, 0)
          assert_eq(args, [t_v(2)])
        }
        _ => abort("expected a continue Br")
      }
    }
    _ => abort("expected Loop")
  }
}

///|
/// br_if で外側 block ラベルへ脱出しつつ、非分岐側はそのまま継続する。
test "builder br_if to an outer block label escapes with the outer results" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.block([], [])
  b.const_i32(5)
  b.const_i32(1)
  b.br_if(1)
  b.end_block()
  b.const_i32(9)
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-br-if-outer")
  match f.body.ops[0].kind {
    Block(_, outer, out) => {
      assert_eq(out, [t_v(3)])
      match outer.term {
        Yield(args) => assert_eq(args, [t_v(2)])
        _ => abort("expected the outer block Yield")
      }
      match outer.ops[0].kind {
        Block(_, inner, _) =>
          match inner.ops[2].kind {
            BrIf(_, target, args) => {
              match target {
                Label(l) => assert_eq(l.index, 0)
                Function => abort("expected the outer block label")
              }
              assert_eq(args, [t_v(0)])
            }
            _ => abort("expected BrIf")
          }
        _ => abort("expected the inner Block")
      }
    }
    _ => abort("expected the outer Block")
  }
}

///|
/// ループ運搬 local: continue は現在の状態値、正常終了は状態結果を out の状態部分へ。
test "builder loop carries a mutable local through continue and fallthrough" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.loop_([], [I32])
  b.local_get(0)
  b.br_if(0)
  b.const_i32(10)
  b.local_set(0)
  b.const_i32(5)
  b.end_loop()
  b.local_get(0)
  b.drop()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-loop-carried-local")
  match f.body.ops[0].kind {
    Loop(entry, region, out) => {
      assert_eq(entry, [t_v(0)])
      assert_eq(out, [t_v(4), t_v(5)])
      match region.term {
        Yield(args) => assert_eq(args, [t_v(3), t_v(2)])
        _ => abort("expected Yield")
      }
    }
    _ => abort("expected Loop")
  }
  match f.body.ops[1].kind {
    LocalGet(0, out) => assert_eq(out, t_v(5))
    _ => abort("expected LocalGet of the loop out state")
  }
}

///|
/// then が return し else が状態を更新する if: out の状態部分が join され、
/// 後続の式（ここでは bin）がその状態値を使える。
test "builder if with a returning then arm joins the else state" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.local_get(0)
  b.if_([], [I32])
  b.const_i32(1)
  b.return_()
  b.else_()
  b.const_i32(2)
  b.local_set(0)
  b.const_i32(3)
  b.end_if()
  b.local_get(0)
  b.bin(I32Add)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-return-state")
  match f.body.ops[1].kind {
    If(_, _, then_region, else_region, out) => {
      assert_eq(out, [t_v(6), t_v(7)])
      match then_region.term {
        Return(args) => assert_eq(args, [t_v(2)])
        _ => abort("expected Return in the then arm")
      }
      match else_region.term {
        Yield(args) => assert_eq(args, [t_v(5), t_v(4)])
        _ => abort("expected Yield in the else arm")
      }
    }
    _ => abort("expected If")
  }
  match f.body.ops[3].kind {
    Bin(I32Add, lhs, rhs, _) => {
      assert_eq(lhs, t_v(6))
      assert_eq(rhs, t_v(7))
    }
    _ => abort("expected Bin over the if out values")
  }
}

///|
/// if のブロック引数（多値）と else 省略の pass-through: 両枝の params が
/// そのまま結果になる。
test "builder if with block params and omitted else passes them through" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.const_i32(1)
  b.if_([I32], [I32])
  b.const_i32(2)
  b.bin(I32Add)
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "builder-if-params")
  match f.body.ops[1].kind {
    If(cond, entry, then_region, else_region, out) => {
      assert_eq(cond, t_v(1))
      assert_eq(entry, [t_v(0)])
      assert_eq(then_region.params, [I32])
      assert_eq(then_region.param_values, [t_v(2)])
      assert_eq(out, [t_v(6)])
      match then_region.term {
        Yield(args) => assert_eq(args, [t_v(4)])
        _ => abort("expected Yield in the then arm")
      }
      // pass-through else: param_values をそのまま結果として返す。
      assert_eq(else_region.param_values, [t_v(5)])
      match else_region.term {
        Yield(args) => assert_eq(args, else_region.param_values)
        _ => abort("expected a pass-through Yield")
      }
    }
    _ => abort("expected If")
  }
}
