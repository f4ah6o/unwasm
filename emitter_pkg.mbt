///|
fn eval_const_i32(expr : Array[Instr]) -> Int32 {
  match expr {
    [I32Const(v)] => v
    _ => 0
  }
}

///|
/// `UInt32` の 32bit 値を 16 進 8 桁（小文字・ゼロ埋め）で描画する
/// （`internal/moon_ast` の `hex32_str` と同じ形式。v128.const の lane は
/// 常に同じ桁数で出す）。
fn eval_const_hex32_u32(value : UInt32) -> String {
  let hex = value.to_string(radix=16)
  let sb = StringBuilder()
  sb.write_string("0x")
  for i = hex.length(); i < 8; i = i + 1 {
    sb.write_char('0')
  }
  sb.write_string(hex)
  sb.to_string()
}

///|
/// Phase 7-global: `v128.const` の 16 バイト（LE 2 ワード `(lo, hi)`）を
/// `@simd.i32x4_const` の 4 個の UInt32 lane へ分解する（ビット保持）。
/// lane 順は `w0 = bits[31:0]`, `w1 = bits[63:32]`, `w2 = bits[95:64]`,
/// `w3 = bits[127:96]` で、`internal/moon_ast` の `v128_lit_str` と同じ。
fn v128_bits_mbt(lo : Int64, hi : Int64) -> String {
  "@simd.i32x4_const(" +
  eval_const_hex32_u32(lo.to_uint()) +
  ", " +
  eval_const_hex32_u32((lo >> 32).to_uint()) +
  ", " +
  eval_const_hex32_u32(hi.to_uint()) +
  ", " +
  eval_const_hex32_u32((hi >> 32).to_uint()) +
  ")"
}

///|
fn eval_const_expr_mbt(expr : Array[Instr], vt : ValType) -> String {
  match expr {
    [I32Const(v)] => v.to_string()
    [I64Const(v)] => v.to_string() + "L"
    [F32Const(v)] => "Float::reinterpret_from_int(\{v.reinterpret_as_int()})"
    [F64Const(v)] => "(\{v.reinterpret_as_int64()}L).reinterpret_as_double()"
    // Phase 7-global: v128 global の初期化（ビット保持）。
    [V128Const(lo, hi)] => v128_bits_mbt(lo, hi)
    [RefNull(_)] => "-1"
    [RefFunc(idx)] => idx.to_string()
    [GlobalGet(idx)] => "rt.g_\{idx}"
    _ => valtype_zero(vt)
  }
}

///|
fn chunk_pkg_name(chunk_id : Int32) -> String {
  let s = chunk_id.to_string()
  if chunk_id < 10 {
    "chunk_00" + s
  } else if chunk_id < 100 {
    "chunk_0" + s
  } else {
    "chunk_" + s
  }
}

///|
fn emit_bytes_literal_slice(b : Bytes, start : Int32, len : Int32) -> String {
  let sb = StringBuilder(capacity=len * 4 + 4)
  sb.write_string("b\"")
  let hex = "0123456789abcdef"
  for i = 0; i < len; i = i + 1 {
    let v = b[start + i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    sb.write_string("\\x")
    sb.write_char(hex[hi].to_int().unsafe_to_char())
    sb.write_char(hex[lo].to_int().unsafe_to_char())
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn compute_snapshot_schema_hash(m : WasmModule, plan : ModulePlan) -> Int32 {
  let mut h : UInt32 = 2166136261U
  fn mix(v : Int32) -> Unit {
    h = (h ^ v.reinterpret_as_uint()) * 16777619U
  }
  mix(plan.global_types.length())
  for vt in plan.global_types {
    let code = match vt {
      I32 => 1
      I64 => 2
      F32 => 3
      F64 => 4
      FuncRef => 5
      ExternRef => 6
      V128 => 7
    }
    mix(code)
  }
  mix(plan.table_mins.length())
  mix(m.datas.length())
  mix(m.elems.length())
  h.reinterpret_as_int()
}

///|
fn emit_rt_runtime(m : WasmModule, plan : ModulePlan) -> String {
  let sb = StringBuilder(capacity=8192)

  // Shared memory metadata
  let shared_lit = if plan.mem_shared { "true" } else { "false" }
  sb.write_string("///|\npub const MEM_SHARED : Bool = \{shared_lit}\n\n")

  let raises = if plan.eh { " raise WasmException" } else { "" }
  if plan.eh {
    sb.write_string(
      (
        #|///|
        #|pub(all) enum WasmPayload {
        #|  PayloadI32(Int)
        #|  PayloadI64(Int64)
        #|  PayloadF32(Float)
        #|  PayloadF64(Double)
        #|}
        #|
        #|///|
        #|pub(all) struct WasmTag {
        #|  index : Int
        #|  identity : Ref[Unit]
        #|}
        #|
        #|///|
        #|pub(all) suberror WasmException {
        #|  Thrown(WasmTag, Array[WasmPayload], Int)
        #|}
        #|
      ),
    )
    sb.write_string("\n")
  }

  // Host struct
  sb.write_string("///|\npub(all) struct Host {\n")
  let mut has_imports = false
  for fp in plan.funcs {
    match fp.import_field {
      Some(field) => {
        has_imports = true
        let ft = plan.canonical_sigs[fp.sig_id]
        let fty = fn_type_to_mbt(ft, "") + raises
        match fp.import_origin {
          Some((orig_mod, orig_name)) =>
            sb.write_string("  // import: \"\{orig_mod}\".\"\{orig_name}\"\n")
          None => ()
        }
        sb.write_string("  \{field} : \{fty}\n")
      }
      None => ()
    }
  }
  if !has_imports {
    sb.write_string("  _unused : Int\n")
  }
  sb.write_string("}\n\n")

  // Host::stub
  sb.write_string("///|\npub fn Host::stub() -> Host {\n  {\n")
  if !has_imports {
    sb.write_string("    _unused: 0,\n")
  } else {
    for fp in plan.funcs {
      match fp.import_field {
        Some(field) => {
          let ft = plan.canonical_sigs[fp.sig_id]
          sb.write_string("    \{field}: fn(_rt")
          for i = 0; i < ft.params.length(); i = i + 1 {
            sb.write_string(", _p\{i}")
          }
          sb.write_string(") { abort(\"unimplemented import: \{field}\") },\n")
        }
        None => ()
      }
    }
  }
  sb.write_string("  }\n}\n\n")

  // Overrides struct
  sb.write_string("///|\npub(all) struct Overrides {\n")
  let mut has_overrides = false
  for fp in plan.funcs {
    match fp.override_field {
      Some(field) => {
        has_overrides = true
        let ft = plan.canonical_sigs[fp.sig_id]
        let fty = fn_type_to_mbt(ft, "") + raises
        sb.write_string("  \{field} : (\{fty})?\n")
      }
      None => ()
    }
  }
  if !has_overrides {
    sb.write_string("  _unused : Int\n")
  }
  sb.write_string("}\n\n")

  // Overrides::none
  sb.write_string("///|\npub fn Overrides::none() -> Overrides {\n  {\n")
  if !has_overrides {
    sb.write_string("    _unused: 0,\n")
  } else {
    for fp in plan.funcs {
      match fp.override_field {
        Some(field) => sb.write_string("    \{field}: None,\n")
        None => ()
      }
    }
  }
  sb.write_string("  }\n}\n\n")

  // Runtime struct
  sb.write_string("///|\npub(all) struct Runtime {\n")
  sb.write_string("  mem : Memory\n")
  sb.write_string("  host : Host\n")
  sb.write_string("  tables : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  table_maxs : FixedArray[Int]\n")
  sb.write_string("  data_segs : FixedArray[Bytes]\n")
  sb.write_string("  elem_segs : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  func_packed : FixedArray[Int]\n")
  if plan.eh {
    sb.write_string("  eh_tags : FixedArray[WasmTag]\n")
  }
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  mut g_\{i} : \{valtype_to_mbt(plan.global_types[i])}\n")
  }
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    let ft = plan.canonical_sigs[sid]
    let fty = fn_type_to_mbt(ft, "") + raises
    sb.write_string("  fn_sig_\{sid} : FixedArray[\{fty}]\n")
  }
  sb.write_string("}\n\n")

  // Runtime::new
  let min_pages = if plan.has_memory { plan.mem_min } else { 0 }
  let max_pages = if plan.has_memory { plan.mem_max } else { 0 }
  let num_funcs = plan.funcs.length()
  sb.write_string("///|\npub fn Runtime::new(host : Host) -> Runtime {\n")
  sb.write_string("  let tables : FixedArray[FixedArray[Int]] = [\n")
  for tmin in plan.table_mins {
    sb.write_string("    FixedArray::make(\{tmin}, -1),\n")
  }
  sb.write_string("  ]\n")
  sb.write_string("  let table_maxs : FixedArray[Int] = [\n")
  for tmax in plan.table_maxs {
    sb.write_string("    \{tmax},\n")
  }
  sb.write_string("  ]\n")
  sb.write_string(
    "  let data_segs : FixedArray[Bytes] = FixedArray::make(\{m.datas.length()}, b\"\")\n",
  )
  sb.write_string(
    "  let elem_segs : FixedArray[FixedArray[Int]] = FixedArray::make(\{m.elems.length()}, [])\n",
  )
  sb.write_string("  {\n")
  sb.write_string("    mem: Memory::new(\{min_pages}, \{max_pages}),\n")
  sb.write_string("    host,\n")
  sb.write_string("    tables,\n")
  sb.write_string("    table_maxs,\n")
  sb.write_string("    data_segs,\n")
  sb.write_string("    elem_segs,\n")
  sb.write_string("    func_packed: FixedArray::make(\{num_funcs}, -1),\n")
  if plan.eh {
    sb.write_string(
      "    eh_tags: FixedArray::makei(\{m.tags.length()}, fn(index) { { index, identity: Ref(()) } }),\n",
    )
  }
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i}: \{valtype_zero(plan.global_types[i])},\n")
  }
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    let cnt = plan.sig_counts[sid]
    let ft = plan.canonical_sigs[sid]
    sb.write_string("    fn_sig_\{sid}: FixedArray::make(\{cnt}, fn(_rt")
    for p = 0; p < ft.params.length(); p = p + 1 {
      sb.write_string(", _p\{p}")
    }
    sb.write_string(") { abort(\"uninitialized func sig \{sid}\") }),\n")
  }
  sb.write_string("  }\n}\n\n")

  // Table & bulk memory/elem helpers
  sb.write_string(
    (
      #|///|
      #|pub fn Runtime::table_get(self : Runtime, tidx : Int, idx : Int) -> Int {
      #|  self.tables[tidx][idx]
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_set(self : Runtime, tidx : Int, idx : Int, val : Int) -> Unit {
      #|  self.tables[tidx][idx] = val
      #|}
      #|
      #|///|
      #|pub fn Runtime::init_func_packed_bytes(self : Runtime, start : Int, data : Bytes) -> Unit {
      #|  let n = data.length() >> 2
      #|  for i = 0; i < n; i = i + 1 {
      #|    let o = i << 2
      #|    let v = data[o].to_int() |
      #|      (data[o + 1].to_int() << 8) |
      #|      (data[o + 2].to_int() << 16) |
      #|      (data[o + 3].to_int() << 24)
      #|    self.func_packed[start + i] = v
      #|  }
      #|}
      #|
      #|///|
      #|pub fn Runtime::init_table_bytes(self : Runtime, tidx : Int, offset : Int, data : Bytes) -> Unit {
      #|  let tbl = self.tables[tidx]
      #|  let n = data.length() >> 2
      #|  for i = 0; i < n; i = i + 1 {
      #|    let o = i << 2
      #|    let v = data[o].to_int() |
      #|      (data[o + 1].to_int() << 8) |
      #|      (data[o + 2].to_int() << 16) |
      #|      (data[o + 3].to_int() << 24)
      #|    tbl[offset + i] = v
      #|  }
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_size(self : Runtime, tidx : Int) -> Int {
      #|  self.tables[tidx].length()
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_grow(self : Runtime, tidx : Int, init_v : Int, delta : Int) -> Int {
      #|  let old = self.tables[tidx]
      #|  let old_len = old.length()
      #|  let d_u = delta.reinterpret_as_uint().to_uint64()
      #|  let next_u = old_len.to_uint64() + d_u
      #|  let mx = self.table_maxs[tidx]
      #|  if (mx >= 0 && next_u > mx.to_uint64()) || next_u > 0x7FFFFFFFUL {
      #|    return -1
      #|  }
      #|  let next_len = next_u.to_int()
      #|  if delta == 0 { return old_len }
      #|  let next = FixedArray::make(next_len, init_v)
      #|  if old_len > 0 { old.blit_to(next, len=old_len) }
      #|  self.tables[tidx] = next
      #|  old_len
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_fill(self : Runtime, tidx : Int, dst : Int, val : Int, n : Int) -> Unit {
      #|  let tbl = self.tables[tidx]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > tbl.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { tbl.fill(val, start=dst, end=dst + n) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_copy(self : Runtime, dst_t : Int, src_t : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  let dt = self.tables[dst_t]
      #|  let st = self.tables[src_t]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let s_u = src.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > dt.length().to_uint64() || s_u + n_u > st.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { st.blit_to(dt, len=n, src_offset=src, dst_offset=dst) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::table_init(self : Runtime, eidx : Int, tidx : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  let seg = self.elem_segs[eidx]
      #|  let tbl = self.tables[tidx]
      #|  let d_u = dst.reinterpret_as_uint().to_uint64()
      #|  let s_u = src.reinterpret_as_uint().to_uint64()
      #|  let n_u = n.reinterpret_as_uint().to_uint64()
      #|  if d_u + n_u > tbl.length().to_uint64() || s_u + n_u > seg.length().to_uint64() {
      #|    abort("wasm trap: out of bounds table access")
      #|  }
      #|  if n > 0 { seg.blit_to(tbl, len=n, src_offset=src, dst_offset=dst) }
      #|}
      #|
      #|///|
      #|pub fn Runtime::elem_drop(self : Runtime, eidx : Int) -> Unit {
      #|  self.elem_segs[eidx] = []
      #|}
      #|
      #|///|
      #|pub fn Runtime::memory_init(self : Runtime, didx : Int, dst : Int, src : Int, n : Int) -> Unit {
      #|  self.mem.write_slice(dst, self.data_segs[didx], src, n)
      #|}
      #|
      #|///|
      #|pub fn Runtime::data_drop(self : Runtime, didx : Int) -> Unit {
      #|  self.data_segs[didx] = b""
      #|}
      #|
    ),
  )

  // Snapshot struct & Runtime::snapshot / Runtime::restore / Snapshot serialization
  let schema_hash = compute_snapshot_schema_hash(m, plan)
  let mut has_64bit_global = false
  let mut has_v128_global = false
  for vt in plan.global_types {
    match vt {
      I64 | F64 => has_64bit_global = true
      V128 => has_v128_global = true
      _ => ()
    }
  }

  sb.write_string("///|\npub(all) struct Snapshot {\n")
  sb.write_string("  mem_pages : Int\n")
  sb.write_string("  mem_data : Bytes\n")
  sb.write_string("  tables : FixedArray[FixedArray[Int]]\n")
  sb.write_string("  data_segs : FixedArray[Bytes]\n")
  sb.write_string("  elem_segs : FixedArray[FixedArray[Int]]\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  g_\{i} : \{valtype_to_mbt(plan.global_types[i])}\n")
  }
  sb.write_string("}\n\n")

  sb.write_string(
    (
      #|///|
      #|fn clone_int_arrays(src : FixedArray[FixedArray[Int]]) -> FixedArray[FixedArray[Int]] {
      #|  let out : FixedArray[FixedArray[Int]] = FixedArray::make(src.length(), [])
      #|  for i = 0; i < src.length(); i = i + 1 {
      #|    let row = src[i]
      #|    let copy = FixedArray::make(row.length(), 0)
      #|    if row.length() > 0 { row.blit_to(copy, len=row.length()) }
      #|    out[i] = copy
      #|  }
      #|  out
      #|}
      #|
      #|///|
      #|fn clone_bytes_array(src : FixedArray[Bytes]) -> FixedArray[Bytes] {
      #|  let out : FixedArray[Bytes] = FixedArray::make(src.length(), b"")
      #|  for i = 0; i < src.length(); i = i + 1 {
      #|    out[i] = src[i]
      #|  }
      #|  out
      #|}
      #|
    ),
  )

  sb.write_string(
    "///|\npub fn Runtime::snapshot(self : Runtime) -> Snapshot {\n",
  )
  sb.write_string("  {\n")
  sb.write_string("    mem_pages: self.mem.pages,\n")
  sb.write_string("    mem_data: Bytes::from_array(self.mem.data),\n")
  sb.write_string("    tables: clone_int_arrays(self.tables),\n")
  sb.write_string("    data_segs: clone_bytes_array(self.data_segs),\n")
  sb.write_string("    elem_segs: clone_int_arrays(self.elem_segs),\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i}: self.g_\{i},\n")
  }
  sb.write_string("  }\n}\n\n")

  sb.write_string(
    "///|\npub fn Runtime::restore(self : Runtime, snap : Snapshot) -> Unit {\n",
  )
  sb.write_string("  let n = snap.mem_data.length()\n")
  if plan.mem_shared {
    sb.write_string(
      "  if self.mem.byte_len != n || self.mem.pages != snap.mem_pages {\n",
    )
    sb.write_string(
      "    abort(\"wasm trap: cannot restore shared memory with different size\")\n",
    )
    sb.write_string("  }\n")
    sb.write_string("  if n > 0 {\n")
    sb.write_string(
      "    self.mem.data.blit_from_bytes(0, snap.mem_data, 0, n)\n",
    )
    sb.write_string("  }\n")
  } else {
    sb.write_string("  if self.mem.data.length() != n {\n")
    sb.write_string("    self.mem.data = FixedArray::make(n, b'\\x00')\n")
    sb.write_string("  }\n")
    sb.write_string("  if n > 0 {\n")
    sb.write_string(
      "    self.mem.data.blit_from_bytes(0, snap.mem_data, 0, n)\n",
    )
    sb.write_string("  }\n")
    sb.write_string("  self.mem.pages = snap.mem_pages\n")
    sb.write_string("  self.mem.byte_len = n\n")
  }
  sb.write_string(
    "  let nt = if self.tables.length() < snap.tables.length() { self.tables.length() } else { snap.tables.length() }\n",
  )
  sb.write_string("  for i = 0; i < nt; i = i + 1 {\n")
  sb.write_string("    let row = snap.tables[i]\n")
  sb.write_string(
    "    let dst = if self.tables[i].length() == row.length() {\n",
  )
  sb.write_string("      self.tables[i]\n")
  sb.write_string("    } else {\n")
  sb.write_string("      let copy = FixedArray::make(row.length(), 0)\n")
  sb.write_string("      self.tables[i] = copy\n")
  sb.write_string("      copy\n")
  sb.write_string("    }\n")
  sb.write_string(
    "    if row.length() > 0 { row.blit_to(dst, len=row.length()) }\n",
  )
  sb.write_string("  }\n")
  sb.write_string(
    "  let nd = if self.data_segs.length() < snap.data_segs.length() { self.data_segs.length() } else { snap.data_segs.length() }\n",
  )
  sb.write_string("  for i = 0; i < nd; i = i + 1 {\n")
  sb.write_string("    self.data_segs[i] = snap.data_segs[i]\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let ne = if self.elem_segs.length() < snap.elem_segs.length() { self.elem_segs.length() } else { snap.elem_segs.length() }\n",
  )
  sb.write_string("  for i = 0; i < ne; i = i + 1 {\n")
  sb.write_string("    let row = snap.elem_segs[i]\n")
  sb.write_string(
    "    let dst = if self.elem_segs[i].length() == row.length() {\n",
  )
  sb.write_string("      self.elem_segs[i]\n")
  sb.write_string("    } else {\n")
  sb.write_string("      let copy = FixedArray::make(row.length(), 0)\n")
  sb.write_string("      self.elem_segs[i] = copy\n")
  sb.write_string("      copy\n")
  sb.write_string("    }\n")
  sb.write_string(
    "    if row.length() > 0 { row.blit_to(dst, len=row.length()) }\n",
  )
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("  self.g_\{i} = snap.g_\{i}\n")
  }
  sb.write_string("}\n\n")

  // Binary serialization helpers (sparse 4 KiB pages)
  sb.write_string(
    (
      #|///|
      #|fn snap_push_i32(out : Array[Byte], v : Int) -> Unit {
      #|  out.push((v & 0xFF).to_byte())
      #|  out.push(((v >> 8) & 0xFF).to_byte())
      #|  out.push(((v >> 16) & 0xFF).to_byte())
      #|  out.push(((v >> 24) & 0xFF).to_byte())
      #|}
      #|
      #|///|
      #|fn snap_read_i32(raw : Bytes, pos : Ref[Int]) -> Int? {
      #|  let p = pos.val
      #|  if p + 4 > raw.length() {
      #|    return None
      #|  }
      #|  let v = raw[p].to_int() |
      #|    (raw[p + 1].to_int() << 8) |
      #|    (raw[p + 2].to_int() << 16) |
      #|    (raw[p + 3].to_int() << 24)
      #|  pos.val = p + 4
      #|  Some(v)
      #|}
      #|
    ),
  )
  if has_64bit_global {
    sb.write_string(
      (
        #|///|
        #|fn snap_push_i64(out : Array[Byte], v : Int64) -> Unit {
        #|  snap_push_i32(out, v.to_int())
        #|  snap_push_i32(out, (v >> 32).to_int())
        #|}
        #|
        #|///|
        #|fn snap_read_i64(raw : Bytes, pos : Ref[Int]) -> Int64? {
        #|  match snap_read_i32(raw, pos) {
        #|    None => None
        #|    Some(lo) =>
        #|      match snap_read_i32(raw, pos) {
        #|        None => None
        #|        Some(hi) => {
        #|          let u = lo.reinterpret_as_uint().to_uint64().reinterpret_as_int64()
        #|          Some(u | (hi.to_int64() << 32))
        #|        }
        #|      }
        #|  }
        #|}
        #|
      ),
    )
  }
  if has_v128_global {
    // Phase 7-global: v128 global の Snapshot 直列化。16 バイトを 4 個の
    // i32 lane（LE 順）として書き出し、読み出し時に `i32x4_const` で
    // ビット等価に再構成する。V128 値そのものはバイト列へ直接置けないため、
    // `@simd.i32x4_extract_lane` / `i32x4_const` を使う（rt パッケージは
    // v128 global があるとき `@simd` を import する）。
    sb.write_string(
      (
        #|///|
        #|fn snap_push_v128(out : Array[Byte], v : V128) -> Unit {
        #|  snap_push_i32(out, @simd.i32x4_extract_lane(v, 0).reinterpret_as_int())
        #|  snap_push_i32(out, @simd.i32x4_extract_lane(v, 1).reinterpret_as_int())
        #|  snap_push_i32(out, @simd.i32x4_extract_lane(v, 2).reinterpret_as_int())
        #|  snap_push_i32(out, @simd.i32x4_extract_lane(v, 3).reinterpret_as_int())
        #|}
        #|
        #|///|
        #|fn snap_read_v128(raw : Bytes, pos : Ref[Int]) -> V128? {
        #|  let w0 = match snap_read_i32(raw, pos) {
        #|    Some(v) => v
        #|    None => return None
        #|  }
        #|  let w1 = match snap_read_i32(raw, pos) {
        #|    Some(v) => v
        #|    None => return None
        #|  }
        #|  let w2 = match snap_read_i32(raw, pos) {
        #|    Some(v) => v
        #|    None => return None
        #|  }
        #|  let w3 = match snap_read_i32(raw, pos) {
        #|    Some(v) => v
        #|    None => return None
        #|  }
        #|  Some(
        #|    @simd.i32x4_const(
        #|      w0.reinterpret_as_uint(),
        #|      w1.reinterpret_as_uint(),
        #|      w2.reinterpret_as_uint(),
        #|      w3.reinterpret_as_uint(),
        #|    ),
        #|  )
        #|}
        #|
      ),
    )
  }

  sb.write_string(
    "///|\npub fn Snapshot::to_bytes(self : Snapshot) -> Bytes {\n",
  )
  sb.write_string("  let out : Array[Byte] = Array(capacity=256)\n")
  sb.write_string("  // Magic \"W2MS\", version 1, schema hash\n")
  sb.write_string("  out.push(b'\\x57')\n")
  sb.write_string("  out.push(b'\\x32')\n")
  sb.write_string("  out.push(b'\\x4D')\n")
  sb.write_string("  out.push(b'\\x53')\n")
  sb.write_string("  snap_push_i32(out, 1)\n")
  sb.write_string("  snap_push_i32(out, \{schema_hash})\n")
  sb.write_string("  snap_push_i32(out, self.mem_pages)\n")
  sb.write_string("  let mem_len = self.mem_data.length()\n")
  sb.write_string("  snap_push_i32(out, mem_len)\n")
  sb.write_string("  let page_size = 4096\n")
  sb.write_string("  let nz_pages : Array[Int] = []\n")
  sb.write_string("  let num_chunks = (mem_len + page_size - 1) / page_size\n")
  sb.write_string("  for c = 0; c < num_chunks; c = c + 1 {\n")
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    let end = if base + page_size < mem_len { base + page_size } else { mem_len }\n",
  )
  sb.write_string("    let mut nz = false\n")
  sb.write_string("    for k = base; k < end; k = k + 1 {\n")
  sb.write_string("      if self.mem_data[k] != b'\\x00' {\n")
  sb.write_string("        nz = true\n")
  sb.write_string("        break\n")
  sb.write_string("      }\n")
  sb.write_string("    }\n")
  sb.write_string("    if nz { nz_pages.push(c) }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, nz_pages.length())\n")
  sb.write_string("  for c in nz_pages {\n")
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    let end = if base + page_size < mem_len { base + page_size } else { mem_len }\n",
  )
  sb.write_string("    snap_push_i32(out, c)\n")
  sb.write_string("    snap_push_i32(out, end - base)\n")
  sb.write_string("    for k = base; k < end; k = k + 1 {\n")
  sb.write_string("      out.push(self.mem_data[k])\n")
  sb.write_string("    }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.tables.length())\n")
  sb.write_string("  for tbl in self.tables {\n")
  sb.write_string("    snap_push_i32(out, tbl.length())\n")
  sb.write_string("    for v in tbl { snap_push_i32(out, v) }\n")
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.data_segs.length())\n")
  sb.write_string("  for seg in self.data_segs {\n")
  sb.write_string("    snap_push_i32(out, seg.length())\n")
  sb.write_string(
    "    for k = 0; k < seg.length(); k = k + 1 { out.push(seg[k]) }\n",
  )
  sb.write_string("  }\n")
  sb.write_string("  snap_push_i32(out, self.elem_segs.length())\n")
  sb.write_string("  for seg in self.elem_segs {\n")
  sb.write_string("    snap_push_i32(out, seg.length())\n")
  sb.write_string("    for v in seg { snap_push_i32(out, v) }\n")
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    match plan.global_types[i] {
      I32 | FuncRef | ExternRef =>
        sb.write_string("  snap_push_i32(out, self.g_\{i})\n")
      I64 => sb.write_string("  snap_push_i64(out, self.g_\{i})\n")
      F32 =>
        sb.write_string(
          "  snap_push_i32(out, self.g_\{i}.reinterpret_as_int())\n",
        )
      F64 =>
        sb.write_string(
          "  snap_push_i64(out, self.g_\{i}.reinterpret_as_int64())\n",
        )
      V128 => sb.write_string("  snap_push_v128(out, self.g_\{i})\n")
    }
  }
  sb.write_string("  Bytes::from_array(out)\n}\n\n")

  sb.write_string(
    "///|\npub fn Snapshot::from_bytes(raw : Bytes) -> Snapshot? {\n",
  )
  sb.write_string("  if raw.length() < 12 {\n    return None\n  }\n")
  sb.write_string(
    "  if raw[0] != b'\\x57' || raw[1] != b'\\x32' || raw[2] != b'\\x4D' || raw[3] != b'\\x53' {\n    return None\n  }\n",
  )
  sb.write_string("  let pos : Ref[Int] = Ref(4)\n")
  sb.write_string(
    "  match snap_read_i32(raw, pos) {\n    Some(1) => ()\n    _ => return None\n  }\n",
  )
  sb.write_string(
    "  match snap_read_i32(raw, pos) {\n    Some(h) => if h != \{schema_hash} { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let mem_pages = match snap_read_i32(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let mem_len = match snap_read_i32(raw, pos) {\n    Some(v) => if v >= 0 { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let nz_count = match snap_read_i32(raw, pos) {\n    Some(v) => if v >= 0 { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string("  let mem_buf = FixedArray::make(mem_len, b'\\x00')\n")
  sb.write_string("  let page_size = 4096\n")
  sb.write_string("  for _i = 0; _i < nz_count; _i = _i + 1 {\n")
  sb.write_string(
    "    let c = match snap_read_i32(raw, pos) {\n      Some(v) => v\n      None => return None\n    }\n",
  )
  sb.write_string(
    "    let clen = match snap_read_i32(raw, pos) {\n      Some(v) => v\n      None => return None\n    }\n",
  )
  sb.write_string("    let base = c * page_size\n")
  sb.write_string(
    "    if c < 0 || clen < 0 || base + clen > mem_len || pos.val + clen > raw.length() {\n      return None\n    }\n",
  )
  sb.write_string("    for k = 0; k < clen; k = k + 1 {\n")
  sb.write_string("      mem_buf[base + k] = raw[pos.val + k]\n")
  sb.write_string("    }\n")
  sb.write_string("    pos.val = pos.val + clen\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let nt = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{plan.table_mins.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let tables : FixedArray[FixedArray[Int]] = FixedArray::make(nt, [])\n",
  )
  sb.write_string("  for i = 0; i < nt; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let row = FixedArray::make(len, 0)\n")
  sb.write_string("    for j = 0; j < len; j = j + 1 {\n")
  sb.write_string(
    "      row[j] = match snap_read_i32(raw, pos) {\n        Some(v) => v\n        None => return None\n      }\n",
  )
  sb.write_string("    }\n")
  sb.write_string("    tables[i] = row\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let nd = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{m.datas.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let data_segs : FixedArray[Bytes] = FixedArray::make(nd, b\"\")\n",
  )
  sb.write_string("  for i = 0; i < nd; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 && pos.val + v <= raw.length() { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let buf = FixedArray::make(len, b'\\x00')\n")
  sb.write_string(
    "    for k = 0; k < len; k = k + 1 { buf[k] = raw[pos.val + k] }\n",
  )
  sb.write_string("    pos.val = pos.val + len\n")
  sb.write_string("    data_segs[i] = Bytes::from_array(buf)\n")
  sb.write_string("  }\n")
  sb.write_string(
    "  let ne = match snap_read_i32(raw, pos) {\n    Some(v) => if v == \{m.elems.length()} { v } else { return None }\n    None => return None\n  }\n",
  )
  sb.write_string(
    "  let elem_segs : FixedArray[FixedArray[Int]] = FixedArray::make(ne, [])\n",
  )
  sb.write_string("  for i = 0; i < ne; i = i + 1 {\n")
  sb.write_string(
    "    let len = match snap_read_i32(raw, pos) {\n      Some(v) => if v >= 0 { v } else { return None }\n      None => return None\n    }\n",
  )
  sb.write_string("    let row = FixedArray::make(len, 0)\n")
  sb.write_string("    for j = 0; j < len; j = j + 1 {\n")
  sb.write_string(
    "      row[j] = match snap_read_i32(raw, pos) {\n        Some(v) => v\n        None => return None\n      }\n",
  )
  sb.write_string("    }\n")
  sb.write_string("    elem_segs[i] = row\n")
  sb.write_string("  }\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    match plan.global_types[i] {
      I32 | FuncRef | ExternRef =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i32(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
        )
      I64 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i64(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
        )
      F32 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i32(raw, pos) {\n    Some(v) => Float::reinterpret_from_int(v)\n    None => return None\n  }\n",
        )
      F64 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_i64(raw, pos) {\n    Some(v) => v.reinterpret_as_double()\n    None => return None\n  }\n",
        )
      V128 =>
        sb.write_string(
          "  let g_\{i} = match snap_read_v128(raw, pos) {\n    Some(v) => v\n    None => return None\n  }\n",
        )
    }
  }
  sb.write_string("  Some({\n")
  sb.write_string("    mem_pages,\n")
  sb.write_string("    mem_data: Bytes::from_array(mem_buf),\n")
  sb.write_string("    tables,\n")
  sb.write_string("    data_segs,\n")
  sb.write_string("    elem_segs,\n")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    sb.write_string("    g_\{i},\n")
  }
  sb.write_string("  })\n}\n\n")

  sb.to_string()
}

///|
fn emit_boot_files(
  m : WasmModule,
  plan : ModulePlan,
) -> (String, String, String, Bytes?) {
  // Pack external data.bin if needed
  let data_offsets : Array[(Int32, Int32)] = Array(capacity=m.datas.length())
  let data_bin : Bytes? = if plan.use_external_data {
    let all = FixedArray::make(plan.total_data_bytes, b'\x00')
    let mut off = 0
    for d in m.datas {
      let n = d.data.length()
      data_offsets.push((off, n))
      for i = 0; i < n; i = i + 1 {
        all[off + i] = d.data[i]
      }
      off += n
    }
    Some(Bytes::from_array(all))
  } else {
    None
  }

  // boot/register.mbt (split into small top-level helper functions for fast compilation)
  // For large modules (>= 64 funcs), delegate defined-func fn_sig_* registration to
  // per-chunk `register_chunk(rt)` and pack `func_packed` as compact little-endian Bytes.
  let use_compact_reg = plan.funcs.length() >= 64
  let reg = StringBuilder(capacity=4096)
  let mut num_batches = 0
  if use_compact_reg {
    reg.write_string(
      "///|\nfn register_imports_and_packed(rt : @rt.Runtime) -> Unit {\n",
    )
    // Pack func_packed in 512-int (2048-byte) chunks
    let fp_chunk = 512
    let total_f = plan.funcs.length()
    let mut fi0 = 0
    while fi0 < total_f {
      let n = if total_f - fi0 < fp_chunk { total_f - fi0 } else { fp_chunk }
      let buf : Array[Byte] = Array(capacity=n * 4)
      for k = 0; k < n; k = k + 1 {
        let fp = plan.funcs[fi0 + k]
        let v = if fp.chunk_id == -2 {
          -1
        } else {
          (fp.sig_id << 20) | fp.slot_in_sig
        }
        buf.push((v & 0xFF).to_byte())
        buf.push(((v >> 8) & 0xFF).to_byte())
        buf.push(((v >> 16) & 0xFF).to_byte())
        buf.push(((v >> 24) & 0xFF).to_byte())
      }
      let bbytes = Bytes::from_array(buf)
      let lit = emit_bytes_literal_slice(bbytes, 0, bbytes.length())
      reg.write_string("  rt.init_func_packed_bytes(\{fi0}, \{lit})\n")
      fi0 = fi0 + n
    }
    // Register imported funcs and dropped-override stubs
    for fp in plan.funcs {
      if fp.chunk_id == -2 {
        continue
      }
      match fp.import_field {
        Some(field) =>
          reg.write_string(
            "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = rt.host.\{field}\n",
          )
        None =>
          if fp.chunk_id == -3 {
            let ft = plan.canonical_sigs[fp.sig_id]
            let label = match fp.override_field {
              Some(f) => f
              None => fp.mbt_name
            }
            reg.write_string(
              "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = fn(_rt",
            )
            for p = 0; p < ft.params.length(); p = p + 1 {
              reg.write_string(", _p\{p}")
            }
            reg.write_string(
              ") { abort(\"unimplemented override: \{label}\") }\n",
            )
          }
      }
    }
    for c = 0; c < plan.num_chunks; c = c + 1 {
      let cname = chunk_pkg_name(c)
      reg.write_string("  @\{cname}.register_chunk(rt)\n")
    }
    reg.write_string("}\n\n")
  } else {
    let reg_batch = 500
    num_batches = (plan.funcs.length() + reg_batch - 1) / reg_batch
    for b = 0; b < num_batches; b = b + 1 {
      reg.write_string(
        "///|\nfn register_funcs_\{b}(rt : @rt.Runtime) -> Unit {\n",
      )
      let start_f = b * reg_batch
      let end_f = if start_f + reg_batch < plan.funcs.length() {
        start_f + reg_batch
      } else {
        plan.funcs.length()
      }
      for fi = start_f; fi < end_f; fi = fi + 1 {
        let fp = plan.funcs[fi]
        if fp.chunk_id == -2 {
          continue
        }
        let packed = (fp.sig_id << 20) | fp.slot_in_sig
        reg.write_string("  rt.func_packed[\{fp.wasm_idx}] = \{packed}\n")
        match fp.import_field {
          Some(field) =>
            reg.write_string(
              "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = rt.host.\{field}\n",
            )
          None =>
            if fp.chunk_id == -3 {
              let ft = plan.canonical_sigs[fp.sig_id]
              let label = match fp.override_field {
                Some(f) => f
                None => fp.mbt_name
              }
              reg.write_string(
                "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = fn(_rt",
              )
              for p = 0; p < ft.params.length(); p = p + 1 {
                reg.write_string(", _p\{p}")
              }
              reg.write_string(
                ") { abort(\"unimplemented override: \{label}\") }\n",
              )
            } else {
              let cname = chunk_pkg_name(fp.chunk_id)
              let reg_name = eh_reg_name(plan, fp)
              reg.write_string(
                "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = @\{cname}.\{reg_name}\n",
              )
            }
        }
      }
      reg.write_string("}\n\n")
    }
  }

  // apply_overrides
  reg.write_string(
    "///|\nfn apply_overrides(rt : @rt.Runtime, overrides : @rt.Overrides) -> Unit {\n",
  )
  let mut has_overrides = false
  for fp in plan.funcs {
    match fp.override_field {
      Some(field) => {
        has_overrides = true
        reg.write_string("  match overrides.\{field} {\n")
        reg.write_string(
          "    Some(f) => rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = f\n",
        )
        reg.write_string("    None => ()\n")
        reg.write_string("  }\n")
      }
      None => ()
    }
  }
  if !has_overrides {
    reg.write_string("  ignore(rt)\n  ignore(overrides)\n")
  }
  reg.write_string("}\n\n")

  let raises = if plan.eh && m.start is Some(_) {
    " raise @rt.WasmException"
  } else {
    ""
  }
  reg.write_string(
    "///|\nfn register_all(rt : @rt.Runtime, data_bin : Bytes, overrides : @rt.Overrides) -> Unit\{raises} {\n",
  )
  reg.write_string("  ignore(data_bin)\n")
  if use_compact_reg {
    reg.write_string("  register_imports_and_packed(rt)\n")
  } else {
    for b = 0; b < num_batches; b = b + 1 {
      reg.write_string("  register_funcs_\{b}(rt)\n")
    }
  }
  reg.write_string("  apply_overrides(rt, overrides)\n")

  // Initialize defined globals
  for i = 0; i < m.globals.length(); i = i + 1 {
    let g = m.globals[i]
    let gidx = plan.num_imported_globals + i
    let expr = eval_const_expr_mbt(g.init, g.val_type)
    reg.write_string("  rt.g_\{gidx} = \{expr}\n")
  }

  // Initialize element segments & active table entries
  for i = 0; i < m.elems.length(); i = i + 1 {
    let seg = m.elems[i]
    match seg.mode {
      Active(tidx, offset_expr) => {
        let off = eval_const_i32(offset_expr)
        let n_elem = seg.func_indices.length()
        if n_elem >= 64 {
          let elem_chunk = 512
          let mut j0 = 0
          while j0 < n_elem {
            let n = if n_elem - j0 < elem_chunk {
              n_elem - j0
            } else {
              elem_chunk
            }
            let buf : Array[Byte] = Array(capacity=n * 4)
            for k = 0; k < n; k = k + 1 {
              let v = seg.func_indices[j0 + k]
              buf.push((v & 0xFF).to_byte())
              buf.push(((v >> 8) & 0xFF).to_byte())
              buf.push(((v >> 16) & 0xFF).to_byte())
              buf.push(((v >> 24) & 0xFF).to_byte())
            }
            let bbytes = Bytes::from_array(buf)
            let lit = emit_bytes_literal_slice(bbytes, 0, bbytes.length())
            reg.write_string(
              "  rt.init_table_bytes(\{tidx}, \{off + j0}, \{lit})\n",
            )
            j0 = j0 + n
          }
        } else {
          for j = 0; j < n_elem; j = j + 1 {
            reg.write_string(
              "  rt.table_set(\{tidx}, \{off + j}, \{seg.func_indices[j]})\n",
            )
          }
        }
      }
      Passive => {
        reg.write_string("  rt.elem_segs[\{i}] = [")
        for j = 0; j < seg.func_indices.length(); j = j + 1 {
          if j > 0 {
            reg.write_string(", ")
          }
          reg.write_string(seg.func_indices[j].to_string())
        }
        reg.write_string("]\n")
      }
      Declarative => ()
    }
  }

  // Initialize data segments
  for i = 0; i < m.datas.length(); i = i + 1 {
    let seg = m.datas[i]
    if plan.use_external_data {
      let (bin_off, bin_len) = data_offsets[i]
      match seg.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          reg.write_string(
            "  rt.mem.write_slice(\{mem_off}, data_bin, \{bin_off}, \{bin_len})\n",
          )
        }
        Passive => {
          reg.write_string("  {\n")
          reg.write_string(
            "    let buf = FixedArray::make(\{bin_len}, b'\\x00')\n",
          )
          reg.write_string(
            "    buf.blit_from_bytes(0, data_bin, \{bin_off}, \{bin_len})\n",
          )
          reg.write_string(
            "    rt.data_segs[\{i}] = buf.unsafe_reinterpret_as_bytes()\n",
          )
          reg.write_string("  }\n")
        }
      }
    } else {
      let inline_chunk = 2048
      let total_len = seg.data.length()
      match seg.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          if total_len == 0 {
            ()
          } else {
            let mut off = 0
            while off < total_len {
              let n = if total_len - off < inline_chunk {
                total_len - off
              } else {
                inline_chunk
              }
              let lit = emit_bytes_literal_slice(seg.data, off, n)
              let dst = mem_off + off
              reg.write_string("  rt.mem.write_bytes(\{dst}, \{lit})\n")
              off = off + n
            }
          }
        }
        Passive =>
          if total_len <= inline_chunk {
            let lit = emit_bytes_literal_slice(seg.data, 0, total_len)
            reg.write_string("  rt.data_segs[\{i}] = \{lit}\n")
          } else {
            reg.write_string("  {\n")
            reg.write_string(
              "    let buf = FixedArray::make(\{total_len}, b'\\x00')\n",
            )
            let mut off = 0
            while off < total_len {
              let n = if total_len - off < inline_chunk {
                total_len - off
              } else {
                inline_chunk
              }
              let lit = emit_bytes_literal_slice(seg.data, off, n)
              reg.write_string(
                "    buf.blit_from_bytes(\{off}, \{lit}, 0, \{n})\n",
              )
              off = off + n
            }
            reg.write_string(
              "    rt.data_segs[\{i}] = Bytes::from_array(buf)\n",
            )
            reg.write_string("  }\n")
          }
      }
    }
  }

  // Start function
  match m.start {
    Some(fidx) => {
      let fp = plan.funcs[fidx]
      match (fp.override_field, fp.import_field) {
        (None, None) if fp.chunk_id >= 0 => {
          let cname = chunk_pkg_name(fp.chunk_id)
          reg.write_string("  @\{cname}.\{fp.mbt_name}(rt)\n")
        }
        (None, Some(field)) => reg.write_string("  (rt.host.\{field})(rt)\n")
        _ =>
          reg.write_string(
            "  (rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}])(rt)\n",
          )
      }
    }
    None => ()
  }
  reg.write_string("}\n")

  // boot/module.mbt
  let mod_sb = StringBuilder(capacity=2048)
  mod_sb.write_string(
    (
      #|///|
      #|pub(all) struct Module {
      #|  rt : @rt.Runtime
      #|}
      #|
      #|///|
      #|pub fn Module::new(
      #|  host? : @rt.Host = @rt.Host::stub(),
      #|  overrides? : @rt.Overrides = @rt.Overrides::none(),
      #|  data_bin? : Bytes = b"",
      #|) -> Module__EH_NEW_RAISES__ {
      #|  let rt = @rt.Runtime::new(host)
      #|  register_all(rt, data_bin, overrides)
      #|  { rt, }
      #|}
      #|
      #|///|
      #|pub fn Module::snapshot(self : Module) -> @rt.Snapshot {
      #|  self.rt.snapshot()
      #|}
      #|
      #|///|
      #|pub fn Module::restore(self : Module, snap : @rt.Snapshot) -> Unit {
      #|  self.rt.restore(snap)
      #|}
      #|
    ).replace(old="__EH_NEW_RAISES__", new=raises),
  )

  let used_export_names : Map[String, Int32] = Map([])
  used_export_names["new"] = 1
  used_export_names["snapshot"] = 1
  used_export_names["restore"] = 1
  for exp in m.exports {
    let base = sanitize_ident(exp.name)
    let mname = match used_export_names.get(base) {
      None => {
        used_export_names[base] = 1
        base
      }
      Some(c) => {
        used_export_names[base] = c + 1
        base + "_" + c.to_string()
      }
    }
    match exp.kind {
      Func => {
        let fp = plan.funcs[exp.index]
        let ft = plan.canonical_sigs[fp.sig_id]
        mod_sb.write_string("\n///|\npub fn Module::\{mname}(self : Module")
        for i = 0; i < ft.params.length(); i = i + 1 {
          mod_sb.write_string(", p_\{i} : \{valtype_to_mbt(ft.params[i])}")
        }
        let exp_raises = if plan.eh { " raise @rt.WasmException" } else { "" }
        mod_sb.write_string(
          ") -> \{results_to_mbt(ft.results)}\{exp_raises} {\n",
        )
        match (fp.override_field, fp.import_field) {
          (None, None) if fp.chunk_id >= 0 => {
            let cname = chunk_pkg_name(fp.chunk_id)
            mod_sb.write_string("  @\{cname}.\{fp.mbt_name}(self.rt")
          }
          (None, Some(field)) =>
            mod_sb.write_string("  (self.rt.host.\{field})(self.rt")
          _ =>
            mod_sb.write_string(
              "  (self.rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}])(self.rt",
            )
        }
        for i = 0; i < ft.params.length(); i = i + 1 {
          mod_sb.write_string(", p_\{i}")
        }
        mod_sb.write_string(")\n}\n")
      }
      Global => {
        let vt = plan.global_types[exp.index]
        mod_sb.write_string(
          "\n///|\npub fn Module::\{mname}(self : Module) -> \{valtype_to_mbt(vt)} {\n",
        )
        mod_sb.write_string("  self.rt.g_\{exp.index}\n}\n")
      }
      Memory => {
        mod_sb.write_string(
          "\n///|\npub fn Module::\{mname}(self : Module) -> @rt.Memory {\n",
        )
        mod_sb.write_string("  self.rt.mem\n}\n")
      }
      Tag => {
        mod_sb.write_string(
          "\n///|\npub fn Module::\{mname}(self : Module) -> @rt.WasmTag {\n",
        )
        mod_sb.write_string("  self.rt.eh_tags[\{exp.index}]\n}\n")
      }
      Table => ()
    }
  }

  let reg_src = reg.to_string()
  let boot_has_simd = reg_src.contains("@simd.")
  // boot/moon.pkg: v128 global 初期化（`@simd.i32x4_const`）を `register_all` に
  // 出すときだけ `@simd` import と実験的パッケージの許可・警告抑制を追加する。
  // それ以外は従来とバイト単位で同一（既存生成物を変えない）。
  let pkg_sb = StringBuilder(capacity=512)
  pkg_sb.write_string("import {\n")
  pkg_sb.write_string("  \"\{plan.mod_name}/rt\" @rt,\n")
  for c = 0; c < plan.num_chunks; c = c + 1 {
    let cname = chunk_pkg_name(c)
    pkg_sb.write_string("  \"\{plan.mod_name}/\{cname}\" @\{cname},\n")
  }
  if boot_has_simd {
    pkg_sb.write_string("  \"moonbitlang/core/simd\" @simd,\n")
  }
  pkg_sb.write_string("}\n")
  if boot_has_simd {
    pkg_sb.write_string(
      "\noptions(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n",
    )
    pkg_sb.write_string("warnings = \"-alert_experimental\"\n")
  }
  (pkg_sb.to_string(), reg_src, mod_sb.to_string(), data_bin)
}

///|
fn json_escape_str(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 2)
  sb.write_char('"')
  for ch in s {
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else if ch == '\r' {
      sb.write_string("\\r")
    } else if ch == '\t' {
      sb.write_string("\\t")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn func_ref_symbol(plan : ModulePlan, fidx : Int32) -> String? {
  if fidx < 0 || fidx >= plan.funcs.length() {
    return None
  }
  let fp = plan.funcs[fidx]
  if fp.chunk_id == -2 {
    return None
  }
  match fp.import_field {
    Some(field) => Some("host." + field)
    None => Some(fp.mbt_name)
  }
}

///|
fn collect_fn_meta_edges(
  instrs : Array[Instr],
  plan : ModulePlan,
  direct : Map[String, Bool],
  indirect_sigs : Map[Int32, Bool],
  ref_funcs : Map[Int32, Bool],
) -> Unit {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        Call(fidx) =>
          match func_ref_symbol(plan, fidx) {
            Some(sym) => direct[sym] = true
            None => ()
          }
        CallIndirect(tidx, _) =>
          if tidx >= 0 && tidx < plan.type_to_sig.length() {
            indirect_sigs[plan.type_to_sig[tidx]] = true
          }
        RefFunc(fidx) => ref_funcs[fidx] = true
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push(c.body)
          }
          stack.push(body)
        }
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(else_b)
          stack.push(then_b)
        }
        _ => ()
      }
    }
  }
}

///|
fn emit_w2m_meta_json(m : WasmModule, plan : ModulePlan) -> String {
  let sb = StringBuilder(capacity=8192)
  let min_pages = if plan.has_memory { plan.mem_min } else { 0 }
  let max_pages = if plan.has_memory { plan.mem_max } else { 0 }
  sb.write_string("{\n")
  sb.write_string("  \"schema\": 2,\n")
  sb.write_string("  \"module\": \{json_escape_str(plan.mod_name)},\n")
  sb.write_string("  \"memInitial\": \{min_pages},\n")
  sb.write_string("  \"memMax\": \{max_pages},\n")
  let shared_s = if plan.mem_shared { "true" } else { "false" }
  sb.write_string("  \"memShared\": \{shared_s},\n")

  if plan.eh {
    sb.write_string("  \"legacyExceptions\": true,\n")
  }

  // sigLengths
  sb.write_string("  \"sigLengths\": {")
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    if sid > 0 {
      sb.write_string(", ")
    }
    sb.write_string("\"fn_sig_\{sid}\": \{plan.sig_counts[sid]}")
  }
  sb.write_string("},\n")

  // imports & hostAssigns & chunkAssigns & funcPacked
  sb.write_string("  \"imports\": [")
  let mut imp_first = true
  for fp in plan.funcs {
    match (fp.import_field, fp.import_origin) {
      (Some(field), Some((omod, oname))) => {
        if !imp_first {
          sb.write_string(", ")
        }
        imp_first = false
        sb.write_string(
          "[\{json_escape_str(omod)}, \{json_escape_str(oname)}, \{json_escape_str(field)}, \{fp.sig_id}, \{fp.slot_in_sig}]",
        )
      }
      _ => ()
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"hostAssigns\": [")
  let mut ha_first = true
  for fp in plan.funcs {
    match fp.import_field {
      Some(field) => {
        if !ha_first {
          sb.write_string(", ")
        }
        ha_first = false
        sb.write_string(
          "[\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \{json_escape_str(field)}]",
        )
      }
      None => ()
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"chunkAssigns\": [")
  let mut ca_first = true
  for fp in plan.funcs {
    if fp.chunk_id >= 0 {
      if !ca_first {
        sb.write_string(", ")
      }
      ca_first = false
      let cname = chunk_pkg_name(fp.chunk_id)
      let is_ov = if fp.override_field is Some(_) { "true" } else { "false" }
      sb.write_string(
        "[\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \"\{cname}\", \"\{fp.mbt_name}\", \{fp.wasm_idx}, \{is_ov}]",
      )
    }
  }
  sb.write_string("],\n")

  sb.write_string("  \"funcPacked\": [")
  for i = 0; i < plan.funcs.length(); i = i + 1 {
    if i > 0 {
      sb.write_string(",")
    }
    let fp = plan.funcs[i]
    if fp.chunk_id == -2 {
      sb.write_string("-1")
    } else {
      let packed = (fp.sig_id << 20) | fp.slot_in_sig
      sb.write_string(packed.to_string())
    }
  }
  sb.write_string("],\n")

  // table0
  sb.write_string("  \"table0\": [")
  if plan.table_mins.length() > 0 {
    let t0_len = plan.table_mins[0]
    let t0 = FixedArray::make(t0_len, -1)
    for elem in m.elems {
      match elem.mode {
        Active(table_idx, offset_expr) =>
          if table_idx == 0 {
            let off = eval_const_i32(offset_expr)
            for j = 0; j < elem.func_indices.length(); j = j + 1 {
              let idx = off + j
              if idx >= 0 && idx < t0_len {
                t0[idx] = elem.func_indices[j]
              }
            }
          }
        _ => ()
      }
    }
    for j = 0; j < t0_len; j = j + 1 {
      if j > 0 {
        sb.write_string(",")
      }
      sb.write_string(t0[j].to_string())
    }
  }
  sb.write_string("],\n")

  // dataWrites
  sb.write_string("  \"dataWrites\": [")
  if plan.use_external_data {
    let mut dw_first = true
    let mut bin_off = 0
    for d in m.datas {
      let dlen = d.data.length()
      match d.mode {
        Active(_, offset_expr) => {
          let mem_off = eval_const_i32(offset_expr)
          if !dw_first {
            sb.write_string(", ")
          }
          dw_first = false
          sb.write_string("[\{mem_off}, \{bin_off}, \{dlen}]")
        }
        Passive => ()
      }
      bin_off += dlen
    }
  }
  sb.write_string("],\n")

  // globalsInit & globalsTypes
  sb.write_string("  \"globalsInit\": {")
  let mut gi_first = true
  for i = 0; i < m.globals.length(); i = i + 1 {
    let gidx = plan.num_imported_globals + i
    let g = m.globals[i]
    let val_json = match g.init {
      [I32Const(v)] => v.to_string()
      [I64Const(v)] => json_escape_str(v.to_string() + "n")
      [F32Const(v)] =>
        json_escape_str("f32:" + v.reinterpret_as_int().to_string())
      [F64Const(v)] =>
        json_escape_str("f64:" + v.reinterpret_as_int64().to_string())
      [RefNull(_)] => "-1"
      [RefFunc(idx)] => idx.to_string()
      [GlobalGet(idx)] => json_escape_str("g_" + idx.to_string())
      _ => "0"
    }
    if !gi_first {
      sb.write_string(", ")
    }
    gi_first = false
    sb.write_string("\"g_\{gidx}\": \{val_json}")
  }
  sb.write_string("},\n")

  sb.write_string("  \"globalsTypes\": {")
  for i = 0; i < plan.global_types.length(); i = i + 1 {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string("\"g_\{i}\": \"\{valtype_to_mbt(plan.global_types[i])}\"")
  }
  sb.write_string("},\n")

  // startCall
  match m.start {
    Some(sidx) => {
      let fp = plan.funcs[sidx]
      sb.write_string(
        "  \"startCall\": [\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}],\n",
      )
    }
    None => sb.write_string("  \"startCall\": null,\n")
  }

  // exportsFn & exportsGlobal
  sb.write_string("  \"exportsFn\": {")
  let mut ef_first = true
  for exp in m.exports {
    match exp.kind {
      Func => {
        let fp = plan.funcs[exp.index]
        if fp.chunk_id != -2 {
          if !ef_first {
            sb.write_string(", ")
          }
          ef_first = false
          sb.write_string(
            "\{json_escape_str(exp.name)}: [\"fn_sig_\{fp.sig_id}\", \{fp.slot_in_sig}, \{fp.wasm_idx}]",
          )
        }
      }
      _ => ()
    }
  }
  sb.write_string("},\n")

  sb.write_string("  \"exportsGlobal\": {")
  let mut eg_first = true
  for exp in m.exports {
    match exp.kind {
      Global => {
        if !eg_first {
          sb.write_string(", ")
        }
        eg_first = false
        sb.write_string("\{json_escape_str(exp.name)}: \"g_\{exp.index}\"")
      }
      _ => ()
    }
  }
  sb.write_string("},\n")

  // Collect addressTakenBySig and callGraph
  let addr_taken_fidxs : Map[Int32, Bool] = Map([])
  for elem in m.elems {
    for fidx in elem.func_indices {
      if fidx >= 0 {
        addr_taken_fidxs[fidx] = true
      }
    }
  }
  for g in m.globals {
    match g.init {
      [RefFunc(fidx)] => addr_taken_fidxs[fidx] = true
      _ => ()
    }
  }

  sb.write_string("  \"callGraph\": {\n")
  let cg_entries : Array[(Int32, FuncPlan)] = []
  for def_i in plan.reachable_def_indices {
    let fidx = plan.num_imported_funcs + def_i
    cg_entries.push((def_i, plan.funcs[fidx]))
  }
  cg_entries.sort_by(fn(a, b) { a.1.wasm_idx.compare(b.1.wasm_idx) })
  for i = 0; i < cg_entries.length(); i = i + 1 {
    let (def_i, fp) = cg_entries[i]
    let direct_map : Map[String, Bool] = Map([])
    let ind_map : Map[Int32, Bool] = Map([])
    if def_i >= 0 && def_i < m.codes.length() {
      collect_fn_meta_edges(
        m.codes[def_i].body,
        plan,
        direct_map,
        ind_map,
        addr_taken_fidxs,
      )
    }
    let direct_list : Array[String] = []
    direct_map.each(fn(k, _) { direct_list.push(k) })
    direct_list.sort()
    let ind_list : Array[Int32] = []
    ind_map.each(fn(k, _) { ind_list.push(k) })
    ind_list.sort()

    let cname = chunk_pkg_name(fp.chunk_id)
    sb.write_string(
      "    \"\{fp.mbt_name}\": {\"chunk\": \"\{cname}\", \"sig\": \"fn_sig_\{fp.sig_id}\", \"slot\": \{fp.slot_in_sig}, \"direct\": [",
    )
    for j = 0; j < direct_list.length(); j = j + 1 {
      if j > 0 {
        sb.write_string(", ")
      }
      sb.write_string(json_escape_str(direct_list[j]))
    }
    sb.write_string("], \"indirectSigs\": [")
    for j = 0; j < ind_list.length(); j = j + 1 {
      if j > 0 {
        sb.write_string(", ")
      }
      sb.write_string("\"fn_sig_\{ind_list[j]}\"")
    }
    sb.write_string("]}")
    if i + 1 < cg_entries.length() {
      sb.write_string(",")
    }
    sb.write_string("\n")
  }
  sb.write_string("  },\n")

  // addressTakenBySig
  let by_sig : Map[Int32, Array[String]] = Map([])
  let taken_list : Array[Int32] = []
  addr_taken_fidxs.each(fn(fidx, _) { taken_list.push(fidx) })
  taken_list.sort()
  for fidx in taken_list {
    if fidx >= 0 && fidx < plan.funcs.length() {
      let fp = plan.funcs[fidx]
      match func_ref_symbol(plan, fidx) {
        Some(sym) =>
          match by_sig.get(fp.sig_id) {
            Some(arr) => arr.push(sym)
            None => by_sig[fp.sig_id] = [sym]
          }
        None => ()
      }
    }
  }
  sb.write_string("  \"addressTakenBySig\": {")
  let mut ats_first = true
  for sid = 0; sid < plan.canonical_sigs.length(); sid = sid + 1 {
    match by_sig.get(sid) {
      Some(arr) => {
        arr.sort()
        if !ats_first {
          sb.write_string(", ")
        }
        ats_first = false
        sb.write_string("\"fn_sig_\{sid}\": [")
        for j = 0; j < arr.length(); j = j + 1 {
          if j > 0 {
            sb.write_string(", ")
          }
          sb.write_string(json_escape_str(arr[j]))
        }
        sb.write_string("]")
      }
      None => ()
    }
  }
  sb.write_string("}\n")
  sb.write_string("}\n")
  sb.to_string()
}

///|
/// 生成コードの 1 行が行コメントか（trim 後の先頭が `//`）。
/// 生成するコメントは `// wasm func #N: <name>` と `///|
/// Phase 23: zero-copy scan of `src` for `needle` outside `//` comment lines.
/// Avoids allocating full multi-megabyte chunk copies during finalization.
fn chunk_has_noncomment_substr(src : String, needle : String) -> Bool {
  let nlen = needle.length()
  let slen = src.length()
  if nlen == 0 || slen < nlen {
    return false
  }
  if !src.contains(needle) {
    return false
  }
  let first = needle[0]
  let mut i = 0
  while i < slen {
    let mut j = i
    while j < slen && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r') {
      j += 1
    }
    let is_comment = j + 1 < slen && src[j] == '/' && src[j + 1] == '/'
    let mut eol = j
    while eol < slen && src[eol] != '\n' {
      eol += 1
    }
    if !is_comment && eol - j >= nlen {
      let limit = eol - nlen
      let mut k = j
      while k <= limit {
        if src[k] == first {
          let mut m = 1
          while m < nlen && src[k + m] == needle[m] {
            m += 1
          }
          if m == nlen {
            return true
          }
        }
        k += 1
      }
    }
    i = eol + 1
  }
  false
}

///|
/// 生成 chunk パッケージの `moon.pkg`。SIMD（`@simd` 呼び出し）を含む chunk
/// だけ `moonbitlang/core/simd` の import と実験的パッケージの許可を追加する。
/// `has_simd = false` のときは従来とバイト単位で同一（既存 golden を変えない）。
fn chunk_pkg_template(
  mod_name : String,
  has_simd : Bool,
  has_eh~ : Bool = false,
  scalar_split~ : Bool = false,
) -> String {
  let sb = StringBuilder()
  sb.write_string("import {\n  \"\{mod_name}/rt\" @rt,\n")
  if has_simd {
    sb.write_string("  \"moonbitlang/core/simd\" @simd,\n")
  }
  sb.write_string("}\n\n")
  if has_simd && scalar_split {
    sb.write_string(
      "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n  targets: {\n    \"funcs.mbt\": [ \"not\", \"js\", \"wasm-gc\" ],\n    \"funcs_scalar.mbt\": [ \"js\", \"wasm-gc\" ],\n  },\n)\n\n",
    )
  } else if has_simd {
    // S0 の実測（docs/simd/constraints.md §2.4）: 実験的パッケージの
    // 警告は消費側の options で許可する。chunk ごとに必要な場合だけ出す。
    sb.write_string(
      "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n",
    )
  } else if scalar_split {
    sb.write_string(
      "options(\n  targets: {\n    \"funcs.mbt\": [ \"not\", \"js\", \"wasm-gc\" ],\n    \"funcs_scalar.mbt\": [ \"js\", \"wasm-gc\" ],\n  },\n)\n\n",
    )
  }
  let unused_pkg = if scalar_split && has_simd { "-unused_package" } else { "" }
  if has_eh {
    sb.write_string("warnings = \"-1-2-10-14-15-24-37\{unused_pkg}\"\n")
  } else {
    sb.write_string("warnings = \"-1-2-10-14-15-37\{unused_pkg}\"\n")
  }
  sb.to_string()
}

///|
fn eh_reg_name(plan : ModulePlan, fp : FuncPlan) -> String {
  if plan.eh && !plan.func_may_throw[fp.wasm_idx] {
    fp.mbt_name + "_eh"
  } else {
    fp.mbt_name
  }
}

///|
fn emit_eh_wrapper(plan : ModulePlan, fp : FuncPlan) -> String {
  let ft = plan.canonical_sigs[fp.sig_id]
  let sb = StringBuilder(capacity=128)
  sb.write_string("\n///|\npub fn \{fp.mbt_name}_eh(rt : @rt.Runtime")
  for i = 0; i < ft.params.length(); i = i + 1 {
    sb.write_string(", p_\{i} : \{valtype_to_mbt(ft.params[i])}")
  }
  sb.write_string(
    ") -> \{results_to_mbt(ft.results)} raise @rt.WasmException {\n  \{fp.mbt_name}(rt",
  )
  for i = 0; i < ft.params.length(); i = i + 1 {
    sb.write_string(", p_\{i}")
  }
  sb.write_string(")\n}\n")
  sb.to_string()
}

///|
fn prepend_simd_helpers(src : String) -> String {
  let need_quiet_f32x4 = chunk_has_noncomment_substr(src, "_w2m_quiet_f32x4(")
  let need_quiet_f64x2 = chunk_has_noncomment_substr(src, "_w2m_quiet_f64x2(")
  let need_neg_f32x4 = chunk_has_noncomment_substr(src, "_w2m_neg_f32x4(")
  let need_neg_f64x2 = chunk_has_noncomment_substr(src, "_w2m_neg_f64x2(")
  let need_pmin_f32x4 = chunk_has_noncomment_substr(src, "_w2m_pmin_f32x4(")
  let need_pmax_f32x4 = chunk_has_noncomment_substr(src, "_w2m_pmax_f32x4(")
  let need_pmin_f64x2 = chunk_has_noncomment_substr(src, "_w2m_pmin_f64x2(")
  let need_pmax_f64x2 = chunk_has_noncomment_substr(src, "_w2m_pmax_f64x2(")
  if need_quiet_f32x4 ||
    need_neg_f32x4 ||
    need_pmin_f32x4 ||
    need_pmax_f32x4 ||
    need_quiet_f64x2 ||
    need_neg_f64x2 ||
    need_pmin_f64x2 ||
    need_pmax_f64x2 {
    simd_helpers_source(
      need_quiet_f32x4, need_neg_f32x4, need_pmin_f32x4, need_pmax_f32x4, need_quiet_f64x2,
      need_neg_f64x2, need_pmin_f64x2, need_pmax_f64x2,
    ) +
    src
  } else {
    src
  }
}

///|
/// SIMD S6b: signaling NaN quieting ヘルパ（f32x4）の定義。chunk の funcs に
/// `_w2m_quiet_f32x4(` が現れるときだけ先頭へ追加する。
/// Wasm 仕様は算術 NaN に quiet bit を要求するが、core simd の
/// `f32x4_min/max/ceil/floor/trunc/nearest` は signaling NaN のビットを
/// そのまま返す（`0x7fa00000`）。絶対値を整数ビットとして見て NaN lane
/// （abs > 0x7f800000）にだけ quiet bit（0x00400000）を OR する。
/// 非 NaN・±0・inf・qNaN のビットは変えない。
fn simd_quiet_f32x4_helper() -> String {
  "///|\n" +
  "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n" +
  "  let abs = @simd.v128_and_(v, @simd.i32x4_const(0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff))\n" +
  "  let nan = @simd.i32x4_gt_u(abs, @simd.i32x4_const(0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000))\n" +
  "  let q = @simd.v128_and_(nan, @simd.i32x4_const(0x00400000, 0x00400000, 0x00400000, 0x00400000))\n" +
  "  @simd.v128_or_(v, q)\n" +
  "}\n"
}

///|
/// SIMD S6b: signaling NaN quieting ヘルパ（f64x2）の定義。chunk の funcs に
/// `_w2m_quiet_f64x2(` が現れるときだけ先頭へ追加する。
/// f32x4 と同じく整数ビットで NaN lane（abs > 0x7ff0000000000000）を判定し、
/// quiet bit（0x0008000000000000）を OR する。abs は非負なので signed 比較で
/// 足りる（非 NaN・±0・inf・qNaN はビット不変）。
fn simd_quiet_f64x2_helper() -> String {
  "///|\n" +
  "fn _w2m_quiet_f64x2(v : V128) -> V128 {\n" +
  "  let abs = @simd.v128_and_(v, @simd.i64x2_const(0x7fffffffffffffff, 0x7fffffffffffffff))\n" +
  "  let nan = @simd.i64x2_gt_s(abs, @simd.i64x2_const(0x7ff0000000000000, 0x7ff0000000000000))\n" +
  "  let q = @simd.v128_and_(nan, @simd.i64x2_const(0x0008000000000000, 0x0008000000000000))\n" +
  "  @simd.v128_or_(v, q)\n" +
  "}\n"
}

///|
/// SIMD S6b: f32x4.neg のヘルパ定義。符号ビットの XOR でビットを反転する
/// （core simd の JS target の neg は signaling NaN を quiet 化するため、
/// 仕様どおり sNaN のビットを保持する XOR 実装を使う）。
fn simd_neg_f32x4_helper() -> String {
  "///|\n" +
  "fn _w2m_neg_f32x4(v : V128) -> V128 {\n" +
  "  @simd.v128_xor(v, @simd.i32x4_const(0x80000000, 0x80000000, 0x80000000, 0x80000000))\n" +
  "}\n"
}

///|
/// SIMD S6b: f64x2.neg のヘルパ定義（符号ビット 0x8000000000000000 の XOR）。
fn simd_neg_f64x2_helper() -> String {
  "///|\n" +
  "fn _w2m_neg_f64x2(v : V128) -> V128 {\n" +
  "  @simd.v128_xor(v, @simd.i64x2_const(0x8000000000000000, 0x8000000000000000))\n" +
  "}\n"
}

///|
/// SIMD S6b: f32x4.pmin のヘルパ定義。Wasm 仕様の pmin(a, b) =
/// `if b < a then b else a` を比較 + bitselect で実装する。NaN 比較は false
/// なので a が選ばれ、signaling NaN のビットも quiet 化されず保持される
/// （core simd の `f32x4_pmin` は JS target で sNaN を quiet 化するため使わない）。
/// 引数は (a, b) の順で、a が第 1・b が第 2 オペランド。
fn simd_pmin_f32x4_helper() -> String {
  "///|\n" +
  "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n" +
  "  let m = @simd.f32x4_lt(b, a)\n" +
  "  @simd.v128_bitselect(b, a, m)\n" +
  "}\n"
}

///|
/// SIMD S6b: f32x4.pmax のヘルパ定義。Wasm 仕様の pmax(a, b) =
/// `if b > a then b else a` を比較 + bitselect で実装する（NaN は a を返す）。
fn simd_pmax_f32x4_helper() -> String {
  "///|\n" +
  "fn _w2m_pmax_f32x4(a : V128, b : V128) -> V128 {\n" +
  "  let m = @simd.f32x4_gt(b, a)\n" +
  "  @simd.v128_bitselect(b, a, m)\n" +
  "}\n"
}

///|
/// SIMD S6b: f64x2.pmin のヘルパ定義（f32x4 と同形、`f64x2_lt` を使用）。
fn simd_pmin_f64x2_helper() -> String {
  "///|\n" +
  "fn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n" +
  "  let m = @simd.f64x2_lt(b, a)\n" +
  "  @simd.v128_bitselect(b, a, m)\n" +
  "}\n"
}

///|
/// SIMD S6b: f64x2.pmax のヘルパ定義（f32x4 と同形、`f64x2_gt` を使用）。
fn simd_pmax_f64x2_helper() -> String {
  "///|\n" +
  "fn _w2m_pmax_f64x2(a : V128, b : V128) -> V128 {\n" +
  "  let m = @simd.f64x2_gt(b, a)\n" +
  "  @simd.v128_bitselect(b, a, m)\n" +
  "}\n"
}

///|
/// SIMD S6b: chunk の funcs 先頭へ置くヘルパ定義（必要なものだけ）。
/// 固定順は shape ごとに quiet → neg → pmin → pmax:
/// f32x4 quiet, f32x4 neg, f32x4 pmin, f32x4 pmax, f64x2 quiet, f64x2 neg,
/// f64x2 pmin, f64x2 pmax。決定性のため引数の順序をそのまま定義順に使う。
/// 不要なら空文字列。
fn simd_helpers_source(
  need_quiet_f32x4 : Bool,
  need_neg_f32x4 : Bool,
  need_pmin_f32x4 : Bool,
  need_pmax_f32x4 : Bool,
  need_quiet_f64x2 : Bool,
  need_neg_f64x2 : Bool,
  need_pmin_f64x2 : Bool,
  need_pmax_f64x2 : Bool,
) -> String {
  let sb = StringBuilder(capacity=1024)
  if need_quiet_f32x4 {
    sb.write_string(simd_quiet_f32x4_helper())
  }
  if need_neg_f32x4 {
    sb.write_string(simd_neg_f32x4_helper())
  }
  if need_pmin_f32x4 {
    sb.write_string(simd_pmin_f32x4_helper())
  }
  if need_pmax_f32x4 {
    sb.write_string(simd_pmax_f32x4_helper())
  }
  if need_quiet_f64x2 {
    sb.write_string(simd_quiet_f64x2_helper())
  }
  if need_neg_f64x2 {
    sb.write_string(simd_neg_f64x2_helper())
  }
  if need_pmin_f64x2 {
    sb.write_string(simd_pmin_f64x2_helper())
  }
  if need_pmax_f64x2 {
    sb.write_string(simd_pmax_f64x2_helper())
  }
  sb.to_string()
}

///|
/// 生成 rt パッケージの `moon.pkg`。Phase 7-global: v128 global があるとき、
/// `Runtime::new` の `g_N` ゼロ値（`@simd.i32x4_const(0, 0, 0, 0)`）と
/// `Snapshot` の V128 直列化・復元が `@simd` を使うため、`@simd` import と
/// 実験的パッケージの許可・警告抑制を追加する。v128 global が無いときは
/// 従来とバイト単位で同一（`"\n"`）。
fn rt_pkg_template(has_v128_global : Bool) -> String {
  if !has_v128_global {
    return (
      #|options(
      #|  targets: {
      #|    "memory_js.mbt": ["js"],
      #|    "memory_native.mbt": ["not", "js"],
      #|  },
      #|)
      #|
    )
  }
  (
    #|import {
    #|  "moonbitlang/core/simd" @simd,
    #|}
    #|
    #|options(
    #|  "allow-experimental-packages": [ "moonbitlang/core/simd" ],
    #|  targets: {
    #|    "memory_js.mbt": ["js"],
    #|    "memory_native.mbt": ["not", "js"],
    #|  },
    #|)
    #|
    #|warnings = "-alert_experimental"
    #|
  )
}

///|
/// モジュールの global 型（imported + defined）に v128 を含むか。
fn plan_has_v128_global(plan : ModulePlan) -> Bool {
  for vt in plan.global_types {
    if vt == V128 {
      return true
    }
  }
  false
}

///|
pub fn transpile(
  m : WasmModule,
  cfg : TranspileConfig,
) -> TranspileOutput raise TranspileError {
  transpile_with_ssa(m, cfg, SsaOptions::default())
}

///|
/// Structured SSA 経路の設定を明示して変換する。
/// 既存の公開 API 互換のため `ssa_dump` を生成・返却する（ネイティブ
/// StringBuilder の int32 オーバーフロー上限を超える場合は明示エラー）。
pub fn transpile_with_ssa(
  m : WasmModule,
  cfg : TranspileConfig,
  ssa : SsaOptions,
) -> TranspileOutput raise TranspileError {
  let files : Array[GeneratedFile] = []
  let mut data_bin : Bytes? = None
  let (stats, ssa_dump) = transpile_core(
    m,
    cfg,
    ssa,
    fn(f) { files.push(f) },
    fn(db) { data_bin = Some(db) },
    emit_dump=true,
    dump_sink=None,
  )
  { files, data_bin, stats, ssa_dump, }
}

///|
/// チャンク単位で生成ファイルとデータバイナリを逐次出力する。
/// `emit_ssa_dump` が `None` の場合は SSA ダンプ文字列の生成自体を省略し、
/// `Some(sink)` の場合は関数単位で逐次書き出す（大規模モジュールでも
/// 単一 StringBuilder に蓄積しない）。
pub fn transpile_with_ssa_stream(
  m : WasmModule,
  cfg : TranspileConfig,
  ssa : SsaOptions,
  emit_file : (GeneratedFile) -> Unit raise TranspileError,
  emit_data_bin : (Bytes) -> Unit raise TranspileError,
  emit_ssa_dump~ : ((String) -> Unit raise TranspileError)? = None,
  max_control_depth~ : Int32 = MAX_CONTROL_NESTING_DEPTH,
  profile_now_ns~ : (() -> Int64)? = None,
  emit_profile_json~ : ((String) -> Unit raise TranspileError)? = None,
  parallel_chunk_runner~ : ((
    Array[Int32],
    (Int32) -> String raise TranspileError,
  ) -> Array[String] raise TranspileError)? = None,
) -> TranspileStats raise TranspileError {
  let emit_dump = emit_ssa_dump is Some(_)
  let (stats, _) = transpile_core(
    m,
    cfg,
    ssa,
    emit_file,
    emit_data_bin,
    emit_dump~,
    dump_sink=emit_ssa_dump,
    max_control_depth~,
    profile_now_ns~,
    emit_profile_json~,
    parallel_chunk_runner~,
  )
  stats
}

///|
fn transpile_core(
  m : WasmModule,
  cfg : TranspileConfig,
  ssa : SsaOptions,
  emit_file : (GeneratedFile) -> Unit raise TranspileError,
  emit_data_bin : (Bytes) -> Unit raise TranspileError,
  emit_dump~ : Bool,
  dump_sink~ : ((String) -> Unit raise TranspileError)?,
  max_control_depth~ : Int32 = MAX_CONTROL_NESTING_DEPTH,
  profile_now_ns~ : (() -> Int64)? = None,
  emit_profile_json~ : ((String) -> Unit raise TranspileError)? = None,
  parallel_chunk_runner~ : ((
    Array[Int32],
    (Int32) -> String raise TranspileError,
  ) -> Array[String] raise TranspileError)? = None,
) -> (TranspileStats, String) raise TranspileError {
  let prof = match profile_now_ns {
    Some(clock) => PhaseProfiler::new(clock)
    None => PhaseProfiler::disabled()
  }
  // 簡約設定の検証（未知の規則名は明示エラー）。
  let simplify_rules = ssa_simplify_rules(ssa)
  let verify_each_pass = ssa.verify_each_pass
  // 防御: 極端に入れ子の深い制御構造は再帰走査でネイティブスタックを
  // 溢れさせる前に、再帰を使わない走査で明示エラーにする。
  let t0 = prof.now()
  ssa_validate_control_nesting(m, max_depth=max_control_depth)
  let t1 = prof.now()
  if prof.enabled {
    prof.validate_nesting_ns = t1 - t0
  }
  let plan = build_module_plan(m, cfg)
  let t2 = prof.now()
  if prof.enabled {
    prof.module_plan_ns = t2 - t1
  }
  // 防御: 型が V128 以外の global の初期化式に SIMD 命令（v128.const）が
  // 含まれる不正 wasm は、`@simd` 式を Int 等のフィールドへ代入しないよう
  // 明示エラーにする。
  for i = 0; i < m.globals.length(); i = i + 1 {
    let g = m.globals[i]
    if g.val_type != V128 {
      match ssa_find_simd_mnemonic(g.init) {
        Some(op) => {
          let gidx = plan.num_imported_globals + i
          raise TranspileError(
            "SSA build failed: global #\{gidx} initializer uses \{op} for non-v128 global",
          )
        }
        None => ()
      }
    }
  }
  // Phase 7-validation: DCE・emission の前に全定義関数を検証する。
  let t_vm0 = prof.now()
  ssa_validate_module(m, plan)
  let t_vm1 = prof.now()
  if prof.enabled {
    prof.validate_module_ns = t_vm1 - t_vm0
  }

  // Root moon.mod
  let moon_mod = "name = \"\{cfg.mod_name}\"\nversion = \"0.1.0\"\npreferred_target = \"native\"\n"
  emit_file({ path: "moon.mod", content: moon_mod, })

  // rt/ package
  if plan.mem_shared {
    emit_file({
      path: "rt/moon.pkg",
      content: emit_rt_shared_memory_pkg(plan_has_v128_global(plan)),
    })
    emit_file({ path: "rt/memory.mbt", content: emit_rt_memory_common(), })
    emit_file({
      path: "rt/memory_shared_js.mbt",
      content: emit_rt_shared_memory_js(),
    })
    emit_file({
      path: "rt/memory_shared_unsupported.mbt",
      content: emit_rt_shared_memory_unsupported(),
    })
  } else {
    emit_file({
      path: "rt/moon.pkg",
      content: rt_pkg_template(plan_has_v128_global(plan)),
    })
    emit_file({ path: "rt/memory.mbt", content: emit_rt_memory(), })
    emit_file({
      path: "rt/memory_js.mbt",
      content: emit_rt_memory_unchecked_js(),
    })
    emit_file({
      path: "rt/memory_native.mbt",
      content: emit_rt_memory_unchecked_native(),
    })
  }
  match cfg.simd_mode {
    Scalar | Auto =>
      emit_file({ path: "rt/simd_scalar.mbt", content: emit_rt_simd_scalar(), })
    Native => ()
  }
  emit_file({ path: "rt/ops.mbt", content: emit_rt_ops(), })
  emit_file({ path: "rt/runtime.mbt", content: emit_rt_runtime(m, plan), })
  let t_rt1 = prof.now()
  if prof.enabled {
    prof.emit_rt_ns = t_rt1 - t_vm1
  }

  // chunk_NNN/ packages (only reachable functions!)
  let ssa_stats = SsaBuildStats::new(emit_dump~, dump_sink~)
  let num_live = plan.reachable_def_indices.length()
  // chunk の `@simd` 要否は、実際に生成した funcs の文字列が `@simd.` 呼び出しを
  // 含むかで決める。lower 前の統計だと lower の DCE で消えた dead SIMD
  // （`v128.const; drop` 等）にも import が付き、未使用 import で生成パッケージの
  // `moon check --deny-warn` を壊す。DCE 後も残る式（unused trunc 等の trap 保持、
  // v128 local のゼロ初期化 `@simd.i32x4_const`）だけが import を要求する。
  // v128 を引数・戻り値に使うだけの chunk は `V128`（builtin 型）で済む。
  let emit_one_chunk = fn(
    c : Int32,
    chunk_ssa_stats : SsaBuildStats,
    chunk_prof : PhaseProfiler,
  ) -> Unit raise TranspileError {
    let cname = chunk_pkg_name(c)
    let start_i = c * plan.chunk_size
    let end_i = if start_i + plan.chunk_size < num_live {
      start_i + plan.chunk_size
    } else {
      num_live
    }
    // Phase 12 (P10-5): 直接 call 対象（同一 chunk・非 override 定義関数）を
    // chunk の担当範囲から O(chunk_size) で構築する。
    let direct_callees : Map[Int32, Bool] = Map([])
    for k = start_i; k < end_i; k = k + 1 {
      let def_i = plan.reachable_def_indices[k]
      let fidx = plan.num_imported_funcs + def_i
      let pfp = plan.funcs[fidx]
      if pfp.chunk_id == c && pfp.override_field is None {
        direct_callees[fidx] = true
      }
    }
    let want_scalar = match cfg.simd_mode {
      Scalar => true
      Native => false
      Auto => simplify_rules.length() > 0
    }
    let common_sb = StringBuilder(capacity=4096)
    let native_sb = StringBuilder(capacity=4096)
    let scalar_sb = StringBuilder(capacity=4096)
    let mut chunk_has_scalar_simd = false
    for k = start_i; k < end_i; k = k + 1 {
      let def_i = plan.reachable_def_indices[k]
      let (nat_s, sca_s) = emit_function(
        m,
        plan,
        def_i,
        simplify_rules,
        chunk_ssa_stats,
        direct_callees,
        cfg.fast_memory,
        cfg.enable_inline,
        want_scalar,
        verify_each_pass,
        cfg.enable_icall_promote,
        prof=chunk_prof,
      )
      match sca_s {
        Some(sc) => {
          chunk_has_scalar_simd = true
          native_sb.write_string(nat_s)
          scalar_sb.write_string(sc)
        }
        None => common_sb.write_string(nat_s)
      }
      let fidx = plan.num_imported_funcs + def_i
      let fp = plan.funcs[fidx]
      if plan.eh && fp.chunk_id == c && !plan.func_may_throw[fidx] {
        common_sb.write_string(emit_eh_wrapper(plan, fp))
      }
    }
    if plan.funcs.length() >= 64 {
      common_sb.write_string(
        "\n///|\npub fn register_chunk(rt : @rt.Runtime) -> Unit {\n",
      )
      let mut any_reg = false
      for k = start_i; k < end_i; k = k + 1 {
        let def_i = plan.reachable_def_indices[k]
        let fidx = plan.num_imported_funcs + def_i
        let fp = plan.funcs[fidx]
        if fp.chunk_id == c {
          let reg_name = eh_reg_name(plan, fp)
          common_sb.write_string(
            "  rt.fn_sig_\{fp.sig_id}[\{fp.slot_in_sig}] = \{reg_name}\n",
          )
          any_reg = true
        }
      }
      if !any_reg {
        common_sb.write_string("  ignore(rt)\n")
      }
      common_sb.write_string("}\n")
    }
    let t_cf0 = chunk_prof.now()
    if chunk_has_scalar_simd && cfg.simd_mode == Auto {
      let common_src = common_sb.to_string()
      let native_src = prepend_simd_helpers(native_sb.to_string())
      let scalar_src = prepend_simd_helpers(scalar_sb.to_string())
      let chunk_has_simd = chunk_has_noncomment_substr(native_src, "@simd.") ||
        chunk_has_noncomment_substr(scalar_src, "@simd.")
      emit_file({
        path: "\{cname}/moon.pkg",
        content: chunk_pkg_template(
          cfg.mod_name,
          chunk_has_simd,
          has_eh=plan.eh,
          scalar_split=true,
        ),
      })
      if common_src.length() > 0 {
        emit_file({ path: "\{cname}/funcs_common.mbt", content: common_src, })
      }
      emit_file({ path: "\{cname}/funcs.mbt", content: native_src, })
      emit_file({ path: "\{cname}/funcs_scalar.mbt", content: scalar_src, })
    } else if chunk_has_scalar_simd && cfg.simd_mode == Scalar {
      let chunk_src = prepend_simd_helpers(
        common_sb.to_string() + scalar_sb.to_string(),
      )
      let chunk_has_simd = chunk_has_noncomment_substr(chunk_src, "@simd.")
      emit_file({
        path: "\{cname}/moon.pkg",
        content: chunk_pkg_template(
          cfg.mod_name,
          chunk_has_simd,
          has_eh=plan.eh,
        ),
      })
      emit_file({ path: "\{cname}/funcs.mbt", content: chunk_src, })
    } else {
      let chunk_src = prepend_simd_helpers(
        common_sb.to_string() + native_sb.to_string(),
      )
      // `@simd` import の判定はヘルパ定義を追加した後の chunk_src で行う。
      let chunk_has_simd = chunk_has_noncomment_substr(chunk_src, "@simd.")
      emit_file({
        path: "\{cname}/moon.pkg",
        content: chunk_pkg_template(
          cfg.mod_name,
          chunk_has_simd,
          has_eh=plan.eh,
        ),
      })
      emit_file({ path: "\{cname}/funcs.mbt", content: chunk_src, })
    }
    let t_cf1 = chunk_prof.now()
    if chunk_prof.enabled {
      chunk_prof.chunk_finalize_ns += t_cf1 - t_cf0
    }
  }
  match parallel_chunk_runner {
    Some(runner) if plan.num_chunks >= 2 => {
      let weights = compute_chunk_weights(m, plan)
      let payloads = runner(weights, fn(c) raise TranspileError {
        let local_ssa = SsaBuildStats::new(emit_dump~, dump_sink=None)
        let local_prof = match profile_now_ns {
          Some(clock) => PhaseProfiler::new(clock)
          None => PhaseProfiler::disabled()
        }
        emit_one_chunk(c, local_ssa, local_prof)
        serialize_chunk_worker_result(local_ssa, local_prof)
      })
      if payloads.length() != plan.num_chunks {
        raise TranspileError(
          "parallel chunk runner returned \{payloads.length()} results for \{plan.num_chunks} chunks",
        )
      }
      for c = 0; c < plan.num_chunks; c = c + 1 {
        deserialize_and_merge_chunk_worker_result(payloads[c], ssa_stats, prof)
      }
    }
    _ =>
      for c = 0; c < plan.num_chunks; c = c + 1 {
        emit_one_chunk(c, ssa_stats, prof)
      }
  }

  // boot/ package
  let t_b0 = prof.now()
  let (boot_pkg, boot_reg, boot_mod, data_bin) = emit_boot_files(m, plan)
  emit_file({ path: "boot/moon.pkg", content: boot_pkg, })
  emit_file({ path: "boot/register.mbt", content: boot_reg, })
  emit_file({ path: "boot/module.mbt", content: boot_mod, })
  let t_b1 = prof.now()
  if prof.enabled {
    prof.boot_emit_ns = t_b1 - t_b0
  }
  match data_bin {
    Some(db) => emit_data_bin(db)
    None => ()
  }
  let t_b2 = prof.now()
  if prof.enabled {
    prof.data_bin_ns = t_b2 - t_b1
  }
  emit_file({ path: "w2m_meta.json", content: emit_w2m_meta_json(m, plan), })
  let t_b3 = prof.now()
  if prof.enabled {
    prof.meta_json_ns = t_b3 - t_b2
  }

  let ssa_dump = if emit_dump && dump_sink is None {
    ssa_stats.dump.to_string()
  } else {
    ""
  }
  let stats : TranspileStats = {
    num_imports: plan.num_imported_funcs,
    num_defined_funcs: num_live,
    num_dropped_funcs: plan.num_dropped_funcs,
    num_overridden_funcs: plan.num_overridden_funcs,
    num_chunks: plan.num_chunks,
    num_canonical_sigs: plan.canonical_sigs.length(),
    total_data_bytes: plan.total_data_bytes,
    direct_intra_chunk_calls: ssa_stats.direct_intra_chunk_calls,
    indirect_cross_chunk_calls: ssa_stats.indirect_cross_chunk_calls,
    icall_promoted_sites: ssa_stats.icall_promoted_sites,
    icall_inlined_after_promotion: ssa_stats.icall_inlined_after_promotion,
    ssa_functions: ssa_stats.functions,
    ssa_op_counts: ssa_stats.op_count_list(),
    ssa_simplify_applied: ssa_stats.simplify_applied_list(),
    ssa_simplify_rejected: ssa_stats.simplify_rejected_list(),
  }
  if prof.enabled {
    match emit_profile_json {
      Some(sink) => sink(prof.to_json(stats))
      None => ()
    }
  }
  (stats, ssa_dump)
}
