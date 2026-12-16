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
  // V128Shift(shape, kind, shift, vec, out)。op_inputs は [vec, shift]（スタック順）。
  let sh = @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, t_v(2), t_v(0), t_v(3))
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

  // S4d: i16x8 の bin/un と shape 付き shift も removable。
  let bins16 : Array[@ssa.BinOp] = [
    @ssa.I16x8Q15MulrSatS,
    @ssa.I16x8Add,
    @ssa.I16x8AddSatS,
    @ssa.I16x8AddSatU,
    @ssa.I16x8Sub,
    @ssa.I16x8SubSatS,
    @ssa.I16x8SubSatU,
    @ssa.I16x8Mul,
    @ssa.I16x8MinS,
    @ssa.I16x8MinU,
    @ssa.I16x8MaxS,
    @ssa.I16x8MaxU,
    @ssa.I16x8AvgrU,
  ]
  for op in bins16 {
    assert_true(op_is_removable(@ssa.Bin(op, t_v(0), t_v(1), t_v(2))))
  }
  let uns16 : Array[@ssa.UnOp] = [@ssa.I16x8Abs, @ssa.I16x8Neg]
  for op in uns16 {
    assert_true(op_is_removable(@ssa.Un(op, t_v(0), t_v(1))))
  }
  let sh16 = @ssa.V128Shift(@ssa.I16x8, @ssa.ShrS, t_v(2), t_v(0), t_v(3))
  assert_true(op_is_removable(sh16))

  // rebuild_kind は shift と vec を置換写像で解決し、shape/kind と入出力の形は保つ。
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
    @ssa.V128Shift(shape, kind, shift, vec, out) => {
      assert_eq(shape, @ssa.I8x16)
      assert_eq(kind, @ssa.Shl)
      assert_eq(shift.index, 2)
      assert_eq(vec.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4b-rebuild-shift: expected V128Shift")
  }
  match ctx.rebuild_kind(sh16) {
    @ssa.V128Shift(shape, kind, shift, vec, out) => {
      assert_eq(shape, @ssa.I16x8)
      assert_eq(kind, @ssa.ShrS)
      assert_eq(shift.index, 2)
      assert_eq(vec.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4d-rebuild-shift: expected V128Shift")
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
      t_op(2, @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, t_v(2), t_v(4), t_v(5))),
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
      t_op(2, @ssa.V128Shift(@ssa.I8x16, @ssa.ShrU, t_v(2), t_v(4), t_v(5))),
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

///|
/// S4c の 36 kind（i8x16/i16x8/i32x4 各 10 + i64x2 6）。
fn simd_s4c_pass_kinds() -> Array[@ssa.V128CmpKind] {
  [
    @ssa.I8x16Eq,
    @ssa.I8x16Ne,
    @ssa.I8x16LtS,
    @ssa.I8x16LtU,
    @ssa.I8x16GtS,
    @ssa.I8x16GtU,
    @ssa.I8x16LeS,
    @ssa.I8x16LeU,
    @ssa.I8x16GeS,
    @ssa.I8x16GeU,
    @ssa.I16x8Eq,
    @ssa.I16x8Ne,
    @ssa.I16x8LtS,
    @ssa.I16x8LtU,
    @ssa.I16x8GtS,
    @ssa.I16x8GtU,
    @ssa.I16x8LeS,
    @ssa.I16x8LeU,
    @ssa.I16x8GeS,
    @ssa.I16x8GeU,
    @ssa.I32x4Eq,
    @ssa.I32x4Ne,
    @ssa.I32x4LtS,
    @ssa.I32x4LtU,
    @ssa.I32x4GtS,
    @ssa.I32x4GtU,
    @ssa.I32x4LeS,
    @ssa.I32x4LeU,
    @ssa.I32x4GeS,
    @ssa.I32x4GeU,
    @ssa.I64x2Eq,
    @ssa.I64x2Ne,
    @ssa.I64x2LtS,
    @ssa.I64x2GtS,
    @ssa.I64x2LeS,
    @ssa.I64x2GeS,
  ]
}

///|
test "simd s4c pass: op_output/op_inputs/op_is_removable/rebuild_kind cover new ops" {
  // V128Cmp(kind, a, b, out)。op_inputs は [a, b]（スタック順）。
  let cmp = @ssa.V128Cmp(@ssa.I8x16LtS, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(cmp), Some(t_v(3)))
  let inputs = op_inputs(cmp)
  assert_eq(inputs.length(), 2)
  assert_eq(inputs[0].index, 0)
  assert_eq(inputs[1].index, 1)
  assert_true(op_is_removable(cmp))

  // 36 kind すべて pure なので removable。
  let kinds = simd_s4c_pass_kinds()
  assert_eq(kinds.length(), 36)
  for kind in kinds {
    assert_true(op_is_removable(@ssa.V128Cmp(kind, t_v(0), t_v(1), t_v(2))))
  }

  // rebuild_kind は a と b を置換写像で解決し、kind と入出力の形は保つ。
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [],
    @ssa.Yield([]),
  )
  let ctx = RuleCtx::new(f)
  ctx.substitute(t_v(0), t_v(1))
  let rebuilt = ctx.rebuild_kind(cmp)
  match rebuilt {
    @ssa.V128Cmp(kind, a, b, out) => {
      assert_eq(kind, @ssa.I8x16LtS)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4c-rebuild-cmp: expected V128Cmp")
  }
}

///|
/// 未使用の S4c 演算（整数比較）は pure なので DCE で削除され、依存方向
/// （cmp → cmp の入力）も `op_inputs` 経由で連鎖削除される。
test "simd s4c pass: unused integer compares are removed by DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.V128Cmp(@ssa.I8x16LtS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.V128Cmp(@ssa.I16x8Eq, t_v(2), t_v(1), t_v(3))),
      t_op(2, @ssa.V128Cmp(@ssa.I64x2GeS, t_v(0), t_v(1), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 0)
  assert_eq(t_error_codes(out), "")
}

///|
/// 使用中の S4c 演算は DCE で残る（整数比較の入力使用が `op_inputs` に
/// 計上され、seed しても使用回数 > 0 で削除されない）。
test "simd s4c pass: used integer compares survive DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.V128Cmp(@ssa.I8x16LtS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.V128Cmp(@ssa.I64x2Eq, t_v(2), t_v(1), t_v(3))),
      t_op(2, @ssa.V128Cmp(@ssa.I32x4Ne, t_v(0), t_v(1), t_v(4))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v3 は Yield が使う。v2 は v3 の入力、v4 は未使用なので削除。
  ctx.seed(t_v(2))
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 2)
  assert_eq(t_error_codes(out), "")
  assert_true(t_dump(out).contains("v2 = i8x16.lt_s v0, v1 : v128"))
  assert_true(t_dump(out).contains("v3 = i64x2.eq v2, v1 : v128"))
}

///|
/// S4f の 33 kind（narrow 4 / extend 12 / extmul 12 / extadd_pairwise 4 /
/// dot 1）の代表。全 kind が pure で removable であることは各ループで固定する。
fn simd_s4f_pass_narrows() -> Array[@ssa.V128NarrowKind] {
  [@ssa.I8x16I16x8S, @ssa.I8x16I16x8U, @ssa.I16x8I32x4S, @ssa.I16x8I32x4U]
}

///|
fn simd_s4f_pass_extends() -> Array[@ssa.V128ExtendKind] {
  [
    @ssa.I16x8LowI8x16S,
    @ssa.I16x8HighI8x16S,
    @ssa.I16x8LowI8x16U,
    @ssa.I16x8HighI8x16U,
    @ssa.I32x4LowI16x8S,
    @ssa.I32x4HighI16x8S,
    @ssa.I32x4LowI16x8U,
    @ssa.I32x4HighI16x8U,
    @ssa.I64x2LowI32x4S,
    @ssa.I64x2HighI32x4S,
    @ssa.I64x2LowI32x4U,
    @ssa.I64x2HighI32x4U,
  ]
}

///|
fn simd_s4f_pass_extmuls() -> Array[@ssa.V128ExtMulKind] {
  [
    @ssa.I16x8LowI8x16S,
    @ssa.I16x8HighI8x16S,
    @ssa.I16x8LowI8x16U,
    @ssa.I16x8HighI8x16U,
    @ssa.I32x4LowI16x8S,
    @ssa.I32x4HighI16x8S,
    @ssa.I32x4LowI16x8U,
    @ssa.I32x4HighI16x8U,
    @ssa.I64x2LowI32x4S,
    @ssa.I64x2HighI32x4S,
    @ssa.I64x2LowI32x4U,
    @ssa.I64x2HighI32x4U,
  ]
}

///|
fn simd_s4f_pass_extadds() -> Array[@ssa.V128ExtAddKind] {
  [@ssa.I16x8I8x16S, @ssa.I16x8I8x16U, @ssa.I32x4I16x8S, @ssa.I32x4I16x8U]
}

///|
test "simd s4f pass: op_output/op_inputs/op_is_removable/rebuild_kind cover new ops" {
  // narrow: 2 入力（a, b）-> 出力 1。
  let narrow = @ssa.V128Narrow(@ssa.I8x16I16x8S, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(narrow), Some(t_v(3)))
  let narrow_inputs = op_inputs(narrow)
  assert_eq(narrow_inputs.length(), 2)
  assert_eq(narrow_inputs[0].index, 0)
  assert_eq(narrow_inputs[1].index, 1)
  assert_true(op_is_removable(narrow))

  // extend: 1 入力（v）-> 出力 1。
  let ext_op = @ssa.V128Extend(@ssa.I16x8HighI8x16U, t_v(0), t_v(2))
  assert_eq(op_output(ext_op), Some(t_v(2)))
  let ext_inputs = op_inputs(ext_op)
  assert_eq(ext_inputs.length(), 1)
  assert_eq(ext_inputs[0].index, 0)
  assert_true(op_is_removable(ext_op))

  // extmul: 2 入力（a, b）-> 出力 1。
  let extmul = @ssa.V128ExtMul(@ssa.I64x2LowI32x4S, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(extmul), Some(t_v(3)))
  let extmul_inputs = op_inputs(extmul)
  assert_eq(extmul_inputs.length(), 2)
  assert_eq(extmul_inputs[0].index, 0)
  assert_eq(extmul_inputs[1].index, 1)
  assert_true(op_is_removable(extmul))

  // extadd_pairwise: 1 入力（v）-> 出力 1。
  let extadd = @ssa.V128ExtAddPairwise(@ssa.I32x4I16x8U, t_v(0), t_v(2))
  assert_eq(op_output(extadd), Some(t_v(2)))
  let extadd_inputs = op_inputs(extadd)
  assert_eq(extadd_inputs.length(), 1)
  assert_eq(extadd_inputs[0].index, 0)
  assert_true(op_is_removable(extadd))

  // dot: 2 入力（a, b）-> 出力 1。
  let dot = @ssa.V128Dot(t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(dot), Some(t_v(3)))
  let dot_inputs = op_inputs(dot)
  assert_eq(dot_inputs.length(), 2)
  assert_eq(dot_inputs[0].index, 0)
  assert_eq(dot_inputs[1].index, 1)
  assert_true(op_is_removable(dot))

  // 33 kind / 命令すべて pure なので removable。
  let narrows = simd_s4f_pass_narrows()
  let ext_kinds = simd_s4f_pass_extends()
  let extmuls = simd_s4f_pass_extmuls()
  let extadds = simd_s4f_pass_extadds()
  assert_eq(
    narrows.length() +
    ext_kinds.length() +
    extmuls.length() +
    extadds.length() +
    1,
    33,
  )
  for kind in narrows {
    assert_true(op_is_removable(@ssa.V128Narrow(kind, t_v(0), t_v(1), t_v(2))))
  }
  for kind in ext_kinds {
    assert_true(op_is_removable(@ssa.V128Extend(kind, t_v(0), t_v(2))))
  }
  for kind in extmuls {
    assert_true(op_is_removable(@ssa.V128ExtMul(kind, t_v(0), t_v(1), t_v(2))))
  }
  for kind in extadds {
    assert_true(op_is_removable(@ssa.V128ExtAddPairwise(kind, t_v(0), t_v(2))))
  }
  assert_true(op_is_removable(@ssa.V128Dot(t_v(0), t_v(1), t_v(2))))

  // rebuild_kind は入力を置換写像で解決し、kind と入出力の形は保つ。
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [],
    @ssa.Yield([]),
  )
  let ctx = RuleCtx::new(f)
  ctx.substitute(t_v(0), t_v(1))
  match ctx.rebuild_kind(narrow) {
    @ssa.V128Narrow(kind, a, b, out) => {
      assert_eq(kind, @ssa.I8x16I16x8S)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4f-rebuild-narrow: expected V128Narrow")
  }
  match ctx.rebuild_kind(ext_op) {
    @ssa.V128Extend(kind, v, out) => {
      assert_eq(kind, @ssa.I16x8HighI8x16U)
      assert_eq(v.index, 1)
      assert_eq(out.index, 2)
    }
    _ => abort("simd-s4f-rebuild-extend: expected V128Extend")
  }
  match ctx.rebuild_kind(extmul) {
    @ssa.V128ExtMul(kind, a, b, out) => {
      assert_eq(kind, @ssa.I64x2LowI32x4S)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4f-rebuild-extmul: expected V128ExtMul")
  }
  match ctx.rebuild_kind(extadd) {
    @ssa.V128ExtAddPairwise(kind, v, out) => {
      assert_eq(kind, @ssa.I32x4I16x8U)
      assert_eq(v.index, 1)
      assert_eq(out.index, 2)
    }
    _ => abort("simd-s4f-rebuild-extadd: expected V128ExtAddPairwise")
  }
  match ctx.rebuild_kind(dot) {
    @ssa.V128Dot(a, b, out) => {
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s4f-rebuild-dot: expected V128Dot")
  }
}

///|
/// 未使用の S4f 演算は pure なので DCE で削除され、依存方向（narrow →
/// extend / extmul の入力）も `op_inputs` 経由で連鎖削除される。
test "simd s4f pass: unused narrow/extend/extmul/extadd/dot are removed by DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      t_op(0, @ssa.V128Narrow(@ssa.I8x16I16x8S, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.V128Extend(@ssa.I16x8LowI8x16S, t_v(2), t_v(3))),
      t_op(2, @ssa.V128ExtMul(@ssa.I32x4LowI16x8S, t_v(2), t_v(1), t_v(4))),
      t_op(3, @ssa.V128ExtAddPairwise(@ssa.I16x8I8x16U, t_v(0), t_v(5))),
      t_op(4, @ssa.V128Dot(t_v(0), t_v(1), t_v(6))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  ctx.seed(t_v(5))
  ctx.seed(t_v(6))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 0)
  assert_eq(t_error_codes(out), "")
}

///|
/// 使用中の S4f 演算は DCE で残る（narrow → extend の入力使用が `op_inputs`
/// に計上され、seed しても使用回数 > 0 で削除されない）。
test "simd s4f pass: used narrow/extend survive DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      t_op(0, @ssa.V128Narrow(@ssa.I8x16I16x8U, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.V128Extend(@ssa.I16x8HighI8x16U, t_v(2), t_v(3))),
      t_op(2, @ssa.V128Dot(t_v(0), t_v(1), t_v(4))),
      t_op(3, @ssa.V128ExtMul(@ssa.I64x2HighI32x4U, t_v(2), t_v(1), t_v(5))),
      t_op(4, @ssa.V128ExtAddPairwise(@ssa.I32x4I16x8S, t_v(0), t_v(6))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v3 は Yield が使う。v2 は v3 の入力、v4/v5/v6 は未使用なので削除。
  ctx.seed(t_v(2))
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  ctx.seed(t_v(5))
  ctx.seed(t_v(6))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 2)
  assert_eq(t_error_codes(out), "")
  assert_true(t_dump(out).contains("v2 = i8x16.narrow_i16x8_u v0, v1 : v128"))
  assert_true(t_dump(out).contains("v3 = i16x8.extend_high_i8x16_u v2 : v128"))
}

// ---------------------------------------------------------------------------
// S5b: f32x4 / f64x2 浮動小数点比較・変換 22 命令。
// ---------------------------------------------------------------------------

///|
/// S5b の比較演算子 6 種（eq/ne/lt/gt/le/ge）。
fn simd_s5b_pass_cmp_ops() -> Array[@ssa.FloatCmpOp] {
  [@ssa.Eq, @ssa.Ne, @ssa.Lt, @ssa.Gt, @ssa.Le, @ssa.Ge]
}

///|
/// S5b の変換 10 種。
fn simd_s5b_pass_convert_kinds() -> Array[@ssa.V128ConvertKind] {
  [
    @ssa.F32x4DemoteF64x2Zero,
    @ssa.F64x2PromoteLowF32x4,
    @ssa.I32x4TruncSatF32x4S,
    @ssa.I32x4TruncSatF32x4U,
    @ssa.F32x4ConvertI32x4S,
    @ssa.F32x4ConvertI32x4U,
    @ssa.I32x4TruncSatF64x2SZero,
    @ssa.I32x4TruncSatF64x2UZero,
    @ssa.F64x2ConvertLowI32x4S,
    @ssa.F64x2ConvertLowI32x4U,
  ]
}

///|
test "simd s5b pass: op_output/op_inputs/op_is_removable/rebuild_kind cover new ops" {
  // 比較: 2 入力（a, b）-> 出力 1（v128 マスク）。
  let cmp32 = @ssa.F32x4Cmp(@ssa.Eq, t_v(0), t_v(1), t_v(3))
  assert_eq(op_output(cmp32), Some(t_v(3)))
  let in32 = op_inputs(cmp32)
  assert_eq(in32.length(), 2)
  assert_eq(in32[0].index, 0)
  assert_eq(in32[1].index, 1)
  assert_true(op_is_removable(cmp32))
  let cmp64 = @ssa.F64x2Cmp(@ssa.Ge, t_v(0), t_v(1), t_v(2))
  assert_eq(op_output(cmp64), Some(t_v(2)))
  let in64 = op_inputs(cmp64)
  assert_eq(in64.length(), 2)
  assert_eq(in64[0].index, 0)
  assert_eq(in64[1].index, 1)
  assert_true(op_is_removable(cmp64))
  // 変換: 1 入力（v）-> 出力 1（v128）。
  let conv = @ssa.V128Convert(@ssa.F32x4DemoteF64x2Zero, t_v(0), t_v(2))
  assert_eq(op_output(conv), Some(t_v(2)))
  let inconv = op_inputs(conv)
  assert_eq(inconv.length(), 1)
  assert_eq(inconv[0].index, 0)
  assert_true(op_is_removable(conv))

  // 全 22 命令（比較 12 + 変換 10）が pure で removable。
  for op in simd_s5b_pass_cmp_ops() {
    assert_true(op_is_removable(@ssa.F32x4Cmp(op, t_v(0), t_v(1), t_v(2))))
    assert_true(op_is_removable(@ssa.F64x2Cmp(op, t_v(0), t_v(1), t_v(2))))
  }
  for kind in simd_s5b_pass_convert_kinds() {
    assert_true(op_is_removable(@ssa.V128Convert(kind, t_v(0), t_v(1))))
  }

  // rebuild_kind は入力だけを置換写像で解決し、op/kind と入出力の形は保つ。
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [],
    @ssa.Yield([]),
  )
  let ctx = RuleCtx::new(f)
  ctx.substitute(t_v(0), t_v(1))
  match ctx.rebuild_kind(cmp32) {
    @ssa.F32x4Cmp(op, a, b, out) => {
      assert_eq(op, @ssa.Eq)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 3)
    }
    _ => abort("simd-s5b-rebuild-cmp32: expected F32x4Cmp")
  }
  match ctx.rebuild_kind(cmp64) {
    @ssa.F64x2Cmp(op, a, b, out) => {
      assert_eq(op, @ssa.Ge)
      assert_eq(a.index, 1)
      assert_eq(b.index, 1)
      assert_eq(out.index, 2)
    }
    _ => abort("simd-s5b-rebuild-cmp64: expected F64x2Cmp")
  }
  match ctx.rebuild_kind(conv) {
    @ssa.V128Convert(kind, v, out) => {
      assert_eq(kind, @ssa.F32x4DemoteF64x2Zero)
      assert_eq(v.index, 1)
      assert_eq(out.index, 2)
    }
    _ => abort("simd-s5b-rebuild-convert: expected V128Convert")
  }
}

///|
/// 未使用の S5b 演算は pure なので DCE で削除され、依存方向（convert →
/// compare の入力）も `op_inputs` 経由で連鎖削除される。
test "simd s5b pass: unused compare/convert ops are removed by DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.F32x4Cmp(@ssa.Lt, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.F64x2Cmp(@ssa.Le, t_v(0), t_v(1), t_v(3))),
      t_op(2, @ssa.V128Convert(@ssa.I32x4TruncSatF32x4S, t_v(2), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 0)
  assert_eq(t_error_codes(out), "")
}

///|
/// 使用中の S5b 演算は DCE で残る（convert → compare の入力使用が
/// `op_inputs` に計上され、seed しても使用回数 > 0 で削除されない）。
test "simd s5b pass: used compare/convert ops survive DCE" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.F32x4Cmp(@ssa.Lt, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.V128Convert(@ssa.F64x2PromoteLowF32x4, t_v(2), t_v(3))),
      t_op(2, @ssa.V128Convert(@ssa.I32x4TruncSatF32x4S, t_v(3), t_v(4))),
      t_op(3, @ssa.F64x2Cmp(@ssa.Le, t_v(0), t_v(1), t_v(5))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let ctx = RuleCtx::new(f)
  // v4 は Yield が使う。v2/v3 は連鎖の入力、v5 は未使用なので削除。
  ctx.seed(t_v(2))
  ctx.seed(t_v(3))
  ctx.seed(t_v(4))
  ctx.seed(t_v(5))
  let out = ctx.remove_dead(f)
  assert_eq(out.body.ops.length(), 3)
  assert_eq(t_error_codes(out), "")
  assert_true(t_dump(out).contains("v2 = f32x4.lt v0, v1 : v128"))
  assert_true(t_dump(out).contains("v3 = f64x2.promote_low_f32x4 v2 : v128"))
  assert_true(t_dump(out).contains("v4 = i32x4.trunc_sat_f32x4_s v3 : v128"))
  assert_false(t_dump(out).contains("f64x2.le"))
}

///|
/// S5b の比較・変換は NaN / 丸め / 飽和のため R01-R05 の簡約対象にしない。
/// どの規則を単独・全 ON で走らせても applied 0・rejected 0・IR 不変。
test "simd s5b pass: R01-R05 never rewrite float compare/convert ops" {
  let f = t_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.F32x4Cmp(@ssa.Eq, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.F64x2Cmp(@ssa.Ne, t_v(0), t_v(1), t_v(3))),
      t_op(2, @ssa.V128Convert(@ssa.F32x4ConvertI32x4U, t_v(2), t_v(4))),
    ],
    @ssa.Yield([t_v(2), t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  for rule in ["r01", "r02", "r03", "r04", "r05"] {
    let result = simplify(f, t_only(rule))
    assert_eq(t_applied_total(result), 0)
    // Phase 11: 15 キー化（expr を末尾に追加。単独規則の結果は不変）。
    assert_eq(
      t_applied_keys(result),
      "r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
    )
    assert_eq(t_rejected_total(result), 0)
    assert_eq(t_dump(result.func), before)
    assert_eq(t_error_codes(result.func), "")
  }
  let all = simplify(f, PassConfig::all())
  // Phase 9: 全パス ON でも IR は不変。CSE は float SIMD 3 op を NaN のため
  // 適用禁止（cse:float-nan）として記録し、範囲解析は v128 出力を対象外にする。
  // Phase 11: expr も同じ 3 op を `expr:float-nan` で不適用にする。
  assert_eq(t_applied_total(all), 0)
  assert_eq(t_rejected(all, "cse:float-nan"), 3)
  assert_eq(t_rejected(all, "expr:float-nan"), 3)
  assert_eq(t_rejected_total(all), 6)
  assert_eq(t_dump(all.func), before)
  assert_eq(t_error_codes(all.func), "")
}
