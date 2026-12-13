///|
/// Reference oracle runners for `tools/roundtrip`:
/// - `engine`: Node.js standard WebAssembly API (uses BigInt for i64, never JS Number)
/// - `wasm5`: isolated `moonbitlang/wasm5` native binary (`W2M_WASM5_ORACLE`)
///
/// Strictly respects `--oracle`: never substitutes `engine` when `wasm5` is
/// requested, records per-oracle invocation counts, and detects cross-oracle
/// disagreement as a distinct error kind (`oracle_disagreement`).

///|
#derive(Eq)
struct OracleResult {
  status : String // "ok", "trap", "harness_error", "unsupported"
  value : String // e.g. "i32:0x00000001,i32:0x00000002" or "trap:divide_by_zero"
  host_calls : Int32
}

///|
struct OracleStats {
  mut engine_calls : Int32
  mut wasm5_calls : Int32
  mut disagreements : Int32
}

///|
fn OracleStats::new() -> OracleStats {
  { engine_calls: 0, wasm5_calls: 0, disagreements: 0, }
}

///|
fn resolve_wasm5_bin() -> String {
  let env_bin = @sys.get_env_or("W2M_WASM5_ORACLE", "")
  if env_bin.length() > 0 {
    return env_bin
  }
  "/tmp/w2m_wasm5_oracle/wasm5_oracle.exe"
}

///|
fn parse_oracle_json_obj(j : Json) -> Result[OracleResult, String] {
  match j {
    Object(obj) => {
      let status = match obj.get("status") {
        Some(String(s)) => s
        _ => return Err("missing status in oracle JSON")
      }
      let value = match obj.get("value") {
        Some(String(s)) => s
        _ => return Err("missing value in oracle JSON")
      }
      let host_calls = match obj.get("host_calls") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      Ok({ status, value, host_calls, })
    }
    _ => Err("oracle JSON must be object")
  }
}

///|
fn run_node_engine_single(
  wasm_path : String,
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  with_host_ping : Bool,
  work_dir : String,
) -> Result[OracleResult, String] {
  let js_path = @common.path_join(work_dir, "engine_single.mjs")
  let args_json = Json::array(arg_specs.map(fn(s) { Json::string(s) })).stringify()
  let host_js = if with_host_ping {
    "let hostCalls = 0;\nconst imports = { env: { ping() { hostCalls++; return 1; } } };\n"
  } else {
    "let hostCalls = 0;\nconst imports = {};\n"
  }
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    Json::string(wasm_path).stringify() +
    ");\n" +
    "const argSpecs = " +
    args_json +
    ";\n" +
    "function parseArg(spec) {\n" +
    "  if (spec.startsWith('i32:')) return (Number(BigInt(spec.slice(4))) | 0);\n" +
    "  if (spec.startsWith('i64:')) return BigInt.asIntN(64, BigInt(spec.slice(4)));\n" +
    "  throw new Error('unsupported arg spec: ' + spec);\n" +
    "}\n" +
    "function fmtVal(v) {\n" +
    "  if (typeof v === 'bigint') return 'i64:0x' + BigInt.asUintN(64, v).toString(16).padStart(16, '0');\n" +
    "  if (typeof v === 'number') return 'i32:0x' + (v >>> 0).toString(16).padStart(8, '0');\n" +
    "  return 'void';\n" +
    "}\n" +
    "function classifyTrap(e) {\n" +
    "  const msg = String(e && e.message ? e.message : e);\n" +
    "  if (/divide by zero|division by zero/i.test(msg)) return 'trap:divide_by_zero';\n" +
    "  if (/integer overflow|remainder by zero|unrepresentable/i.test(msg)) return 'trap:integer_overflow';\n" +
    "  if (/out of bounds/i.test(msg)) return 'trap:out_of_bounds';\n" +
    "  if (/unreachable/i.test(msg)) return 'trap:unreachable';\n" +
    "  if (/indirect call|signature mismatch|type mismatch/i.test(msg)) return 'trap:indirect_call_type_mismatch';\n" +
    "  return 'trap:other:' + msg;\n" +
    "}\n" +
    host_js +
    "try {\n" +
    "  const mod = new WebAssembly.Module(bytes);\n" +
    "  const inst = new WebAssembly.Instance(mod, imports);\n" +
    "  const fn = inst.exports[" +
    Json::string(export_name).stringify() +
    "];\n" +
    "  if (typeof fn !== 'function') {\n" +
    "    console.log(JSON.stringify({ status: 'harness_error', value: 'export_not_found', host_calls: hostCalls }));\n" +
    "    process.exit(0);\n" +
    "  }\n" +
    "  const args = argSpecs.map(parseArg);\n" +
    "  const vals = [];\n" +
    "  for (let i = 0; i < \{calls}; i++) {\n" +
    "    vals.push(fmtVal(fn(...args)));\n" +
    "  }\n" +
    "  console.log(JSON.stringify({ status: 'ok', value: vals.join(','), host_calls: hostCalls }));\n" +
    "} catch (e) {\n" +
    "  if (e instanceof WebAssembly.RuntimeError) {\n" +
    "    console.log(JSON.stringify({ status: 'trap', value: classifyTrap(e), host_calls: hostCalls }));\n" +
    "  } else {\n" +
    "    console.log(JSON.stringify({ status: 'harness_error', value: String(e), host_calls: hostCalls }));\n" +
    "  }\n" +
    "}\n"
  if @sys.write_text(js_path, script) != 0 {
    return Err("failed to write engine oracle script")
  }
  let res = @sys.run_cmd(["node", js_path], work_dir)
  if res.code != 0 {
    return Err("node engine oracle exited rc=\{res.code}: \{res.stderr}")
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("engine oracle JSON parse error: \{e}")
  }
  parse_oracle_json_obj(j)
}

///|
fn run_node_engine_batch(
  wasm_path : String,
  spec_path : String,
  work_dir : String,
) -> Result[Array[OracleResult], String] {
  let js_path = @common.path_join(work_dir, "engine_batch.mjs")
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    Json::string(wasm_path).stringify() +
    ");\n" +
    "const items = JSON.parse(readFileSync(" +
    Json::string(spec_path).stringify() +
    ", 'utf8'));\n" +
    "function parseArg(spec) {\n" +
    "  if (spec.startsWith('i32:')) return (Number(BigInt(spec.slice(4))) | 0);\n" +
    "  if (spec.startsWith('i64:')) return BigInt.asIntN(64, BigInt(spec.slice(4)));\n" +
    "  throw new Error('unsupported arg spec: ' + spec);\n" +
    "}\n" +
    "function fmtVal(v) {\n" +
    "  if (typeof v === 'bigint') return 'i64:0x' + BigInt.asUintN(64, v).toString(16).padStart(16, '0');\n" +
    "  if (typeof v === 'number') return 'i32:0x' + (v >>> 0).toString(16).padStart(8, '0');\n" +
    "  return 'void';\n" +
    "}\n" +
    "const mod = new WebAssembly.Module(bytes);\n" +
    "const inst = new WebAssembly.Instance(mod);\n" +
    "const out = [];\n" +
    "for (const it of items) {\n" +
    "  const fn = inst.exports[it.export];\n" +
    "  if (typeof fn !== 'function') {\n" +
    "    out.push({ status: 'harness_error', value: 'export_not_found:' + it.export, host_calls: 0 });\n" +
    "    continue;\n" +
    "  }\n" +
    "  try {\n" +
    "    const args = (it.args || []).map(parseArg);\n" +
    "    out.push({ status: 'ok', value: fmtVal(fn(...args)), host_calls: 0 });\n" +
    "  } catch (e) {\n" +
    "    const msg = String(e && e.message ? e.message : e);\n" +
    "    out.push({ status: 'trap', value: 'trap:' + msg, host_calls: 0 });\n" +
    "  }\n" +
    "}\n" +
    "console.log(JSON.stringify(out));\n"
  if @sys.write_text(js_path, script) != 0 {
    return Err("failed to write engine batch script")
  }
  let res = @sys.run_cmd(["node", js_path], work_dir)
  if res.code != 0 {
    return Err("node engine batch exited rc=\{res.code}: \{res.stderr}")
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("engine batch JSON parse error: \{e}")
  }
  match j {
    Array(arr) => {
      let out : Array[OracleResult] = []
      for item in arr {
        match parse_oracle_json_obj(item) {
          Ok(r) => out.push(r)
          Err(e) => return Err(e)
        }
      }
      Ok(out)
    }
    _ => Err("engine batch output is not JSON array")
  }
}

///|
fn run_wasm5_single(
  wasm_path : String,
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  with_host_ping : Bool,
  work_dir : String,
) -> Result[OracleResult, String] {
  let bin = resolve_wasm5_bin()
  if !@sys.is_file(bin) {
    return Err(
      "wasm5 oracle binary not found at \{bin} (build with tools/wasm5_oracle/build.sh or set W2M_WASM5_ORACLE)",
    )
  }
  let cmd : Array[String] = [bin, wasm_path, export_name, calls.to_string()]
  if with_host_ping {
    cmd.push("--host-ping")
  }
  for a in arg_specs {
    cmd.push(a)
  }
  let res = @sys.run_cmd(cmd, work_dir)
  if res.code != 0 {
    return Err(
      "wasm5 oracle exited rc=\{res.code}: stdout=\{res.stdout} stderr=\{res.stderr}",
    )
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("wasm5 oracle JSON parse error: \{e}")
  }
  parse_oracle_json_obj(j)
}

///|
fn run_wasm5_batch(
  wasm_path : String,
  spec_path : String,
  work_dir : String,
) -> Result[Array[OracleResult], String] {
  let bin = resolve_wasm5_bin()
  if !@sys.is_file(bin) {
    return Err(
      "wasm5 oracle binary not found at \{bin} (build with tools/wasm5_oracle/build.sh or set W2M_WASM5_ORACLE)",
    )
  }
  let res = @sys.run_cmd([bin, wasm_path, "--batch", spec_path], work_dir)
  if res.code != 0 {
    return Err(
      "wasm5 batch oracle exited rc=\{res.code}: stdout=\{res.stdout} stderr=\{res.stderr}",
    )
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("wasm5 batch JSON parse error: \{e}")
  }
  match j {
    Array(arr) => {
      let out : Array[OracleResult] = []
      for item in arr {
        match parse_oracle_json_obj(item) {
          Ok(r) => out.push(r)
          Err(e) => return Err(e)
        }
      }
      Ok(out)
    }
    _ => Err("wasm5 batch output is not JSON array")
  }
}

///|
/// Runs all requested oracles on a single case and verifies cross-oracle
/// agreement when both `engine` and `wasm5` are enabled.
fn run_oracles_single(
  oracles : Array[String],
  wasm_path : String,
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  with_host_ping : Bool,
  work_dir : String,
  stats : OracleStats,
) -> Result[(OracleResult, Map[String, OracleResult]), String] {
  let per_oracle : Map[String, OracleResult] = Map([])
  let mut primary : OracleResult? = None
  for o in oracles {
    let res = match o {
      "engine" => {
        stats.engine_calls += 1
        run_node_engine_single(
          wasm_path, export_name, calls, arg_specs, with_host_ping, work_dir,
        )
      }
      "wasm5" => {
        stats.wasm5_calls += 1
        run_wasm5_single(
          wasm_path, export_name, calls, arg_specs, with_host_ping, work_dir,
        )
      }
      _ => Err("unknown oracle: \{o}")
    }
    match res {
      Err(e) => return Err("oracle \{o} failed: \{e}")
      Ok(r) => {
        per_oracle[o] = r
        match primary {
          None => primary = Some(r)
          Some(prev) =>
            if prev != r {
              stats.disagreements += 1
              return Err(
                "oracle_disagreement: primary=(\{prev.status},\{prev.value},host=\{prev.host_calls}) vs \{o}=(\{r.status},\{r.value},host=\{r.host_calls})",
              )
            }
        }
      }
    }
  }
  match primary {
    Some(p) => Ok((p, per_oracle))
    None => Err("no oracles configured")
  }
}
