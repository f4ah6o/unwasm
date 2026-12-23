///|
/// Phase 20 conformance probe for `transpile_with_ssa` on large / deeply nested
/// inputs. It exists to distinguish a clean `TranspileError` from a native
/// crash (stack overflow / SIGSEGV) and to keep a minimal reproduction for the
/// historical `transpile_with_ssa` SIGSEGV investigation.
///
/// Usage:
///   moon run --target native tools/phase20_conformance -- <shape> <n>
/// Shapes:
///   deep-blocks  N nested `block (result i32)` around `local.get 0`
///   deep-ifs     N nested `if (result i32)` around `local.get 0`
///   deep-adds    N sequential `i64.add 1` operations in one function
///   chain        N functions, function i calls function i+1 (last returns)
///   wide         N independent exported functions (module-level width)
///   deep-blocks-bytes  encode a real Wasm binary with N nested `block`s,
///                then `decode` it and call `transpile_with_ssa` (covers the
///                decoder-side nesting guard as well as the programmatic API)
/// The process prints a `START` line before calling the public
/// `transpile_with_ssa` API (which also builds the in-memory SSA dump) and a
/// `PASS` / `TRANSPILE_ERROR` line afterwards. A signal exit without the final
/// line is a crash.

///|
fn parse_n(s : String) -> Int32 {
  let mut v = 0
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    if c >= '0' && c <= '9' {
      v = v * 10 + (c.to_int() - '0'.to_int())
    }
  }
  v
}

///|
fn push_wasm_bytes(buf : Array[Byte], xs : Array[Int32]) -> Unit {
  for x in xs {
    buf.push((x & 0xFF).to_byte())
  }
}

///|
fn push_u32_leb(out : Array[Int32], v : Int32) -> Unit {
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
fn push_wasm_section(
  buf : Array[Byte],
  id : Int32,
  payload : Array[Int32],
) -> Unit {
  buf.push((id & 0xFF).to_byte())
  let len_bytes : Array[Int32] = []
  push_u32_leb(len_bytes, payload.length())
  push_wasm_bytes(buf, len_bytes)
  push_wasm_bytes(buf, payload)
}

///|
/// Minimal valid Wasm binary: `(func (export "f") (param i32) (result i32)`
/// with `n` nested `block (result i32)` around `local.get 0)`.
fn deep_blocks_bytes(n : Int32) -> Bytes {
  let buf : Array[Byte] = []
  push_wasm_bytes(buf, [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])
  // type section: (i32) -> i32
  push_wasm_section(buf, 1, [1, 0x60, 1, 0x7f, 1, 0x7f])
  // function section: one function of type 0
  push_wasm_section(buf, 3, [1, 0])
  // export section: "f" -> func 0
  push_wasm_section(buf, 7, [1, 1, 102, 0, 0])
  // code section
  let body : Array[Int32] = [0]
  for _i = 0; _i < n; _i = _i + 1 {
    body.push(0x02)
    body.push(0x7f)
  }
  body.push(0x20)
  body.push(0x00)
  for _i = 0; _i < n; _i = _i + 1 {
    body.push(0x0b)
  }
  body.push(0x0b)
  let code_payload : Array[Int32] = [1]
  push_u32_leb(code_payload, body.length())
  for b in body {
    code_payload.push(b)
  }
  push_wasm_section(buf, 10, code_payload)
  Bytes::from_array(buf)
}

///|
fn deep_blocks_module(depth : Int32) -> @w2m.WasmModule {
  let mut body : Array[@w2m.Instr] = [@w2m.LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    body = [@w2m.Block(@w2m.Val(@w2m.I32), body)]
  }
  {
    types: [{ params: [@w2m.I32], results: [@w2m.I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn deep_loops_module(depth : Int32) -> @w2m.WasmModule {
  let mut body : Array[@w2m.Instr] = [@w2m.LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    body = [@w2m.Loop(@w2m.Val(@w2m.I32), body)]
  }
  {
    types: [{ params: [@w2m.I32], results: [@w2m.I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep_loop", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn deep_tries_module(depth : Int32) -> @w2m.WasmModule {
  let mut body : Array[@w2m.Instr] = [@w2m.LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    body = [@w2m.LegacyTry(@w2m.Val(@w2m.I32), body, [], None)]
  }
  {
    types: [{ params: [@w2m.I32], results: [@w2m.I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep_try", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn deep_ifs_module(depth : Int32) -> @w2m.WasmModule {
  let mut body : Array[@w2m.Instr] = [@w2m.LocalGet(0)]
  for i = 0; i < depth; i = i + 1 {
    body = [
      @w2m.LocalGet(0),
      @w2m.If(@w2m.Val(@w2m.I32), body, [@w2m.I32Const(i)]),
    ]
  }
  {
    types: [{ params: [@w2m.I32], results: [@w2m.I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "deep_if", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn deep_adds_module(n : Int32) -> @w2m.WasmModule {
  let body : Array[@w2m.Instr] = [@w2m.LocalGet(0)]
  for i = 0; i < n; i = i + 1 {
    body.push(@w2m.I64Const(i.to_int64() + 1L))
    body.push(@w2m.I64Add)
  }
  {
    types: [{ params: [@w2m.I64], results: [@w2m.I64], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "adds", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes: [{ locals: [], body, }],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn chain_module(num_funcs : Int32) -> @w2m.WasmModule {
  let ft : @w2m.FuncType = { params: [@w2m.I64], results: [@w2m.I64], }
  let func_type_indices : Array[Int32] = []
  let codes : Array[@w2m.FuncBody] = []
  for i = 0; i < num_funcs; i = i + 1 {
    func_type_indices.push(0)
    let body : Array[@w2m.Instr] = if i + 1 < num_funcs {
      [
        @w2m.LocalGet(0),
        @w2m.I64Const(i.to_int64() + 1L),
        @w2m.I64Add,
        @w2m.Call(i + 1),
      ]
    } else {
      [@w2m.LocalGet(0), @w2m.I64Const(9007199254740993L), @w2m.I64Add]
    }
    codes.push({ locals: [], body, })
  }
  {
    types: [ft],
    imports: [],
    func_type_indices,
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [{ name: "entry", kind: @w2m.Func, index: 0, }],
    start: None,
    elems: [],
    codes,
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn wide_module(n : Int32) -> @w2m.WasmModule {
  let ft : @w2m.FuncType = { params: [@w2m.I32], results: [@w2m.I32], }
  let func_type_indices : Array[Int32] = []
  let codes : Array[@w2m.FuncBody] = []
  let exports : Array[@w2m.Export] = []
  for i = 0; i < n; i = i + 1 {
    func_type_indices.push(0)
    codes.push({ locals: [], body: [@w2m.LocalGet(0)], })
    exports.push({ name: "f_\{i}", kind: @w2m.Func, index: i, })
  }
  {
    types: [ft],
    imports: [],
    func_type_indices,
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports,
    start: None,
    elems: [],
    codes,
    datas: [],
    customs: [],
    func_names: Map([]),
  }
}

///|
fn main {
  let args = @env.args()
  if args.length() < 3 {
    println(
      "usage: phase20_conformance <deep-blocks|deep-loops|deep-tries|deep-ifs|deep-adds|chain|wide|deep-blocks-bytes> <n>",
    )
    @env.exit(2)
  }
  let shape = args[1]
  let n = parse_n(args[2])
  if shape == "deep-blocks-bytes" {
    println("START shape=\{shape} n=\{n} mode=decode+transpile_with_ssa")
    let bytes = deep_blocks_bytes(n)
    let m = @w2m.decode(bytes) catch {
      @w2m.DecodeError(msg) => {
        println("DECODE_ERROR shape=\{shape} n=\{n} msg=\{msg}")
        return
      }
    }
    let cfg = @w2m.TranspileConfig::default("phase20/probe")
    let ssa = @w2m.SsaOptions::default()
    let out = @w2m.transpile_with_ssa(m, cfg, ssa) catch {
      @w2m.TranspileError(msg) => {
        println("TRANSPILE_ERROR shape=\{shape} n=\{n} msg=\{msg}")
        return
      }
    }
    println(
      "PASS shape=\{shape} n=\{n} ssa_functions=\{out.stats.ssa_functions} files=\{out.files.length()} dump_len=\{out.ssa_dump.length()}",
    )
    return
  }
  let m = match shape {
    "deep-blocks" => deep_blocks_module(n)
    "deep-loops" => deep_loops_module(n)
    "deep-tries" => deep_tries_module(n)
    "deep-ifs" => deep_ifs_module(n)
    "deep-adds" => deep_adds_module(n)
    "chain" => chain_module(n)
    "wide" => wide_module(n)
    _ => {
      println("unknown shape: \{shape}")
      @env.exit(2)
      deep_blocks_module(0)
    }
  }
  println("START shape=\{shape} n=\{n} mode=transpile_with_ssa")
  let cfg = @w2m.TranspileConfig::default("phase20/probe")
  let ssa = @w2m.SsaOptions::default()
  let out = @w2m.transpile_with_ssa(m, cfg, ssa) catch {
    @w2m.TranspileError(msg) => {
      println("TRANSPILE_ERROR shape=\{shape} n=\{n} msg=\{msg}")
      return
    }
  }
  println(
    "PASS shape=\{shape} n=\{n} ssa_functions=\{out.stats.ssa_functions} files=\{out.files.length()} dump_len=\{out.ssa_dump.length()}",
  )
}
