///|
/// Phase 19 Agent C: ループ BCE の versioning が実際の生成コードで
/// 検査除去と checked フォールバックを生むことの whitebox テスト。

///|
/// `block { loop { if i >=s/u bound { br block } ; acc += load(ptr + (i << k)) ;
/// i += step } }` を手組みする。値:
/// v0 = ptr, v1 = n, v2 = const 0（開始値）, v3 = const -4,
/// v4 = bound（aligned なら n & -4、でなければ n）、v5 = const shift,
/// v6 = const step, v7 = block param i, v8 = loop param i,
/// v9 = cmp, v10 = i << shift, v11 = ptr + v10, v12 = load,
/// v13 = i + step, v14 = loop out, v15 = block out。
fn lbcb_func(
  cmp_op : @ssa.CmpOp,
  aligned : Bool,
  step : Int32,
  shift : Int32,
  with_grow : Bool,
) -> @ssa.Func {
  let bound = if aligned { p10_v(4) } else { p10_v(1) }
  let loop_ops : Array[@ssa.Op] = [
    p10_op(12, @ssa.Cmp(cmp_op, p10_v(8), bound, p10_v(9))),
    p10_op(13, @ssa.BrIf(p10_v(9), @ssa.Label({ index: 1, }), [p10_v(8)])),
    p10_op(14, @ssa.Const(@ssa.I32(shift), p10_v(5))),
    p10_op(15, @ssa.Const(@ssa.I32(step), p10_v(6))),
    p10_op(16, @ssa.Bin(@ssa.I32Shl, p10_v(8), p10_v(5), p10_v(10))),
    p10_op(17, @ssa.Bin(@ssa.I32Add, p10_v(0), p10_v(10), p10_v(11))),
    p10_op(18, @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(11), p10_v(12))),
  ]
  if with_grow {
    loop_ops.push(p10_op(20, @ssa.MemoryGrow(0, p10_v(2), p10_v(16))))
  }
  loop_ops.push(
    p10_op(19, @ssa.Bin(@ssa.I32Add, p10_v(8), p10_v(6), p10_v(13))),
  )
  let loop_region : @ssa.Region = {
    label: Some({ index: 2, }),
    params: [@ssa.I32],
    param_values: [p10_v(8)],
    results: [@ssa.I32],
    value_param_count: 1,
    value_result_count: 1,
    ops: loop_ops,
    term: @ssa.Br({ index: 2, }, [p10_v(13)]),
  }
  let block_region : @ssa.Region = {
    label: Some({ index: 1, }),
    params: [@ssa.I32],
    param_values: [p10_v(7)],
    results: [@ssa.I32],
    value_param_count: 1,
    value_result_count: 1,
    ops: [p10_op(11, @ssa.Loop([p10_v(7)], loop_region, [p10_v(14)]))],
    term: @ssa.Yield([p10_v(14)]),
  }
  let top_ops : Array[@ssa.Op] = [p10_op(0, @ssa.Const(@ssa.I32(0), p10_v(2)))]
  if aligned {
    top_ops.push(p10_op(1, @ssa.Const(@ssa.I32(-4), p10_v(3))))
    top_ops.push(p10_op(2, @ssa.Bin(@ssa.I32And, p10_v(1), p10_v(3), p10_v(4))))
  }
  top_ops.push(p10_op(10, @ssa.Block([p10_v(2)], block_region, [p10_v(15)])))
  let values : Array[@ssa.SType] = []
  for _i = 0; _i < 17; _i = _i + 1 {
    values.push(@ssa.I32)
  }
  p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    values,
    top_ops,
    @ssa.Yield([p10_v(15)]),
  )
}

///|
fn lbcb_opts_loop_bce() -> LowerMemOpts {
  { ..p10_opts(false, false, false, true, 1), enable_loop_bce: true, }
}

///|
fn lbcb_count(hay : String, needle : String) -> Int32 {
  hay.split(needle).count() - 1
}

///|
test "loop-bce lower: OFF leaves generated code unchanged (no versioning)" {
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, false)
  let off = p10_lower(f, p10_opts(false, false, false, true, 1))
  assert_false(off.contains("_w2m_lbce_"))
  assert_eq(lbcb_count(off, "rt.mem.load_i32("), 1)
  assert_eq(lbcb_count(off, "rt.mem.load_i32_unchecked("), 0)
}

///|
test "loop-bce lower: ON emits trap-free guard with fast unchecked and slow checked loops" {
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, false)
  let on = p10_lower(f, lbcb_opts_loop_bce())
  // ガード変数と 2 版のループ。
  assert_true(on.contains("_w2m_lbce_11_"))
  assert_eq(lbcb_count(on, "while true"), 2)
  // fast 版は unchecked、slow 版は従来の checked wrapper。
  assert_eq(lbcb_count(on, "rt.mem.load_i32_unchecked("), 1)
  assert_eq(lbcb_count(on, "rt.mem.load_i32("), 1)
  // ガード自体は trap しない（loop-bce 単独では abort を生成しない）。
  assert_false(on.contains("abort("))
  // 最終反復値は (bound - 1) /u 4 * 4、上限は byte_len - 4。
  assert_true(on.contains("@rt.i32_div_u"))
  assert_true(on.contains("rt.mem.byte_len - 4"))
}

///|
test "loop-bce lower: unaligned signed bound is not versioned (wrap risk)" {
  let f = lbcb_func(@ssa.I32GeS, false, 4, 2, false)
  let on = p10_lower(f, lbcb_opts_loop_bce())
  let off = p10_lower(f, p10_opts(false, false, false, true, 1))
  assert_eq(on, off)
  assert_false(on.contains("_w2m_lbce_"))
}

///|
test "loop-bce lower: memory.grow in loop rejects versioning" {
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, true)
  let on = p10_lower(f, lbcb_opts_loop_bce())
  let off = p10_lower(f, p10_opts(false, false, false, true, 1))
  assert_eq(on, off)
  assert_false(on.contains("_w2m_lbce_"))
}

///|
test "loop-bce lower: shared memory rejects versioning" {
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, false)
  let shared : LowerMemOpts = { ..lbcb_opts_loop_bce(), mem_shared: true, }
  let on = p10_lower(f, shared)
  assert_false(on.contains("_w2m_lbce_"))
  assert_eq(lbcb_count(on, "rt.mem.load_i32("), 1)
}

///|
test "loop-bce lower: with bce on, fast loop has no inline check and slow keeps one (no double guard)" {
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, false)
  let both : LowerMemOpts = {
    ..p10_opts(false, true, false, true, 1),
    enable_loop_bce: true,
  }
  let on = p10_lower(f, both)
  assert_true(on.contains("_w2m_lbce_11_"))
  assert_eq(lbcb_count(on, "while true"), 2)
  // 既存 bce のループ内インライン検査（simd_opt の scalar_loop_bounds）は
  // slow 版にだけ現れる。fast 版は AccessUnchecked なので検査なし。
  assert_eq(lbcb_count(on, "wasm trap: out of bounds memory access"), 1)
  // fast 版の v128/スカラー load は unchecked で、slow 版も inline 検査後の
  // unchecked 呼び出し。検査は 1 箇所だけ（二重ガードなし）。
  assert_eq(lbcb_count(on, "rt.mem.load_i32_unchecked("), 2)
}

///|
test "loop-bce lower: zero-trip and tail handled by runtime guard, guard has no early abort" {
  // 反復が存在しない場合は exists=false → ok=1 → fast ループは条件で即抜ける。
  // 生成コード上で exists 判定が `if bound <= 0` を含むことを確認する。
  let f = lbcb_func(@ssa.I32GeS, true, 4, 2, false)
  let on = p10_lower(f, lbcb_opts_loop_bce())
  assert_true(on.contains("<= 0"))
}
