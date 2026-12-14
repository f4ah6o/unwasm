///|
/// Verifier の負例（fixtures.md §5 C01〜C24）と正常系（§5.1 P01〜P05）。
/// 手組み IR を verify に通し、期待する E_SSA_* が出ることを検査する。
/// メッセージ本文は golden にしない（code と位置のみ）。

///|
test "verify C01 undefined value: Yield references out-of-range value" {
  let f = t_func(
    [I32],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(0, Const(I32(1), t_v(1)))], Yield([t_v(9)])),
  )
  expect_verify_first_code(f, UndefinedValue, "C01")
}

///|
test "verify C02 type mismatch: i64 operand of i32 bin" {
  let f = t_func(
    [I32, I64],
    [I32],
    [I32, I64, I32],
    t_body(
      [I32],
      [t_op(0, Bin(I32Add, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "C02")
}

///|
test "verify C03 duplicate definition: same ValueId defined twice" {
  let f = t_func(
    [],
    [I32],
    [I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(1), t_v(0))), t_op(1, Const(I32(2), t_v(0)))],
      Yield([t_v(0)]),
    ),
  )
  expect_verify_first_code(f, DuplicateDefinition, "C03")
}

///|
test "verify C04 use before definition in the same region" {
  let f = t_func(
    [I32],
    [I32],
    [I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Bin(I32Add, t_v(0), t_v(2), t_v(1))),
        t_op(1, Const(I32(1), t_v(2))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, UseBeforeDef, "C04")
}

///|
test "verify C05 out of scope: child region value used in parent" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [t_op(0, Const(I32(42), t_v(2)))],
    Yield([]),
  )
  let f = t_func(
    [I32],
    [I32],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(1, Block([], child, [])),
        t_op(2, Bin(I32Add, t_v(0), t_v(2), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, OutOfScope, "C05")
}

///|
test "verify C06 bad label: br to a label no region defines" {
  let f = t_func([I32], [I32], [I32], t_body([I32], [], Br(t_l(0), [t_v(0)])))
  expect_verify_first_code(f, BadLabel, "C06")
}

///|
test "verify C07 br arity: self block label with 1 arg but 2 results" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32, I32],
    0,
    2,
    [],
    Br(t_l(0), [t_v(0)]),
  )
  let f = t_func(
    [I32],
    [I32, I32],
    [I32, I32, I32],
    t_body(
      [I32, I32],
      [t_op(1, Block([], child, [t_v(1), t_v(2)]))],
      Yield([t_v(1), t_v(2)]),
    ),
  )
  expect_verify_first_code(f, BrArity, "C07")
}

///|
test "verify C08 br type: block label expects i32, i64 passed" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [],
    Br(t_l(0), [t_v(0)]),
  )
  let f = t_func(
    [I64],
    [I32],
    [I64, I32],
    t_body([I32], [t_op(1, Block([], child, [t_v(1)]))], Yield([t_v(1)])),
  )
  expect_verify_first_code(f, BrType, "C08")
}

///|
test "verify C09 br_table type: targets have different type vectors" {
  let inner = t_region(
    Some(t_l(1)),
    [],
    [],
    [I64],
    0,
    1,
    [t_op(0, Const(I64(5L), t_v(0))), t_op(1, Const(I32(0), t_v(1)))],
    BrTable(t_v(1), [Label(t_l(1)), Label(t_l(0))], [t_v(0)]),
  )
  let outer = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(0, Const(I32(1), t_v(2))), t_op(1, Block([], inner, [t_v(3)]))],
    Yield([t_v(2)]),
  )
  let f = t_func(
    [],
    [I32],
    [I64, I32, I32, I64, I32],
    t_body([I32], [t_op(0, Block([], outer, [t_v(4)]))], Yield([t_v(4)])),
  )
  expect_verify_first_code(f, BrTableType, "C09")
}

///|
test "verify C10 if arms: then i32 result vs else i64 result" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(2), t_v(1)))],
    Yield([t_v(1)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I64],
    0,
    1,
    [t_op(2, Const(I64(3L), t_v(2)))],
    Yield([t_v(2)]),
  )
  let f = t_func(
    [],
    [I32],
    [I32, I32, I64, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(1), t_v(0))),
        t_op(1, If(t_v(0), [], then_region, else_region, [t_v(3)])),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, IfArm, "C10")
}

///|
test "verify C11 yield arity mismatch" {
  let f = t_func(
    [I32],
    [I32, I32],
    [I32],
    t_body([I32, I32], [], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, YieldArity, "C11")
}

///|
test "verify C12 return arity mismatch" {
  let f = t_func(
    [I32, I32],
    [I32],
    [I32, I32],
    t_body([I32], [], Return([t_v(0), t_v(1)])),
  )
  expect_verify_first_code(f, RetArity, "C12")
}

///|
test "verify C13a state arity: loop region misses state slots" {
  // mutable_locals=[0] なのに loop の params/results に状態スロットが無い。
  let loop_region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    1,
    1,
    [],
    Yield([t_v(1)]),
  )
  let f = t_func_mut(
    [I32],
    [I32],
    [0],
    [I32, I32, I32],
    t_body(
      [I32],
      [t_op(1, Loop([t_v(0)], loop_region, [t_v(2)]))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, StateArity, "C13a")
}

///|
test "verify C13b state type: state slot type differs from mutable local" {
  let loop_region = t_region(
    Some(t_l(0)),
    [I32, I64],
    [t_v(1), t_v(3)],
    [I32, I64],
    1,
    1,
    [],
    Yield([t_v(1), t_v(3)]),
  )
  let f = t_func_mut(
    [I32],
    [I32, I64],
    [0],
    [I32, I32, I64, I64, I32, I64],
    t_body(
      [I32, I64],
      [
        t_op(0, Const(I64(0L), t_v(2))),
        t_op(1, Loop([t_v(0), t_v(2)], loop_region, [t_v(4), t_v(5)])),
      ],
      Yield([t_v(4), t_v(5)]),
    ),
  )
  expect_verify_first_code(f, StateType, "C13b")
}

///|
test "verify C14 effect order: control op pos reversed inside loop" {
  // DFS では body の Loop(pos=5) の後に子領域の BrIf(pos=1) をたどる。
  let loop_region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [],
    1,
    0,
    [t_op(1, BrIf(t_v(0), Label(t_l(0)), [t_v(1)]))],
    Yield([]),
  )
  let f = t_func(
    [],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(0, Const(I32(0), t_v(0))), t_op(5, Loop([t_v(0)], loop_region, []))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "C14")
}

///|
test "verify C15 block input arity mismatch" {
  let child = t_region(
    Some(t_l(0)),
    [I32, I32],
    [t_v(1), t_v(2)],
    [],
    2,
    0,
    [],
    Yield([]),
  )
  let f = t_func(
    [I32],
    [],
    [I32, I32, I32],
    t_body([], [t_op(1, Block([t_v(0)], child, []))], Yield([])),
  )
  expect_verify_first_code(f, BlockInput, "C15")
}

///|
test "verify C16 bad label: parent branches to child region label" {
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, [], Yield([]))
  let f = t_func(
    [],
    [],
    [],
    t_body([], [t_op(0, Block([], child, []))], Br(t_l(0), [])),
  )
  expect_verify_first_code(f, BadLabel, "C16")
}

///|
test "verify C17 state order: mutable_locals not ascending" {
  let f = t_func_mut(
    [I32, I32],
    [],
    [1, 0],
    [I32, I32],
    t_body([], [], Yield([])),
  )
  expect_verify_first_code(f, StateOrder, "C17")
}

///|
test "verify C18 br type: loop self-label continue with i64 arg" {
  let loop_region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(2)],
    [I32],
    1,
    1,
    [],
    Br(t_l(0), [t_v(1)]),
  )
  let f = t_func(
    [I32, I64],
    [I32],
    [I32, I64, I32, I32],
    t_body(
      [I32],
      [t_op(1, Loop([t_v(0)], loop_region, [t_v(3)]))],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, BrType, "C18")
}

///|
test "verify C19 block out arity: out=[] but region results=[i32]" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(0, Const(I32(7), t_v(0)))],
    Yield([t_v(0)]),
  )
  let f = t_func(
    [],
    [],
    [I32],
    t_body([], [t_op(1, Block([], child, []))], Yield([])),
  )
  expect_verify_first_code(f, BlockOut, "C19")
}

///|
test "verify C20 state layout: body region must have params=[]" {
  let body = t_region(None, [I32, I32], [], [], 1, 0, [], Yield([]))
  let f = t_func([], [], [], body)
  expect_verify_first_code(f, StateLayout, "C20")
}

///|
test "verify C21 if cond must be i32" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(0, Const(I32(2), t_v(2)))],
    Yield([t_v(2)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(0, Const(I32(3), t_v(3)))],
    Yield([t_v(3)]),
  )
  let f = t_func(
    [I64],
    [I32],
    [I64, I32, I32, I32],
    t_body(
      [I32],
      [t_op(1, If(t_v(0), [], then_region, else_region, [t_v(1)]))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "C21")
}

///|
test "verify C22 br_if argument type mismatch" {
  let block_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [
      t_op(1, Const(I32(0), t_v(1))),
      t_op(2, BrIf(t_v(1), Label(t_l(0)), [t_v(0)])),
      t_op(3, Const(I32(5), t_v(3))),
    ],
    Yield([t_v(3)]),
  )
  let f = t_func(
    [I64],
    [I32],
    [I64, I32, I32, I32],
    t_body([I32], [t_op(1, Block([], block_region, [t_v(2)]))], Yield([t_v(2)])),
  )
  expect_verify_first_code(f, BrType, "C22")
}

///|
test "verify C23 nested return arity mismatch" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(2), t_v(3)))],
    Return([t_v(3)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(2, Const(I32(3), t_v(4)))],
    Yield([t_v(4)]),
  )
  let f = t_func(
    [I64, I64],
    [I64, I64],
    [I64, I64, I32, I32, I32, I32],
    t_body(
      [I64, I64],
      [
        t_op(0, Const(I32(1), t_v(2))),
        t_op(2, If(t_v(2), [], then_region, else_region, [t_v(5)])),
      ],
      Return([t_v(0), t_v(1)]),
    ),
  )
  expect_verify_first_code(f, RetArity, "C23")
}

///|
test "verify C24 param_values type mismatch" {
  let child = t_region(Some(t_l(0)), [I32], [t_v(2)], [], 1, 0, [], Yield([]))
  let f = t_func(
    [I32],
    [],
    [I32, I32, I64],
    t_body([], [t_op(1, Block([t_v(0)], child, []))], Yield([])),
  )
  expect_verify_first_code(f, ParamType, "C24")
}

// ---------------------------------------------------------------------------
// 正常系（構造 fixture）
// ---------------------------------------------------------------------------

///|
test "verify P01 block self-label br exits with results" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(7), t_v(0)))],
    Br(t_l(0), [t_v(0)]),
  )
  let f = t_func(
    [],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(0, Block([], child, [t_v(1)]))], Yield([t_v(1)])),
  )
  expect_verify_ok(f, "P01")
}

///|
test "verify P02 loop self-label br_if is a continue" {
  let loop_region = t_region(
    Some(t_l(1)),
    [I32],
    [t_v(1)],
    [],
    1,
    0,
    [t_op(2, BrIf(t_v(0), Label(t_l(1)), [t_v(1)]))],
    Yield([]),
  )
  let f = t_func(
    [],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(0, Const(I32(0), t_v(0))), t_op(1, Loop([t_v(0)], loop_region, []))],
      Yield([]),
    ),
  )
  expect_verify_ok(f, "P02")
}

///|
test "verify P03 br_if to the function label is a conditional return" {
  let f = t_func(
    [I32],
    [I32],
    [I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(5), t_v(1))),
        t_op(1, BrIf(t_v(0), Function, [t_v(1)])),
        t_op(2, Const(I32(6), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_ok(f, "P03")
}

///|
test "verify P04 br_table with label and function targets of equal type" {
  let outer = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(7), t_v(1)))],
    BrTable(t_v(0), [Label(t_l(0)), Function], [t_v(1)]),
  )
  let f = t_func(
    [],
    [I32],
    [I32, I32, I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(0), t_v(0))), t_op(2, Block([], outer, [t_v(2)]))],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_ok(f, "P04")
}

///|
test "verify P05 nested return in the else arm" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(1), t_v(2)))],
    Yield([t_v(2)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I32],
    0,
    1,
    [],
    Return([t_v(1)]),
  )
  let f = t_func(
    [I32, I64],
    [I64],
    [I32, I64, I32, I32],
    t_body(
      [I64],
      [t_op(0, If(t_v(0), [], then_region, else_region, [t_v(3)]))],
      Return([t_v(1)]),
    ),
  )
  expect_verify_ok(f, "P05")
}

// ---------------------------------------------------------------------------
// 正常系（平坦関数）と位置情報
// ---------------------------------------------------------------------------

///|
test "verify flat function built by Builder has no errors" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(I32Add)
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "flat-add")
}

///|
test "verify error carries region path and op index" {
  let f = t_func(
    [I32, I64],
    [I32],
    [I32, I64, I32],
    t_body(
      [I32],
      [t_op(0, Bin(I32Add, t_v(0), t_v(1), t_v(2)))],
      Yield([t_v(2)]),
    ),
  )
  let errors = verify(f)
  if errors.length() == 0 {
    abort("expected a verifier error")
  }
  assert_eq(errors[0].region_path, "0")
  assert_eq(errors[0].op_index, 0)
  assert_true(show_errors(errors).contains("E_SSA_TYPE_MISMATCH"))
}

///|
test "verify parameters are visible throughout the body" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.const_i32(1)
  b.bin(I32Add)
  b.fallthrough()
  expect_verify_ok(b.finish(), "param-visible")
}

///|
test "verify C25 duplicate label definitions are E_SSA_BAD_LABEL" {
  let first = t_region(Some(t_l(0)), [], [], [], 0, 0, [], Yield([]))
  let second = t_region(Some(t_l(0)), [], [], [], 0, 0, [], Yield([]))
  let f = t_func(
    [],
    [],
    [],
    t_body(
      [],
      [t_op(0, Block([], first, [])), t_op(1, Block([], second, []))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, BadLabel, "C25")
}

///|
test "verify C26 missing param_values is E_SSA_PARAM_TYPE" {
  let child = t_region(Some(t_l(0)), [I32], [], [], 1, 0, [], Yield([]))
  let f = t_func(
    [I32],
    [],
    [I32],
    t_body([], [t_op(1, Block([t_v(0)], child, []))], Yield([])),
  )
  expect_verify_first_code(f, ParamType, "C26")
}

///|
test "verify P06 return inside a block region" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(1), t_v(1)))],
    Return([t_v(1)]),
  )
  let f = t_func(
    [I32],
    [I32],
    [I32, I32, I32],
    t_body([I32], [t_op(0, Block([], child, [t_v(2)]))], Return([t_v(0)])),
  )
  expect_verify_ok(f, "P06")
}

// ---------------------------------------------------------------------------
// Phase 2a: 可変 local の状態写像・select・drop・除算
// ---------------------------------------------------------------------------

///|
/// 可変な非パラメータ local のゼロ初期化 → set → get のデータフロー。
test "verify P07 mutable local zero init, set and get form a state dataflow" {
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32],
    t_body(
      [I32],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(5), t_v(1))),
        t_op(1, LocalSet(0, t_v(1))),
        t_op(2, LocalGet(0, t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_ok(f, "P07")
}

///|
test "verify P08 local.tee defines a fresh value and updates the state" {
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(7), t_v(1))),
        t_op(1, LocalTee(0, t_v(1), t_v(2))),
        // state は tee の value（v1）に更新される（out の v2 ではない）。
        t_op(2, LocalGet(0, t_v(1))),
      ],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_ok(f, "P08")
}

///|
test "verify P09 select with evaluated branches is pure and well typed" {
  let f = t_func(
    [],
    [I32],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(1), t_v(0))),
        t_op(1, Const(I32(2), t_v(1))),
        t_op(2, Const(I32(0), t_v(2))),
        t_op(3, Select(t_v(2), t_v(0), t_v(1), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_ok(f, "P09")
}

///|
test "verify P10 division is a one-value trap op and init pos is not an effect" {
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(6), t_v(1))),
        t_op(1, Bin(I32DivS, t_v(1), t_v(1), t_v(2))),
        t_op(2, LocalSet(0, t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_ok(f, "P10")
}

///|
test "verify C27 local.get of an immutable local is E_SSA_LOCAL_STATE" {
  let f = t_func(
    [I32],
    [I32],
    [I32, I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(1), t_v(1))), t_op(1, LocalGet(0, t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, LocalState, "C27")
}

///|
test "verify C28 local.get out must be the current state value (E_SSA_LOCAL_STATE)" {
  // 可変パラメータ [0] の現在状態は v0 だが、out は v1 を指している。
  let f = t_func_mut(
    [I32],
    [I32],
    [0],
    [I32, I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(1), t_v(1))), t_op(1, LocalGet(0, t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, LocalState, "C28")
}

///|
test "verify C29 local.set value type mismatch is E_SSA_LOCAL_TYPE" {
  let f = t_func_mut(
    [I32],
    [],
    [0],
    [I32, I64],
    t_body(
      [],
      [t_op(0, Const(I64(1L), t_v(1))), t_op(1, LocalSet(0, t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, LocalType, "C29")
}

///|
test "verify C30 local.set of an immutable local is E_SSA_LOCAL_STATE" {
  let f = t_func(
    [I32],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(0, Const(I32(1), t_v(1))), t_op(1, LocalSet(0, t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, LocalState, "C30")
}

///|
test "verify C31 local.tee output type mismatch is E_SSA_LOCAL_TYPE" {
  let f = t_func_mut(
    [I32],
    [],
    [0],
    [I32, I64],
    t_body([], [t_op(0, LocalTee(0, t_v(0), t_v(1)))], Yield([])),
  )
  expect_verify_first_code(f, LocalType, "C31")
}

///|
test "verify C32 select condition must be i32 (E_SSA_SELECT_TYPE)" {
  let f = t_func(
    [I64],
    [I32],
    [I64, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, Const(I32(2), t_v(2))),
        t_op(2, Select(t_v(0), t_v(1), t_v(2), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, SelectType, "C32")
}

///|
test "verify C33 select branch types must match (E_SSA_SELECT_TYPE)" {
  let f = t_func(
    [],
    [I32],
    [I32, I32, I64, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(1), t_v(0))),
        t_op(1, Const(I32(2), t_v(1))),
        t_op(2, Const(I64(3L), t_v(2))),
        t_op(3, Const(I32(0), t_v(3))),
        t_op(4, Select(t_v(3), t_v(0), t_v(2), t_v(4))),
      ],
      Yield([t_v(4)]),
    ),
  )
  expect_verify_first_code(f, SelectType, "C33")
}

///|
test "verify C34 select output type mismatch is E_SSA_SELECT_TYPE" {
  let f = t_func(
    [],
    [I32],
    [I32, I32, I32, I64],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(1), t_v(0))),
        t_op(1, Const(I32(2), t_v(1))),
        t_op(2, Const(I32(0), t_v(2))),
        t_op(3, Select(t_v(2), t_v(0), t_v(1), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, SelectType, "C34")
}

///|
test "verify C35 division operand type mismatch is E_SSA_TYPE_MISMATCH" {
  let f = t_func(
    [I32],
    [I32],
    [I32, I64, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I64(1L), t_v(1))),
        t_op(1, Bin(I64DivS, t_v(1), t_v(1), t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "C35")
}

///|
test "verify C36 division effect order reversal is E_SSA_EFFECT_ORDER" {
  let f = t_func(
    [I32, I32],
    [I32],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(3, Bin(I32DivS, t_v(0), t_v(1), t_v(2))),
        t_op(2, Bin(I32DivU, t_v(0), t_v(1), t_v(3))),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "C36")
}

///|
test "verify C37 synthetic init op with non-negative pos is E_SSA_INIT" {
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32],
    t_body([I32], [t_op(0, Const(I32(0), t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, Init, "C37")
}

///|
test "verify C38 mutable local missing zero init is E_SSA_INIT" {
  let f = t_func_full([], [], [I32], [0], [], [I32], t_body([], [], Yield([])))
  expect_verify_first_code(f, Init, "C38")
}

///|
test "verify C39 zero init type mismatch is E_SSA_INIT" {
  let f = t_func_full(
    [],
    [],
    [I64],
    [0],
    [t_init(0, t_v(0))],
    [I32],
    t_body([], [t_op(-1, Const(I32(0), t_v(0)))], Yield([])),
  )
  expect_verify_first_code(f, Init, "C39")
}

///|
test "verify C40 local.get state use-before-def is E_SSA_LOCAL_STATE" {
  // 可変パラメータ [0] の現在状態 v0 に対し、未定義の v1 を out にしている。
  let f = t_func_mut(
    [I32],
    [I32],
    [0],
    [I32, I32],
    t_body(
      [I32],
      [t_op(0, LocalGet(0, t_v(1))), t_op(1, Const(I32(1), t_v(1)))],
      Yield([t_v(1)]),
    ),
  )
  expect_verify_first_code(f, LocalState, "C40")
}

///|
test "verify C41 local.get local index out of range is E_SSA_LOCAL_INDEX" {
  let f = t_func(
    [],
    [I32],
    [I32],
    t_body([I32], [t_op(0, LocalGet(9, t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, LocalIndex, "C41")
}

///|
test "verify C42 local.get after tee must use the tee value, not the tee output" {
  // plan §1.1: LocalTee は state = value に更新する（out は新規 ValueId）。
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(7), t_v(1))),
        t_op(1, LocalTee(0, t_v(1), t_v(2))),
        t_op(2, LocalGet(0, t_v(2))),
      ],
      Yield([t_v(2)]),
    ),
  )
  expect_verify_first_code(f, LocalState, "C42")
}

///|
test "verify C43 local_inits value must not be a function argument" {
  // local_inits の値が関数引数 (v0) を指す誤受理（レビュー P1-1）を拒否する。
  let f = t_func_full(
    [I32],
    [I32],
    [I32],
    [1],
    [t_init(1, t_v(0))],
    [I32],
    t_body([I32], [t_op(-1, Const(I32(0), t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, Init, "C43")
}

///|
test "verify C44 synthetic local init must be the zero value" {
  // 非ゼロの合成 init（42）は E_SSA_INIT（レビュー P1-1）。
  let f = t_func_full(
    [],
    [I32],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32],
    t_body([I32], [t_op(-1, Const(I32(42), t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(f, Init, "C44")
}
