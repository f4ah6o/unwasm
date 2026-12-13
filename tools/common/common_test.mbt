///|
test "parse_mod_name" {
  let mod_text =
    #|name = "f4ah6o/linuxwasm2moon"
    #|version = "0.1.0"
  assert_eq(@common.parse_mod_name(mod_text), Some("f4ah6o/linuxwasm2moon"))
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
