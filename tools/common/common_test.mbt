///|
test "parse_mod_name" {
  let mod_text =
    #|name = "f4ah6o/linuxunwasm"
    #|version = "0.1.0"
  assert_eq(@common.parse_mod_name(mod_text), Some("f4ah6o/linuxunwasm"))
  assert_eq(@common.parse_mod_name("  name=\"foo/bar\"\n"), Some("foo/bar"))
  assert_eq(@common.parse_mod_name("version = \"0.1.0\""), None)
}

///|
test "parse_chunk_funcs and rewrite_register_mbt" {
  let src =
    #|///|
    #|pub fn f_0(rt : @rt.Runtime) -> Unit {
    #|  ignore(rt)
    #|}
    #|
    #|///|
    #|pub fn f_42(rt : @rt.Runtime, p_0 : Int, p_1 : Int64) -> Int {
    #|  p_0
    #|}
  let funcs = @common.parse_chunk_funcs(src)
  assert_eq(funcs.length(), 2)
  assert_eq(funcs[0].name, "f_0")
  assert_eq(funcs[0].params, "rt : @rt.Runtime")
  assert_eq(funcs[0].ret_type, "Unit")
  assert_eq(funcs[1].name, "f_42")
  assert_eq(funcs[1].params, "rt : @rt.Runtime, p_0 : Int, p_1 : Int64")
  assert_eq(funcs[1].ret_type, "Int")

  let map : Map[String, @common.ChunkFunc] = Map([])
  for f in funcs {
    map[f.name] = f
  }
  let orig_reg =
    #|pub fn register(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[0] = @chunk_000.f_0
    #|  rt.fn_sig_3[12] = @chunk_001.f_42
    #|}
  let rewritten = @common.rewrite_register_mbt(orig_reg, map)
  assert_true(rewritten.contains("fn(rt) { w2m_f_0(rt) }"))
  assert_true(rewritten.contains("fn(rt, p_0, p_1) { w2m_f_42(rt, p_0, p_1) }"))
}

///|
test "gen_register_js" {
  let orig_reg =
    #|pub fn register(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[1] = @chunk_000.f_10
    #|  rt.fn_sig_3[12] = @chunk_001.f_95
    #|}
  let (js, count) = @common.gen_register_js(orig_reg, ["chunk_000", "chunk_001"])
  assert_eq(count, 2)
  assert_true(js.contains("import * as chunk_000 from \"./chunk_000.mjs\";"))
  assert_true(js.contains("rt.fn_sig_0[1] = chunk_000.f_10;"))
  assert_true(js.contains("rt.fn_sig_3[12] = chunk_001.f_95;"))
}

///|
test "gen_embedded_blobs_asm and c" {
  let blobs : Array[@common.EmbedBlob] = [
    {
      key: "initrd",
      getter_sym: "w2m_embed_initrd_ptr",
      blob_sym: "w2m_blob_initrd",
      abs_path: "/tmp/initrd.bin",
    },
  ]
  let asm_src = @common.gen_embedded_blobs_asm(blobs)
  let c_src = @common.gen_embedded_blobs_c(blobs)
  assert_true(asm_src.contains(".incbin \"/tmp/initrd.bin\""))
  assert_true(asm_src.contains(".globl SYM(w2m_blob_initrd_start)"))
  assert_true(
    c_src.contains("const uint8_t *w2m_embed_initrd_ptr(size_t *out_len)"),
  )
}

///|
test "extract_cpio_entry" {
  let header = "070701" +
    "00000001" +
    "000081ed" +
    "00000000" +
    "00000000" +
    "00000001" +
    "00000000" +
    "00000004" +
    "00000000" +
    "00000000" +
    "00000000" +
    "00000000" +
    "0000000c" +
    "00000000"
  let buf : Array[Byte] = []
  for b in @common.str_to_utf8(header) {
    buf.push(b)
  }
  for b in @common.str_to_utf8("bin/busybox") {
    buf.push(b)
  }
  buf.push(b'\x00')
  buf.push(b'\x00')
  buf.push(b'\x00')
  for b in @common.str_to_utf8("ELF!") {
    buf.push(b)
  }
  let archive = Bytes::from_array(buf)
  let extracted = @common.extract_cpio_entry(archive, [
    "bin/busybox", "./bin/busybox",
  ])
  assert_eq(extracted, Some(@common.str_to_utf8("ELF!")))
}

///|
test "cli parsers" {
  let n = @common.parse_native_build_args([
    "/tmp/proj", "./out", "--single-binary", "--embed-initrd", "/tmp/initrd.bin",
    "--static",
  ])
  match n {
    Ok(v) => {
      assert_eq(v.project_dir, "/tmp/proj")
      assert_eq(v.output_exe, Some("./out"))
      assert_eq(v.single_binary, true)
      assert_eq(v.embed_initrd, Some("/tmp/initrd.bin"))
      assert_eq(v.is_static, true)
    }
    Err(e) => fail(e)
  }

  let k = @common.parse_kwroot_args([
    "initrd.bin", "/tmp/out", "--root-mb", "8", "--data-mb", "16",
  ])
  match k {
    Ok(v) => {
      assert_eq(v.initrd, "initrd.bin")
      assert_eq(v.out_dir, "/tmp/out")
      assert_eq(v.root_mb, 8)
      assert_eq(v.data_mb, 16)
    }
    Err(e) => fail(e)
  }

  let j = @common.parse_js_build_args(["/tmp/proj", "/tmp/js_out"])
  match j {
    Ok(v) => {
      assert_eq(v.project_dir, "/tmp/proj")
      assert_eq(v.output_dir, Some("/tmp/js_out"))
    }
    Err(e) => fail(e)
  }

  let e = @common.parse_example_build_args(["sqlite", "/tmp/sq"])
  match e {
    Ok(v) => {
      assert_eq(v.example, "sqlite")
      assert_eq(v.out_dir, Some("/tmp/sq"))
    }
    Err(err) => fail(err)
  }
}

///|
test "formatting and path helpers" {
  assert_eq(@common.format_int64_commas(1234567L), "1,234,567")
  assert_eq(@common.format_elapsed_ms(1250L), "1.3s")
  assert_eq(@common.normalize_path("/a/b/../c/./d"), "/a/c/d")
  assert_eq(@common.path_dirname("/a/b/c"), "/a/b")
  assert_eq(@common.path_basename("/a/b/c/"), "c")
  assert_eq(@common.escape_asm_string("a\\b\"c"), "a\\\\b\\\"c")
}

///|
test "register_chunk split helpers" {
  let chunk_src =
    #|pub fn f_0(rt : @rt.Runtime) -> Unit { ignore(rt) }
    #|pub fn register_chunk(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[0] = f_0
    #|}
  assert_true(@common.has_register_chunk(chunk_src))
  assert_false(
    @common.has_register_chunk("pub fn f_0(rt : @rt.Runtime) -> Unit {}"),
  )

  let ext = @common.gen_boot_split_chunk_externs(["chunk_001", "chunk_000"])
  assert_true(
    ext.contains(
      "extern \"C\" fn w2m_register_chunk_000(rt : @rt.Runtime) -> Unit = \"w2m_register_chunk_000\"",
    ),
  )
  assert_true(
    ext.contains(
      "extern \"C\" fn w2m_register_chunk_001(rt : @rt.Runtime) -> Unit = \"w2m_register_chunk_001\"",
    ),
  )

  let orig_reg =
    #|fn register_imports_and_packed(rt : @rt.Runtime) -> Unit {
    #|  @chunk_000.register_chunk(rt)
    #|  @chunk_001.register_chunk(rt)
    #|}
  let rewritten = @common.rewrite_register_mbt_chunks(orig_reg)
  assert_true(rewritten.contains("w2m_register_chunk_000(rt)"))
  assert_true(rewritten.contains("w2m_register_chunk_001(rt)"))
  assert_false(rewritten.contains("@chunk_000"))

  let (js, count) = @common.gen_register_js(orig_reg, ["chunk_000", "chunk_001"])
  assert_eq(count, 2)
  assert_true(js.contains("chunk_000.register_chunk(rt);"))
  assert_true(js.contains("chunk_001.register_chunk(rt);"))
}

///|
test "minify_js_chunk preserves semantics and shrinks symbols" {
  let js =
    #|// leading comment
    #|function _M0FP36f4ah6o13unkernel__mbt10chunk__00014register__chunk(rt) {
    #|    const v_878 = 1n + 0xff;
    #|    const l_0 = v_878 !== 0n ? v_878 : rt.mem.load_i64(0);
    #|    const _labelled_block_result$1 = "_M0_keep v_878";
    #|    return l_0;
    #|}
    #|export { _M0FP36f4ah6o13unkernel__mbt10chunk__00014register__chunk as register_chunk };
  let min = @common.minify_js_chunk(js)
  assert_true(min.length() < js.length())
  assert_false(
    min.contains("_M0FP36f4ah6o13unkernel__mbt10chunk__00014register__chunk"),
  )
  assert_false(min.contains("_labelled_block_result$1"))
  // Exported alias, property access, BigInt/hex literals, and string contents preserved
  assert_true(min.contains("as register_chunk"))
  assert_true(min.contains("rt.mem.load_i64(0)"))
  assert_true(min.contains("1n+0xff"))
  assert_true(min.contains("\"_M0_keep v_878\""))
  // Ternary operand v_878 must be renamed consistently with its declaration
  assert_false(min.contains("?v_878:"))
}

///|
test "cli parsers opt strip and no-minify" {
  match
    @common.parse_native_build_args([
      "/tmp/proj", "./out", "--opt", "-Os", "--strip",
    ]) {
    Ok(v) => {
      assert_eq(v.opt_level, Some("-Os"))
      assert_eq(v.strip, true)
    }
    Err(e) => fail(e)
  }
  match @common.parse_js_build_args(["/tmp/proj", "/tmp/js", "--no-minify"]) {
    Ok(v) => assert_eq(v.minify, false)
    Err(e) => fail(e)
  }
}

///|
test "minify_js_chunk deduplicates hoisted BigInt constants" {
  let js =
    #|var _M0const_zero_a = 0n;
    #|var _M0const_zero_b = 0n;
    #|var _M0const_eight_a = 8n;
    #|const _M0const_eight_b = 8n;
    #|var _M0mut_zero = 0n;
    #|function f() {
    #|  _M0mut_zero = 1n;
    #|  return _M0const_zero_a + _M0const_zero_b + _M0const_eight_a + _M0const_eight_b + _M0mut_zero;
    #|}
    #|export { f };
  let min = @common.minify_js_chunk(js)
  // Immutable short positive BigInts (0n, 8n) are inlined directly; mutated _M0mut_zero is kept
  let mut count_0n = 0
  let mut count_8n = 0
  for part in @common.split_lines(min.replace_all(old=";", new="\n")) {
    if part.contains("=0n") {
      count_0n += 1
    }
    if part.contains("=8n") {
      count_8n += 1
    }
  }
  assert_eq(count_0n, 1)
  assert_eq(count_8n, 0)
  assert_true(min.contains("0n+0n+8n+8n+"))
}

///|
test "cli parser hot-chunks and hot-opt" {
  match
    @common.parse_native_build_args([
      "/tmp/proj", "./out", "--opt", "-Os", "--hot-chunks", "chunk_000,chunk_004",
      "--hot-opt", "-O3", "--strip",
    ]) {
    Ok(v) => {
      assert_eq(v.opt_level, Some("-Os"))
      assert_eq(v.hot_chunks, ["chunk_000", "chunk_004"])
      assert_eq(v.hot_opt, Some("-O3"))
      assert_eq(v.strip, true)
    }
    Err(e) => fail(e)
  }
}

///|
test "minify_js_chunk renames per-function locals, collapses bool-if, aliases builtins, and merges lets" {
  let js =
    #|function _M0foo(rt, p_0, p_1) {
    #|  const v_10 = BigInt.asUintN(64, p_0);
    #|  const v_11 = BigInt.asUintN(64, p_1);
    #|  const v_12 = BigInt.asUintN(64, v_10 + v_11);
    #|  const v_13 = Number(BigInt.asIntN(32, v_10)) | 0;
    #|  const v_14 = Number(BigInt.asIntN(32, v_11)) | 0;
    #|  const v_15 = Number(BigInt.asIntN(32, v_12)) | 0;
    #|  let l_0 = undefined;
    #|  _L$1: {
    #|    const _p$2 = v_13 < v_14;
    #|    const v_16 = _p$2 ? 1 : 0;
    #|    if (v_16 !== 0) {
    #|      l_0 = undefined;
    #|      break _L$1;
    #|    }
    #|    if (v_15 !== 4) {
    #|    } else {
    #|      l_0 = undefined;
    #|      break _L$1;
    #|    }
    #|  }
    #|  return l_0;
    #|}
    #|export { _M0foo as foo };
  let min = @common.minify_js_chunk(js)
  // Builtin helpers hoisted for >=3 uses
  assert_true(min.contains("const $0=x=>BigInt.asUintN(64,x);"))
  assert_true(min.contains("const $1=x=>Number(BigInt.asIntN(32,x))|0;"))
  assert_true(min.contains("let $3;"))
  // Per-function locals shortened and consecutive decls merged
  assert_false(min.contains("p_0"))
  assert_false(min.contains("v_10"))
  assert_false(min.contains("_p$2"))
  assert_false(min.contains("_L$1"))
  // Bool-if chain and empty-then else collapsed
  assert_false(min.contains("?1:0"))
  assert_false(min.contains("{}else{"))
  assert_true(min.contains("===4){"))
  // Export alias and rt preserved
  assert_true(min.contains("as foo"))
  assert_true(min.contains("(rt,"))
}

///|
test "minify_js_chunk preserves live bool-if temporary when referenced later" {
  let js =
    #|function _M0bar(rt, p_0) {
    #|  const _p$1 = p_0 > 0;
    #|  const v_0 = _p$1 ? 1 : 0;
    #|  if (v_0 !== 0) {
    #|    return v_0;
    #|  }
    #|  return 0;
    #|}
    #|export { _M0bar as bar };
  let min = @common.minify_js_chunk(js)
  // v_0 is returned inside the if-body, so ?1:0 must NOT be collapsed
  assert_true(min.contains("?1:0"))
}

///|
test "minify_js_chunk eliminates dead unit labelled_block_result, hoists rt.mem, inlines short BigInt, and merges top-level var" {
  let js =
    #|var _M0c0 = 0n;
    #|var _M0c1 = 8n;
    #|var _M0big1 = 18446744073709551615n;
    #|var _M0big2 = 18446744073709551552n;
    #|function _M0baz(rt, p_0) {
    #|  let _labelled_block_result;
    #|  _L$0: {
    #|    if (p_0 === 0) {
    #|      _labelled_block_result = undefined;
    #|      break _L$0;
    #|    }
    #|    load(rt.mem, p_0);
    #|    load(rt.mem, p_0 + 4);
    #|    load(rt.mem, p_0 + 8);
    #|  }
    #|  return _M0c0 + _M0c1 + _M0big1 + _M0big2;
    #|}
    #|export { _M0baz as baz };
  let min = @common.minify_js_chunk(js)
  // Short positive BigInt constants inlined (no var decls)
  assert_false(min.contains("=0n"))
  assert_false(min.contains("=8n"))
  assert_true(min.contains("0n+8n"))
  // Large BigInt top-level vars merged with comma
  assert_true(min.contains("18446744073709551615n,$"))
  // Dead unit labelled_block_result stripped (no undefined assignment left)
  assert_false(min.contains("=undefined;"))
  assert_false(min.contains("=$3;"))
  // rt.mem hoisted once and merged into function body let
  assert_true(min.contains("=rt.mem;"))
  assert_false(min.contains("load(rt.mem"))
}

///|
test "minify_js_chunk collapses fn_sig bounds-check dispatch chains" {
  let js =
    #|function $oob() { throw new Error("oob"); }
    #|function _M0caller(rt, p_0) {
    #|  const _tmp$0 = rt.fn_sig_7;
    #|  const _tmp$1 = 349 >>> 0 < _tmp$0.length ? _tmp$0[349] : $oob();
    #|  const v_0 = _tmp$1(rt, p_0);
    #|  const _tmp$2 = rt.fn_sig_0;
    #|  const _tmp$3 = 12 >>> 0 < _tmp$2.length ? _tmp$2[12] : $oob();
    #|  _tmp$3(rt, v_0);
    #|  const _tmp$4 = rt.fn_sig_5;
    #|  const _tmp$5 = 9 >>> 0 < _tmp$4.length ? _tmp$4[9] : $oob();
    #|  return _tmp$5(rt, v_0);
    #|}
    #|export { _M0caller as caller };
  let min = @common.minify_js_chunk(js)
  assert_true(min.contains("=rt.fn_sig_7[349](rt,"))
  assert_true(min.contains("rt.fn_sig_0[12](rt,"))
  assert_true(min.contains("return rt.fn_sig_5[9](rt,"))
  assert_false(min.contains(".length?"))
  // Registration bounds check collapse
  let reg_js =
    #|function $oob() { throw new Error("oob"); }
    #|function _M0reg(rt) {
    #|  const _tmp$0 = rt.fn_sig_24;
    #|  if (0 >>> 0 < _tmp$0.length) { _tmp$0[0] = _M0caller; } else { $oob(); }
    #|}
    #|export { _M0reg as register };
  let reg_min = @common.minify_js_chunk(reg_js)
  assert_true(reg_min.contains("rt.fn_sig_24[0]="))
  assert_false(reg_min.contains(".length)"))
}

///|
test "parse_js_build_args parses --bundle and --override-slot" {
  let res = @common.parse_js_build_args([
    "/tmp/proj", "/tmp/out", "--bundle", "--override-slot", "0:12", "--override-slot",
    "7:349",
  ])
  match res {
    Ok(a) => {
      assert_eq(a.project_dir, "/tmp/proj")
      assert_eq(a.output_dir, Some("/tmp/out"))
      assert_true(a.minify)
      assert_true(a.bundle)
      assert_eq(a.override_slots, ["0:12", "7:349"])
    }
    Err(msg) => fail("unexpected error: \{msg}")
  }
}

///|
test "bundle_js_chunks deduplicates helpers, devirtualizes static calls, and respects override slots" {
  let c0 =
    #|class $PanicError extends Error {}
    #|function $oob() { throw new Error("oob"); }
    #|function _M0chunk0_callee(rt, p_0) { return p_0 + 1; }
    #|function _M0chunk0_overridden(rt, p_0) { return p_0 + 2; }
    #|function _M0chunk0_reg(rt) {
    #|  const _tmp$0 = rt.fn_sig_0;
    #|  if (5 >>> 0 < _tmp$0.length) { _tmp$0[5] = _M0chunk0_callee; } else { $oob(); }
    #|  const _tmp$1 = rt.fn_sig_0;
    #|  if (9 >>> 0 < _tmp$1.length) { _tmp$1[9] = _M0chunk0_overridden; } else { $oob(); }
    #|}
    #|export { _M0chunk0_reg as register_chunk };
  let c1 =
    #|class $PanicError extends Error {}
    #|function $oob() { throw new Error("oob"); }
    #|function _M0chunk1_caller(rt, p_0) {
    #|  const _tmp$0 = rt.fn_sig_0;
    #|  const _tmp$1 = 5 >>> 0 < _tmp$0.length ? _tmp$0[5] : $oob();
    #|  const v_0 = _tmp$1(rt, p_0);
    #|  const _tmp$2 = rt.fn_sig_0;
    #|  const _tmp$3 = 9 >>> 0 < _tmp$2.length ? _tmp$2[9] : $oob();
    #|  return _tmp$3(rt, v_0);
    #|}
    #|function _M0chunk1_reg(rt) {
    #|  const _tmp$0 = rt.fn_sig_0;
    #|  if (12 >>> 0 < _tmp$0.length) { _tmp$0[12] = _M0chunk1_caller; } else { $oob(); }
    #|}
    #|export { _M0chunk1_reg as register_chunk };
  let pre0 = @common.minify_js_chunk_for_bundle(c0)
  let pre1 = @common.minify_js_chunk_for_bundle(c1)
  let res = @common.bundle_js_chunks([pre0, pre1], ["0:9"], true)
  // Both shared helpers ($PanicError and $oob) were deduplicated
  assert_eq(res.deduped_decls, 2)
  // Slot 0:5 was devirtualized, while overridden slot 0:9 remained indirect
  assert_eq(res.devirtualized_calls, 1)
  assert_eq(res.registered_slots, 3)
  assert_false(res.code.contains("rt.fn_sig_0[5]("))
  assert_true(res.code.contains("rt.fn_sig_0[9]("))
  // All registrations remain intact for call_indirect and overrides
  assert_true(res.code.contains("rt.fn_sig_0[5]="))
  assert_true(res.code.contains("rt.fn_sig_0[9]="))
  assert_true(res.code.contains("rt.fn_sig_0[12]="))
  assert_true(res.code.contains("export{registerAll}"))
}

///|
test "minify_js_chunk_fast keeps BigInt.asUintN/asIntN inline for V8 intrinsics" {
  let js =
    #|function _M0foo(rt, p_0, p_1) {
    #|  const v_10 = BigInt.asUintN(64, p_0);
    #|  const v_11 = BigInt.asUintN(64, p_1);
    #|  const v_12 = BigInt.asUintN(64, v_10 + v_11);
    #|  const v_13 = Number(BigInt.asIntN(32, v_10)) | 0;
    #|  const v_14 = Number(BigInt.asIntN(32, v_11)) | 0;
    #|  const v_15 = Number(BigInt.asIntN(32, v_12)) | 0;
    #|  return v_13 + v_14 + v_15;
    #|}
    #|export { _M0foo as foo };
  let min = @common.minify_js_chunk_fast(js)
  assert_false(min.contains("const $0="))
  assert_false(min.contains("const $1="))
  assert_true(min.contains("BigInt.asUintN(64,"))
  assert_true(min.contains("BigInt.asIntN(32,"))
  assert_false(min.contains("p_0"))
  assert_false(min.contains("v_10"))
  assert_true(min.contains("as foo"))
}

///|
test "minify_js_chunk strips redundant braces on single jump statements" {
  let js =
    #|function _M0loop(rt, p_0) {
    #|  let l_0 = p_0;
    #|  _L: while (true) {
    #|    if (l_0 === 0) {
    #|      break _L;
    #|    }
    #|    if (l_0 === 1) {
    #|      return;
    #|    }
    #|    l_0 = l_0 - 1 | 0;
    #|    if (l_0 !== 0) {
    #|      continue;
    #|    }
    #|    break;
    #|  }
    #|}
  let out = @common.minify_js_chunk(js)
  assert_false(out.contains("{continue;}"))
  assert_false(out.contains("{return;}"))
  assert_true(out.contains("continue;"))
  assert_true(out.contains("return;"))
  assert_true(out.contains("break "))
}

///|
test "parse_js_build_args handles --lazy and rejects --lazy --bundle" {
  match @common.parse_js_build_args(["proj", "out", "--lazy"]) {
    Ok(a) => {
      assert_eq(a.project_dir, "proj")
      assert_eq(a.output_dir, Some("out"))
      assert_true(a.lazy_load)
      assert_false(a.bundle)
    }
    Err(e) => fail("unexpected error: \{e}")
  }
  match @common.parse_js_build_args(["proj", "--lazy", "--bundle"]) {
    Ok(_) => fail("expected mutual exclusion error for --lazy and --bundle")
    Err(e) => assert_true(e.contains("--lazy"))
  }
}

///|
test "parse_native_build_args handles --direct-cross-chunk" {
  match
    @common.parse_native_build_args(["proj", "out.exe", "--direct-cross-chunk"]) {
    Ok(a) => {
      assert_eq(a.project_dir, "proj")
      assert_eq(a.output_exe, Some("out.exe"))
      assert_true(a.direct_cross_chunk)
    }
    Err(e) => fail("unexpected error: \{e}")
  }
}

///|
test "gen_lazy_register_js computes exact per-export function closure" {
  let reg_mbt =
    #|pub fn register(rt : @rt.Runtime) -> Unit {
    #|  @chunk_000.register_chunk(rt)
    #|  @chunk_001.register_chunk(rt)
    #|  @chunk_002.register_chunk(rt)
    #|}
  let meta =
    #|{
    #|  "chunkAssigns": [
    #|    ["fn_sig_0", 0, "chunk_000", "f_0", 0, false],
    #|    ["fn_sig_0", 1, "chunk_000", "f_1", 1, false],
    #|    ["fn_sig_0", 2, "chunk_001", "f_2", 2, false],
    #|    ["fn_sig_0", 3, "chunk_002", "f_3", 3, false]
    #|  ],
    #|  "addressTakenBySig": { "fn_sig_0": ["f_3"] },
    #|  "callGraph": {
    #|    "f_0": { "chunk": "chunk_000", "sig": "fn_sig_0", "slot": 0, "direct": [], "indirectSigs": [] },
    #|    "f_1": { "chunk": "chunk_000", "sig": "fn_sig_0", "slot": 1, "direct": ["f_2"], "indirectSigs": [] },
    #|    "f_2": { "chunk": "chunk_001", "sig": "fn_sig_0", "slot": 2, "direct": [], "indirectSigs": ["fn_sig_0"] },
    #|    "f_3": { "chunk": "chunk_002", "sig": "fn_sig_0", "slot": 3, "direct": [], "indirectSigs": [] }
    #|  },
    #|  "exportsFn": {
    #|    "hot": ["fn_sig_0", 0, 0],
    #|    "chain": ["fn_sig_0", 1, 1]
    #|  },
    #|  "startCall": null
    #|}
  let (js, count) = @common.gen_lazy_register_js(
    reg_mbt,
    ["chunk_000", "chunk_001", "chunk_002"],
    Some(meta),
  )
  assert_eq(count, 3)
  // No eager static chunk imports
  assert_false(js.contains("import * as chunk_"))
  // hot only touches chunk_000 even though f_1 in chunk_000 calls chunk_001
  assert_true(js.contains("\"hot\": [\"chunk_000\"]"))
  // chain reaches chunk_000 -> chunk_001 -> (indirect fn_sig_0) chunk_002
  assert_true(
    js.contains("\"chain\": [\"chunk_000\", \"chunk_001\", \"chunk_002\"]"),
  )
  assert_true(
    js.contains("export async function loadForExport(rt, exportName)"),
  )
  assert_true(js.contains("export async function registerAll(rt)"))
}

///|
test "plan_direct_cross_chunk devirtualizes eligible calls and respects exclusions" {
  let c0 =
    #|///|
    #|pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {
    #|  // (rt.fn_sig_0[1])(rt, p_0)
    #|  let a = (rt.fn_sig_0[0])(rt, p_0)
    #|  let b = (rt.fn_sig_0[1])(rt, a)
    #|  let c = (rt.fn_sig_0[2])(rt, b)
    #|  let (d, _) = (rt.fn_sig_1[0])(rt, c)
    #|  d
    #|}
    #|///|
    #|pub fn register_chunk(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[0] = f_0
    #|}
  let c1 =
    #|///|
    #|pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {
    #|  p_0 + 1
    #|}
    #|///|
    #|pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {
    #|  p_0 + 2
    #|}
    #|///|
    #|pub fn f_3(rt : @rt.Runtime, p_0 : Int) -> (Int, Int64) {
    #|  (p_0, 0L)
    #|}
    #|///|
    #|pub fn register_chunk(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[1] = f_1
    #|  rt.fn_sig_0[2] = f_2
    #|  rt.fn_sig_1[0] = f_3
    #|}
  let reg =
    #|  @chunk_000.register_chunk(rt)
    #|  @chunk_001.register_chunk(rt)
    #|  match overrides.f2 {
    #|    Some(f) => rt.fn_sig_0[2] = f
    #|    None => ()
    #|  }
  let srcs : Map[String, String] = Map([])
  srcs["chunk_000"] = c0
  srcs["chunk_001"] = c1
  let plan = @common.plan_direct_cross_chunk(
    ["chunk_000", "chunk_001"],
    srcs,
    reg,
    None,
  )
  assert_eq(plan.devirtualized_calls, 1)
  assert_eq(plan.exported_symbols, 1)
  match plan.rewritten_chunks.get("chunk_000") {
    Some(out) => {
      assert_true(out.contains("#borrow(rt)"))
      assert_true(
        out.contains(
          "extern \"C\" fn w2m_f_1(rt : @rt.Runtime, p_0 : Int) -> Int = \"w2m_f_1\"",
        ),
      )
      // Cross-chunk eligible f_1 rewritten
      assert_true(out.contains("let b = w2m_f_1(rt, a)"))
      // Comment line untouched
      assert_true(out.contains("// (rt.fn_sig_0[1])(rt, p_0)"))
      // Same-chunk f_0 untouched
      assert_true(out.contains("let a = (rt.fn_sig_0[0])(rt, p_0)"))
      // Overridden f_2 untouched
      assert_true(out.contains("let c = (rt.fn_sig_0[2])(rt, b)"))
      // Multi-value tuple return f_3 untouched
      assert_true(out.contains("let (d, _) = (rt.fn_sig_1[0])(rt, c)"))
    }
    None => fail("expected chunk_000 to be rewritten")
  }
  assert_false(plan.rewritten_chunks.contains("chunk_001"))
  assert_eq(plan.extra_exports.get("chunk_001"), Some(["f_1:w2m_f_1"]))
}

///|
test "gen_lazy_register_js releases _chunkInFlight in finally for failed import retry" {
  let reg =
    #|pub fn register_all(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[0] = @chunk_000.f_0
    #|}
  let (js, n) = @common.gen_lazy_register_js(reg, ["chunk_000"], None)
  assert_eq(n, 1)
  assert_true(js.contains(".finally(() => {"))
  assert_true(js.contains("if (_chunkInFlight.get(cname) === p)"))
  assert_true(js.contains("_chunkInFlight.delete(cname);"))
}

///|
test "bundle_js_chunks registers small (<64) direct-export modules and honors normalized override slots" {
  let chunk0 =
    #|function _M0_f_0(rt){return 11;}
    #|function _M0_f_1(rt){return rt.fn_sig_0[0](rt)+rt.fn_sig_0[1](rt);}
    #|export{_M0_f_0 as f_0,_M0_f_1 as f_1};
  let orig_reg =
    #|pub fn register_all(rt : @rt.Runtime) -> Unit {
    #|  rt.fn_sig_0[0] = @chunk_000.f_0
    #|  rt.fn_sig_0[1] = @chunk_000.f_1
    #|}
  // Override slot 1 using Native-style "fn_sig_0:1" key: slot 0 devirtualizes, slot 1 stays virtual.
  let res = @common.bundle_js_chunks(
    [chunk0],
    ["fn_sig_0:1"],
    false,
    chunk_names=["chunk_000"],
    orig_reg_mbt=orig_reg,
  )
  assert_eq(res.registered_slots, 2)
  assert_eq(res.devirtualized_calls, 1)
  assert_true(res.code.contains("rt.fn_sig_0[0]=_M0_f_0;"))
  assert_true(res.code.contains("rt.fn_sig_0[1]=_M0_f_1;"))
  assert_true(res.code.contains("_M0_f_0(rt)+rt.fn_sig_0[1](rt)"))
  assert_eq(@common.normalize_override_slot_key("fn_sig_0:3"), "0:3")
  assert_eq(@common.normalize_override_slot_key("0:3"), "0:3")
}

///|
test "split parser retains raising single and tuple functions" {
  let funcs = @common.parse_chunk_funcs(
    (
      #|pub fn f_17(rt : @rt.Runtime) -> Int raise @rt.WasmException {
      #|}
      #|pub fn f_18(rt : @rt.Runtime, a : Int) -> (Int, Int64) raise @rt.WasmException {
      #|}
      #|pub fn f_19(rt : @rt.Runtime) -> (Int, Int64) {
      #|}
    ),
  )
  assert_eq(funcs.length(), 3)
  assert_eq(funcs[0].ret_type, "Int")
  assert_true(funcs[0].raises)
  assert_eq(funcs[1].ret_type, "(Int, Int64)")
  assert_true(funcs[1].raises)
  assert_eq(funcs[2].ret_type, "(Int, Int64)")
  assert_false(funcs[2].raises)
}

///|
test "split header preserves vector arguments represented by tuples" {
  let header = "pub fn f_55101(rt : @rt.Runtime, p_0 : (Int64, Int64), p_1 : Int) -> (Int64, (Int64, Int64)) raise @rt.WasmException {"
  let f = @common.parse_chunk_funcs(header)[0]
  assert_eq(f.name, "f_55101")
  assert_eq(f.ret_type, "(Int64, (Int64, Int64))")
  assert_eq(f.raises, true)
  assert_eq(@common.extract_param_names(f.params), ["rt", "p_0", "p_1"])
}

///|
test "parse_js_build_args supports --fast-minify and --hoist-shared" {
  match
    @common.parse_js_build_args([
      "proj", "out", "--fast-minify", "--hoist-shared",
    ]) {
    Ok(a) => {
      assert_true(a.minify)
      assert_true(a.fast_minify)
      assert_true(a.hoist_shared)
      assert_true(!a.bundle)
    }
    Err(e) => fail("unexpected err: \{e}")
  }
  match @common.parse_js_build_args(["proj", "--no-minify"]) {
    Ok(a) => {
      assert_true(!a.minify)
      assert_true(!a.fast_minify)
      assert_true(!a.hoist_shared)
    }
    Err(e) => fail("unexpected err: \{e}")
  }
  match @common.parse_js_build_args(["proj", "--bundle", "--hoist-shared"]) {
    Ok(_) => fail("expected conflict error")
    Err(e) => assert_true(e.contains("--hoist-shared"))
  }
}

///|
test "hoist_shared_split_chunks hoists stateless helpers and prunes unsafe deps" {
  // With 3 chunks and non-trivial helper bodies, hoisting yields strictly positive net savings.
  let c0 = "function $oob(){throw new Error('Index out of bounds');}\nclass $PanicError extends Error{constructor(m){super(m);this.name='PanicError';}}\nfunction $panic(m){throw new $PanicError(m);}\nvar $load_i32=(d,a)=>(d[a]|(d[a+1]<<8)|(d[a+2]<<16)|(d[a+3]<<24))|0;\nvar $counter=0;\nfunction $uses_counter(){$counter+=1;return $counter;}\nfunction f_0(){$oob();return $load_i32(0,0);}\nexport{f_0};\n"
  let c1 = "function $oob(){throw new Error('Index out of bounds');}\nclass $PanicError extends Error{constructor(m){super(m);this.name='PanicError';}}\nfunction $panic(m){throw new $PanicError(m);}\nvar $load_i32=(d,a)=>(d[a]|(d[a+1]<<8)|(d[a+2]<<16)|(d[a+3]<<24))|0;\nvar $counter=0;\nfunction $uses_counter(){$counter+=1;return $counter;}\nfunction f_1(){$panic('x');return $uses_counter();}\nexport{f_1};\n"
  let c2 = "function $oob(){throw new Error('Index out of bounds');}\nclass $PanicError extends Error{constructor(m){super(m);this.name='PanicError';}}\nfunction $panic(m){throw new $PanicError(m);}\nvar $load_i32=(d,a)=>(d[a]|(d[a+1]<<8)|(d[a+2]<<16)|(d[a+3]<<24))|0;\nvar $counter=0;\nfunction $uses_counter(){$counter+=1;return $counter;}\nfunction f_2(){$panic('y');return $load_i32(0,4);}\nexport{f_2};\n"
  let res = @common.hoist_shared_split_chunks([c0, c1, c2])
  assert_eq(res.hoisted_decls, 4)
  assert_true(res.bytes_saved > 0)
  assert_true(res.shared_code.contains("function $oob()"))
  assert_true(res.shared_code.contains("class $PanicError"))
  assert_true(res.shared_code.contains("function $panic(m)"))
  assert_true(res.shared_code.contains("var $load_i32="))
  assert_true(!res.shared_code.contains("$counter"))
  assert_true(!res.shared_code.contains("$uses_counter"))
  assert_true(
    res.shared_code.contains("export{$oob,$PanicError,$panic,$load_i32};"),
  )
  assert_true(
    res.chunks[0].has_prefix(
      "import{$oob,$PanicError,$panic,$load_i32}from\"./_shared.mjs\";",
    ),
  )
  assert_true(res.chunks[0].contains("var $counter=0;"))
  assert_true(res.chunks[1].contains("function $uses_counter()"))
}

///|
test "hoist_shared_split_chunks tracks multi-declarator bindings and compound assignments" {
  let c0 = "var a=1,b=2;\nfunction uses_b(){return b;}\nfunction ok(x){return ((x+1)|0)+((x+2)|0)+((x+3)|0)+((x+4)|0)+42;}\nvar fn_mut=(x)=>x;\nfunction f0(){fn_mut??=(x)=>x;return uses_b()+ok(1);}\nexport{f0};\n"
  let c1 = "var a=1,b=2;\nfunction uses_b(){return b;}\nfunction ok(x){return ((x+1)|0)+((x+2)|0)+((x+3)|0)+((x+4)|0)+42;}\nvar fn_mut=(x)=>x;\nfunction f1(){return uses_b()+ok(2);}\nexport{f1};\n"
  let c2 = "var a=1,b=2;\nfunction uses_b(){return b;}\nfunction ok(x){return ((x+1)|0)+((x+2)|0)+((x+3)|0)+((x+4)|0)+42;}\nvar fn_mut=(x)=>x;\nfunction f2(){return uses_b()+ok(3);}\nexport{f2};\n"
  let res = @common.hoist_shared_split_chunks([c0, c1, c2])
  assert_eq(res.hoisted_decls, 1)
  assert_true(res.bytes_saved > 0)
  assert_true(res.shared_code.contains("function ok(x)"))
  assert_true(!res.shared_code.contains("uses_b"))
  assert_true(!res.shared_code.contains("fn_mut"))
}

///|
test "estimate_hoist_savings computes exact cost model breakdown" {
  // Single chunk never saves bytes
  let single = @common.estimate_hoist_savings(
    "helper_fn", "function helper_fn(x){return x+1;}", 1,
  )
  assert_eq(single.removed_duplicated_bytes, 0)
  assert_eq(single.shared_helper_bytes, 0)
  assert_eq(single.import_export_overhead, 0)
  assert_eq(single.estimated_savings, 0)

  // Tiny helper across 2 chunks: decl_bytes=20, gross=(2-1)*20=20,
  // binding_bytes=8 ("tiny_fn,"), overhead=8*(1+2)=24 -> net=-4 (negative)
  let tiny_stmt = "var tiny_fn=x=>x+1;"
  let neg = @common.estimate_hoist_savings("tiny_fn", tiny_stmt, 2)
  assert_eq(neg.removed_duplicated_bytes, 40)
  assert_eq(neg.shared_helper_bytes, 20)
  assert_eq(neg.import_export_overhead, 24)
  assert_eq(neg.estimated_savings, -4)

  // Larger helper across 3 chunks: positive savings without penalty
  let big_stmt = "function _M0big_helper(a,b,c){return ((a+b)|0)+((b+c)|0)+((c+a)|0);}"
  let pos = @common.estimate_hoist_savings("_M0big_helper", big_stmt, 3)
  assert_true(pos.estimated_savings > 0)
  assert_eq(
    pos.estimated_savings,
    pos.removed_duplicated_bytes -
    pos.shared_helper_bytes -
    pos.import_export_overhead -
    pos.minification_penalty,
  )

  // Minification penalty flips positive savings to negative
  let penalized = @common.estimate_hoist_savings(
    "_M0big_helper",
    big_stmt,
    3,
    minification_penalty=pos.estimated_savings,
  )
  assert_eq(penalized.estimated_savings, 0)
}

///|
test "hoist_shared_split_chunks skips negative-savings helpers and respects minification penalty" {
  // Tiny helper (`var tiny_helper_fn=x=>x;`) has negative estimated savings across 3 chunks
  // (decl_bytes=23, gross=46, overhead=15*4=60, net=-14) and must not be hoisted.
  let c0 = "var tiny_helper_fn=x=>x;\nfunction _M0long_shared_helper(a,b,c){return ((a+b)|0)+((b+c)|0)+((a*c)|0)+((a^b)|0)+123456;}\nfunction f0(){return tiny_helper_fn(_M0long_shared_helper(1,2,3));}\nexport{f0};\n"
  let c1 = "var tiny_helper_fn=x=>x;\nfunction _M0long_shared_helper(a,b,c){return ((a+b)|0)+((b+c)|0)+((a*c)|0)+((a^b)|0)+123456;}\nfunction f1(){return tiny_helper_fn(_M0long_shared_helper(4,5,6));}\nexport{f1};\n"
  let c2 = "var tiny_helper_fn=x=>x;\nfunction _M0long_shared_helper(a,b,c){return ((a+b)|0)+((b+c)|0)+((a*c)|0)+((a^b)|0)+123456;}\nfunction f2(){return tiny_helper_fn(_M0long_shared_helper(7,8,9));}\nexport{f2};\n"
  let res = @common.hoist_shared_split_chunks([c0, c1, c2])
  assert_eq(res.hoisted_decls, 1)
  assert_true(res.shared_code.contains("_M0long_shared_helper"))
  assert_true(!res.shared_code.contains("tiny_helper_fn"))
  assert_true(res.bytes_saved > 0)

  // Large minification penalty suppresses hoisting entirely
  let suppressed = @common.hoist_shared_split_chunks(
    [c0, c1, c2],
    minification_penalty_per_decl=1000,
  )
  assert_eq(suppressed.hoisted_decls, 0)
  assert_eq(suppressed.shared_code, "")
  assert_eq(suppressed.bytes_saved, 0)
  assert_eq(suppressed.chunks[0], c0)
  assert_eq(suppressed.chunks[1], c1)
  assert_eq(suppressed.chunks[2], c2)
}

///|
test "finalize_hoisted_split_chunks mangles globals consistently across _shared.mjs and chunks" {
  let shared = "function $oob(){throw new Error(\"Index out of bounds\");}\nfunction _M0shared_helper_alpha(x){return x+1;}\nexport{$oob,_M0shared_helper_alpha};\n"
  let c0 = "import{$oob,_M0shared_helper_alpha}from\"./_shared.mjs\";\nfunction _M0chunk_only_beta(x){let a=x;let b=1;return _M0shared_helper_alpha(a+b);}\nexport function f0(){$oob();return _M0chunk_only_beta(2);}\n"
  let c1 = "import{$oob,_M0shared_helper_alpha}from\"./_shared.mjs\";\nexport function f1(){return _M0shared_helper_alpha(3)+_M0shared_helper_alpha(4);}\n"
  let (fin_shared, fin_chunks) = @common.finalize_hoisted_split_chunks(
    shared,
    [c0, c1],
    run_builtin_alias=false,
    run_merge_let=true,
  )
  // Original long names are mangled everywhere
  assert_true(!fin_shared.contains("_M0shared_helper_alpha"))
  assert_true(!fin_shared.contains("$oob"))
  assert_true(!fin_chunks[0].contains("_M0shared_helper_alpha"))
  assert_true(!fin_chunks[0].contains("_M0chunk_only_beta"))
  assert_true(!fin_chunks[0].contains("$oob"))
  assert_true(!fin_chunks[1].contains("_M0shared_helper_alpha"))
  // Most frequent global (_M0shared_helper_alpha) becomes $a across all three files
  assert_true(fin_shared.contains("function $a(x)"))
  assert_true(fin_shared.contains("export{$b,$a};"))
  assert_true(fin_chunks[0].contains("import{$b,$a}from\"./_shared.mjs\";"))
  assert_true(fin_chunks[1].contains("import{$b,$a}from\"./_shared.mjs\";"))
  // merge_let_decls runs on chunk bodies
  assert_true(fin_chunks[0].contains("let a=x,b=1;"))
}

///|
test "finalize_hoisted_split_chunks avoids colliding with existing $-prefixed identifiers" {
  let shared = "function _M0alpha(){return 1;}function _M0beta(){return 2;}export{_M0alpha,_M0beta};"
  let c0 = "import{_M0alpha,_M0beta}from\"./_shared.mjs\";function $a(){return 99;}export function f0(o){return $a()+_M0alpha()+_M0beta()+o.$a+\"$a _M0alpha\";}"
  let (out_shared, out_chunks) = @common.finalize_hoisted_split_chunks(
    shared,
    [c0],
    run_builtin_alias=false,
    run_merge_let=false,
  )
  assert_true(!out_shared.contains("function $a("))
  assert_true(out_shared.contains("function $b("))
  assert_true(out_chunks[0].contains("function $a(){return 99;}"))
  assert_true(out_chunks[0].contains("o.$a"))
  assert_true(out_chunks[0].contains("\"$a _M0alpha\""))
}

///|
test "hoist_shared_split_chunks skips differing same-named bindings across chunks" {
  let c0 = "function _M0dup(){return 1;}export function f0(){return _M0dup();}"
  let c1 = "function _M0dup(){return 2;}export function f1(){return _M0dup();}"
  let res = @common.hoist_shared_split_chunks([c0, c1])
  assert_eq(res.hoisted_decls, 0)
  assert_eq(res.shared_code, "")
}

///|
test "finalize_hoisted_split_chunks preserves import alias with reserved $a" {
  let shared = "const _M0shared_val=42;export{_M0shared_val};"
  let c0 = "import{$a as ext_a}from\"./ext.mjs\";import{_M0shared_val}from\"./_shared.mjs\";export function f0(){return ext_a+_M0shared_val;}"
  let (out_shared, out_chunks) = @common.finalize_hoisted_split_chunks(
    shared,
    [c0],
    run_builtin_alias=false,
    run_merge_let=false,
  )
  assert_true(!out_shared.contains("const $a="))
  assert_true(out_shared.contains("const $b=42"))
  assert_true(out_chunks[0].contains("import{$a as ext_a}from\"./ext.mjs\";"))
}

///|
test "finalize_hoisted_split_chunks does not over-reserve property-only .$a" {
  let shared = "const _M0only_one=7;export{_M0only_one};"
  let c0 = "import{_M0only_one}from\"./_shared.mjs\";export function f0(o){return o.$a+_M0only_one;}"
  let (out_shared, out_chunks) = @common.finalize_hoisted_split_chunks(
    shared,
    [c0],
    run_builtin_alias=false,
    run_merge_let=false,
  )
  assert_true(out_shared.contains("const $a=7"))
  assert_true(out_chunks[0].contains("o.$a+$a"))
}

///|
test "phase29-c: parse_chunk_funcs, gen_register_js, and native_direct handle _eh wrappers" {
  let src =
    #|pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int { p_0 }
    #|pub fn f_0_eh(rt : @rt.Runtime, p_0 : Int) -> Int raise @rt.WasmException { f_0(rt, p_0) }
    #|pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int raise @rt.WasmException { p_0 }
  let funcs = @common.parse_chunk_funcs(src)
  assert_eq(funcs.length(), 3)
  assert_eq(funcs[0].name, "f_0")
  assert_false(funcs[0].raises)
  assert_true(@common.is_c_abi_eligible_func(funcs[0]))
  assert_eq(funcs[1].name, "f_0_eh")
  assert_true(funcs[1].raises)
  assert_false(@common.is_c_abi_eligible_func(funcs[1]))
  assert_eq(funcs[2].name, "f_1")
  assert_true(funcs[2].raises)
  assert_false(@common.is_c_abi_eligible_func(funcs[2]))

  let reg_mbt =
    #|  rt.fn_sig_0[0] = @chunk_000.f_0_eh
    #|  rt.fn_sig_0[1] = @chunk_000.f_1
  let (js, cnt) = @common.gen_register_js(reg_mbt, ["chunk_000"])
  assert_eq(cnt, 2)
  assert_true(js.contains("rt.fn_sig_0[0] = chunk_000.f_0_eh;"))
  assert_true(js.contains("rt.fn_sig_0[1] = chunk_000.f_1;"))

  let (lazy_js, lazy_cnt) = @common.gen_lazy_register_js(
    reg_mbt,
    ["chunk_000"],
    None,
  )
  assert_eq(lazy_cnt, 2)
  assert_true(lazy_js.contains("f_0_eh"))
  assert_true(lazy_js.contains("f_1"))
}
