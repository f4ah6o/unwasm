///|
test "parse_args supports batch, both target, threshold, baseline, and diff flags" {
  let res = parse_args([
    "--spec-json-dir", "/tmp/s", "--target", "both", "--filter", "i32, memory", "--jobs",
    "4", "--batch-size", "16", "--external-data-threshold", "0", "--fail-on-target-diff",
    "--baseline", "base.json", "--write-baseline", "out_base.json",
  ])
  match res {
    Ok(a) => {
      assert_eq(a.spec_json_dir, "/tmp/s")
      assert_eq(a.target, "both")
      assert_eq(a.filter, ["i32", "memory"])
      assert_eq(a.jobs, 4)
      assert_eq(a.batch_size, 16)
      assert_eq(a.external_data_threshold, 0)
      assert_eq(a.fail_on_target_diff, true)
      assert_eq(a.baseline, "base.json")
      assert_eq(a.write_baseline, "out_base.json")
    }
    Err(msg) => fail("unexpected error: \{msg}")
  }
}

///|
test "pkg_safe_name normalizes hyphens and leading digits" {
  assert_eq(pkg_safe_name("inline-module_m0"), "inline_module_m0")
  assert_eq(pkg_safe_name("123mod"), "m_123mod")
  assert_eq(pkg_safe_name(""), "m")
}

///|
test "apply_batch_output parses per-module return and trap failures" {
  let r1 = ModuleResult::new("m_ok_m0")
  r1.ret_total = 10
  r1.trap_total = 2
  let r2 = ModuleResult::new("m_bad_m0")
  r2.ret_total = 5
  r2.trap_total = 3
  let combined =
    #|[spec/batch_0] test m_bad_m0/boot/spec_test.mbt:2 ("spec_returns__m_bad_m0") failed: FAILED: SPEC_FAILS[m_bad_m0]=2:L10:add,L12:sub
    #|[spec/batch_0] test m_bad_m0/boot/spec_test.mbt:9 ("panic trap__m_bad_m0__1_L20") failed: panic is expected
    #|Total tests: 7, passed: 5, failed: 2.
  let ok = apply_batch_output(combined, [r1, r2])
  assert_eq(ok, true)
  assert_eq(r1.compile_ok, true)
  assert_eq(r1.ret_pass, 10)
  assert_eq(r1.ret_fail, 0)
  assert_eq(r1.trap_pass, 2)
  assert_eq(r2.compile_ok, true)
  assert_eq(r2.ret_pass, 3)
  assert_eq(r2.ret_fail, 2)
  assert_eq(r2.trap_pass, 2)
  assert_eq(r2.fail_samples, ["L10:add", "L12:sub"])
}

///|
/// native の expected-panic テストは `unsupported: N` として報告され実行されない。
/// `apply_batch_output` は未実行分を pass に数えず、trap から優先的に差し引く。
test "apply_batch_output treats unsupported tests as not passed" {
  let r1 = ModuleResult::new("m1_m0")
  r1.ret_total = 6
  r1.trap_total = 2
  let r2 = ModuleResult::new("m2_m0")
  r2.ret_total = 4
  r2.trap_total = 1
  let combined =
    #|Total tests: 13, passed: 10, failed: 0, unsupported: 3.
  let ok = apply_batch_output(combined, [r1, r2])
  assert_eq(ok, true)
  assert_eq(r1.compile_ok, true)
  assert_eq(r1.ret_pass, 6)
  assert_eq(r1.ret_fail, 0)
  assert_eq(r1.trap_pass, 0)
  assert_eq(r2.compile_ok, true)
  assert_eq(r2.ret_pass, 4)
  assert_eq(r2.trap_pass, 0)
}

///|
/// failed>0 と unsupported>0 の併用では、差し引き上限を pass 数にすることで
/// 失敗分を二重に差し引かない。unsupported が trap の pass を超えた分は ret へ流す。
test "apply_batch_output handles failed plus unsupported and ret spill" {
  let r1 = ModuleResult::new("m1_m0")
  r1.ret_total = 0
  r1.trap_total = 3
  let r2 = ModuleResult::new("m2_m0")
  r2.ret_total = 4
  r2.trap_total = 1
  let combined =
    #|m1_m0/boot/spec_test.mbt:2 ("panic trap__m1_m0__1_L20") failed: panic is expected
    #|Total tests: 13, passed: 4, failed: 1, unsupported: 4.
  let ok = apply_batch_output(combined, [r1, r2])
  assert_eq(ok, true)
  // r1: trap 1 失敗で trap_pass=2、unsupported 2 を差し引いて 0。
  assert_eq(r1.trap_pass, 0)
  assert_eq(r1.ret_pass, 0)
  // 残り unsupported 2: r2 trap_pass=1 を 0 にし、残り 1 を r2 ret_pass 4 -> 3 に差し引く。
  assert_eq(r2.trap_pass, 0)
  assert_eq(r2.ret_pass, 3)
}

///|
test "apply_batch_output treats summary without unsupported marker as zero" {
  let r = ModuleResult::new("m_m0")
  r.ret_total = 3
  r.trap_total = 2
  let combined =
    #|Total tests: 5, passed: 5, failed: 0.
  let ok = apply_batch_output(combined, [r])
  assert_eq(ok, true)
  assert_eq(r.ret_pass, 3)
  assert_eq(r.trap_pass, 2)
}

///|
test "diff_target_reports detects divergences between js and native" {
  let j1 = ModuleResult::new("i32_m0")
  j1.compile_ok = true
  j1.ret_total = 10
  j1.ret_pass = 10
  let n1 = ModuleResult::new("i32_m0")
  n1.compile_ok = true
  n1.ret_total = 10
  n1.ret_pass = 9
  let diffs = diff_target_reports(
    { target: "js", results: [j1], elapsed_ms: 0L, },
    { target: "native", results: [n1], elapsed_ms: 0L, },
  )
  assert_eq(diffs.length(), 1)
  assert_true(diffs[0].contains("i32_m0"))
}

///|
test "check_baseline_ratchet flags regressions and reports improvements" {
  let baseline =
    #|{
    #|  "target": "js",
    #|  "targets": {
    #|    "js": {
    #|      "modules": {
    #|        "a_m0": {"compile_ok": true, "skipped": false, "ret_pass": 10, "ret_active": 10, "trap_pass": 2, "trap_active": 2},
    #|        "b_m0": {"compile_ok": true, "skipped": false, "ret_pass": 5, "ret_active": 6, "trap_pass": 1, "trap_active": 1}
    #|      }
    #|    }
    #|  }
    #|}
  let ra = ModuleResult::new("a_m0")
  ra.compile_ok = true
  ra.ret_pass = 9
  ra.trap_pass = 2
  let rb = ModuleResult::new("b_m0")
  rb.compile_ok = true
  rb.ret_pass = 6
  rb.trap_pass = 1
  match
    check_baseline_ratchet(baseline, [
      { target: "js", results: [ra, rb], elapsed_ms: 0L, },
    ]) {
    Ok((regs, imps)) => {
      assert_eq(regs.length(), 1)
      assert_true(regs[0].contains("a_m0"))
      assert_eq(imps.length(), 1)
      assert_true(imps[0].contains("b_m0"))
    }
    Err(e) => fail("unexpected error: \{e}")
  }
}

///|
test "parse_args supports --strict-f32-snan flag" {
  match parse_args([]) {
    Ok(a) => assert_eq(a.strict_f32_snan, false)
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--strict-f32-snan"]) {
    Ok(a) => assert_eq(a.strict_f32_snan, true)
    Err(msg) => fail("unexpected error: \{msg}")
  }
}

///|
test "is_f32_snan classifies binary32 signaling NaNs accurately" {
  assert_eq(is_f32_snan(0x7FA00000), true) // +nan:0x200000
  assert_eq(is_f32_snan(-6291456), true) // -nan:0x200000 (0xFFA00000)
  assert_eq(is_f32_snan(0x7F820304), true) // +nan:0x20304
  assert_eq(is_f32_snan(0x7FC00000), false) // canonical qNaN
  assert_eq(is_f32_snan(-4194304), false) // -qNaN (0xFFC00000)
  assert_eq(is_f32_snan(0x7F800000), false) // +inf
  assert_eq(is_f32_snan(-8388608), false) // -inf (0xFF800000)
  assert_eq(is_f32_snan(0x3F800000), false) // 1.0f
}

///|
test "fmt_check handles host f32 sNaN quieting only for sNaN and respects strict mode" {
  let f32_snan = Json::object({
    "type": Json::string("f32"),
    "value": Json::string("2141192192"), // 0x7FA00000
  })
  let f32_qnan = Json::object({
    "type": Json::string("f32"),
    "value": Json::string("2143289344"), // 0x7FC00000
  })
  let i32_snan = Json::object({
    "type": Json::string("i32"),
    "value": Json::string("2141192192"), // 0x7FA00000
  })

  // Default mode: f32 sNaN allows host quieting (0x7FA00000 -> 0x7FE00000 = 2145386496)
  match fmt_check("v", f32_snan, [], false) {
    Some(chk) => {
      assert_true(chk.contains("_host_quiets_f32_snan"))
      assert_true(chk.contains("2145386496"))
    }
    None => fail("expected check")
  }
  // Strict mode: no quieting fallback
  match fmt_check("v", f32_snan, [], true) {
    Some(chk) => assert_eq(chk, "(v.reinterpret_as_int() == 2141192192)")
    None => fail("expected check")
  }
  // qNaN: never uses quieting fallback
  match fmt_check("v", f32_qnan, [], false) {
    Some(chk) => assert_eq(chk, "(v.reinterpret_as_int() == 2143289344)")
    None => fail("expected check")
  }
  // i32 expected with matching f32 sNaN arg (e.g., i32.reinterpret_f32)
  match fmt_check("v", i32_snan, [f32_snan], false) {
    Some(chk) => {
      assert_true(chk.contains("_host_quiets_f32_snan"))
      assert_true(chk.contains("2145386496"))
    }
    None => fail("expected check")
  }
  // i32 expected without matching f32 sNaN arg stays strictly bit-exact
  match fmt_check("v", i32_snan, [], false) {
    Some(chk) => assert_eq(chk, "(v == 2141192192)")
    None => fail("expected check")
  }
}

///|
test "parse_args supports --ssa off|on|strict and rejects invalid values" {
  match parse_args([]) {
    Ok(a) => assert_eq(a.ssa, "off")
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--ssa", "on"]) {
    Ok(a) => assert_eq(a.ssa, "on")
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--ssa", "strict"]) {
    Ok(a) => assert_eq(a.ssa, "strict")
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--ssa", "bogus"]) {
    Ok(_) => fail("expected error for invalid --ssa value")
    Err(msg) => assert_true(msg.contains("--ssa"))
  }
  match parse_args(["--ssa"]) {
    Ok(_) => fail("expected error for missing --ssa value")
    Err(msg) => assert_true(msg.contains("--ssa"))
  }
}

///|
test "ssa_options_for maps CLI modes to SsaOptions" {
  let off = ssa_options_for("off")
  match off.mode {
    @w2m.SsaMode::Legacy => ()
    _ => fail("off must map to Legacy")
  }
  assert_eq(off.strict, false)
  assert_eq(off.simplify.length(), 0)
  let on = ssa_options_for("on")
  match on.mode {
    @w2m.SsaMode::SsaOn => ()
    _ => fail("on must map to SsaOn")
  }
  assert_eq(on.strict, false)
  assert_eq(on.simplify.length(), 0)
  let strict = ssa_options_for("strict")
  match strict.mode {
    @w2m.SsaMode::SsaOn => ()
    _ => fail("strict must map to SsaOn")
  }
  assert_eq(strict.strict, true)
  assert_eq(strict.simplify.length(), 0)
}

///|
fn test_json_v128(lane_type : String, lanes : Array[String]) -> Json {
  Json::object({
    "type": Json::string("v128"),
    "lane_type": Json::string(lane_type),
    "value": Json::array(lanes.map(fn(s) { Json::string(s) })),
  })
}

///|
test "command_expected_has_multivalue_v128 detects v128 in multi-value expectations" {
  let single : Map[String, Json] = {
    "expected": Json::array([test_json_v128("i32", ["0", "0", "0", "0"])]),
  }
  assert_eq(command_expected_has_multivalue_v128(single), false)
  let multi : Map[String, Json] = {
    "expected": Json::array([
      Json::object({ "type": Json::string("i32"), "value": Json::string("1") }),
      test_json_v128("i32", ["0", "0", "0", "0"]),
    ]),
  }
  assert_eq(command_expected_has_multivalue_v128(multi), true)
  let multi_scalar : Map[String, Json] = {
    "expected": Json::array([
      Json::object({ "type": Json::string("i32"), "value": Json::string("1") }),
      Json::object({ "type": Json::string("i64"), "value": Json::string("2") }),
    ]),
  }
  assert_eq(command_expected_has_multivalue_v128(multi_scalar), false)
}

///|
test "fmt_arg v128 builds little-endian i32x4_const for every lane type" {
  let cases : Array[(String, Array[String], String)] = [
    (
      "i8",
      [
        "1", "2", "3", "4", "255", "0", "0", "0", "16", "17", "18", "19", "0", "0",
        "0", "128",
      ],
      "@simd.i32x4_const(0x04030201U, 0x000000ffU, 0x13121110U, 0x80000000U)",
    ),
    (
      "i16",
      ["1", "2", "65535", "0", "256", "512", "0", "32768"],
      "@simd.i32x4_const(0x00020001U, 0x0000ffffU, 0x02000100U, 0x80000000U)",
    ),
    (
      "i32",
      ["0", "1", "4294967295", "2147483648"],
      "@simd.i32x4_const(0x00000000U, 0x00000001U, 0xffffffffU, 0x80000000U)",
    ),
    (
      "i64",
      ["1", "18446744073709551615"],
      "@simd.i32x4_const(0x00000001U, 0x00000000U, 0xffffffffU, 0xffffffffU)",
    ),
    (
      "f32",
      ["1065353216", "2147483648", "2139095040", "2143289344"],
      "@simd.i32x4_const(0x3f800000U, 0x80000000U, 0x7f800000U, 0x7fc00000U)",
    ),
    (
      "f64",
      ["4607182418800017408", "9223372036854775808"],
      "@simd.i32x4_const(0x00000000U, 0x3ff00000U, 0x00000000U, 0x80000000U)",
    ),
  ]
  for c in cases {
    let (lane_type, lanes, expected) = c
    match fmt_arg(test_json_v128(lane_type, lanes)) {
      Some(actual) => assert_eq(actual, expected)
      None => fail("expected v128 arg for \{lane_type}")
    }
  }
}

///|
test "fmt_arg v128 rejects wrong lane count, unknown lane type, and non-numeric lanes" {
  match fmt_arg(test_json_v128("i32", ["1", "2", "3"])) {
    Some(_) => fail("wrong lane count must be rejected")
    None => ()
  }
  match fmt_arg(test_json_v128("i7", ["1"])) {
    Some(_) => fail("unknown lane type must be rejected")
    None => ()
  }
  match
    fmt_arg(
      test_json_v128("i8", [
        "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14",
        "15", "256",
      ]),
    ) {
    Some(_) => fail("out-of-range lane must be rejected")
    None => ()
  }
  match fmt_arg(test_json_v128("f32", ["nan:canonical", "0", "0", "0"])) {
    Some(_) => fail("nan pattern must not be an argument")
    None => ()
  }
}

///|
test "fmt_check v128 compares every integer lane with unsigned bit patterns" {
  let i8 = test_json_v128("i8", [
    "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15",
    "255",
  ])
  match fmt_check("v", i8, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i8x16_extract_lane_u(v, 0) == 1U && @simd.i8x16_extract_lane_u(v, 1) == 2U && @simd.i8x16_extract_lane_u(v, 2) == 3U && @simd.i8x16_extract_lane_u(v, 3) == 4U && @simd.i8x16_extract_lane_u(v, 4) == 5U && @simd.i8x16_extract_lane_u(v, 5) == 6U && @simd.i8x16_extract_lane_u(v, 6) == 7U && @simd.i8x16_extract_lane_u(v, 7) == 8U && @simd.i8x16_extract_lane_u(v, 8) == 9U && @simd.i8x16_extract_lane_u(v, 9) == 10U && @simd.i8x16_extract_lane_u(v, 10) == 11U && @simd.i8x16_extract_lane_u(v, 11) == 12U && @simd.i8x16_extract_lane_u(v, 12) == 13U && @simd.i8x16_extract_lane_u(v, 13) == 14U && @simd.i8x16_extract_lane_u(v, 14) == 15U && @simd.i8x16_extract_lane_u(v, 15) == 255U)",
      )
    None => fail("expected i8x16 check")
  }
  let i16 = test_json_v128("i16", [
    "0", "1", "65535", "2", "3", "4", "32768", "5",
  ])
  match fmt_check("v", i16, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i16x8_extract_lane_u(v, 0) == 0U && @simd.i16x8_extract_lane_u(v, 1) == 1U && @simd.i16x8_extract_lane_u(v, 2) == 65535U && @simd.i16x8_extract_lane_u(v, 3) == 2U && @simd.i16x8_extract_lane_u(v, 4) == 3U && @simd.i16x8_extract_lane_u(v, 5) == 4U && @simd.i16x8_extract_lane_u(v, 6) == 32768U && @simd.i16x8_extract_lane_u(v, 7) == 5U)",
      )
    None => fail("expected i16x8 check")
  }
  let i32 = test_json_v128("i32", ["0", "1", "4294967295", "2147483648"])
  match fmt_check("v", i32, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i32x4_extract_lane(v, 0) == 0U && @simd.i32x4_extract_lane(v, 1) == 1U && @simd.i32x4_extract_lane(v, 2) == 4294967295U && @simd.i32x4_extract_lane(v, 3) == 2147483648U)",
      )
    None => fail("expected i32x4 check")
  }
  let i64 = test_json_v128("i64", ["0", "18446744073709551615"])
  match fmt_check("v", i64, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i64x2_extract_lane(v, 0) == 0UL && @simd.i64x2_extract_lane(v, 1) == 18446744073709551615UL)",
      )
    None => fail("expected i64x2 check")
  }
}

///|
test "fmt_check v128 handles f32/f64 normal bits and nan:canonical/nan:arithmetic" {
  let f32_normal = test_json_v128("f32", [
    "1065353216", "2147483648", "2139095040", "0",
  ])
  match fmt_check("v", f32_normal, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i32x4_extract_lane(v, 0) == 1065353216U && @simd.i32x4_extract_lane(v, 1) == 2147483648U && @simd.i32x4_extract_lane(v, 2) == 2139095040U && @simd.i32x4_extract_lane(v, 3) == 0U)",
      )
    None => fail("expected f32x4 normal check")
  }
  let f32_nans = test_json_v128("f32", [
    "nan:canonical", "nan:arithmetic", "1065353216", "nan:canonical",
  ])
  match fmt_check("v", f32_nans, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(((@simd.i32x4_extract_lane(v, 0) & 0x7FFFFFFFU) == 0x7FC00000U) && ((@simd.i32x4_extract_lane(v, 1) & 0x7FC00000U) == 0x7FC00000U) && @simd.i32x4_extract_lane(v, 2) == 1065353216U && ((@simd.i32x4_extract_lane(v, 3) & 0x7FFFFFFFU) == 0x7FC00000U))",
      )
    None => fail("expected f32x4 nan check")
  }
  let f64_normal = test_json_v128("f64", [
    "4607182418800017408", "9223372036854775808",
  ])
  match fmt_check("v", f64_normal, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(@simd.i64x2_extract_lane(v, 0) == 4607182418800017408UL && @simd.i64x2_extract_lane(v, 1) == 9223372036854775808UL)",
      )
    None => fail("expected f64x2 normal check")
  }
  let f64_nans = test_json_v128("f64", ["nan:canonical", "nan:arithmetic"])
  match fmt_check("v", f64_nans, [], false) {
    Some(chk) =>
      assert_eq(
        chk, "(((@simd.i64x2_extract_lane(v, 0) & 0x7FFFFFFFFFFFFFFFUL) == 0x7FF8000000000000UL) && ((@simd.i64x2_extract_lane(v, 1) & 0x7FF8000000000000UL) == 0x7FF8000000000000UL))",
      )
    None => fail("expected f64x2 nan check")
  }
}

///|
test "fmt_check v128 rejects malformed expectations instead of passing them" {
  match fmt_check("v", test_json_v128("i32", ["1", "2", "3"]), [], false) {
    Some(_) => fail("wrong lane count must be rejected")
    None => ()
  }
  match
    fmt_check(
      "v",
      test_json_v128("f32", ["nan:bogus", "0", "0", "0"]),
      [],
      false,
    ) {
    Some(_) => fail("unknown nan pattern must be rejected")
    None => ()
  }
  match
    fmt_check(
      "v",
      test_json_v128("i8", [
        "256", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0", "0",
        "0",
      ]),
      [],
      false,
    ) {
    Some(_) => fail("out-of-range lane must be rejected")
    None => ()
  }
}

///|
test "boot_pkg_with_simd_test adds @simd import and experimental options" {
  let pkg = "import {\n  \"spec/batch_0/m0/rt\" @rt,\n  \"spec/batch_0/m0/chunk_000\" @chunk_000,\n}\n"
  let expected = "import {\n  \"spec/batch_0/m0/rt\" @rt,\n  \"spec/batch_0/m0/chunk_000\" @chunk_000,\n  \"moonbitlang/core/simd\" @simd,\n}\n\noptions(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\nwarnings = \"-1-2-10-14-15-29-37\"\n"
  assert_eq(boot_pkg_with_simd_test(pkg), expected)
  assert_eq(
    test_code_uses_simd("let v = @simd.i32x4_const(0U, 0U, 0U, 0U)"),
    true,
  )
  assert_eq(test_code_uses_simd("let x = 1"), false)
}

///|
test "boot_pkg_with_simd_test is idempotent when @simd is already configured" {
  let pkg = "import {\n  \"spec/batch_0/m0/rt\" @rt,\n  \"spec/batch_0/m0/chunk_000\" @chunk_000,\n  \"moonbitlang/core/simd\" @simd,\n}\n\noptions(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\nwarnings = \"-alert_experimental\"\n"
  assert_eq(boot_pkg_with_simd_test(pkg), pkg)
}

///|
test "aggregate_report collects skip reasons and clone_base preserves them" {
  let r = ModuleResult::new("m_m0")
  r.ret_total = 2
  r.ret_pass = 1
  r.record_ret_skip("multivalue-v128")
  r.trap_total = 1
  r.record_trap_skip("arg-v128-unsupported")
  let c = r.clone_base()
  assert_eq(c.ret_skip, 1)
  assert_eq(c.ret_skip_reasons, ["multivalue-v128"])
  assert_eq(c.trap_skip_reasons, ["arg-v128-unsupported"])
  let st = aggregate_report({ target: "native", results: [r], elapsed_ms: 0L, })
  assert_eq(st.ret_skip, 1)
  assert_eq(st.ret_skip_reasons.length(), 1)
  assert_eq(st.ret_skip_reasons[0], ("multivalue-v128", 1))
  assert_eq(st.trap_skip_reasons[0], ("arg-v128-unsupported", 1))
}

///|
test "parse_args supports --check-negative and --negative-details" {
  match parse_args([]) {
    Ok(a) => {
      assert_eq(a.check_negative, false)
      assert_eq(a.negative_details, false)
    }
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--check-negative", "--negative-details"]) {
    Ok(a) => {
      assert_eq(a.check_negative, true)
      assert_eq(a.negative_details, true)
    }
    Err(msg) => fail("unexpected error: \{msg}")
  }
  match parse_args(["--negative-details"]) {
    Ok(a) => {
      assert_eq(a.check_negative, false)
      assert_eq(a.negative_details, true)
    }
    Err(msg) => fail("unexpected error: \{msg}")
  }
}

///|
test "negative_kind_label maps the three negative check outcomes" {
  assert_eq(negative_kind_label(0), "decode-reject")
  assert_eq(negative_kind_label(1), "transpile-reject")
  assert_eq(negative_kind_label(2), "accepted")
}

///|
test "format_negative_detail includes kind, location, expected text and error" {
  assert_eq(
    format_negative_detail(
      "simd_lane/simd_lane.24.wasm", 112, "invalid lane index", 0, "invalid lane index 16 at 45",
    ),
    "[decode-reject] simd_lane/simd_lane.24.wasm (L112, expected \"invalid lane index\"): invalid lane index 16 at 45",
  )
  assert_eq(
    format_negative_detail(
      "simd_align/simd_align.44.wasm", 54, "alignment must not be larger than natural",
      1, "invalid wasm: alignment must not be larger than natural alignment: v128.load align=32 (natural max 4) (function #0)",
    ),
    "[transpile-reject] simd_align/simd_align.44.wasm (L54, expected \"alignment must not be larger than natural\"): invalid wasm: alignment must not be larger than natural alignment: v128.load align=32 (natural max 4) (function #0)",
  )
  // accepted（負例として失敗）はエラー文言を付けず、line が無ければ L 表示を省く。
  assert_eq(
    format_negative_detail(
      "simd_load/simd_load.19.wasm", 0, "type mismatch", 2, "ignored",
    ),
    "[accepted] simd_load/simd_load.19.wasm (expected \"type mismatch\")",
  )
}

///|
test "negative_case_label strips the spec_json_dir prefix and keeps others" {
  assert_eq(
    negative_case_label(
      "/tmp/spec_json", "/tmp/spec_json/simd_align/simd_align.44.wasm",
    ),
    "simd_align/simd_align.44.wasm",
  )
  assert_eq(
    negative_case_label(
      "/tmp/spec_json/", "/tmp/spec_json/simd_align/simd_align.44.wasm",
    ),
    "simd_align/simd_align.44.wasm",
  )
  assert_eq(
    negative_case_label(
      "/tmp/spec_json", "/other/simd_align/simd_align.44.wasm",
    ),
    "/other/simd_align/simd_align.44.wasm",
  )
  assert_eq(
    negative_case_label("", "/tmp/spec_json/simd_align/simd_align.44.wasm"),
    "/tmp/spec_json/simd_align/simd_align.44.wasm",
  )
}
