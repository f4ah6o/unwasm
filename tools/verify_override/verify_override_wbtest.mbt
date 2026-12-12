///|
fn make_test_wasm(sections : Array[(Int32, Array[Int32])]) -> Bytes {
  let out : Array[Byte] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    out.push(payload.length().to_byte())
    for b in payload {
      out.push(b.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
fn build_mix_wasm() -> Bytes {
  // export "mix"(x: i32, y: i32) -> i32: ((x * 33) ^ y) + 7
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let export_sec = [1, 3, 0x6D, 0x69, 0x78, 0x00, 0]
  let body = [0, 0x20, 0, 0x41, 33, 0x6C, 0x20, 1, 0x73, 0x41, 7, 0x6A, 0x0B]
  let code_sec : Array[Int32] = [1, body.length()]
  for b in body {
    code_sec.push(b)
  }
  make_test_wasm([(1, type_sec), (3, func_sec), (7, export_sec), (10, code_sec)])
}

///|
fn build_mem_store_wasm() -> Bytes {
  // 1 page linear memory
  // export "write_and_read"(idx: i32, val: i32) -> i32:
  //   let a = (idx & 15) << 2
  //   store_i32(a, val)
  //   return load_i32(a) + 1
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  // "write_and_read" (14 bytes)
  let export_sec = [
    1, 14, 0x77, 0x72, 0x69, 0x74, 0x65, 0x5F, 0x61, 0x6E, 0x64, 0x5F, 0x72, 0x65,
    0x61, 0x64, 0x00, 0,
  ]
  // 1 local i32 (l_2)
  let body = [
    1, 1, 0x7F, 0x20, 0, 0x41, 15, 0x71, 0x41, 2, 0x74, 0x22, 2, 0x20, 1, 0x36, 2,
    0, 0x20, 2, 0x28, 2, 0, 0x41, 1, 0x6A, 0x0B,
  ]
  let code_sec : Array[Int32] = [1, body.length()]
  for b in body {
    code_sec.push(b)
  }
  make_test_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
}

///|
test "tier2: emit Lean 4 BitVec and SMT-LIB2 QF_BV equivalence specs" {
  let wasm = build_mix_wasm()
  let m = @w2m.decode(wasm)
  let info = resolve_target_func(m, "mix").unwrap()
  assert_eq(info.def_idx, 0)

  let lean = emit_lean4_spec(m, info.def_idx, "mix")
  assert_true(lean.fully_modeled)
  assert_true(lean.code.contains("import Std.Tactic.BVDecide"))
  assert_true(lean.code.contains("def mix_spec"))
  assert_true(lean.code.contains("theorem mix_override_equiv"))
  assert_true(lean.code.contains("bv_decide"))

  let smt2 = emit_smt2_spec(m, info.def_idx, "mix")
  assert_true(smt2.fully_modeled)
  assert_true(smt2.code.contains("(set-logic QF_BV)"))
  assert_true(smt2.code.contains("(bvmul p_0 (_ bv33 32))"))
  assert_true(smt2.code.contains("(assert (distinct mix_spec mix_override))"))
  assert_true(smt2.code.contains("(check-sat)"))
}

///|
test "tier1: differential verification passes on equivalent override and fails on buggy override" {
  let wasm = build_mix_wasm()
  let cfg : VerifyConfig = {
    wasm_path: "<memory>",
    func_name: "mix",
    override_file: None,
    override_fn_name: "override_impl",
    num_cases: 64,
    seed: 12345UL,
    fuzz_mem_bytes: 0,
    target: "native",
    emit_lean_path: None,
    emit_smt2_path: None,
    keep_dir: None,
  }

  // Equivalent optimized override: x * 33 == (x << 5) + x
  let good_ov =
    #|///|
    #|fn override_impl(_rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {
    #|  (((p_0 << 5) + p_0) ^ p_1) + 7
    #|}
    #|
  let ok = run_verify_bytes(wasm, cfg, Some(good_ov))
  if !ok.passed {
    fail("expected pass, got:\n" + ok.output)
  }

  // Buggy override: off-by-one (+ 8 instead of + 7)
  let bad_ov =
    #|///|
    #|fn override_impl(_rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {
    #|  (((p_0 << 5) + p_0) ^ p_1) + 8
    #|}
    #|
  let bad = run_verify_bytes(wasm, cfg, Some(bad_ov))
  assert_true(!bad.passed)
  assert_true(bad.output.contains("RETURN MISMATCH"))
}

///|
test "tier1: differential verification catches linear memory state divergence" {
  let wasm = build_mem_store_wasm()
  let cfg : VerifyConfig = {
    wasm_path: "<memory>",
    func_name: "write_and_read",
    override_file: None,
    override_fn_name: "override_impl",
    num_cases: 32,
    seed: 999UL,
    fuzz_mem_bytes: 64,
    target: "native",
    emit_lean_path: None,
    emit_smt2_path: None,
    keep_dir: None,
  }

  // Equivalent override: writes to unchecked store and returns val + 1 directly
  let good_ov =
    #|///|
    #|fn override_impl(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {
    #|  let a = (p_0 & 15) << 2
    #|  rt.mem.store_i32_unchecked(a, p_1)
    #|  p_1 + 1
    #|}
    #|
  let ok = run_verify_bytes(wasm, cfg, Some(good_ov))
  if !ok.passed {
    fail("expected pass, got:\n" + ok.output)
  }

  // Buggy override: returns the right value (p_1 + 1) but forgets to store into linear memory!
  let bad_ov =
    #|///|
    #|fn override_impl(_rt : @rt.Runtime, _p_0 : Int, p_1 : Int) -> Int {
    #|  p_1 + 1
    #|}
    #|
  let bad = run_verify_bytes(wasm, cfg, Some(bad_ov))
  assert_true(!bad.passed)
  assert_true(bad.output.contains("STATE/MEMORY MISMATCH"))
}
