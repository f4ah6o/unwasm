///|
/// Phase 22 (P1-01): Exhaustive SSA plan validity regression suite.
///
/// Every test keeps the EXACT same SSA structure, Value IDs, op.pos, and
/// operation count while mutating a single opcode, signedness, SIMD op, type,
/// or immediate. It verifies that:
/// 1. `func_plan_fingerprint_128` changes,
/// 2. `plans.matches_func(mutated)` returns `false`, and
/// 3. Passing the pre-mutation `PrecomputedPlans` to `lower_func_with_opts_and_plans`
///    produces bit-for-bit identical generated MoonBit and `LowerStats` to a
///    fresh uncached `lower_func_with_opts`.

///|
fn p1_clone_func_with_ops(f : @ssa.Func, new_ops : Array[@ssa.Op]) -> @ssa.Func {
  {
    params: f.params.copy(),
    results: f.results.copy(),
    locals: f.locals.copy(),
    mutable_locals: f.mutable_locals.copy(),
    local_inits: f.local_inits.copy(),
    values: f.values.copy(),
    body: {
      label: f.body.label,
      params: f.body.params.copy(),
      param_values: f.body.param_values.copy(),
      results: f.body.results.copy(),
      value_param_count: f.body.value_param_count,
      value_result_count: f.body.value_result_count,
      ops: new_ops,
      term: f.body.term,
    },
  }
}

///|
fn p1_replace_first_bin(
  region : @ssa.Region,
  from_op : @ssa.BinOp,
  to_op : @ssa.BinOp,
) -> @ssa.Region {
  let new_ops : Array[@ssa.Op] = []
  let mut replaced = false
  for op in region.ops {
    if !replaced {
      match op.kind {
        @ssa.Bin(k, a, b, out) if k == from_op => {
          replaced = true
          new_ops.push({ pos: op.pos, kind: @ssa.Bin(to_op, a, b, out), })
          continue
        }
        @ssa.Loop(entry, inner, out) => {
          let inner2 = p1_replace_first_bin(inner, from_op, to_op)
          new_ops.push({ pos: op.pos, kind: @ssa.Loop(entry, inner2, out), })
          continue
        }
        @ssa.Block(entry, inner, out) => {
          let inner2 = p1_replace_first_bin(inner, from_op, to_op)
          new_ops.push({ pos: op.pos, kind: @ssa.Block(entry, inner2, out), })
          continue
        }
        _ => ()
      }
    }
    new_ops.push(op)
  }
  { ..region, ops: new_ops, }
}

///|
fn p1_assert_invalidated_and_matches_fresh(
  name : String,
  pnames : Array[String],
  orig : @ssa.Func,
  mutated : @ssa.Func,
  cfg : @ssa_pass.PassConfig,
  opts : LowerMemOpts,
) -> (LowerStats, LowerStats) raise Error {
  let (res_orig, plans_orig) = @ssa_pass.simplify_with_plans(orig, cfg)
  assert_true(plans_orig.matches_func(res_orig.func))

  let fp_orig = @ssa_pass.func_plan_fingerprint_128(res_orig.func)
  let fp_mut = @ssa_pass.func_plan_fingerprint_128(mutated)
  assert_true(fp_orig.0 != fp_mut.0 || fp_orig.1 != fp_mut.1)
  assert_eq(fp_orig.2, fp_mut.2) // same op_count
  assert_eq(fp_orig.3, fp_mut.3) // same value_count
  assert_false(plans_orig.matches_func(mutated))

  let (mf_cached, st_cached) = lower_func_with_opts_and_plans(
    name, pnames, mutated, opts, plans_orig,
  )
  let (mf_fresh, st_fresh) = lower_func_with_opts(name, pnames, mutated, opts)
  assert_eq(@moon_ast.print_func(mf_cached), @moon_ast.print_func(mf_fresh))
  assert_eq(st_cached.licm_applied, st_fresh.licm_applied)
  assert_eq(st_cached.expr_applied, st_fresh.expr_applied)
  assert_eq(st_cached.bce_applied, st_fresh.bce_applied)
  assert_eq(st_cached.addr_applied, st_fresh.addr_applied)
  assert_eq(st_cached.demand_i64_applied, st_fresh.demand_i64_applied)
  (st_cached, st_fresh)
}

///|
fn p1_build_loop_bin_func(binop : @ssa.BinOp) -> @ssa.Func raise Error {
  let b = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [2, 3],
  )
  b.loop_([], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(binop)
  b.local_get(3)
  b.bin(@ssa.I32Add)
  b.local_set(3)
  b.local_get(2)
  b.const_i32(1)
  b.bin(@ssa.I32Sub)
  b.local_tee(2)
  b.br_if(0)
  b.end_loop()
  b.local_get(3)
  b.fallthrough()
  b.finish()
}

///|
test "P1-01: i32.add -> i32.div_s invalidates LICM plan (trapping div_s must NOT be hoisted)" {
  let f_add = p1_build_loop_bin_func(@ssa.I32Add)
  let f_div = {
    ..f_add,
    body: p1_replace_first_bin(f_add.body, @ssa.I32Add, @ssa.I32DivS),
  }
  assert_eq(@ssa.verify(f_add).length(), 0)
  assert_eq(@ssa.verify(f_div).length(), 0)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_licm: true,
    enable_expr: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_licm: true,
    enable_expr: true,
  }
  // Confirm f_add itself hoists at least 1 op, while f_div hoists 0
  let (_, st_add) = lower_func_with_opts(
    "f_add",
    ["p_0", "p_1", "p_2"],
    f_add,
    opts,
  )
  assert_true(st_add.licm_applied > 0)

  let (st_cached, _) = p1_assert_invalidated_and_matches_fresh(
    "f_div",
    ["p_0", "p_1", "p_2"],
    f_add,
    f_div,
    cfg,
    opts,
  )
  assert_eq(st_cached.licm_applied, 0)
}

///|
test "P1-01: i32.mul -> i32.rem_s invalidates LICM plan (trapping rem_s must NOT be hoisted)" {
  let f_mul = p1_build_loop_bin_func(@ssa.I32Mul)
  let f_rem = {
    ..f_mul,
    body: p1_replace_first_bin(f_mul.body, @ssa.I32Mul, @ssa.I32RemS),
  }
  assert_eq(@ssa.verify(f_mul).length(), 0)
  assert_eq(@ssa.verify(f_rem).length(), 0)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_licm: true,
    enable_expr: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_licm: true,
    enable_expr: true,
  }
  let (_, st_mul) = lower_func_with_opts(
    "f_mul",
    ["p_0", "p_1", "p_2"],
    f_mul,
    opts,
  )
  assert_true(st_mul.licm_applied > 0)

  let (st_cached, _) = p1_assert_invalidated_and_matches_fresh(
    "f_rem",
    ["p_0", "p_1", "p_2"],
    f_mul,
    f_rem,
    cfg,
    opts,
  )
  assert_eq(st_cached.licm_applied, 0)
}

///|
test "P1-01: i32.load8_u -> i32.load at offset 65535 invalidates BCE MemoryPlan" {
  // For mem_min_pages = 1 (65536 bytes):
  // - i32.load8_u at addr=0, offset=65535 accesses [65535, 65536) -> in-bounds (BCE applied!)
  // - i32.load    at addr=0, offset=65535 accesses [65535, 65539) -> OOB (BCE MUST NOT apply!)
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.const_i32(0)
  ignore(b.load(@ssa.I32Load8U, { align: 0, offset: 65535, }))
  b.fallthrough()
  let f_load8 = b.finish()

  let ops_load32 : Array[@ssa.Op] = []
  for op in f_load8.body.ops {
    match op.kind {
      @ssa.Load(@ssa.I32Load8U, mem, addr, out) =>
        ops_load32.push({
          pos: op.pos,
          kind: @ssa.Load(@ssa.I32Load, mem, addr, out),
        })
      _ => ops_load32.push(op)
    }
  }
  let f_load32 = p1_clone_func_with_ops(f_load8, ops_load32)
  assert_eq(@ssa.verify(f_load8).length(), 0)
  assert_eq(@ssa.verify(f_load32).length(), 0)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let (_, st_8) = lower_func_with_opts("f_l8", [], f_load8, opts)
  assert_eq(st_8.bce_applied, 1)

  let (st_cached, _) = p1_assert_invalidated_and_matches_fresh(
    "f_l32",
    [],
    f_load8,
    f_load32,
    cfg,
    opts,
  )
  assert_eq(st_cached.bce_applied, 0)
}

///|
test "P1-01: i32.store8 -> i32.store at offset 65535 invalidates BCE MemoryPlan" {
  let b = @ssa.Builder::new([@ssa.I32], [], [])
  b.const_i32(0)
  b.local_get(0)
  b.store(@ssa.I32Store8, { align: 0, offset: 65535, })
  b.fallthrough()
  let f_store8 = b.finish()

  let ops_store32 : Array[@ssa.Op] = []
  for op in f_store8.body.ops {
    match op.kind {
      @ssa.Store(@ssa.I32Store8, mem, addr, val) =>
        ops_store32.push({
          pos: op.pos,
          kind: @ssa.Store(@ssa.I32Store, mem, addr, val),
        })
      _ => ops_store32.push(op)
    }
  }
  let f_store32 = p1_clone_func_with_ops(f_store8, ops_store32)
  assert_eq(@ssa.verify(f_store8).length(), 0)
  assert_eq(@ssa.verify(f_store32).length(), 0)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let (_, st_8) = lower_func_with_opts("f_s8", ["p_0"], f_store8, opts)
  assert_eq(st_8.bce_applied, 1)

  let (st_cached, _) = p1_assert_invalidated_and_matches_fresh(
    "f_s32",
    ["p_0"],
    f_store8,
    f_store32,
    cfg,
    opts,
  )
  assert_eq(st_cached.bce_applied, 0)
}

///|
test "P1-01: signed -> unsigned (Cmp i32.lt_s -> i32.lt_u and Bin i32.shr_s -> i32.shr_u) invalidates plans" {
  // Cmp signed -> unsigned
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(1)
  b.cmp(@ssa.I32LtS)
  b.fallthrough()
  let f_lts = b.finish()

  let ops_ltu : Array[@ssa.Op] = []
  for op in f_lts.body.ops {
    match op.kind {
      @ssa.Cmp(@ssa.I32LtS, x, y, out) =>
        ops_ltu.push({ pos: op.pos, kind: @ssa.Cmp(@ssa.I32LtU, x, y, out), })
      _ => ops_ltu.push(op)
    }
  }
  let f_ltu = p1_clone_func_with_ops(f_lts, ops_ltu)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_expr: true,
  }
  let opts : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_cmp",
      ["p_0", "p_1"],
      f_lts,
      f_ltu,
      cfg,
      opts,
    ),
  )

  // Bin signed -> unsigned
  let f_shrs = p1_build_loop_bin_func(@ssa.I32ShrS)
  let f_shru = {
    ..f_shrs,
    body: p1_replace_first_bin(f_shrs.body, @ssa.I32ShrS, @ssa.I32ShrU),
  }
  let cfg_l : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_licm: true,
    enable_expr: true,
  }
  let opts_l : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_licm: true,
    enable_expr: true,
  }
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_shr",
      ["p_0", "p_1", "p_2"],
      f_shrs,
      f_shru,
      cfg_l,
      opts_l,
    ),
  )
}

///|
test "P1-01: SIMD operation change (f32x4.add -> f32x4.mul, f32x4.extract_lane 0 -> 1) invalidates plans" {
  let b = @ssa.Builder::new([@ssa.V128, @ssa.V128], [@ssa.F32], [])
  b.local_get(0)
  b.local_get(1)
  b.v128_f32x4_bin(@ssa.F32BinOp::Add)
  b.v128_f32x4_extract_lane(0)
  b.fallthrough()
  let f_add = b.finish()

  let ops_mul : Array[@ssa.Op] = []
  let ops_lane1 : Array[@ssa.Op] = []
  for op in f_add.body.ops {
    match op.kind {
      @ssa.F32x4Bin(@ssa.F32BinOp::Add, x, y, out) => {
        ops_mul.push({
          pos: op.pos,
          kind: @ssa.F32x4Bin(@ssa.F32BinOp::Mul, x, y, out),
        })
        ops_lane1.push(op)
      }
      @ssa.F32x4ExtractLane(0, v, out) => {
        ops_mul.push(op)
        ops_lane1.push({ pos: op.pos, kind: @ssa.F32x4ExtractLane(1, v, out), })
      }
      _ => {
        ops_mul.push(op)
        ops_lane1.push(op)
      }
    }
  }
  let f_mul = p1_clone_func_with_ops(f_add, ops_mul)
  let f_lane1 = p1_clone_func_with_ops(f_add, ops_lane1)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_expr: true,
  }
  let opts : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_simd_mul",
      ["p_0", "p_1"],
      f_add,
      f_mul,
      cfg,
      opts,
    ),
  )
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_simd_lane1",
      ["p_0", "p_1"],
      f_add,
      f_lane1,
      cfg,
      opts,
    ),
  )
}

///|
test "P1-01: type-only change (values/params/locals SType) invalidates plans" {
  // Same structure & Value IDs, but parameter/result/value type changed from I32 to I64.
  let b1 = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b1.local_get(0)
  b1.fallthrough()
  let f_i32 = b1.finish()

  let b2 = @ssa.Builder::new([@ssa.I64], [@ssa.I64], [])
  b2.local_get(0)
  b2.fallthrough()
  let f_i64 = b2.finish()

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_expr: true,
    enable_demand_i64: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_expr: true,
    enable_demand_i64: true,
  }
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_ty",
      ["p_0"],
      f_i32,
      f_i64,
      cfg,
      opts,
    ),
  )
}

///|
test "P1-01: immediate-only change (MemArg offset 0 -> 65536 and Const 1 -> 2) invalidates plans" {
  // MemArg offset change: offset 0 is in-bounds for 1 page (BCE=1), offset 65536 is OOB (BCE=0)
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.const_i32(0)
  ignore(b.load(@ssa.I32Load, { align: 2, offset: 0, }))
  b.fallthrough()
  let f_off0 = b.finish()

  let ops_off64k : Array[@ssa.Op] = []
  for op in f_off0.body.ops {
    match op.kind {
      @ssa.Load(lk, _, addr, out) =>
        ops_off64k.push({
          pos: op.pos,
          kind: @ssa.Load(lk, { align: 2, offset: 65536, }, addr, out),
        })
      _ => ops_off64k.push(op)
    }
  }
  let f_off64k = p1_clone_func_with_ops(f_off0, ops_off64k)

  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let (_, st_0) = lower_func_with_opts("f_off0", [], f_off0, opts)
  assert_eq(st_0.bce_applied, 1)

  let (st_cached, _) = p1_assert_invalidated_and_matches_fresh(
    "f_off64k",
    [],
    f_off0,
    f_off64k,
    cfg,
    opts,
  )
  assert_eq(st_cached.bce_applied, 0)

  // Const immediate change: const 1 -> const 2
  let bc = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  bc.local_get(0)
  bc.const_i32(1)
  bc.bin(@ssa.I32Add)
  bc.fallthrough()
  let f_c1 = bc.finish()

  let ops_c2 : Array[@ssa.Op] = []
  for op in f_c1.body.ops {
    match op.kind {
      @ssa.Const(@ssa.ConstLit::I32(1), out) =>
        ops_c2.push({
          pos: op.pos,
          kind: @ssa.Const(@ssa.ConstLit::I32(2), out),
        })
      _ => ops_c2.push(op)
    }
  }
  let f_c2 = p1_clone_func_with_ops(f_c1, ops_c2)
  let cfg_e : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_expr: true,
  }
  let opts_e : LowerMemOpts = { ..LowerMemOpts::none(), enable_expr: true, }
  ignore(
    p1_assert_invalidated_and_matches_fresh(
      "f_const",
      ["p_0"],
      f_c1,
      f_c2,
      cfg_e,
      opts_e,
    ),
  )
}

///|
test "P1-01: in-place mutation of cached Func.body.ops is caught by 128-bit fingerprint" {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.const_i32(0)
  ignore(b.load(@ssa.I32Load8U, { align: 0, offset: 65535, }))
  b.fallthrough()
  let f = b.finish()
  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let (res, plans) = @ssa_pass.simplify_with_plans(f, cfg)
  assert_true(plans.matches_func(res.func))
  // Mutate res.func.body.ops IN PLACE (same physical object reference!)
  for i = 0; i < res.func.body.ops.length(); i = i + 1 {
    match res.func.body.ops[i].kind {
      @ssa.Load(@ssa.I32Load8U, mem, addr, out) =>
        res.func.body.ops[i] = {
          pos: res.func.body.ops[i].pos,
          kind: @ssa.Load(@ssa.I32Load, mem, addr, out),
        }
      _ => ()
    }
  }
  // MUST detect the in-place mutation despite identical object reference!
  assert_false(plans.matches_func(res.func))
}
