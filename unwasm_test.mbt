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
fn find_file(files : Array[@unwasm.GeneratedFile], suffix : String) -> String? {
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

  let m = @unwasm.decode(wasm)
  assert_eq(m.types.length(), 2)
  assert_eq(m.codes.length(), 3)
  assert_eq(m.exports.length(), 4)

  let cfg : @unwasm.TranspileConfig = {
    mod_name: "test/demo",
    chunk_size: 1,
    external_data_threshold: 65536,
    enable_dce: true,
    override_funcs: [],
    drop_overridden_bodies: false,
    fast_memory: false,
    enable_inline: false,
    enable_icall_promote: true,
    simd_mode: @unwasm.SimdMode::Native,
  }
  let out = @unwasm.transpile(m, cfg)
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(m, @unwasm.TranspileConfig::default("test/dce"))
  assert_eq(out.stats.num_defined_funcs, 1)
  assert_eq(out.stats.num_dropped_funcs, 1)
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/features"),
  )
  assert_eq(out.stats.ssa_functions, 2)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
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
  let m = @unwasm.decode(wasm)

  let cfg_ext : @unwasm.TranspileConfig = {
    mod_name: "test/extdata",
    chunk_size: 16,
    external_data_threshold: 8,
    enable_dce: true,
    override_funcs: [],
    drop_overridden_bodies: false,
    fast_memory: false,
    enable_inline: false,
    enable_icall_promote: true,
    simd_mode: @unwasm.SimdMode::Native,
  }
  let out_ext = @unwasm.transpile(m, cfg_ext)
  assert_true(out_ext.data_bin is Some(_))
  assert_eq(out_ext.stats.total_data_bytes, 16)

  let cfg_inl : @unwasm.TranspileConfig = {
    mod_name: "test/inldata",
    chunk_size: 16,
    external_data_threshold: 64,
    enable_dce: true,
    override_funcs: [],
    drop_overridden_bodies: false,
    fast_memory: false,
    enable_inline: false,
    enable_icall_promote: true,
    simd_mode: @unwasm.SimdMode::Native,
  }
  let out_inl = @unwasm.transpile(m, cfg_inl)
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
  let m = @unwasm.decode(wasm)

  // Keep original body
  let cfg_keep : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/ov_keep"),
    override_funcs: ["helper"],
    drop_overridden_bodies: false,
  }
  let out_keep = @unwasm.transpile(m, cfg_keep)
  assert_eq(out_keep.stats.num_overridden_funcs, 1)
  assert_eq(out_keep.stats.num_defined_funcs, 2)
  let rt_mbt = find_file(out_keep.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub(all) struct Overrides"))
  assert_true(rt_mbt.contains("helper : ((Runtime, Int) -> Int)?"))
  let funcs = find_file(out_keep.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("(rt.fn_sig_0[0])(rt, p_0)"))
  let reg = find_file(out_keep.files, "boot/register.mbt").unwrap()
  assert_true(reg.contains("fn apply_overrides("))
  assert_true(reg.contains("match overrides.helper"))

  // Drop overridden body
  let cfg_drop : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/ov_drop"),
    override_funcs: ["helper"],
    drop_overridden_bodies: true,
  }
  let out_drop = @unwasm.transpile(m, cfg_drop)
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
  let out = @unwasm.transpile(
    @unwasm.decode(ok_wasm),
    @unwasm.TranspileConfig::default("test/p13"),
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_true(out.stats.ssa_simplify_applied.length() > 0)
  // f() = { i32.const 0; call_indirect 0 0; drop; 1 }（table 無しで SSA 不適格）
  let bad_wasm = make_wasm([
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (10, [1, 10, 0, 0x41, 0, 0x11, 0, 0, 0x1A, 0x41, 1, 0x0B]),
  ])
  let mut caught = false
  try {
    let _ = @unwasm.transpile(
      @unwasm.decode(bad_wasm),
      @unwasm.TranspileConfig::default("test/p13bad"),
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(m, @unwasm.TranspileConfig::default("test/snap"))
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile_with_ssa(
    m,
    @unwasm.TranspileConfig::default("test/spec_fixes"),
    { simplify: [], verify_each_pass: false, },
  )
  let boot_mod = find_file(out.files, "boot/module.mbt").unwrap()
  assert_true(boot_mod.contains("pub fn Module::w_and("))
  assert_true(boot_mod.contains("pub fn Module::w__("))
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  // The division executes at its definition, before drop consumes the binding.
  assert_true(funcs.contains("@rt.i32_div_s("))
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

  let m = @unwasm.decode(wasm)
  assert_eq(m.imports.length(), 2)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/atomics"),
  )

  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub const MEM_SHARED : Bool = true"))
  assert_true(rt_mbt.contains("// import: \"wbg\".\"__wbindgen_throw\""))
  let mem_mbt = find_file(out.files, "rt/memory_shared_js.mbt").unwrap()
  assert_true(mem_mbt.contains("Atomics.wait("))
  assert_true(mem_mbt.contains("Atomics.compareExchange("))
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/rt_bulk"),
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/zero_mem"),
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
  let m = @unwasm.decode(wasm)
  let cfg : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/scc_pack"),
    chunk_size: 2,
  }
  let out = @unwasm.transpile(m, cfg)
  assert_eq(out.stats.num_chunks, 2)
  assert_eq(out.stats.direct_intra_chunk_calls, 4)
  assert_eq(out.stats.indirect_cross_chunk_calls, 0)
  let meta = find_file(out.files, "w2m_meta.json").unwrap()
  assert_true(meta.contains("\"schema\": 2"))
  assert_true(meta.contains("\"callGraph\":"))
  assert_true(meta.contains("\"addressTakenBySig\":"))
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
    let m = @unwasm.decode(make_wasm(sections))
    let out = @unwasm.transpile(
      m,
      @unwasm.TranspileConfig::default("test/externref"),
    )
    assert_true(
      find_file(out.files, "chunk_000/funcs.mbt")
      .unwrap()
      .contains("rt.table_get(0,"),
    )
  }
}

///|
test "fast_memory elides bounds checks and mem_addr for non-negative offsets" {
  // type 0: (i32) -> (i32)
  let type_sec = [1, 0x60, 1, 0x7F, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
  let export_sec = [1, 3, 0x6D, 0x65, 0x6D, 0x00, 0] // "mem"
  // local.get 0; i32.load align=2 offset=8; local.get 0; i32.const 7; i32.store align=2 offset=4; (returns load)
  let f0 = [
    0, 0x20, 0, 0x28, 2, 8, // i32.load offset=8
     0x20, 0, 0x41, 7, 0x36, 2, 4, // i32.store offset=4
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
  let m = @unwasm.decode(wasm)

  // Default (fast_memory: false) keeps bounds checks (inline span-folded for offset > 0)
  let out_safe = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/safe_mem"),
  )
  let safe_funcs = find_file(out_safe.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(safe_funcs.contains("wasm trap: out of bounds memory access"))
  assert_true(safe_funcs.contains("let _w2m_mem_lim_12 = _w2m_mem_len - 12"))

  // Opt-in fast_memory: true emits unchecked load/store and direct address arithmetic
  let cfg_fast : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/fast_mem"),
    fast_memory: true,
  }
  let out_fast = @unwasm.transpile(m, cfg_fast)
  let fast_funcs = find_file(out_fast.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(fast_funcs.contains("rt.mem.load_i32_unchecked(p_0 + 8)"))
  assert_true(fast_funcs.contains("rt.mem.store_i32_unchecked(p_0 + 4, 7)"))
  assert_false(fast_funcs.contains("@rt.mem_addr"))
  assert_false(fast_funcs.contains("wasm trap: out of bounds memory access"))
}

///|
test "override_funcs supports wildcard globs and drops matched bodies" {
  // 3 funcs: f0 ("entry") calls f1 ("jit_emit") and f2 ("jit_opt")
  let type_sec = [1, 0x60, 0, 0]
  let func_sec = [3, 0, 0, 0]
  let export_sec = [
    3, 5, 0x65, 0x6E, 0x74, 0x72, 0x79, 0x00, 0, // "entry"
     8, 0x6A, 0x69, 0x74, 0x5F, 0x65, 0x6D, 0x69, 0x74, 0x00, 1, // "jit_emit"
     7, 0x6A, 0x69, 0x74, 0x5F, 0x6F, 0x70, 0x74, 0x00, 2, // "jit_opt"
  ]
  let f0 = [0, 0x10, 1, 0x10, 2, 0x0B]
  let f1 = [0, 0x0B]
  let f2 = [0, 0x0B]
  let code_sec : Array[Int32] = [3]
  for body in [f0, f1, f2] {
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
  let m = @unwasm.decode(wasm)
  let cfg : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/ov_glob"),
    override_funcs: ["jit_*"],
    drop_overridden_bodies: true,
  }
  let out = @unwasm.transpile(m, cfg)
  assert_eq(out.stats.num_overridden_funcs, 2)
  assert_eq(out.stats.num_defined_funcs, 1)
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("pub fn f_0("))
  assert_false(funcs.contains("pub fn f_1("))
  assert_false(funcs.contains("pub fn f_2("))
}

///|
test "perf: rt/memory.mbt uses 32-bit mem_addr, intrinsic i64 load, blit_from_bytes, and branchless sign-ext" {
  let type_sec = [1, 0x60, 0, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x00, 1]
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/perf_rt"),
  )
  let mem_mbt = find_file(out.files, "rt/memory.mbt").unwrap()
  let mem_native = find_file(out.files, "rt/memory_native.mbt").unwrap()
  let mem_js = find_file(out.files, "rt/memory_js.mbt").unwrap()
  let rt_pkg = find_file(out.files, "rt/moon.pkg").unwrap()
  // Pure 32-bit mem_addr (no UInt64 / BigInt on JS)
  assert_true(mem_mbt.contains("if b > 0x7FFFFFF0U || o > 0x7FFFFFF0U - b"))
  // Intrinsic-backed i64 load on native, DataView fast path on JS
  assert_true(mem_native.contains("unsafe_read_uint64_le(addr)"))
  assert_true(
    mem_js.contains(
      "new DataView(data.buffer, data.byteOffset, data.byteLength)",
    ),
  )
  assert_true(rt_pkg.contains("\"memory_js.mbt\": [\"js\"]"))
  // Bulk blit_from_bytes for write_bytes / write_slice
  assert_true(mem_mbt.contains("self.data.blit_from_bytes("))
  // Branchless sign-extension for i8_s / i16_s
  assert_true(mem_mbt.contains("(self.load_i8_u(addr) << 24) >> 24"))
}

///|
test "legacy exception handling (tag section, try/catch/catch_all/delegate/throw/rethrow)" {
  // Types:
  // 0: (i32) -> ()
  // 1: (i32) -> (i32)
  // 2: () -> (i32)
  let type_sec = [3, 0x60, 1, 0x7F, 0, 0x60, 1, 0x7F, 1, 0x7F, 0x60, 0, 1, 0x7F]
  // Functions:
  // 0: throw_a (type 0)
  // 1: try_catch (type 1)
  // 2: try_delegate (type 2)
  // 3: try_rethrow (type 2)
  let func_sec = [4, 0, 1, 2, 2]
  // Tag section (13): 1 tag with attr 0, type 0
  let tag_sec = [1, 0, 0]
  // Export section: tag_a (kind=4, idx=0), try_catch (kind=0, idx=1), try_delegate (kind=0, idx=2), try_rethrow (kind=0, idx=3)
  let exp_sec = [
    4, 5, 116, 97, 103, 95, 97, 4, 0, // "tag_a"
     9, 116, 114, 121, 95, 99, 97, 116, 99, 104, 0, 1, // "try_catch"
     12, 116, 114, 121, 95, 100, 101, 108, 101, 103, 97, 116, 101, 0, 2, // "try_delegate"
     11, 116, 114, 121, 95, 114, 101, 116, 104, 114, 111, 119, 0, 3, // "try_rethrow"
  ]
  // Body 0: local.get 0; throw 0; end
  let b0 = [0, 0x20, 0, 0x08, 0, 0x0B]
  // Body 1: try (i32) local.get 0; call 0; i32.const 0; catch 0; i32.const 1; i32.add; end; end
  let b1 = [
    0, 0x06, 0x7F, 0x20, 0, 0x10, 0, 0x41, 0, 0x07, 0, 0x41, 1, 0x6A, 0x0B, 0x0B,
  ]
  // Body 2: try (i32) try (i32) try (i32) i32.const 41; call 0; i32.const 0; delegate 1; catch 0; drop; i32.const 0; end; catch 0; i32.const 1; i32.add; end; end
  let b2 = [
    0, 0x06, 0x7F, 0x06, 0x7F, 0x06, 0x7F, 0x41, 41, 0x10, 0, 0x41, 0, 0x18, 1, 0x07,
    0, 0x1A, 0x41, 0, 0x0B, 0x07, 0, 0x41, 1, 0x6A, 0x0B, 0x0B,
  ]
  // Body 3: try (i32) try (i32) i32.const 37; call 0; i32.const 0; catch_all; rethrow 0; end; catch 0; i32.const 5; i32.add; end; end
  let b3 = [
    0, 0x06, 0x7F, 0x06, 0x7F, 0x41, 37, 0x10, 0, 0x41, 0, 0x19, 0x09, 0, 0x0B, 0x07,
    0, 0x41, 5, 0x6A, 0x0B, 0x0B,
  ]
  let code_sec : Array[Int32] = [4]
  for b in [b0, b1, b2, b3] {
    code_sec.push(b.length())
    for byte in b {
      code_sec.push(byte)
    }
  }
  let wasm = make_wasm([
    (1, type_sec),
    (3, func_sec),
    (13, tag_sec),
    (7, exp_sec),
    (10, code_sec),
  ])
  let m = @unwasm.decode(wasm)
  assert_eq(m.tags.length(), 1)
  assert_eq(m.tags[0], 0)
  let out = @unwasm.transpile(m, @unwasm.TranspileConfig::default("test/eh"))
  let rt_mbt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(rt_mbt.contains("pub(all) suberror WasmException"))
  assert_true(rt_mbt.contains("eh_tags : FixedArray[WasmTag]"))
  let mod_mbt = find_file(out.files, "boot/module.mbt").unwrap()
  assert_true(
    mod_mbt.contains("pub fn Module::tag_a(self : Module) -> @rt.WasmTag"),
  )
  assert_true(mod_mbt.contains("raise @rt.WasmException"))
  let meta = find_file(out.files, "w2m_meta.json").unwrap()
  assert_true(meta.contains("\"legacyExceptions\": true"))
  let chunk_pkg = find_file(out.files, "chunk_000/moon.pkg").unwrap()
  assert_true(chunk_pkg.contains("-24"))
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("try {"))
  assert_true(funcs.contains("raise @rt.Thrown("))
  assert_true(funcs.contains("physical_equal("))
}

///|
test "phase18 P1-1: second catch completion does not collide in cache" {
  let wasm = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x01',
    b'\x0d', b'\x05', b'\x02', b'\x00', b'\x00', b'\x00', b'\x00', b'\x07', b'\x09',
    b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65', b'\x00', b'\x00',
    b'\x0a', b'\x17', b'\x01', b'\x15', b'\x00', b'\x06', b'\x7f', b'\x02', b'\x40',
    b'\x08', b'\x01', b'\x0b', b'\x00', b'\x07', b'\x00', b'\x00', b'\x07', b'\x01',
    b'\x41', b'\x29', b'\x0b', b'\x41', b'\x01', b'\x6a', b'\x0b',
  ])
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(m, @unwasm.TranspileConfig::default("test/p1_1"))
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("+ 1"))
}

///|
test "phase18 P1-2 & P1-4: shared memory SIMD reloads view and restore avoids getter assignment" {
  let wasm = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x02', b'\x10', b'\x01', b'\x03',
    b'\x65', b'\x6e', b'\x76', b'\x06', b'\x6d', b'\x65', b'\x6d', b'\x6f', b'\x72',
    b'\x79', b'\x02', b'\x03', b'\x01', b'\x02', b'\x03', b'\x02', b'\x01', b'\x01',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x26', b'\x01', b'\x24', b'\x00', b'\x41', b'\x04',
    b'\x41', b'\x01', b'\xfe', b'\x17', b'\x02', b'\x00', b'\x41', b'\x00', b'\x41',
    b'\x00', b'\x42', b'\x80', b'\xe4', b'\x97', b'\xd0', b'\x12', b'\xfe', b'\x01',
    b'\x02', b'\x00', b'\x1a', b'\x41', b'\x80', b'\x80', b'\x04', b'\xfd', b'\x00',
    b'\x04', b'\x00', b'\xfd', b'\x1b', b'\x00', b'\x0b',
  ])
  let m = @unwasm.decode(wasm)
  let ssa_opts : @unwasm.SsaOptions = {
    simplify: [
      "addr", "bce", "licm", "expr", "constprop", "cse", "dce", "load-fwd", "store-elim",
      "range",
    ],
    verify_each_pass: false,
  }
  let out = @unwasm.transpile_with_ssa(
    m,
    @unwasm.TranspileConfig::default("test/p1_2"),
    ssa_opts,
  )
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  let rt = find_file(out.files, "rt/runtime.mbt").unwrap()
  assert_true(funcs.contains("_w2m_mem_data = rt.mem.data"))
  assert_false(funcs.contains("_w2m_mem_len"))
  assert_true(rt.contains("cannot restore shared memory with different size"))
  assert_false(rt.contains("self.mem.data ="))
  assert_false(rt.contains("self.mem.pages ="))
  assert_false(rt.contains("self.mem.byte_len ="))
}

///|
test "phase18 P1-3: scalar BCE reloads mem_len at catch handler entry" {
  let wasm = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x03', b'\x02', b'\x00',
    b'\x02', b'\x05', b'\x04', b'\x01', b'\x01', b'\x01', b'\x02', b'\x0d', b'\x03',
    b'\x01', b'\x00', b'\x00', b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72',
    b'\x6f', b'\x62', b'\x65', b'\x00', b'\x01', b'\x0a', b'\x31', b'\x02', b'\x12',
    b'\x00', b'\x41', b'\x01', b'\x40', b'\x00', b'\x1a', b'\x41', b'\x80', b'\x80',
    b'\x04', b'\x41', b'\x2a', b'\x36', b'\x02', b'\x00', b'\x08', b'\x00', b'\x0b',
    b'\x1c', b'\x00', b'\x06', b'\x40', b'\x10', b'\x00', b'\x19', b'\x01', b'\x0b',
    b'\x03', b'\x7f', b'\x20', b'\x00', b'\x28', b'\x02', b'\x00', b'\x20', b'\x00',
    b'\x45', b'\x41', b'\x80', b'\x80', b'\x04', b'\x21', b'\x00', b'\x0d', b'\x00',
    b'\x0b', b'\x0b',
  ])
  let m = @unwasm.decode(wasm)
  let ssa_opts : @unwasm.SsaOptions = {
    simplify: ["bce"],
    verify_each_pass: false,
  }
  let out = @unwasm.transpile_with_ssa(
    m,
    @unwasm.TranspileConfig::default("test/p1_3"),
    ssa_opts,
  )
  let funcs = find_file(out.files, "chunk_000/funcs.mbt").unwrap()
  assert_true(funcs.contains("_w2m_mem_len = rt.mem.byte_len"))
}

///|
test "phase18 P1-5: invalid legacy EH modules rejected at validation before dead-catch collapse" {
  let bad_delegate = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x00',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x09', b'\x01', b'\x07', b'\x00', b'\x06', b'\x40',
    b'\x01', b'\x18', b'\x01', b'\x0b',
  ])
  let bad_catch_result = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x01',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x0a', b'\x01', b'\x08', b'\x00', b'\x06', b'\x7f',
    b'\x41', b'\x07', b'\x19', b'\x0b', b'\x0b',
  ])
  let bad_rethrow = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x00',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x0b', b'\x01', b'\x09', b'\x00', b'\x06', b'\x40',
    b'\x01', b'\x19', b'\x09', b'\x01', b'\x0b', b'\x0b',
  ])
  let bad_local = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x00',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x0d', b'\x01', b'\x0b', b'\x00', b'\x06', b'\x40',
    b'\x00', b'\x20', b'\x00', b'\x1a', b'\x19', b'\x01', b'\x0b', b'\x0b',
  ])
  for bad in [bad_delegate, bad_catch_result, bad_rethrow, bad_local] {
    let m = @unwasm.decode(bad)
    let mut rejected = false
    try {
      let _ = @unwasm.transpile(
        m,
        @unwasm.TranspileConfig::default("test/bad_eh"),
      )
    } catch {
      @unwasm.TranspileError(msg) => rejected = msg.contains("invalid wasm:")
    }
    assert_true(rejected)
  }
  let ok_delegate = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x00',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x09', b'\x01', b'\x07', b'\x00', b'\x06', b'\x40',
    b'\x01', b'\x18', b'\x00', b'\x0b',
  ])
  let ok_catch = Bytes::from_array([
    b'\x00', b'\x61', b'\x73', b'\x6d', b'\x01', b'\x00', b'\x00', b'\x00', b'\x01',
    b'\x0d', b'\x03', b'\x60', b'\x00', b'\x00', b'\x60', b'\x00', b'\x01', b'\x7f',
    b'\x60', b'\x01', b'\x7f', b'\x01', b'\x7f', b'\x03', b'\x02', b'\x01', b'\x01',
    b'\x07', b'\x09', b'\x01', b'\x05', b'\x70', b'\x72', b'\x6f', b'\x62', b'\x65',
    b'\x00', b'\x00', b'\x0a', b'\x0c', b'\x01', b'\x0a', b'\x00', b'\x06', b'\x7f',
    b'\x41', b'\x07', b'\x19', b'\x41', b'\x00', b'\x0b', b'\x0b',
  ])
  for ok in [ok_delegate, ok_catch] {
    let m = @unwasm.decode(ok)
    let _ = @unwasm.transpile(m, @unwasm.TranspileConfig::default("test/ok_eh"))
  }
}

///|
test "phase18 P1-6: shared memory clamps maximum to 32767 and guards concurrent grow" {
  let type_sec = [1, 0x60, 0, 1, 0x7F]
  let func_sec = [1, 0]
  let mem_sec = [1, 0x03, 1, 4] // shared memory min=1, max=4
  let export_sec = [1, 1, 0x66, 0x00, 0]
  let f0 = [0, 0x41, 1, 0x40, 0, 0x0B]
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
  let m = @unwasm.decode(wasm)
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/shared_grow_cap"),
  )
  let mem_js = find_file(out.files, "rt/memory_shared_js.mbt").unwrap()
  assert_true(mem_js.contains("const cappedMax = Math.min(max, 32767);"))
  assert_true(
    mem_js.contains(
      "new WebAssembly.Memory({initial: init, maximum: cappedMax, shared: true})",
    ),
  )
  assert_true(mem_js.contains("max_pages: cappedMax,"))
  assert_true(
    mem_js.contains(
      "if (prev + d > 32767 || memory.buffer.byteLength > 32767 * 65536)",
    ),
  )
}

///|
test "phase18 P1-7: reject extra stack in catch and invalid unreachable EH instructions" {
  let type_sec = [2, 0x60, 0, 0, 0x60, 0, 1, 0x7F]
  let tag_sec = [1, 0, 0]
  let export_sec = [1, 1, 0x66, 0x00, 0]
  let mk = fn(sig : Int32, body : Array[Int32]) -> Bytes {
    let code_sec : Array[Int32] = [1, body.length()]
    for b in body {
      code_sec.push(b)
    }
    make_wasm([
      (1, type_sec),
      (3, [1, sig]),
      (13, tag_sec),
      (7, export_sec),
      (10, code_sec),
    ])
  }
  let cases : Array[Bytes] = [
    // catch leaves extra value on stack
    mk(1, [0, 0x06, 0x7F, 0x41, 1, 0x07, 0, 0x41, 2, 0x41, 3, 0x0B, 0x0B]),
    // catch_all leaves extra value on stack
    mk(0, [0, 0x06, 0x40, 0x41, 1, 0x1A, 0x19, 0x41, 9, 0x0B, 0x0B]),
    // unreachable throw with out-of-range tag
    mk(0, [0, 0x00, 0x08, 9, 0x0B]),
    // unreachable rethrow outside catch
    mk(0, [0, 0x00, 0x09, 0, 0x0B]),
    // unreachable delegate with out-of-range depth
    mk(0, [0, 0x00, 0x06, 0x40, 0x01, 0x18, 1, 0x0B]),
    // unreachable catch with out-of-range tag
    mk(0, [0, 0x00, 0x06, 0x40, 0x01, 0x07, 9, 0x01, 0x0B, 0x0B]),
  ]
  for bad in cases {
    let m = @unwasm.decode(bad)
    let mut rejected = false
    try {
      let _ = @unwasm.transpile(
        m,
        @unwasm.TranspileConfig::default("test/bad_eh_p1_7"),
      )
    } catch {
      @unwasm.TranspileError(msg) => rejected = msg.contains("invalid wasm:")
    }
    assert_true(rejected)
  }
  // valid unreachable rethrow inside catch_all must still transpile
  let ok = mk(0, [0, 0x06, 0x40, 0x01, 0x19, 0x00, 0x09, 0, 0x0B, 0x0B])
  let _ = @unwasm.transpile(
    @unwasm.decode(ok),
    @unwasm.TranspileConfig::default("test/ok_eh_p1_7"),
  )
}

///|
test "large-input regression: stream omits SSA dump and matches transpile_with_ssa" {
  let num_funcs = 600
  let ft : @unwasm.FuncType = { params: [@unwasm.I64], results: [@unwasm.I64], }
  let func_type_indices : Array[Int32] = []
  let codes : Array[@unwasm.FuncBody] = []
  for i = 0; i < num_funcs; i = i + 1 {
    func_type_indices.push(0)
    let body : Array[@unwasm.Instr] = if i + 1 < num_funcs {
      [
        @unwasm.LocalGet(0),
        @unwasm.I64Const(i.to_int64() + 1L),
        @unwasm.I64Add,
        @unwasm.Call(i + 1),
      ]
    } else {
      [@unwasm.LocalGet(0), @unwasm.I64Const(9007199254740993L), @unwasm.I64Add]
    }
    codes.push({ locals: [], body, })
  }
  let m : @unwasm.WasmModule = {
    types: [ft],
    imports: [],
    func_type_indices,
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "entry", kind: @unwasm.Func, index: 0, }],
    start: None,
    elems: [],
    codes,
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let cfg = @unwasm.TranspileConfig::default("test/large_stream")
  let ssa = @unwasm.SsaOptions::default()
  let full = @unwasm.transpile_with_ssa(m, cfg, ssa)
  let no_dump_files : Array[@unwasm.GeneratedFile] = []
  let mut no_dump_data : Bytes? = None
  let no_dump_stats = @unwasm.transpile_with_ssa_stream(
    m,
    cfg,
    ssa,
    fn(f) { no_dump_files.push(f) },
    fn(db) { no_dump_data = Some(db) },
    emit_ssa_dump=None,
  )
  assert_eq(no_dump_stats.num_chunks, 3)
  assert_eq(no_dump_stats.num_defined_funcs, num_funcs)
  assert_eq(no_dump_stats.ssa_functions, num_funcs)
  assert_eq(no_dump_stats.ssa_functions, full.stats.ssa_functions)
  assert_eq(no_dump_stats.num_chunks, full.stats.num_chunks)
  assert_eq(no_dump_data, full.data_bin)
  assert_eq(no_dump_files.length(), full.files.length())
  for i = 0; i < full.files.length(); i = i + 1 {
    assert_eq(no_dump_files[i].path, full.files[i].path)
    assert_eq(no_dump_files[i].content, full.files[i].content)
  }
  let stream_files : Array[@unwasm.GeneratedFile] = []
  let dump_buf = StringBuilder()
  let mut dump_chunks = 0
  let stream_stats = @unwasm.transpile_with_ssa_stream(
    m,
    cfg,
    ssa,
    fn(f) { stream_files.push(f) },
    fn(_db) { () },
    emit_ssa_dump=Some(fn(chunk) {
      dump_chunks += 1
      dump_buf.write_string(chunk)
    }),
  )
  assert_true(dump_chunks >= num_funcs)
  assert_eq(stream_stats.ssa_functions, num_funcs)
  assert_eq(stream_files.length(), full.files.length())
  assert_eq(dump_buf.to_string(), full.ssa_dump)
}

///|
test "large-input regression: deeply nested blocks and ifs complete cleanly" {
  let depth = 64
  let mut body : Array[@unwasm.Instr] = [@unwasm.LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    let next : Array[@unwasm.Instr] = if i % 2 == 0 {
      [@unwasm.Block(@unwasm.Val(@unwasm.I32), body)]
    } else {
      [
        @unwasm.LocalGet(0),
        @unwasm.If(@unwasm.Val(@unwasm.I32), body, [@unwasm.I32Const(i)]),
      ]
    }
    body = next
  }
  let m : @unwasm.WasmModule = {
    types: [{ params: [@unwasm.I32], results: [@unwasm.I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep", kind: @unwasm.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let out = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/deep_nest"),
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_true(out.ssa_dump.contains("func params=[i32] results=[i32]"))
}

///|
test "wave3: enable_inline eliminates small cross-chunk helper calls" {
  // f0(a, b) = a - b; f1(x, y) = f0(x, y) + 1; chunk_size=1 forces cross-chunk call
  let ft : @unwasm.FuncType = {
    params: [@unwasm.I32, @unwasm.I32],
    results: [@unwasm.I32],
  }
  let m : @unwasm.WasmModule = {
    types: [ft],
    imports: [],
    func_type_indices: [0, 0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "entry", kind: @unwasm.Func, index: 1, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [@unwasm.LocalGet(0), @unwasm.LocalGet(1), @unwasm.I32Sub],
      },
      {
        locals: [],
        body: [
          @unwasm.LocalGet(0),
          @unwasm.LocalGet(1),
          @unwasm.Call(0),
          @unwasm.I32Const(1),
          @unwasm.I32Add,
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let cfg_off : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/inline_off"),
    chunk_size: 1,
    enable_inline: false,
  }
  let out_off = @unwasm.transpile(m, cfg_off)
  assert_eq(out_off.stats.indirect_cross_chunk_calls, 1)

  let cfg_on : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/inline_on"),
    chunk_size: 1,
    enable_inline: true,
  }
  let out_on = @unwasm.transpile(m, cfg_on)
  assert_eq(out_on.stats.indirect_cross_chunk_calls, 0)
  assert_eq(out_on.stats.direct_intra_chunk_calls, 0)
}

///|
test "wave4: defaults are simd_mode Auto and enable_inline true" {
  let cfg = @unwasm.TranspileConfig::default("test/defaults")
  assert_eq(cfg.simd_mode, @unwasm.SimdMode::Auto)
  assert_true(cfg.enable_inline)
}

///|
test "wave4: simd_mode scalar and auto emit pure MoonBit rt/simd_scalar.mbt" {
  let ft : @unwasm.FuncType = { params: [], results: [@unwasm.I32], }
  let m : @unwasm.WasmModule = {
    types: [ft],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "main", kind: @unwasm.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body: [@unwasm.I32Const(42)], }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let out_default = @unwasm.transpile(
    m,
    @unwasm.TranspileConfig::default("test/simd_default_auto"),
  )
  assert_true(find_file(out_default.files, "rt/simd_scalar.mbt") is Some(_))

  let out_native = @unwasm.transpile(m, {
    ..@unwasm.TranspileConfig::default("test/simd_native"),
    simd_mode: @unwasm.SimdMode::Native,
  })
  assert_true(find_file(out_native.files, "rt/simd_scalar.mbt") is None)

  let cfg_scalar : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/simd_scalar"),
    simd_mode: @unwasm.SimdMode::Scalar,
  }
  let out_scalar = @unwasm.transpile(m, cfg_scalar)
  let scalar_rt = find_file(out_scalar.files, "rt/simd_scalar.mbt").unwrap()
  assert_false(scalar_rt.contains("SimdV128"))
  assert_true(scalar_rt.contains("pub fn simd_splat_i8("))
  assert_true(scalar_rt.contains("pub fn simd_pack_i64("))
  assert_true(scalar_rt.contains("pub fn simd_i32_abs("))
  assert_true(scalar_rt.contains("pub fn simd_shr_u32("))
  assert_true(scalar_rt.contains("pub fn simd_i8x4_eq("))
  assert_true(scalar_rt.contains("pub fn simd_i8x16_bitmask("))
  assert_true(scalar_rt.contains("pub fn simd_i32x4_bitmask("))
  assert_false(scalar_rt.contains("@simd."))
  let rt_pkg = find_file(out_scalar.files, "rt/moon.pkg").unwrap()
  assert_false(rt_pkg.contains("moonbitlang/core/simd"))

  let cfg_auto : @unwasm.TranspileConfig = {
    ..@unwasm.TranspileConfig::default("test/simd_auto"),
    simd_mode: @unwasm.SimdMode::Auto,
  }
  let out_auto = @unwasm.transpile(m, cfg_auto)
  assert_true(find_file(out_auto.files, "rt/simd_scalar.mbt") is Some(_))
}
