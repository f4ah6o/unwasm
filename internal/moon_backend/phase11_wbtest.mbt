///|
/// Phase 11: 式復元 (expr) の lower テスト。
/// 使用回数・コスト・深さ・副作用/trap・Region/loop/if・LICM 相互作用・240 文字
/// 非依存を生成コード（`@moon_ast.print_func`）と LowerStats で固定する。

///|
fn p11_v(i : Int32) -> @ssa.ValueId {
  { index: i, }
}

///|
fn p11_op(pos : Int32, kind : @ssa.OpKind) -> @ssa.Op {
  { pos, kind, }
}

///|
fn p11_func(
  params : Array[@ssa.SType],
  results : Array[@ssa.SType],
  values : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Func {
  {
    params,
    results,
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values,
    body: {
      label: None,
      params: [],
      param_values: [],
      results,
      value_param_count: 0,
      value_result_count: results.length(),
      ops,
      term,
    },
  }
}

///|
fn p11_opts(expr : Bool) -> LowerMemOpts {
  {
    enable_addr: false,
    enable_bce: false,
    enable_licm: false,
    enable_expr: expr,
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
}

///|
fn p11_opts_licm(expr : Bool, licm : Bool) -> LowerMemOpts {
  {
    enable_addr: false,
    enable_bce: false,
    enable_licm: licm,
    enable_expr: expr,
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
}

///|
fn p11_lower(f : @ssa.Func, opts : LowerMemOpts) -> String {
  let (mf, _) = lower_func_with_opts("f_0", [], f, opts) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
  @moon_ast.print_func(mf)
}

///|
fn p11_lower_stats(f : @ssa.Func, opts : LowerMemOpts) -> LowerStats {
  let (_, stats) = lower_func_with_opts("f_0", [], f, opts) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
  stats
}

///|
fn p11_rej(stats : LowerStats, key : String) -> Int32 {
  for pair in stats.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
fn p11_count(src : String, needle : String) -> Int32 {
  let mut count = 0
  let mut pos = 0
  let n = src.length()
  let m = needle.length()
  while pos + m <= n {
    if src[pos:pos + m] == needle {
      count = count + 1
      pos = pos + m
    } else {
      pos = pos + 1
    }
  }
  count
}

///|
/// Const 5 + p0 -> add -> mul p1。全値が単一使用の純粋式。
fn p11_chain_func() -> @ssa.Func {
  p11_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(0, @ssa.Const(@ssa.I32(5), p11_v(2))),
      p11_op(1, @ssa.Bin(@ssa.I32Add, p11_v(0), p11_v(2), p11_v(3))),
      p11_op(2, @ssa.Bin(@ssa.I32Mul, p11_v(3), p11_v(1), p11_v(4))),
    ],
    @ssa.Yield([p11_v(4)]),
  )
}

///|
/// v2 = p0 + p1 を v3 = v2 * v2 で 2 回使う。
fn p11_multi_use_func() -> @ssa.Func {
  p11_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(0, @ssa.Bin(@ssa.I32Add, p11_v(0), p11_v(1), p11_v(2))),
      p11_op(1, @ssa.Bin(@ssa.I32Mul, p11_v(2), p11_v(2), p11_v(3))),
    ],
    @ssa.Yield([p11_v(3)]),
  )
}

///|
/// 8 引数からなる二分木加算。ノード cost 上限で外側の 1 個だけ非インライン。
fn p11_wide_func() -> @ssa.Func {
  p11_func(
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      p11_op(0, @ssa.Bin(@ssa.I32Add, p11_v(0), p11_v(1), p11_v(8))),
      p11_op(1, @ssa.Bin(@ssa.I32Add, p11_v(2), p11_v(3), p11_v(9))),
      p11_op(2, @ssa.Bin(@ssa.I32Add, p11_v(4), p11_v(5), p11_v(10))),
      p11_op(3, @ssa.Bin(@ssa.I32Add, p11_v(6), p11_v(7), p11_v(11))),
      p11_op(4, @ssa.Bin(@ssa.I32Add, p11_v(8), p11_v(9), p11_v(12))),
      p11_op(5, @ssa.Bin(@ssa.I32Add, p11_v(10), p11_v(11), p11_v(13))),
      p11_op(6, @ssa.Bin(@ssa.I32Add, p11_v(12), p11_v(13), p11_v(14))),
    ],
    @ssa.Yield([p11_v(14)]),
  )
}

///|
/// unary 連鎖 4 段。深さ 5 の v4 だけ非インライン。
fn p11_deep_func() -> @ssa.Func {
  p11_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(0, @ssa.Un(@ssa.I32Extend8S, p11_v(0), p11_v(1))),
      p11_op(1, @ssa.Un(@ssa.I32Extend8S, p11_v(1), p11_v(2))),
      p11_op(2, @ssa.Un(@ssa.I32Extend8S, p11_v(2), p11_v(3))),
      p11_op(3, @ssa.Un(@ssa.I32Extend8S, p11_v(3), p11_v(4))),
    ],
    @ssa.Yield([p11_v(4)]),
  )
}

///|
test "phase11 lower: OFF golden is unchanged; ON inlines the single-use pure chain" {
  let f = p11_chain_func()
  let off_golden = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = 5\n  let v_3 = p_0 + v_2\n  let v_4 = v_3 * p_1\n  return v_4\n}\n"
  let on_golden = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  return (p_0 + 5) * p_1\n}\n"
  let off = p11_lower(f, p11_opts(false))
  assert_eq(off, off_golden)
  let off_stats = p11_lower_stats(f, p11_opts(false))
  assert_eq(off_stats.expr_applied, 0)
  assert_eq(off_stats.rejected.length(), 0)
  let on = p11_lower(f, p11_opts(true))
  assert_eq(on, on_golden)
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 3)
  assert_eq(stats.rejected.length(), 0)
  // 決定性。
  assert_eq(p11_lower(f, p11_opts(true)), on)
}

///|
test "phase11 lower: multi-use pure value keeps one let and is not duplicated" {
  let f = p11_multi_use_func()
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  let golden = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  return v_2 * v_2\n}\n"
  assert_eq(on, golden)
  // OFF は v_2 と v_3 の 2 個の let、ON は v_2 の 1 個だけ。
  assert_eq(p11_count(off, "let v_"), 2)
  assert_eq(p11_count(on, "let v_"), 1)
  // 加算式は 1 回だけ（重複評価なし）。
  assert_eq(p11_count(on, "p_0 + p_1"), 1)
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 1)
  assert_eq(p11_rej(stats, "expr:multi-use"), 1)
}

///|
test "phase11 lower: effectful/trapping values are never inlined (ON equals OFF)" {
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  // div: trap し得る。
  let fdiv = p11_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [p11_op(0, @ssa.Bin(@ssa.I32DivS, p11_v(0), p11_v(1), p11_v(2)))],
    @ssa.Yield([p11_v(2)]),
  )
  assert_eq(p11_lower(fdiv, p11_opts(true)), p11_lower(fdiv, p11_opts(false)))
  let sdiv = p11_lower_stats(fdiv, p11_opts(true))
  assert_eq(sdiv.expr_applied, 0)
  assert_eq(p11_rej(sdiv, "expr:trap"), 1)
  // load: メモリ読み取り + trap。
  let fload = p11_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [p11_op(0, @ssa.Load(@ssa.I32Load, ma, p11_v(0), p11_v(1)))],
    @ssa.Yield([p11_v(1)]),
  )
  assert_eq(p11_lower(fload, p11_opts(true)), p11_lower(fload, p11_opts(false)))
  let sload = p11_lower_stats(fload, p11_opts(true))
  assert_eq(sload.expr_applied, 0)
  assert_eq(p11_rej(sload, "expr:memory"), 1)
  // call: 副作用。
  let fcall = p11_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      p11_op(
        0,
        @ssa.Call(0, 0, 0, [@ssa.I32], [@ssa.I32], [p11_v(0)], [p11_v(1)]),
      ),
    ],
    @ssa.Yield([p11_v(1)]),
  )
  assert_eq(p11_lower(fcall, p11_opts(true)), p11_lower(fcall, p11_opts(false)))
  let scall = p11_lower_stats(fcall, p11_opts(true))
  assert_eq(scall.expr_applied, 0)
  assert_eq(p11_rej(scall, "expr:call"), 1)
  // 多値 call: 結果の数だけ数えない。
  let fmulti = p11_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(
        0,
        @ssa.Call(0, 0, 0, [@ssa.I32], [@ssa.I32, @ssa.I32], [p11_v(0)], [
          p11_v(1),
          p11_v(2),
        ]),
      ),
    ],
    @ssa.Yield([p11_v(1), p11_v(2)]),
  )
  assert_eq(
    p11_lower(fmulti, p11_opts(true)),
    p11_lower(fmulti, p11_opts(false)),
  )
  let smulti = p11_lower_stats(fmulti, p11_opts(true))
  assert_eq(smulti.expr_applied, 0)
  assert_eq(p11_rej(smulti, "expr:call"), 1)
  // atomic: sync + trap + メモリ。
  let fatomic = p11_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [p11_op(0, @ssa.AtomicLoad(@ssa.AtomicI32, ma, p11_v(0), p11_v(1)))],
    @ssa.Yield([p11_v(1)]),
  )
  assert_eq(
    p11_lower(fatomic, p11_opts(true)),
    p11_lower(fatomic, p11_opts(false)),
  )
  let satomic = p11_lower_stats(fatomic, p11_opts(true))
  assert_eq(satomic.expr_applied, 0)
  assert_eq(p11_rej(satomic, "expr:atomic"), 1)
  // global.get: 読み取りは ambient 状態に依存。
  let fglob = p11_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [p11_op(0, @ssa.GlobalGet(0, @ssa.I32, p11_v(0)))],
    @ssa.Yield([p11_v(0)]),
  )
  assert_eq(p11_lower(fglob, p11_opts(true)), p11_lower(fglob, p11_opts(false)))
  let sglob = p11_lower_stats(fglob, p11_opts(true))
  assert_eq(sglob.expr_applied, 0)
  assert_eq(p11_rej(sglob, "expr:global"), 1)
}

///|
test "phase11 lower: store/load order is preserved and pure address/value arithmetic may inline" {
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  // v2 = const 1、v3 = p1 + v2 を store の値に使い、同じアドレスを load する。
  let h = p11_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(0, @ssa.Const(@ssa.I32(1), p11_v(2))),
      p11_op(1, @ssa.Bin(@ssa.I32Add, p11_v(1), p11_v(2), p11_v(3))),
      p11_op(2, @ssa.Store(@ssa.I32Store, ma, p11_v(0), p11_v(3))),
      p11_op(3, @ssa.Load(@ssa.I32Load, ma, p11_v(0), p11_v(4))),
    ],
    @ssa.Yield([p11_v(4)]),
  )
  let off = p11_lower(h, p11_opts(false))
  let on = p11_lower(h, p11_opts(true))
  // store は load より前（順序保存）。
  let store_at = on.find("store_i32").unwrap()
  let load_at = on.find("load_i32").unwrap()
  assert_true(store_at < load_at)
  // v2 (const 1) と v3 (add) は store 値へ展開され、let が減る。
  assert_false(on.contains("let v_2"))
  assert_false(on.contains("let v_3"))
  assert_true(on.contains("let v_4"))
  assert_eq(p11_count(on, "p_1 + 1"), 1)
  assert_true(on.length() < off.length())
  let stats = p11_lower_stats(h, p11_opts(true))
  assert_eq(stats.expr_applied, 2)
  assert_eq(p11_rej(stats, "expr:memory"), 1)
}

///|
/// `i64.store8/16` の値に式展開された i64 の Bin / Select が来ても、
/// `.to_int()` のレシーバが括弧で包まれた有効な MoonBit 式として生成される。
test "phase11 lower: i64 sub-width store parenthesizes inlined value before to_int" {
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  let h = p11_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p11_op(0, @ssa.Bin(@ssa.I64Add, p11_v(1), p11_v(2), p11_v(3))),
      p11_op(1, @ssa.Select(p11_v(0), p11_v(1), p11_v(2), p11_v(4))),
      p11_op(2, @ssa.Store(@ssa.I64Store8, ma, p11_v(0), p11_v(3))),
      p11_op(3, @ssa.Store(@ssa.I64Store16, ma, p11_v(0), p11_v(4))),
      p11_op(4, @ssa.Const(@ssa.I32(0), p11_v(5))),
    ],
    @ssa.Yield([p11_v(5)]),
  )
  let on = p11_lower(h, p11_opts(true))
  assert_false(on.contains("let v_3"))
  assert_false(on.contains("let v_4"))
  assert_true(on.contains("(p_1 + p_2).to_int()"))
  assert_true(on.contains("(if p_0 != 0 { p_1 } else { p_2 }).to_int()"))
  let stats = p11_lower_stats(h, p11_opts(true))
  assert_eq(stats.expr_applied, 3)
}

///|
test "phase11 lower: trapping op stays a let before later loads (not delayed or duplicated)" {
  let ma : @ssa.MemArg = { align: 2, offset: 0, }
  // v2 = p0 / p1（trap し得る）を v3 の load より前に置き、戻り値は v2。
  let f = p11_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p11_op(0, @ssa.Bin(@ssa.I32DivS, p11_v(0), p11_v(1), p11_v(2))),
      p11_op(1, @ssa.Load(@ssa.I32Load, ma, p11_v(0), p11_v(3))),
    ],
    @ssa.Yield([p11_v(2)]),
  )
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  assert_eq(on, off)
  let div_at = on.find("i32_div_s").unwrap()
  let load_at = on.find("load_i32").unwrap()
  assert_true(div_at < load_at)
  // 戻り値は v_2 のまま（div は let に残る）。
  assert_true(on.contains("let v_2 = @rt.i32_div_s"))
}

///|
test "phase11 lower: node cost limit keeps outer let; ON shrinks code and does not bloat" {
  let f = p11_wide_func()
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 6)
  assert_eq(p11_rej(stats, "expr:cost"), 1)
  assert_eq(p11_count(off, "let v_"), 7)
  assert_eq(p11_count(on, "let v_"), 1)
  assert_true(on.contains("let v_14 = "))
  // 内側 6 個は v14 の右辺へ展開され、v8..v13 の let は消える。
  for i in [8, 9, 10, 11, 12, 13] {
    assert_false(on.contains("let v_" + i.to_string() + " "))
  }
  // 展開後も OFF より小さい（let 削減が式の肥大を上回る）。
  assert_true(on.length() < off.length())
  // 演算子の優先順位どおりに左結合で描画され、外側の加算は let に残る。
  assert_true(
    on.contains(
      "let v_14 = p_0 + p_1 + (p_2 + p_3) + (p_4 + p_5 + (p_6 + p_7))",
    ),
  )
}

///|
test "phase11 lower: depth limit keeps the deep node as let" {
  let f = p11_deep_func()
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 3)
  assert_eq(p11_rej(stats, "expr:depth"), 1)
  assert_eq(p11_count(off, "let v_"), 4)
  assert_eq(p11_count(on, "let v_"), 1)
  assert_true(on.contains("let v_4 = "))
  assert_false(on.contains("let v_1 "))
  assert_true(on.length() < off.length())
}

///|
test "phase11 lower: over-240-char pure expression is still inlined (no string length heuristic)" {
  // v128.const 3 個 + v128.xor 2 個。式ノードは 5 個（cost 5 / depth 3）だが
  // 描画後の式は 240 文字を超える。文字数ではなくコストで判断することを固定する。
  let f = p11_func(
    [],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      p11_op(
        0,
        @ssa.Const(
          @ssa.V128(0x1111111122222222L, 0x3333333344444444L),
          p11_v(0),
        ),
      ),
      p11_op(
        1,
        @ssa.Const(
          @ssa.V128(0x5555555566666666L, 0x7777777788888888L),
          p11_v(1),
        ),
      ),
      p11_op(
        2,
        @ssa.Const(
          @ssa.V128(0x99999999AAAAAAAAL, 0xBBBBBBBBCCCCCCCCL),
          p11_v(2),
        ),
      ),
      p11_op(3, @ssa.Bin(@ssa.V128Xor, p11_v(0), p11_v(1), p11_v(3))),
      p11_op(4, @ssa.Bin(@ssa.V128Xor, p11_v(2), p11_v(3), p11_v(4))),
    ],
    @ssa.Yield([p11_v(4)]),
  )
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 5)
  assert_eq(stats.rejected.length(), 0)
  assert_eq(p11_count(off, "let v_"), 5)
  assert_eq(p11_count(on, "let v_"), 0)
  // 生成された return 式（本体）が 240 文字を超える。
  let body_start = on.find("return ").unwrap()
  assert_true(on.length() - body_start > 240)
  assert_eq(p11_count(on, "v128_xor"), 2)
  assert_true(off.contains("let v_4 = "))
}

///|
test "phase11 lower: Select is inlined into a consumer expression" {
  let f = p11_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [p11_op(0, @ssa.Select(p11_v(0), p11_v(1), p11_v(2), p11_v(3)))],
    @ssa.Yield([p11_v(3)]),
  )
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  assert_true(off.contains("let v_3 = if p_0 != 0 {"))
  assert_false(on.contains("let v_3"))
  assert_true(on.contains("if p_0 != 0 { p_1 } else { p_2 }"))
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 1)
}

///|
/// block 入口引数に親の純粋値 v? を渡す（cross-region）。
fn p11_block_entry_func() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.block([@ssa.I32], [@ssa.I32])
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
/// loop 入口引数に親の純粋値を通す（cross-region）。
fn p11_loop_entry_func() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.loop_([@ssa.I32], [@ssa.I32])
  b.end_loop()
  b.fallthrough()
  b.finish()
}

///|
/// if 入口引数に親の純粋値を通す（then/else の両方で使われる）。
fn p11_if_entry_func() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.local_get(1)
  b.if_([@ssa.I32], [@ssa.I32])
  b.else_()
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
/// ループ本体だけの純粋式（p0 + p0）を br_if の条件に使う関数。
/// 状態を持たないので値の使用は 1 回だけ。licm OFF ならループ内で展開、
/// licm ON なら hoist が優先される。
fn p11_loop_inner_func() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [], [])
  b.loop_([], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  b.finish()
}

///|
test "phase11 lower: pure parent values used in child regions are not inlined" {
  let fb = p11_block_entry_func()
  let offb = p11_lower(fb, p11_opts(false))
  let onb = p11_lower(fb, p11_opts(true))
  assert_eq(onb, offb)
  let sb = p11_lower_stats(fb, p11_opts(true))
  assert_eq(sb.expr_applied, 0)
  assert_eq(p11_rej(sb, "expr:cross-region"), 1)
  // loop 入口引数: parent の add は loop 外に let のまま残る。
  let fl = p11_loop_entry_func()
  let offl = p11_lower(fl, p11_opts(false))
  let onl = p11_lower(fl, p11_opts(true))
  assert_eq(onl, offl)
  let sl = p11_lower_stats(fl, p11_opts(true))
  assert_eq(sl.expr_applied, 0)
  assert_eq(p11_rej(sl, "expr:cross-region"), 1)
  // if 入口引数: then/else の両方で使われるため multi-use として拒否。
  let fi = p11_if_entry_func()
  let offi = p11_lower(fi, p11_opts(false))
  let oni = p11_lower(fi, p11_opts(true))
  assert_eq(oni, offi)
  let si = p11_lower_stats(fi, p11_opts(true))
  assert_eq(si.expr_applied, 0)
  assert_eq(p11_rej(si, "expr:multi-use"), 1)
}

///|
test "phase11 lower: pure op inside a loop inlines at its use site (not hoisted)" {
  let f = p11_loop_inner_func()
  let off = p11_lower(f, p11_opts(false))
  let on = p11_lower(f, p11_opts(true))
  assert_false(on == off)
  assert_true(on.contains("while true"))
  let while_at = on.find("while true").unwrap()
  // 加算式は while の内側に残り、外へ hoist されない。
  let add_at = on.find(" + ").unwrap()
  assert_true(add_at > while_at)
  assert_eq(p11_count(on, " + "), 1)
  assert_eq(p11_count(off, "let v_"), p11_count(on, "let v_") + 1)
  let stats = p11_lower_stats(f, p11_opts(true))
  assert_eq(stats.expr_applied, 1)
  assert_eq(stats.licm_applied, 0)
}

///|
test "phase11 lower: expr + licm leaves hoisted ops as lets (LICM takes precedence)" {
  let f = p11_loop_inner_func()
  let licm_only = p11_lower(f, p11_opts_licm(false, true))
  let both = p11_lower(f, p11_opts_licm(true, true))
  // expr は hoist 対象を展開しない（LICM 優先）。ループ末尾の br_if 反転は expr 側で適用される。
  assert_true(licm_only.contains("continue l0~"))
  assert_false(both.contains("continue l0~"))
  assert_true(both.contains("break l0~"))
  let while_at = both.find("while true").unwrap()
  let add_at = both.find(" + ").unwrap()
  assert_true(add_at < while_at)
  let stats = p11_lower_stats(f, p11_opts_licm(true, true))
  assert_eq(stats.licm_applied, 1)
  assert_eq(stats.expr_applied, 0)
  assert_eq(p11_rej(stats, "expr:licm-hoisted"), 1)
  // licm OFF なら同じ関数でも式中間式がインライン化される。
  let expr_only = p11_lower(f, p11_opts(true))
  assert_false(expr_only == both)
}

///|
test "phase11 lower: F64 Select inlined into F64Add is properly parenthesized" {
  let f = p11_func(
    [@ssa.I32, @ssa.F64, @ssa.F64],
    [@ssa.F64],
    [@ssa.I32, @ssa.F64, @ssa.F64, @ssa.F64, @ssa.F64],
    [
      p11_op(0, @ssa.Select(p11_v(0), p11_v(1), p11_v(2), p11_v(3))),
      p11_op(1, @ssa.Bin(@ssa.F64Add, p11_v(3), p11_v(1), p11_v(4))),
    ],
    @ssa.Yield([p11_v(4)]),
  )
  let on = p11_lower(f, p11_opts(true))
  assert_false(on.contains("let v_3"))
  assert_false(on.contains("let v_4"))
  assert_true(on.contains("return ((if p_0 != 0 { p_1 } else { p_2 }) + p_1)"))
}
