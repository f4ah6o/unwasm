///|
test "comparator rejects 1-bit diff, trap-kind diff, timeout, and status diff" {
  let ok_a : EvalResult = { status: "ok", value: "i32:0x00000040", }
  let ok_b : EvalResult = { status: "ok", value: "i32:0x00000041", }
  let trap_div : EvalResult = { status: "trap", value: "trap:divide_by_zero", }
  let trap_oob : EvalResult = { status: "trap", value: "trap:out_of_bounds", }
  let timeout_res : EvalResult = { status: "timeout", value: "", }

  assert_eq(compare_results(ok_a, ok_a).verdict, "pass")
  assert_eq(compare_results(ok_a, ok_b).verdict, "mismatch")
  assert_eq(compare_results(ok_a, ok_b).diff_kind, "value_bit_mismatch")
  assert_eq(compare_results(trap_div, trap_oob).verdict, "mismatch")
  assert_eq(compare_results(trap_div, trap_oob).diff_kind, "trap_kind_mismatch")
  assert_eq(compare_results(ok_a, trap_div).verdict, "mismatch")
  assert_eq(compare_results(ok_a, trap_div).diff_kind, "status_mismatch")
  assert_eq(compare_results(ok_a, timeout_res).verdict, "timeout")
}

///|
test "hex_i32 and hex_i64 format fixed-width bit patterns" {
  assert_eq(hex_i32(0), "i32:0x00000000")
  assert_eq(hex_i32(-1), "i32:0xffffffff")
  assert_eq(hex_i64(0L), "i64:0x0000000000000000")
  assert_eq(hex_i64(-1L), "i64:0xffffffffffffffff")
}

///|
test "parse_args rejects empty targets and unknown flags" {
  assert_true(parse_args(["roundtrip", "--targets", ""]) is Err(_))
  assert_true(parse_args(["roundtrip", "--unknown-flag"]) is Err(_))
  assert_true(parse_args(["roundtrip", "--suite", "bogus"]) is Err(_))
  assert_true(
    parse_args(["roundtrip", "--suite", "smoke", "--targets", "js,native,wasm"])
    is Ok(_),
  )
}
