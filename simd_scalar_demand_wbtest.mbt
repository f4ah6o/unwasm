///|
/// Root whitebox checks for the scalar SIMD demand path: a single demanded
/// lane must not weaken the 16-byte v128.load bounds check, an unselected
/// `if` arm must not evaluate its load, and `select` must evaluate (and
/// bounds-check) both operands. Also pins the bit-level f32x4 abs/neg lowering
/// used to preserve NaN payloads and the sign of zero.

///|
fn e_simd_scalar_wb_func(
  params : Array[ValType],
  results : Array[ValType],
  has_memory : Bool,
  body : Array[Instr],
) -> WasmModule {
  let memories : Array[Limits] = if has_memory {
    [{ min: 1, max: None, is_memory64: false, shared: false, }]
  } else {
    []
  }
  {
    types: [{ params, results, }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories,
    globals: [],
    tags: [],
    exports: [{ name: "f", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn e_simd_scalar_wb_text(
  m : WasmModule,
  name : String,
) -> String raise TranspileError {
  let out = transpile(m, {
    ..TranspileConfig::default(name),
    simd_mode: Scalar,
  })
  emitter_wb_get(out.files, "chunk_000/funcs.mbt")
}

///|
test "simd scalar demand: one demanded lane keeps the 16-byte v128.load check" {
  let m = e_simd_scalar_wb_func([I32], [I32], true, [
    LocalGet(0),
    V128Load({ align: 4, offset: 0, }),
    V128ExtractLane(I32x4, 1),
  ])
  let s = e_simd_scalar_wb_text(m, "emitter/e_simd_load16")
  assert_true(s.contains("_w2m_mem_lim_16 = _w2m_mem_len - 16"))
  assert_true(
    s.contains(
      "if p_0.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds memory access\")\n  }",
    ),
  )
  assert_true(s.contains("rt.mem.load_i32_unchecked(_s_0 + 4)"))
}

///|
test "simd scalar demand: unselected if arm does not evaluate its load" {
  let m = e_simd_scalar_wb_func([I32, I32], [I32], true, [
    LocalGet(0),
    If(Val(V128), [LocalGet(1), V128Load({ align: 4, offset: 0, })], [
      V128Const(0x0000000800000007L, 0x0000000a00000009L),
    ]),
    V128ExtractLane(I32x4, 1),
  ])
  let s = e_simd_scalar_wb_text(m, "emitter/e_simd_ifload")
  // The bounds check is emitted inside the selected arm, after the branch
  // condition; the else arm only materialises the constant lanes.
  assert_true(
    s.contains(
      "if p_0 != 0 {\n    if p_1.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint() {\n      abort(\"wasm trap: out of bounds memory access\")\n    }",
    ),
  )
  assert_true(s.contains("let _s_2 = 8"))
}

///|
test "simd scalar demand: select keeps both operand loads and their checks" {
  let m = e_simd_scalar_wb_func([I32, I32, I32], [I32], true, [
    LocalGet(1),
    V128Load({ align: 4, offset: 0, }),
    LocalGet(2),
    V128Load({ align: 4, offset: 0, }),
    LocalGet(0),
    Select(Some([V128])),
    V128ExtractLane(I32x4, 1),
  ])
  let s = e_simd_scalar_wb_text(m, "emitter/e_simd_selectload")
  assert_true(
    s.contains(
      "if p_1.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint() {",
    ),
  )
  assert_true(
    s.contains(
      "if p_2.reinterpret_as_uint() > _w2m_mem_lim_16.reinterpret_as_uint() {",
    ),
  )
  // Both loads are emitted before the select itself.
  assert_true(s.contains("if p_0 != 0 { @simd.i32x4_const("))
}

///|
test "simd scalar demand: f32x4 abs/neg preserve NaN payload and signed zero bits" {
  let abs_m = e_simd_scalar_wb_func([I32], [I32], true, [
    LocalGet(0),
    V128Load({ align: 4, offset: 0, }),
    V128FloatUn(F32x4, Abs),
    V128ExtractLane(I32x4, 0),
  ])
  let abs_s = e_simd_scalar_wb_text(abs_m, "emitter/e_simd_abs_nan")
  assert_true(abs_s.contains("& 0x7fffffff"))
  assert_false(abs_s.contains("reinterpret_from_int"))

  let neg_m = e_simd_scalar_wb_func([I32], [I32], true, [
    LocalGet(0),
    V128Load({ align: 4, offset: 0, }),
    V128FloatUn(F32x4, Neg),
    V128ExtractLane(I32x4, 0),
  ])
  let neg_s = e_simd_scalar_wb_text(neg_m, "emitter/e_simd_neg_nan")
  assert_true(neg_s.contains("^ -2147483648"))
}
