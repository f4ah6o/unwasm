///|
/// SIMD S4a（v128 論理・bitselect・shuffle/swizzle）の Phase 5 パス契約:
/// `op_output` / `op_inputs` / `op_is_removable` / `rebuild_kind` の網羅 arm と、
/// pure な S4a 演算が DCE で削除可能であること（未使用なら消え、使用中なら残る）。

///|
fn simd_s4a_pass_lanes() -> Array[Int32] {
  let lanes : Array[Int32] = [
    0, 31, 15, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
  ]
  lanes
}

///|
test "simd s4a pass: op_output/op_inputs/op_is_removable/rebuild_kind cover new ops" {
  let lanes = simd_s4a_pass_lanes()
  let bs = @ssa.V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3))
  assert_eq(op_output(bs), Some(t_v(3)))
  let bs_inputs = op_inputs(bs)
  assert_eq(bs_inputs.length(), 3)
  assert_eq(bs_inputs[0].index, 0)
  assert_eq(bs_inputs[1].index, 1)
  assert_eq(bs_inputs[2].index, 2)
  assert_true(op_is_removable(bs))

  let sh = @ssa.I8x16Shuffle(lanes, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(sh), Some(t_v(3)))
  let sh_inputs = op_inputs(sh)
  assert_eq(sh_inputs.length(), 2)
  assert_eq(sh_inputs[0].index, 0)
  assert_eq(sh_inputs[1].index, 1)
  assert_true(op_is_removable(sh))

  // 新 BinOp / UnOp は BinOp::may_trap / UnOp::may_trap 経由で removable。
  assert_true(op_is_removable(@ssa.Bin(@ssa.V128And, t_v(0), t_v(1), t_v(2))))
  assert_true(
    op_is_removable(@ssa.Bin(@ssa.V128AndNot, t_v(0), t_v(1), t_v(2))),
  )
  assert_true(op_is_removable(@ssa.Bin(@ssa.V128Or, t_v(0), t_v(1), t_v(2))))
  assert_true(
    op_is_removable(@ssa.Bin(@ssa.I8x16Swizzle, t_v(0), t_v(1), t_v(2))),
  )
  assert_true(op_is_removable(@ssa.Un(@ssa.V128Not, t_v(0), t_v(1))))

  // rebuild_kind は入力だけを置換写像で解決し、lanes と入出力の形は保つ。
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [],
    @ssa.Yield([]),
  )
  let ctx = RuleCtx::new(f)
  ctx.substitute(t_v(0), t_v(1))
  let rebuilt_bs = ctx.rebuild_kind(bs)
  match rebuilt_bs {
    @ssa.V128Bitselect(a, b, mask, out) => {
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(mask.index, 2)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4a-rebuild-bitselect: expected V128Bitselect")
  }
  let rebuilt_sh = ctx.rebuild_kind(sh)
  match rebuilt_sh {
    @ssa.I8x16Shuffle(got_lanes, a, b, out) => {
      assert_eq(got_lanes.length(), 16)
      assert_eq(got_lanes[0], 0)
      assert_eq(got_lanes[1], 31)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4a-rebuild-shuffle: expected I8x16Shuffle")
  }
}

///|
/// 未使用の S4a 演算（bitselect / shuffle）は pure なので DCE で削除される。
/// 依存方向（shuffle → 入力の BinOp）も `op_inputs` 経由で連鎖削除される。
test "simd s4a pass: unused bitselect/shuffle/logical ops are removed by DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Bin(@ssa.V128And, t_v(0), t_v(1), t_v(3))),
      t_op(1, @ssa.Un(@ssa.V128Not, t_v(3), t_v(4))),
      t_op(2, @ssa.V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(5))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v4 の Un と v5 の bitselect を削除対象として seed する。
  // v4 の削除で v3 の and が未使用になり連鎖削除される。
  ctx.seed(t_v(4))
  ctx.seed(t_v(5))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 0)
  assert_eq(t_error_codes(out), "")
}

///|
/// 使用中の S4a 演算は DCE で残る（shuffle の入力使用が `op_inputs` に
/// 計上され、seed しても使用回数 > 0 で削除されない）。
test "simd s4a pass: used bitselect/shuffle ops survive DCE" {
  let lanes = simd_s4a_pass_lanes()
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.V128Bitselect(t_v(0), t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.I8x16Shuffle(lanes, t_v(3), t_v(1), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v3 は shuffle が使うので使用回数 1、v4 は Yield が使うので 1。どちらも残る。
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 2)
  assert_eq(t_error_codes(out), "")
  assert_true(t_dump(out).contains("v3 = v128.bitselect v0, v1, v2 : v128"))
  assert_true(
    t_dump(out).contains(
      "v4 = i8x16.shuffle [0, 31, 15, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12] v3, v1 : v128",
    ),
  )
}

///|
test "simd s4b pass: op_output/op_inputs/op_is_removable/rebuild_kind cover new ops" {
  // V128Shift(kind, shift, vec, out)。op_inputs は [vec, shift]（スタック順）。
  let sh = @ssa.V128Shift(@ssa.Shl, t_v(2), t_v(0), t_v(3))
  assert_eq(op_output(sh), Some(t_v(3)))
  let sh_inputs = op_inputs(sh)
  assert_eq(sh_inputs.length(), 2)
  assert_eq(sh_inputs[0].index, 0)
  assert_eq(sh_inputs[1].index, 2)
  assert_true(op_is_removable(sh))

  // 新 BinOp / UnOp は may_trap=false なので removable。
  let bins : Array[@ssa.BinOp] = [
    @ssa.I8x16Add,
    @ssa.I8x16AddSatS,
    @ssa.I8x16AddSatU,
    @ssa.I8x16Sub,
    @ssa.I8x16SubSatS,
    @ssa.I8x16SubSatU,
    @ssa.I8x16MinS,
    @ssa.I8x16MinU,
    @ssa.I8x16MaxS,
    @ssa.I8x16MaxU,
    @ssa.I8x16AvgrU,
  ]
  for op in bins {
    assert_true(op_is_removable(@ssa.Bin(op, t_v(0), t_v(1), t_v(2))))
  }
  let uns : Array[@ssa.UnOp] = [@ssa.I8x16Abs, @ssa.I8x16Neg, @ssa.I8x16Popcnt]
  for op in uns {
    assert_true(op_is_removable(@ssa.Un(op, t_v(0), t_v(1))))
  }

  // rebuild_kind は shift と vec を置換写像で解決し、kind と入出力の形は保つ。
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32, @ssa.V128],
    [],
    @ssa.Yield([]),
  )
  let ctx = RuleCtx::new(f)
  ctx.substitute(t_v(0), t_v(1))
  let rebuilt = ctx.rebuild_kind(sh)
  match rebuilt {
    @ssa.V128Shift(kind, shift, vec, out) => {
      assert_eq(kind, @ssa.Shl)
      assert_eq(shift.index, 2)
      assert_eq(vec.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4b-rebuild-shift: expected V128Shift")
  }
}

///|
/// 未使用の S4b 演算（un/bin/shift）は pure なので DCE で削除され、
/// 依存方向（shift → popcnt → add）も `op_inputs` 経由で連鎖削除される。
test "simd s4b pass: unused i8x16 ops and shifts are removed by DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Bin(@ssa.I8x16Add, t_v(0), t_v(1), t_v(3))),
      t_op(1, @ssa.Un(@ssa.I8x16Popcnt, t_v(3), t_v(4))),
      t_op(2, @ssa.V128Shift(@ssa.Shl, t_v(2), t_v(4), t_v(5))),
      t_op(3, @ssa.Bin(@ssa.I8x16AvgrU, t_v(0), t_v(1), t_v(6))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  ctx.seed(t_v(5))
  ctx.seed(t_v(6))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 0)
  assert_eq(t_error_codes(out), "")
}

///|
/// 使用中の S4b 演算は DCE で残る（shift の入力使用が `op_inputs` に
/// 計上され、seed しても使用回数 > 0 で削除されない）。
test "simd s4b pass: used i8x16 ops and shifts survive DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      t_op(0, @ssa.Un(@ssa.I8x16Abs, t_v(0), t_v(3))),
      t_op(1, @ssa.Bin(@ssa.I8x16Add, t_v(3), t_v(1), t_v(4))),
      t_op(2, @ssa.V128Shift(@ssa.ShrU, t_v(2), t_v(4), t_v(5))),
      t_op(3, @ssa.Un(@ssa.I8x16Neg, t_v(0), t_v(6))),
      t_op(4, @ssa.Bin(@ssa.I8x16SubSatS, t_v(0), t_v(1), t_v(7))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v5 は Yield が使う（seed しても残る）。v6/v7 は未使用なので削除。
  ctx.seed(t_v(5))
  ctx.seed(t_v(6))
  ctx.seed(t_v(7))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 3)
  assert_eq(t_error_codes(out), "")
  assert_true(t_dump(out).contains("v3 = i8x16.abs v0 : v128"))
  assert_true(t_dump(out).contains("v4 = i8x16.add v3, v1 : v128"))
  assert_true(t_dump(out).contains("v5 = i8x16.shr_u v4, v2 : v128"))
}
