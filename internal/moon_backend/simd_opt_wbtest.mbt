///|
/// SIMD 性能改善パス（`simd_opt.mbt`）の whitebox テスト。
/// インライン境界検査・`mem_min_pages` による `< 0` ガード省略・`memory.grow` 後の
/// `_w2m_mem_len` 再読込・負 offset フォールバック・`@rt.b2i` 条件展開を検証する。

///|
test "simd_opt: inline SIMD bounds check hoists limit and elides check_v128" {
  // param addr で offset=0 の v128.load（mem_min_pages=1 -> 65536 >= 16 なので lim < 0 不要）。
  let vf = p10_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [p10_op(0, @ssa.Load(@ssa.V128Load, p10_ma(4, 0), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(on.contains("let _w2m_mem_len = rt.mem.byte_len"))
  assert_true(on.contains("let _w2m_mem_lim_16 = _w2m_mem_len - 16"))
  assert_true(
    on.contains(
      "if p_0.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint()",
    ),
  )
  assert_false(on.contains("_w2m_mem_lim_16 < 0"))
  assert_true(on.contains("@simd.v128_load(_w2m_mem_data, p_0)"))
  assert_false(on.contains("check_v128"))
  assert_false(on.contains("@rt.mem_addr"))

  // mem_min_pages=0 の場合は lim < 0 ガードを残す。
  let min0 = p10_lower(vf, p10_opts(true, true, false, true, 0))
  assert_true(min0.contains("if _w2m_mem_lim_16 < 0"))
  assert_true(min0.contains("@simd.v128_load(_w2m_mem_data, p_0)"))

  // offset=16 の場合は span=32 に統合され、`p_0 + 16` で直接アクセスする。
  let off16 = p10_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [p10_op(0, @ssa.Load(@ssa.V128Load, p10_ma(4, 16), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let on16 = p10_lower(off16, p10_opts(true, true, false, true, 1))
  assert_true(on16.contains("let _w2m_mem_lim_32 = _w2m_mem_len - 32"))
  assert_true(on16.contains("@simd.v128_load(_w2m_mem_data, p_0 + 16)"))
  assert_false(on16.contains("check_v128"))

  // 負の offset (-1) は安全側で従来の mem_addr + check_v128 にフォールバックする。
  let neg = p10_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [p10_op(0, @ssa.Load(@ssa.V128Load, p10_ma(4, -1), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let on_neg = p10_lower(neg, p10_opts(true, true, false, true, 1))
  assert_true(on_neg.contains("rt.mem.check_v128(@rt.mem_addr(p_0, -1))"))
  assert_false(on_neg.contains("_w2m_mem_len"))
}

///|
test "simd_opt: enable_expr emits IfOnly trap guard without else" {
  let vf = p10_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [p10_op(0, @ssa.Load(@ssa.V128Load, p10_ma(4, 0), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let opts : LowerMemOpts = {
    ..p10_opts(true, true, false, true, 1),
    enable_expr: true,
  }
  let on = p10_lower(vf, opts)
  assert_true(
    on.contains(
      "if p_0.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds memory access\")\n  }",
    ),
  )
  assert_false(on.contains("} else {"))
}

///|
test "simd_opt: inline SIMD bounds reloads _w2m_mem_len after memory.grow" {
  let gf = p10_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.V128],
    [
      p10_op(0, @ssa.Const(@ssa.I32(1), p10_v(1))),
      p10_op(1, @ssa.MemoryGrow(0, p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Load(@ssa.V128Load, p10_ma(4, 0), p10_v(0), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let out = p10_lower(gf, p10_opts(true, true, false, true, 1))
  assert_true(out.contains("mut _w2m_mem_len : Int = rt.mem.byte_len"))
  assert_true(out.contains("_w2m_mem_len = rt.mem.byte_len"))
  assert_true(out.contains("let _w2m_lim_0 = _w2m_mem_len - 16"))
  assert_true(out.contains("@simd.v128_load(_w2m_mem_data, p_0)"))
  assert_false(out.contains("check_v128"))
}

///|
test "simd_opt: enable_expr unwraps @rt.b2i in select condition" {
  let sf = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Cmp(@ssa.I32LtS, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Select(p10_v(2), p10_v(0), p10_v(1), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let off = p10_lower(sf, LowerMemOpts::none())
  assert_true(off.contains("if v_2 != 0"))
  let expr_opts : LowerMemOpts = {
    enable_addr: false,
    enable_bce: false,
    enable_licm: false,
    enable_expr: true,
    enable_demand_i64: false,
    direct_callees: Map([]),
    enable_store_sink: false,
    mem_shared: false,
    has_memory: false,
    mem_min_pages: 0,
    fast_memory: false,
    loop_guarded: false,
    loop_factor: LoopFactor::One,
  }
  let on = p10_lower(sf, expr_opts)
  assert_true(on.contains("if p_0 < p_1 { p_0 } else { p_1 }"))
  assert_false(on.contains("@rt.b2i"))
}

///|
test "simd_opt: loop scalar load/store hoists limit and preserves eval order" {
  let loop_body : @ssa.Region = {
    label: Some({ index: 0, }),
    params: [],
    param_values: [],
    results: [],
    value_param_count: 0,
    value_result_count: 0,
    ops: [
      p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(0), p10_v(1))),
      p10_op(1, @ssa.Const(@ssa.I32(1), p10_v(2))),
      p10_op(2, @ssa.Bin(@ssa.I32Add, p10_v(1), p10_v(2), p10_v(3))),
      p10_op(3, @ssa.Store(@ssa.I32Store, p10_ma(2, 0), p10_v(0), p10_v(3))),
    ],
    term: @ssa.Br({ index: 0, }, []),
  }
  let vf = p10_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [p10_op(4, @ssa.Loop([], loop_body, []))],
    @ssa.Yield([]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(on.contains("let _w2m_mem_len = rt.mem.byte_len"))
  assert_true(on.contains("let _w2m_mem_lim_4 = _w2m_mem_len - 4"))
  assert_true(on.contains("rt.mem.load_i32_unchecked("))
  assert_true(on.contains("rt.mem.store_i32_unchecked("))
  assert_false(on.contains("rt.mem.load_i32("))
  assert_false(on.contains("rt.mem.store_i32("))
  assert_false(on.contains("_w2m_mem_lim_4 < 0"))
}

///|
test "simd_opt: loop scalar bounds reloads limit after memory.grow" {
  let loop_body : @ssa.Region = {
    label: Some({ index: 0, }),
    params: [],
    param_values: [],
    results: [],
    value_param_count: 0,
    value_result_count: 0,
    ops: [
      p10_op(0, @ssa.Const(@ssa.I32(1), p10_v(1))),
      p10_op(1, @ssa.MemoryGrow(0, p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(0), p10_v(3))),
    ],
    term: @ssa.Br({ index: 0, }, []),
  }
  let vf = p10_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [p10_op(3, @ssa.Loop([], loop_body, []))],
    @ssa.Yield([]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(on.contains("mut _w2m_mem_len : Int = rt.mem.byte_len"))
  assert_true(on.contains("_w2m_mem_len = rt.mem.byte_len"))
  assert_true(on.contains("_w2m_mem_lim_4 = _w2m_mem_len - 4"))
  assert_true(on.contains("rt.mem.load_i32_unchecked("))
}

///|
test "simd_opt: function-wide scalar load/store hoists limit outside loops" {
  let vf = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, 8), p10_v(0), p10_v(1))),
      p10_op(1, @ssa.Const(@ssa.I32(1), p10_v(2))),
      p10_op(2, @ssa.Bin(@ssa.I32Add, p10_v(1), p10_v(2), p10_v(3))),
      p10_op(3, @ssa.Store(@ssa.I32Store, p10_ma(2, 8), p10_v(0), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(on.contains("let _w2m_mem_len = rt.mem.byte_len"))
  assert_true(on.contains("let _w2m_mem_lim_12 = _w2m_mem_len - 12"))
  assert_true(on.contains("rt.mem.load_i32_unchecked(p_0 + 8)"))
  assert_true(on.contains("rt.mem.store_i32_unchecked(p_0 + 8,"))
  assert_false(on.contains("@rt.mem_addr"))
  assert_false(on.contains("rt.mem.load_i32("))
  assert_false(on.contains("rt.mem.store_i32("))
}

///|
test "simd_opt: single non-loop scalar offset > 0 stays checked" {
  let vf = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, 8), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_false(on.contains("_w2m_mem_len"))
  assert_true(on.contains("rt.mem.load_i32("))
}

///|
test "simd_opt: basic-block span coalescing merges sequential loads on same base" {
  let vf = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, 4), p10_v(0), p10_v(1))),
      p10_op(1, @ssa.Load(@ssa.I32Load, p10_ma(2, 8), p10_v(0), p10_v(2))),
      p10_op(2, @ssa.Load(@ssa.I32Load, p10_ma(2, 12), p10_v(0), p10_v(3))),
      p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(1), p10_v(2), p10_v(4))),
      p10_op(4, @ssa.Bin(@ssa.I32Add, p10_v(4), p10_v(3), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(on.contains("let _w2m_mem_lim_16 = _w2m_mem_len - 16"))
  assert_true(on.contains("rt.mem.load_i32_unchecked(p_0 + 4)"))
  assert_true(on.contains("rt.mem.load_i32_unchecked(p_0 + 8)"))
  assert_true(on.contains("rt.mem.load_i32_unchecked(p_0 + 12)"))
  // Only a single bounds-check abort for the coalesced max span (16).
  assert_eq(p11_count(on, "wasm trap: out of bounds memory access"), 1)
}

///|
test "wave2: br_table emits grouped match when enable_expr is true" {
  let b1_label : @ssa.LabelId = { index: 1, }
  let b0_label : @ssa.LabelId = { index: 0, }
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [@ssa.I32],
    value_result_count: 1,
    ops: [
      p10_op(
        1,
        @ssa.Block(
          [],
          {
            label: Some(b0_label),
            params: [],
            param_values: [],
            value_param_count: 0,
            results: [],
            value_result_count: 0,
            ops: [
              p10_op(
                2,
                @ssa.Block(
                  [],
                  {
                    label: Some(b1_label),
                    params: [],
                    param_values: [],
                    value_param_count: 0,
                    results: [],
                    value_result_count: 0,
                    ops: [],
                    term: @ssa.BrTable(
                      p10_v(0),
                      [
                        @ssa.Label(b0_label),
                        @ssa.Label(b1_label),
                        @ssa.Label(b0_label),
                        @ssa.Label(b1_label),
                      ],
                      [],
                    ),
                  },
                  [],
                ),
              ),
            ],
            term: @ssa.Yield([]),
          },
          [],
        ),
      ),
      p10_op(3, @ssa.Const(@ssa.I32(42), p10_v(1))),
    ],
    term: @ssa.Return([p10_v(1)]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32, @ssa.I32],
    body,
  }
  let opts : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  let (mf, _) = lower_func_with_opts("br_table_match", [], f, opts)
  let rendered = @moon_ast.print_func(mf)
  assert_true(rendered.contains("match p_0 {"))
  assert_true(rendered.contains("0 | 2 => {"))
  assert_true(rendered.contains("_ => {"))
}

///|
test "phase26: br_table emits identical grouped match for enable_expr false and true with 16+ targets" {
  let b0_label : @ssa.LabelId = { index: 0, }
  let b1_label : @ssa.LabelId = { index: 1, }
  let b2_label : @ssa.LabelId = { index: 2, }
  // 18 targets total: [default=b0, 0..16 cycling b1/b2/b0]
  let targets : Array[@ssa.BranchTarget] = [@ssa.Label(b0_label)]
  for i = 0; i < 17; i = i + 1 {
    if i % 3 == 0 {
      targets.push(@ssa.Label(b1_label))
    } else if i % 3 == 1 {
      targets.push(@ssa.Label(b2_label))
    } else {
      targets.push(@ssa.Label(b0_label))
    }
  }
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [@ssa.I32],
    value_result_count: 1,
    ops: [
      p10_op(
        1,
        @ssa.Block(
          [],
          {
            label: Some(b0_label),
            params: [],
            param_values: [],
            value_param_count: 0,
            results: [],
            value_result_count: 0,
            ops: [
              p10_op(
                2,
                @ssa.Block(
                  [],
                  {
                    label: Some(b1_label),
                    params: [],
                    param_values: [],
                    value_param_count: 0,
                    results: [],
                    value_result_count: 0,
                    ops: [
                      p10_op(
                        3,
                        @ssa.Block(
                          [],
                          {
                            label: Some(b2_label),
                            params: [],
                            param_values: [],
                            value_param_count: 0,
                            results: [],
                            value_result_count: 0,
                            ops: [],
                            term: @ssa.BrTable(p10_v(0), targets, []),
                          },
                          [],
                        ),
                      ),
                    ],
                    term: @ssa.Yield([]),
                  },
                  [],
                ),
              ),
            ],
            term: @ssa.Yield([]),
          },
          [],
        ),
      ),
      p10_op(4, @ssa.Const(@ssa.I32(99), p10_v(1))),
    ],
    term: @ssa.Return([p10_v(1)]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32, @ssa.I32],
    body,
  }
  let (mf_off, _) = lower_func_with_opts(
    "br_table_16",
    [],
    f,
    LowerMemOpts::none(),
  )
  let (mf_on, _) = lower_func_with_opts("br_table_16", [], f, {
    ..LowerMemOpts::none(),
    enable_expr: true,
  })
  let rendered_off = @moon_ast.print_func(mf_off)
  let rendered_on = @moon_ast.print_func(mf_on)
  let match_block = "        match p_0 {\n          0 | 3 | 6 | 9 | 12 | 15 => {\n            break b1~\n          }\n          1 | 4 | 7 | 10 | 13 | 16 => {\n            break b2~\n          }\n          _ => {\n            break b0~\n          }\n        }"
  assert_true(rendered_off.contains(match_block))
  assert_true(rendered_on.contains(match_block))
  assert_false(rendered_off.contains("if p_0 !="))
  assert_false(rendered_on.contains("if p_0 !="))
}

///|
test "phase26: br_table with all targets equal to default skips match and keeps index evaluation" {
  let b0_label : @ssa.LabelId = { index: 0, }
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [@ssa.I32],
    value_result_count: 1,
    ops: [
      p10_op(
        1,
        @ssa.Block(
          [],
          {
            label: Some(b0_label),
            params: [],
            param_values: [],
            value_param_count: 0,
            results: [],
            value_result_count: 0,
            ops: [],
            term: @ssa.BrTable(
              p10_v(0),
              [@ssa.Label(b0_label), @ssa.Label(b0_label), @ssa.Label(b0_label)],
              [],
            ),
          },
          [],
        ),
      ),
      p10_op(2, @ssa.Const(@ssa.I32(7), p10_v(1))),
    ],
    term: @ssa.Return([p10_v(1)]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32, @ssa.I32],
    body,
  }
  let (mf, _) = lower_func_with_opts(
    "br_table_all_default",
    [],
    f,
    LowerMemOpts::none(),
  )
  let rendered = @moon_ast.print_func(mf)
  assert_false(rendered.contains("match "))
  assert_true(rendered.contains("if p_0 != 0"))
}

///|
test "wave2: simple value-returning if lowers directly to expression if without rs_ slot" {
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [@ssa.I32],
    value_result_count: 1,
    ops: [
      p10_op(
        1,
        @ssa.If(
          p10_v(0),
          [],
          {
            label: None,
            params: [],
            param_values: [],
            value_param_count: 0,
            results: [@ssa.I32],
            value_result_count: 1,
            ops: [],
            term: @ssa.Yield([p10_v(1)]),
          },
          {
            label: None,
            params: [],
            param_values: [],
            value_param_count: 0,
            results: [@ssa.I32],
            value_result_count: 1,
            ops: [],
            term: @ssa.Yield([p10_v(2)]),
          },
          [p10_v(3)],
        ),
      ),
    ],
    term: @ssa.Return([p10_v(3)]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32, @ssa.I32, @ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    body,
  }
  let opts : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  let (mf, _) = lower_func_with_opts("if_expr_direct", [], f, opts)
  let rendered = @moon_ast.print_func(mf)
  assert_false(rendered.contains("rs_"))
  assert_true(rendered.contains("if p_0 != 0 { p_1 } else { p_2 }"))
}

///|
test "wave2: loop-tail br_if inversion replaces continue+break with inverted break" {
  let loop_lbl : @ssa.LabelId = { index: 0, }
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [],
    value_result_count: 0,
    ops: [
      p10_op(
        1,
        @ssa.Loop(
          [p10_v(0)],
          {
            label: Some(loop_lbl),
            params: [@ssa.I32],
            param_values: [p10_v(1)],
            value_param_count: 0,
            results: [@ssa.I32],
            value_result_count: 0,
            ops: [
              p10_op(2, @ssa.Const(@ssa.I32(1), p10_v(2))),
              p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(1), p10_v(2), p10_v(3))),
              p10_op(4, @ssa.LocalSet(0, p10_v(3))),
              p10_op(5, @ssa.Const(@ssa.I32(10), p10_v(4))),
              p10_op(6, @ssa.Cmp(@ssa.I32LtS, p10_v(3), p10_v(4), p10_v(5))),
              p10_op(7, @ssa.BrIf(p10_v(5), @ssa.Label(loop_lbl), [p10_v(3)])),
            ],
            term: @ssa.Yield([p10_v(3)]),
          },
          [p10_v(6)],
        ),
      ),
    ],
    term: @ssa.Return([]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32],
    results: [],
    locals: [],
    mutable_locals: [0],
    local_inits: [],
    values: [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    body,
  }
  let opts : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  let (mf, _) = lower_func_with_opts("loop_invert", [], f, opts)
  let rendered = @moon_ast.print_func(mf)
  assert_false(rendered.contains("continue l0~"))
  assert_true(rendered.contains("break l0~"))
  assert_true(rendered.contains(">="))
  assert_false(rendered.contains("} else {"))
}

///|
test "wave2: counted-loop versioning emits unchecked fast loop with slow fallback" {
  let loop_lbl : @ssa.LabelId = { index: 0, }
  let body : @ssa.Region = {
    label: None,
    params: [],
    param_values: [],
    value_param_count: 0,
    results: [@ssa.I32],
    value_result_count: 1,
    ops: [
      p10_op(
        1,
        @ssa.Loop(
          [p10_v(0)],
          {
            label: Some(loop_lbl),
            params: [@ssa.I32],
            param_values: [p10_v(2)],
            value_param_count: 0,
            results: [@ssa.I32],
            value_result_count: 0,
            ops: [
              p10_op(
                2,
                @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(2), p10_v(3)),
              ),
              p10_op(3, @ssa.Const(@ssa.I32(4), p10_v(4))),
              p10_op(4, @ssa.Bin(@ssa.I32Add, p10_v(2), p10_v(4), p10_v(5))),
              p10_op(5, @ssa.LocalSet(0, p10_v(5))),
              p10_op(6, @ssa.Cmp(@ssa.I32LtU, p10_v(5), p10_v(1), p10_v(6))),
              p10_op(7, @ssa.BrIf(p10_v(6), @ssa.Label(loop_lbl), [p10_v(5)])),
            ],
            term: @ssa.Yield([p10_v(5)]),
          },
          [p10_v(7)],
        ),
      ),
    ],
    term: @ssa.Return([p10_v(7)]),
  }
  let f : @ssa.Func = {
    params: [@ssa.I32, @ssa.I32],
    results: [@ssa.I32],
    locals: [],
    mutable_locals: [0],
    local_inits: [],
    values: [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    body,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 1,
    enable_bce: true,
    enable_expr: true,
    loop_guarded: true,
    loop_factor: LoopFactor::Adaptive,
  }
  let (mf, _) = lower_func_with_opts("counted_bce", [], f, opts)
  let rendered = @moon_ast.print_func(mf)
  // Single loop transform: fast unchecked unrolled loop wrapped in `l0~: { ... }`
  // plus the original checked slow loop `l0~: while true { ... }`.
  assert_eq(p11_count(rendered, "l0~:"), 2)
  assert_eq(p11_count(rendered, "l0~: while true {"), 1)
  assert_true(rendered.contains("load_i32_unchecked(v_2)"))
  // Only the slow loop contains the per-iteration out-of-bounds trap.
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}

///|
test "simd_opt: enable_expr emits IfOnly, loop-tail inversion, Match br_table, and value-returning If" {
  let expr_opts : LowerMemOpts = {
    enable_addr: false,
    enable_bce: false,
    enable_licm: false,
    enable_expr: true,
    enable_demand_i64: false,
    direct_callees: Map([]),
    enable_store_sink: false,
    mem_shared: false,
    has_memory: false,
    mem_min_pages: 0,
    fast_memory: false,
    loop_guarded: false,
    loop_factor: LoopFactor::One,
  }
  // Loop-tail br_if inversion: `if p_0 < 10 { continue l0~ }; break l0~` -> `if p_0 >= 10 { break l0~ }`.
  let loop_body : @ssa.Region = {
    label: Some({ index: 0, }),
    params: [],
    param_values: [],
    results: [],
    value_param_count: 0,
    value_result_count: 0,
    ops: [
      p10_op(0, @ssa.Const(@ssa.I32(10), p10_v(1))),
      p10_op(1, @ssa.Cmp(@ssa.I32LtS, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.BrIf(p10_v(2), @ssa.Label({ index: 0, }), [])),
    ],
    term: @ssa.Yield([]),
  }
  let lf = p10_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [p10_op(3, @ssa.Loop([], loop_body, []))],
    @ssa.Yield([]),
  )
  let l_out = p10_lower(lf, expr_opts)
  assert_true(l_out.contains("if p_0 >= 10 {\n      break l0~\n    }"))
  assert_false(l_out.contains("continue l0~"))
  assert_false(l_out.contains("} else {"))

  // br_table Match with grouped arms.
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.block([], [@ssa.I32])
  b.const_i32(1)
  b.local_get(0)
  b.br_table([1, 0, 1, 0])
  b.end_block()
  b.end_block()
  b.fallthrough()
  let bf = b.finish()
  let b_out = p10_lower(bf, expr_opts)
  assert_true(b_out.contains("match p_0 {"))
  assert_true(b_out.contains("0 | 2 => {"))

  // Value-returning If expression avoids `let mut rs_`.
  let bi = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  bi.local_get(0)
  bi.if_([], [@ssa.I32])
  bi.const_i32(42)
  bi.else_()
  bi.const_i32(99)
  bi.end_if()
  bi.fallthrough()
  let if_f = bi.finish()
  let if_out = p10_lower(if_f, expr_opts)
  assert_true(if_out.contains("if p_0 != 0 { 42 } else { 99 }"))
  assert_false(if_out.contains("let mut rs_"))
}
