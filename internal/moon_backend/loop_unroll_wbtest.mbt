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
fn lu_t_render(body : Array[@moon_ast.MStmt]) -> String {
  let new_body = unroll_counted_loops(body)
  @moon_ast.print_func({
    doc: [],
    name: "f_0",
    params: [],
    result: @moon_ast.Int,
    body: new_body,
  })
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
