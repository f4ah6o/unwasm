///|
/// Official `moonc` roundtrip verifier, independent multi-oracle cross-checker
/// (`engine` + `wasm5`), self-contained case replayer, and AST failure shrinker.

///|
const CASE_SCHEMA_VERSION : Int32 = 2

///|
const GENERATOR_VERSION : String = "typed-ast-v2"

///|
struct RoundtripConfig {
  suite : String
  targets : Array[String]
  modes : Array[String]
  oracles : Array[String]
  out_dir : String
  replay_path : String?
  inject_fault_shrink : Bool
  show_help : Bool
}

///|
#derive(Eq)
struct EvalResult {
  status : String // "ok", "trap", "build_error", "timeout", "harness_error", "unsupported"
  value : String // e.g. "i32:0x00000040" or "trap:divide_by_zero"
  host_calls : Int32
}

///|
#derive(Eq)
struct CompareOutcome {
  verdict : String // "pass", "mismatch", "unsupported", "skipped", "build_error", "timeout", "harness_error"
  diff_kind : String
}

///|
fn compare_results(
  expected : EvalResult,
  actual : EvalResult,
) -> CompareOutcome {
  if actual.status == "build_error" {
    return { verdict: "build_error", diff_kind: "build_error", }
  }
  if actual.status == "timeout" {
    return { verdict: "timeout", diff_kind: "timeout", }
  }
  if actual.status == "harness_error" {
    return { verdict: "harness_error", diff_kind: "harness_error", }
  }
  if actual.status == "unsupported" {
    return { verdict: "unsupported", diff_kind: "unsupported", }
  }
  if expected.status != actual.status {
    return { verdict: "mismatch", diff_kind: "status_mismatch", }
  }
  if expected.value != actual.value {
    let kind = if expected.status == "trap" {
      "trap_kind_mismatch"
    } else {
      "value_bit_mismatch"
    }
    return { verdict: "mismatch", diff_kind: kind, }
  }
  if expected.host_calls != actual.host_calls {
    return { verdict: "mismatch", diff_kind: "host_call_count_mismatch", }
  }
  { verdict: "pass", diff_kind: "none", }
}

///|
fn split_csv_strict(
  s : String,
  flag_name : String,
) -> Result[Array[String], String] {
  if @common.trim_ascii(s).length() == 0 {
    return Err("\{flag_name} must not be empty")
  }
  let out : Array[String] = []
  let mut cur = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s.get_char(i).unwrap()
    if ch == ',' {
      let item = @common.trim_ascii(cur.to_string())
      if item.length() == 0 {
        return Err("\{flag_name} contains empty entry")
      }
      out.push(item)
      cur = StringBuilder()
    } else {
      cur.write_char(ch)
    }
  }
  let last = @common.trim_ascii(cur.to_string())
  if last.length() == 0 {
    return Err("\{flag_name} contains empty trailing entry")
  }
  out.push(last)
  Ok(out)
}

///|
fn validate_unique_allowed(
  items : Array[String],
  allowed : Array[String],
  flag_name : String,
) -> Result[Array[String], String] {
  if items.length() == 0 {
    return Err("\{flag_name} must not be empty")
  }
  let seen : Map[String, Bool] = Map([])
  for item in items {
    let mut ok = false
    for a in allowed {
      if a == item {
        ok = true
        break
      }
    }
    if !ok {
      return Err("unknown value '\{item}' for \{flag_name}")
    }
    if seen.contains(item) {
      return Err("duplicate value '\{item}' for \{flag_name}")
    }
    seen[item] = true
  }
  Ok(items)
}

///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/roundtrip --target native -- [options]\n" +
    "Options:\n" +
    "  --suite <smoke|full>           Corpus suite (default: smoke)\n" +
    "  --targets <js,native,wasm>     Target backends (default: js,native,wasm)\n" +
    "  --modes <off,prior,recover>    Transpile modes (default: off,prior,recover)\n" +
    "  --oracle <engine,wasm5>        Reference oracles (default: engine)\n" +
    "  --out <dir>                    Output directory for reports\n" +
    "  --replay <case.json>           Replay a single saved case\n" +
    "  --inject-fault-shrink          Test-only conditional 1-bit fault to exercise shrinker\n" +
    "  -h, --help                     Show this help",
  )
}

///|
fn parse_args(args : Array[String]) -> Result[RoundtripConfig, String] {
  let mut suite = "smoke"
  let mut targets = ["js", "native", "wasm"]
  let mut modes = ["off", "prior", "recover"]
  let mut oracles = ["engine"]
  let mut out_dir = ""
  let mut replay_path : String? = None
  let mut inject_fault_shrink = false
  let mut show_help = false

  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      show_help = true
    } else if a == "--suite" {
      if i + 1 >= args.length() {
        return Err("--suite requires a value")
      }
      i += 1
      suite = args[i]
      if suite != "smoke" && suite != "full" {
        return Err("invalid --suite: \{suite}")
      }
    } else if a == "--targets" {
      if i + 1 >= args.length() {
        return Err("--targets requires a value")
      }
      i += 1
      let raw = match split_csv_strict(args[i], "--targets") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
      targets = match
        validate_unique_allowed(raw, ["js", "native", "wasm"], "--targets") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
    } else if a == "--modes" {
      if i + 1 >= args.length() {
        return Err("--modes requires a value")
      }
      i += 1
      let raw = match split_csv_strict(args[i], "--modes") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
      modes = match
        validate_unique_allowed(raw, ["off", "prior", "recover"], "--modes") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
    } else if a == "--oracle" {
      if i + 1 >= args.length() {
        return Err("--oracle requires a value")
      }
      i += 1
      let raw = match split_csv_strict(args[i], "--oracle") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
      oracles = match
        validate_unique_allowed(raw, ["engine", "wasm5"], "--oracle") {
        Ok(xs) => xs
        Err(e) => return Err(e)
      }
    } else if a == "--out" {
      if i + 1 >= args.length() {
        return Err("--out requires a value")
      }
      i += 1
      out_dir = args[i]
    } else if a == "--replay" {
      if i + 1 >= args.length() {
        return Err("--replay requires a value")
      }
      i += 1
      replay_path = Some(args[i])
    } else if a == "--inject-fault-shrink" {
      inject_fault_shrink = true
    } else {
      return Err("unknown option: \{a}")
    }
    i += 1
  }
  Ok({
    suite,
    targets,
    modes,
    oracles,
    out_dir,
    replay_path,
    inject_fault_shrink,
    show_help,
  })
}

///|
fn hex_i32(v : Int32) -> String {
  let u = v.reinterpret_as_uint()
  let hex = "0123456789abcdef"
  let sb = StringBuilder()
  sb.write_string("i32:0x")
  for shift = 28; shift >= 0; shift = shift - 4 {
    let nib = ((u >> shift) & 0xFU).reinterpret_as_int()
    sb.write_char(hex[nib].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn hex_i64(v : Int64) -> String {
  let u = v.reinterpret_as_uint64()
  let hex = "0123456789abcdef"
  let sb = StringBuilder()
  sb.write_string("i64:0x")
  for shift = 60; shift >= 0; shift = shift - 4 {
    let nib = ((u >> shift) & 0xFUL).to_int()
    sb.write_char(hex[nib].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn parse_hex_bits_i32(spec : String) -> Result[Int32, String] {
  if !spec.has_prefix("i32:0x") {
    return Err("expected i32:0x... got \{spec}")
  }
  let hex = spec.unsafe_substring(start=6, end=spec.length())
  if hex.length() == 0 || hex.length() > 8 {
    return Err("invalid i32 hex length: \{spec}")
  }
  let mut acc = 0U
  for i = 0; i < hex.length(); i = i + 1 {
    let ch = hex.get_char(i).unwrap()
    let d : UInt32 = if ch >= '0' && ch <= '9' {
      (ch.to_int() - '0'.to_int()).reinterpret_as_uint()
    } else if ch >= 'a' && ch <= 'f' {
      (ch.to_int() - 'a'.to_int() + 10).reinterpret_as_uint()
    } else if ch >= 'A' && ch <= 'F' {
      (ch.to_int() - 'A'.to_int() + 10).reinterpret_as_uint()
    } else {
      return Err("invalid hex char in \{spec}")
    }
    acc = (acc << 4) | d
  }
  Ok(acc.reinterpret_as_int())
}

///|
fn parse_hex_bits_i64(spec : String) -> Result[Int64, String] {
  if !spec.has_prefix("i64:0x") {
    return Err("expected i64:0x... got \{spec}")
  }
  let hex = spec.unsafe_substring(start=6, end=spec.length())
  if hex.length() == 0 || hex.length() > 16 {
    return Err("invalid i64 hex length: \{spec}")
  }
  let mut acc = 0UL
  for i = 0; i < hex.length(); i = i + 1 {
    let ch = hex.get_char(i).unwrap()
    let d : UInt64 = if ch >= '0' && ch <= '9' {
      (ch.to_int() - '0'.to_int()).to_uint64()
    } else if ch >= 'a' && ch <= 'f' {
      (ch.to_int() - 'a'.to_int() + 10).to_uint64()
    } else if ch >= 'A' && ch <= 'F' {
      (ch.to_int() - 'A'.to_int() + 10).to_uint64()
    } else {
      return Err("invalid hex char in \{spec}")
    }
    acc = (acc << 4) | d
  }
  Ok(acc.reinterpret_as_int64())
}

///|
fn default_i32_inputs() -> Array[Int32] {
  [
    0, 1, -1, 2147483647, -2147483648, 31, 32, 33, 63, 64, 65, 0x55555555, -0x55555556,
    255, 256, 65535,
  ]
}

///|
fn default_i64_inputs() -> Array[Int64] {
  [
    0L, 1L, -1L, 9223372036854775807L, -9223372036854775808L, 0x100000000L, 0xffffffffL,
    0x123456789abcdef0L, -0x123456789abcdef0L, 31L, 32L, 63L, 64L, 65L, 0x5555555555555555L,
    -0x5555555555555556L,
  ]
}

///|
fn transpile_for_mode(
  wasm_bytes : Bytes,
  out_dir : String,
  mode : String,
) -> Result[@w2m.TranspileStats, String] {
  try {
    let m = @w2m.decode(wasm_bytes)
    let cfg : @w2m.TranspileConfig = match mode {
      "off" =>
        {
          ..@w2m.TranspileConfig::default("rt/gen"),
          enable_opt: false,
          enable_recover: false,
        }
      "prior" =>
        {
          ..@w2m.TranspileConfig::default("rt/gen"),
          enable_opt: true,
          enable_recover: false,
        }
      "recover" =>
        {
          ..@w2m.TranspileConfig::default("rt/gen"),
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
    for f in out.files {
      let full_path = @common.path_join(out_dir, f.path)
      let dir = @common.path_dirname(full_path)
      let _ = @sys.mkdir_p(dir)
      if @sys.write_text(full_path, f.content) != 0 {
        return Err("failed to write \{full_path}")
      }
    }
    match out.data_bin {
      Some(db) => {
        let full_path = @common.path_join(out_dir, "data.bin")
        if @sys.write_file(full_path, db) != 0 {
          return Err("failed to write data.bin")
        }
      }
      None => ()
    }
    Ok(out.stats)
  } catch {
    e => Err("transpile error: \{e}")
  }
}

///|
/// Counts distinct decoded Wasm instruction sequences across all defined
/// functions in `wasm_bytes` (using `@w2m.decode`).
fn count_unique_wasm_seqs(wasm_bytes : Bytes) -> Int32 {
  let m = @w2m.decode(wasm_bytes) catch { _ => return 0 }
  let seen : Map[String, Bool] = Map([])
  for body in m.codes {
    let key = @debug.to_string(body.body)
    seen[key] = true
  }
  seen.length()
}

///|
fn classify_mbt_runtime(
  code : Int32,
  stdout : String,
  stderr : String,
  forbid_host_ping : Bool,
) -> EvalResult {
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
  if forbid_host_ping && host_calls > 0 {
    return {
      status: "harness_error",
      value: "side_effect_before_trap",
      host_calls,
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
  if combined.contains("wasm trap: unreachable") {
    return { status: "trap", value: "trap:unreachable", host_calls, }
  }
  if combined.contains("wasm trap: indirect call type mismatch") {
    return {
      status: "trap",
      value: "trap:indirect_call_type_mismatch",
      host_calls,
    }
  }
  {
    status: "harness_error",
    value: "unclassified_exit_rc_\{code}",
    host_calls,
  }
}

///|
fn build_single_case_runner_src(
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  ret_is_i64 : Bool,
  has_host_ping : Bool,
  flip_bit0 : Bool,
) -> Result[String, String] {
  let arg_exprs : Array[String] = []
  for spec in arg_specs {
    if spec.has_prefix("i32:0x") {
      match parse_hex_bits_i32(spec) {
        Ok(v) => arg_exprs.push("(\{v})")
        Err(e) => return Err(e)
      }
    } else if spec.has_prefix("i64:0x") {
      match parse_hex_bits_i64(spec) {
        Ok(v) => arg_exprs.push("(\{v}L)")
        Err(e) => return Err(e)
      }
    } else {
      return Err("unsupported arg spec in runner: \{spec}")
    }
  }
  let arg_csv = @common.join_strings(arg_exprs, ", ")
  let call_expr = "m.\{export_name}(\{arg_csv})"
  let fmt_expr = if ret_is_i64 {
    if flip_bit0 {
      "h64((\{call_expr}) ^ 1L)"
    } else {
      "h64(\{call_expr})"
    }
  } else if flip_bit0 {
    "h32((\{call_expr}) ^ 1)"
  } else {
    "h32(\{call_expr})"
  }
  let init_mod = if has_host_ping {
    "  let host : @rt.Host = {\n" +
    "    env_ping: fn(_rt) { println(\"HOST:ping\"); 1 },\n" +
    "  }\n" +
    "  let m = @boot.Module::new(host~)\n"
  } else {
    "  let m = @boot.Module::new()\n"
  }
  let src = "fn h32(v : Int) -> String {\n" +
    "  let u = v.reinterpret_as_uint()\n" +
    "  let hex = \"0123456789abcdef\"\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"i32:0x\")\n" +
    "  for shift = 28; shift >= 0; shift = shift - 4 {\n" +
    "    let nib = ((u >> shift) & 0xFU).reinterpret_as_int()\n" +
    "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
    "  }\n" +
    "  sb.to_string()\n" +
    "}\n" +
    "fn h64(v : Int64) -> String {\n" +
    "  let u = v.reinterpret_as_uint64()\n" +
    "  let hex = \"0123456789abcdef\"\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"i64:0x\")\n" +
    "  for shift = 60; shift >= 0; shift = shift - 4 {\n" +
    "    let nib = ((u >> shift) & 0xFUL).to_int()\n" +
    "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
    "  }\n" +
    "  sb.to_string()\n" +
    "}\n" +
    "fn main {\n" +
    init_mod +
    "  let vals : Array[String] = []\n" +
    "  for i = 0; i < \{calls}; i = i + 1 {\n" +
    "    vals.push(\{fmt_expr})\n" +
    "  }\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"OK:\")\n" +
    "  for i = 0; i < vals.length(); i = i + 1 {\n" +
    "    if i > 0 { sb.write_char(',') }\n" +
    "    sb.write_string(vals[i])\n" +
    "  }\n" +
    "  println(sb.to_string())\n" +
    "}\n"
  Ok(src)
}

///|
fn detect_export_returns_i64(
  wasm_bytes : Bytes,
  export_name : String,
) -> Result[Bool, String] {
  let m = @w2m.decode(wasm_bytes) catch {
    e => return Err("decode error: " + @debug.to_string(e))
  }
  let mut num_import_funcs = 0
  let import_type_indices : Array[Int32] = []
  for imp in m.imports {
    match imp.desc {
      Func(tidx) => {
        num_import_funcs += 1
        import_type_indices.push(tidx)
      }
      _ => ()
    }
  }
  for exp in m.exports {
    if exp.name == export_name && exp.kind == Func {
      let tidx = if exp.index < num_import_funcs {
        import_type_indices[exp.index]
      } else {
        m.func_type_indices[exp.index - num_import_funcs]
      }
      let ft = m.types[tidx]
      if ft.results.length() == 1 && ft.results[0] == I64 {
        return Ok(true)
      }
      return Ok(false)
    }
  }
  Err("export '\{export_name}' not found in wasm module")
}

///|
/// Unified single-case runner used by handwritten suite, `--replay`, and the
/// shrinker. Transpiles `wasm_bytes` for `mode`, release-builds and runs for
/// `target`, and returns `EvalResult`.
fn run_transpiled_single(
  wasm_bytes : Bytes,
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  has_host_ping : Bool,
  forbid_host_ping : Bool,
  mode : String,
  target : String,
  flip_bit0 : Bool,
  work_dir : String,
  moon_bin : String,
  moonrun_bin : String,
) -> EvalResult {
  let ret_is_i64 = match detect_export_returns_i64(wasm_bytes, export_name) {
    Ok(b) => b
    Err(e) => return { status: "harness_error", value: e, host_calls: 0, }
  }
  let gen_dir = @common.path_join(work_dir, "gen_\{mode}_\{target}")
  let _ = @sys.mkdir_p(gen_dir)
  match transpile_for_mode(wasm_bytes, gen_dir, mode) {
    Ok(_) => ()
    Err(e) => return { status: "build_error", value: e, host_calls: 0, }
  }
  let runner_dir = @common.path_join(gen_dir, "runner")
  let _ = @sys.mkdir_p(runner_dir)
  let pkg_txt = if has_host_ping {
    "import {\n  \"rt/gen/boot\",\n  \"rt/gen/rt\",\n}\npkgtype(kind: \"executable\")\n"
  } else {
    "import {\n  \"rt/gen/boot\",\n}\npkgtype(kind: \"executable\")\n"
  }
  if @sys.write_text(@common.path_join(runner_dir, "moon.pkg"), pkg_txt) != 0 {
    return {
      status: "harness_error",
      value: "write runner/moon.pkg failed",
      host_calls: 0,
    }
  }
  let runner_src = match
    build_single_case_runner_src(
      export_name, calls, arg_specs, ret_is_i64, has_host_ping, flip_bit0,
    ) {
    Ok(s) => s
    Err(e) => return { status: "harness_error", value: e, host_calls: 0, }
  }
  if @sys.write_text(@common.path_join(runner_dir, "main.mbt"), runner_src) != 0 {
    return {
      status: "harness_error",
      value: "write runner/main.mbt failed",
      host_calls: 0,
    }
  }
  let bres = @sys.run_cmd(
    [moon_bin, "build", "--target", target, "--release", "runner"],
    gen_dir,
  )
  if bres.code != 0 {
    return {
      status: "build_error",
      value: "build_rc_\{bres.code}",
      host_calls: 0,
    }
  }
  let rres = match target {
    "js" =>
      @sys.run_cmd(
        [
          "node",
          @common.path_join(gen_dir, "_build/js/release/build/runner/runner.js"),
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
    _ =>
      return {
        status: "unsupported",
        value: "target:\{target}",
        host_calls: 0,
      }
  }
  classify_mbt_runtime(rres.code, rres.stdout, rres.stderr, forbid_host_ping)
}

///|
/// Writes a versioned, self-contained `case.json` bundle (schema_version=2)
/// referencing its `.wasm` by relative path and SHA-256 digest.
fn build_case_json(
  case_id : String,
  suite : String,
  expr_source : String,
  wasm_rel_path : String,
  wasm_sha256 : String,
  export_name : String,
  calls : Int32,
  arg_specs : Array[String],
  has_host_ping : Bool,
  oracles : Array[String],
  modes : Array[String],
  targets : Array[String],
  expected : EvalResult,
) -> Json {
  Json::object({
    "schema_version": Json::number(CASE_SCHEMA_VERSION.to_double()),
    "case_id": Json::string(case_id),
    "suite": Json::string(suite),
    "generator_version": Json::string(GENERATOR_VERSION),
    "expr_source": Json::string(expr_source),
    "wasm_path": Json::string(wasm_rel_path),
    "wasm_sha256": Json::string(wasm_sha256),
    "export": Json::string(export_name),
    "calls": Json::number(calls.to_double()),
    "args": Json::array(arg_specs.map(fn(s) { Json::string(s) })),
    "has_host_ping": Json::boolean(has_host_ping),
    "oracles": Json::array(oracles.map(fn(s) { Json::string(s) })),
    "modes": Json::array(modes.map(fn(s) { Json::string(s) })),
    "targets": Json::array(targets.map(fn(s) { Json::string(s) })),
    "expected": Json::object({
      "status": Json::string(expected.status),
      "value": Json::string(expected.value),
      "host_calls": Json::number(expected.host_calls.to_double()),
    }),
  })
}

///|
struct ParsedCase {
  case_id : String
  wasm_rel_path : String
  wasm_sha256 : String
  export_name : String
  calls : Int32
  arg_specs : Array[String]
  has_host_ping : Bool
  oracles : Array[String]
  modes : Array[String]
  targets : Array[String]
  expected : EvalResult
}

///|
fn parse_string_array_field(
  obj : Map[String, Json],
  key : String,
) -> Result[Array[String], String] {
  match obj.get(key) {
    Some(Array(arr)) => {
      let out : Array[String] = []
      for item in arr {
        match item {
          String(s) => out.push(s)
          _ => return Err("field '\{key}' must contain strings")
        }
      }
      Ok(out)
    }
    _ => Err("missing or non-array field '\{key}'")
  }
}

///|
fn parse_case_json_strict(text : String) -> Result[ParsedCase, String] {
  let j = @json.parse(text) catch { e => return Err("invalid case JSON: \{e}") }
  let obj = match j {
    Object(m) => m
    _ => return Err("case JSON root must be an object")
  }
  let ver = match obj.get("schema_version") {
    Some(Number(n, ..)) => n.to_int()
    _ =>
      return Err(
        "missing or invalid schema_version (legacy schema unsupported)",
      )
  }
  if ver != CASE_SCHEMA_VERSION {
    return Err(
      "unsupported schema_version=\{ver} (expected \{CASE_SCHEMA_VERSION})",
    )
  }
  let case_id = match obj.get("case_id") {
    Some(String(s)) if s.length() > 0 => s
    _ => return Err("missing required field 'case_id'")
  }
  let wasm_rel_path = match obj.get("wasm_path") {
    Some(String(s)) if s.length() > 0 => s
    _ => return Err("missing required field 'wasm_path'")
  }
  let wasm_sha256 = match obj.get("wasm_sha256") {
    Some(String(s)) if s.length() == 64 => s
    _ => return Err("missing or invalid 64-hex field 'wasm_sha256'")
  }
  let export_name = match obj.get("export") {
    Some(String(s)) if s.length() > 0 => s
    _ => return Err("missing required field 'export'")
  }
  let calls = match obj.get("calls") {
    Some(Number(n, ..)) => n.to_int()
    _ => return Err("missing required field 'calls'")
  }
  if calls < 1 || calls > 16 {
    return Err("field 'calls' out of range [1, 16]: \{calls}")
  }
  let arg_specs = match parse_string_array_field(obj, "args") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let has_host_ping = match obj.get("has_host_ping") {
    Some(True) => true
    Some(False) => false
    _ => false
  }
  let raw_oracles = match parse_string_array_field(obj, "oracles") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let oracles = match
    validate_unique_allowed(raw_oracles, ["engine", "wasm5"], "oracles") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let raw_modes = match parse_string_array_field(obj, "modes") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let modes = match
    validate_unique_allowed(raw_modes, ["off", "prior", "recover"], "modes") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let raw_targets = match parse_string_array_field(obj, "targets") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let targets = match
    validate_unique_allowed(raw_targets, ["js", "native", "wasm"], "targets") {
    Ok(xs) => xs
    Err(e) => return Err(e)
  }
  let expected : EvalResult = match obj.get("expected") {
    Some(Object(eobj)) => {
      let st = match eobj.get("status") {
        Some(String(s)) if s == "ok" || s == "trap" => s
        _ => return Err("expected.status must be 'ok' or 'trap'")
      }
      let val = match eobj.get("value") {
        Some(String(s)) if s.length() > 0 => s
        _ => return Err("missing expected.value")
      }
      let hc = match eobj.get("host_calls") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      { status: st, value: val, host_calls: hc, }
    }
    _ => return Err("missing required object field 'expected'")
  }
  Ok({
    case_id,
    wasm_rel_path,
    wasm_sha256,
    export_name,
    calls,
    arg_specs,
    has_host_ping,
    oracles,
    modes,
    targets,
    expected,
  })
}

///|
/// Real replay implementation (Phase 2.1): parses and validates `case.json`,
/// verifies Wasm SHA-256, re-runs all requested reference oracles, compares
/// saved expected vs current oracle, transpiles/rebuilds/executes every
/// `(mode, target)`, writes measured `replay_result.json`, and exits non-zero
/// on ANY discrepancy.
fn execute_replay(
  replay_path : String,
  out_dir : String,
  work : String,
  moon_bin : String,
  moonrun_bin : String,
  inject_fault_shrink : Bool,
) -> Unit {
  if !@sys.is_file(replay_path) {
    let _ = @sys.remove_dir_all(work)
    @sys.die("replay file not found: \{replay_path}")
  }
  let text = @sys.read_text(replay_path)
  let pc = match parse_case_json_strict(text) {
    Ok(c) => c
    Err(e) => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("replay schema error: \{e}")
    }
  }
  let base_dir = @common.path_dirname(replay_path)
  let wasm_path = if pc.wasm_rel_path.has_prefix("/") {
    pc.wasm_rel_path
  } else {
    @common.path_join(base_dir, pc.wasm_rel_path)
  }
  if !@sys.is_file(wasm_path) {
    let _ = @sys.remove_dir_all(work)
    @sys.die("replay wasm input not found: \{wasm_path}")
  }
  let wasm_bytes = @sys.read_file(wasm_path)
  let actual_sha = sha256_hex(wasm_bytes)
  if actual_sha != pc.wasm_sha256 {
    let _ = @sys.remove_dir_all(work)
    @sys.die(
      "replay wasm SHA-256 mismatch: expected=\{pc.wasm_sha256} actual=\{actual_sha}",
    )
  }
  // Verify Wasm decodes cleanly before execution
  let _ = @w2m.decode(wasm_bytes) catch {
    e => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("replay wasm corrupt/decode error: " + @debug.to_string(e))
    }
  }

  let ostats = OracleStats::new()
  let (oracle_res, per_oracle) = match
    run_oracles_single(
      pc.oracles,
      wasm_path,
      pc.export_name,
      pc.calls,
      pc.arg_specs,
      pc.has_host_ping,
      work,
      ostats,
    ) {
    Ok(pair) => pair
    Err(e) => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("replay oracle execution failed: \{e}")
    }
  }
  let current_expected : EvalResult = {
    status: oracle_res.status,
    value: oracle_res.value,
    host_calls: oracle_res.host_calls,
  }
  let saved_vs_oracle = compare_results(pc.expected, current_expected)

  let cell_reports : Array[Json] = []
  let mut pass_cells = 0
  let mut fail_cells = 0
  for mode in pc.modes {
    for target in pc.targets {
      let actual = run_transpiled_single(
        wasm_bytes,
        pc.export_name,
        pc.calls,
        pc.arg_specs,
        pc.has_host_ping,
        false,
        mode,
        target,
        inject_fault_shrink,
        work,
        moon_bin,
        moonrun_bin,
      )
      let cmp = compare_results(current_expected, actual)
      if cmp.verdict == "pass" {
        pass_cells += 1
      } else {
        fail_cells += 1
      }
      cell_reports.push(
        Json::object({
          "mode": Json::string(mode),
          "target": Json::string(target),
          "verdict": Json::string(cmp.verdict),
          "diff_kind": Json::string(cmp.diff_kind),
          "actual_status": Json::string(actual.status),
          "actual_value": Json::string(actual.value),
          "actual_host_calls": Json::number(actual.host_calls.to_double()),
        }),
      )
    }
  }

  let oracle_map_json : Map[String, Json] = Map([])
  per_oracle.each(fn(k, v) {
    oracle_map_json[k] = Json::object({
      "status": Json::string(v.status),
      "value": Json::string(v.value),
      "host_calls": Json::number(v.host_calls.to_double()),
    })
  })
  let overall_ok = saved_vs_oracle.verdict == "pass" &&
    fail_cells == 0 &&
    pass_cells == pc.modes.length() * pc.targets.length()
  let report = Json::object({
    "schema_version": Json::number(CASE_SCHEMA_VERSION.to_double()),
    "case_id": Json::string(pc.case_id),
    "wasm_sha256": Json::string(actual_sha),
    "saved_expected": Json::object({
      "status": Json::string(pc.expected.status),
      "value": Json::string(pc.expected.value),
      "host_calls": Json::number(pc.expected.host_calls.to_double()),
    }),
    "current_oracle": Json::object({
      "status": Json::string(current_expected.status),
      "value": Json::string(current_expected.value),
      "host_calls": Json::number(current_expected.host_calls.to_double()),
    }),
    "per_oracle": Json::object(oracle_map_json),
    "saved_vs_oracle_verdict": Json::string(saved_vs_oracle.verdict),
    "saved_vs_oracle_diff_kind": Json::string(saved_vs_oracle.diff_kind),
    "cells": Json::array(cell_reports),
    "pass_cells": Json::number(pass_cells.to_double()),
    "fail_cells": Json::number(fail_cells.to_double()),
    "verdict": Json::string(if overall_ok { "pass" } else { "fail" }),
  })
  let report_str = report.stringify() + "\n"
  let out_path = @common.path_join(out_dir, "replay_result.json")
  if @sys.write_text(out_path, report_str) != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write \{out_path}")
  }
  // Re-parse written JSON to guarantee structural validity
  let _ = @json.parse(@sys.read_text(out_path)) catch {
    e => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("replay_result.json self-verification failed: \{e}")
    }
  }
  let _ = @sys.remove_dir_all(work)
  if saved_vs_oracle.verdict != "pass" {
    println(
      "FAIL replay \{pc.case_id}: saved expected (\{pc.expected.status}:\{pc.expected.value}) != current oracle (\{current_expected.status}:\{current_expected.value}) [\{saved_vs_oracle.diff_kind}]",
    )
    @sys.die("replay failed: expected_oracle_mismatch")
  }
  if !overall_ok {
    println(
      "FAIL replay \{pc.case_id}: pass_cells=\{pass_cells} fail_cells=\{fail_cells}",
    )
    @sys.die("replay failed: transpiled_mismatch")
  }
  println(
    "PASS replay \{pc.case_id}: oracles=\{pc.oracles.length()} cells=\{pass_cells}/\{pc.modes.length() * pc.targets.length()}",
  )
}

///|
/// Compiles a single `ExprI64` function via `moonc` into a standalone Core Wasm
/// module (used by the failure shrinker to validate and re-execute candidates).
fn compile_single_expr_to_wasm(
  expr_mbt : String,
  work_dir : String,
  moon_bin : String,
) -> Result[Bytes, String] {
  let _ = @sys.mkdir_p(work_dir)
  let _ = @sys.write_text(
    @common.path_join(work_dir, "moon.mod"),
    "name = \"shrink/cand\"\nversion = \"0.1.0\"\n",
  )
  let _ = @sys.write_text(
    @common.path_join(work_dir, "moon.pkg"),
    "options(\n  link: {\n    \"wasm\": {\n      \"exports\": [\"f:f\"],\n    },\n  },\n)\n",
  )
  let _ = @sys.write_text(
    @common.path_join(work_dir, "lib.mbt"),
    "///|\npub fn f(x : Int64, y : Int) -> Int64 { \{expr_mbt} }\n",
  )
  let bres = @sys.run_cmd(
    [moon_bin, "build", "--target", "wasm", "--release"],
    work_dir,
  )
  if bres.code != 0 {
    return Err("moonc build failed rc=\{bres.code}")
  }
  let wp = @common.path_join(work_dir, "_build/wasm/release/build/cand.wasm")
  if !@sys.is_file(wp) {
    return Err("wasm artifact missing")
  }
  let bytes = @sys.read_file(wp)
  let _ = @w2m.decode(bytes) catch {
    e => return Err("decode failed: " + @debug.to_string(e))
  }
  Ok(bytes)
}

///|
/// Runs the AST failure shrinker on a failing `GeneratedExpr`, accepting a
/// smaller candidate ONLY when it compiles cleanly, passes oracle execution,
/// and reproduces the EXACT same `(mode, target, diff_kind)` mismatch.
fn shrink_failing_expr(
  orig : GeneratedExpr,
  arg_specs : Array[String],
  oracles : Array[String],
  mode : String,
  target : String,
  expected_diff_kind : String,
  inject_fault_shrink : Bool,
  out_dir : String,
  work : String,
  moon_bin : String,
  moonrun_bin : String,
  ostats : OracleStats,
) -> Unit {
  let shrink_root = @common.path_join(out_dir, "shrink_" + orig.name)
  let orig_dir = @common.path_join(shrink_root, "original")
  let min_dir = @common.path_join(shrink_root, "minimized")
  let _ = @sys.mkdir_p(orig_dir)
  let _ = @sys.mkdir_p(min_dir)

  let orig_wasm = match
    compile_single_expr_to_wasm(
      orig.mbt_body,
      @common.path_join(work, "shrink_orig_build"),
      moon_bin,
    ) {
    Ok(b) => b
    Err(e) => {
      println("shrink skipped: failed to compile original expr: \{e}")
      return
    }
  }
  let orig_wasm_path = @common.path_join(orig_dir, "input.wasm")
  let _ = @sys.write_file(orig_wasm_path, orig_wasm)
  let (orig_oracle, _) = match
    run_oracles_single(
      oracles, orig_wasm_path, "f", 1, arg_specs, false, work, ostats,
    ) {
    Ok(p) => p
    Err(_) => return
  }
  let orig_exp : EvalResult = {
    status: orig_oracle.status,
    value: orig_oracle.value,
    host_calls: orig_oracle.host_calls,
  }
  let orig_case_json = build_case_json(
    orig.name + "_original",
    "shrink",
    orig.mbt_body,
    "input.wasm",
    sha256_hex(orig_wasm),
    "f",
    1,
    arg_specs,
    false,
    oracles,
    [mode],
    [target],
    orig_exp,
  )
  let _ = @sys.write_text(
    @common.path_join(orig_dir, "case.json"),
    orig_case_json.stringify() + "\n",
  )

  let mut current = orig.expr
  let mut current_wasm = orig_wasm
  let mut current_exp = orig_exp
  let mut trials = 0
  let mut improved = true
  while improved {
    improved = false
    let cands = current.shrink_candidates()
    for cand in cands {
      trials += 1
      let cand_work = @common.path_join(work, "shrink_t_\{trials}")
      let _ = @sys.mkdir_p(cand_work)
      let cand_wasm = match
        compile_single_expr_to_wasm(
          cand.render(),
          @common.path_join(cand_work, "build"),
          moon_bin,
        ) {
        Ok(b) => b
        Err(_) => continue
      }
      let cand_wasm_path = @common.path_join(cand_work, "cand.wasm")
      let _ = @sys.write_file(cand_wasm_path, cand_wasm)
      let (cand_oracle, _) = match
        run_oracles_single(
          oracles, cand_wasm_path, "f", 1, arg_specs, false, cand_work, ostats,
        ) {
        Ok(p) => p
        Err(_) => continue
      }
      let cand_exp : EvalResult = {
        status: cand_oracle.status,
        value: cand_oracle.value,
        host_calls: cand_oracle.host_calls,
      }
      // Conditional 1-bit fault fires ONLY if cand still contains `lnot`
      let flip = inject_fault_shrink && cand.contains_lnot()
      let cand_act = run_transpiled_single(
        cand_wasm, "f", 1, arg_specs, false, false, mode, target, flip, cand_work,
        moon_bin, moonrun_bin,
      )
      let cmp = compare_results(cand_exp, cand_act)
      if cmp.verdict == "mismatch" && cmp.diff_kind == expected_diff_kind {
        current = cand
        current_wasm = cand_wasm
        current_exp = cand_exp
        improved = true
        break
      }
    }
  }

  let min_wasm_path = @common.path_join(min_dir, "input.wasm")
  let _ = @sys.write_file(min_wasm_path, current_wasm)
  let min_case_json = build_case_json(
    orig.name + "_minimized",
    "shrink",
    current.render(),
    "input.wasm",
    sha256_hex(current_wasm),
    "f",
    1,
    arg_specs,
    false,
    oracles,
    [mode],
    [target],
    current_exp,
  )
  let _ = @sys.write_text(
    @common.path_join(min_dir, "case.json"),
    min_case_json.stringify() + "\n",
  )
  let report = Json::object({
    "case_id": Json::string(orig.name),
    "mode": Json::string(mode),
    "target": Json::string(target),
    "diff_kind": Json::string(expected_diff_kind),
    "original_nodes": Json::number(orig.nodes.to_double()),
    "minimized_nodes": Json::number(current.nodes().to_double()),
    "original_expr": Json::string(orig.mbt_body),
    "minimized_expr": Json::string(current.render()),
    "trials": Json::number(trials.to_double()),
  })
  let _ = @sys.write_text(
    @common.path_join(shrink_root, "shrink_report.json"),
    report.stringify() + "\n",
  )
  println(
    "SHRUNK \{orig.name}: nodes \{orig.nodes} -> \{current.nodes()} (trials=\{trials}) expr=\{current.render()}",
  )
}

///|
fn gen_moonc_corpus_src(
  exprs : Array[GeneratedExpr],
) -> (String, String, Array[String]) {
  let funcs : Array[String] = [
    "i64_clz_wrap", "i64_ctz_wrap", "i64_popcnt_wrap", "i32_ext_wrap_s", "i32_ext_wrap_u",
    "i32_bitnot", "i64_bitnot", "i64_shl_i32", "i64_shr_s_i32", "i64_shr_u_i32",
    "i64_wrap_ext_u", "if_val_i32",
  ]
  let sb = StringBuilder()
  sb.write_string(
    "///|\npub fn i64_clz_wrap(x : Int64) -> Int { x.clz() }\n" +
    "///|\npub fn i64_ctz_wrap(x : Int64) -> Int { x.ctz() }\n" +
    "///|\npub fn i64_popcnt_wrap(x : Int64) -> Int { x.popcnt() }\n" +
    "///|\npub fn i32_ext_wrap_s(x : Int) -> Int { x.to_int64().to_int() }\n" +
    "///|\npub fn i32_ext_wrap_u(x : UInt) -> UInt { x.to_uint64().to_uint() }\n" +
    "///|\npub fn i32_bitnot(x : Int) -> Int { x.lnot() }\n" +
    "///|\npub fn i64_bitnot(x : Int64) -> Int64 { x.lnot() }\n" +
    "///|\npub fn i64_shl_i32(x : Int64, s : Int) -> Int64 { x << s }\n" +
    "///|\npub fn i64_shr_s_i32(x : Int64, s : Int) -> Int64 { x >> s }\n" +
    "///|\npub fn i64_shr_u_i32(x : UInt64, s : Int) -> UInt64 { x >> s }\n" +
    "///|\npub fn i64_wrap_ext_u(x : Int64) -> Int64 { x.to_int().reinterpret_as_uint().to_uint64().reinterpret_as_int64() }\n" +
    "///|\npub fn if_val_i32(c : Int, a : Int, b : Int) -> Int { if c != 0 { a + 1 } else { b * 3 } }\n",
  )
  for e in exprs {
    funcs.push(e.name)
    sb.write_string(
      "///|\npub fn \{e.name}(x : Int64, y : Int) -> Int64 { \{e.mbt_body} }\n",
    )
  }
  let pkg = StringBuilder()
  pkg.write_string(
    "options(\n  link: {\n    \"wasm\": {\n      \"exports\": [\n",
  )
  for f in funcs {
    pkg.write_string("        \"\{f}:\{f}\",\n")
  }
  pkg.write_string("      ],\n    },\n  },\n)\n")
  (pkg.to_string(), sb.to_string(), funcs)
}

///|
struct BatchSpecItem {
  case_id : String
  export_name : String
  arg_specs : Array[String]
  expr_idx : Int32? // Some(idx) into `exprs` if generated expression
}

///|
fn build_batch_spec(exprs : Array[GeneratedExpr]) -> Array[BatchSpecItem] {
  let i32s = default_i32_inputs()
  let i64s = default_i64_inputs()
  let items : Array[BatchSpecItem] = []
  for i = 0; i < i64s.length(); i = i + 1 {
    let hx = hex_i64(i64s[i])
    items.push({
      case_id: "i64_clz_wrap_\{i}",
      export_name: "i64_clz_wrap",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_ctz_wrap_\{i}",
      export_name: "i64_ctz_wrap",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_popcnt_wrap_\{i}",
      export_name: "i64_popcnt_wrap",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_bitnot_\{i}",
      export_name: "i64_bitnot",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_wrap_ext_u_\{i}",
      export_name: "i64_wrap_ext_u",
      arg_specs: [hx],
      expr_idx: None,
    })
  }
  for i = 0; i < i32s.length(); i = i + 1 {
    let x = i32s[i]
    let hx = hex_i32(x)
    items.push({
      case_id: "i32_ext_wrap_s_\{i}",
      export_name: "i32_ext_wrap_s",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i32_ext_wrap_u_\{i}",
      export_name: "i32_ext_wrap_u",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "i32_bitnot_\{i}",
      export_name: "i32_bitnot",
      arg_specs: [hx],
      expr_idx: None,
    })
    items.push({
      case_id: "if_val_i32_\{i}",
      export_name: "if_val_i32",
      arg_specs: [hx, hex_i32(x + 7), hex_i32(x - 3)],
      expr_idx: None,
    })
  }
  for i = 0; i < i64s.length(); i = i + 1 {
    let hx = hex_i64(i64s[i])
    let hs = hex_i32(i32s[i])
    items.push({
      case_id: "i64_shl_i32_\{i}",
      export_name: "i64_shl_i32",
      arg_specs: [hx, hs],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_shr_s_i32_\{i}",
      export_name: "i64_shr_s_i32",
      arg_specs: [hx, hs],
      expr_idx: None,
    })
    items.push({
      case_id: "i64_shr_u_i32_\{i}",
      export_name: "i64_shr_u_i32",
      arg_specs: [hx, hs],
      expr_idx: None,
    })
  }
  for ei = 0; ei < exprs.length(); ei = ei + 1 {
    let e = exprs[ei]
    for i = 0; i < i64s.length(); i = i + 1 {
      items.push({
        case_id: "\{e.name}_\{i}",
        export_name: e.name,
        arg_specs: [hex_i64(i64s[i]), hex_i32(i32s[i])],
        expr_idx: Some(ei),
      })
    }
  }
  items
}

///|
fn build_mbt_batch_runner_src(
  exprs : Array[GeneratedExpr],
  inject_fault_shrink : Bool,
) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "fn h32(v : Int) -> String {\n" +
    "  let u = v.reinterpret_as_uint()\n" +
    "  let hex = \"0123456789abcdef\"\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"i32:0x\")\n" +
    "  for shift = 28; shift >= 0; shift = shift - 4 {\n" +
    "    let nib = ((u >> shift) & 0xFU).reinterpret_as_int()\n" +
    "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
    "  }\n" +
    "  sb.to_string()\n" +
    "}\n" +
    "fn h64(v : Int64) -> String {\n" +
    "  let u = v.reinterpret_as_uint64()\n" +
    "  let hex = \"0123456789abcdef\"\n" +
    "  let sb = StringBuilder()\n" +
    "  sb.write_string(\"i64:0x\")\n" +
    "  for shift = 60; shift >= 0; shift = shift - 4 {\n" +
    "    let nib = ((u >> shift) & 0xFUL).to_int()\n" +
    "    sb.write_char(hex[nib].to_int().unsafe_to_char())\n" +
    "  }\n" +
    "  sb.to_string()\n" +
    "}\n" +
    "fn main {\n" +
    "  let m = @boot.Module::new()\n" +
    "  let i32s : Array[Int] = [0, 1, -1, 2147483647, -2147483648, 31, 32, 33, 63, 64, 65, 0x55555555, -0x55555556, 255, 256, 65535]\n" +
    "  let i64s : Array[Int64] = [0L, 1L, -1L, 9223372036854775807L, -9223372036854775808L, 0x100000000L, 0xffffffffL, 0x123456789abcdef0L, -0x123456789abcdef0L, 31L, 32L, 63L, 64L, 65L, 0x5555555555555555L, -0x5555555555555556L]\n" +
    "  for x in i64s {\n" +
    "    println(h32(m.i64_clz_wrap(x)))\n" +
    "    println(h32(m.i64_ctz_wrap(x)))\n" +
    "    println(h32(m.i64_popcnt_wrap(x)))\n" +
    "    println(h64(m.i64_bitnot(x)))\n" +
    "    println(h64(m.i64_wrap_ext_u(x)))\n" +
    "  }\n" +
    "  for x in i32s {\n" +
    "    println(h32(m.i32_ext_wrap_s(x)))\n" +
    "    println(h32(m.i32_ext_wrap_u(x)))\n" +
    "    println(h32(m.i32_bitnot(x)))\n" +
    "    println(h32(m.if_val_i32(x, x + 7, x - 3)))\n" +
    "  }\n" +
    "  for i = 0; i < i64s.length(); i = i + 1 {\n" +
    "    let x = i64s[i]\n" +
    "    let s = i32s[i]\n" +
    "    println(h64(m.i64_shl_i32(x, s)))\n" +
    "    println(h64(m.i64_shr_s_i32(x, s)))\n" +
    "    println(h64(m.i64_shr_u_i32(x, s)))\n" +
    "  }\n",
  )
  for ei = 0; ei < exprs.length(); ei = ei + 1 {
    let e = exprs[ei]
    let flip = inject_fault_shrink && ei == 0 && e.expr.contains_lnot()
    let call_str = if flip {
      "m.\{e.name}(x, s) ^ 1L"
    } else {
      "m.\{e.name}(x, s)"
    }
    sb.write_string(
      "  for i = 0; i < i64s.length(); i = i + 1 {\n" +
      "    let x = i64s[i]\n" +
      "    let s = i32s[i]\n" +
      "    println(h64(\{call_str}))\n" +
      "  }\n",
    )
  }
  sb.write_string("}\n")
  sb.to_string()
}

///|
fn main {
  let cfg = match parse_args(@env.args()) {
    Ok(c) => c
    Err(msg) => {
      println("error: \{msg}")
      print_usage()
      @sys.die("invalid arguments")
    }
  }
  if cfg.show_help {
    print_usage()
    return
  }

  let work = @sys.mkdtemp("w2m_roundtrip_")
  let out_dir = if cfg.out_dir.length() > 0 {
    cfg.out_dir
  } else {
    @common.path_join(work, "out")
  }
  let _ = @sys.mkdir_p(out_dir)
  let moon_bin = @common.path_join(@sys.moon_home(), "bin/moon")
  let moonrun_bin = @common.path_join(@sys.moon_home(), "bin/moonrun")

  // Real replay mode
  match cfg.replay_path {
    Some(rp) => {
      execute_replay(
        rp,
        out_dir,
        work,
        moon_bin,
        moonrun_bin,
        cfg.inject_fault_shrink,
      )
      return
    }
    None => ()
  }

  let inputs_dir = @common.path_join(out_dir, "inputs")
  let _ = @sys.mkdir_p(inputs_dir)
  let ostats = OracleStats::new()

  // 1. Generate deterministic typed expression corpus + build real moonc Wasm
  let expr_count = if cfg.suite == "full" { 128 } else { 16 }
  let exprs = generate_typed_corpus(expr_count)
  let shape_set : Map[String, Bool] = Map([])
  for e in exprs {
    shape_set[e.op_shape] = true
    let _ = e.canonical
  }
  let probe_dir = @common.path_join(work, "probe")
  let _ = @sys.mkdir_p(probe_dir)
  let _ = @sys.write_text(
    @common.path_join(probe_dir, "moon.mod"),
    "name = \"probe/rt\"\nversion = \"0.1.0\"\n",
  )
  let (pkg_txt, src_txt, _) = gen_moonc_corpus_src(exprs)
  let _ = @sys.write_text(@common.path_join(probe_dir, "moon.pkg"), pkg_txt)
  let _ = @sys.write_text(@common.path_join(probe_dir, "lib.mbt"), src_txt)

  let bres = @sys.run_cmd(
    [moon_bin, "build", "--target", "wasm", "--release"],
    probe_dir,
  )
  if bres.code != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die(
      "failed to build moonc probe wasm (rc=\{bres.code}): \{bres.stdout}\n\{bres.stderr}",
    )
  }
  let probe_wasm_path = @common.path_join(
    probe_dir, "_build/wasm/release/build/rt.wasm",
  )
  if !@sys.is_file(probe_wasm_path) {
    let _ = @sys.remove_dir_all(work)
    @sys.die("moonc wasm artifact not found at \{probe_wasm_path}")
  }
  let wasm_bytes = @sys.read_file(probe_wasm_path)
  let probe_sha = sha256_hex(wasm_bytes)
  let saved_probe_wasm = @common.path_join(inputs_dir, "moonc_probe.wasm")
  if @sys.write_file(saved_probe_wasm, wasm_bytes) != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to save moonc_probe.wasm")
  }
  let unique_wasm_seqs = count_unique_wasm_seqs(wasm_bytes)
  println(
    "Built moonc probe wasm (\{wasm_bytes.length()} bytes, sha256=\{probe_sha}, unique_exprs=\{exprs.length()}, unique_shapes=\{shape_set.length()}, unique_wasm_seqs=\{unique_wasm_seqs}), oracles=\{cfg.oracles.length()}",
  )

  // 2. Run ALL requested oracles on the moonc batch corpus
  let batch_items = build_batch_spec(exprs)
  let spec_json_arr : Array[Json] = []
  for it in batch_items {
    spec_json_arr.push(
      Json::object({
        "export": Json::string(it.export_name),
        "args": Json::array(it.arg_specs.map(fn(s) { Json::string(s) })),
      }),
    )
  }
  let spec_path = @common.path_join(work, "batch_spec.json")
  let _ = @sys.write_text(spec_path, Json::array(spec_json_arr).stringify())

  let mut primary_batch : Array[OracleResult]? = None
  for o in cfg.oracles {
    let b_res = match o {
      "engine" => {
        ostats.engine_calls += batch_items.length()
        run_node_engine_batch(saved_probe_wasm, spec_path, work)
      }
      "wasm5" => {
        ostats.wasm5_calls += batch_items.length()
        run_wasm5_batch(saved_probe_wasm, spec_path, work)
      }
      _ => Err("unknown oracle: \{o}")
    }
    match b_res {
      Err(e) => {
        let _ = @sys.remove_dir_all(work)
        @sys.die("oracle \{o} failed on moonc corpus: \{e}")
      }
      Ok(arr) => {
        if arr.length() != batch_items.length() {
          let _ = @sys.remove_dir_all(work)
          @sys.die(
            "oracle \{o} returned \{arr.length()} items, expected \{batch_items.length()}",
          )
        }
        match primary_batch {
          None => primary_batch = Some(arr)
          Some(prev) =>
            for idx = 0; idx < arr.length(); idx = idx + 1 {
              if prev[idx] != arr[idx] {
                ostats.disagreements += 1
                let _ = @sys.remove_dir_all(work)
                @sys.die(
                  "oracle_disagreement on \{batch_items[idx].case_id}: primary=(\{prev[idx].status}:\{prev[idx].value}) vs \{o}=(\{arr[idx].status}:\{arr[idx].value})",
                )
              }
            }
        }
      }
    }
  }
  let expected_batch = primary_batch.unwrap()

  // Save a self-contained sample_case.json in out_dir (references inputs/moonc_probe.wasm)
  let sample_item = batch_items[0]
  let sample_exp : EvalResult = {
    status: expected_batch[0].status,
    value: expected_batch[0].value,
    host_calls: expected_batch[0].host_calls,
  }
  let sample_json = build_case_json(
    sample_item.case_id,
    cfg.suite,
    "i64_clz_wrap(x)",
    "inputs/moonc_probe.wasm",
    probe_sha,
    sample_item.export_name,
    1,
    sample_item.arg_specs,
    false,
    cfg.oracles,
    cfg.modes,
    cfg.targets,
    sample_exp,
  )
  if @sys.write_text(
      @common.path_join(out_dir, "sample_case.json"),
      sample_json.stringify() + "\n",
    ) !=
    0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write sample_case.json")
  }

  // 3. Transpile, build, run, and compare moonc batch corpus
  let cases_sb = StringBuilder()
  let mut total_pass = 0
  let mut total_mismatch = 0
  let mut total_build_err = 0
  let mut total_timeout = 0
  let mut total_harness_err = 0
  let mut total_unsupported = 0
  let mut total_skipped = 0
  let mut r01_count = 0
  let mut r02_count = 0
  let mut r03_count = 0
  let mut r04_count = 0
  let mut r05_count = 0
  let mut rif_count = 0
  let mut rec_candidates = 0
  let mut rec_rejected = 0
  let mut shrunk_once = false

  for mode in cfg.modes {
    let gen_dir = @common.path_join(work, "gen_" + mode)
    let _ = @sys.mkdir_p(gen_dir)
    let stats = match transpile_for_mode(wasm_bytes, gen_dir, mode) {
      Ok(st) => st
      Err(err) => {
        for target in cfg.targets {
          for idx = 0; idx < batch_items.length(); idx = idx + 1 {
            total_build_err += 1
            cases_sb.write_string(
              Json::object({
                "case_id": Json::string(batch_items[idx].case_id),
                "mode": Json::string(mode),
                "target": Json::string(target),
                "verdict": Json::string("build_error"),
                "diff_kind": Json::string("transpile_error"),
                "detail": Json::string(err),
              }).stringify() +
              "\n",
            )
          }
        }
        continue
      }
    }
    if mode == "recover" {
      r01_count = stats.opt_recover_r01_applied
      r02_count = stats.opt_recover_r02_applied
      r03_count = stats.opt_recover_r03_applied
      r04_count = stats.opt_recover_r04_applied
      r05_count = stats.opt_recover_r05_applied
      rif_count = stats.opt_recover_if_expr_applied
      rec_candidates = stats.opt_recover_candidates
      rec_rejected = stats.opt_recover_rejected
    }

    let runner_dir = @common.path_join(gen_dir, "runner")
    let _ = @sys.mkdir_p(runner_dir)
    let _ = @sys.write_text(
      @common.path_join(runner_dir, "moon.pkg"),
      "import {\n  \"rt/gen/boot\",\n}\npkgtype(kind: \"executable\")\n",
    )
    let _ = @sys.write_text(
      @common.path_join(runner_dir, "main.mbt"),
      build_mbt_batch_runner_src(exprs, cfg.inject_fault_shrink),
    )

    for target in cfg.targets {
      let tres = @sys.run_cmd(
        [moon_bin, "build", "--target", target, "--release", "runner"],
        gen_dir,
      )
      if tres.code != 0 {
        for idx = 0; idx < batch_items.length(); idx = idx + 1 {
          total_build_err += 1
          cases_sb.write_string(
            Json::object({
              "case_id": Json::string(batch_items[idx].case_id),
              "mode": Json::string(mode),
              "target": Json::string(target),
              "verdict": Json::string("build_error"),
              "diff_kind": Json::string("build_error"),
            }).stringify() +
            "\n",
          )
        }
        println("FAIL build mode=\{mode} target=\{target}: rc=\{tres.code}")
        continue
      }
      let run_res = match target {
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
        _ => { code: 1, stdout: "", stderr: "unsupported target \{target}", }
      }
      if run_res.code != 0 {
        for idx = 0; idx < batch_items.length(); idx = idx + 1 {
          total_harness_err += 1
          cases_sb.write_string(
            Json::object({
              "case_id": Json::string(batch_items[idx].case_id),
              "mode": Json::string(mode),
              "target": Json::string(target),
              "verdict": Json::string("harness_error"),
              "diff_kind": Json::string("run_rc_\{run_res.code}"),
            }).stringify() +
            "\n",
          )
        }
        println("FAIL run mode=\{mode} target=\{target}: rc=\{run_res.code}")
        continue
      }
      let actual_lines = @common.split_lines(@common.trim_ascii(run_res.stdout))
      let n = batch_items.length()
      if actual_lines.length() != n {
        for idx = 0; idx < n; idx = idx + 1 {
          total_harness_err += 1
          cases_sb.write_string(
            Json::object({
              "case_id": Json::string(batch_items[idx].case_id),
              "mode": Json::string(mode),
              "target": Json::string(target),
              "verdict": Json::string("harness_error"),
              "diff_kind": Json::string("line_count_mismatch"),
            }).stringify() +
            "\n",
          )
        }
        println(
          "FAIL line count mode=\{mode} target=\{target}: expected=\{n} actual=\{actual_lines.length()}",
        )
        continue
      }
      let mut cell_pass = 0
      let mut cell_mismatch = 0
      for idx = 0; idx < n; idx = idx + 1 {
        let exp_o = expected_batch[idx]
        let exp : EvalResult = {
          status: exp_o.status,
          value: exp_o.value,
          host_calls: exp_o.host_calls,
        }
        let act : EvalResult = {
          status: "ok",
          value: actual_lines[idx],
          host_calls: 0,
        }
        let cmp = compare_results(exp, act)
        if cmp.verdict == "pass" {
          cell_pass += 1
          total_pass += 1
        } else {
          cell_mismatch += 1
          total_mismatch += 1
          if !shrunk_once {
            match batch_items[idx].expr_idx {
              Some(ei) => {
                shrunk_once = true
                shrink_failing_expr(
                  exprs[ei],
                  batch_items[idx].arg_specs,
                  cfg.oracles,
                  mode,
                  target,
                  cmp.diff_kind,
                  cfg.inject_fault_shrink,
                  out_dir,
                  work,
                  moon_bin,
                  moonrun_bin,
                  ostats,
                )
              }
              None => ()
            }
          }
        }
        cases_sb.write_string(
          Json::object({
            "case_id": Json::string(batch_items[idx].case_id),
            "mode": Json::string(mode),
            "target": Json::string(target),
            "verdict": Json::string(cmp.verdict),
            "diff_kind": Json::string(cmp.diff_kind),
            "expected": Json::string(exp.value),
            "actual": Json::string(act.value),
          }).stringify() +
          "\n",
        )
      }
      let cell_tag = if cell_mismatch == 0 && cell_pass == n {
        "PASS"
      } else {
        "FAIL"
      }
      println(
        "\{cell_tag} cell mode=\{mode} target=\{target}: pass=\{cell_pass}/\{n} mismatch=\{cell_mismatch}",
      )
    }
  }

  // 4. Independent handwritten control/state/trap suite (both engine & wasm5)
  let hw_cases = build_handwritten_suite()
  for hc in hw_cases {
    let hw_wasm_path = @common.path_join(inputs_dir, hc.name + ".wasm")
    let _ = @sys.write_file(hw_wasm_path, hc.wasm_bytes)
    let hw_work = @common.path_join(work, hc.name)
    let _ = @sys.mkdir_p(hw_work)
    let (hw_oracle, _) = match
      run_oracles_single(
        cfg.oracles,
        hw_wasm_path,
        hc.export_name,
        hc.calls,
        [],
        hc.has_host_ping,
        hw_work,
        ostats,
      ) {
      Ok(p) => p
      Err(e) => {
        let _ = @sys.remove_dir_all(work)
        @sys.die("handwritten oracle failure on \{hc.name}: \{e}")
      }
    }
    let exp : EvalResult = {
      status: hw_oracle.status,
      value: hw_oracle.value,
      host_calls: hw_oracle.host_calls,
    }
    for mode in cfg.modes {
      for target in cfg.targets {
        let act = run_transpiled_single(
          hc.wasm_bytes,
          hc.export_name,
          hc.calls,
          [],
          hc.has_host_ping,
          hc.forbid_host_ping,
          mode,
          target,
          false,
          hw_work,
          moon_bin,
          moonrun_bin,
        )
        let cmp = compare_results(exp, act)
        match cmp.verdict {
          "pass" => total_pass += 1
          "mismatch" => total_mismatch += 1
          "build_error" => total_build_err += 1
          "timeout" => total_timeout += 1
          "unsupported" => total_unsupported += 1
          "skipped" => total_skipped += 1
          _ => total_harness_err += 1
        }
        cases_sb.write_string(
          Json::object({
            "case_id": Json::string(hc.name),
            "mode": Json::string(mode),
            "target": Json::string(target),
            "verdict": Json::string(cmp.verdict),
            "diff_kind": Json::string(cmp.diff_kind),
            "expected": Json::string("\{exp.status}:\{exp.value}"),
            "actual": Json::string("\{act.status}:\{act.value}"),
          }).stringify() +
          "\n",
        )
      }
    }
  }
  println(
    "Handwritten suite: \{hw_cases.length()} cases executed across \{cfg.modes.length()} modes x \{cfg.targets.length()} targets",
  )

  let expected_cells = (batch_items.length() + hw_cases.length()) *
    cfg.modes.length() *
    cfg.targets.length()
  let recorded_cells = total_pass +
    total_mismatch +
    total_build_err +
    total_timeout +
    total_harness_err +
    total_unsupported +
    total_skipped

  // 5. Write and self-verify all JSON/JSONL artifacts
  let cases_path = @common.path_join(out_dir, "cases.jsonl")
  if @sys.write_text(cases_path, cases_sb.to_string()) != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write cases.jsonl")
  }
  let summary_obj = Json::object({
    "schema_version": Json::number(CASE_SCHEMA_VERSION.to_double()),
    "suite": Json::string(cfg.suite),
    "generator_version": Json::string(GENERATOR_VERSION),
    "unique_expr_count": Json::number(exprs.length().to_double()),
    "unique_op_shape_count": Json::number(shape_set.length().to_double()),
    "unique_wasm_seq_count": Json::number(unique_wasm_seqs.to_double()),
    "legacy_v17_unique_expr_count": Json::number(
      count_legacy_v17_unique_bodies().to_double(),
    ),
    "handwritten_cases": Json::number(hw_cases.length().to_double()),
    "input_count": Json::number(
      (batch_items.length() + hw_cases.length()).to_double(),
    ),
    "oracle_invocations": Json::object({
      "engine": Json::number(ostats.engine_calls.to_double()),
      "wasm5": Json::number(ostats.wasm5_calls.to_double()),
      "disagreements": Json::number(ostats.disagreements.to_double()),
    }),
    "expected_cells": Json::number(expected_cells.to_double()),
    "recorded_cells": Json::number(recorded_cells.to_double()),
    "total_pass": Json::number(total_pass.to_double()),
    "total_mismatch": Json::number(total_mismatch.to_double()),
    "total_build_error": Json::number(total_build_err.to_double()),
    "total_timeout": Json::number(total_timeout.to_double()),
    "total_harness_error": Json::number(total_harness_err.to_double()),
    "total_unsupported": Json::number(total_unsupported.to_double()),
    "total_skipped": Json::number(total_skipped.to_double()),
  })
  let summary_path = @common.path_join(out_dir, "summary.json")
  if @sys.write_text(summary_path, summary_obj.stringify() + "\n") != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write summary.json")
  }
  let rules_obj = Json::object({
    "R01": Json::number(r01_count.to_double()),
    "R02": Json::number(r02_count.to_double()),
    "R03": Json::number(r03_count.to_double()),
    "R04": Json::number(r04_count.to_double()),
    "R05": Json::number(r05_count.to_double()),
    "IF_EXPR": Json::number(rif_count.to_double()),
    "candidates": Json::number(rec_candidates.to_double()),
    "rejected": Json::number(rec_rejected.to_double()),
  })
  let rules_path = @common.path_join(out_dir, "rules.json")
  if @sys.write_text(rules_path, rules_obj.stringify() + "\n") != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write rules.json")
  }
  let mv = @sys.run_cmd([moon_bin, "version", "--all"], work)
  let nv = @sys.run_cmd(["node", "--version"], work)
  let toolchain_obj = Json::object({
    "moon_version": Json::string(@common.trim_ascii(mv.stdout)),
    "node_version": Json::string(@common.trim_ascii(nv.stdout)),
    "oracles": Json::array(cfg.oracles.map(fn(s) { Json::string(s) })),
    "wasm5_pinned_sha": Json::string("1be897d99a4f71c0027eb809883bcf6182076dae"),
  })
  let toolchain_path = @common.path_join(out_dir, "toolchain.json")
  if @sys.write_text(toolchain_path, toolchain_obj.stringify() + "\n") != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("failed to write toolchain.json")
  }

  // Self-verify all JSON/JSONL files parse cleanly and counts match
  let _ = @json.parse(@sys.read_text(summary_path)) catch {
    e => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("summary.json parse verification failed: \{e}")
    }
  }
  let _ = @json.parse(@sys.read_text(rules_path)) catch {
    e => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("rules.json parse verification failed: \{e}")
    }
  }
  let _ = @json.parse(@sys.read_text(toolchain_path)) catch {
    e => {
      let _ = @sys.remove_dir_all(work)
      @sys.die("toolchain.json parse verification failed: \{e}")
    }
  }
  let jsonl_lines = @common.split_lines(
    @common.trim_ascii(@sys.read_text(cases_path)),
  )
  if jsonl_lines.length() != recorded_cells {
    let _ = @sys.remove_dir_all(work)
    @sys.die(
      "cases.jsonl line count (\{jsonl_lines.length()}) != recorded_cells (\{recorded_cells})",
    )
  }
  for line in jsonl_lines {
    let _ = @json.parse(line) catch {
      e => {
        let _ = @sys.remove_dir_all(work)
        @sys.die("cases.jsonl invalid JSON line: \{e}")
      }
    }
  }

  let _ = @sys.remove_dir_all(work)
  println(
    "Roundtrip summary: pass=\{total_pass}/\{expected_cells} mismatch=\{total_mismatch} build_err=\{total_build_err} harness_err=\{total_harness_err} unsupported=\{total_unsupported} skipped=\{total_skipped} (R01=\{r01_count} R02=\{r02_count} R03=\{r03_count} R04=\{r04_count} R05=\{r05_count} IF=\{rif_count})",
  )
  if recorded_cells != expected_cells ||
    total_pass != expected_cells ||
    total_mismatch > 0 ||
    total_build_err > 0 ||
    total_timeout > 0 ||
    total_harness_err > 0 ||
    total_unsupported > 0 ||
    ostats.disagreements > 0 {
    @sys.die("roundtrip verification failed")
  }
}
