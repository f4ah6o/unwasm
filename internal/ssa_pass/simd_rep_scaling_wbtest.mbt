///|
/// Phase 22 (P2-01): Regression tests verifying O(ops + V + E) linear scaling
/// of `compute_must_preserve_bits` via reverse dependency graph + worklist,
/// and zero-allocation fast-path early return for non-SIMD functions.

///|
test "P2-01: select chain, local copy chain, loop-carried, nested block, and branch args propagate in 1 pass (O(V+E))" {
  let n = 1000

  // 1. Long select chain with heavy f32x4 votes on root p_0
  let b1 = @ssa.Builder::new([@ssa.V128, @ssa.I32], [@ssa.I32], [])
  b1.local_get(0)
  b1.v128_f32x4_un(@ssa.F32UnOp::Sqrt)
  b1.drop()
  b1.local_get(0)
  for _i = 0; _i < n; _i = _i + 1 {
    b1.const_v128(0L, 0L)
    b1.local_get(1)
    b1.select()
  }
  b1.extract_lane(@ssa.V128LaneKind::I32x4, 0)
  b1.fallthrough()
  let f1 = b1.finish()
  let (p1, s1) = analyze_simd_rep_with_stats(f1)
  assert_eq(s1.iterations, 1)
  assert_true(s1.visited_ops <= 3000L)
  assert_eq(p1.value_reps.get(0), Some(@moon_ast.RepI32x4))

  // 2. Mutable local copy chain
  let locals : Array[@ssa.SType] = []
  let muts : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    locals.push(@ssa.V128)
    muts.push(i + 1)
  }
  let b2 = @ssa.Builder::new_with_mutable_locals(
    [@ssa.V128],
    [@ssa.I32],
    locals,
    muts,
  )
  b2.local_get(0)
  b2.local_set(1)
  for i = 1; i < n; i = i + 1 {
    b2.local_get(i)
    b2.local_set(i + 1)
  }
  b2.local_get(n)
  b2.extract_lane(@ssa.V128LaneKind::I32x4, 0)
  b2.fallthrough()
  let f2 = b2.finish()
  let (p2, s2) = analyze_simd_rep_with_stats(f2)
  assert_eq(s2.iterations, 1)
  assert_true(s2.visited_ops <= 4000L)
  assert_eq(p2.value_reps.get(0), Some(@moon_ast.RepI32x4))

  // 3. Loop-carried values
  let b3 = @ssa.Builder::new([@ssa.V128, @ssa.I32], [@ssa.I32], [])
  b3.local_get(0)
  for _i = 0; _i < n; _i = _i + 1 {
    b3.loop_([@ssa.V128], [@ssa.V128])
    b3.local_get(1)
    b3.br_if(0)
    b3.end_loop()
  }
  b3.extract_lane(@ssa.V128LaneKind::I32x4, 0)
  b3.fallthrough()
  let f3 = b3.finish()
  let (p3, s3) = analyze_simd_rep_with_stats(f3)
  assert_eq(s3.iterations, 1)
  assert_true(s3.visited_ops <= 3000L)
  assert_eq(p3.value_reps.get(0), Some(@moon_ast.RepI32x4))

  // 4. Nested block results
  let b4 = @ssa.Builder::new([@ssa.V128], [@ssa.I32], [])
  b4.local_get(0)
  for _g = 0; _g < n / 8; _g = _g + 1 {
    for _d = 0; _d < 8; _d = _d + 1 {
      b4.block([@ssa.V128], [@ssa.V128])
    }
    for _d = 0; _d < 8; _d = _d + 1 {
      b4.end_block()
    }
  }
  b4.extract_lane(@ssa.V128LaneKind::I32x4, 0)
  b4.fallthrough()
  let f4 = b4.finish()
  let (p4, s4) = analyze_simd_rep_with_stats(f4)
  assert_eq(s4.iterations, 1)
  assert_true(s4.visited_ops <= 2000L)
  assert_eq(p4.value_reps.get(0), Some(@moon_ast.RepI32x4))

  // 5. Branch arguments
  let b5 = @ssa.Builder::new([@ssa.V128], [@ssa.I32], [])
  b5.local_get(0)
  for _i = 0; _i < n; _i = _i + 1 {
    b5.block([@ssa.V128], [@ssa.V128])
    b5.br(0)
    b5.end_block()
  }
  b5.extract_lane(@ssa.V128LaneKind::I32x4, 0)
  b5.fallthrough()
  let f5 = b5.finish()
  let (p5, s5) = analyze_simd_rep_with_stats(f5)
  assert_eq(s5.iterations, 1)
  assert_true(s5.visited_ops <= 2000L)
  assert_eq(p5.value_reps.get(0), Some(@moon_ast.RepI32x4))
}

///|
test "P2-01: non-SIMD function takes fast-path early return with 0 iterations and 0 visited ops" {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  for i = 0; i < 4000; i = i + 1 {
    b.const_i32(i)
    b.bin(@ssa.I32Add)
  }
  b.fallthrough()
  let f = b.finish()
  let (plan, stats) = analyze_simd_rep_with_stats(f)
  assert_eq(stats.v128_values, 0)
  assert_eq(stats.iterations, 0)
  assert_eq(stats.visited_ops, 0L)
  assert_eq(stats.propagated_edges, 0L)
  assert_eq(plan.value_reps.length(), 0)
}
