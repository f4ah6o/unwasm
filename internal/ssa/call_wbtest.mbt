///|
/// Phase 7-call（SSA での直接呼び出し）whitebox テスト。
/// 対象: `types.mbt`（Call/効果）、`builder.mbt`、`verify.mbt`、`dump.mbt`。
/// 契約: `docs/ssa/design.md` §4.3/§6/§7.4 と
/// `.local/coordination/phase7-call-plan.md` §1。

///|
fn p7c_call_types() -> Array[SType] {
  [I32, I64, F32, F64, V128]
}

///|
fn p7c_type_text(ty : SType) -> String {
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
/// 手組み IR 用の Call op ビルダ（引数順は Wasm の左→右）。
fn p7c_call_op(
  pos : Int32,
  func_idx : Int32,
  sig_id : Int32,
  slot : Int32,
  param_types : Array[SType],
  result_types : Array[SType],
  args : Array[ValueId],
  results : Array[ValueId],
) -> Op {
  t_op(
    pos,
    Call(func_idx, sig_id, slot, param_types, result_types, args, results),
  )
}

///|
/// 5 型すべてで 0 結果・1 結果の直接呼び出しが Builder で構築でき、Verifier を
/// 通り、dump が決定的な call 行を出すこと。
test "phase7 call builder: 0/1 results across five types verify and dump" {
  for i, ty in p7c_call_types() {
    let text_ty = p7c_type_text(ty)
    // 0 結果: 引数 1 つを消費し、呼び出し行のみ（`=` なし）。
    let b0 = Builder::new([ty], [], [])
    b0.local_get(0)
    b0.call(7, 2, 3, [ty], [])
    b0.fallthrough()
    let f0 = b0.finish()
    assert_eq(f0.body.ops.length(), 1)
    match f0.body.ops[0].kind {
      Call(func_idx, sig_id, slot, param_types, result_types, args, results) => {
        assert_eq(func_idx, 7)
        assert_eq(sig_id, 2)
        assert_eq(slot, 3)
        assert_eq(param_types, [ty])
        assert_eq(result_types, [])
        assert_eq(args, [t_v(0)])
        assert_eq(results, [])
      }
      _ => abort("phase7-call builder 0#\{i}: expected Call")
    }
    assert_eq(
      dump(f0),
      "func params=[\{text_ty}] results=[] locals=[]\n  v0: param : \{text_ty}\n  call 7 : (\{text_ty}) -> ()\n  yield\n",
    )
    expect_verify_ok(f0, "phase7-call-builder-0-\{i}")
    // 1 結果: 新しい ValueId を push し、`v<out> = call ... -> <ty>`。
    let b1 = Builder::new([ty], [ty], [])
    b1.local_get(0)
    b1.call(5, 1, 2, [ty], [ty])
    b1.fallthrough()
    let f1 = b1.finish()
    assert_eq(f1.values, [ty, ty])
    assert_eq(f1.body.ops.length(), 1)
    match f1.body.ops[0].kind {
      Call(func_idx, sig_id, slot, param_types, result_types, args, results) => {
        assert_eq(func_idx, 5)
        assert_eq(sig_id, 1)
        assert_eq(slot, 2)
        assert_eq(param_types, [ty])
        assert_eq(result_types, [ty])
        assert_eq(args, [t_v(0)])
        assert_eq(results, [t_v(1)])
      }
      _ => abort("phase7-call builder 1#\{i}: expected Call")
    }
    match f1.body.term {
      Yield(args) => assert_eq(args, [t_v(1)])
      _ => abort("phase7-call builder 1#\{i}: expected Yield")
    }
    assert_eq(
      dump(f1),
      "func params=[\{text_ty}] results=[\{text_ty}] locals=[]\n  v0: param : \{text_ty}\n  v1 = call 5 : (\{text_ty}) -> \{text_ty}\n  yield v1\n",
    )
    expect_verify_ok(f1, "phase7-call-builder-1-\{i}")
  }
}

///|
/// 引数はスタックから右（最後の引数）から pop されるが、op の `args` は
/// Wasm の引数順（左→右）になること。dump は func_idx と型列を描画する。
test "phase7 call builder: multi-arg order is left-to-right" {
  let b = Builder::new([I32, I64], [I64], [])
  b.local_get(0)
  b.local_get(1)
  b.call(4, 1, 2, [I32, I64], [I64])
  b.fallthrough()
  let f = b.finish()
  assert_eq(f.values, [I32, I64, I64])
  match f.body.ops[0].kind {
    Call(func_idx, sig_id, slot, param_types, result_types, args, results) => {
      assert_eq(func_idx, 4)
      assert_eq(sig_id, 1)
      assert_eq(slot, 2)
      assert_eq(param_types, [I32, I64])
      assert_eq(result_types, [I64])
      assert_eq(args, [t_v(0), t_v(1)])
      assert_eq(results, [t_v(2)])
    }
    _ => abort("phase7-call builder multi-arg: expected Call")
  }
  assert_eq(
    dump(f),
    "func params=[i32, i64] results=[i64] locals=[]\n  v0: param : i32\n  v1: param : i64\n  v2 = call 4 : (i32, i64) -> i64\n  yield v2\n",
  )
  expect_verify_ok(f, "phase7-call-builder-multi-arg")
}

///|
/// ネスト: (a) 呼び出し結果を次の呼び出しの引数にする、(b) block 領域内の
/// 呼び出し、(c) if の両枝の呼び出し。Verifier と dump が構造を保つこと。
test "phase7 call builder: nested calls and calls inside block/if regions" {
  // (a) call(call(...))
  let bn = Builder::new([I32], [I32], [])
  bn.local_get(0)
  bn.call(1, 2, 3, [I32], [I32])
  bn.call(4, 5, 6, [I32], [I32])
  bn.fallthrough()
  let fnested = bn.finish()
  assert_eq(fnested.body.ops.length(), 2)
  assert_eq(fnested.body.ops[0].pos, 1)
  assert_eq(fnested.body.ops[1].pos, 2)
  match fnested.body.ops[1].kind {
    Call(func_idx, _, _, _, _, args, results) => {
      assert_eq(func_idx, 4)
      assert_eq(args, [t_v(1)])
      assert_eq(results, [t_v(2)])
    }
    _ => abort("phase7-call nested: expected outer Call")
  }
  assert_eq(
    dump(fnested),
    "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = call 1 : (i32) -> i32\n  v2 = call 4 : (i32) -> i32\n  yield v2\n",
  )
  expect_verify_ok(fnested, "phase7-call-nested-calls")
  // (b) block 内の呼び出し
  let bb = Builder::new([I32], [I32], [])
  bb.local_get(0)
  bb.block([I32], [I32])
  bb.call(8, 9, 10, [I32], [I32])
  bb.end_block()
  bb.fallthrough()
  let fblock = bb.finish()
  match fblock.body.ops[0].kind {
    Block(entry, region, out) => {
      assert_eq(entry, [t_v(0)])
      assert_eq(out.length(), 1)
      assert_eq(region.ops.length(), 1)
      match region.ops[0].kind {
        Call(func_idx, _, _, _, _, args, results) => {
          assert_eq(func_idx, 8)
          assert_eq(args, [t_v(1)])
          assert_eq(results, [t_v(2)])
        }
        _ => abort("phase7-call block: expected Call in block region")
      }
      match region.term {
        Yield(args) => assert_eq(args, [t_v(2)])
        _ => abort("phase7-call block: expected Yield")
      }
    }
    _ => abort("phase7-call block: expected Block")
  }
  expect_verify_ok(fblock, "phase7-call-in-block")
  assert_true(dump(fblock).contains("v2 = call 8 : (i32) -> i32"))
  // (c) if の両枝で呼び出す（param 1 つ + cond）。
  let bi = Builder::new([I32, I32], [I32], [])
  bi.local_get(0)
  bi.local_get(1)
  bi.if_([I32], [I32])
  bi.call(11, 0, 0, [I32], [I32])
  bi.else_()
  bi.call(12, 0, 1, [I32], [I32])
  bi.end_if()
  bi.fallthrough()
  let fif = bi.finish()
  match fif.body.ops[0].kind {
    If(_, entry, then_region, else_region, out) => {
      assert_eq(entry, [t_v(0)])
      assert_eq(out.length(), 1)
      match then_region.ops[0].kind {
        Call(func_idx, _, _, _, _, _, _) => assert_eq(func_idx, 11)
        _ => abort("phase7-call if: expected Call in then arm")
      }
      match else_region.ops[0].kind {
        Call(func_idx, _, _, _, _, _, _) => assert_eq(func_idx, 12)
        _ => abort("phase7-call if: expected Call in else arm")
      }
    }
    _ => abort("phase7-call if: expected If")
  }
  expect_verify_ok(fif, "phase7-call-in-if")
  let if_dump = dump(fif)
  assert_true(if_dump.contains("call 11 : (i32) -> i32"))
  assert_true(if_dump.contains("call 12 : (i32) -> i32"))
}

///|
/// Builder の型・stack 負例: 参照型パラメータ/結果、多結果、引数型不一致、
/// スタック不足、右端引数の型不一致（右から pop されることの確認）。
test "phase7 call builder rejects unsupported types, multi-results and bad stacks" {
  let ref_param = Builder::new([FuncRef], [], [])
  ref_param.local_get(0)
  expect_build_error(TypeMismatch, "phase7-call-funcref-param", fn() raise BuildError {
    ref_param.call(0, 0, 0, [FuncRef], [])
  })
  let ref_result = Builder::new([], [], [])
  expect_build_error(TypeMismatch, "phase7-call-externref-result", fn() raise BuildError {
    ref_result.call(0, 0, 0, [], [ExternRef])
  })
  let multi = Builder::new([], [], [])
  expect_build_error(TypeMismatch, "phase7-call-multi-result", fn() raise BuildError {
    multi.call(0, 0, 0, [], [I32, I64])
  })
  // 引数型不一致: params=[I32] に I64 値。
  let mismatch = Builder::new([I64], [], [])
  mismatch.local_get(0)
  expect_build_error(TypeMismatch, "phase7-call-arg-type", fn() raise BuildError {
    mismatch.call(0, 0, 0, [I32], [])
  })
  // スタック不足: 引数 1 つ分しかないのに 2 引数。
  let underflow = Builder::new([I32], [], [])
  underflow.local_get(0)
  expect_build_error(StackUnderflow, "phase7-call-arg-underflow", fn() raise BuildError {
    underflow.call(0, 0, 0, [I32, I32], [])
  })
  // 右端の引数から型検査される: stack=[I64(v0), I32(v1)]、params=[I32, I64] は
  // 右端（I32）が期待 I64 なので TypeMismatch（左端だけ見れば一致してしまう）。
  let swapped = Builder::new([I64, I32], [], [])
  swapped.local_get(0)
  swapped.local_get(1)
  expect_build_error(TypeMismatch, "phase7-call-arg-order", fn() raise BuildError {
    swapped.call(0, 0, 0, [I32, I64], [])
  })
}

///|
/// Verifier 正常系: 手組み IR の 0/1 結果呼び出し（ネスト・引数順）が通り、
/// dump が決定的形式になること。
test "phase7 verify accepts hand-built calls and dumps deterministically" {
  let f = t_func(
    [I32, V128],
    [V128],
    [I32, V128, I32, V128],
    t_body(
      [V128],
      [
        p7c_call_op(0, 2, 1, 0, [I32], [I32], [t_v(0)], [t_v(2)]),
        p7c_call_op(1, 3, 2, 1, [I32, V128], [V128], [t_v(2), t_v(1)], [t_v(3)]),
      ],
      Yield([t_v(3)]),
    ),
  )
  expect_verify_ok(f, "phase7-verify-call-hand-built")
  assert_eq(
    dump(f),
    "func params=[i32, v128] results=[v128] locals=[]\n  v0: param : i32\n  v1: param : v128\n  v2 = call 2 : (i32) -> i32\n  v3 = call 3 : (i32, v128) -> v128\n  yield v3\n",
  )
  // 0 結果・引数なしの dump は `call 0 : () -> ()`。
  let empty = t_func(
    [],
    [],
    [],
    t_body([], [p7c_call_op(0, 0, 0, 1, [], [], [], [])], Yield([])),
  )
  expect_verify_ok(empty, "phase7-verify-call-empty")
  assert_eq(
    dump(empty),
    "func params=[] results=[] locals=[]\n  call 0 : () -> ()\n  yield\n",
  )
}

///|
/// Verifier 負例: 引数 arity/型、結果型、結果数、多値結果、参照型。
test "phase7 verify rejects call type and arity violations" {
  // 引数型不一致: param_types=[I32] に I64 値。
  let bad_arg = t_func(
    [I64],
    [],
    [I64],
    t_body([], [p7c_call_op(0, 0, 0, 0, [I32], [], [t_v(0)], [])], Yield([])),
  )
  expect_verify_first_code(bad_arg, TypeMismatch, "phase7-verify-call-arg-type")
  assert_true(
    verify(bad_arg)[0].message.contains(
      "call 0: value 0 has type i64, expected i32",
    ),
  )
  // 引数 arity 不一致。
  let bad_arity = t_func(
    [I32],
    [],
    [I32],
    t_body(
      [],
      [p7c_call_op(0, 0, 0, 0, [I32, I32], [], [t_v(0)], [])],
      Yield([]),
    ),
  )
  expect_verify_first_code(
    bad_arity,
    TypeMismatch,
    "phase7-verify-call-arg-arity",
  )
  assert_true(
    verify(bad_arity)[0].message.contains("call 0: 1 argument(s), expected 2"),
  )
  // 結果型不一致: op の result_types=[I64]、出力 v0 は I32。
  let bad_result = t_func(
    [],
    [],
    [I32],
    t_body([], [p7c_call_op(0, 0, 0, 0, [], [I64], [], [t_v(0)])], Unreachable),
  )
  expect_verify_first_code(
    bad_result,
    TypeMismatch,
    "phase7-verify-call-result-type",
  )
  assert_true(
    verify(bad_result)[0].message.contains(
      "call 0 result: output value 0 has type i32, expected i64",
    ),
  )
  // 結果数不一致: result_types が 1 個なのに results が空。
  let missing_result = t_func(
    [],
    [],
    [],
    t_body([], [p7c_call_op(0, 0, 0, 0, [], [I64], [], [])], Unreachable),
  )
  expect_verify_first_code(
    missing_result,
    TypeMismatch,
    "phase7-verify-call-result-missing",
  )
  assert_true(
    verify(missing_result)[0].message.contains(
      "call 0: result count 0 != result_types length 1",
    ),
  )
  // 結果数不一致: result_types が空なのに results が 1 個。
  let extra_result = t_func(
    [],
    [],
    [I32],
    t_body([], [p7c_call_op(0, 0, 0, 0, [], [], [], [t_v(0)])], Unreachable),
  )
  expect_verify_first_code(
    extra_result,
    TypeMismatch,
    "phase7-verify-call-result-extra",
  )
  assert_true(
    verify(extra_result)[0].message.contains(
      "call 0: result count 1 != result_types length 0",
    ),
  )
  // 多値結果（2 個）は E_SSA_UNSUPPORTED_SHAPE（0/1 結果のみ対応）。
  let multi = t_func(
    [],
    [],
    [I32, I64],
    t_body(
      [],
      [p7c_call_op(0, 0, 0, 0, [], [I32, I64], [], [t_v(0), t_v(1)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(multi, UnsupportedShape, "phase7-verify-call-multi")
  assert_true(
    verify(multi)[0].message.contains(
      "call 0: multi-value results are not supported (got 2 result types; 0 or 1 only)",
    ),
  )
  // 参照型パラメータ。
  let ref_param = t_func(
    [FuncRef],
    [],
    [FuncRef],
    t_body(
      [],
      [p7c_call_op(0, 0, 0, 0, [FuncRef], [], [t_v(0)], [])],
      Yield([]),
    ),
  )
  expect_verify_first_code(
    ref_param,
    TypeMismatch,
    "phase7-verify-call-funcref-param",
  )
  assert_true(
    verify(ref_param)[0].message.contains(
      "call 0: unsupported parameter type funcref at param 0 (i32/i64/f32/f64/v128 only)",
    ),
  )
  // 参照型結果。
  let ref_result = t_func(
    [],
    [],
    [ExternRef],
    t_body(
      [],
      [p7c_call_op(0, 0, 0, 0, [], [ExternRef], [], [t_v(0)])],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    ref_result,
    TypeMismatch,
    "phase7-verify-call-externref-result",
  )
  assert_true(
    verify(ref_result)[0].message.contains(
      "call 0: unsupported result type externref at result 0 (i32/i64/f32/f64/v128 only)",
    ),
  )
}

///|
/// Verifier 負例: 結果 ValueId の定義（範囲外・二重定義・子領域からの
/// スコープ外参照）が Call に対しても検査されること。
test "phase7 verify rejects bad call result definitions and scopes" {
  // 範囲外の結果 ValueId。
  let oob = t_func(
    [],
    [],
    [],
    t_body([], [p7c_call_op(0, 1, 0, 0, [], [I32], [], [t_v(0)])], Unreachable),
  )
  expect_verify_first_code(oob, UndefinedValue, "phase7-verify-call-result-oob")
  assert_true(
    verify(oob)[0].message.contains("call output: value 0 out of range"),
  )
  // 二重定義: 2 つの呼び出しが同じ結果 ValueId を定義。
  let dup = t_func(
    [],
    [],
    [I32],
    t_body(
      [],
      [
        p7c_call_op(0, 1, 0, 0, [], [I32], [], [t_v(0)]),
        p7c_call_op(1, 2, 0, 0, [], [I32], [], [t_v(0)]),
      ],
      Unreachable,
    ),
  )
  expect_verify_first_code(
    dup,
    DuplicateDefinition,
    "phase7-verify-call-result-dup",
  )
  assert_true(
    verify(dup)[0].message.contains("call output: value 0 is already defined"),
  )
  // 子領域（block 内）で定義された call 結果を親で使用 → OutOfScope。
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [p7c_call_op(2, 4, 0, 0, [], [I32], [], [t_v(0)])],
    Yield([t_v(0)]),
  )
  let escaped = t_func(
    [],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(1, Block([], child, [t_v(1)]))], Yield([t_v(0)])),
  )
  expect_verify_first_code(
    escaped,
    OutOfScope,
    "phase7-verify-call-result-scope",
  )
  assert_true(
    verify(escaped)[0].message.contains(
      "call output: value 0 is defined in another region",
    ) ||
    verify(escaped)[0].message.contains("not visible in this region"),
  )
}

///|
/// 効果フラグ: Call は calls/may_trap/メモリ・グローバル・テーブル読み書き/
/// host_reentry/nan をすべて true にし、orders_ops=true。DCE 不可の根拠。
test "phase7 call op_effect: conservative flags and order" {
  let e = op_effect(
    Call(5, 1, 2, [I32, V128], [V128], [t_v(0), t_v(1)], [t_v(2)]),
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
/// 効果順序: Call の pos が前の効果 op より小さい／後の効果 op の pos が
/// Call 以下になっている IR は E_SSA_EFFECT_ORDER になる。
test "phase7 verify rejects reversed call effect order" {
  let f = t_func(
    [I32],
    [],
    [I32],
    t_body(
      [],
      [
        p7c_call_op(1, 0, 0, 0, [I32], [], [t_v(0)], []),
        t_op(0, GlobalSet(0, I32, t_v(0))),
      ],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "phase7-verify-call-effect-order")
}

///|
/// dump: 多結果（Verifier が拒否する不正 IR）でも決定的に描画でき、
/// 1 結果形式・0 結果形式と区別されること。
test "phase7 call dump: multi-result defensive format" {
  let f = t_func(
    [I32],
    [],
    [I32, I32, I64],
    t_body(
      [],
      [p7c_call_op(0, 5, 1, 2, [I32], [I32, I64], [t_v(0)], [t_v(1), t_v(2)])],
      Unreachable,
    ),
  )
  assert_eq(
    dump(f),
    "func params=[i32] results=[] locals=[]\n  v0: param : i32\n  v1, v2 = call 5 : (i32) -> (i32, i64)\n  unreachable\n",
  )
  // 同じ不正 IR は Verifier が UnsupportedShape で拒否する。
  expect_verify_first_code(f, UnsupportedShape, "phase7-call-dump-multi")
}
