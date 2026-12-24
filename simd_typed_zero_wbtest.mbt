///|
/// Regression test: non-demanded typed lanes must keep their lane type.
/// An untyped `0.0` is inferred as `Double`, so a non-demanded `Float` lane
/// read by a cross-representation consumer (here an i32x4.add over an
/// f32x4.splat value) used to fail to type-check in the generated scalar file.
test "emitter: typed scalar zero literals keep Float/Double lane types" {
  let m : WasmModule = {
    types: [{ params: [], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "f", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [
          V128Const(0x3fc000003fc00000L, 0x3fc000003fc00000L),
          V128Const(0x3f8000003f800000L, 0x3f8000003f800000L),
          V128FloatBin(F32x4, Add),
          V128Const(0x0000000200000001L, 0x0000000400000003L),
          I32x4Bin(Add),
          V128ExtractLane(I32x4, 1),
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let out = transpile(m, {
    ..TranspileConfig::default("emitter/simd_zero"),
    simd_mode: Scalar,
  })
  let scalar = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_true(scalar.contains("Float::reinterpret_from_int(0)"))
  assert_false(scalar.contains("= 0.0\n"))
}
