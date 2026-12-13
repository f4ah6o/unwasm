///|
/// Execution-based regression harness for Wasm evaluation order, trap
/// preservation, and `local.tee` / `RecoverExpr` soundness.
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
  expected : String // e.g. "ok:1,2" or "trap:divide_by_zero" or "trap:out_of_bounds"
}

///|
fn push_bytes(buf : Array[Byte], xs : Array[Int32]) -> Unit {
  for x in xs {
    buf.push((x & 0xFF).to_byte())
  }
}

///|
fn push_section(buf : Array[Byte], id : Int32, payload : Array[Int32]) -> Unit {
  // All fixture sections here are < 128 bytes.
  if payload.length() >= 128 {
    @sys.die("fixture section payload >= 128 bytes")
  }
  buf.push((id & 0xFF).to_byte())
  buf.push((payload.length() & 0xFF).to_byte())
  push_bytes(buf, payload)
}

///|
/// Builds a minimal Wasm module exporting `f : () -> i32`.
fn make_i32_module(
  ops : Array[Int32],
  global_sec~ : Array[Int32] = [],
  locals~ : Array[Int32] = [0],
) -> Bytes {
  let buf : Array[Byte] = []
  // \0asm + version 1
  push_bytes(buf, [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])
  // type section: 1 type () -> i32
  push_section(buf, 1, [1, 0x60, 0, 1, 0x7f])
  // function section: 1 func of type 0
  push_section(buf, 3, [1, 0])
  // optional global section
  if global_sec.length() > 0 {
    push_section(buf, 6, global_sec)
  }
  // export section: export "f" func 0
  push_section(buf, 7, [1, 1, 102, 0, 0])
  // code section
  let body : Array[Int32] = []
  for l in locals {
    body.push(l)
  }
  for op in ops {
    body.push(op)
  }
  body.push(0x0b)
  let code_payload : Array[Int32] = [1, body.length()]
  for b in body {
    code_payload.push(b)
  }
  push_section(buf, 10, code_payload)
  Bytes::from_array(buf)
}

///|
/// Phase 0.1 minimal counterexamples:
/// 1. `tee_global`:
///    (module
///      (global (mut i32) (i32.const 1))
///      (func (export "f") (result i32) (local i64)
///        global.get 0
///        i64.extend_i32_u
///        local.tee 0
///        i32.const 2
///        global.set 0
///        i32.wrap_i64))
///    Two calls on the same instance must return 1 then 2.
///
/// 2. `xor_select_trap`:
///    (module
///      (func (export "f") (result i32)
///        i32.const 5
///        i32.const -1
///        i32.const -1
///        i32.const 1
///        i32.const 0
///        i32.div_s
///        select
///        i32.xor))
///    Must trap with divide_by_zero.
///
/// 3. `shift_select_trap`:
///    (module
///      (func (export "f") (result i32)
///        i32.const 5
///        i32.const 0
///        i32.const 0
///        i32.const 1
///        i32.const 0
///        i32.div_s
///        select
///        i32.shl))
///    Must trap with divide_by_zero.
fn build_phase0_cases() -> Array[RegressionCase] {
  [
    {
      name: "tee_global",
      wasm_bytes: make_i32_module(
        [0x23, 0, 0xad, 0x22, 0, 0x41, 2, 0x24, 0, 0xa7],
        global_sec=[1, 0x7f, 1, 0x41, 1, 0x0b],
        locals=[1, 1, 0x7e],
      ),
      calls: 2,
      expected: "ok:1,2",
    },
    {
      name: "xor_select_trap",
      wasm_bytes: make_i32_module([
        0x41, 5, 0x41, 0x7f, 0x41, 0x7f, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x73,
      ]),
      calls: 1,
      expected: "trap:divide_by_zero",
    },
    {
      name: "shift_select_trap",
      wasm_bytes: make_i32_module([
        0x41, 5, 0x41, 0, 0x41, 0, 0x41, 1, 0x41, 0, 0x6d, 0x1b, 0x74,
      ]),
      calls: 1,
      expected: "trap:divide_by_zero",
    },
  ]
}

///|
fn run_node_oracle(
  wasm_path : String,
  calls : Int32,
  work_dir : String,
) -> String {
  let js_path = @common.path_join(work_dir, "node_oracle.mjs")
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    "\"" +
    wasm_path +
    "\"" +
    ");\n" +
    "const inst = new WebAssembly.Instance(new WebAssembly.Module(bytes));\n" +
    "const vals = [];\n" +
    "try {\n" +
    "  for (let i = 0; i < \{calls}; i++) vals.push(inst.exports.f());\n" +
    "  console.log('ok:' + vals.join(','));\n" +
    "} catch (e) {\n" +
    "  const msg = String(e && e.message ? e.message : e);\n" +
    "  if (/divide by zero|division by zero/i.test(msg)) console.log('trap:divide_by_zero');\n" +
    "  else if (/out of bounds/i.test(msg)) console.log('trap:out_of_bounds');\n" +
    "  else if (/unreachable/i.test(msg)) console.log('trap:unreachable');\n" +
    "  else console.log('trap:other:' + msg);\n" +
    "}\n"
  let _ = @sys.write_text(js_path, script)
  let res = @sys.run_cmd(["node", js_path], work_dir)
  if res.code != 0 {
    return "oracle_error:rc=\{res.code}:\{res.stderr}"
  }
  @common.trim_ascii(res.stdout)
}

///|
fn classify_runtime_output(
  code : Int32,
  stdout : String,
  stderr : String,
) -> String {
  let out = @common.trim_ascii(stdout)
  if code == 0 {
    if out.has_prefix("ok:") {
      return out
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
) -> Result[String, String] {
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
    let out = @w2m.transpile(m, cfg)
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
    Ok(chunk_src)
  } catch {
    e => Err("transpile error: \{e}")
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

  let cases = build_phase0_cases()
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
    let oracle_res = run_node_oracle(wasm_path, c.calls, case_dir)
    if oracle_res != c.expected {
      println(
        "ORACLE MISMATCH for \{c.name}: expected=\{c.expected} node=\{oracle_res}",
      )
      fail_cells += 1
    }

    for mode in modes {
      let gen_dir = @common.path_join(case_dir, "gen_" + mode)
      let _ = @sys.mkdir_p(gen_dir)
      let chunk_src = match transpile_mode(c.wasm_bytes, gen_dir, mode) {
        Ok(src) => src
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
      if dump_dir.length() > 0 {
        let _ = @sys.write_text(
          @common.path_join(dump_dir, "\{c.name}_\{mode}_chunk.mbt"),
          chunk_src,
        )
      }

      let runner_dir = @common.path_join(gen_dir, "runner")
      let _ = @sys.mkdir_p(runner_dir)
      let _ = @sys.write_text(
        @common.path_join(runner_dir, "moon.pkg"),
        "import {\n  \"reg/gen/boot\",\n}\npkgtype(kind: \"executable\")\n",
      )
      let runner_src = "fn main {\n" +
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
      let _ = @sys.write_text(
        @common.path_join(runner_dir, "main.mbt"),
        runner_src,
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
