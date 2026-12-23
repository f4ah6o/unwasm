///|
/// Pillar 4: Small-function Wasm AST pre-SSA inliner whitebox tests.

///|
fn inline_test_module(
  types : Array[FuncType],
  func_type_indices : Array[Int32],
  codes : Array[FuncBody],
  exports : Array[Export],
) -> WasmModule {
  {
    types,
    imports: [],
    func_type_indices,
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports,
    start: None,
    elems: [],
    codes,
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
test "inline_pass: inlines small 2-arg helper preserving argument order" {
  // f0(a, b) = a - b; f1(x, y) = f0(x, y) + 1
  let ft : FuncType = { params: [I32, I32], results: [I32], }
  let m = inline_test_module(
    [ft],
    [0, 0],
    [
      { locals: [], body: [LocalGet(0), LocalGet(1), I32Sub], },
      {
        locals: [],
        body: [LocalGet(0), LocalGet(1), Call(0), I32Const(1), I32Add],
      },
    ],
    [{ name: "entry", kind: Func, index: 1, }],
  )
  let cfg : TranspileConfig = {
    ..TranspileConfig::default("test/inline_basic"),
    enable_inline: true,
  }
  let plan = build_module_plan(m, cfg)
  let inlined = inline_small_calls(m, plan, 1, ft, m.codes[1])
  assert_false(inline_has_direct_call(inlined.body))
  // 2 new locals allocated for f0's params (indices 2 and 3)
  assert_eq(inlined.locals.length(), 2)
  // First pop goes to param 1 (local 3), second pop goes to param 0 (local 2)
  assert_true(inlined.body[2] is LocalSet(3))
  assert_true(inlined.body[3] is LocalSet(2))
}

///|
test "inline_pass: rewrites early return into block + br and zero-inits callee locals" {
  // f0(x) { local t: i32; if x { return t; } 99 }
  let ft : FuncType = { params: [I32], results: [I32], }
  let f0_body : Array[Instr] = [
    LocalGet(0),
    If(Empty, [LocalGet(1), Return], []),
    I32Const(99),
  ]
  let m = inline_test_module(
    [ft],
    [0, 0],
    [
      { locals: [I32], body: f0_body, },
      { locals: [], body: [LocalGet(0), Call(0)], },
    ],
    [{ name: "entry", kind: Func, index: 1, }],
  )
  let cfg : TranspileConfig = {
    ..TranspileConfig::default("test/inline_ret"),
    enable_inline: true,
  }
  let plan = build_module_plan(m, cfg)
  let inlined = inline_small_calls(m, plan, 1, ft, m.codes[1])
  assert_false(inline_has_direct_call(inlined.body))
  // Callee param (local 1) + callee extra local (local 2)
  assert_eq(inlined.locals.length(), 2)
  // Zero-init emitted for callee extra local (local 2)
  assert_true(inlined.body[2] is I32Const(0))
  assert_true(inlined.body[3] is LocalSet(2))
  // Wrapped in Block(Val(I32), ...) because callee had Return -> Br(1)
  assert_true(inlined.body[4] is Block(Val(I32), _))
}

///|
test "inline_pass: skips direct and mutual recursion" {
  let ft : FuncType = { params: [I32], results: [I32], }
  // f0 calls f0 (direct); f1 calls f2 and f2 calls f1 (mutual)
  let m = inline_test_module(
    [ft],
    [0, 0, 0],
    [
      { locals: [], body: [LocalGet(0), Call(0)], },
      { locals: [], body: [LocalGet(0), Call(2)], },
      { locals: [], body: [LocalGet(0), Call(1)], },
    ],
    [
      { name: "self_rec", kind: Func, index: 0, },
      { name: "mut_a", kind: Func, index: 1, },
    ],
  )
  let cfg : TranspileConfig = {
    ..TranspileConfig::default("test/inline_rec"),
    enable_inline: true,
  }
  let plan = build_module_plan(m, cfg)
  // Direct self-recursion stays a call
  let inl0 = inline_small_calls(m, plan, 0, ft, m.codes[0])
  assert_true(inline_has_direct_call(inl0.body))
  // Mutual recursion: f1 inlines f2, then stops before re-inlining f1
  let inl1 = inline_small_calls(m, plan, 1, ft, m.codes[1])
  assert_true(inline_has_direct_call(inl1.body))
}

///|
test "inline_pass: skips overridable functions and oversized functions" {
  let ft : FuncType = { params: [I32], results: [I32], }
  // f0 is overridable; f1 has 45 instructions (> 40 limit); f2 calls both
  let big_body : Array[Instr] = [LocalGet(0)]
  for _i = 0; _i < 22; _i = _i + 1 {
    big_body.push(I32Const(1))
    big_body.push(I32Add)
  }
  let m = inline_test_module(
    [ft],
    [0, 0, 0],
    [
      { locals: [], body: [LocalGet(0), I32Const(1), I32Add], },
      { locals: [], body: big_body, },
      { locals: [], body: [LocalGet(0), Call(0), Call(1)], },
    ],
    [
      { name: "ov_helper", kind: Func, index: 0, },
      { name: "entry", kind: Func, index: 2, },
    ],
  )
  let cfg : TranspileConfig = {
    ..TranspileConfig::default("test/inline_skip"),
    override_funcs: ["ov_helper"],
    enable_inline: true,
  }
  let plan = build_module_plan(m, cfg)
  let inl2 = inline_small_calls(m, plan, 2, ft, m.codes[2])
  // Neither f0 (overridable) nor f1 (too big) should be inlined
  assert_eq(inl2.locals.length(), 0)
  assert_eq(inl2.body.length(), 3)
  assert_true(inl2.body[1] is Call(0))
  assert_true(inl2.body[2] is Call(1))
}

///|
test "inline_pass: nested inlining expands 2 levels deep" {
  let ft : FuncType = { params: [I32], results: [I32], }
  // f0(x) = x + 1; f1(x) = f0(x) + 2; f2(x) = f1(x) + 3
  let m = inline_test_module(
    [ft],
    [0, 0, 0],
    [
      { locals: [], body: [LocalGet(0), I32Const(1), I32Add], },
      { locals: [], body: [LocalGet(0), Call(0), I32Const(2), I32Add], },
      { locals: [], body: [LocalGet(0), Call(1), I32Const(3), I32Add], },
    ],
    [{ name: "entry", kind: Func, index: 2, }],
  )
  let cfg : TranspileConfig = {
    ..TranspileConfig::default("test/inline_nested"),
    enable_inline: true,
  }
  let plan = build_module_plan(m, cfg)
  let inl2 = inline_small_calls(m, plan, 2, ft, m.codes[2])
  assert_false(inline_has_direct_call(inl2.body))
  // 2 params allocated (1 for f1, 1 for f0)
  assert_eq(inl2.locals.length(), 2)
}
