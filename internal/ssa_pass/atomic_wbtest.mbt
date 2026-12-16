///|
/// Phase 8: 簡約パス（R01-R05）が atomic 67 命令を削除・書換え・並べ替え
/// しないことの whitebox テスト。`engine.mbt` の
/// `op_output` / `op_inputs` / `op_is_removable` / `rebuild_kind` の atomic
/// 対応と、DCE が未使用 atomic を残すことを固定する。

///|
fn a8p_memarg(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
/// atomic 全 7 形状の代表 OpKind を返す（load/store/rmw/cmpxchg/wait/notify/fence）。
fn a8p_kinds() -> Array[@ssa.OpKind] {
  let ma = a8p_memarg(2, 4)
  [
    @ssa.AtomicLoad(@ssa.AtomicI32, ma, t_v(0), t_v(3)),
    @ssa.AtomicStore(@ssa.AtomicI32, ma, t_v(0), t_v(1)),
    @ssa.AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI32, ma, t_v(0), t_v(1), t_v(3)),
    @ssa.AtomicCmpxchg(@ssa.AtomicI32, ma, t_v(0), t_v(1), t_v(2), t_v(3)),
    @ssa.AtomicWait(@ssa.Wait32, ma, t_v(0), t_v(1), t_v(2), t_v(3)),
    @ssa.AtomicNotify(ma, t_v(0), t_v(1), t_v(3)),
    @ssa.AtomicFence,
  ]
}

///|
test "phase8 simplify: atomic ops are never removable, outputs and inputs are exact" {
  let ma = a8p_memarg(2, 4)
  // load
  let load = @ssa.AtomicLoad(@ssa.AtomicI32, ma, t_v(0), t_v(3))
  assert_eq(op_output(load), Some(t_v(3)))
  assert_eq(op_inputs(load), [t_v(0)])
  assert_true(!op_is_removable(load))
  // store
  let store = @ssa.AtomicStore(@ssa.AtomicI32, ma, t_v(0), t_v(1))
  assert_eq(op_output(store), None)
  assert_eq(op_inputs(store), [t_v(0), t_v(1)])
  assert_true(!op_is_removable(store))
  // rmw
  let rmw = @ssa.AtomicRmw(
    @ssa.RmwXchg,
    @ssa.AtomicI64,
    ma,
    t_v(0),
    t_v(1),
    t_v(3),
  )
  assert_eq(op_output(rmw), Some(t_v(3)))
  assert_eq(op_inputs(rmw), [t_v(0), t_v(1)])
  assert_true(!op_is_removable(rmw))
  // cmpxchg
  let cmpxchg = @ssa.AtomicCmpxchg(
    @ssa.AtomicI64,
    ma,
    t_v(0),
    t_v(1),
    t_v(2),
    t_v(3),
  )
  assert_eq(op_output(cmpxchg), Some(t_v(3)))
  assert_eq(op_inputs(cmpxchg), [t_v(0), t_v(1), t_v(2)])
  assert_true(!op_is_removable(cmpxchg))
  // wait / notify
  let wait = @ssa.AtomicWait(@ssa.Wait64, ma, t_v(0), t_v(1), t_v(2), t_v(3))
  assert_eq(op_output(wait), Some(t_v(3)))
  assert_eq(op_inputs(wait), [t_v(0), t_v(1), t_v(2)])
  assert_true(!op_is_removable(wait))
  let notify = @ssa.AtomicNotify(ma, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(notify), Some(t_v(3)))
  assert_eq(op_inputs(notify), [t_v(0), t_v(1)])
  assert_true(!op_is_removable(notify))
  // fence
  assert_eq(op_output(@ssa.AtomicFence), None)
  assert_eq(op_inputs(@ssa.AtomicFence), [])
  assert_true(!op_is_removable(@ssa.AtomicFence))
  // 全 family を網羅。
  for kind in a8p_kinds() {
    assert_true(!op_is_removable(kind))
  }
}

///|
/// R01 が atomic load の唯一の利用者を書き換えて結果が未使用になっても、
/// atomic load は sync・trap 効果を持つため DCE されず残る。
test "phase8 simplify: unused atomic load survives DCE" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.AtomicLoad(@ssa.AtomicI32, a8p_memarg(2, 4), t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I64Popcnt, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  // R01 単独のスコープ付き DCE で atomic load が残ることを確認する
  //（全パス ON では独立 DCE が未使用の extend/popcnt/wrap も落とす）。
  let result = simplify(f, t_only("r01"))
  assert_eq(t_applied(result, "r01"), 1)
  let ops = result.func.body.ops
  assert_eq(ops.length(), 2)
  match ops[0].kind {
    @ssa.AtomicLoad(shape, ma, addr, out) => {
      assert_eq(shape, @ssa.AtomicI32)
      assert_eq(ma, a8p_memarg(2, 4))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 1)
    }
    _ => abort("phase8-simplify-load-dce: expected AtomicLoad to survive DCE")
  }
  assert_eq(ops[0].pos, 0)
  match ops[1].kind {
    @ssa.Un(op, v, out) => {
      assert_eq(op, @ssa.I32Popcnt)
      assert_eq(v.index, 1)
      assert_eq(out.index, 4)
    }
    _ => abort("phase8-simplify-load-dce: expected rewritten i32.popcnt")
  }
  assert_eq(ops[1].pos, 3)
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R01-R05 は atomic 命令を書換え・削除・並べ替えしない（dump が byte 同一）。
test "phase8 simplify: all atomic families are never rewritten, removed or reordered" {
  let f = t_func(
    [@ssa.I32],
    [],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I64,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      t_op(0, @ssa.Const(@ssa.I64(0L), t_v(5))),
      t_op(1, @ssa.Const(@ssa.I32(5), t_v(1))),
      t_op(
        2,
        @ssa.AtomicStore(@ssa.AtomicI32, a8p_memarg(2, 0), t_v(0), t_v(1)),
      ),
      t_op(3, @ssa.AtomicLoad(@ssa.AtomicI32, a8p_memarg(2, 8), t_v(0), t_v(2))),
      t_op(
        4,
        @ssa.AtomicRmw(
          @ssa.RmwAdd,
          @ssa.AtomicI32,
          a8p_memarg(2, 0),
          t_v(0),
          t_v(1),
          t_v(3),
        ),
      ),
      t_op(
        5,
        @ssa.AtomicCmpxchg(
          @ssa.AtomicI32,
          a8p_memarg(2, 0),
          t_v(0),
          t_v(1),
          t_v(2),
          t_v(4),
        ),
      ),
      t_op(
        6,
        @ssa.AtomicWait(
          @ssa.Wait32,
          a8p_memarg(2, 0),
          t_v(0),
          t_v(1),
          t_v(5),
          t_v(6),
        ),
      ),
      t_op(7, @ssa.AtomicNotify(a8p_memarg(2, 0), t_v(0), t_v(1), t_v(7))),
      t_op(8, @ssa.AtomicFence),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, PassConfig::all())
  // Phase 11: atomic store の値に使う単一使用の const だけが expr の計画対象
  // （atomic op 自体は `expr:atomic` で不適用、IR と dump は不変）。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(t_positions(result.func), [0, 1, 2, 3, 4, 5, 6, 7, 8])
  assert_eq(t_dump(result.func), before)
  assert_true(t_dump(result.func).contains("atomic.fence"))
  assert_eq(t_error_codes(result.func), "")
}

///|
/// Phase 9 統合: atomic op は各独立パスで安全側に分類され、折畳み・CSE・DCE の
/// 対象にならない（dce:kept-trap / cse:effectful-op / constprop:unsupported-op /
/// range:unsupported-op）。
test "phase9 integration: atomic ops are kept and classified by each pass" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.AtomicLoad(@ssa.AtomicI32, a8p_memarg(2, 0), t_v(0), t_v(1))),
      t_op(1, @ssa.AtomicLoad(@ssa.AtomicI32, a8p_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let rd = simplify(f, t_only("dce"))
  assert_eq(t_applied(rd, "dce"), 0)
  assert_eq(t_rejected(rd, "dce:kept-trap"), 2)
  assert_eq(rd.func.body.ops.length(), 2)
  let rc = simplify(f, t_only("cse"))
  assert_eq(t_applied(rc, "cse"), 0)
  assert_eq(t_rejected(rc, "cse:effectful-op"), 2)
  assert_eq(rc.func.body.ops.length(), 2)
  let rp = simplify(f, t_only("constprop"))
  assert_eq(t_applied(rp, "constprop"), 0)
  assert_eq(t_rejected(rp, "constprop:unsupported-op"), 2)
  assert_eq(t_dump(rp.func), t_dump(f))
  let rr = simplify(f, t_only("range"))
  assert_eq(t_applied(rr, "range"), 0)
  assert_eq(t_rejected(rr, "range:unsupported-op"), 2)
  assert_eq(t_dump(rr.func), t_dump(f))
}

///|
/// 置換写像（R02: wrap(extend_u(x)) = x）が atomic の各入力に伝播し、
/// shape/memarg/pos/出力は変わらないこと（`rebuild_kind` の atomic 対応）。
test "phase8 simplify: r02 substitution reaches atomic operands" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(0), t_v(0))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      t_op(
        3,
        @ssa.AtomicRmw(
          @ssa.RmwAdd,
          @ssa.AtomicI32,
          a8p_memarg(2, 8),
          t_v(2),
          t_v(0),
          t_v(3),
        ),
      ),
      t_op(
        4,
        @ssa.AtomicCmpxchg(
          @ssa.AtomicI32,
          a8p_memarg(2, 16),
          t_v(2),
          t_v(0),
          t_v(3),
          t_v(4),
        ),
      ),
      t_op(
        5,
        @ssa.AtomicLoad(@ssa.AtomicI32, a8p_memarg(2, 24), t_v(2), t_v(5)),
      ),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  let ops = result.func.body.ops
  assert_eq(ops.length(), 4) // const + AtomicRmw + AtomicCmpxchg + AtomicLoad
  assert_eq(ops[0].pos, 0)
  assert_eq(ops[1].pos, 3)
  match ops[1].kind {
    @ssa.AtomicRmw(op, shape, ma, addr, val, out) => {
      assert_eq(op, @ssa.RmwAdd)
      assert_eq(shape, @ssa.AtomicI32)
      assert_eq(ma, a8p_memarg(2, 8))
      assert_eq(addr.index, 0)
      assert_eq(val.index, 0)
      assert_eq(out.index, 3)
    }
    _ => abort("phase8-simplify-rmw-subst: expected AtomicRmw")
  }
  assert_eq(ops[2].pos, 4)
  match ops[2].kind {
    @ssa.AtomicCmpxchg(shape, ma, addr, expected, replacement, out) => {
      assert_eq(shape, @ssa.AtomicI32)
      assert_eq(ma, a8p_memarg(2, 16))
      assert_eq(addr.index, 0)
      assert_eq(expected.index, 0)
      assert_eq(replacement.index, 3)
      assert_eq(out.index, 4)
    }
    _ => abort("phase8-simplify-cmpxchg-subst: expected AtomicCmpxchg")
  }
  assert_eq(ops[3].pos, 5)
  match ops[3].kind {
    @ssa.AtomicLoad(shape, ma, addr, out) => {
      assert_eq(shape, @ssa.AtomicI32)
      assert_eq(ma, a8p_memarg(2, 24))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 5)
    }
    _ => abort("phase8-simplify-load-subst: expected AtomicLoad")
  }
  assert_eq(t_error_codes(result.func), "")
}
