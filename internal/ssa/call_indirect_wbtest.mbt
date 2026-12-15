///|
/// Phase 7-indirect（SSA の call_indirect）whitebox テスト。
/// 対象: `types.mbt`（CallIndirect/効果）、`builder.mbt`、`verify.mbt`、`dump.mbt`。
/// 契約: `docs/ssa/design.md` §4.3/§6/§7.4 と
/// `.local/coordination/phase7-indirect-plan.md` §1（Call と同じ設計）。

///|
fn p7i_call_types() -> Array[SType] {
  [I32, I64, F32, F64, V128]
}

///|
fn p7i_type_text(ty : SType) -> String {
  match ty {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
  }
}

///|
/// 手組み IR 用の CallIndirect op ビルダ（args は Wasm の左→右）。
fn p7i_op(
  pos : Int32,
  table_idx : Int32,
  type_idx : Int32,
  sig_id : Int32,
  param_types : Array[SType],
  result_types : Array[SType],
  index : ValueId,
  args : Array[ValueId],
  results : Array[ValueId],
) -> Op {
  t_op(
    pos,
    CallIndirect(
      table_idx, type_idx, sig_id, param_types, result_types, index, args, results,
    ),
  )
}

///|
/// 5 型すべてで 0 結果・1 結果の間接呼び出しが Builder で構築でき、Verifier を
/// 通り、dump が決定的な call_indirect 行を出すこと（v128 を含む）。
test "phase7 indirect builder: 0/1 results across five types verify and dump" {
  for i, ty in p7i_call_types() {
    let text_ty = p7i_type_text(ty)
    // 0 結果: 引数 1 つ（v0）と index（v1, i32）を消費し、呼び出し行のみ（`=` なし）。
    let b0 = Builder::new([ty, I32], [], [])
    b0.local_get(0)
    b0.local_get(1)
    b0.call_indirect(0, 2, 7, [ty], [])
    b0.fallthrough()
    let f0 = b0.finish()
    assert_eq(f0.body.ops.length(), 1)
    match f0.body.ops[0].kind {
      CallIndirect(
        table_idx,
        type_idx,
        sig_id,
        param_types,
        result_types,
        index,
        args,
        results,
      ) => {
        assert_eq(table_idx, 0)
        assert_eq(type_idx, 2)
        assert_eq(sig_id, 7)
        assert_eq(param_types, [ty])
        assert_eq(result_types, [])
        assert_eq(index, t_v(1))
        assert_eq(args, [t_v(0)])
        assert_eq(results, [])
      }
      _ => abort("phase7-indirect builder 0#\{i}: expected CallIndirect")
    }
    assert_eq(
      dump(f0),
      "func params=[\{text_ty}, i32] results=[] locals=[]\n  v0: param : \{text_ty}\n  v1: param : i32\n  call_indirect 0 type=2 : (\{text_ty}) -> ()\n  yield\n",
    )
    expect_verify_ok(f0, "phase7-indirect-builder-0-\{i}")
    // 1 結果: 新しい ValueId v2 を push し、`v2 = call_indirect ... -> <ty>`。
    let b1 = Builder::new([ty, I32], [ty], [])
    b1.local_get(0)
    b1.local_get(1)
    b1.call_indirect(3, 4, 5, [ty], [ty])
    b1.fallthrough()
    let f1 = b1.finish()
    assert_eq(f1.values, [ty, I32, ty])
    assert_eq(f1.body.ops.length(), 1)
    match f1.body.ops[0].kind {
      CallIndirect(
        table_idx,
        type_idx,
        sig_id,
        param_types,
        result_types,
        index,
        args,
        results,
      ) => {
        assert_eq(table_idx, 3)
        assert_eq(type_idx, 4)
        assert_eq(sig_id, 5)
        assert_eq(param_types, [ty])
        assert_eq(result_types, [ty])
        assert_eq(index, t_v(1))
        assert_eq(args, [t_v(0)])
        assert_eq(results, [t_v(2)])
      }
      _ => abort("phase7-indirect builder 1#\{i}: expected CallIndirect")
    }
    match f1.body.term {
      Yield(args) => assert_eq(args, [t_v(2)])
      _ => abort("phase7-indirect builder 1#\{i}: expected Yield")
    }
    assert_eq(
      dump(f1),
      "func params=[\{text_ty}, i32] results=[\{text_ty}] locals=[]\n  v0: param : \{text_ty}\n  v1: param : i32\n  v2 = call_indirect 3 type=4 : (\{text_ty}) -> \{text_ty}\n  yield v2\n",
    )
    expect_verify_ok(f1, "phase7-indirect-builder-1-\{i}")
  }
}

///|
/// スタック順: Wasm の `[args..., index]` のとおり、index を最初に pop し、引数は
/// 右（最後の引数）から pop して `args` を左→右に並べる。v128 引数・結果も含む。
test "phase7 indirect builder: args and index stack order (v128)" {
  let b = Builder::new([I32, I64, V128, I32], [V128], [])
  // stack: [arg0=v0(i32), arg1=v1(i64), arg2=v2(v128), index=v3(i32)]
  b.local_get(0)
  b.local_get(1)
  b.local_get(2)
  b.local_get(3)
  b.call_indirect(1, 3, 4, [I32, I64, V128], [V128])
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values, [I32, I64, V128, I32, V128])
  match f.body.ops[0].kind {
    CallIndirect(
      table_idx,
      type_idx,
      sig_id,
      param_types,
      result_types,
      index,
      args,
      results,
    ) => {
      assert_eq(table_idx, 1)
      assert_eq(type_idx, 3)
      assert_eq(sig_id, 4)
      assert_eq(param_types, [I32, I64, V128])
      assert_eq(result_types, [V128])
      assert_eq(index, t_v(3))
      assert_eq(args, [t_v(0), t_v(1), t_v(2)])
      assert_eq(results, [t_v(4)])
    }
    _ => abort("phase7-indirect builder order: expected CallIndirect")
  }
  assert_eq(
    dump(f),
    "func params=[i32, i64, v128, i32] results=[v128] locals=[]\n  v0: param : i32\n  v1: param : i64\n  v2: param : v128\n  v3: param : i32\n  v4 = call_indirect 1 type=3 : (i32, i64, v128) -> v128\n  yield v4\n",
  )
  expect_verify_ok(f, "phase7-indirect-builder-stack-order")
}

///|
/// Builder の型・stack 負例: 参照型パラメータ/結果、多結果、引数型不一致、
/// index 型不一致、スタック不足、右端引数の型不一致（右から pop されることの確認）。
test "phase7 indirect builder rejects unsupported types, multi-results and bad stacks" {
  let ref_param = Builder::new([FuncRef, I32], [], [])
  ref_param.local_get(0)
  ref_param.local_get(1)
  expect_build_error(TypeMismatch, "phase7-indirect-funcref-param", fn() raise BuildError {
    ref_param.call_indirect(0, 0, 0, [FuncRef], [])
  })
  let ref_result = Builder::new([I32], [], [])
  ref_result.local_get(0)
  expect_build_error(TypeMismatch, "phase7-indirect-externref-result", fn() raise BuildError {
    ref_result.call_indirect(0, 0, 0, [], [ExternRef])
  })
  let multi = Builder::new([I32], [], [])
  multi.local_get(0)
  expect_build_error(TypeMismatch, "phase7-indirect-multi-result", fn() raise BuildError {
    multi.call_indirect(0, 0, 0, [], [I32, I64])
  })
  // 引数型不一致: params=[I32] に I64 値。
  let mismatch = Builder::new([I64, I32], [], [])
  mismatch.local_get(0)
  mismatch.local_get(1)
  expect_build_error(TypeMismatch, "phase7-indirect-arg-type", fn() raise BuildError {
    mismatch.call_indirect(0, 0, 0, [I32], [])
  })
  // index 型不一致: index が I64（引数は I32 で型一致）。
  let bad_index = Builder::new([I32, I64], [], [])
  bad_index.local_get(0)
  bad_index.local_get(1)
  expect_build_error(TypeMismatch, "phase7-indirect-index-type", fn() raise BuildError {
    bad_index.call_indirect(0, 0, 0, [I32], [])
  })
  // スタック不足: index として 1 個消費した後、引数 1 つ分が残っていない。
  let underflow = Builder::new([I32], [], [])
  underflow.local_get(0)
  expect_build_error(StackUnderflow, "phase7-indirect-underflow", fn() raise BuildError {
    underflow.call_indirect(0, 0, 0, [I32], [])
  })
  // 右端の引数から型検査される: stack=[I64(v0), I32(v1), I32(index v2)]、
  // params=[I32, I64] は右端（v1 は I32）が期待 I64 なので TypeMismatch。
  let swapped = Builder::new([I64, I32, I32], [], [])
  swapped.local_get(0)
  swapped.local_get(1)
  swapped.local_get(2)
  expect_build_error(TypeMismatch, "phase7-indirect-arg-order", fn() raise BuildError {
    swapped.call_indirect(0, 0, 0, [I32, I64], [])
  })
}

///|
/// Verifier 正常系: 手組み IR の 0/1 結果間接呼び出し（引数順・v128）が通り、
/// dump が決定的形式になること。
test "phase7 verify accepts hand-built call_indirect and dumps deterministically" {
  let f = t_func(
    [I32, V128, I32],
    [V128],
    [I32, V128, I32, I32, V128],
    t_body(
      [V128],
      [
        p7i_op(0, 2, 5, 7, [I32, V128], [I32], t_v(2), [t_v(0), t_v(1)], [
          t_v(3),
        ]),
        p7i_op(1, 3, 6, 8, [I32, V128], [V128], t_v(2), [t_v(3), t_v(1)], [
          t_v(4),
        ]),
      ],
      Yield([t_v(4)]),
    ),
  )
  expect_verify_ok(f, "phase7-verify-call-indirect-hand-built")
  assert_eq(
    dump(f),
    "func params=[i32, v128, i32] results=[v128] locals=[]\n  v0: param : i32\n  v1: param : v128\n  v2: param : i32\n  v3 = call_indirect 2 type=5 : (i32, v128) -> i32\n  v4 = call_indirect 3 type=6 : (i32, v128) -> v128\n  yield v4\n",
  )
  // 0 結果・引数なしの dump は `call_indirect 0 type=0 : () -> ()`。
  let empty = t_func(
    [I32],
    [],
    [I32],
    t_body([], [p7i_op(0, 0, 0, 1, [], [], t_v(0), [], [])], Yield([])),
  )
  expect_verify_ok(empty, "phase7-verify-call-indirect-empty")
  assert_eq(
    dump(empty),
    "func params=[i32] results=[] locals=[]\n  v0: param : i32\n  call_indirect 0 type=0 : () -> ()\n  yield\n",
  )
}

///|
/// Verifier 負例: index 型、引数 arity/型、結果型、結果数、多値結果、参照型。
test "phase7 verify rejects call_indirect type and arity violations" {
  // index 型不一致: index が I64。
  let bad_index = t_func(
    [I64],
    [],
    [I64],
    t_body([], [p7i_op(0, 0, 0, 0, [], [], t_v(0), [], [])], Yield([])),
  )
  expect_verify_first_code(
    bad_index,
    TypeMismatch,
    "phase7-verify-call-indirect-index-type",
  )
  assert_true(
    verify(bad_index)[0].message.contains(
      "call_indirect 0 type=0 index: value 0 has type i64, expected i32",
    ),
  )
  // 引数型不一致: param_types=[I32] に I64 値。
  let bad_arg = t_func(
    [I64, I32],
    [],
    [I64, I32],
    t_body([], [p7i_op(0, 0, 0, 0, [I32], [], t_v(1), [t_v(0)], [])], Yield([])),
  )
  expect_verify_first_code(
    bad_arg,
    TypeMismatch,
    "phase7-verify-call-indirect-arg-type",
  )
  assert_true(
    verify(bad_arg)[0].message.contains(
      "call_indirect 0 type=0: value 0 has type i64, expected i32",
    ),
  )
  // 引数 arity 不一致。
  let bad_arity = t_func(
    [I32, I32],
    [],
    [I32, I32],
    t_body(
      [],
      [p7i_op(0, 0, 0, 0, [I32, I32], [], t_v(1), [t_v(0)], [])],
      Yield([]),
    ),
  )
  expect_verify_first_code(
    bad_arity,
    TypeMismatch,
    "phase7-verify-call-indirect-arg-arity",
  )
  assert_true(
    verify(bad_arity)[0].message.contains(
      "call_indirect 0 type=0: 1 argument(s), expected 2",
    ),
  )
  // 結果型不一致: op の result_types=[I64]、出力 v1 は I32。
  let bad_result = t_func(
    [I32],
    [],
    [I32, I32],
    t_body(
      [],
      [p7i_op(0, 0, 0, 0, [], [I64], t_v(0), [], [t_v(1)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    bad_result,
    TypeMismatch,
    "phase7-verify-call-indirect-result-type",
  )
  assert_true(
    verify(bad_result)[0].message.contains(
      "call_indirect 0 type=0 result: output value 1 has type i32, expected i64",
    ),
  )
  // 結果数不一致: result_types が 1 個なのに results が空。
  let missing_result = t_func(
    [I32],
    [],
    [I32],
    t_body([], [p7i_op(0, 0, 0, 0, [], [I64], t_v(0), [], [])], Unreachable),
  )
  expect_verify_first_code(
    missing_result,
    TypeMismatch,
    "phase7-verify-call-indirect-result-missing",
  )
  assert_true(
    verify(missing_result)[0].message.contains(
      "call_indirect 0 type=0: result count 0 != result_types length 1",
    ),
  )
  // 結果数不一致: result_types が空なのに results が 1 個。
  let extra_result = t_func(
    [I32],
    [],
    [I32, I32],
    t_body([], [p7i_op(0, 0, 0, 0, [], [], t_v(0), [], [t_v(1)])], Unreachable),
  )
  expect_verify_first_code(
    extra_result,
    TypeMismatch,
    "phase7-verify-call-indirect-result-extra",
  )
  assert_true(
    verify(extra_result)[0].message.contains(
      "call_indirect 0 type=0: result count 1 != result_types length 0",
    ),
  )
  // 多値結果（2 個）は E_SSA_UNSUPPORTED_SHAPE（0/1 結果のみ対応）。
  let multi = t_func(
    [I32],
    [],
    [I32, I32, I64],
    t_body(
      [],
      [p7i_op(0, 0, 0, 0, [], [I32, I64], t_v(0), [], [t_v(1), t_v(2)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    multi,
    UnsupportedShape,
    "phase7-verify-call-indirect-multi",
  )
  assert_true(
    verify(multi)[0].message.contains(
      "call_indirect 0 type=0: multi-value results are not supported (got 2 result types; 0 or 1 only)",
    ),
  )
  // 参照型パラメータ。
  let ref_param = t_func(
    [FuncRef, I32],
    [],
    [FuncRef, I32],
    t_body(
      [],
      [p7i_op(0, 0, 0, 0, [FuncRef], [], t_v(1), [t_v(0)], [])],
      Yield([]),
    ),
  )
  expect_verify_first_code(
    ref_param,
    TypeMismatch,
    "phase7-verify-call-indirect-funcref-param",
  )
  assert_true(
    verify(ref_param)[0].message.contains(
      "call_indirect 0 type=0: unsupported parameter type funcref at param 0 (i32/i64/f32/f64/v128 only)",
    ),
  )
  // 参照型結果。
  let ref_result = t_func(
    [I32],
    [],
    [I32, ExternRef],
    t_body(
      [],
      [p7i_op(0, 0, 0, 0, [], [ExternRef], t_v(0), [], [t_v(1)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    ref_result,
    TypeMismatch,
    "phase7-verify-call-indirect-externref-result",
  )
  assert_true(
    verify(ref_result)[0].message.contains(
      "call_indirect 0 type=0: unsupported result type externref at result 0 (i32/i64/f32/f64/v128 only)",
    ),
  )
}

///|
/// Verifier 負例: 結果 ValueId の定義（範囲外・二重定義・子領域からの
/// スコープ外参照）が CallIndirect に対しても検査されること。
test "phase7 verify rejects bad call_indirect result definitions and scopes" {
  // 範囲外の結果 ValueId。
  let oob = t_func(
    [I32],
    [],
    [I32],
    t_body(
      [],
      [p7i_op(0, 0, 0, 1, [], [I32], t_v(0), [], [t_v(1)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    oob,
    UndefinedValue,
    "phase7-verify-call-indirect-result-oob",
  )
  assert_true(
    verify(oob)[0].message.contains(
      "call_indirect output: value 1 out of range",
    ),
  )
  // 二重定義: 2 つの間接呼び出しが同じ結果 ValueId を定義。
  let dup = t_func(
    [I32],
    [],
    [I32, I32],
    t_body(
      [],
      [
        p7i_op(0, 0, 0, 1, [], [I32], t_v(0), [], [t_v(1)]),
        p7i_op(1, 1, 0, 2, [], [I32], t_v(0), [], [t_v(1)]),
      ],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    dup,
    DuplicateDefinition,
    "phase7-verify-call-indirect-result-dup",
  )
  assert_true(
    verify(dup)[0].message.contains(
      "call_indirect output: value 1 is already defined",
    ),
  )
  // 子領域（block 内）で定義された間接呼び出し結果を親で使用 → OutOfScope。
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [p7i_op(2, 4, 0, 0, [], [I32], t_v(0), [], [t_v(1)])],
    Yield([t_v(1)]),
  )
  let escaped = t_func(
    [I32],
    [I32],
    [I32, I32, I32],
    t_body([I32], [t_op(1, Block([], child, [t_v(2)]))], Yield([t_v(1)])),
  )
  expect_verify_first_code(
    escaped,
    OutOfScope,
    "phase7-verify-call-indirect-result-scope",
  )
  let scope_msg = verify(escaped)[0].message
  assert_true(
    scope_msg.contains("another region") ||
    scope_msg.contains("not visible in this region"),
  )
}

///|
/// 効果フラグ: CallIndirect は calls/may_trap/メモリ・グローバル・テーブル
/// 読み書き/host_reentry/nan をすべて true にし、orders_ops=true。DCE 不可の根拠。
test "phase7 indirect op_effect: conservative flags and order" {
  let e = op_effect(
    CallIndirect(0, 2, 7, [I32, V128], [V128], t_v(0), [t_v(0), t_v(1)], [
      t_v(2),
    ]),
  )
  assert_true(e.calls)
  assert_true(e.may_trap)
  assert_true(e.reads_memory)
  assert_true(e.writes_memory)
  assert_true(e.reads_global)
  assert_true(e.writes_global)
  assert_true(e.reads_table)
  assert_true(e.writes_table)
  assert_true(e.host_reentry)
  assert_true(e.nan)
  assert_true(e.orders_ops())
  assert_true(!e.writes_local)
  assert_true(!e.sync)
  assert_true(!e.control)
}

///|
/// 効果順序: CallIndirect の pos が後続の効果 op（GlobalSet）より大きい IR は
/// E_SSA_EFFECT_ORDER になる。
test "phase7 verify rejects reversed call_indirect effect order" {
  let f = t_func(
    [I32],
    [],
    [I32],
    t_body(
      [],
      [
        p7i_op(1, 0, 0, 0, [], [], t_v(0), [], []),
        t_op(0, GlobalSet(0, I32, t_v(0))),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(
    f,
    EffectOrder,
    "phase7-verify-call-indirect-effect-order",
  )
}

///|
/// dump: 多結果（Verifier が拒否する不正 IR）でも決定的に描画でき、
/// 1 結果形式・0 結果形式と区別されること。
test "phase7 indirect dump: multi-result defensive format" {
  let f = t_func(
    [I32, I32],
    [],
    [I32, I32, I32, I64],
    t_body(
      [],
      [
        p7i_op(0, 0, 2, 1, [I32], [I32, I64], t_v(1), [t_v(0)], [t_v(2), t_v(3)]),
      ],
      Unreachable,
    ),
  )
  assert_eq(
    dump(f),
    "func params=[i32, i32] results=[] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2, v3 = call_indirect 0 type=2 : (i32) -> (i32, i64)\n  unreachable\n",
  )
  expect_verify_first_code(f, UnsupportedShape, "phase7-indirect-dump-multi")
}
