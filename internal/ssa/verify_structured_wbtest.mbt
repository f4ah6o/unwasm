///|
/// Phase 3: 構造化制御の Verifier 検査（design §6.1/§6.4）。
/// 手組み IR で「状態付き分岐」「If 両枝」「ラベル」「効果順序」を検査する。
/// 正常系は P11-P16、負例は C43-C55（既存 C01-C42 の続き番号）。

// ---------------------------------------------------------------------------
// 負例
// ---------------------------------------------------------------------------

///|
/// P2-1 の必須対応: `BranchTarget::Function` の引数は
/// `Func.results ++ 現在の状態値列`（状態部分が欠けたら E_SSA_BR_ARITY）。
test "verify C43 br_if to function label misses the state argument" {
  let f = t_func_full(
    [],
    [],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32],
    t_body(
      [],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, BrIf(t_v(1), Function, [])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, BrArity, "C43")
}

///|
/// `BranchTarget::Function` の状態部分は現在の状態写像と同一でなければならない。
test "verify C44 br_if to function label has a stale state value" {
  let f = t_func_full(
    [],
    [],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32, I32],
    t_body(
      [],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, LocalSet(0, t_v(1))),
        t_op(2, Const(I32(1), t_v(2))),
        t_op(3, BrIf(t_v(2), Function, [t_v(0)])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, StateType, "C44")
}

///|
test "verify C45 br_table to function label misses the state argument" {
  let f = t_func_full(
    [],
    [],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32],
    t_body(
      [],
      [t_op(-1, Const(I32(0), t_v(0))), t_op(0, Const(I32(0), t_v(1)))],
      BrTable(t_v(1), [Function], []),
    ),
  )
  expect_verify_first_code(f, BrArity, "C45")
}

///|
/// br_table の型一致判定は **Wasm 型列のみ**（状態部分を除く）。stateful 関数で
/// block ラベル（Wasm 結果 []）と関数ラベル（Func.results [i32]）を混在させると
/// E_SSA_BRTABLE_TYPE。
test "verify C46 br_table target wasm types differ despite the same state column" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(2)],
    [I32],
    0,
    0,
    [],
    BrTable(t_v(1), [Label(t_l(0)), Function], [t_v(2)]),
  )
  let f = t_func_full(
    [I32],
    [I32],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(0), t_v(1))),
        t_op(1, Block([t_v(0)], region, [t_v(3)])),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_first_code(f, BrTableType, "C46")
}

///|
test "verify C47 if arm params mismatch" {
  let then_region = t_region(
    Some(t_l(1)),
    [I32],
    [t_v(2)],
    [],
    1,
    0,
    [],
    Yield([]),
  )
  let else_region = t_region(Some(t_l(2)), [], [], [], 0, 0, [], Yield([]))
  let f = t_func(
    [I32],
    [],
    [I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, If(t_v(1), [t_v(0)], then_region, else_region, [])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, IfArm, "C47")
}

///|
test "verify C48 if arm value_param_count mismatch" {
  let then_region = t_region(
    Some(t_l(1)),
    [I32],
    [t_v(2)],
    [],
    1,
    0,
    [],
    Yield([]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [I32],
    [t_v(3)],
    [],
    0,
    0,
    [],
    Yield([]),
  )
  let f = t_func(
    [I32],
    [],
    [I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, If(t_v(1), [t_v(0)], then_region, else_region, [])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, IfArm, "C48")
}

///|
test "verify C49 non-body region without a label is E_SSA_BAD_LABEL" {
  let child = t_region(None, [], [], [], 0, 0, [], Yield([]))
  let f = t_func(
    [],
    [],
    [],
    t_body([], [t_op(0, Block([], child, []))], Yield([])),
  )
  expect_verify_first_code(f, BadLabel, "C49")
}

///|
test "verify C50 yield state argument is not the current state value" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [t_op(1, Const(I32(5), t_v(2)))],
    Yield([t_v(2)]),
  )
  let f = t_func_full(
    [I32],
    [],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body([], [t_op(0, Block([t_v(0)], region, [t_v(3)]))], Yield([])),
  )
  expect_verify_first_code(f, StateType, "C50")
}

///|
test "verify C51 br state argument is not the current state value" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [t_op(1, Const(I32(5), t_v(2)))],
    Br(t_l(0), [t_v(2)]),
  )
  let f = t_func_full(
    [I32],
    [],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body([], [t_op(0, Block([t_v(0)], region, [t_v(3)]))], Yield([])),
  )
  expect_verify_first_code(f, StateType, "C51")
}

///|
test "verify C52 br_if condition must be i32" {
  let f = t_func(
    [],
    [],
    [I64],
    t_body(
      [],
      [t_op(0, Const(I64(1L), t_v(0))), t_op(1, BrIf(t_v(0), Function, []))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "C52")
}

///|
test "verify C53 br_table index must be i32" {
  let f = t_func(
    [],
    [],
    [I64],
    t_body(
      [],
      [t_op(0, Const(I64(0L), t_v(0)))],
      BrTable(t_v(0), [Function], []),
    ),
  )
  expect_verify_first_code(f, TypeMismatch, "C53")
}

///|
test "verify C54 if arm results mismatch with state slots" {
  let then_region = t_region(
    Some(t_l(1)),
    [I32],
    [t_v(2)],
    [I32],
    0,
    0,
    [],
    Yield([t_v(2)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [I32],
    [t_v(3)],
    [],
    0,
    0,
    [],
    Yield([]),
  )
  let f = t_func_full(
    [I32],
    [],
    [],
    [0],
    [],
    [I32, I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, If(t_v(1), [t_v(0)], then_region, else_region, [t_v(4)])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, IfArm, "C54")
}

///|
/// br_if（control エフェクト）の DFS pos が、子領域の効果演算より前にあると
/// E_SSA_EFFECT_ORDER（design §6.2）。
test "verify C55 effect order: br_if after a nested division" {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [],
    0,
    0,
    [
      t_op(14, Const(I32(6), t_v(1))),
      t_op(15, Bin(I32DivS, t_v(1), t_v(1), t_v(2))),
    ],
    Yield([]),
  )
  let f = t_func(
    [],
    [],
    [I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Block([], child, [])),
        t_op(1, Const(I32(1), t_v(0))),
        t_op(10, BrIf(t_v(0), Function, [])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "C55")
}

// ---------------------------------------------------------------------------
// 正常系
// ---------------------------------------------------------------------------

///|
/// stateful 関数で block ラベルと関数ラベルの br_table 混在を許す（Wasm 型列が
/// 一致し、状態部分は同一の現在値列）。
test "verify P11 br_table mixes block and function labels in a stateful function" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [],
    BrTable(t_v(2), [Label(t_l(0)), Function], [t_v(1)]),
  )
  let f = t_func_full(
    [I32],
    [],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(0), t_v(2))),
        t_op(1, Block([t_v(0)], region, [t_v(3)])),
      ],
      Yield([]),
    ),
  )
  expect_verify_ok(f, "P11")
}

///|
/// stateful loop の continue（自己ラベル BrIf）と正常終了 Yield。
test "verify P12 loop continue and fallthrough carry the state" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [
      t_op(1, Const(I32(1), t_v(2))),
      t_op(2, BrIf(t_v(2), Label(t_l(0)), [t_v(1)])),
    ],
    Yield([t_v(1)]),
  )
  let f = t_func_full(
    [I32],
    [I32],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body([I32], [t_op(0, Loop([t_v(0)], region, [t_v(3)]))], Yield([t_v(3)])),
  )
  expect_verify_ok(f, "P12")
}

///|
/// Block 内 Return は任意の領域で許され、状態写像に影響しない（design §6.1.11）。
test "verify P13 return inside a stateful block" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [],
    Return([t_v(0)]),
  )
  let f = t_func_full(
    [I32],
    [I32],
    [],
    [0],
    [],
    [I32, I32, I32],
    t_body([I32], [t_op(0, Block([t_v(0)], region, [t_v(2)]))], Yield([t_v(2)])),
  )
  expect_verify_ok(f, "P13")
}

///|
/// Block の自己ラベル Br は脱出で、状態結果を current state として渡す。
test "verify P14 stateful block self br exits with the current state" {
  let region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    0,
    0,
    [t_op(1, Const(I32(7), t_v(3))), t_op(2, LocalSet(0, t_v(3)))],
    Br(t_l(0), [t_v(3)]),
  )
  let f = t_func_full(
    [I32],
    [I32],
    [],
    [0],
    [],
    [I32, I32, I32, I32],
    t_body([I32], [t_op(0, Block([t_v(0)], region, [t_v(2)]))], Yield([t_v(2)])),
  )
  expect_verify_ok(f, "P14")
}

///|
/// If の then/else が同一 LabelId を共有する（Wasm の if ラベル）ことを許す。
/// Builder はこの形を生成する（契約修正案: design §6.1.18）。
test "verify P15 if arms may share the same label" {
  let then_region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(2)],
    [I32],
    0,
    0,
    [],
    Yield([t_v(2)]),
  )
  let else_region = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(3)],
    [I32],
    0,
    0,
    [],
    Yield([t_v(3)]),
  )
  let f = t_func_full(
    [I32],
    [],
    [],
    [0],
    [],
    [I32, I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, If(t_v(1), [t_v(0)], then_region, else_region, [t_v(4)])),
      ],
      Yield([]),
    ),
  )
  expect_verify_ok(f, "P15")
}

///|
/// if の後続は out の状態部分を現在状態として使う（then/else の両方が別の
/// 状態値で Yield しても join される）。
test "verify P16 if joins the two arm states in the out state slot" {
  let then_region = t_region(
    Some(t_l(1)),
    [I32],
    [t_v(2)],
    [I32],
    0,
    0,
    [t_op(2, Const(I32(1), t_v(4))), t_op(3, LocalSet(0, t_v(4)))],
    Yield([t_v(4)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [I32],
    [t_v(3)],
    [I32],
    0,
    0,
    [t_op(4, Const(I32(2), t_v(5))), t_op(5, LocalSet(0, t_v(5)))],
    Yield([t_v(5)]),
  )
  let f = t_func_full(
    [],
    [],
    [I32],
    [0],
    [t_init(0, t_v(0))],
    [I32, I32, I32, I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(-1, Const(I32(0), t_v(0))),
        t_op(0, Const(I32(1), t_v(1))),
        t_op(1, If(t_v(1), [t_v(0)], then_region, else_region, [t_v(6)])),
        t_op(6, LocalGet(0, t_v(6))),
      ],
      Yield([]),
    ),
  )
  expect_verify_ok(f, "P16")
}

///|
test "verify C56 if output arity mismatch is E_SSA_BLOCK_OUT" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(1), t_v(1)))],
    Yield([t_v(1)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(2, Const(I32(2), t_v(2)))],
    Yield([t_v(2)]),
  )
  let f = t_func(
    [],
    [],
    [I32, I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(0), t_v(0))),
        t_op(3, If(t_v(0), [], then_region, else_region, [])),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, BlockOut, "C56")
}

///|
test "verify C57 loop output type mismatch is E_SSA_BLOCK_OUT" {
  let region = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(1), t_v(1)))],
    Yield([t_v(1)]),
  )
  let f = t_func(
    [],
    [],
    [I64, I32],
    t_body([], [t_op(0, Loop([], region, [t_v(0)]))], Yield([])),
  )
  expect_verify_first_code(f, BlockOut, "C57")
}
