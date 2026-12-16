///|
/// Phase 7-indirect: 簡約パス（R01-R05）と DCE の間接呼び出し対応。
/// `engine.mbt` の `op_output`/`op_inputs`/`op_is_removable`/`rebuild_kind` と、
/// 「間接呼び出しは DCE で消えない・順序と index/引数評価順が変わらない・
/// index/引数の置換解決は伝播する・R01-R05 は CallIndirect を書き換えない」ことを固定する。

///|
fn p7i_pass_ci(
  pos : Int32,
  table_idx : Int32,
  type_idx : Int32,
  sig_id : Int32,
  param_types : Array[@ssa.SType],
  result_types : Array[@ssa.SType],
  index : @ssa.ValueId,
  args : Array[@ssa.ValueId],
  results : Array[@ssa.ValueId],
) -> @ssa.Op {
  t_op(
    pos,
    @ssa.CallIndirect(
      table_idx, type_idx, sig_id, param_types, result_types, index, args, results,
    ),
  )
}

///|
/// engine の直接 API: 1 結果なら op_output が結果を返し、0 結果・多結果は
/// None。op_inputs は args + [index]、op_is_removable は常に false。
test "phase7 indirect engine: op_output, op_inputs and op_is_removable" {
  let c0 = @ssa.CallIndirect(
    0,
    2,
    7,
    [@ssa.I32, @ssa.V128],
    [],
    t_v(2),
    [t_v(0), t_v(1)],
    [],
  )
  assert_true(op_output(c0) is None)
  // args の後に index が続く（args + [index]）。
  assert_eq(op_inputs(c0), [t_v(0), t_v(1), t_v(2)])
  assert_false(op_is_removable(c0))
  let c1 = @ssa.CallIndirect(
    1,
    3,
    4,
    [@ssa.I32],
    [@ssa.I64],
    t_v(1),
    [t_v(0)],
    [t_v(2)],
  )
  match op_output(c1) {
    Some(out) => assert_eq(out.index, 2)
    None =>
      abort(
        "phase7-indirect engine: expected Some output for 1-result CallIndirect",
      )
  }
  assert_eq(op_inputs(c1), [t_v(0), t_v(1)])
  assert_false(op_is_removable(c1))
  // 多結果は Verifier が拒否する方針。engine は防御的に None を返す。
  let c2 = @ssa.CallIndirect(0, 0, 0, [], [@ssa.I32, @ssa.I64], t_v(2), [], [
    t_v(0),
    t_v(1),
  ])
  assert_true(op_output(c2) is None)
  assert_eq(op_inputs(c2), [t_v(2)])
  assert_false(op_is_removable(c2))
}

///|
/// 0 結果間接呼び出しは未使用でも削除されず、index と引数評価（const 7）も保持
/// される。同時に R03 で不要になった純粋演算（補元の xor と const -1）だけが
/// DCE され、CallIndirect の pos・index/引数順は変わらない。
test "phase7 simplify: 0-result call_indirect survives dce and keeps index and args" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // v0: param i32（index と引数の両方に使う）
      t_op(0, @ssa.Const(@ssa.I32(7), t_v(4))),
      // 引数 [v0, v4]（左→右）、index v0、0 結果。
      p7i_pass_ci(
        1,
        0,
        1,
        2,
        [@ssa.I32, @ssa.I32],
        [],
        t_v(0),
        [t_v(0), t_v(4)],
        [],
      ),
      t_op(2, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(4, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(1), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  // Phase 11: call_indirect 引数へ使う単一使用の const が expr の計画対象（IR 不変）。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 2)
  assert_eq(t_positions(result.func), [0, 1])
  let ops = result.func.body.ops
  assert_eq(ops.length(), 2)
  match ops[0].kind {
    @ssa.Const(lit, out) => {
      match lit {
        @ssa.I32(7) => ()
        _ => abort("phase7-indirect-dce: expected const 7")
      }
      assert_eq(out.index, 4)
    }
    _ => abort("phase7-indirect-dce: expected Const at pos 0")
  }
  match ops[1].kind {
    @ssa.CallIndirect(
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
      assert_eq(type_idx, 1)
      assert_eq(sig_id, 2)
      assert_eq(param_types, [@ssa.I32, @ssa.I32])
      assert_eq(result_types, [])
      assert_eq(index, t_v(0))
      assert_eq(args, [t_v(0), t_v(4)])
      assert_eq(results, [])
    }
    _ => abort("phase7-indirect-dce: expected CallIndirect at pos 1")
  }
  let text = t_dump(result.func)
  assert_true(text.contains("  call_indirect 0 type=1 : (i32, i32) -> ()"))
  assert_true(!text.contains("i32.xor"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 1 結果間接呼び出しの結果が未使用でも呼び出しは保持される（未使用結果でも
/// 間接呼び出しを消さない）。周辺の純粋演算だけが DCE される。
test "phase7 simplify: unused 1-result call_indirect is never removed" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // v1 = call_indirect 2 (type=3, sig=4)(v0) : i32（結果 v1 は未使用）
      p7i_pass_ci(0, 2, 3, 4, [@ssa.I32], [@ssa.I32], t_v(0), [t_v(0)], [t_v(1)]),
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
    @ssa.CallIndirect(
      table_idx,
      type_idx,
      sig_id,
      _,
      result_types,
      index,
      args,
      results,
    ) => {
      assert_eq(table_idx, 2)
      assert_eq(type_idx, 3)
      assert_eq(sig_id, 4)
      assert_eq(result_types, [@ssa.I32])
      assert_eq(index, t_v(0))
      assert_eq(args, [t_v(0)])
      assert_eq(results, [t_v(1)])
    }
    _ => abort("phase7-indirect-unused: expected CallIndirect to survive")
  }
  let text = t_dump(result.func)
  assert_true(text.contains("  v1 = call_indirect 2 type=3 : (i32) -> i32"))
  assert_true(!text.contains("i32.xor"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 置換写像が CallIndirect の index と引数へ伝播し（v2 -> v0）、CallIndirect の
/// pos は再採番されず、前後の効果 op（GlobalSet）の順序も保たれる。
test "phase7 simplify: substitution reaches call_indirect index and args without reordering" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      // v2 を index と引数の両方に取る 0 結果間接呼び出し。
      p7i_pass_ci(2, 0, 5, 6, [@ssa.I32], [], t_v(2), [t_v(2)], []),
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
    @ssa.CallIndirect(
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
      assert_eq(type_idx, 5)
      assert_eq(sig_id, 6)
      assert_eq(param_types, [@ssa.I32])
      assert_eq(result_types, [])
      assert_eq(index, t_v(0))
      assert_eq(args, [t_v(0)])
      assert_eq(results, [])
    }
    _ => abort("phase7-indirect-args: expected CallIndirect at pos 2")
  }
  match ops[1].kind {
    @ssa.Const(lit, out) => {
      match lit {
        @ssa.I32(9) => ()
        _ => abort("phase7-indirect-args: expected const 9")
      }
      assert_eq(out.index, 3)
    }
    _ => abort("phase7-indirect-args: expected Const at pos 3")
  }
  match ops[2].kind {
    @ssa.GlobalSet(gidx, ty, val) => {
      assert_eq(gidx, 0)
      assert_eq(ty, @ssa.I32)
      assert_eq(val.index, 3)
    }
    _ => abort("phase7-indirect-args: expected GlobalSet at pos 4")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R01-R05 は CallIndirect を書き換え・削除・並べ替えしない（各規則単独と全規則で
/// dump byte 一致・適用 0・pos 不変）。5 型・0/1 結果・ネスト（v128）を含む。
test "phase7 simplify: R01-R05 never rewrite, remove or reorder call_indirect" {
  let f = t_func(
    [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128, @ssa.I32],
    [],
    [
      @ssa.I32,
      @ssa.I64,
      @ssa.F32,
      @ssa.F64,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      // 0 結果・5 型引数（index は v5）。
      p7i_pass_ci(
        0,
        0,
        0,
        0,
        [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128],
        [],
        t_v(5),
        [t_v(0), t_v(1), t_v(2), t_v(3), t_v(4)],
        [],
      ),
      // 1 結果 v6（未使用）。
      p7i_pass_ci(
        1,
        1,
        1,
        2,
        [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64, @ssa.V128],
        [@ssa.V128],
        t_v(5),
        [t_v(0), t_v(1), t_v(2), t_v(3), t_v(4)],
        [t_v(6)],
      ),
      // ネスト: v6 を v128 引数に取る 1 結果間接呼び出し v7。
      p7i_pass_ci(2, 2, 2, 3, [@ssa.V128], [@ssa.V128], t_v(5), [t_v(6)], [
        t_v(7),
      ]),
      // 連鎖: v7 を v128 引数に取る 1 結果間接呼び出し v8。
      p7i_pass_ci(3, 3, 3, 4, [@ssa.V128], [@ssa.V128], t_v(5), [t_v(7)], [
        t_v(8),
      ]),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  assert_true(
    before.contains(
      "  call_indirect 0 type=0 : (i32, i64, f32, f64, v128) -> ()",
    ),
  )
  assert_true(
    before.contains(
      "  v6 = call_indirect 1 type=1 : (i32, i64, f32, f64, v128) -> v128",
    ),
  )
  assert_true(before.contains("  v7 = call_indirect 2 type=2 : (v128) -> v128"))
  assert_true(before.contains("  v8 = call_indirect 3 type=3 : (v128) -> v128"))
  for rule in ["r01", "r02", "r03", "r04", "r05"] {
    let result = simplify(f, t_only(rule))
    assert_eq(t_applied_total(result), 0)
    assert_eq(t_positions(result.func), [0, 1, 2, 3])
    assert_eq(t_dump(result.func), before)
    assert_eq(t_error_codes(result.func), "")
  }
  let all = simplify(f, PassConfig::all())
  assert_eq(t_applied_total(all), 0)
  assert_eq(t_positions(all.func), [0, 1, 2, 3])
  assert_eq(t_dump(all.func), before)
  assert_eq(t_error_codes(all.func), "")
}

///|
/// R01-R05 の書換えが CallIndirect の前後で起きても、CallIndirect は同じ pos・
/// 同じ位置に残り、書き換え対象の純粋演算だけが差し替え・削除される。
test "phase7 simplify: rewrite around call_indirect leaves calls byte-identical" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p7i_pass_ci(0, 3, 4, 5, [], [], t_v(0), [], []),
      t_op(1, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(2, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(1), t_v(3))),
      p7i_pass_ci(4, 6, 7, 8, [], [], t_v(0), [], []),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let call0 = "  call_indirect 3 type=4 : () -> ()"
  let call1 = "  call_indirect 6 type=7 : () -> ()"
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
    after, "func params=[i32] results=[] locals=[]\n  v0: param : i32\n  call_indirect 3 type=4 : () -> ()\n  call_indirect 6 type=7 : () -> ()\n  yield\n",
  )
  assert_eq(t_error_codes(result.func), "")
}
