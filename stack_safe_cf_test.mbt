///|
/// Stack-safe control-flow traversal regression tests (Phase 25-G).
/// Verifies that deeply nested block, loop, if, and mixed control-flow
/// structures (both valid and invalid) are handled iteratively without stack
/// overflow across all compiler stages (decode, validate, SSA build, SSA
/// verify, SSA simplify, lowering, and MoonBit AST emission).

///|
fn make_single_func_module(
  params : Array[@unwasm.ValType],
  results : Array[@unwasm.ValType],
  body : Array[@unwasm.Instr],
) -> @unwasm.WasmModule {
  {
    types: [{ params, results, }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep", kind: @unwasm.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn build_nested_blocks(
  depth : Int32,
  inner : Array[@unwasm.Instr],
) -> Array[@unwasm.Instr] {
  let mut body = inner
  for _i = 0; _i < depth; _i = _i + 1 {
    body = [@unwasm.Block(@unwasm.Val(@unwasm.I32), body)]
  }
  body
}

///|
fn build_nested_loops(
  depth : Int32,
  inner : Array[@unwasm.Instr],
) -> Array[@unwasm.Instr] {
  let mut body = inner
  for _i = 0; _i < depth; _i = _i + 1 {
    body = [@unwasm.Loop(@unwasm.Val(@unwasm.I32), body)]
  }
  body
}

///|
fn build_nested_ifs(
  depth : Int32,
  inner : Array[@unwasm.Instr],
) -> Array[@unwasm.Instr] {
  let mut body = inner
  for i = 0; i < depth; i = i + 1 {
    body = [
      @unwasm.LocalGet(0),
      @unwasm.If(@unwasm.Val(@unwasm.I32), body, [@unwasm.I32Const(i)]),
    ]
  }
  body
}

///|
fn build_nested_mixed(
  depth : Int32,
  inner : Array[@unwasm.Instr],
) -> Array[@unwasm.Instr] {
  let mut body = inner
  for i = 0; i < depth; i = i + 1 {
    body = match i % 3 {
      0 => [@unwasm.Block(@unwasm.Val(@unwasm.I32), body)]
      1 => [@unwasm.Loop(@unwasm.Val(@unwasm.I32), body)]
      _ =>
        [
          @unwasm.LocalGet(0),
          @unwasm.If(@unwasm.Val(@unwasm.I32), body, [@unwasm.I32Const(i)]),
        ]
    }
  }
  body
}

///|
fn assert_transpile_ok(
  name : String,
  body : Array[@unwasm.Instr],
) -> Unit raise {
  let m = make_single_func_module([@unwasm.I32], [@unwasm.I32], body)
  let out = @unwasm.transpile(m, @unwasm.TranspileConfig::default(name))
  assert_eq(out.stats.ssa_functions, 1)
  assert_true(out.files.length() > 0)
}

///|
fn assert_transpile_err(
  name : String,
  body : Array[@unwasm.Instr],
) -> Unit raise {
  let m = make_single_func_module([@unwasm.I32], [@unwasm.I32], body)
  let mut failed = false
  try {
    let _ = @unwasm.transpile(m, @unwasm.TranspileConfig::default(name))
  } catch {
    _ => failed = true
  }
  assert_true(failed)
}

///|
test "phase25-g: stack-safe valid nested blocks at 255, 256, 257, 512, 513" {
  let depths = [255, 256, 257, 512, 513]
  for d in depths {
    let body = build_nested_blocks(d, [@unwasm.LocalGet(0)])
    assert_transpile_ok("test/deep_block_\{d}", body)
  }
}

///|
test "phase25-g: stack-safe valid nested loops at 255, 256, 257, 512, 513" {
  let depths = [255, 256, 257, 512, 513]
  for d in depths {
    let body = build_nested_loops(d, [@unwasm.LocalGet(0)])
    assert_transpile_ok("test/deep_loop_\{d}", body)
  }
}

///|
test "phase25-g: stack-safe valid nested ifs at 255, 256, 257, 512, 513" {
  let depths = [255, 256, 257, 512, 513]
  for d in depths {
    let body = build_nested_ifs(d, [@unwasm.LocalGet(0)])
    assert_transpile_ok("test/deep_if_\{d}", body)
  }
}

///|
test "phase25-g: stack-safe valid mixed nesting at 255, 256, 257, 512, 513" {
  let depths = [255, 256, 257, 512, 513]
  for d in depths {
    let body = build_nested_mixed(d, [@unwasm.LocalGet(0)])
    assert_transpile_ok("test/deep_mixed_\{d}", body)
  }
}

///|
test "phase25-g: stack-safe valid deep nesting at 1500" {
  assert_transpile_ok(
    "test/deep_block_1500",
    build_nested_blocks(1500, [@unwasm.LocalGet(0)]),
  )
  assert_transpile_ok(
    "test/deep_loop_1500",
    build_nested_loops(1500, [@unwasm.LocalGet(0)]),
  )
  assert_transpile_ok(
    "test/deep_if_1500",
    build_nested_ifs(1500, [@unwasm.LocalGet(0)]),
  )
  assert_transpile_ok(
    "test/deep_mixed_1500",
    build_nested_mixed(1500, [@unwasm.LocalGet(0)]),
  )
}

///|
test "phase25-g: stack-safe invalid deep nesting rejected cleanly" {
  // Innermost instruction produces i64 instead of expected i32.
  let depths = [256, 513, 1500, 5000, 10000]
  for d in depths {
    let body = build_nested_mixed(d, [@unwasm.I64Const(42L)])
    assert_transpile_err("test/deep_invalid_type_\{d}", body)
  }
  // Invalid branch depth exceeding nesting depth.
  let body_br = build_nested_blocks(1500, [
    @unwasm.LocalGet(0),
    @unwasm.Br(2000),
  ])
  assert_transpile_err("test/deep_invalid_br_1500", body_br)
}
