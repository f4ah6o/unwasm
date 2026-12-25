///|
test "simd_opt: constant i32 and i64 shifts inline directly including immutable let bindings" {
  let f : @moon_ast.MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", @moon_ast.MType::Int), ("p_1", @moon_ast.MType::Int64)],
    result: @moon_ast.MType::Int,
    body: [
      @moon_ast.Let("v_k", @moon_ast.Lit(@moon_ast.MI32(2))),
      @moon_ast.Let(
        "v_a",
        @moon_ast.Call(@moon_ast.Var("@rt.i32_shl"), [
          @moon_ast.Var("p_0"),
          @moon_ast.Var("v_k"),
        ]),
      ),
      @moon_ast.Let(
        "v_b",
        @moon_ast.Call(@moon_ast.Var("@rt.i32_shr_s"), [
          @moon_ast.Var("v_a"),
          @moon_ast.Lit(@moon_ast.MI32(35)),
        ]),
      ),
      @moon_ast.Let(
        "v_c",
        @moon_ast.Call(@moon_ast.Var("@rt.i32_shr_u"), [
          @moon_ast.Var("v_b"),
          @moon_ast.Lit(@moon_ast.MI32(32)),
        ]),
      ),
      @moon_ast.Let(
        "v_d",
        @moon_ast.Call(@moon_ast.Var("@rt.i64_shl"), [
          @moon_ast.Var("p_1"),
          @moon_ast.Lit(@moon_ast.MI64(5L)),
        ]),
      ),
      @moon_ast.Expr(
        @moon_ast.Call(@moon_ast.Var("@rt.i64_shr_u"), [
          @moon_ast.Var("v_d"),
          @moon_ast.Lit(@moon_ast.MI64(7L)),
        ]),
      ),
      @moon_ast.Return(Some(@moon_ast.Var("v_c"))),
    ],
  }
  let opt = optimize_simd_mfunc_with_stats(f, {
      ..p10_opts(true, true, false, true, 1),
      enable_expr: true,
    }).0
  let out = @moon_ast.print_func(opt)
  assert_true(out.contains("let v_a = p_0 << 2"))
  assert_true(out.contains("let v_b = v_a >> 3"))
  assert_true(out.contains("let v_c = v_b"))
  assert_true(out.contains("let v_d = p_1 << 5"))
  assert_true(
    out.contains("(v_d.reinterpret_as_uint64() >> 7).reinterpret_as_int64()"),
  )
  assert_false(out.contains("7L"))
  assert_false(out.contains("@rt.i32_shl"))
  assert_false(out.contains("@rt.i32_shr_s"))
  assert_false(out.contains("@rt.i32_shr_u"))
  assert_false(out.contains("@rt.i64_shl"))
  assert_false(out.contains("@rt.i64_shr_u"))
}
