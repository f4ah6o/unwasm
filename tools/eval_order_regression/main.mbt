///|
/// Execution-based regression harness for Wasm evaluation order, trap
/// preservation, host side-effect ordering, and `local.tee` / `RecoverExpr`
/// soundness.
///
/// Builds minimal valid Wasm modules directly, verifies expected behavior on
/// Node's WebAssembly engine, then transpiles each module in `off`, `prior`,
/// and `recover` modes and executes the release-built Pure MoonBit output on
/// `js`, `native`, and `wasm` targets.

///|
struct RegressionCase {
  name : String
  wasm_bytes : Bytes
  calls : Int32 // number of sequential calls to export `f` on one instance
  expected : String // e.g. "ok:1,2", "ok:-6|host=1", "trap:divide_by_zero", "trap:out_of_bounds"
  has_host_ping : Bool // imports env.ping : () -> i32
  forbid_host_ping : Bool // if true, stdout must NOT contain "HOST:ping"
  expected_rules : (Int32, Int32, Int32, Int32)? // exact R01, R02, R03, R05 counts in recover mode
}

///|
fn push_bytes(buf : Array[Byte], xs : Array[Int32]) -> Unit {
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
fn push_section(buf : Array[Byte], id : Int32, payload : Array[Int32]) -> Unit {
  buf.push((id & 0xFF).to_byte())
  let len_bytes : Array[Int32] = []
  push_u32_leb(len_bytes, payload.length())
  push_bytes(buf, len_bytes)
  push_bytes(buf, payload)
}

///|
/// Builds a minimal Wasm module exporting `f : () -> i32`, with optional
/// 1-page linear memory, optional mutable global section, and optional
/// `(import "env" "ping" (func (result i32)))` at func index 0.
fn make_i32_module(
  ops : Array[Int32],
  global_sec~ : Array[Int32] = [],
  locals~ : Array[Int32] = [0],
  has_memory~ : Bool = false,
  import_ping~ : Bool = false,
) -> Bytes {
  let buf : Array[Byte] = []
  // \0asm + version 1
  push_bytes(buf, [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])
  // type section: 1 type () -> i32
  push_section(buf, 1, [1, 0x60, 0, 1, 0x7f])
  // optional import section: env.ping : () -> i32
  if import_ping {
    push_section(buf, 2, [
      1, // 1 import
       3, 101, 110, 118, // "env"
       4, 112, 105, 110, 103, // "ping"
       0x00, 0, // func type 0
    ])
  }
  // function section: 1 defined func of type 0
  push_section(buf, 3, [1, 0])
  // optional memory section: 1 memory (min=1 page)
  if has_memory {
    push_section(buf, 5, [1, 0x00, 1])
  }
  // optional global section
  if global_sec.length() > 0 {
    push_section(buf, 6, global_sec)
  }
  // export section: export "f" func (1 if import_ping else 0)
  let f_idx = if import_ping { 1 } else { 0 }
  push_section(buf, 7, [1, 1, 102, 0, f_idx])
  // code section
  let body : Array[Int32] = []
  for l in locals {
    body.push(l)
  }
  for op in ops {
    body.push(op)
  }
  body.push(0x0b)
  let code_payload : Array[Int32] = [1]
  push_u32_leb(code_payload, body.length())
  for b in body {
    code_payload.push(b)
  }
  push_section(buf, 10, code_payload)
  Bytes::from_array(buf)
}

///|
/// Builds all Phase 0.1 + Phase 1.3 regression cases.
fn build_regression_cases() -> Array[RegressionCase] {
  [
    // 1. tee_global: global.get 0, i64.extend_i32_u, local.tee 0, i32.const 2,
    //    global.set 0, i32.wrap_i64 (2 calls on same instance -> 1 then 2)
    {
      name: "tee_global",
      wasm_bytes: make_i32_module(
        [0x23, 0, 0xad, 0x22, 0, 0x41, 2, 0x24, 0, 0xa7],
        global_sec=[1, 0x7f, 1, 0x41, 1, 0x0b],
        locals=[1, 1, 0x7e],
      ),
      calls: 2,
      expected: "ok:1,2",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 2. xor_select_trap: 5 ^ select(-1, -1, 1 / 0) -> divide_by_zero
    {
      name: "xor_select_trap",
      wasm_bytes: make_i32_module([
        0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x73,
      ]),
      calls: 1,
      expected: "trap:divide_by_zero",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 3. shift_select_trap: 5 << select(0, 0, 1 / 0) -> divide_by_zero
    {
      name: "shift_select_trap",
      wasm_bytes: make_i32_module([
        0x41, 5, 0x41, 0, 0x41, 0, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x74,
      ]),
      calls: 1,
      expected: "trap:divide_by_zero",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 4. select_oob_before_div0: unselected v2 is OOB load(65536), cond is 1 / 0
    //    -> MUST observe out_of_bounds (NOT divide_by_zero)
    {
      name: "select_oob_before_div0",
      wasm_bytes: make_i32_module(
        [
          0x41, 1, // v1 = 1
           0x41, 0x80, 0x80, 0x04, // i32.const 65536 (signed LEB128)
           0x28, 2, 0, // i32.load align=2 offset=0 (OOB on 1-page memory)
           0x41, 1, 0x41, 0, 0x6d, // cond = 1 / 0
           0x1b, // select
        ],
        has_memory=true,
      ),
      calls: 1,
      expected: "trap:out_of_bounds",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 5. select_div0_before_oob: v1 is 1 / 0, v2 is OOB load(65536), cond is 0
    //    -> MUST observe divide_by_zero (NOT out_of_bounds)
    {
      name: "select_div0_before_oob",
      wasm_bytes: make_i32_module(
        [
          0x41, 1, 0x41, 0, 0x6d, // v1 = 1 / 0
           0x41, 0x80, 0x80, 0x04, // i32.const 65536
           0x28, 2, 0, // v2 = i32.load(65536) (OOB)
           0x41, 0, // cond = 0
           0x1b, // select
        ],
        has_memory=true,
      ),
      calls: 1,
      expected: "trap:divide_by_zero",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 6. select_same_const_host_cond: 5 ^ select(-1, -1, call $env.ping)
    //    -> result is -6 and $env.ping MUST be called exactly once
    {
      name: "select_same_const_host_cond",
      wasm_bytes: make_i32_module(
        [
          0x41, 5, 0x41, 0x7f, // -1
           0x41, 0x7f, // -1
           0x10, 0, // call $env.ping (func 0)
           0x1b, // select
           0x73, // i32.xor
        ],
        import_ping=true,
      ),
      calls: 1,
      expected: "ok:-6|host=1",
      has_host_ping: true,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // 7. trap_before_global_set_and_store:
    //    push (5), push (select -1 -1 (1 / 0)), then global.set 0 (99),
    //    i32.store(0, 99), call $env.ping (must NOT execute!), then i32.xor
    {
      name: "trap_before_global_set_and_store",
      wasm_bytes: make_i32_module(
        [
          0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x41, 1, 0x41, 0, 0x6d, // 1 / 0
           0x1b, // select
           0x41, 0x63, 0x24, 0, // i32.const 99 (0x63 = -29 signed, fine), global.set 0
           0x41, 0, 0x41, 0x2a, 0x36, 2, 0, // i32.store(0, 42)
           0x10, 0, 0x1a, // call $env.ping; drop (MUST NOT RUN)
           0x73, // i32.xor
        ],
        global_sec=[1, 0x7f, 1, 0x41, 0, 0x0b],
        has_memory=true,
        import_ping=true,
      ),
      calls: 1,
      expected: "trap:divide_by_zero",
      has_host_ping: true,
      forbid_host_ping: true,
      expected_rules: None,
    },
    // 8. if_unselected_branch_trap:
    //    if (1) { 42 } else { 1 / 0 } + if (0) { 1 / 0 } else { 77 } -> 119
    {
      name: "if_unselected_branch_trap",
      wasm_bytes: make_i32_module([
        0x41, 1, // cond = 1
         0x04, 0x7f, // if (result i32)
         0x41, 42, // then: 42
         0x05, // else:
         0x41, 1, 0x41, 0, 0x6d, // 1 / 0
         0x0b, // end
         0x41, 0, // cond = 0
         0x04, 0x7f, // if (result i32)
         0x41, 1, 0x41, 0, 0x6d, // then: 1 / 0
         0x05, // else:
         0x41, 0xcd, 0x00, // 77 (signed LEB128)
         0x0b, // end
         0x6a, // i32.add -> 119
      ]),
      calls: 1,
      expected: "ok:119",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    {
      name: "snapshot_local",
      wasm_bytes: make_i32_module(
        [0x41, 7, 0x21, 0, 0x20, 0, 0x41, 4, 0x21, 0, 0x20, 0, 0x6b],
        locals=[1, 1, 0x7f],
      ),
      calls: 1,
      expected: "ok:3",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    {
      name: "snapshot_load",
      wasm_bytes: make_i32_module(
        [
          0x41, 0, 0x28, 2, 0, 0x41, 0, 0x41, 9, 0x36, 2, 0, 0x41, 0, 0x28, 2, 0,
          0x6b,
        ],
        has_memory=true,
      ),
      calls: 1,
      expected: "ok:-9",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    {
      name: "br_if_fallthrough",
      wasm_bytes: make_i32_module(
        [0x02, 0x7f, 0x41, 8, 0x41, 0, 0x0d, 0, 0x41, 3, 0x6b, 0x0b],
        locals=[1, 1, 0x7f],
      ),
      calls: 1,
      expected: "ok:5",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    {
      name: "loop_br_if",
      wasm_bytes: make_i32_module(
        [
          0x03, 0x40, 0x20, 0, 0x41, 1, 0x6a, 0x22, 0, 0x41, 3, 0x48, 0x0d, 0, 0x0b,
          0x20, 0,
        ],
        locals=[1, 1, 0x7f],
      ),
      calls: 1,
      expected: "ok:3",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: None,
    },
    // Check both operand orders at both widths, including the high i64 bits.
    {
      name: "xor_complement",
      wasm_bytes: make_i32_module([
        0x41, 0x7f, 0x41, 5, 0x73, 0x41, 0x7a, 0x46, 0x41, 6, 0x41, 0x7f, 0x73, 0x41,
        0x79, 0x46, 0x6a, 0x42, 0x7f, 0x42, 7, 0x85, 0x42, 0x78, 0x51, 0x6a, 0x42,
        8, 0x42, 0x7f, 0x85, 0x42, 0x77, 0x51, 0x6a,
      ]),
      calls: 1,
      expected: "ok:4",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: Some((0, 0, 4, 0)),
    },
    // Pack clz(8)=60, ctz(8)=3 and popcnt(-1)=64 into separate bytes.
    {
      name: "count64_wrap",
      wasm_bytes: make_i32_module([
        0x42, 8, 0x79, 0xa7, 0x42, 8, 0x7a, 0xa7, 0x41, 8, 0x74, 0x72, 0x42, 0x7f,
        0x7b, 0xa7, 0x41, 16, 0x74, 0x72,
      ]),
      calls: 1,
      expected: "ok:4195132",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: Some((3, 0, 0, 0)),
    },
    // Each comparison contributes a distinct bit. Only 2^32-1 may fire R05.
    {
      name: "extension_boundaries",
      wasm_bytes: make_i32_module([
        0x41, 0x7f, 0xac, 0xa7, 0x41, 0x7f, 0x46, // wrap(extend_s(-1)) == -1
         0x42, 0xff, 0xff, 0xff, 0xff, 0x0f, 0xa7, 0xad, 0x42, 0xff, 0xff, 0xff,
        0xff, 0x0f, 0x51, // extend_u(wrap(2^32-1)) == 2^32-1
         0x41, 1, 0x74, 0x72, 0x42, 0x80, 0x80, 0x80, 0x80, 0x10, 0xa7, 0xad, 0x50, // extend_u(wrap(2^32)) == 0
         0x41, 2, 0x74, 0x72,
      ]),
      calls: 1,
      expected: "ok:7",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: Some((0, 1, 0, 1)),
    },
    // normal_const_xor_shift_ext_wrap:
    //    (5 ^ -1) + (3 << 2) + i32.wrap_i64(i64.extend_i32_u(7)) = -6 + 12 + 7 = 13
    //    Safe R02 and R03 MUST still fire in recover mode.
    {
      name: "normal_const_xor_shift_ext_wrap",
      wasm_bytes: make_i32_module([
        0x41, 5, 0x41, 0x7f, 0x73, // 5 ^ -1 = -6 (R03)
         0x41, 3, 0x41, 2, 0x74, // 3 << 2 = 12
         0x6a, // add -> 6
         0x41, 7, 0xad, 0xa7, // i32.wrap_i64(i64.extend_i32_u(7)) = 7 (R02)
         0x6a, // add -> 13
      ]),
      calls: 1,
      expected: "ok:13",
      has_host_ping: false,
      forbid_host_ping: false,
      expected_rules: Some((0, 1, 1, 0)),
    },
  ]
}

///|
fn run_node_oracle(
  wasm_path : String,
  c : RegressionCase,
  work_dir : String,
) -> String {
  let js_path = @common.path_join(work_dir, "node_oracle.mjs")
  let imports_js = if c.has_host_ping {
    "let hostCount = 0;\nconst imports = { env: { ping() { hostCount++; return 1; } } };\n"
  } else {
    "let hostCount = 0;\nconst imports = {};\n"
  }
  let suffix_js = if c.has_host_ping { " + '|host=' + hostCount" } else { "" }
  let forbid_check = if c.forbid_host_ping {
    "if (hostCount > 0) { console.log('trap:host_ran_before_trap'); process.exit(0); }\n"
  } else {
    ""
  }
  // W2M_WASM5_ORACLE must be an absolute path to the native oracle.
  let verify =
    #|import { execFileSync } from 'node:child_process';
    #|const oracle = process.env.W2M_WASM5_ORACLE;
    #|if (oracle) {
    #|  const args = [process.argv[2], 'f', process.argv[3]];
    #|  if (imports.env) args.push('--host-ping');
    #|  const result = JSON.parse(execFileSync(oracle, args, {encoding: 'utf8'}));
    #|  const expected = process.argv[4].split('|')[0];
    #|  const actual = result.status === 'ok'
    #|    ? 'ok:' + result.value.split(',').map(x => Number(BigInt.asIntN(32, BigInt(x.replace(/^i32:/, ''))))).join(',')
    #|    : result.value;
    #|  if (result.status !== expected.split(':')[0] || actual !== expected || result.host_calls !== hostCount)
    #|    throw new Error('wasm5 mismatch: ' + JSON.stringify(result));
    #|}
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(\"" +
    wasm_path +
    "\");\n" +
    imports_js +
    "const inst = new WebAssembly.Instance(new WebAssembly.Module(bytes), imports);\n" +
    "const vals = [];\n" +
    "try {\n" +
    "  for (let i = 0; i < \{c.calls}; i++) vals.push(inst.exports.f());\n" +
    "  console.log('ok:' + vals.join(',')" +
    suffix_js +
    ");\n" +
    "} catch (e) {\n" +
    forbid_check +
    "  const msg = String(e && e.message ? e.message : e);\n" +
    "  if (/divide by zero|division by zero/i.test(msg)) console.log('trap:divide_by_zero');\n" +
    "  else if (/out of bounds/i.test(msg)) console.log('trap:out_of_bounds');\n" +
    "  else if (/unreachable/i.test(msg)) console.log('trap:unreachable');\n" +
    "  else console.log('trap:other:' + msg);\n" +
    "}\n" +
    verify
  let _ = @sys.write_text(js_path, script)
  let res = @sys.run_cmd(
    ["node", js_path, wasm_path, c.calls.to_string(), c.expected],
    work_dir,
  )
  if res.code != 0 {
    return "oracle_error:rc=\{res.code}:\{res.stderr}"
  }
  @common.trim_ascii(res.stdout)
}

///|
fn classify_runtime_output(
  c : RegressionCase,
  code : Int32,
  stdout : String,
  stderr : String,
) -> String {
  if c.forbid_host_ping && stdout.contains("HOST:ping") {
    return "error:side_effect_before_trap"
  }
  let out = @common.trim_ascii(stdout)
  if code == 0 {
    let lines = @common.split_lines(out)
    for line in lines {
      if line.has_prefix("ok:") {
        return line
      }
    }
    return "harness_error:unexpected_stdout:\{out}"
  }
  let combined = stdout + "\n" + stderr
  if combined.contains("wasm trap: i32.div_s") ||
    combined.contains("wasm trap: i32.div_u") ||
    combined.contains("wasm trap: i32.rem_s") ||
    combined.contains("wasm trap: i32.rem_u") ||
    combined.contains("wasm trap: i64.div_s") ||
    combined.contains("wasm trap: i64.div_u") ||
    combined.contains("wasm trap: i64.rem_s") ||
    combined.contains("wasm trap: i64.rem_u") {
    return "trap:divide_by_zero"
  }
  if combined.contains("wasm trap: out of bounds memory access") {
    return "trap:out_of_bounds"
  }
  if combined.contains("wasm trap: unreachable") {
    return "trap:unreachable"
  }
  "trap:unknown(rc=\{code})"
}

///|
fn transpile_mode(
  wasm_bytes : Bytes,
  out_dir : String,
  mode : String,
) -> Result[(String, @w2m.TranspileStats), String] {
  try {
    let m = @w2m.decode(wasm_bytes)
    let cfg : @w2m.TranspileConfig = match mode {
      "off" =>
        {
          ..@w2m.TranspileConfig::default("reg/gen"),
          enable_opt: false,
          enable_recover: false,
        }
      "prior" =>
        {
          ..@w2m.TranspileConfig::default("reg/gen"),
          enable_opt: true,
          enable_recover: false,
        }
      "recover" =>
        {
          ..@w2m.TranspileConfig::default("reg/gen"),
          enable_opt: true,
          enable_recover: true,
        }
      _ => return Err("unknown mode: \{mode}")
    }
    // Phase 13: 既定 API が strict SSA になったため、Legacy 比較モードは明示する。
    let out = @w2m.transpile_with_ssa(m, cfg, {
      mode: @w2m.SsaMode::Legacy,
      strict: false,
      simplify: [],
    })
    let mut chunk_src = ""
    for f in out.files {
      let full_path = @common.path_join(out_dir, f.path)
      let dir = @common.path_dirname(full_path)
      let _ = @sys.mkdir_p(dir)
      if @sys.write_text(full_path, f.content) != 0 {
        return Err("failed to write \{full_path}")
      }
      if f.path.contains("chunk_0") && f.path.has_suffix(".mbt") {
        chunk_src = f.content
      }
    }
    Ok((chunk_src, out.stats))
  } catch {
    e => Err("transpile error: \{e}")
  }
}

///|
fn build_runner_src(c : RegressionCase) -> String {
  if c.has_host_ping {
    "fn main {\n" +
    "  let host_count = Ref::new(0)\n" +
    "  let host : @rt.Host = {\n" +
    "    env_ping: fn(_rt) {\n" +
    "      host_count.val = host_count.val + 1\n" +
    "      println(\"HOST:ping\")\n" +
    "      1\n" +
    "    },\n" +
    "  }\n" +
    "  let m = @boot.Module::new(host~)\n" +
    "  let vals : Array[String] = []\n" +
    "  for i = 0; i < \{c.calls}; i = i + 1 {\n" +
    "    vals.push(m.f().to_string())\n" +
    "  }\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"ok:\")\n" +
    "  for i = 0; i < vals.length(); i = i + 1 {\n" +
    "    if i > 0 { sb.write_char(',') }\n" +
    "    sb.write_string(vals[i])\n" +
    "  }\n" +
    "  sb.write_string(\"|host=\" + host_count.val.to_string())\n" +
    "  println(sb.to_string())\n" +
    "}\n"
  } else {
    "fn main {\n" +
    "  let m = @boot.Module::new()\n" +
    "  let vals : Array[String] = []\n" +
    "  for i = 0; i < \{c.calls}; i = i + 1 {\n" +
    "    vals.push(m.f().to_string())\n" +
    "  }\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"ok:\")\n" +
    "  for i = 0; i < vals.length(); i = i + 1 {\n" +
    "    if i > 0 { sb.write_char(',') }\n" +
    "    sb.write_string(vals[i])\n" +
    "  }\n" +
    "  println(sb.to_string())\n" +
    "}\n"
  }
}

///|
fn main {
  let args = @env.args()
  let mut dump_dir = ""
  let mut i = 1
  while i < args.length() {
    if args[i] == "--dump-dir" && i + 1 < args.length() {
      i += 1
      dump_dir = args[i]
    }
    i += 1
  }

  let cases = build_regression_cases()
  let modes = ["off", "prior", "recover"]
  let targets = ["js", "native", "wasm"]
  let moon_bin = @common.path_join(@sys.moon_home(), "bin/moon")
  let moonrun_bin = @common.path_join(@sys.moon_home(), "bin/moonrun")
  let work = @sys.mkdtemp("w2m_eval_reg_")
  if dump_dir.length() > 0 {
    let _ = @sys.mkdir_p(dump_dir)
  }

  let mut total_cells = 0
  let mut pass_cells = 0
  let mut fail_cells = 0

  println("| case | node_oracle | mode | target | actual | verdict |")
  println("|---|---|---|---|---|---|")

  for c in cases {
    let case_dir = @common.path_join(work, c.name)
    let _ = @sys.mkdir_p(case_dir)
    let wasm_path = @common.path_join(case_dir, c.name + ".wasm")
    let _ = @sys.write_file(wasm_path, c.wasm_bytes)
    let oracle_res = run_node_oracle(wasm_path, c, case_dir)
    if oracle_res != c.expected {
      println(
        "ORACLE MISMATCH for \{c.name}: expected=\{c.expected} node=\{oracle_res}",
      )
      fail_cells += 1
    }

    for mode in modes {
      let gen_dir = @common.path_join(case_dir, "gen_" + mode)
      let _ = @sys.mkdir_p(gen_dir)
      let (chunk_src, stats) = match
        transpile_mode(c.wasm_bytes, gen_dir, mode) {
        Ok(pair) => pair
        Err(err) => {
          for target in targets {
            total_cells += 1
            fail_cells += 1
            println(
              "| \{c.name} | \{oracle_res} | \{mode} | \{target} | transpile_error:\{err} | FAIL |",
            )
          }
          continue
        }
      }
      if mode == "recover" && c.expected_rules is Some(expected) {
        let actual = (
          stats.opt_recover_r01_applied,
          stats.opt_recover_r02_applied,
          stats.opt_recover_r03_applied,
          stats.opt_recover_r05_applied,
        )
        if actual != expected {
          println(
            "RULE FIRE FAILURE for \{c.name}: R01/R02/R03/R05 expected \{expected.0}/\{expected.1}/\{expected.2}/\{expected.3}, got \{actual.0}/\{actual.1}/\{actual.2}/\{actual.3}",
          )
          fail_cells += 1
        }
      }
      if dump_dir.length() > 0 {
        let _ = @sys.write_text(
          @common.path_join(dump_dir, "\{c.name}_\{mode}_chunk.mbt"),
          chunk_src,
        )
      }

      let runner_dir = @common.path_join(gen_dir, "runner")
      let _ = @sys.mkdir_p(runner_dir)
      let pkg_imports = if c.has_host_ping {
        "import {\n  \"reg/gen/boot\",\n  \"reg/gen/rt\",\n}\npkgtype(kind: \"executable\")\n"
      } else {
        "import {\n  \"reg/gen/boot\",\n}\npkgtype(kind: \"executable\")\n"
      }
      let _ = @sys.write_text(
        @common.path_join(runner_dir, "moon.pkg"),
        pkg_imports,
      )
      let _ = @sys.write_text(
        @common.path_join(runner_dir, "main.mbt"),
        build_runner_src(c),
      )

      for target in targets {
        total_cells += 1
        let bres = @sys.run_cmd(
          [moon_bin, "build", "--target", target, "--release", "runner"],
          gen_dir,
        )
        if bres.code != 0 {
          fail_cells += 1
          println(
            "| \{c.name} | \{oracle_res} | \{mode} | \{target} | build_error(rc=\{bres.code}) | FAIL |",
          )
          if dump_dir.length() > 0 {
            let _ = @sys.write_text(
              @common.path_join(
                dump_dir,
                "\{c.name}_\{mode}_\{target}_build.err",
              ),
              bres.stdout + "\n" + bres.stderr,
            )
          }
          continue
        }
        let rres = match target {
          "js" =>
            @sys.run_cmd(
              [
                "node",
                @common.path_join(
                  gen_dir, "_build/js/release/build/runner/runner.js",
                ),
              ],
              gen_dir,
            )
          "native" =>
            @sys.run_cmd(
              [
                @common.path_join(
                  gen_dir, "_build/native/release/build/runner/runner.exe",
                ),
              ],
              gen_dir,
            )
          "wasm" =>
            @sys.run_cmd(
              [
                moonrun_bin,
                @common.path_join(
                  gen_dir, "_build/wasm/release/build/runner/runner.wasm",
                ),
              ],
              gen_dir,
            )
          _ => { code: 1, stdout: "", stderr: "unknown target", }
        }
        let actual = classify_runtime_output(
          c,
          rres.code,
          rres.stdout,
          rres.stderr,
        )
        let ok = actual == c.expected && oracle_res == c.expected
        if ok {
          pass_cells += 1
        } else {
          fail_cells += 1
        }
        let verdict = if ok { "PASS" } else { "FAIL" }
        println(
          "| \{c.name} | \{oracle_res} | \{mode} | \{target} | \{actual} | \{verdict} |",
        )
        if dump_dir.length() > 0 && !ok {
          let _ = @sys.write_text(
            @common.path_join(dump_dir, "\{c.name}_\{mode}_\{target}_run.log"),
            "exit=\{rres.code}\n---stdout---\n\{rres.stdout}\n---stderr---\n\{rres.stderr}\n",
          )
        }
      }
    }
  }

  let _ = @sys.remove_dir_all(work)
  println("Summary: pass=\{pass_cells}/\{total_cells} fail=\{fail_cells}")
  if fail_cells > 0 {
    @sys.die("eval_order_regression failed (\{fail_cells} failing cells)")
  }
}
