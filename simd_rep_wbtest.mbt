///|
/// Step 3 codegen tests: typed lanes (F32x4/F64x2), RepPacked fallback and
/// demand-driven single-lane extraction with trap checks preserved.

///|
test "simd rep codegen: F32x4 uses Float lanes without per-op reinterprets" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Add)]],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_rep_f32"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("let v_2__0 = (p_0__0 + p_1__0)"))
  assert_true(scalar.contains("let v_2__3 = (p_0__3 + p_1__3)"))
  assert_true(!scalar.contains("Float::reinterpret_from_int"))
  // The arithmetic lane lines contain no bit reinterpretation; only the
  // function ABI boundary packs the returned V128.
  for line in scalar.split("\n") {
    if line.contains(" + ") {
      assert_true(!line.contains("reinterpret_as_int"))
    }
  }
}

///|
test "simd rep codegen: F64x2 uses two Double lanes" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0), LocalGet(1), V128FloatBin(F64x2, Mul)]],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_rep_f64"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("let v_2__0 = (p_0__0 * p_1__0)"))
  assert_true(scalar.contains("let v_2__1 = (p_0__1 * p_1__1)"))
  assert_true(!scalar.contains("v_2__2"))
  assert_true(scalar.contains("@simd.f64x2_extract_lane(p_0, 0)"))
}

///|
test "simd rep codegen: unsupported convert falls back to packed V128" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0), V128Convert(F32x4ConvertI32x4S)]],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_rep_packed"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("let v_2 = @simd.f32x4_convert_i32x4_s("))
  assert_true(!scalar.contains("v_2__0"))
  assert_true(scalar.contains("return v_2"))
}

///|
test "simd rep codegen: single-lane extract computes only demanded lane and keeps trap check" {
  let m : WasmModule = {
    types: [{ params: [I32], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [{ min: 1, max: None, is_memory64: false, shared: false, }],
    globals: [],
    tags: [],
    exports: [{ name: "f", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [
          LocalGet(0),
          V128Load({ align: 0, offset: 0, }),
          LocalGet(0),
          V128Load({ align: 0, offset: 0, }),
          I32x4Bin(Add),
          V128ExtractLane(I32x4, 0),
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = transpile_with_ssa(
    m,
    TranspileConfig::default("emitter/simd_rep_lane"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  // Both V128 loads keep their full-width trap check.
  assert_true(scalar.contains("rt.mem.check_v128("))
  // Only lane 0 of each load is read (no +4/+8/+12 lane loads).
  let mut load_lines = 0
  for line in scalar.split("\n") {
    if line.contains("load_i32_unchecked") {
      load_lines = load_lines + 1
      assert_true(!line.contains("+ 4"))
      assert_true(!line.contains("+ 8"))
      assert_true(!line.contains("+ 12"))
    }
  }
  assert_eq(load_lines, 2)
  // The i32x4.add result only computes lane 0; other lanes are zero-bound.
  let mut add_lines = 0
  let mut zero_lane_lines = 0
  for line in scalar.split("\n") {
    if line.contains(" + ") && line.contains("__0 =") {
      add_lines = add_lines + 1
    }
    if line.contains("__1 = 0") ||
      line.contains("__2 = 0") ||
      line.contains("__3 = 0") {
      zero_lane_lines = zero_lane_lines + 1
    }
  }
  assert_eq(add_lines, 1)
  assert_eq(zero_lane_lines, 9)
}

///|
test "simd rep codegen: i32x4.dot_i16x8_s uses Int lane arithmetic, not @simd" {
  let wm = emitter_wb_simd_module([[LocalGet(0), LocalGet(1), V128DotI16x8S]], {})
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/simd_rep_dot"),
    { simplify: ["r01"], verify_each_pass: false, },
  )
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs_scalar.mbt")
  assert_true(scalar.contains("@rt.simd_i16x8_dot_i32(p_0__0, p_1__0)"))
  assert_true(scalar.contains("@rt.simd_i16x8_dot_i32(p_0__3, p_1__3)"))
  assert_true(!scalar.contains("@simd.i32x4_dot_i16x8_s"))
}
