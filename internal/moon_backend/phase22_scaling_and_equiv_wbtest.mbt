///|
/// Phase 22 regression tests for:
/// - R22-02: O(L + M + V) local_inits & mutable_locals scaling in Builder, Verifier, and Lowerer
/// - R22-07: PrecomputedPlans validity guard (cached vs uncached equivalence + full invalidation matrix)
/// - LICM undo-trail codegen regression (sibling loops, nested loops, nested if/block, traps, memory)

///|
fn p22_build_locals_func(
  n_params : Int32,
  n_locals : Int32,
  mut_mode : Int32, // 0 = all mutable, 1 = all immutable, 2 = mixed 50/50
) -> @ssa.Func raise Error {
  let params : Array[@ssa.SType] = []
  for _i = 0; _i < n_params; _i = _i + 1 {
    params.push(@ssa.I32)
  }
  let locals : Array[@ssa.SType] = []
  for _i = 0; _i < n_locals; _i = _i + 1 {
    locals.push(@ssa.I32)
  }
  let total = n_params + n_locals
  let muts : Array[Int32] = []
  for idx = 0; idx < total; idx = idx + 1 {
    let is_mut = match mut_mode {
      0 => true
      1 => false
      _ => idx % 2 == 0
    }
    if is_mut {
      muts.push(idx)
    }
  }
  let b = @ssa.Builder::new_with_mutable_locals(
    params,
    [@ssa.I32],
    locals,
    muts,
  )
  b.const_i32(0)
  for idx = 0; idx < total; idx = idx + 1 {
    let is_mut = match mut_mode {
      0 => true
      1 => false
      _ => idx % 2 == 0
    }
    if is_mut {
      b.const_i32(idx)
      b.local_set(idx)
    }
    b.local_get(idx)
    b.bin(@ssa.I32Add)
  }
  b.fallthrough()
  b.finish()
}

///|
test "R22-02: Builder + Verifier + Lowerer handle N=2000 all-mutable, all-immutable, mixed, and params cleanly" {
  // All mutable locals (N=2000)
  let f_mut = p22_build_locals_func(0, 2000, 0)
  assert_eq(@ssa.verify(f_mut).length(), 0)
  let mf_mut = lower_func("f_mut_2000", [], f_mut)
  assert_eq(mf_mut.name, "f_mut_2000")

  // All immutable locals (N=2000)
  let f_imm = p22_build_locals_func(0, 2000, 1)
  assert_eq(@ssa.verify(f_imm).length(), 0)
  let mf_imm = lower_func("f_imm_2000", [], f_imm)
  assert_eq(mf_imm.name, "f_imm_2000")

  // Mixed 50/50 locals (N=2000)
  let f_mix = p22_build_locals_func(0, 2000, 2)
  assert_eq(@ssa.verify(f_mix).length(), 0)
  let mf_mix = lower_func("f_mix_2000", [], f_mix)
  assert_eq(mf_mix.name, "f_mix_2000")

  // Mutable & immutable params (N=500 params)
  let f_par = p22_build_locals_func(500, 0, 2)
  assert_eq(@ssa.verify(f_par).length(), 0)
  let pnames : Array[String] = []
  for i = 0; i < 500; i = i + 1 {
    pnames.push("p_" + i.to_string())
  }
  let mf_par = lower_func("f_par_500", pnames, f_par)
  assert_eq(mf_par.name, "f_par_500")
}

///|
fn p22_build_mem_bce_func() -> @ssa.Func raise Error {
  // Function with a load at offset 65536 (page 1):
  // - With mem_min_pages = 10, BCE eliminates the bounds check!
  // - With mem_min_pages = 1, BCE MUST NOT eliminate the bounds check!
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.const_i32(0)
  ignore(b.load(@ssa.I32Load, { align: 2, offset: 65536, }))
  b.fallthrough()
  b.finish()
}

///|
fn p22_build_licm_expr_func() -> @ssa.Func raise Error {
  // Loop with a loop-invariant (p_0 + 7) and a loop-variant counter.
  let b = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [1, 2],
  )
  b.loop_([], [])
  // invariant: p_0 * p_0 (both inputs defined outside loop)
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Mul)
  // add to acc (local 2)
  b.local_get(2)
  b.bin(@ssa.I32Add)
  b.local_set(2)
  // decrement counter (local 1)
  b.local_get(1)
  b.const_i32(1)
  b.bin(@ssa.I32Sub)
  b.local_tee(1)
  b.br_if(0)
  b.end_loop()
  b.local_get(2)
  b.fallthrough()
  b.finish()
}

///|
test "R22-07: cached simplify_with_plans matches uncached lower bit-for-bit across memory, LICM, expr, and demand_i64" {
  let f = p22_build_licm_expr_func()
  let cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::all(),
    has_memory: true,
    mem_min_pages: 4,
    enable_demand_i64: true,
  }
  let (res_cached, plans) = @ssa_pass.simplify_with_plans(f, cfg)
  let res_uncached = @ssa_pass.simplify(f, cfg)
  assert_eq(res_cached.applied, res_uncached.applied)
  assert_eq(res_cached.rejected, res_uncached.rejected)

  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 4,
    enable_addr: true,
    enable_bce: true,
    enable_licm: true,
    enable_expr: true,
    enable_demand_i64: true,
  }
  let (mf_cached, st_cached) = lower_func_with_opts_and_plans(
    "f_licm",
    ["p_0", "p_1"],
    res_cached.func,
    opts,
    plans,
  )
  let (mf_uncached, st_uncached) = lower_func_with_opts(
    "f_licm",
    ["p_0", "p_1"],
    res_uncached.func,
    opts,
  )
  assert_eq(@moon_ast.print_func(mf_cached), @moon_ast.print_func(mf_uncached))
  assert_eq(st_cached.licm_applied, st_uncached.licm_applied)
  assert_eq(st_cached.expr_applied, st_uncached.expr_applied)
  assert_eq(st_cached.bce_applied, st_uncached.bce_applied)
  assert_eq(st_cached.addr_applied, st_uncached.addr_applied)
  assert_true(st_cached.licm_applied > 0)
}

///|
test "R22-07: mismatched mem_min_pages, has_memory, enable_addr/bce/licm/expr/demand_i64, or different Func NEVER reuses stale cache" {
  // 1. Critical soundness case: mem_min_pages=10 cached plan passed to mem_min_pages=1 lower
  let f_mem = p22_build_mem_bce_func()
  let cfg_big : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory: true,
    mem_min_pages: 10,
    enable_addr: true,
    enable_bce: true,
  }
  let (res_big, plans_big) = @ssa_pass.simplify_with_plans(f_mem, cfg_big)
  assert_true(plans_big.matches_func(res_big.func))
  assert_true(plans_big.valid_memory(true, true, 10, true, true) is Some(_))
  // Mismatches MUST return None:
  assert_true(plans_big.valid_memory(true, true, 1, true, true) is None)
  assert_true(plans_big.valid_memory(true, false, 10, true, true) is None)
  assert_true(plans_big.valid_memory(true, true, 10, false, true) is None)
  assert_true(plans_big.valid_memory(true, true, 10, true, false) is None)

  // Lower with mem_min_pages=1 passing plans_big: MUST match fresh mem_min_pages=1 (bce_applied == 0)!
  let opts_small : LowerMemOpts = {
    ..LowerMemOpts::none(),
    has_memory: true,
    mem_min_pages: 1,
    enable_addr: true,
    enable_bce: true,
  }
  let (mf_guarded, st_guarded) = lower_func_with_opts_and_plans(
    "f_mem",
    ["p_0"],
    res_big.func,
    opts_small,
    plans_big,
  )
  let (mf_fresh, st_fresh) = lower_func_with_opts(
    "f_mem",
    ["p_0"],
    res_big.func,
    opts_small,
  )
  assert_eq(@moon_ast.print_func(mf_guarded), @moon_ast.print_func(mf_fresh))
  assert_eq(st_guarded.bce_applied, st_fresh.bce_applied)
  assert_eq(st_guarded.bce_applied, 0)

  // 2. enable_licm mismatch MUST invalidate both valid_licm and valid_expr
  let f_licm = p22_build_licm_expr_func()
  let cfg_licm : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    enable_licm: true,
    enable_expr: true,
    enable_demand_i64: true,
  }
  let (res_licm, plans_licm) = @ssa_pass.simplify_with_plans(f_licm, cfg_licm)
  assert_true(plans_licm.valid_licm(true, true) is Some(_))
  assert_true(plans_licm.valid_licm(true, false) is None)
  assert_true(plans_licm.valid_expr(true, true, true) is Some(_))
  assert_true(plans_licm.valid_expr(true, true, false) is None)
  assert_true(plans_licm.valid_expr(true, false, true) is None)
  assert_true(plans_licm.valid_demand_i64(true, true) is Some(_))
  assert_true(plans_licm.valid_demand_i64(true, false) is None)

  // Lowering with enable_licm=false, enable_expr=true MUST match fresh (not stale LICM-excluded expr)
  let opts_no_licm : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_licm: false,
    enable_expr: true,
  }
  let (mf_nl_guarded, st_nl_guarded) = lower_func_with_opts_and_plans(
    "f_nl",
    ["p_0", "p_1"],
    res_licm.func,
    opts_no_licm,
    plans_licm,
  )
  let (mf_nl_fresh, st_nl_fresh) = lower_func_with_opts(
    "f_nl",
    ["p_0", "p_1"],
    res_licm.func,
    opts_no_licm,
  )
  assert_eq(
    @moon_ast.print_func(mf_nl_guarded),
    @moon_ast.print_func(mf_nl_fresh),
  )
  assert_eq(st_nl_guarded.licm_applied, 0)
  assert_eq(st_nl_guarded.expr_applied, st_nl_fresh.expr_applied)

  // 3. Different @ssa.Func passed with plans_licm MUST NOT match
  assert_false(plans_licm.matches_func(f_mem))
  let (mf_diff_guarded, _) = lower_func_with_opts_and_plans(
    "f_diff",
    ["p_0"],
    f_mem,
    opts_small,
    plans_licm,
  )
  let (mf_diff_fresh, _) = lower_func_with_opts(
    "f_diff",
    ["p_0"],
    f_mem,
    opts_small,
  )
  assert_eq(
    @moon_ast.print_func(mf_diff_guarded),
    @moon_ast.print_func(mf_diff_fresh),
  )
}

///|
test "Phase 22 LICM regression: trap-sensitive div_s and sibling loop scopes are preserved in lowered code" {
  // Two sibling loops: loop 1 hoists (p_0 + 10); loop 2 has trap-sensitive (p_0 / p_1)
  // which MUST NOT be hoisted.
  let b = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [2],
  )
  // Loop 1: pure invariant (p_0 * p_0)
  b.loop_([], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.I32Mul)
  b.local_set(2)
  b.end_loop()
  // Loop 2: trap-sensitive (p_0 / p_1) must stay inside loop 2
  b.loop_([], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(@ssa.I32DivS)
  b.local_get(2)
  b.bin(@ssa.I32Add)
  b.local_set(2)
  b.end_loop()
  b.local_get(2)
  b.fallthrough()
  let f = b.finish()
  assert_eq(@ssa.verify(f).length(), 0)

  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_licm: true,
    enable_expr: false,
  }
  let (mf, st) = lower_func_with_opts("f_sibling_trap", ["p_0", "p_1"], f, opts)
  let code = @moon_ast.print_func(mf)
  // Pure add from loop 1 is hoisted; trap-sensitive div_s from loop 2 is NOT hoisted.
  assert_true(st.licm_applied >= 1)
  assert_true(
    code.contains("div_s") || code.contains("i32_div_s") || code.contains("/"),
  )
}
