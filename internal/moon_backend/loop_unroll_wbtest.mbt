///|
/// Step 2: `loop_unroll.mbt` の whitebox テスト。
/// 実際の lower 後 AST と同じ形（`let v = l_iv`, 先頭 exit check, `_w2m_a_N` と
/// `_w2m_mem_lim_S` の符号なし比較、`iv = iv + step`, `continue`）を直接組み立て、
/// ガード生成・4x アンロール・slow-path 保持・不適用条件を検証する。

///|
fn lu_t_i32(k : Int32) -> @moon_ast.MExpr {
  @moon_ast.Lit(@moon_ast.MI32(k))
}

///|
fn lu_t_var(n : String) -> @moon_ast.MExpr {
  @moon_ast.Var(n)
}

///|
fn lu_t_add(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Bin(@moon_ast.Add, a, b)
}

///|
fn lu_t_shl(a : @moon_ast.MExpr, k : Int32) -> @moon_ast.MExpr {
  @moon_ast.Bin(@moon_ast.Shl, a, lu_t_i32(k))
}

///|
fn lu_t_oob_abort() -> @moon_ast.MStmt {
  @moon_ast.Expr(
    @moon_ast.Abort(
      @moon_ast.Lit(@moon_ast.MStr("wasm trap: out of bounds memory access")),
    ),
  )
}

///|
fn lu_t_unchecked_arg() -> @moon_ast.MMemArg {
  {
    align: 4,
    offset: 0,
    addr_mode: @moon_ast.AddrDirect,
    check_mode: @moon_ast.AccessUnchecked,
  }
}

///|
fn lu_t_check(a : String, lim : String) -> @moon_ast.MStmt {
  @moon_ast.If(
    @moon_ast.Cmp(@moon_ast.I32GtU, lu_t_var(a), lu_t_var(lim)),
    [lu_t_oob_abort()],
    [],
  )
}

///|
fn lu_t_v128_load(addr : String) -> @moon_ast.MExpr {
  @moon_ast.MemLoad(@moon_ast.V128, lu_t_unchecked_arg(), lu_t_var(addr))
}

///|
fn lu_t_letmut() -> @moon_ast.MStmt {
  @moon_ast.LetMut([
    { name: "l_2", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    {
      name: "l_5",
      ty: @moon_ast.V128,
      expr: @moon_ast.Lit(@moon_ast.V128Bits(0L, 0L)),
    },
  ])
}

///|
fn lu_t_hoist() -> Array[@moon_ast.MStmt] {
  [
    @moon_ast.Let("_w2m_mem_data", lu_t_var("mem_data")),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_16",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(16)),
    ),
  ]
}

///|
/// K1 型: 先頭 exit check、`_w2m_a_0 = p_0 + (v_14 << 2)`、v128.load、reduction。
fn lu_t_k1_body(
  addr_expr : @moon_ast.MExpr,
  extra_stmts : Int32,
  with_call : Bool,
) -> Array[@moon_ast.MStmt] {
  let loop_body : Array[@moon_ast.MStmt] = []
  loop_body.push(@moon_ast.Let("v_14", lu_t_var("l_2")))
  loop_body.push(@moon_ast.Let("v_15", lu_t_var("l_3")))
  loop_body.push(
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32GeS, lu_t_var("v_14"), lu_t_var("v_15")),
      [@moon_ast.Expr(@moon_ast.Break("b0", None))],
      [],
    ),
  )
  for i = 0; i < extra_stmts; i = i + 1 {
    loop_body.push(
      @moon_ast.Let("d_\{i}", lu_t_add(lu_t_var("v_14"), lu_t_i32(i))),
    )
  }
  loop_body.push(@moon_ast.Let("_w2m_a_0", addr_expr))
  loop_body.push(lu_t_check("_w2m_a_0", "_w2m_mem_lim_16"))
  if with_call {
    loop_body.push(
      @moon_ast.Let(
        "v_call",
        @moon_ast.Call(lu_t_var("some_import"), [lu_t_var("p_0")]),
      ),
    )
  }
  loop_body.push(@moon_ast.Let("v_22", lu_t_v128_load("_w2m_a_0")))
  loop_body.push(@moon_ast.Assign(lu_t_var("l_5"), lu_t_var("v_22")))
  loop_body.push(@moon_ast.Let("v_25", lu_t_add(lu_t_var("v_14"), lu_t_i32(4))))
  loop_body.push(@moon_ast.Assign(lu_t_var("l_2"), lu_t_var("v_25")))
  loop_body.push(@moon_ast.Expr(@moon_ast.Continue("l1")))
  let out : Array[@moon_ast.MStmt] = [lu_t_letmut()]
  for s in lu_t_hoist() {
    out.push(s)
  }
  out.push(
    @moon_ast.LabeledBlock("b0", [@moon_ast.LabeledWhile("l1", loop_body)]),
  )
  out
}

///|
fn lu_t_render_plan(
  body : Array[@moon_ast.MStmt],
  plan : LoopOptPlan,
) -> String {
  let new_body = transform_counted_loops_with_stats(body, plan).0
  @moon_ast.print_func({
    doc: [],
    name: "f_0",
    params: [],
    result: @moon_ast.Int,
    body: new_body,
  })
}

///|
fn lu_t_render(body : Array[@moon_ast.MStmt]) -> String {
  lu_t_render_plan(body, LoopOptPlan::current())
}

///|
test "loop_unroll: K1 affine v128 loop gets guard, 4x unroll, remainder and checked slow path" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let rendered = lu_t_render(lu_t_k1_body(addr, 0, false))
  // Guard is emitted once before the loop and uses the underlying mutable locals.
  assert_true(rendered.contains("if (if l_2 >= 0"))
  assert_true(rendered.contains("if l_2 < l_3"))
  assert_true(rendered.contains("if l_3 <= 536870907"))
  assert_true(
    rendered.contains(
      "if _w2m_mem_len.reinterpret_as_uint() >= ((l_3 << 2) + 16).reinterpret_as_uint()",
    ),
  )
  assert_true(
    rendered.contains(
      "if p_0.reinterpret_as_uint() <= (_w2m_mem_len - ((l_3 << 2) + 16)).reinterpret_as_uint()",
    ),
  )
  // Fast path: F copies in the unrolled loop + 1 remainder copy; slow path: 1 checked copy.
  // K1 carries a V128 reduction (l_5), so the adaptive factor is the reduction factor (2).
  assert_eq(
    p11_count(rendered, "@simd.v128_load(_w2m_mem_data, _w2m_a_0)"),
    lu_unroll_reduction_factor + 2,
  )
  // Only the unchanged slow-path loop retains the OOB abort.
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
  // The slow path still has its per-iteration check.
  assert_true(
    rendered.contains(
      "if _w2m_a_0.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint()",
    ),
  )
  // The unrolled loop condition is iv + (F-1)*step < limit.
  assert_true(rendered.contains("if (l_2 + 4) >= l_3"))
  // Each copy advances the IV by step; the underlying slot is updated in every copy.
  assert_eq(p11_count(rendered, "l_2 = v_25"), lu_unroll_reduction_factor + 2)
}

///|
test "loop_unroll: non-affine address rejects versioning and keeps original checked loop" {
  let addr = lu_t_add(
    lu_t_var("p_0"),
    @moon_ast.Bin(@moon_ast.Mul, lu_t_var("v_14"), lu_t_i32(3)),
  )
  let rendered = lu_t_render(lu_t_k1_body(addr, 0, false))
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_false(rendered.contains("_luu"))
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
  assert_true(
    rendered.contains(
      "if _w2m_a_0.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint()",
    ),
  )
}

///|
test "loop_unroll: call inside loop rejects versioning" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let rendered = lu_t_render(lu_t_k1_body(addr, 0, true))
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_false(rendered.contains("_luu"))
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}

///|
test "loop_unroll: large body falls back to 1x versioning (no unroll)" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let rendered = lu_t_render(lu_t_k1_body(addr, 20, false))
  assert_true(rendered.contains("if (if l_2 >= 0"))
  // Fast 1x loop + slow checked loop = 2 loads total; no 4x unrolled copies.
  assert_eq(p11_count(rendered, "@simd.v128_load(_w2m_mem_data, _w2m_a_0)"), 2)
  assert_false(rendered.contains("if (l_2 + 12) >= l_3"))
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}

///|
test "loop_unroll: parallel pointer increments q += step are guarded via q - iv" {
  // l_0 = i (primary IV), l_1 = q (parallel pointer), both += 4.
  // load at i, store at q, reduction l_3.
  let body : Array[@moon_ast.MStmt] = [
    @moon_ast.LetMut([
      { name: "l_0", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_1", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    ]),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_4",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(4)),
    ),
    @moon_ast.LabeledBlock("b0", [
      @moon_ast.LabeledWhile("l1", [
        @moon_ast.Let("v_7", lu_t_var("l_0")),
        @moon_ast.Let("v_8", lu_t_var("l_1")),
        @moon_ast.Let("v_9", lu_t_var("l_3")),
        @moon_ast.If(
          @moon_ast.Cmp(@moon_ast.I32GeU, lu_t_var("v_7"), lu_t_var("p_2")),
          [@moon_ast.Expr(@moon_ast.Break("b0", None))],
          [],
        ),
        lu_t_check("v_7", "_w2m_mem_lim_4"),
        lu_t_check("v_8", "_w2m_mem_lim_4"),
        @moon_ast.Let(
          "v_11",
          @moon_ast.MemLoad(
            @moon_ast.I32,
            lu_t_unchecked_arg(),
            lu_t_var("v_7"),
          ),
        ),
        @moon_ast.Expr(
          @moon_ast.MemStore(
            @moon_ast.I32,
            lu_t_unchecked_arg(),
            lu_t_var("v8_unused"),
            lu_t_var("v_11"),
          ),
        ),
        @moon_ast.Let("v_16", lu_t_i32(4)),
        @moon_ast.Let("v_17", lu_t_add(lu_t_var("v_7"), lu_t_var("v_16"))),
        @moon_ast.Assign(lu_t_var("l_0"), lu_t_var("v_17")),
        @moon_ast.Let("v_19", lu_t_add(lu_t_var("v_8"), lu_t_var("v_16"))),
        @moon_ast.Assign(lu_t_var("l_1"), lu_t_var("v_19")),
        @moon_ast.Expr(@moon_ast.Continue("l1")),
      ]),
    ]),
  ]
  // fix the store address to v_8
  let fixed : Array[@moon_ast.MStmt] = []
  for s in body {
    fixed.push(s)
  }
  let rendered = lu_t_render(fixed)
  // Note: the store above intentionally uses a non-affine address, so the loop must
  // NOT be versioned (this is the negative control for the affine check).
  assert_false(rendered.contains("if (if l_0 >= 0"))

  // Now a version with an affine store address (q = v_8) must be versioned and
  // hoist the invariant difference `l_1 - l_0` as the guard base.
  let loop_body : Array[@moon_ast.MStmt] = [
    @moon_ast.Let("v_7", lu_t_var("l_0")),
    @moon_ast.Let("v_8", lu_t_var("l_1")),
    @moon_ast.Let("v_9", lu_t_var("l_3")),
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32GeU, lu_t_var("v_7"), lu_t_var("p_2")),
      [@moon_ast.Expr(@moon_ast.Break("b0", None))],
      [],
    ),
    lu_t_check("v_7", "_w2m_mem_lim_4"),
    lu_t_check("v_8", "_w2m_mem_lim_4"),
    @moon_ast.Let(
      "v_11",
      @moon_ast.MemLoad(@moon_ast.I32, lu_t_unchecked_arg(), lu_t_var("v_7")),
    ),
    @moon_ast.Expr(
      @moon_ast.MemStore(
        @moon_ast.I32,
        lu_t_unchecked_arg(),
        lu_t_var("v_8"),
        lu_t_var("v_11"),
      ),
    ),
    @moon_ast.Let("v_16", lu_t_i32(4)),
    @moon_ast.Let("v_17", lu_t_add(lu_t_var("v_7"), lu_t_var("v_16"))),
    @moon_ast.Assign(lu_t_var("l_0"), lu_t_var("v_17")),
    @moon_ast.Let("v_19", lu_t_add(lu_t_var("v_8"), lu_t_var("v_16"))),
    @moon_ast.Assign(lu_t_var("l_1"), lu_t_var("v_19")),
    @moon_ast.Expr(@moon_ast.Continue("l1")),
  ]
  let body2 : Array[@moon_ast.MStmt] = [
    @moon_ast.LetMut([
      { name: "l_0", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_1", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    ]),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_4",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(4)),
    ),
    @moon_ast.LabeledBlock("b0", [@moon_ast.LabeledWhile("l1", loop_body)]),
  ]
  let rendered2 = lu_t_render(body2)
  assert_true(rendered2.contains("if (if l_0 >= 0"))
  assert_true(rendered2.contains("let _lu_b"))
  assert_true(rendered2.contains("l_1 - l_0"))
  // The slow path keeps both original checks (load address and store address).
  assert_eq(p11_count(rendered2, "wasm trap: out of bounds memory access"), 2)
}

///|
test "loop_unroll: do-while bottom exit shape is wrapped and versioned" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_6"), 2))
  let loop_body : Array[@moon_ast.MStmt] = [
    @moon_ast.Let("v_6", lu_t_var("l_2")),
    @moon_ast.Let("v_7", lu_t_var("l_3")),
    @moon_ast.Let("_w2m_a_0", addr),
    lu_t_check("_w2m_a_0", "_w2m_mem_lim_4"),
    @moon_ast.Let(
      "v_11",
      @moon_ast.MemLoad(
        @moon_ast.I32,
        lu_t_unchecked_arg(),
        lu_t_var("_w2m_a_0"),
      ),
    ),
    @moon_ast.Let("v_12", lu_t_add(lu_t_var("v_7"), lu_t_var("v_11"))),
    @moon_ast.Assign(lu_t_var("l_3"), lu_t_var("v_12")),
    @moon_ast.Let("v_14", lu_t_add(lu_t_var("v_6"), lu_t_i32(4))),
    @moon_ast.Assign(lu_t_var("l_2"), lu_t_var("v_14")),
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32GeS, lu_t_var("v_14"), lu_t_var("p_1")),
      [@moon_ast.Expr(@moon_ast.Break("l1", None))],
      [],
    ),
  ]
  let body : Array[@moon_ast.MStmt] = [
    @moon_ast.LetMut([
      { name: "l_2", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    ]),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_4",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(4)),
    ),
    @moon_ast.LabeledWhile("l1", loop_body),
  ]
  let rendered = lu_t_render(body)
  // do-while with break target = while label is wrapped in a labeled block so the
  // remainder loop's break exits the fast path; slow path stays as the original loop.
  assert_true(rendered.contains("l1~: {"))
  assert_true(rendered.contains("if (if l_2 >= 0"))
  assert_true(rendered.contains("if (l_2 + 12) >= p_1"))
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
  // Fast path loads: F copies + 1 remainder; slow path: 1.
  assert_eq(
    p11_count(rendered, "rt.mem.load_i32_unchecked(_w2m_a_0)"),
    lu_unroll_factor + 2,
  )
}

///|
test "loop_unroll: no _w2m_mem_len binding leaves body unchanged" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let body = lu_t_k1_body(addr, 0, false)
  // Drop the hoisted memory-length lets by keeping only LetMut + LabeledBlock.
  let trimmed : Array[@moon_ast.MStmt] = [body[0], body[body.length() - 1]]
  let rendered = lu_t_render(trimmed)
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_false(rendered.contains("_luu"))
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}

///|
test "loop_unroll: plan separates off, guard-only, 2x, 4x, adaptive and checked unroll" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let body = lu_t_k1_body(addr, 0, false)
  let loads = "@simd.v128_load(_w2m_mem_data, _w2m_a_0)"
  let oob = "wasm trap: out of bounds memory access"
  // off: original checked loop only.
  let off = lu_t_render_plan(body, LoopOptPlan::off())
  assert_false(off.contains("if (if l_2 >= 0"))
  assert_false(off.contains("_luu"))
  assert_eq(p11_count(off, loads), 1)
  assert_eq(p11_count(off, oob), 1)
  // guard only: fast 1x unchecked + slow 1x checked, no replication.
  let g1 = lu_t_render_plan(body, LoopOptPlan::guard_only())
  assert_true(g1.contains("if (if l_2 >= 0"))
  assert_eq(p11_count(g1, loads), 2)
  assert_eq(p11_count(g1, oob), 1)
  assert_false(g1.contains("if (l_2 + 4) >= l_3"))
  assert_false(g1.contains("if (l_2 + 12) >= l_3"))
  // guarded 2x: 2 copies + remainder + slow = 4 loads; group check uses step*(2-1).
  let g2 = lu_t_render_plan(body, LoopOptPlan::new(true, LoopFactor::Two))
  assert_true(g2.contains("if (l_2 + 4) >= l_3"))
  assert_eq(p11_count(g2, loads), 4)
  assert_eq(p11_count(g2, oob), 1)
  // guarded 4x: 4 copies + remainder + slow = 6 loads; group check uses step*(4-1).
  let g4 = lu_t_render_plan(body, LoopOptPlan::new(true, LoopFactor::Four))
  assert_true(g4.contains("if (l_2 + 12) >= l_3"))
  assert_eq(p11_count(g4, loads), 6)
  assert_eq(p11_count(g4, oob), 1)
  // adaptive equals current: K1 carries a V128 reduction so it chooses 2x.
  let ga = lu_t_render_plan(body, LoopOptPlan::current())
  assert_eq(ga, g2)
  // guard off + 2x: checked loop is replicated as-is (no guard, no fast/slow split).
  let c2 = lu_t_render_plan(body, LoopOptPlan::checked_unroll(LoopFactor::Two))
  assert_false(c2.contains("if (if l_2 >= 0"))
  assert_false(c2.contains("_luu"))
  assert_eq(p11_count(c2, loads), 2)
  assert_eq(p11_count(c2, oob), 2)
  // guard off + 4x: four checked copies, each retaining its own bounds check.
  let c4 = lu_t_render_plan(body, LoopOptPlan::checked_unroll(LoopFactor::Four))
  assert_false(c4.contains("if (if l_2 >= 0"))
  assert_eq(p11_count(c4, loads), 4)
  assert_eq(p11_count(c4, oob), 4)
  // adaptive without guard picks the same factor (2 for the reduction loop).
  let ca = lu_t_render_plan(
    body,
    LoopOptPlan::checked_unroll(LoopFactor::Adaptive),
  )
  assert_eq(ca, c2)
}

///|
test "loop_unroll: checked unroll of do-while keeps original bottom exit condition" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_6"), 2))
  let loop_body : Array[@moon_ast.MStmt] = [
    @moon_ast.Let("v_6", lu_t_var("l_2")),
    @moon_ast.Let("v_7", lu_t_var("l_3")),
    @moon_ast.Let("_w2m_a_0", addr),
    lu_t_check("_w2m_a_0", "_w2m_mem_lim_4"),
    @moon_ast.Let(
      "v_11",
      @moon_ast.MemLoad(
        @moon_ast.I32,
        lu_t_unchecked_arg(),
        lu_t_var("_w2m_a_0"),
      ),
    ),
    @moon_ast.Let("v_12", lu_t_add(lu_t_var("v_7"), lu_t_var("v_11"))),
    @moon_ast.Assign(lu_t_var("l_3"), lu_t_var("v_12")),
    @moon_ast.Let("v_14", lu_t_add(lu_t_var("v_6"), lu_t_i32(4))),
    @moon_ast.Assign(lu_t_var("l_2"), lu_t_var("v_14")),
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32GeS, lu_t_var("v_14"), lu_t_var("p_1")),
      [@moon_ast.Expr(@moon_ast.Break("l1", None))],
      [],
    ),
  ]
  let body : Array[@moon_ast.MStmt] = [
    @moon_ast.LetMut([
      { name: "l_2", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    ]),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_4",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(4)),
    ),
    @moon_ast.LabeledWhile("l1", loop_body),
  ]
  let rendered = lu_t_render_plan(
    body,
    LoopOptPlan::checked_unroll(LoopFactor::Two),
  )
  // No synthetic guard or exit test; the original bottom exit is copied verbatim.
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_false(rendered.contains("_luu"))
  assert_eq(p11_count(rendered, "if v_14 >= p_1"), 2)
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 2)
  assert_eq(p11_count(rendered, "rt.mem.load_i32_unchecked(_w2m_a_0)"), 2)
}

///|
test "loop_unroll: stats count guard, unroll and copies actually emitted" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let body = lu_t_k1_body(addr, 0, false)
  let (_, off) = transform_counted_loops_with_stats(body, LoopOptPlan::off())
  assert_eq(off.guard_applied, 0)
  assert_eq(off.unroll_applied, 0)
  assert_eq(off.copies, 0)
  let (_, g1) = transform_counted_loops_with_stats(
    body,
    LoopOptPlan::guard_only(),
  )
  assert_eq(g1.guard_applied, 1)
  assert_eq(g1.unroll_applied, 0)
  assert_eq(g1.copies, 0)
  let (_, g2) = transform_counted_loops_with_stats(
    body,
    LoopOptPlan::new(true, LoopFactor::Two),
  )
  assert_eq(g2.guard_applied, 1)
  assert_eq(g2.unroll_applied, 1)
  assert_eq(g2.copies, 2)
  let (_, c2) = transform_counted_loops_with_stats(
    body,
    LoopOptPlan::checked_unroll(LoopFactor::Two),
  )
  assert_eq(c2.guard_applied, 0)
  assert_eq(c2.unroll_applied, 1)
  assert_eq(c2.copies, 2)
}

///|
test "loop_unroll: Shape B checked unroll keeps a let-referencing bottom condition in scope" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_6"), 2))
  let loop_body : Array[@moon_ast.MStmt] = [
    @moon_ast.Let("v_6", lu_t_var("l_2")),
    @moon_ast.Let("v_7", lu_t_var("l_3")),
    @moon_ast.Let("_w2m_a_0", addr),
    lu_t_check("_w2m_a_0", "_w2m_mem_lim_4"),
    @moon_ast.Let(
      "v_11",
      @moon_ast.MemLoad(
        @moon_ast.I32,
        lu_t_unchecked_arg(),
        lu_t_var("_w2m_a_0"),
      ),
    ),
    @moon_ast.Let("v_12", lu_t_add(lu_t_var("v_7"), lu_t_var("v_11"))),
    @moon_ast.Assign(lu_t_var("l_3"), lu_t_var("v_12")),
    @moon_ast.Let("v_14", lu_t_add(lu_t_var("v_6"), lu_t_i32(4))),
    @moon_ast.Assign(lu_t_var("l_2"), lu_t_var("v_14")),
    // Shape B: bottom `if cond { continue l1 } else {}` followed by `break l1`.
    // `cond` references v_14, a let binding defined in the copied core.
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32LtS, lu_t_var("v_14"), lu_t_var("p_1")),
      [@moon_ast.Expr(@moon_ast.Continue("l1"))],
      [],
    ),
    @moon_ast.Expr(@moon_ast.Break("l1", None)),
  ]
  let body : Array[@moon_ast.MStmt] = [
    @moon_ast.LetMut([
      { name: "l_2", ty: @moon_ast.Int, expr: lu_t_i32(0), },
      { name: "l_3", ty: @moon_ast.Int, expr: lu_t_i32(0), },
    ]),
    @moon_ast.Let("_w2m_mem_len", lu_t_var("mem_len")),
    @moon_ast.Let(
      "_w2m_mem_lim_4",
      @moon_ast.Bin(@moon_ast.Sub, lu_t_var("_w2m_mem_len"), lu_t_i32(4)),
    ),
    @moon_ast.LabeledWhile("l1", loop_body),
  ]
  let rendered = lu_t_render_plan(
    body,
    LoopOptPlan::checked_unroll(LoopFactor::Two),
  )
  // Both copies retain the original checked load and bottom test.
  assert_eq(p11_count(rendered, "if v_14 < p_1"), 2)
  assert_eq(p11_count(rendered, "rt.mem.load_i32_unchecked(_w2m_a_0)"), 2)
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 2)
  // The first copy's condition is inside the same fresh labeled block as its
  // `let v_14`, not emitted after the block closes.
  let idx = rendered.find("if v_14 < p_1").unwrap()
  let before = rendered[0:idx].to_owned()
  let open_idx = before.find("_luc").unwrap()
  let between = rendered[open_idx:idx].to_owned()
  assert_true(between.contains("let v_14"))
  assert_false(rendered.contains("}\n    if v_14 < p_1"))
}

///|
test "loop_unroll: Shape A exit check after a memory access is rejected" {
  // Counterexample shape: load/trap before the loop exit test. Hoisting the exit
  // test to the top of the fast loop would skip that load on the final iteration.
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let loop_body : Array[@moon_ast.MStmt] = [
    @moon_ast.Let("v_14", lu_t_var("l_2")),
    @moon_ast.Let("v_15", lu_t_var("l_3")),
    @moon_ast.Let("_w2m_a_0", addr),
    lu_t_check("_w2m_a_0", "_w2m_mem_lim_16"),
    @moon_ast.Let("v_22", lu_t_v128_load("_w2m_a_0")),
    @moon_ast.Assign(lu_t_var("l_5"), lu_t_var("v_22")),
    @moon_ast.If(
      @moon_ast.Cmp(@moon_ast.I32GeS, lu_t_var("v_14"), lu_t_var("v_15")),
      [@moon_ast.Expr(@moon_ast.Break("b0", None))],
      [],
    ),
    @moon_ast.Let("v_25", lu_t_add(lu_t_var("v_14"), lu_t_i32(4))),
    @moon_ast.Assign(lu_t_var("l_2"), lu_t_var("v_25")),
    @moon_ast.Expr(@moon_ast.Continue("l1")),
  ]
  let out : Array[@moon_ast.MStmt] = [lu_t_letmut()]
  for s in lu_t_hoist() {
    out.push(s)
  }
  out.push(
    @moon_ast.LabeledBlock("b0", [@moon_ast.LabeledWhile("l1", loop_body)]),
  )
  let rendered = lu_t_render(out)
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_false(rendered.contains("_luu"))
  assert_eq(p11_count(rendered, "@simd.v128_load(_w2m_mem_data, _w2m_a_0)"), 1)
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}

///|
test "loop_unroll: atomic, bulk, grow, nested loop and general branch are rejected" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let base_body = lu_t_k1_body(addr, 0, false)
  // Build variants by replacing the v128 load statement with an unsupported one.
  let variants : Array[(@moon_ast.MStmt, String)] = []
  variants.push(
    (
      @moon_ast.Expr(
        @moon_ast.MethodCall(lu_t_var("rt.mem"), "atomic_load_i32", [
          lu_t_var("_w2m_a_0"),
        ]),
      ),
      "atomic",
    ),
  )
  variants.push(
    (
      @moon_ast.Expr(
        @moon_ast.MethodCall(lu_t_var("rt.mem"), "memory_copy", [
          lu_t_var("_w2m_a_0"),
          lu_t_var("_w2m_a_0"),
          lu_t_var("v_14"),
        ]),
      ),
      "bulk",
    ),
  )
  variants.push(
    (
      @moon_ast.Let(
        "v_grow",
        @moon_ast.Call(lu_t_var("rt.mem.grow"), [lu_t_var("v_14")]),
      ),
      "grow",
    ),
  )
  variants.push(
    (
      @moon_ast.LabeledWhile("inner", [
        @moon_ast.Let(
          "v_in",
          @moon_ast.MemLoad(
            @moon_ast.I32,
            lu_t_unchecked_arg(),
            lu_t_var("v_14"),
          ),
        ),
        @moon_ast.Expr(@moon_ast.Continue("inner")),
      ]),
      "nested-loop",
    ),
  )
  variants.push(
    (
      @moon_ast.If(
        @moon_ast.Cmp(@moon_ast.I32GtS, lu_t_var("v_14"), lu_t_i32(3)),
        [@moon_ast.Expr(@moon_ast.Break("b0", None))],
        [],
      ),
      "branch",
    ),
  )
  for variant in variants {
    let mutated : Array[@moon_ast.MStmt] = []
    for i = 0; i < base_body.length() - 1; i = i + 1 {
      mutated.push(base_body[i])
    }
    match base_body[base_body.length() - 1] {
      @moon_ast.LabeledBlock(b, [@moon_ast.LabeledWhile(l, loop_body)]) => {
        let new_loop : Array[@moon_ast.MStmt] = []
        for stmt in loop_body {
          let is_load = match stmt {
            @moon_ast.Let("v_22", @moon_ast.MemLoad(_, _, _)) => true
            _ => false
          }
          if is_load {
            new_loop.push(variant.0)
          } else {
            new_loop.push(stmt)
          }
        }
        mutated.push(
          @moon_ast.LabeledBlock(b, [@moon_ast.LabeledWhile(l, new_loop)]),
        )
      }
      _ => abort("unexpected K1 body shape")
    }
    let rendered = lu_t_render_plan(
      mutated,
      LoopOptPlan::new(true, LoopFactor::Four),
    )
    assert_false(rendered.contains("if (if l_2 >= 0"))
    assert_false(rendered.contains("_luu"))
  }
}

///|
test "loop_unroll: shared memory skips loop transformation entirely" {
  let addr = lu_t_add(lu_t_var("p_0"), lu_t_shl(lu_t_var("v_14"), 2))
  let mf : @moon_ast.MFunc = {
    doc: [],
    name: "f_shared",
    params: [],
    result: @moon_ast.Int,
    body: lu_t_k1_body(addr, 0, false),
  }
  let opts : LowerMemOpts = {
    ..LowerMemOpts::none(),
    enable_bce: true,
    enable_expr: true,
    has_memory: true,
    mem_min_pages: 1,
    mem_shared: true,
  }
  let out = optimize_simd_mfunc_with_plan_stats(
      mf,
      opts,
      LoopOptPlan::new(true, LoopFactor::Four),
    ).0
  let rendered = @moon_ast.print_func(out)
  assert_false(rendered.contains("_luu"))
  assert_false(rendered.contains("if (if l_2 >= 0"))
  assert_eq(p11_count(rendered, "@simd.v128_load(_w2m_mem_data, _w2m_a_0)"), 1)
  assert_eq(p11_count(rendered, "wasm trap: out of bounds memory access"), 1)
}
