///|
/// Phase 7-global: 簡約パス（R01-R05）と DCE の global.get / global.set 対応。
/// `engine.mbt` の `op_output`/`op_inputs`/`op_is_removable`/`rebuild_kind` と、
/// 「get は未使用なら削除可・使用時は保持、set は削除不可、順序保持、R01-R05 は
/// get/set を書換え対象にしない」ことを固定する。

///|
/// R03(d)（二重補元）で get を使う xor 連鎖が消えると、その入力だった
/// `global.get` も movable として DCE される（op_output が get を定義として
/// 認識し、op_is_removable が true を返すことの確認）。
test "phase7 simplify: unused global.get is removed when its consumer is eliminated" {
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // v0 = global.get 0 : i32 / v1 = const -1
      // v2 = xor(v0, v1) / v3 = xor(v2, v1) -> R03(d): v3 の使用を v0 に置換
      t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(0))),
      t_op(1, @ssa.Const(@ssa.I32(-1), t_v(1))),
      t_op(2, @ssa.Bin(@ssa.I32Xor, t_v(0), t_v(1), t_v(2))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(2), t_v(1), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(result.func.body.ops.length(), 0)
  assert_eq(t_error_codes(result.func), "")
}

///|
/// get の値が最終結果に使われる場合は DCE されない（R02 の置換で
/// extend/wrap が消えても get は残り、yield は get の値を参照する）。
test "phase7 simplify: global.get survives when its value is still used" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(0))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  let ops = result.func.body.ops
  assert_eq(ops.length(), 1)
  assert_eq(t_positions(result.func), [0])
  match ops[0].kind {
    @ssa.GlobalGet(gidx, ty, out) => {
      assert_eq(gidx, 0)
      assert_eq(ty, @ssa.I32)
      assert_eq(out.index, 0)
    }
    _ => abort("phase7-simplify-global-get-used: expected GlobalGet to survive")
  }
  match result.func.body.term {
    @ssa.Yield(args) => {
      assert_eq(args.length(), 1)
      assert_eq(args[0].index, 0)
    }
    _ => abort("phase7-simplify-global-get-used: expected Yield")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// GlobalSet は書き込み効果のため、入力を置換しても削除されず pos 不変。
/// R02 の置換写像が GlobalSet の値入力に伝播することも確認する。
test "phase7 simplify: global.set is never removed and substitution reaches its value" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(1))),
      t_op(1, @ssa.GlobalSet(0, @ssa.I32, t_v(0))),
      t_op(2, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(4, @ssa.GlobalSet(1, @ssa.I32, t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  let ops = result.func.body.ops
  // get + 2 つの set（extend/wrap は DCE）。
  assert_eq(ops.length(), 3)
  assert_eq(t_positions(result.func), [0, 1, 4])
  match ops[0].kind {
    @ssa.GlobalGet(gidx, ty, out) => {
      assert_eq(gidx, 0)
      assert_eq(ty, @ssa.I32)
      assert_eq(out.index, 1)
    }
    _ => abort("phase7-simplify-global-set: expected GlobalGet at pos 0")
  }
  match ops[1].kind {
    @ssa.GlobalSet(gidx, ty, val) => {
      assert_eq(gidx, 0)
      assert_eq(ty, @ssa.I32)
      assert_eq(val.index, 0)
    }
    _ => abort("phase7-simplify-global-set: expected first GlobalSet at pos 1")
  }
  match ops[2].kind {
    @ssa.GlobalSet(gidx, ty, val) => {
      assert_eq(gidx, 1)
      assert_eq(ty, @ssa.I32)
      assert_eq(val.index, 1) // v3 -> v1 に解決
    }
    _ => abort("phase7-simplify-global-set: expected second GlobalSet at pos 4")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R01-R05 は GlobalGet/GlobalSet を書換え・削除・並べ替えしない（パス後 IR の
/// dump が byte 一致、適用回数 0）。
test "phase7 simplify: global get/set are never rewritten, removed or reordered" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(1))),
      t_op(1, @ssa.GlobalSet(1, @ssa.I32, t_v(1))),
      t_op(2, @ssa.GlobalSet(0, @ssa.I32, t_v(0))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied_total(result), 0)
  assert_eq(t_positions(result.func), [0, 1, 2])
  assert_eq(t_dump(result.func), before)
  assert_true(before.contains("v1 = global.get 0 : i32"))
  assert_true(before.contains("store global.set 1 value=v1 : i32"))
  assert_true(before.contains("store global.set 0 value=v0 : i32"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// DCE が未使用 `global.get` を削除しても、残る `global.set` の順序・位置は
/// 変わらない（pos は再採番されない）。
test "phase7 simplify: dce removes unused global.get without moving global.set" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.GlobalGet(0, @ssa.I32, t_v(1))),
      t_op(1, @ssa.Const(@ssa.I32(-1), t_v(2))),
      t_op(2, @ssa.Bin(@ssa.I32Xor, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.Bin(@ssa.I32Xor, t_v(3), t_v(2), t_v(4))),
      t_op(4, @ssa.Const(@ssa.I32(7), t_v(5))),
      t_op(5, @ssa.GlobalSet(2, @ssa.I32, t_v(5))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r03"), 1)
  let ops = result.func.body.ops
  // get と二重補元の xor 連鎖は消え、const 7 + set だけが残る。
  assert_eq(ops.length(), 2)
  assert_eq(t_positions(result.func), [4, 5])
  match ops[0].kind {
    @ssa.Const(lit, out) => {
      match lit {
        @ssa.I32(7) => ()
        _ => abort("phase7-simplify-global-dce: expected const 7")
      }
      assert_eq(out.index, 5)
    }
    _ => abort("phase7-simplify-global-dce: expected Const at pos 4")
  }
  match ops[1].kind {
    @ssa.GlobalSet(gidx, ty, val) => {
      assert_eq(gidx, 2)
      assert_eq(ty, @ssa.I32)
      assert_eq(val.index, 5)
    }
    _ => abort("phase7-simplify-global-dce: expected GlobalSet at pos 5")
  }
  let text = t_dump(result.func)
  assert_true(text.contains("v5 = const 7 : i32"))
  assert_true(text.contains("store global.set 2 value=v5 : i32"))
  assert_true(!text.contains("global.get"))
  assert_eq(t_error_codes(result.func), "")
}
