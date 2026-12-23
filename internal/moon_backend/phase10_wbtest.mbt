///|
/// Phase 10: lower のアドレス簡約 (addr)・境界検査除去 (bce)・LICM の
/// 生成コード golden と ON/OFF 差分・安全側不適用の whitebox テスト。

///|
fn p10_ma(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
fn p10_v(i : Int32) -> @ssa.ValueId {
  { index: i, }
}

///|
fn p10_op(pos : Int32, kind : @ssa.OpKind) -> @ssa.Op {
  { pos, kind, }
}

///|
fn p10_func(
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
fn p10_opts(
  addr : Bool,
  bce : Bool,
  licm : Bool,
  has_memory : Bool,
  mem_min_pages : Int32,
) -> LowerMemOpts {
  {
    enable_addr: addr,
    enable_bce: bce,
    enable_licm: licm,
    enable_expr: false,
    enable_demand_i64: false,
    direct_callees: Map([]),
    enable_store_sink: false,
    mem_shared: false,
    has_memory,
    mem_min_pages,
    fast_memory: false,
    loop_guarded: false,
    loop_factor: LoopFactor::One,
  }
}

///|
fn p10_lower(f : @ssa.Func, opts : LowerMemOpts) -> String {
  let (mf, _) = lower_func_with_opts("f_0", [], f, opts) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
  @moon_ast.print_func(mf)
}

///|
fn p10_lower_stats(f : @ssa.Func, opts : LowerMemOpts) -> LowerStats {
  let (_, stats) = lower_func_with_opts("f_0", [], f, opts) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
  stats
}

///|
fn p10_rejected_count(stats : LowerStats, key : String) -> Int32 {
  for pair in stats.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
/// パラメータ addr を offset 0 で i32.load する関数。
fn p10_load_param() -> @ssa.Func {
  p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, 0), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
}

///|
/// const addr 0 を offset 付きで i32.load する関数。
fn p10_load_const(offset : Int32) -> @ssa.Func {
  p10_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Const(@ssa.I32(0), p10_v(0))),
      p10_op(1, @ssa.Load(@ssa.I32Load, p10_ma(2, offset), p10_v(0), p10_v(1))),
    ],
    @ssa.Yield([p10_v(1)]),
  )
}

///|
test "phase10 lower: addr elides mem_addr for offset 0 checked load; OFF is unchanged" {
  let f = p10_load_param()
  let off = p10_lower(f, LowerMemOpts::none())
  assert_eq(off, lower_printed(f))
  assert_true(off.contains("rt.mem.load_i32(@rt.mem_addr(p_0, 0))"))
  let opts = p10_opts(true, false, false, true, 1)
  let on = p10_lower(f, opts)
  assert_eq(
    on, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = rt.mem.load_i32(p_0)\n  return v_1\n}\n",
  )
  let stats = p10_lower_stats(f, opts)
  assert_eq(stats.addr_applied, 1)
  assert_eq(stats.bce_applied, 0)
  // mem_min が不明な場合は param addr の省略を証明できないため従来どおり。
  let unknown = p10_lower(f, p10_opts(true, false, false, false, 0))
  assert_eq(unknown, off)
}

///|
test "phase10 lower: BCE removes check for const addr; OOB-prone addr keeps it" {
  let f = p10_load_const(0)
  let opts = p10_opts(true, true, false, true, 1)
  assert_eq(
    p10_lower(f, opts),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 0\n  let v_1 = rt.mem.load_i32_unchecked(v_0)\n  return v_1\n}\n",
  )
  let stats = p10_lower_stats(f, opts)
  assert_eq(stats.addr_applied, 1)
  assert_eq(stats.bce_applied, 1)
  // bce のみ（addr OFF）: unchecked だが mem_addr は残る。
  let bce_only = p10_lower(f, p10_opts(false, true, false, true, 1))
  assert_true(bce_only.contains("rt.mem.load_i32_unchecked(@rt.mem_addr("))
  // 事実のない param addr は BCE しない（checked のまま、addr は offset0 で省略）。
  let param = p10_load_param()
  let pr = p10_lower_stats(param, opts)
  assert_eq(pr.bce_applied, 0)
  assert_eq(p10_rejected_count(pr, "bce:not-provable"), 1)
  assert_true(p10_lower(param, opts).contains("rt.mem.load_i32(p_0)"))
}

///|
test "phase10 lower: constant offset folding and overflow boundary" {
  // const addr 0 + offset 4 は umax 0 なので addr + 4 に即値化できる。
  let f = p10_load_const(4)
  let addr_only = p10_lower(f, p10_opts(true, false, false, true, 1))
  assert_eq(
    addr_only, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 0\n  let v_1 = rt.mem.load_i32(v_0 + 4)\n  return v_1\n}\n",
  )
  let both = p10_lower(f, p10_opts(true, true, false, true, 1))
  assert_true(both.contains("rt.mem.load_i32_unchecked(v_0 + 4)"))
  // offset 0x7FFFFFF0 は checked の offset0 省略条件を満たすが、offset>0 の
  // 即値化は sum <= 0x7FFFFFF0 なので offset=0x7FFFFFF0 は addr=0 で境界成立。
  // ここでは param addr（umax 既知なし）で offset 0x7FFFFFF0 は即値化しない。
  let param = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [p10_op(0, @ssa.Load(@ssa.I32Load, p10_ma(2, -1), p10_v(0), p10_v(1)))],
    @ssa.Yield([p10_v(1)]),
  )
  let ps = p10_lower_stats(param, p10_opts(true, true, false, true, 1))
  assert_eq(ps.addr_applied, 0)
  assert_eq(ps.bce_applied, 0)
  assert_eq(p10_rejected_count(ps, "addr:unproven"), 1)
  assert_eq(p10_rejected_count(ps, "bce:not-provable"), 1)
  assert_true(
    p10_lower(param, p10_opts(true, true, false, true, 1)).contains(
      "@rt.mem_addr(p_0, -1)",
    ),
  )
}

///|
test "phase10 lower: v128 check_v128 and lane check_bytes elision; OFF identical" {
  let vf = p10_func(
    [],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [
      p10_op(0, @ssa.Const(@ssa.I32(0), p10_v(0))),
      p10_op(1, @ssa.Load(@ssa.V128Load, p10_ma(4, 0), p10_v(0), p10_v(1))),
    ],
    @ssa.Yield([p10_v(1)]),
  )
  let addr_only = p10_lower(vf, p10_opts(true, false, false, true, 1))
  assert_true(
    addr_only.contains("@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(v_0))"),
  )
  let both = p10_lower(vf, p10_opts(true, true, false, true, 1))
  assert_true(both.contains("@simd.v128_load(_w2m_mem_data, v_0)"))
  assert_false(both.contains("check_v128"))
  let fs = p10_lower_stats(vf, p10_opts(true, true, false, true, 1))
  assert_eq(fs.addr_applied, 1)
  assert_eq(fs.bce_applied, 1)

  // lane load（幅 1）: check_bytes が省略される。
  let lf = p10_func(
    [],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [
      p10_op(0, @ssa.Const(@ssa.I32(0), p10_v(0))),
      p10_op(1, @ssa.Const(@ssa.V128(0L, 0L), p10_v(1))),
      p10_op(
        2,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          p10_ma(0, 0),
          0,
          p10_v(0),
          p10_v(1),
          p10_v(2),
        ),
      ),
    ],
    @ssa.Yield([p10_v(2)]),
  )
  let laddr = p10_lower(lf, p10_opts(true, false, false, true, 1))
  assert_true(laddr.contains("rt.mem.check_bytes(v_0, 1)"))
  let lboth = p10_lower(lf, p10_opts(true, true, false, true, 1))
  assert_true(
    lboth.contains("@simd.v128_load8_lane(_w2m_mem_data, v_0, v_1, 0)"),
  )
  assert_false(lboth.contains("check_bytes"))
}

///|
test "phase10 lower: atomic and OOB-trap candidates keep mem_addr and checks" {
  let af = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      p10_op(
        0,
        @ssa.AtomicLoad(@ssa.AtomicI32, p10_ma(2, 0), p10_v(0), p10_v(1)),
      ),
    ],
    @ssa.Yield([p10_v(1)]),
  )
  let onf = p10_lower(af, p10_opts(true, true, false, true, 1))
  assert_true(onf.contains("rt.mem.atomic_load_i32(@rt.mem_addr(p_0, 0))"))
  let ast = p10_lower_stats(af, p10_opts(true, true, false, true, 1))
  assert_eq(ast.addr_applied, 0)
  assert_eq(ast.bce_applied, 0)
  assert_eq(p10_rejected_count(ast, "addr:atomic"), 1)
  assert_eq(p10_rejected_count(ast, "bce:atomic"), 1)

  // store の評価順（addr → val）と trap 語彙は checked wrapper に残る。
  let sf = p10_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [p10_op(0, @ssa.Store(@ssa.I32Store, p10_ma(2, 0), p10_v(0), p10_v(1)))],
    @ssa.Yield([]),
  )
  assert_eq(
    p10_lower(sf, p10_opts(true, false, false, true, 1)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(p_0, p_1)\n  return\n}\n",
  )
  // BCE なし・addr OFF は従来と完全一致。
  assert_eq(
    p10_lower(sf, LowerMemOpts::none()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(@rt.mem_addr(p_0, 0), p_1)\n  return\n}\n",
  )
}

///|
/// LICM 用: ループ内で param p0 の加算（不変）を計算し mutable local に
/// 保存、p0 != 0 なら continue するループ。label は実際に使われる。
fn p10_loop_func() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [], [@ssa.I32], [1])
  b.loop_([], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.local_set(1)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  b.finish()
}

///|
test "phase10 lower: LICM hoists invariant add before while and skips it in body" {
  let f = p10_loop_func()
  let off = p10_lower(f, LowerMemOpts::none())
  let on = p10_lower(f, p10_opts(false, false, true, false, 0))
  assert_false(off == on)
  let stats = p10_lower_stats(f, p10_opts(false, false, true, false, 0))
  assert_eq(stats.licm_applied, 1)
  // OFF では while 本体に add がある。
  let off_while = off.find("while true").unwrap()
  let off_add = off.find(" + ").unwrap()
  assert_true(off_add > off_while)
  // ON では while の前に hoist され、本体には同じ加算が残らない。
  let on_while = on.find("while true").unwrap()
  let on_add = on.find(" + ").unwrap()
  assert_true(on_add < on_while)
  // ON の while 以降に加算が再出現しない。
  assert_false(on[on_while:].contains(" + "))
  // 対象がなければ LICM は no-op（OFF と同一）。
  let simple = p10_load_param()
  assert_eq(
    p10_lower(simple, LowerMemOpts::none()),
    p10_lower(p10_load_param(), p10_opts(false, false, true, false, 0)),
  )
}
