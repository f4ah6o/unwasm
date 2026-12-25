///|
/// Whitebox stack-safe control-flow stress tests at depths 5000 and 10000
/// (block, loop, if, mixed). Exercises ssa_validate_control_nesting,
/// build_module_plan, build_ssa_func (builder + @ssa.verify) without incurring
/// O(N^2) pretty-printed source indentation at depth 10000.

///|
fn wb_make_deep_module(body : Array[Instr]) -> WasmModule {
  {
    types: [{ params: [I32], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn wb_build_nested(kind : Int32, depth : Int32) -> Array[Instr] {
  let mut body : Array[Instr] = [LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    let k = if kind == 3 { i % 3 } else { kind }
    body = match k {
      0 => [Block(Val(I32), body)]
      1 => [Loop(Val(I32), body)]
      _ => [LocalGet(0), If(Val(I32), body, [I32Const(i)])]
    }
  }
  body
}

///|
test "phase25-g wb: stack-safe validate, build, and verify at depths 5000 and 10000" {
  let depths = [5000, 10000]
  for d in depths {
    for kind = 0; kind < 4; kind = kind + 1 {
      let body = wb_build_nested(kind, d)
      let m = wb_make_deep_module(body)
      ssa_validate_control_nesting(m)
      let plan = build_module_plan(m, TranspileConfig::default("test/deep_wb"))
      let stats = SsaBuildStats::new()
      let (f, _) = build_ssa_func(
        m,
        plan,
        m.types[0],
        m.codes[0],
        [],
        stats,
        false,
      )
      assert_eq(@ssa.verify(f).length(), 0)
    }
  }
}
