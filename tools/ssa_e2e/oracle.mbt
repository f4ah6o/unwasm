///|
/// Node engine オラクル（fixtures.md §7.1, §7.3 案2の局所実装）。
///
/// JSON 契約（契約テスト対象）:
///   { status: "ok"|"trap"|"harness_error", value: String, host_calls: Int }
///   value: `i32:0x%08x` / `i64:0x%016x` / `void` / `trap:<kind>`
/// `trap:<kind>` は tools/roundtrip の `classify_mbt_runtime` と同じ分類名。
///
/// `tools/diff_oracle` への共有化は Phase 2 以降（design §15-7）。Phase 1 は
/// このツール内に局所実装し、`--self-check` で比較器の有効性を検査する。

///|
#derive(Eq)
struct OracleResult {
  status : String
  value : String
  host_calls : Int32
}

///|
fn oracle_parse_json_obj(j : Json) -> Result[OracleResult, String] {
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
    _ => Err("oracle JSON must be an object")
  }
}

///|
/// 元 Wasm を Node の WebAssembly API で実行し、期待値を独立に取得する。
/// 呼び出しは 1 回（fixtures E の実行契約）。`export_name` は通常 "f" で、
/// S2 の E42 だけ "g"（v128 引数を JS 境界で渡せないため、同じ演算を行う
/// i32 戻り関数をオラクルにする）。
/// `result_kind` は export の戻り型（`i32`/`i64`/`f32`/`f64`/`void`）。
/// f32/f64 は IEEE 754 のビットで整形し、NaN は `nan:f32`/`nan:f64` 種別へ
/// 正規化する（Phase 6 plan §10）。JS の Number は f32/f64 を区別できないため、
/// 戻り型をオラクルへ明示する。
fn oracle_run_engine(
  wasm_path : String,
  arg_specs : Array[String],
  export_name : String,
  result_kind : String,
  work_dir : String,
) -> Result[OracleResult, String] {
  let js_path = @common.path_join(work_dir, "engine_oracle.mjs")
  let args_json = Json::array(arg_specs.map(fn(s) { Json::string(s) })).stringify()
  let kind_json = Json::string(result_kind).stringify()
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    Json::string(wasm_path).stringify() +
    ");\n" +
    "const argSpecs = " +
    args_json +
    ";\n" +
    "const resultKind = " +
    kind_json +
    ";\n" +
    "let hostCalls = 0;\n" +
    "const imports = {};\n" +
    "function f32FromBits(hex) {\n" +
    "  const dv = new DataView(new ArrayBuffer(4));\n" +
    "  dv.setUint32(0, Number(BigInt.asUintN(32, BigInt(hex))), true);\n" +
    "  return dv.getFloat32(0, true);\n" +
    "}\n" +
    "function f64FromBits(hex) {\n" +
    "  const dv = new DataView(new ArrayBuffer(8));\n" +
    "  dv.setBigUint64(0, BigInt.asUintN(64, BigInt(hex)), true);\n" +
    "  return dv.getFloat64(0, true);\n" +
    "}\n" +
    "function parseArg(spec) {\n" +
    "  if (spec.startsWith('i32:')) return (Number(BigInt(spec.slice(4))) | 0);\n" +
    "  if (spec.startsWith('i64:')) return BigInt.asIntN(64, BigInt(spec.slice(4)));\n" +
    "  if (spec.startsWith('f32:')) return f32FromBits(spec.slice(4));\n" +
    "  if (spec.startsWith('f64:')) return f64FromBits(spec.slice(4));\n" +
    "  throw new Error('unsupported arg spec: ' + spec);\n" +
    "}\n" +
    "function f32Result(v) {\n" +
    "  if (Number.isNaN(v)) return 'nan:f32';\n" +
    "  const dv = new DataView(new ArrayBuffer(4));\n" +
    "  dv.setFloat32(0, v, true);\n" +
    "  return 'f32:0x' + dv.getUint32(0, true).toString(16).padStart(8, '0');\n" +
    "}\n" +
    "function f64Result(v) {\n" +
    "  if (Number.isNaN(v)) return 'nan:f64';\n" +
    "  const dv = new DataView(new ArrayBuffer(8));\n" +
    "  dv.setFloat64(0, v, true);\n" +
    "  return 'f64:0x' + dv.getBigUint64(0, true).toString(16).padStart(16, '0');\n" +
    "}\n" +
    "function fmtVal(v) {\n" +
    "  if (resultKind === 'f32') return f32Result(v);\n" +
    "  if (resultKind === 'f64') return f64Result(v);\n" +
    "  if (typeof v === 'bigint') return 'i64:0x' + BigInt.asUintN(64, v).toString(16).padStart(16, '0');\n" +
    "  if (typeof v === 'number') return 'i32:0x' + (v >>> 0).toString(16).padStart(8, '0');\n" +
    "  return 'void';\n" +
    "}\n" +
    "function classifyTrap(e) {\n" +
    "  const msg = String(e && e.message ? e.message : e);\n" +
    "  if (/divide by zero|division by zero/i.test(msg)) return 'trap:divide_by_zero';\n" +
    "  if (/integer overflow|remainder by zero|unrepresentable/i.test(msg)) return 'trap:integer_overflow';\n" +
    "  if (/unaligned/i.test(msg)) return 'trap:unaligned_atomic';\n" +
    "  if (/out of bounds/i.test(msg)) return 'trap:out_of_bounds';\n" +
    "  if (/unreachable/i.test(msg)) return 'trap:unreachable';\n" +
    "  if (/indirect call|signature mismatch|type mismatch/i.test(msg)) return 'trap:indirect_call_type_mismatch';\n" +
    "  return 'trap:other:' + msg;\n" +
    "}\n" +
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
    "  const value = fmtVal(fn(...args));\n" +
    "  console.log(JSON.stringify({ status: 'ok', value: value, host_calls: hostCalls }));\n" +
    "} catch (e) {\n" +
    "  if (e instanceof WebAssembly.RuntimeError) {\n" +
    "    console.log(JSON.stringify({ status: 'trap', value: classifyTrap(e), host_calls: hostCalls }));\n" +
    "  } else {\n" +
    "    console.log(JSON.stringify({ status: 'harness_error', value: String(e), host_calls: hostCalls }));\n" +
    "  }\n" +
    "}\n"
  if @sys.write_text(js_path, script) != 0 {
    return Err("failed to write node engine oracle script")
  }
  let res = @sys.run_cmd(["node", js_path], work_dir)
  if res.code != 0 {
    return Err("node engine oracle exited rc=\{res.code}: \{res.stderr}")
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("engine oracle JSON parse error: \{e}")
  }
  oracle_parse_json_obj(j)
}

///|
/// E47: Node engine で **trap 後** のメモリを読む独立検査（部分 store 不変）。
/// `WebAssembly.Instance` は trap 後も残るため、同じインスタンスの
/// `memory.buffer` を読み、「OOB store が 1 バイトも書かなかった」ことを
/// Wasm 意味論として確認できる。戻り値は `[addr, addr+len)` の hex。
///
/// 生成コード（runner）側は Runtime の trap が `abort`（プロセス終了）で
/// 捕捉できないため、trap 後のメモリを同一プロセスで観測できない。E47 では
/// この Node 検査と、生成された `rt/memory.mbt` の checked wrapper が
/// 境界検査を書き込みより先に行うことの静的検査を組み合わせる。
fn oracle_run_engine_mem_after_trap(
  wasm_path : String,
  export_name : String,
  mem_addr : Int32,
  mem_len : Int32,
  work_dir : String,
) -> Result[String, String] {
  let js_path = @common.path_join(work_dir, "engine_oracle_mem.mjs")
  let script = "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    Json::string(wasm_path).stringify() +
    ");\n" +
    "let trapped = false;\n" +
    "let trap = '';\n" +
    "let hex = '';\n" +
    "try {\n" +
    "  const mod = new WebAssembly.Module(bytes);\n" +
    "  const inst = new WebAssembly.Instance(mod, {});\n" +
    "  const fn = inst.exports[" +
    Json::string(export_name).stringify() +
    "];\n" +
    "  try { fn(); } catch (e) {\n" +
    "    trapped = true;\n" +
    "    trap = String(e && e.message ? e.message : e);\n" +
    "  }\n" +
    "  const mem = new Uint8Array(inst.exports.memory.buffer, " +
    mem_addr.to_string() +
    ", " +
    mem_len.to_string() +
    ");\n" +
    "  for (const b of mem) hex += b.toString(16).padStart(2, '0');\n" +
    "} catch (e) {\n" +
    "  console.log(JSON.stringify({ error: String(e) }));\n" +
    "  process.exit(0);\n" +
    "}\n" +
    "console.log(JSON.stringify({ trapped, trap, mem: hex }));\n"
  if @sys.write_text(js_path, script) != 0 {
    return Err("failed to write node post-trap memory oracle script")
  }
  let res = @sys.run_cmd(["node", js_path], work_dir)
  if res.code != 0 {
    return Err(
      "node post-trap memory oracle exited rc=\{res.code}: \{res.stderr}",
    )
  }
  let j = @json.parse(@common.trim_ascii(res.stdout)) catch {
    e => return Err("post-trap memory oracle JSON parse error: \{e}")
  }
  match j {
    Object(obj) => {
      match obj.get("error") {
        Some(String(e)) => return Err("post-trap memory oracle: \{e}")
        _ => ()
      }
      let trapped = match obj.get("trapped") {
        Some(True) => true
        Some(False) => false
        _ => false
      }
      if !trapped {
        return Err("expected the wasm to trap before reading memory")
      }
      match obj.get("mem") {
        Some(String(hex)) => Ok(hex)
        _ => Err("missing mem in post-trap memory oracle JSON")
      }
    }
    _ => Err("post-trap memory oracle JSON must be an object")
  }
}

///|
/// 生成パッケージ runner の実行結果を oracle と同じ語彙へ正規化する。
/// 分類名は tools/roundtrip の `classify_mbt_runtime` と同一（fixtures §7.1.4）。
/// 除算 trap は Runtime ヘルパの文言（`wasm trap: <op>`）で分類する。ゼロ除算と
/// 整数オーバーフロー（i32/i64 MIN / -1）は Legacy と同じく同一文言のため区別できず、
/// どちらも `trap:divide_by_zero` になる（Node engine は後者を
/// `trap:integer_overflow` と分類するため、MIN/-1 を e2e で比較する場合は注意）。
fn oracle_classify_runner(
  code : Int32,
  stdout : String,
  stderr : String,
) -> OracleResult {
  let mut host_calls = 0
  let lines = @common.split_lines(stdout)
  let mut ok_val : String? = None
  for line in lines {
    let t = @common.trim_ascii(line)
    if t == "HOST:ping" {
      host_calls += 1
    } else if t.has_prefix("OK:") {
      ok_val = Some(t.unsafe_substring(start=3, end=t.length()))
    }
  }
  if code == 0 {
    match ok_val {
      Some(v) => return { status: "ok", value: v, host_calls, }
      None =>
        return {
          status: "harness_error",
          value: "missing_ok_line:\{@common.trim_ascii(stdout)}",
          host_calls,
        }
    }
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
    return { status: "trap", value: "trap:divide_by_zero", host_calls, }
  }
  if combined.contains("wasm trap: out of bounds memory access") {
    return { status: "trap", value: "trap:out_of_bounds", host_calls, }
  }
  // Phase 8: atomic の整列検査（Runtime の check_atomic_align）。Node engine は
  // "operation does not support unaligned accesses" を返すため、両者を
  // trap:unaligned_atomic に正規化する。
  if combined.contains("wasm trap: unaligned atomic") {
    return { status: "trap", value: "trap:unaligned_atomic", host_calls, }
  }
  // Phase 7-indirect: call_indirect の table index 範囲外は、SSA lower が
  // 明示 bounds check で `wasm trap: out of bounds table access` を出す
  // （Node engine の "table index is out of bounds" と同じ trap:out_of_bounds）。
  if combined.contains("wasm trap: out of bounds table access") {
    return { status: "trap", value: "trap:out_of_bounds", host_calls, }
  }
  if combined.contains("wasm trap: unreachable") {
    return { status: "trap", value: "trap:unreachable", host_calls, }
  }
  // Phase 7-indirect: Node engine（V8）は未初期化要素もシグネチャ不一致も
  // "function signature mismatch" に正規化するため、runner の
  // `wasm trap: uninitialized table element` も同じ
  // trap:indirect_call_type_mismatch に揃える（区別は生成コードの abort 文言の
  // 静的検査で固定する）。
  if combined.contains("wasm trap: indirect call type mismatch") ||
    combined.contains("wasm trap: uninitialized table element") {
    return {
      status: "trap",
      value: "trap:indirect_call_type_mismatch",
      host_calls,
    }
  }
  // Phase 6: float→整数の trunc は rt ヘルパが NaN・範囲外で abort する。
  // Node engine の "float unrepresentable in integer range" と同じ分類
  // （trap:integer_overflow）へ正規化し、runner とオラクルの語彙を一致させる。
  if combined.contains("wasm trap: i32.trunc_f32_s") ||
    combined.contains("wasm trap: i32.trunc_f32_u") ||
    combined.contains("wasm trap: i32.trunc_f64_s") ||
    combined.contains("wasm trap: i32.trunc_f64_u") ||
    combined.contains("wasm trap: i64.trunc_f32_s") ||
    combined.contains("wasm trap: i64.trunc_f32_u") ||
    combined.contains("wasm trap: i64.trunc_f64_s") ||
    combined.contains("wasm trap: i64.trunc_f64_u") {
    return { status: "trap", value: "trap:integer_overflow", host_calls, }
  }
  {
    status: "harness_error",
    value: "unclassified_exit_rc_\{code}",
    host_calls,
  }
}

///|
/// 複数 variant runner の出力を入力順の結果列へ正規化する。
/// `OK:` 行はその順で `ok` になり、非ゼロ終了なら trap/harness 分類を
/// 末尾へ 1 個追加する（trap 後の呼び出しは実行されない）。
fn oracle_classify_runner_multi(
  code : Int32,
  stdout : String,
  stderr : String,
) -> Array[OracleResult] {
  let out : Array[OracleResult] = []
  let lines = @common.split_lines(stdout)
  for line in lines {
    let t = @common.trim_ascii(line)
    if t.has_prefix("OK:") {
      out.push({
        status: "ok",
        value: t.unsafe_substring(start=3, end=t.length()),
        host_calls: 0,
      })
    }
  }
  if code != 0 || out.length() == 0 {
    out.push(oracle_classify_runner(code, stdout, stderr))
  }
  out
}
