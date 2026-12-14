///|
test "parallel transfer captures overlapping multi-value sources before assignment" {
  let out = StringBuilder()
  render_region(out, [ParallelCopy(1, 0, [I32, I32, F64])])
  assert_eq(
    out.to_string(),
    "let _br_0 = s_i32_1\nlet _br_1 = s_i32_2\nlet _br_2 = s_f64_3\ns_i32_0 = _br_0\ns_i32_1 = _br_1\ns_f64_2 = _br_2\n",
  )
}

///|
test "parallel transfer preserves a source overwritten by the first destination" {
  let out = StringBuilder()
  render_region(out, [ParallelCopy(0, 1, [I32, I32])])
  assert_eq(
    out.to_string(),
    "let _br_0 = s_i32_0\nlet _br_1 = s_i32_1\ns_i32_1 = _br_0\ns_i32_2 = _br_1\n",
  )
}
