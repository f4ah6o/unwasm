///|
/// Phase 19 Agent A: Wasm → SSA → 生成コードの実変換テスト（需要ビット・
/// 需要レーン）。手書き Wasm の小さい fixture を strict SSA で変換し、
/// `demand` ON/OFF の生成コードと統計を比較する。実行意味論は
/// internal/moon_backend/demand_wbtest.mbt の lower テストと親の e2e が担う。

///|
test "demand e2e: i32.wrap_i64 chain narrows i64 add/mul to Int" {
  // (i64) -> i32: i32.wrap_i64((p0 + 5) * 3)
  let bytes = ssa_test_wasm([0x7E], [0x7F], [0], [
    0x20, 0, 0x42, 5, 0x7C, 0x42, 3, 0x7E, 0xA7,
  ])
  let off = ssa_test_ssa_rules(bytes, [])
  let on = ssa_test_ssa_rules(bytes, ["demand"])
  assert_eq(off.stats.ssa_simplify_applied, [])
  assert_eq(on.stats.ssa_simplify_applied, [("demand", 5)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  let off_f = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_f = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_f.contains("let v_1 = 5L"))
  assert_true(off_f.contains("let v_2 = p_0 + v_1"))
  assert_true(off_f.contains("let v_5 = v_4.to_int()"))
  assert_false(on_f.contains("5L"))
  assert_false(on_f.contains("let v_1 ="))
  assert_false(on_f.contains("let v_2 ="))
  assert_true(on_f.contains("let v_5 = (p_0.to_int() + 5) * 3"))
  // SSA IR は変更しない（dump は ON/OFF で同一）。
  assert_eq(on.ssa_dump, off.ssa_dump)
}

///|
test "demand e2e: i32x4 splat/add/extract lowers to scalar Int" {
  // (i32, i32) -> i32: i32x4.extract_lane 2 (i32x4.add(splat(p0), splat(p1)))
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0xFD, 0x11, 0x20, 1, 0xFD, 0x11, 0xFD, 0xAE, 0x01, 0xFD, 0x1B, 0x02,
  ])
  let off = ssa_test_ssa_rules(bytes, [])
  let on = ssa_test_ssa_rules(bytes, ["demand"])
  assert_eq(on.stats.ssa_simplify_applied, [("demand", 4)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  let off_f = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_f = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_f.contains("@simd.i32x4_splat"))
  assert_true(off_f.contains("@simd.i32x4_add"))
  assert_false(on_f.contains("@simd"))
  assert_true(on_f.contains("let v_5 = p_0 + p_1"))
  assert_eq(on.ssa_dump, off.ssa_dump)
}

///|
test "demand e2e: f32x4 arithmetic chain stays scalar Float" {
  // (f32, f32, f32) -> f32: extract_lane 1 ((splat(p0) * splat(p1)) + splat(p2))
  let bytes = ssa_test_wasm([0x7D, 0x7D, 0x7D], [0x7D], [0], [
    0x20, 0, 0xFD, 0x13, 0x20, 1, 0xFD, 0x13, 0xFD, 0xE6, 0x01, 0x20, 2, 0xFD, 0x13,
    0xFD, 0xE4, 0x01, 0xFD, 0x1F, 0x01,
  ])
  let off = ssa_test_ssa_rules(bytes, [])
  let on = ssa_test_ssa_rules(bytes, ["demand"])
  assert_eq(on.stats.ssa_simplify_applied, [("demand", 6)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  let off_f = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_f = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_f.contains("@simd.f32x4_mul"))
  assert_true(off_f.contains("@simd.f32x4_add"))
  assert_false(on_f.contains("@simd"))
  assert_true(on_f.contains("((p_0 * p_1) + p_2)"))
  assert_eq(on.ssa_dump, off.ssa_dump)
}

///|
test "demand e2e: unsupported f32x4.sqrt is rejected and keeps output" {
  // (f32) -> f32: extract_lane 0 (f32x4.sqrt(splat(p0)))
  let bytes = ssa_test_wasm([0x7D], [0x7D], [0], [
    0x20, 0, 0xFD, 0x13, 0xFD, 0xE3, 0x01, 0xFD, 0x1F, 0x00,
  ])
  let off = ssa_test_ssa_rules(bytes, [])
  let on = ssa_test_ssa_rules(bytes, ["demand"])
  assert_eq(on.stats.ssa_simplify_applied, [])
  assert_eq(on.stats.ssa_simplify_rejected, [("demand:lanes-unsupported", 1)])
  assert_eq(
    ssa_test_find(on.files, "chunk_000/funcs.mbt"),
    ssa_test_find(off.files, "chunk_000/funcs.mbt"),
  )
}
