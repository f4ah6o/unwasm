///|
test "sha256 matches NIST test vectors" {
  assert_eq(
    sha256_hex(b""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    sha256_hex(b"abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
}

///|
test "parse_args rejects unknown, empty, and duplicate flags" {
  assert_true(parse_args(["rt", "--oracle", "engine,wasm5"]) is Ok(_))
  assert_true(parse_args(["rt", "--oracle", "unknown"]) is Err(_))
  assert_true(parse_args(["rt", "--oracle", ""]) is Err(_))
  assert_true(parse_args(["rt", "--oracle", "engine,engine"]) is Err(_))
  assert_true(parse_args(["rt", "--modes", "off,off"]) is Err(_))
  assert_true(parse_args(["rt", "--modes", "invalid"]) is Err(_))
  assert_true(parse_args(["rt", "--targets", "js,js"]) is Err(_))
  assert_true(parse_args(["rt", "--targets", "c"]) is Err(_))
  assert_true(parse_args(["rt", "--suite", "bogus"]) is Err(_))
}

///|
test "typed corpus generator is deterministic and produces 128+ unique shapes" {
  assert_eq(count_legacy_v17_unique_bodies(), 57)
  let c1 = generate_typed_corpus(128)
  let c2 = generate_typed_corpus(128)
  assert_eq(c1.length(), 128)
  assert_eq(c2.length(), 128)
  let seen_body : Map[String, Bool] = Map([])
  let seen_shape : Map[String, Bool] = Map([])
  for i = 0; i < 128; i = i + 1 {
    assert_eq(c1[i].name, c2[i].name)
    assert_eq(c1[i].mbt_body, c2[i].mbt_body)
    seen_body[c1[i].canonical] = true
    seen_shape[c1[i].op_shape] = true
  }
  assert_eq(seen_body.length(), 128)
  assert_eq(seen_shape.length(), 128)
}

///|
test "shrink_candidates strictly reduce AST node count" {
  let c = generate_typed_corpus(1)
  let e = c[0].expr
  assert_true(e.nodes() >= 8)
  assert_true(e.contains_lnot())
  let cands = e.shrink_candidates()
  assert_true(cands.length() > 0)
  let mut found_smaller_with_lnot = false
  for cand in cands {
    assert_true(cand.nodes() < e.nodes())
    if cand.contains_lnot() {
      found_smaller_with_lnot = true
    }
  }
  assert_true(found_smaller_with_lnot)
}

///|
test "parse_case_json_strict rejects malformed, legacy, and invalid schemas" {
  assert_true(parse_case_json_strict("not json") is Err(_))
  // Legacy schema without schema_version
  assert_true(
    parse_case_json_strict("{\"case_id\":\"moonc_0\",\"suite\":\"smoke\"}")
    is Err(_),
  )
  // Unknown schema_version
  assert_true(
    parse_case_json_strict("{\"schema_version\":99,\"case_id\":\"x\"}")
    is Err(_),
  )
  // 0 targets rejected
  let zero_targets = build_case_json(
    "c0",
    "smoke",
    "x",
    "a.wasm",
    sha256_hex(b""),
    "f",
    1,
    [],
    false,
    ["engine"],
    ["off"],
    [],
    { status: "ok", value: "i32:0x00000000", host_calls: 0, },
  ).stringify()
  assert_true(parse_case_json_strict(zero_targets) is Err(_))
  // Valid v2 case passes
  let valid = build_case_json(
    "c0",
    "smoke",
    "x",
    "a.wasm",
    sha256_hex(b""),
    "f",
    1,
    ["i64:0x0000000000000000"],
    false,
    ["engine", "wasm5"],
    ["off", "recover"],
    ["js", "native"],
    { status: "ok", value: "i32:0x00000040", host_calls: 0, },
  ).stringify()
  assert_true(parse_case_json_strict(valid) is Ok(_))
}
