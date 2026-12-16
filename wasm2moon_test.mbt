///|
/// Helper to build a valid minimal Wasm binary from raw section bytes.
fn make_wasm(sections : Array[(Int32, Array[Int32])]) -> Bytes {
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    // encode length as uleb128
    let mut n = payload.length()
    while true {
      let mut b = n & 0x7F
      n = n >> 7
      if n != 0 {
        b = b | 0x80
      }
      out.push(b.to_byte())
      if n == 0 {
        break
      }
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Phase 13: 既定 API が strict SSA になったため、Legacy 出力を検証するテストは
/// Legacy 設定を明示する（Phase 14 で Legacy 経路撤去時に置換/削除）。
fn legacy_transpile(
  m : @wasm2moon.WasmModule,
  cfg : @wasm2moon.TranspileConfig,
) -> @wasm2moon.TranspileOutput raise @wasm2moon.TranspileError {
  @wasm2moon.transpile_with_ssa(m, cfg, {
    mode: @wasm2moon.SsaMode::Legacy,
    strict: false,
    simplify: [],
  })
}

///|
fn find_file(
  files : Array[@wasm2moon.GeneratedFile],
  suffix : String,
) -> String? {
  for f in files {
    if f.path.has_suffix(suffix) {
      return Some(f.content)
    }
  }
  None
}

///|
test "decode and transpile fib + memory + br_table + call_indirect + host import" {
  let type_sec = [
    2, // 2 types
     0x60, 1, 0x7F, 1, 0x7F, // type 0: (i32) -> (i32)
     0x60, 2, 0x7F, 0x7F, 1, 0x7F, // type 1: (i32, i32) -> (i32)
  ]
  let import_sec = [
    1, // 1 import: "env"."host_add" func type 1
     3, 0x65, 0x6E, 0x76, // "env"
     8, 0x68, 0x6F, 0x73, 0x74, 0x5F, 0x61, 0x64, 0x64, // "host_add"
     0x00, 1,
  ]
  let func_sec = [3, 0, 1, 1] // def 0: type 0, def 1: type 1, def 2: type 1
  let table_sec = [1, 0x70, 0x00, 2] // 1 funcref table, min 2
  let mem_sec = [1, 0x00, 1] // 1 memory, min 1 page
  let export_sec = [
    4, 3, 0x66, 0x69, 0x62, 0x00, 1, // "fib" -> func 1
     7, 0x6D, 0x65, 0x6D, 0x5F, 0x73, 0x75, 0x6D, 0x00, 2, // "mem_sum" -> func 2
     8, 0x64, 0x69, 0x73, 0x70, 0x61, 0x74, 0x63, 0x68, 0x00, 3, // "dispatch" -> func 3
     6, 0x6D, 0x65, 0x6D, 0x6F, 0x72, 0x79, 0x02, 0, // "memory" -> mem 0
  ]
  let elem_sec = [
    1, 0, 0x41, 0, 0x0B, // active table 0 offset 0
     2, 1, 1, // [func 1, func 1]
  ]

  let fib_body = [
    1, 3, 0x7F, // 1 decl: 3 x i32
     0x41, 0, 0x21, 1, 0x41, 1, 0x21, 2, 0x02, 0x40, 0x03, 0x40, 0x20, 0, 0x45, 0x0D,
    1, 0x20, 1, 0x20, 2, 0x6A, 0x21, 3, 0x20, 2, 0x21, 1, 0x20, 3, 0x21, 2, 0x20,
    0, 0x41, 1, 0x6B, 0x21, 0, 0x0C, 0, 0x0B, 0x0B, 0x20, 1, 0x0B,
  ]

  let mem_sum_body = [
    1, 2, 0x7F, 0x02, 0x40, 0x03, 0x40, 0x20, 3, 0x20, 1, 0x4E, 0x0D, 1, 0x20, 2,
    0x20, 0, 0x20, 3, 0x41, 2, 0x74, 0x6A, 0x28, 2, 0, 0x10, 0, 0x21, 2, 0x20, 3,
    0x41, 1, 0x6A, 0x21, 3, 0x0C, 0, 0x0B, 0x0B, 0x20, 2, 0x0B,
  ]

  let dispatch_body = [
    0, 0x02, 0x40, 0x02, 0x40, 0x02, 0x40, 0x20, 0, 0x0E, 2, 0, 1, 2, 0x0B, 0x20,
    1, 0x41, 0, 0x11, 0, 0, 0x0F, 0x0B, 0x20, 1, 0x41, 2, 0x6C, 0x0F, 0x0B, 0x20,
    1, 0x41, 0xE4, 0x00, 0x6A, 0x0B,
  ]

  let code_sec : Array[Int32] = [3]
  for body in [fib_body, mem_sum_body, dispatch_body] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }

  let data_sec = [
    1, 0, 0x41, 0, 0x0B, 12, 10, 0, 0, 0, 20, 0, 0, 0, 12, 0, 0, 0,
  ]

  let wasm = make_wasm([
    (1, type_sec),
    (2, import_sec),
    (3, func_sec),
    (4, table_sec),
    (5, mem_sec),
    (7, export_sec),
    (9, elem_sec),
    (10, code_sec),
    (11, data_sec),
  ])

  let m = @wasm2moon.decode(wasm)
  assert_eq(m.types.length(), 2)
  assert_eq(m.codes.length(), 3)
  assert_eq(m.exports.length(), 4)

  let cfg : @wasm2moon.TranspileConfig = {
    mod_name: "test/demo",
    chunk_size: 1,
    external_data_threshold: 65536,
    enable_dce: true,
    enable_opt: true,
    enable_recover: true,
    override_funcs: [],
    drop_overridden_bodies: false,
  }
  let out = legacy_transpile(m, cfg)
  assert_eq(out.stats.num_chunks, 3)
  assert_eq(out.stats.num_defined_funcs, 3)
  assert_eq(out.stats.num_imports, 1)
  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("// import: \"env\".\"host_add\""))
  assert_true(rt_mbt.contains("pub const MEM_SHARED : Bool = false"))
}

///|
test "dce drops unreachable defined functions" {
  let type_sec = [1, 0x60, 0, 1, 0x7F]
  let func_sec = [2, 0, 0]
  let export_sec = [1, 4, 0x6D, 0x61, 0x69, 0x6E, 0x00, 0]
  let f0 = [0, 0x41, 42, 0x0B]
  let f1 = [0, 0x41, 0xE3, 0x00, 0x0B]
  let code_sec : Array[Int32] = [2]
  for body in [f0, f1] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(m, @wasm2moon.TranspileConfig::default("test/dce"))
  assert_eq(out.stats.num_defined_funcs, 1)
  assert_eq(out.stats.num_dropped_funcs, 1)
}

///|
test "br_if flushes pending stack values before branch condition" {
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let export_sec = [1, 1, 0x66, 0x00, 0]
  let f0 = [
    0, 0x02, 0x7F, 0x20, 0, 0x41, 7, 0x6A, 0x20, 1, 0x0D, 0, 0x41, 1, 0x6A, 0x0B,
    0x0B,
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/br_if"),
  )
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  let flush_pos = funcs.find("s_i32_0 = (l_0 + (7))").unwrap()
  let if_pos = funcs.find("if l_1 != 0").unwrap()
  assert_true(flush_pos < if_pos)
}

///|
test "if/else multi-value, i64 unsigned compare, sign-ext, and bulk-memory" {
  let type_sec = [
    3, 0x60, 2, 0x7E, 0x7E, 2, 0x7F, 0x7E, // type 0: (i64, i64) -> (i32, i64)
     0x60, 2, 0x7F, 0x7F, 1, 0x7F, // type 1: (i32, i32) -> (i32)
     0x60, 0, 2, 0x7F, 0x7E, // type 2: () -> (i32, i64)
  ]
  let func_sec = [2, 0, 1]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [
    2, 2, 0x6D, 0x76, 0x00, 0, // "mv" -> func 0
     4, 0x62, 0x75, 0x6C, 0x6B, 0x00, 1, // "bulk" -> func 1
  ]

  let f0_mv = [
    0, 0x20, 0, 0x20, 1, 0x54, // i64.lt_u
     0x04, 0x02, // if (type 2: () -> (i32, i64))
     0x41, 0x7F, // i32.const -1
     0xC0, // i32.extend8_s
     0x20, 0, 0xC4, // i64.extend32_s
     0x05, // else
     0x41, 1, 0x20, 1, 0xC3, // i64.extend16_s
     0x0B, 0x0B,
  ]

  let f1_bulk = [
    0, 0x41, 0, 0x20, 0, 0x41, 64, 0xFC, 11, 0, // memory.fill(0, l0, 64)
     0x41, 64, 0x41, 0, 0x41, 64, 0xFC, 10, 0, 0, // memory.copy(64, 0, 64)
     0x3F, 0, // memory.size
     0x20, 1, 0x40, 0, // memory.grow(l1)
     0x6A, 0x0B,
  ]

  let code_sec : Array[Int32] = [2]
  for body in [f0_mv, f1_bulk] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/features"),
  )
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("reinterpret_as_uint64() < "))
  assert_true(funcs.contains("<< 24) >> 24)"))
  assert_true(funcs.contains("<< 32) >> 32)"))
  assert_true(funcs.contains("rt.mem.fill("))
  assert_true(funcs.contains("rt.mem.copy("))
  assert_true(funcs.contains("rt.mem.grow("))
}

///|
test "external_data_threshold emits data.bin when exceeded" {
  let type_sec = [1, 0x60, 0, 0]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 4, 0x69, 0x6E, 0x69, 0x74, 0x00, 0]
  let f0 = [0, 0x0B]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let data_sec = [
    1, 0, 0x41, 0, 0x0B, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
  ]
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
    (11, data_sec),
  ])
  let m = @wasm2moon.decode(wasm)

  let cfg_ext : @wasm2moon.TranspileConfig = {
    mod_name: "test/extdata",
    chunk_size: 16,
    external_data_threshold: 8,
    enable_dce: true,
    enable_opt: true,
    enable_recover: true,
    override_funcs: [],
    drop_overridden_bodies: false,
  }
  let out_ext = legacy_transpile(m, cfg_ext)
  assert_true(out_ext.data_bin is Some(_))
  assert_eq(out_ext.stats.total_data_bytes, 16)

  let cfg_inl : @wasm2moon.TranspileConfig = {
    mod_name: "test/inldata",
    chunk_size: 16,
    external_data_threshold: 64,
    enable_dce: true,
    enable_opt: true,
    enable_recover: true,
    override_funcs: [],
    drop_overridden_bodies: false,
  }
  let out_inl = legacy_transpile(m, cfg_inl)
  assert_true(out_inl.data_bin is None)
}

///|
test "override_funcs routes intra-chunk calls via fn_sig and emits Overrides" {
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7F]
  let func_sec = [2, 0, 0]
  let export_sec = [
    2, 6, 0x68, 0x65, 0x6C, 0x70, 0x65, 0x72, 0x00, 0, // "helper" -> 0
     5, 0x65, 0x6E, 0x74, 0x72, 0x79, 0x00, 1, // "entry" -> 1
  ]
  let f0 = [0, 0x20, 0, 0x41, 1, 0x6A, 0x0B]
  let f1 = [0, 0x20, 0, 0x10, 0, 0x41, 10, 0x6A, 0x0B]
  let code_sec : Array[Int32] = [2]
  for body in [f0, f1] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)

  // Keep original body
  let cfg_keep : @wasm2moon.TranspileConfig = {
    ..@wasm2moon.TranspileConfig::default("test/ov_keep"),
    override_funcs: ["helper"],
    drop_overridden_bodies: false,
  }
  let out_keep = legacy_transpile(m, cfg_keep)
  assert_eq(out_keep.stats.num_overridden_funcs, 1)
  assert_eq(out_keep.stats.num_defined_funcs, 2)
  let rt_mbt = find_file(out_keep.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub(all) struct Overrides"))
  assert_true(rt_mbt.contains("helper : ((Runtime, Int) -> Int)?"))
  let funcs = find_file(out_keep.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("(rt.fn_sig_0[0])(rt, l_0)"))
  let reg = find_file(out_keep.files, "boot/register.mbt").unwrap()
  assert_true(reg.contains("fn apply_overrides("))
  assert_true(reg.contains("match overrides.helper"))

  // Drop overridden body
  let cfg_drop : @wasm2moon.TranspileConfig = {
    ..@wasm2moon.TranspileConfig::default("test/ov_drop"),
    override_funcs: ["helper"],
    drop_overridden_bodies: true,
  }
  let out_drop = legacy_transpile(m, cfg_drop)
  assert_eq(out_drop.stats.num_overridden_funcs, 1)
  assert_eq(out_drop.stats.num_defined_funcs, 1)
  let reg_drop = find_file(out_drop.files, "boot/register.mbt").unwrap()
  assert_true(reg_drop.contains("unimplemented override: helper"))
}

///|
/// Phase 13: 公開 API `transpile` の既定は strict SSA + 全 15 規則で、
/// 不適格関数はフォールバックせず `TranspileError` にする。
test "phase13: default public API is strict SSA without fallback" {
  // f(x) = x + 1
  let ok_wasm = make_wasm([
    (1, [1, 0x60, 1, 0x7F, 1, 0x7F]),
    (3, [1, 0]),
    (7, [1, 1, 0x66, 0x00, 0x00]),
    (10, [1, 7, 0, 0x20, 0, 0x41, 1, 0x6A, 0x0B]),
  ])
  let out = @wasm2moon.transpile(
    @wasm2moon.decode(ok_wasm),
    @wasm2moon.TranspileConfig::default("test/p13"),
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_true(out.stats.ssa_simplify_applied.length() > 0)
  // f() = { f32.const 0; i32.trunc_sat_f32_s; drop; 1 }（SSA 不適格）
  let bad_wasm = make_wasm([
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (10, [1, 12, 0, 0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 1, 0x0B]),
  ])
  let mut caught = false
  try {
    let _ = @wasm2moon.transpile(
      @wasm2moon.decode(bad_wasm),
      @wasm2moon.TranspileConfig::default("test/p13bad"),
    )
    abort("expected strict SSA error")
  } catch {
    e => {
      caught = true
      assert_true("\{e}".contains("strict SSA"))
    }
  }
  assert_true(caught)
}

///|
test "snapshot and restore APIs are emitted in rt and boot" {
  let type_sec = [1, 0x60, 0, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let global_sec = [
    2, 0x7F, 1, 0x41, 7, 0x0B, // mut i32 = 7
     0x7E, 1, 0x42, 42, 0x0B, // mut i64 = 42
  ]
  let export_sec = [1, 3, 0x67, 0x65, 0x74, 0x00, 0]
  let f0 = [0, 0x23, 0, 0x0B]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (6, global_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/snap"),
  )
  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub(all) struct Snapshot"))
  assert_true(rt_mbt.contains("pub fn Runtime::snapshot("))
  assert_true(rt_mbt.contains("pub fn Runtime::restore("))
  assert_true(rt_mbt.contains("pub fn Snapshot::to_bytes("))
  assert_true(rt_mbt.contains("pub fn Snapshot::from_bytes("))
  assert_true(rt_mbt.contains("snap_push_i64"))
  let boot_mod = find_file(out.files, "boot/module.mbt").unwrap()
  assert_true(boot_mod.contains("pub fn Module::snapshot("))
  assert_true(boot_mod.contains("pub fn Module::restore("))
}

///|
test "spec compliance: keyword escaping, mem_addr, table_maxs, drop eval, f32_convert_i64_s" {
  let type_sec = [2, 0x60, 2, 0x7F, 0x7F, 1, 0x7F, 0x60, 1, 0x7E, 1, 0x7D]
  let func_sec = [2, 0, 1]
  let table_sec = [1, 0x70, 0x01, 1, 4]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [
    2, 3, 0x61, 0x6E, 0x64, 0x00, 0, // "and"
     1, 0x5F, 0x00, 1, // "_"
  ]
  let f0 = [0, 0x20, 0, 0x20, 1, 0x6D, 0x1A, 0x20, 0, 0x28, 2, 4, 0x0B]
  let f1 = [0, 0x20, 0, 0xB4, 0x0B]
  let code_sec : Array[Int32] = [2]
  for body in [f0, f1] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (4, table_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/spec_fixes"),
  )
  let boot_mod = find_file(out.files, "boot/module.mbt").unwrap()
  assert_true(boot_mod.contains("pub fn Module::w_and("))
  assert_true(boot_mod.contains("pub fn Module::w__("))
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  // The division executes at its definition, before drop consumes the binding.
  assert_true(funcs.contains("let value_0 = @rt.i32_div_s("))
  assert_true(funcs.contains("ignore(value_0)"))
  assert_true(funcs.contains("@rt.mem_addr("))
  assert_true(funcs.contains("@rt.f32_convert_i64_s("))
  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("table_maxs : FixedArray[Int]"))
}

///|
test "wasm threads (0xFE) atomics, shared memory, and arbitrary import origin metadata" {
  // type 0: (i32, i32) -> (i32)
  // type 1: (i32, i64) -> (i64)
  // type 2: (i32) -> ()
  let type_sec = [
    3, 0x60, 2, 0x7F, 0x7F, 1, 0x7F, 0x60, 2, 0x7F, 0x7E, 1, 0x7E, 0x60, 1, 0x7F,
    0,
  ]
  // imports:
  //   0: "env"."memory" shared memory (limits 0x03, min=1, max=4)
  //   1: "wbg"."__wbindgen_throw" func type 2
  let import_sec = [
    2, 3, 0x65, 0x6E, 0x76, // "env"
     6, 0x6D, 0x65, 0x6D, 0x6F, 0x72, 0x79, // "memory"
     0x02, 0x03, 1, 4, // shared memory min=1, max=4
     3, 0x77, 0x62, 0x67, // "wbg"
     16, 0x5F, 0x5F, 0x77, 0x62, 0x69, 0x6E, 0x64, 0x67, 0x65, 0x6E, 0x5F, 0x74,
    0x68, 0x72, 0x6F, 0x77, // "__wbindgen_throw"
     0x00, 2,
  ]
  let func_sec = [2, 0, 1]
  let export_sec = [
    2, 9, 0x61, 0x74, 0x6F, 0x6D, 0x69, 0x63, 0x5F, 0x33, 0x32, 0x00, 1, // "atomic_32" -> func 1
     9, 0x61, 0x74, 0x6F, 0x6D, 0x69, 0x63, 0x5F, 0x36, 0x34, 0x00, 2, // "atomic_64" -> func 2
  ]

  // func 1 (i32 ptr, i32 val) -> i32:
  //   i32.atomic.store ptr val
  //   atomic.fence
  //   i32.atomic.rmw.add ptr 1
  //   drop
  //   i32.atomic.rmw.cmpxchg ptr val 99
  //   drop
  //   memory.atomic.wait32 ptr 0 1000i64
  //   drop
  //   memory.atomic.notify ptr 1
  //   drop
  //   i32.atomic.load ptr
  let f_atomic32 = [
    0, 0x20, 0, 0x20, 1, 0xFE, 0x17, 2, 0, // i32.atomic.store align=2 offset=0
     0xFE, 0x03, 0x00, // atomic.fence 0x00
     0x20, 0, 0x41, 1, 0xFE, 0x1E, 2, 0, // i32.atomic.rmw.add
     0x1A, // drop
     0x20, 0, 0x20, 1, 0x41, 99, 0xFE, 0x48, 2, 0, // i32.atomic.rmw.cmpxchg
     0x1A, // drop
     0x20, 0, 0x41, 0, 0x42, 0xE8, 0x07, 0xFE, 0x01, 2, 0, // memory.atomic.wait32
     0x1A, // drop
     0x20, 0, 0x41, 1, 0xFE, 0x00, 2, 0, // memory.atomic.notify
     0x1A, // drop
     0x20, 0, 0xFE, 0x10, 2, 0, // i32.atomic.load
     0x0B,
  ]

  // func 2 (i32 ptr, i64 val) -> i64:
  //   i64.atomic.store ptr val
  //   i64.atomic.rmw.xchg ptr val
  //   drop
  //   i64.atomic.rmw32.cmpxchg_u ptr val 7i64
  //   drop
  //   memory.atomic.wait64 ptr val 0i64
  //   drop
  //   i64.atomic.load ptr
  let f_atomic64 = [
    0, 0x20, 0, 0x20, 1, 0xFE, 0x18, 3, 0, // i64.atomic.store align=3 offset=0
     0x20, 0, 0x20, 1, 0xFE, 0x42, 3, 0, // i64.atomic.rmw.xchg
     0x1A, // drop
     0x20, 0, 0x20, 1, 0x42, 7, 0xFE, 0x4E, 2, 0, // i64.atomic.rmw32.cmpxchg_u
     0x1A, // drop
     0x20, 0, 0x20, 1, 0x42, 0, 0xFE, 0x02, 3, 0, // memory.atomic.wait64
     0x1A, // drop
     0x20, 0, 0xFE, 0x11, 3, 0, // i64.atomic.load
     0x0B,
  ]

  let code_sec : Array[Int32] = [2]
  for body in [f_atomic32, f_atomic64] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }

  let wasm = make_wasm([
    (1, type_sec),
    (2, import_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])

  let m = @wasm2moon.decode(wasm)
  assert_eq(m.imports.length(), 2)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/atomics"),
  )

  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub const MEM_SHARED : Bool = true"))
  assert_true(rt_mbt.contains("// import: \"wbg\".\"__wbindgen_throw\""))
  let mem_mbt = find_file(out.files, "rt/memory.mbt").unwrap()
  assert_true(mem_mbt.contains("pub fn Memory::atomic_load_i32("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_rmw_add_i32("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_rmw_cmpxchg_i32("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_wait32("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_wait64("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_notify("))
  assert_true(mem_mbt.contains("pub fn Memory::atomic_fence("))

  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("rt.mem.atomic_store_i32("))
  assert_true(funcs.contains("rt.mem.atomic_fence()"))
  assert_true(funcs.contains("rt.mem.atomic_rmw_add_i32("))
  assert_true(funcs.contains("rt.mem.atomic_rmw_cmpxchg_i32("))
  assert_true(funcs.contains("rt.mem.atomic_wait32("))
  assert_true(funcs.contains("rt.mem.atomic_notify("))
  assert_true(funcs.contains("rt.mem.atomic_load_i32("))
  assert_true(funcs.contains("rt.mem.atomic_store_i64("))
  assert_true(funcs.contains("rt.mem.atomic_rmw_xchg_i64("))
  assert_true(funcs.contains("rt.mem.atomic_rmw32_cmpxchg_u("))
  assert_true(funcs.contains("rt.mem.atomic_wait64("))
  assert_true(funcs.contains("rt.mem.atomic_load_i64("))
}

///|
test "opt: masked and guarded linear memory accesses elide mem_addr and BCE" {
  // Module with 1 page (65536 bytes) of memory and 2 exported functions:
  // f0(p0: i32) -> i32:
  //   (p0 & 0x3F) -> load_i32(offset=16)  (max addr = 63 + 16 + 4 = 83 <= 65536)
  // f1(p0: i32) -> i32:
  //   block { if (p0 >=u 1000) br 0; return load_i32(p0, offset=8) }
  //   return 0
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7F]
  let func_sec = [2, 0, 0]
  let mem_sec = [1, 0x00, 1] // min=1 page
  let export_sec = [
    2, 2, 0x66, 0x30, 0x00, 0, // "f0"
     2, 0x66, 0x31, 0x00, 1, // "f1"
  ]
  // f0: local.get 0, i32.const 63, i32.and, i32.load align=2 offset=16, end
  let f0 = [0, 0x20, 0, 0x41, 0x3F, 0x71, 0x28, 2, 16, 0x0B]
  // f1: block(empty), local.get 0, i32.const 1000 (0xE8 0x07), i32.ge_u (0x4F), br_if 0,
  //     local.get 0, i32.load align=2 offset=8, return, end, i32.const 0, end
  let f1 = [
    0, 0x02, 0x40, 0x20, 0, 0x41, 0xE8, 0x07, 0x4F, 0x0D, 0, 0x20, 0, 0x28, 2, 8,
    0x0F, 0x0B, 0x41, 0, 0x0B,
  ]
  let code_sec : Array[Int32] = [2]
  for body in [f0, f1] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)

  // With opt enabled (default)
  let out_opt = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/opt_mem"),
  )
  assert_eq(out_opt.stats.opt_mem_addr_elided, 2)
  assert_eq(out_opt.stats.opt_mem_bce_elided, 2)
  let funcs_opt = find_file(out_opt.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs_opt.contains("rt.mem.load_i32_unchecked("))
  assert_true(!funcs_opt.contains("@rt.mem_addr("))

  // With opt disabled (--no-opt)
  let cfg_no_opt : @wasm2moon.TranspileConfig = {
    ..@wasm2moon.TranspileConfig::default("test/no_opt_mem"),
    enable_opt: false,
  }
  let out_no_opt = legacy_transpile(m, cfg_no_opt)
  assert_eq(out_no_opt.stats.opt_mem_addr_elided, 0)
  assert_eq(out_no_opt.stats.opt_mem_bce_elided, 0)
  let funcs_no_opt = find_file(out_no_opt.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs_no_opt.contains("@rt.mem_addr("))
  assert_true(!funcs_no_opt.contains("load_i32_unchecked"))
}

///|
test "opt: div/rem trap elision and atomic alignment elision respect soundness" {
  // f0(a: i32, b: i32) -> i32:
  //   (a /s 7) + (a /u (b | 1))  -> both elided!
  // f1(a: i32, b: i32) -> i32:
  //   if (b != 0) { return a /s b } -> NOT elided because a could be INT_MIN and b could be -1!
  //   return 0
  // f2(p: i32) -> i32:
  //   i32.atomic.load(((p & 0xFF) << 2) + 8) -> aligned (mask 3) & in-bounds (max 1020+8+4=1032 <= 65536)!
  // f3(p: i32) -> i32:
  //   i32.atomic.load(p + 1) -> NOT aligned, keeps atomic_load_i32
  let type_sec = [
    2, 0x60, 2, 0x7F, 0x7F, 1, 0x7F, // type 0: (i32, i32) -> i32
     0x60, 1, 0x7F, 1, 0x7F, // type 1: (i32) -> i32
  ]
  let func_sec = [4, 0, 0, 1, 1]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [
    4, 2, 0x66, 0x30, 0x00, 0, 2, 0x66, 0x31, 0x00, 1, 2, 0x66, 0x32, 0x00, 2, 2,
    0x66, 0x33, 0x00, 3,
  ]
  // f0: (l0 /s 7) + (l0 /u (l1 | 1))
  let f0 = [
    0, 0x20, 0, 0x41, 7, 0x6D, 0x20, 0, 0x20, 1, 0x41, 1, 0x72, 0x6E, 0x6A, 0x0B,
  ]
  // f1: local.get 1, if(empty), local.get 0, local.get 1, i32.div_s, return, end, i32.const 0, end
  let f1 = [
    0, 0x20, 1, 0x04, 0x40, 0x20, 0, 0x20, 1, 0x6D, 0x0F, 0x0B, 0x41, 0, 0x0B,
  ]
  // f2: ((l0 & 63) << 2) -> i32.atomic.load align=2 offset=8
  let f2 = [0, 0x20, 0, 0x41, 0x3F, 0x71, 0x41, 2, 0x74, 0xFE, 0x10, 2, 8, 0x0B]
  // f3: l0 -> i32.atomic.load align=2 offset=1
  let f3 = [0, 0x20, 0, 0xFE, 0x10, 2, 1, 0x0B]
  let code_sec : Array[Int32] = [4]
  for body in [f0, f1, f2, f3] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/opt_div_atomic"),
  )
  // f0 elides 2 div traps; f1 must NOT elide signed div
  assert_eq(out.stats.opt_div_trap_elided, 2)
  // f2 elides atomic align + mem_addr + BCE; f3 keeps atomic_load_i32
  assert_eq(out.stats.opt_atomic_align_elided, 1)
  assert_eq(out.stats.opt_mem_bce_elided, 1)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("@rt.i32_div_s(l_0, l_1)"))
  assert_true(funcs.contains("rt.mem.load_i32_unchecked("))
  assert_true(funcs.contains("rt.mem.atomic_load_i32(@rt.mem_addr(l_0, 1))"))
}

///|
test "opt: loop-modified locals are soundly invalidated before loop body" {
  // f0(n: i32) -> i32:
  //   local l1 (init 0)
  //   loop { l1 = l1 + 4; drop(load_i32(l1)); br_if(l1 <u n) }
  // Because l1 is modified inside the loop, load_i32(l1) MUST NOT be BCE-elided!
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  // 1 extra i32 local (l_1, init 0)
  let f0 = [
    1, 1, 0x7F, 0x03, 0x40, 0x20, 1, 0x41, 4, 0x6A, 0x22, 1, 0x28, 2, 0, 0x1A, 0x20,
    1, 0x20, 0, 0x49, 0x0D, 0, 0x0B, 0x20, 1, 0x0B,
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/opt_loop"),
  )
  assert_eq(out.stats.opt_mem_bce_elided, 0)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(!funcs.contains("load_i32_unchecked"))
  assert_true(funcs.contains("rt.mem.load_i32(value_"))
}

///|
test "opt: dominated pointer-base BCE elides repeated, lower-offset, and base+const accesses" {
  // f0(p: i32) -> i32:
  //   let a = load_i32(p, offset=16)       // checked -> records checked_end[p] = 20
  //   let b = load_i32(p, offset=0)        // dominated (4 <= 20) -> unchecked!
  //   store_i32(p, offset=16, a + b)       // dominated (20 <= 20) -> unchecked + mem_addr elided!
  //   let c = load_i32(p + 4, offset=0)    // dominated via add-const (16 >= 4) -> unchecked!
  //   let d = load_i32(p, offset=24)       // NOT dominated (28 > 20) -> MUST stay checked!
  //   return c + d
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  // 2 extra i32 locals: l_1 = a, l_2 = b
  let f0 = [
    1, 2, 0x7F, 0x20, 0, 0x28, 2, 16, 0x21, 1, // l_1 = load(l_0, 16)
     0x20, 0, 0x28, 2, 0, 0x21, 2, // l_2 = load(l_0, 0)
     0x20, 0, 0x20, 1, 0x20, 2, 0x6A, 0x36, 2, 16, // store(l_0, 16, l_1 + l_2)
     0x20, 0, 0x41, 4, 0x6A, 0x28, 2, 0, // load(l_0 + 4, 0)
     0x20, 0, 0x28, 2, 24, // load(l_0, 24)
     0x6A, 0x0B,
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out_opt = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/dom_bce"),
  )
  assert_eq(out_opt.stats.opt_mem_bce_elided, 0)
  assert_eq(out_opt.stats.opt_mem_dom_bce_elided, 3)
  assert_true(out_opt.stats.opt_mem_addr_elided >= 1)
  let funcs = find_file(out_opt.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("rt.mem.load_i32(@rt.mem_addr(l_0, 16))"))
  assert_true(funcs.contains("rt.mem.load_i32_unchecked(l_0)"))
  assert_true(funcs.contains("rt.mem.store_i32_unchecked((l_0 + 16),"))
  assert_true(funcs.contains("rt.mem.load_i32_unchecked((l_0 + (4)))"))
  assert_true(funcs.contains("rt.mem.load_i32(@rt.mem_addr(l_0, 24))"))

  let out_no_opt = legacy_transpile(m, {
    ..@wasm2moon.TranspileConfig::default("test/dom_bce_off"),
    enable_opt: false,
  })
  assert_eq(out_no_opt.stats.opt_mem_dom_bce_elided, 0)
}

///|
test "opt: local.set invalidates dominated checked_end while loop-invariant pointer preserves it" {
  // f0(p: i32, n: i32) -> i32:
  //   drop(load_i32(p, offset=8))          // checked -> checked_end[p] = 12
  //   loop {
  //     drop(load_i32(p, offset=4))        // p is loop-invariant -> dominated BCE!
  //     n = n - 1
  //     br_if(n > 0)
  //   }
  //   p = p + n                            // modifies p -> invalidates checked_end[p]!
  //   return load_i32(p, offset=0)         // MUST stay checked!
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [
    0, 0x20, 0, 0x28, 2, 8, 0x1A, // drop(load(p, 8))
     0x03, 0x40, // loop
     0x20, 0, 0x28, 2, 4, 0x1A, // drop(load(p, 4))
     0x20, 1, 0x41, 1, 0x6B, 0x22, 1, // n = n - 1
     0x41, 0, 0x4A, 0x0D, 0, // br_if(n >s 0)
     0x0B, // end loop
     0x20, 0, 0x20, 1, 0x6A, 0x21, 0, // p = p + n
     0x20, 0, 0x28, 2, 0, 0x0B, // return load(p, 0)
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/dom_loop"),
  )
  assert_eq(out.stats.opt_mem_dom_bce_elided, 1)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("rt.mem.load_i32_unchecked((value_"))
  assert_true(funcs.contains("rt.mem.load_i32(value_"))
}

///|
test "rt: generated Memory::copy uses blit_to and Memory::fill uses fill" {
  let type_sec = [1, 0x60, 0, 0]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [0, 0x0B]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/rt_bulk"),
  )
  let mem_mbt = find_file(out.files, "rt/memory.mbt").unwrap()
  assert_true(
    mem_mbt.contains(
      "self.data.blit_to(self.data, len~, src_offset=src, dst_offset=dst)",
    ),
  )
  assert_true(mem_mbt.contains("self.data.fill(b, start=dst, end=dst + len)"))
}

///|
test "opt: i64 pointer arithmetic -> i32.wrap_i64 preserves alignment and BCE" {
  // (param i32) -> i64:
  // p64 = (i64.extend_i32_u(p & 255) & -8L) + 16L
  // addr = i32.wrap_i64(p64)
  // return i64.atomic.load(addr)
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7E]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [
    0, // 0 locals
     0x20, 0, // local.get 0
     0x41, 0xFF, 0x01, // i32.const 255 (signed LEB128)
     0x71, // i32.and -> [0, 255]
     0xAD, // i64.extend_i32_u -> [0, 255]
     0x42, 0x78, // i64.const -8 (signed LEB128: 0x78)
     0x83, // i64.and -> aligned 8, [0, 248]
     0x42, 0x10, // i64.const 16
     0x7C, // i64.add -> aligned 8, [16, 264]
     0xA7, // i32.wrap_i64 -> aligned 8, [16, 264]
     0xFE, 0x11, 0x03, 0x00, // i64.atomic.load align=3 offset=0
     0x0B,
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/i64_wrap"),
  )
  assert_eq(out.stats.opt_atomic_align_elided, 1)
  assert_eq(out.stats.opt_mem_bce_elided, 1)
}

///|
test "opt: b2i elision in if/br_if/select and constant shift inlining" {
  // (param i32, i32) -> i32:
  // if (p0 < p1) { return (p0 << 3) } else { return select(p0, p1, p0 == 0) }
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [
    0, 0x20, 0, 0x20, 1, 0x48, // p0 <s p1
     0x04, 0x7F, // if (result i32)
     0x20, 0, 0x41, 3, 0x74, // p0 << 3
     0x05, // else
     0x20, 0, 0x20, 1, 0x20, 0, 0x45, // p0 == 0 (i32.eqz)
     0x1B, // select
     0x0B, // end if
     0x0B, // end func
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/b2i_shift"),
  )
  assert_eq(out.stats.opt_b2i_elided, 2)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("(l_0 << 3)"))
  assert_true(!funcs.contains("@rt.i32_shl"))
  assert_true(funcs.contains("let l_0 : Int = p_0"))
}

///|
test "opt: local snapshot protects aliased local and elides unrelated flush" {
  // (param i32, i32) -> i32:
  // push l_1 (unrelated), push l_0 (will be mutated), set l_0 = 99, return (l_1 + old_l_0)
  let type_sec = [1, 0x60, 2, 0x7F, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [
    0, 0x20, 1, // push l_1
     0x20, 0, // push l_0
     0x41, 99, 0x21, 0, // l_0 = 99
     0x6A, // i32.add (must use saved value_0, NOT mutated l_0!)
     0x0B,
  ]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/sel_flush"),
  )
  assert_eq(out.stats.opt_stack_flushes_elided, 2)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("let value_0 = l_0"))
  assert_true(funcs.contains("(l_1 + value_0)"))
}

///|
test "rt: 0-page memory bounds check guards against underflow" {
  let type_sec = [1, 0x60, 0, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x01, 0, 0] // min=0, max=0
  let export_sec = [1, 2, 0x66, 0x30, 0x00, 0]
  let f0 = [0, 0x41, 0, 0x28, 2, 0, 0x0B]
  let code_sec : Array[Int32] = [1, f0.length()]
  for b in f0 {
    code_sec.push(b)
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (5, mem_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let out = legacy_transpile(
    m,
    @wasm2moon.TranspileConfig::default("test/zero_mem"),
  )
  let mem_mbt = find_file(out.files, "rt/memory.mbt").unwrap()
  assert_true(mem_mbt.contains("let limit = self.byte_len - 4"))
  assert_true(
    mem_mbt.contains(
      "if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint()",
    ),
  )
}

///|
test "opt: SCC locality chunk packing co-locates mutually calling funcs and emits w2m_meta.json" {
  // 4 funcs, chunk_size=2:
  // f0 <-> f3 (mutually recursive), f1 <-> f2 (mutually recursive)
  // Without locality packing: chunk_000={f0, f1}, chunk_001={f2, f3} -> 0 direct calls!
  // With SCC/affinity packing: chunk_000={f0, f3}, chunk_001={f1, f2} -> all 4 calls direct!
  let type_sec = [1, 0x60, 0, 0]
  let func_sec = [4, 0, 0, 0, 0]
  let export_sec = [2, 2, 0x66, 0x30, 0x00, 0, 2, 0x66, 0x31, 0x00, 1]
  let f0 = [0, 0x10, 3, 0x0B] // call f3
  let f1 = [0, 0x10, 2, 0x0B] // call f2
  let f2 = [0, 0x10, 1, 0x0B] // call f1
  let f3 = [0, 0x10, 0, 0x0B] // call f0
  let code_sec : Array[Int32] = [4]
  for body in [f0, f1, f2, f3] {
    code_sec.push(body.length())
    for b in body {
      code_sec.push(b)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (7, export_sec),
    (10, code_sec),
  ])
  let m = @wasm2moon.decode(wasm)
  let cfg : @wasm2moon.TranspileConfig = {
    ..@wasm2moon.TranspileConfig::default("test/scc_pack"),
    chunk_size: 2,
  }
  let out = legacy_transpile(m, cfg)
  assert_eq(out.stats.num_chunks, 2)
  assert_eq(out.stats.direct_intra_chunk_calls, 4)
  assert_eq(out.stats.indirect_cross_chunk_calls, 0)
  let meta = find_file(out.files, "w2m_meta.json").unwrap()
  assert_true(meta.contains("\"schema\": 2"))
  assert_true(meta.contains("\"callGraph\":"))
  assert_true(meta.contains("\"addressTakenBySig\":"))
}

///|
test "select eagerly materializes potentially trapping unselected operands" {
  // (func (param i32 i32 i32) (result i32)
  //   (select (local.get 0) (i32.load (local.get 1)) (local.get 2)))
  let wm : @wasm2moon.WasmModule = {
    types: [{ params: [I32, I32, I32], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [{ min: 1, max: None, is_memory64: false, shared: false, }],
    globals: [],
    exports: [{ name: "sel_load", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [
          LocalGet(0),
          LocalGet(1),
          I32Load({ align: 2, offset: 0, }),
          LocalGet(2),
          Select(None),
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = legacy_transpile(wm, @wasm2moon.TranspileConfig::default("t/sel"))
  let c0 = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  // The load expression must be evaluated before the `if` branch so OOB traps eagerly.
  assert_true(c0.contains("load_i32"))
  assert_true(c0.contains("if l_2 != 0"))
}

///|
test "expression recovery R01-R05 and value-returning if positive and negative cases" {
  // f0: R01 i64.clz/ctz/popcnt -> i32.wrap_i64
  // f1: R02 i64.extend_i32_s -> i32.wrap_i64 (and via local.tee)
  // f2: R03 i32.xor -1 / i64.xor -1 (and negative: i64.xor 0xffffffffL)
  // f3: R04 i64.shl / shr_u with i64.extend_i32_s shift amount
  // f4: R05 i32.wrap_i64 -> i64.extend_i32_u (positive: upper32 proven 0; negative: arbitrary i64)
  // f5: value-returning pure if (positive) vs trapping if (negative)
  let wm : @wasm2moon.WasmModule = {
    types: [
      { params: [I64], results: [I32], },
      { params: [I32], results: [I32], },
      { params: [I64], results: [I64], },
      { params: [I64, I32], results: [I64], },
      { params: [I32, I32, I32], results: [I32], },
    ],
    imports: [],
    func_type_indices: [0, 1, 2, 3, 2, 4],
    tables: [],
    memories: [],
    globals: [],
    exports: [
      { name: "r01", kind: Func, index: 0, },
      { name: "r02", kind: Func, index: 1, },
      { name: "r03", kind: Func, index: 2, },
      { name: "r04", kind: Func, index: 3, },
      { name: "r05", kind: Func, index: 4, },
      { name: "rif", kind: Func, index: 5, },
    ],
    start: None,
    elems: [],
    codes: [
      // f0: R01
      {
        locals: [],
        body: [
          LocalGet(0),
          I64Clz,
          I32WrapI64,
          LocalGet(0),
          I64Ctz,
          I32WrapI64,
          I32Add,
          LocalGet(0),
          I64Popcnt,
          I32WrapI64,
          I32Add,
        ],
      },
      // f1: R02 direct extend -> wrap (local.tee intentionally drops RecoverExpr)
      { locals: [], body: [LocalGet(0), I64ExtendI32S, I32WrapI64], },
      // f2: R03 positive (-1L) and negative (0xffffffffL)
      {
        locals: [],
        body: [
          LocalGet(0),
          I64Const(-1L),
          I64Xor,
          I64Const(0xffffffffL),
          I64Xor,
        ],
      },
      // f3: R04
      {
        locals: [],
        body: [
          LocalGet(0),
          LocalGet(1),
          I64ExtendI32S,
          I64Shl,
          LocalGet(1),
          I64ExtendI32U,
          I64ShrU,
        ],
      },
      // f4: R05 positive (after & 0xffL) and negative (arbitrary l_0)
      {
        locals: [],
        body: [
          LocalGet(0),
          I64Const(255L),
          I64And,
          I32WrapI64,
          I64ExtendI32U,
          LocalGet(0),
          I32WrapI64,
          I64ExtendI32U,
          I64Add,
        ],
      },
      // f5: value-returning pure if
      {
        locals: [],
        body: [
          LocalGet(0),
          If(Val(I32), [LocalGet(1), I32Const(1), I32Add], [
            LocalGet(2),
            I32Const(3),
            I32Mul,
          ]),
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = legacy_transpile(wm, @wasm2moon.TranspileConfig::default("t/rec"))
  assert_eq(out.stats.opt_recover_r01_applied, 3)
  assert_eq(out.stats.opt_recover_r02_applied, 1)
  assert_eq(out.stats.opt_recover_r03_applied, 1)
  assert_eq(out.stats.opt_recover_r04_applied, 2)
  assert_eq(out.stats.opt_recover_r05_applied, 1)
  assert_eq(out.stats.opt_recover_if_expr_applied, 1)
  assert_eq(out.stats.opt_recover_rejected, 1)
  let c0 = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(c0.contains(".clz()"))
  assert_true(c0.contains(".ctz()"))
  assert_true(c0.contains(".popcnt()"))
  assert_true(c0.contains(".lnot()"))
  // With enable_recover = false, none of the recovery rules fire
  let cfg_off : @wasm2moon.TranspileConfig = {
    ..@wasm2moon.TranspileConfig::default("t/rec_off"),
    enable_recover: false,
  }
  let out_off = legacy_transpile(wm, cfg_off)
  assert_eq(out_off.stats.opt_recover_r01_applied, 0)
  assert_eq(out_off.stats.opt_recover_r02_applied, 0)
  assert_eq(out_off.stats.opt_recover_r03_applied, 0)
  assert_eq(out_off.stats.opt_recover_r04_applied, 0)
  assert_eq(out_off.stats.opt_recover_r05_applied, 0)
  assert_eq(out_off.stats.opt_recover_if_expr_applied, 0)
}

///|
test "soundness: local.tee drops RecoverExpr so global.set does not corrupt saved value" {
  // global.get 0 -> i64.extend_i32_u -> local.tee 0 -> global.set 0(2) -> i32.wrap_i64
  let wm : @wasm2moon.WasmModule = {
    types: [{ params: [], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [{ val_type: I32, is_mut: true, init: [I32Const(1)], }],
    exports: [{ name: "f", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [I64],
        body: [
          GlobalGet(0),
          I64ExtendI32U,
          LocalTee(0),
          I32Const(2),
          GlobalSet(0),
          I32WrapI64,
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = legacy_transpile(
    wm,
    @wasm2moon.TranspileConfig::default("t/tee_global"),
  )
  assert_eq(out.stats.opt_recover_r02_applied, 0)
  let c0 = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(c0.contains("value_1.to_int()"))
}

///|
test "soundness: trapping single-point ValFact is never dropped by R03 xor or const shift" {
  // f0: 5 ^ (select(-1, -1, 1 / 0))
  // f1: 5 << (select(0, 0, 1 / 0))
  // f2: 5 << (0 * (1 / 0))
  let wm : @wasm2moon.WasmModule = {
    types: [{ params: [], results: [I32], }],
    imports: [],
    func_type_indices: [0, 0, 0],
    tables: [],
    memories: [],
    globals: [],
    exports: [
      { name: "f0", kind: Func, index: 0, },
      { name: "f1", kind: Func, index: 1, },
      { name: "f2", kind: Func, index: 2, },
    ],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [
          I32Const(5),
          I32Const(-1),
          I32Const(-1),
          I32Const(1),
          I32Const(0),
          I32DivS,
          Select(None),
          I32Xor,
        ],
      },
      {
        locals: [],
        body: [
          I32Const(5),
          I32Const(0),
          I32Const(0),
          I32Const(1),
          I32Const(0),
          I32DivS,
          Select(None),
          I32Shl,
        ],
      },
      {
        locals: [],
        body: [
          I32Const(5),
          I32Const(0),
          I32Const(1),
          I32Const(0),
          I32DivS,
          I32Mul,
          I32Shl,
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = legacy_transpile(
    wm,
    @wasm2moon.TranspileConfig::default("t/trap_fold"),
  )
  let c0 = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  // All three functions must retain the @rt.i32_div_s((1), (0)) call.
  let mut count = 0
  let mut idx = 0
  let needle = "@rt.i32_div_s((1), (0))"
  while idx + needle.length() <= c0.length() {
    let mut matched = true
    for j = 0; j < needle.length(); j = j + 1 {
      if c0[idx + j] != needle[j] {
        matched = false
        break
      }
    }
    if matched {
      count += 1
      idx += needle.length()
    } else {
      idx += 1
    }
  }
  assert_eq(count, 3)
}

///|
test "soundness: l_1 update does not falsely invalidate l_10 RecoverExpr" {
  // l_10 extended to i64, then l_1 is updated, then i32.wrap_i64 on l_10's value.
  let wm : @wasm2moon.WasmModule = {
    types: [{ params: [I32], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    exports: [{ name: "f", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [I32, I32, I32, I32, I32, I32, I32, I32, I32, I32], // l_1..l_10
        body: [
          LocalGet(0),
          LocalSet(10),
          LocalGet(10),
          I64ExtendI32S,
          I32Const(99),
          LocalSet(1),
          I32WrapI64,
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = legacy_transpile(
    wm,
    @wasm2moon.TranspileConfig::default("t/l1_l10"),
  )
  assert_eq(out.stats.opt_recover_r02_applied, 1)
}

///|
test "table.get preserves imported and defined externref results" {
  for imported in [true, false] {
    let sections = [(1, [1, 0x60, 0, 1, 0x6f])]
    if imported {
      sections.push((2, [1, 1, 109, 1, 116, 1, 0x6f, 0, 1]))
    }
    sections.push((3, [1, 0]))
    if !imported {
      sections.push((4, [1, 0x6f, 0, 1]))
    }
    sections.push((7, [1, 1, 102, 0, 0]))
    sections.push((10, [1, 6, 0, 0x41, 0, 0x25, 0, 0x0b]))
    let m = @wasm2moon.decode(make_wasm(sections))
    let out = legacy_transpile(
      m,
      @wasm2moon.TranspileConfig::default("test/externref"),
    )
    assert_true(
      find_file(out.files, "chunk_000/funcs.mbt")
      .unwrap()
      .contains("rt.table_get(0,"),
    )
  }
}
