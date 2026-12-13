///|
/// Independent handwritten Wasm control/state/trap regression suite executed
/// by `tools/roundtrip` alongside the `moonc`-compiled typed expression corpus.
///
/// Covers Phase 1 counterexamples, global/local state mutation across calls,
/// 0-page linear memory OOB, unaligned memory load/store, `memory.grow`
/// before/after, trap-before-host-call ordering, and R01-R05 positive/negative
/// patterns.

///|
struct HandwrittenCase {
  name : String
  wasm_bytes : Bytes
  export_name : String
  calls : Int32
  has_host_ping : Bool
  forbid_host_ping : Bool
}

///|
fn hw_push_bytes(buf : Array[Byte], xs : Array[Int32]) -> Unit {
  for x in xs {
    buf.push((x & 0xFF).to_byte())
  }
}

///|
fn hw_push_u32_leb(out : Array[Int32], v : Int32) -> Unit {
  let mut u = v.reinterpret_as_uint()
  while true {
    let mut b = (u & 0x7FU).reinterpret_as_int()
    u = u >> 7
    if u != 0U {
      b = b | 0x80
      out.push(b)
    } else {
      out.push(b)
      break
    }
  }
}

///|
fn hw_push_section(
  buf : Array[Byte],
  id : Int32,
  payload : Array[Int32],
) -> Unit {
  buf.push((id & 0xFF).to_byte())
  let len_bytes : Array[Int32] = []
  hw_push_u32_leb(len_bytes, payload.length())
  hw_push_bytes(buf, len_bytes)
  hw_push_bytes(buf, payload)
}

///|
fn hw_make_i32_module(
  ops : Array[Int32],
  global_sec~ : Array[Int32] = [],
  locals~ : Array[Int32] = [0],
  mem_pages~ : Int32? = None,
  import_ping~ : Bool = false,
) -> Bytes {
  let buf : Array[Byte] = []
  hw_push_bytes(buf, [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])
  hw_push_section(buf, 1, [1, 0x60, 0, 1, 0x7f])
  if import_ping {
    hw_push_section(buf, 2, [
      1, 3, 101, 110, 118, 4, 112, 105, 110, 103, 0x00, 0,
    ])
  }
  hw_push_section(buf, 3, [1, 0])
  match mem_pages {
    Some(p) => hw_push_section(buf, 5, [1, 0x00, p])
    None => ()
  }
  if global_sec.length() > 0 {
    hw_push_section(buf, 6, global_sec)
  }
  let f_idx = if import_ping { 1 } else { 0 }
  hw_push_section(buf, 7, [1, 1, 102, 0, f_idx])
  let body : Array[Int32] = []
  for l in locals {
    body.push(l)
  }
  for op in ops {
    body.push(op)
  }
  body.push(0x0b)
  let code_payload : Array[Int32] = [1]
  hw_push_u32_leb(code_payload, body.length())
  for b in body {
    code_payload.push(b)
  }
  hw_push_section(buf, 10, code_payload)
  Bytes::from_array(buf)
}

///|
fn build_handwritten_suite() -> Array[HandwrittenCase] {
  [
    // 1. tee_global (2 calls on same instance -> 1, then 2)
    {
      name: "hw_tee_global",
      wasm_bytes: hw_make_i32_module(
        [0x23, 0, 0xad, 0x22, 0, 0x41, 2, 0x24, 0, 0xa7],
        global_sec=[1, 0x7f, 1, 0x41, 1, 0x0b],
        locals=[1, 1, 0x7e],
      ),
      export_name: "f",
      calls: 2,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 2. xor_select_trap -> divide_by_zero
    {
      name: "hw_xor_select_trap",
      wasm_bytes: hw_make_i32_module([
        0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x73,
      ]),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 3. shift_select_trap -> divide_by_zero
    {
      name: "hw_shift_select_trap",
      wasm_bytes: hw_make_i32_module([
        0x41, 5, 0x41, 0, 0x41, 0, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x74,
      ]),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 4. select_oob_before_div0 -> out_of_bounds (NOT divide_by_zero)
    {
      name: "hw_select_oob_before_div0",
      wasm_bytes: hw_make_i32_module(
        [
          0x41, 1, 0x41, 0x80, 0x80, 0x04, 0x28, 2, 0, 0x41, 1, 0x41, 0, 0x6d, 0x1b,
        ],
        mem_pages=Some(1),
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 5. select_div0_before_oob -> divide_by_zero
    {
      name: "hw_select_div0_before_oob",
      wasm_bytes: hw_make_i32_module(
        [
          0x41, 1, 0x41, 0, 0x6d, 0x41, 0x80, 0x80, 0x04, 0x28, 2, 0, 0x41, 0, 0x1b,
        ],
        mem_pages=Some(1),
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 6. select_same_const_host_cond -> ok:-6 with host_calls=1
    {
      name: "hw_select_same_const_host_cond",
      wasm_bytes: hw_make_i32_module(
        [0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x10, 0, 0x1b, 0x73],
        import_ping=true,
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: true,
      forbid_host_ping: false,
    },
    // 7. trap_before_global_set_and_store -> divide_by_zero, host NOT called
    {
      name: "hw_trap_before_side_effects",
      wasm_bytes: hw_make_i32_module(
        [
          0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x41, 0x63,
          0x24, 0, 0x41, 0, 0x41, 0x2a, 0x36, 2, 0, 0x10, 0, 0x1a, 0x73,
        ],
        global_sec=[1, 0x7f, 1, 0x41, 0, 0x0b],
        mem_pages=Some(1),
        import_ping=true,
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: true,
      forbid_host_ping: true,
    },
    // 8. if_unselected_branch_trap -> ok:119
    {
      name: "hw_if_unselected_branch_trap",
      wasm_bytes: hw_make_i32_module([
        0x41, 1, 0x04, 0x7f, 0x41, 42, 0x05, 0x41, 1, 0x41, 0, 0x6d, 0x0b, 0x41,
        0, 0x04, 0x7f, 0x41, 1, 0x41, 0, 0x6d, 0x05, 0x41, 0xcd, 0x00, 0x0b, 0x6a,
      ]),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 9. zero_page_mem_oob: 0-page memory load at addr 0 -> out_of_bounds
    {
      name: "hw_zero_page_mem_oob",
      wasm_bytes: hw_make_i32_module([0x41, 0, 0x28, 2, 0], mem_pages=Some(0)),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 10. unaligned_load_store: store 0x12345678 at offset 1, load back
    {
      name: "hw_unaligned_load_store",
      wasm_bytes: hw_make_i32_module(
        [
          0x41, 1, // addr = 1 (unaligned)
           0x41, 0xf8, 0xac, 0xd1, 0x91, 0x01, // i32.const 0x12345678
           0x36, 0, 0, // i32.store align=0 offset=0
           0x41, 1, 0x28, 0, 0, // i32.load align=0 offset=0
        ],
        mem_pages=Some(1),
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 11. memory_grow_before_after: grow 0 -> 1 page, store 42 at 65532, load back
    {
      name: "hw_memory_grow_before_after",
      wasm_bytes: hw_make_i32_module(
        [
          0x41, 1, 0x40, 0, 0x1a, // memory.grow(1); drop
           0x41, 0xfc, 0xff, 0x03, // addr = 65532
           0x41, 42, 0x36, 2, 0, // i32.store
           0x41, 0xfc, 0xff, 0x03, 0x28, 2, 0, // i32.load -> 42
        ],
        mem_pages=Some(0),
      ),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
    // 12. r01_r05_pos_neg: exercises R01/R02/R03/R04/R05 in one pure module
    {
      name: "hw_r01_r05_pos_neg",
      wasm_bytes: hw_make_i32_module([
        0x41, 5, 0x41, 0x7f, 0x73, // 5 ^ -1 = -6 (R03)
         0x41, 3, 0x41, 2, 0x74, // 3 << 2 = 12
         0x6a, // 6
         0x41, 7, 0xad, 0xa7, // i32.wrap_i64(i64.extend_i32_u(7)) = 7 (R02)
         0x6a, // 13
         0x42, 0x10, 0x79, 0xa7, // i32.wrap_i64(i64.clz(16L)) = 59 (R01)
         0x6a, // 72
      ]),
      export_name: "f",
      calls: 1,
      has_host_ping: false,
      forbid_host_ping: false,
    },
  ]
}
