///|
/// Phase 7-call: 簡約パス（R01-R05）と DCE の直接呼び出し対応。
/// `engine.mbt` の `op_output`/`op_inputs`/`op_is_removable`/`rebuild_kind` と、
/// 「呼び出しは DCE で消えない・順序と引数評価順が変わらない・引数の置換解決は
/// 伝播する・R01-R05 は Call を書き換えない」ことを固定する。

///|
fn p7c_pass_call(
  pos : Int32,
  func_idx : Int32,
  sig_id : Int32,
  slot : Int32,
  param_types : Array[@ssa.SType],
  result_types : Array[@ssa.SType],
  args : Array[@ssa.ValueId],
  results : Array[@ssa.ValueId],
) -> @ssa.Op {
  t_op(
    pos,
    @ssa.Call(func_idx, sig_id, slot, param_types, result_types, args, results),
  )
}

///|
/// engine の直接 API: 1 結果なら op_output が結果を返し、0 結果・多結果は
/// None。op_inputs は引数列、op_is_removable は常に false。
test "phase7 call engine: op_output, op_inputs and op_is_removable" {
  let c0 = @ssa.Call(5, 1, 2, [@ssa.I32, @ssa.V128], [], [t_v(0), t_v(1)], [])
  assert_true(op_output(c0) is None)
  assert_eq(op_inputs(c0), [t_v(0), t_v(1)])
  assert_false(op_is_removable(c0))
  let c1 = @ssa.Call(5, 1, 2, [@ssa.I32], [@ssa.I64], [t_v(0)], [t_v(3)])
  match op_output(c1) {
    Some(out) => assert_eq(out.index, 3)
    None => abort("phase7-call engine: expected Some output for 1-result Call")
  }
  assert_eq(op_inputs(c1), [t_v(0)])
  assert_false(op_is_removable(c1))
  // 多結果は Verifier が拒否する方針。engine は防御的に None を返す。
  let c2 = @ssa.Call(5, 1, 2, [], [@ssa.I32, @ssa.I64], [], [t_v(0), t_v(1)])
  assert_true(op_output(c2) is None)
  assert_eq(op_inputs(c2), [])
  assert_false(op_is_removable(c2))
}

///|
/// 0 結果呼び出しは未使用でも削除されず、引数評価（const 7）も保持される。
/// 同時に R03 で不要になった純粋演算（補元の xor と const -1）だけが DCE され、
/// Call の pos・引数順は変わらない。
test "phase7 simplify: 0-result call survives dce and keeps its args" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // v0: param i32
      t_op(0, @ssa.Const(@ssa.I32(7), t_v(4))),
      // 引数は [v0, v4]（左→右）の 2 引数・0 結果。
      p7c_pass_call(1, 1, 0, 0, [@ssa.I32, @ssa.I32], [], [t_v(0), t_v(4)], []),
      t_op(2, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(4, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(1), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  // Phase 11: call 引数へ使う単一使用の const が expr の計画対象（IR 不変）。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 2)
  assert_eq(t_positions(result.func), [0, 1])
  let ops = result.func.body.ops
  assert_eq(ops.length(), 2)
  match ops[0].kind {
    @ssa.Const(lit, out) => {
      match lit {
        @ssa.I32(7) => ()
        _ => abort("phase7-call-dce: expected const 7")
      }
      assert_eq(out.index, 4)
    }
    _ => abort("phase7-call-dce: expected Const at pos 0")
  }
  match ops[1].kind {
    @ssa.Call(func_idx, sig_id, slot, param_types, result_types, args, results) => {
      assert_eq(func_idx, 1)
      assert_eq(sig_id, 0)
      assert_eq(slot, 0)
      assert_eq(param_types, [@ssa.I32, @ssa.I32])
      assert_eq(result_types, [])
      assert_eq(args, [t_v(0), t_v(4)])
      assert_eq(results, [])
    }
    _ => abort("phase7-call-dce: expected Call at pos 1")
  }
  let text = t_dump(result.func)
  assert_true(text.contains("  call 1 : (i32, i32) -> ()"))
  assert_true(!text.contains("i32.xor"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 1 結果呼び出しの結果が未使用でも呼び出しは保持される（未使用結果でも
/// 呼び出しを消さない）。周辺の純粋演算だけが DCE される。
test "phase7 simplify: unused 1-result call is never removed" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // v1 = call 2(v0) : i32（結果 v1 は未使用）
      p7c_pass_call(0, 2, 3, 4, [@ssa.I32], [@ssa.I32], [t_v(0)], [t_v(1)]),
      t_op(1, @ssa.Const(@ssa.I32(-1), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(2), t_v(3))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(3), t_v(2), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(t_positions(result.func), [0])
  let ops = result.func.body.ops
  assert_eq(ops.length(), 1)
  match ops[0].kind {
    @ssa.Call(func_idx, sig_id, slot, _, result_types, args, results) => {
      assert_eq(func_idx, 2)
      assert_eq(sig_id, 3)
      assert_eq(slot, 4)
      assert_eq(result_types, [@ssa.I32])
      assert_eq(args, [t_v(0)])
      assert_eq(results, [t_v(1)])
    }
    _ => abort("phase7-call-unused: expected Call to survive")
  }
  let text = t_dump(result.func)
  assert_true(text.contains("  v1 = call 2 : (i32) -> i32"))
  assert_true(!text.contains("i32.xor"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 呼び出し結果を消費する extend/wrap が R02 で消えても呼び出し自体は残り、
/// 置換先（呼び出し結果 v0）が yield の値になる。
test "phase7 simplify: call survives when its only consumer is eliminated" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      p7c_pass_call(0, 7, 8, 9, [], [@ssa.I32], [], [t_v(0)]),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(t_positions(result.func), [0])
  let ops = result.func.body.ops
  assert_eq(ops.length(), 1)
  match ops[0].kind {
    @ssa.Call(func_idx, _, _, _, _, args, results) => {
      assert_eq(func_idx, 7)
      assert_eq(args, [])
      assert_eq(results, [t_v(0)])
    }
    _ => abort("phase7-call-consumer: expected Call to survive")
  }
  match result.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(0)])
    _ => abort("phase7-call-consumer: expected Yield")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 置換写像が Call の引数へ伝播し（v2 -> v0）、Call の pos は再採番されず、
/// 前後の効果 op（GlobalSet）の順序も保たれる。
test "phase7 simplify: substitution reaches call args without reordering" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      // v2 を引数に取る 0 結果呼び出し。
      p7c_pass_call(2, 2, 0, 0, [@ssa.I32], [], [t_v(2)], []),
      t_op(3, @ssa.Const(@ssa.I32(9), t_v(3))),
      t_op(4, @ssa.GlobalSet(0, @ssa.I32, t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  // Phase 11: global.set の値に使う単一使用の const が expr の計画対象（IR 不変）。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 2)
  assert_eq(t_positions(result.func), [2, 3, 4])
  let ops = result.func.body.ops
  assert_eq(ops.length(), 3)
  match ops[0].kind {
    @ssa.Call(func_idx, _, _, param_types, result_types, args, results) => {
      assert_eq(func_idx, 2)
      assert_eq(param_types, [@ssa.I32])
      assert_eq(result_types, [])
      assert_eq(args, [t_v(0)])
      assert_eq(results, [])
    }
    _ => abort("phase7-call-args: expected Call at pos 2")
  }
  match ops[1].kind {
    @ssa.Const(lit, out) => {
      match lit {
        @ssa.I32(9) => ()
        _ => abort("phase7-call-args: expected const 9")
      }
      assert_eq(out.index, 3)
    }
    _ => abort("phase7-call-args: expected Const at pos 3")
  }
  match ops[2].kind {
    @ssa.GlobalSet(gidx, ty, val) => {
      assert_eq(gidx, 0)
      assert_eq(ty, @ssa.I32)
      assert_eq(val.index, 3)
    }
    _ => abort("phase7-call-args: expected GlobalSet at pos 4")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R01-R05 は Call を書き換え・削除・並べ替えしない（各規則単独と全規則で
/// dump byte 一致・適用 0・pos 不変）。5 型・0/1 結果・ネスト呼び出しを含む。
test "phase7 simplify: R01-R05 never rewrite, remove or reorder calls" {
  let f = t_func(
    [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128],
    [],
    [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      // 0 結果・5 型引数。
      p7c_pass_call(
        0,
        0,
        0,
        0,
        [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128],
        [],
        [t_v(0), t_v(1), t_v(2), t_v(3), t_v(4)],
        [],
      ),
      // 1 結果 v5（未使用）。
      p7c_pass_call(
        1,
        1,
        1,
        2,
        [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128],
        [@ssa.V128],
        [t_v(0), t_v(1), t_v(2), t_v(3), t_v(4)],
        [t_v(5)],
      ),
      // ネスト: v5 を v128 引数に取る 1 結果呼び出し v6。
      p7c_pass_call(2, 2, 2, 3, [@ssa.V128], [@ssa.V128], [t_v(5)], [t_v(6)]),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  assert_true(before.contains("  call 0 : (i32, i64, f32, f64, v128) -> ()"))
  assert_true(
    before.contains("  v5 = call 1 : (i32, i64, f32, f64, v128) -> v128"),
  )
  assert_true(before.contains("  v6 = call 2 : (v128) -> v128"))
  for rule in ["r01", "r02", "r03", "r04", "r05"] {
    let result = simplify(f, t_only(rule))
    assert_eq(t_applied_total(result), 0)
    assert_eq(t_positions(result.func), [0, 1, 2])
    assert_eq(t_dump(result.func), before)
    assert_eq(t_error_codes(result.func), "")
  }
  let all = simplify(f, PassConfig::all())
  assert_eq(t_applied_total(all), 0)
  assert_eq(t_positions(all.func), [0, 1, 2])
  assert_eq(t_dump(all.func), before)
  assert_eq(t_error_codes(all.func), "")
}

///|
/// R01-R05 の書換えが Call の前後で起きても、Call は同じ pos・同じ位置に
/// 残り、書き換え対象の純粋演算だけが差し替え・削除される。
test "phase7 simplify: rewrite around calls leaves calls byte-identical" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p7c_pass_call(0, 3, 4, 5, [@ssa.I32], [], [t_v(0)], []),
      t_op(1, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(2, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(1), t_v(3))),
      p7c_pass_call(4, 6, 7, 8, [@ssa.I32], [], [t_v(0)], []),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let call0 = "  call 3 : (i32) -> ()"
  let call1 = "  call 6 : (i32) -> ()"
  assert_true(before.contains(call0))
  assert_true(before.contains(call1))
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(t_positions(result.func), [0, 4])
  let after = t_dump(result.func)
  assert_true(after.contains(call0))
  assert_true(after.contains(call1))
  assert_true(!after.contains("i32.xor"))
  assert_eq(
    after, "func params=[i32] results=[] locals=[]\n  v0: param : i32\n  call 3 : (i32) -> ()\n  call 6 : (i32) -> ()\n  yield\n",
  )
  assert_eq(t_error_codes(result.func), "")
}
