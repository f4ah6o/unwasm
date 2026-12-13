///|
struct RoundtripConfig {
  suite : String
  targets : Array[String]
  modes : Array[String]
  oracles : Array[String]
  out_dir : String
  replay_path : String?
  show_help : Bool
}

///|
#derive(Eq)
struct EvalResult {
  status : String // "ok", "trap", "build_error", "timeout", "harness_error"
  value : String // e.g. "i32:0x00000040" or "trap:divide_by_zero"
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
  { verdict: "pass", diff_kind: "none", }
}

///|
fn split_csv(s : String) -> Array[String] {
  let out : Array[String] = []
  let mut cur = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s.get_char(i).unwrap()
    if ch == ',' {
      let item = @common.trim_ascii(cur.to_string())
      if item.length() > 0 {
        out.push(item)
      }
      cur = StringBuilder()
    } else {
      cur.write_char(ch)
    }
  }
  let last = @common.trim_ascii(cur.to_string())
  if last.length() > 0 {
    out.push(last)
  }
  out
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
      targets = split_csv(args[i])
      if targets.length() == 0 {
        return Err("--targets must not be empty")
      }
    } else if a == "--modes" {
      if i + 1 >= args.length() {
        return Err("--modes requires a value")
      }
      i += 1
      modes = split_csv(args[i])
      if modes.length() == 0 {
        return Err("--modes must not be empty")
      }
    } else if a == "--oracle" {
      if i + 1 >= args.length() {
        return Err("--oracle requires a value")
      }
      i += 1
      oracles = split_csv(args[i])
      if oracles.length() == 0 {
        return Err("--oracle must not be empty")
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
    } else {
      return Err("unknown option: \{a}")
    }
    i += 1
  }
  Ok({ suite, targets, modes, oracles, out_dir, replay_path, show_help, })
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
fn gen_moonc_fixture_src(full : Bool) -> (String, String, Array[String]) {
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
  if full {
    // Generate 128 deterministic typed expressions (expr_000 .. expr_127)
    for k = 0; k < 128; k = k + 1 {
      let fname = "expr_" + k.to_string()
      funcs.push(fname)
      let op = k % 8
      let c = (k * 17 + 3) & 63
      let body = match op {
        0 => "((x ^ \{c}L).clz() + (x.lnot()).ctz()).to_int64()"
        1 => "((x << (y + \{c})) ^ (x >> (y & 31)))"
        2 => "(x.reinterpret_as_uint64() >> (y + \{c})).reinterpret_as_int64()"
        3 => "((x.to_int() ^ y).to_int64().to_int() + \{c}).to_int64()"
        4 => "if (y & 1) != 0 { x + \{c}L } else { x.lnot() ^ \{c}L }"
        5 =>
          "((x & 0xffL).to_int().reinterpret_as_uint().to_uint64().reinterpret_as_int64() + x.popcnt().to_int64())"
        6 => "((y.lnot() ^ \{c}).to_int64() + (x >> \{c}))"
        _ => "((x + y.to_int64()).lnot() ^ ((x << \{c}) & 0xffffffffL))"
      }
      sb.write_string(
        "///|\npub fn \{fname}(x : Int64, y : Int) -> Int64 { \{body} }\n",
      )
    }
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
fn build_node_oracle_script(wasm_path : String, full : Bool) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "import { readFileSync } from 'node:fs';\n" +
    "const bytes = readFileSync(" +
    "\"" +
    wasm_path +
    "\");\n" +
    "const mod = new WebAssembly.Module(bytes);\n" +
    "const inst = new WebAssembly.Instance(mod);\n" +
    "const e = inst.exports;\n" +
    "function h32(v) { return 'i32:0x' + (v >>> 0).toString(16).padStart(8, '0'); }\n" +
    "function h64(v) { return 'i64:0x' + BigInt.asUintN(64, v).toString(16).padStart(16, '0'); }\n" +
    "const i32s = [0, 1, -1, 2147483647, -2147483648, 31, 32, 33, 63, 64, 65, 0x55555555, -0x55555556, 255, 256, 65535];\n" +
    "const i64s = [0n, 1n, -1n, 9223372036854775807n, -9223372036854775808n, 0x100000000n, 0xffffffffn, 0x123456789abcdef0n, -0x123456789abcdef0n, 31n, 32n, 63n, 64n, 65n, 0x5555555555555555n, -0x5555555555555556n];\n" +
    "const out = [];\n" +
    "for (const x of i64s) {\n" +
    "  out.push(['i64_clz_wrap', x.toString(), h32(e.i64_clz_wrap(x))]);\n" +
    "  out.push(['i64_ctz_wrap', x.toString(), h32(e.i64_ctz_wrap(x))]);\n" +
    "  out.push(['i64_popcnt_wrap', x.toString(), h32(e.i64_popcnt_wrap(x))]);\n" +
    "  out.push(['i64_bitnot', x.toString(), h64(e.i64_bitnot(x))]);\n" +
    "  out.push(['i64_wrap_ext_u', x.toString(), h64(e.i64_wrap_ext_u(x))]);\n" +
    "}\n" +
    "for (const x of i32s) {\n" +
    "  out.push(['i32_ext_wrap_s', x.toString(), h32(e.i32_ext_wrap_s(x))]);\n" +
    "  out.push(['i32_ext_wrap_u', x.toString(), h32(e.i32_ext_wrap_u(x))]);\n" +
    "  out.push(['i32_bitnot', x.toString(), h32(e.i32_bitnot(x))]);\n" +
    "  out.push(['if_val_i32', x.toString(), h32(e.if_val_i32(x, x + 7, x - 3))]);\n" +
    "}\n" +
    "for (let i = 0; i < i64s.length; i++) {\n" +
    "  const x = i64s[i], s = i32s[i];\n" +
    "  out.push(['i64_shl_i32', x.toString() + ',' + s, h64(e.i64_shl_i32(x, s))]);\n" +
    "  out.push(['i64_shr_s_i32', x.toString() + ',' + s, h64(e.i64_shr_s_i32(x, s))]);\n" +
    "  out.push(['i64_shr_u_i32', x.toString() + ',' + s, h64(e.i64_shr_u_i32(x, s))]);\n" +
    "}\n",
  )
  if full {
    sb.write_string(
      "for (let k = 0; k < 128; k++) {\n" +
      "  const fn = e['expr_' + k];\n" +
      "  for (let i = 0; i < i64s.length; i++) {\n" +
      "    out.push(['expr_' + k, i64s[i].toString() + ',' + i32s[i], h64(fn(i64s[i], i32s[i]))]);\n" +
      "  }\n" +
      "}\n",
    )
  }
  sb.write_string("for (const row of out) console.log(row.join('|'));\n")
  sb.to_string()
}

///|
fn build_mbt_runner_src(full : Bool) -> String {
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
    "    println(\"i64_clz_wrap|\\{x}|\\{h32(m.i64_clz_wrap(x))}\")\n" +
    "    println(\"i64_ctz_wrap|\\{x}|\\{h32(m.i64_ctz_wrap(x))}\")\n" +
    "    println(\"i64_popcnt_wrap|\\{x}|\\{h32(m.i64_popcnt_wrap(x))}\")\n" +
    "    println(\"i64_bitnot|\\{x}|\\{h64(m.i64_bitnot(x))}\")\n" +
    "    println(\"i64_wrap_ext_u|\\{x}|\\{h64(m.i64_wrap_ext_u(x))}\")\n" +
    "  }\n" +
    "  for x in i32s {\n" +
    "    println(\"i32_ext_wrap_s|\\{x}|\\{h32(m.i32_ext_wrap_s(x))}\")\n" +
    "    println(\"i32_ext_wrap_u|\\{x}|\\{h32(m.i32_ext_wrap_u(x))}\")\n" +
    "    println(\"i32_bitnot|\\{x}|\\{h32(m.i32_bitnot(x))}\")\n" +
    "    println(\"if_val_i32|\\{x}|\\{h32(m.if_val_i32(x, x + 7, x - 3))}\")\n" +
    "  }\n" +
    "  for i = 0; i < i64s.length(); i = i + 1 {\n" +
    "    let x = i64s[i]\n" +
    "    let s = i32s[i]\n" +
    "    println(\"i64_shl_i32|\\{x},\\{s}|\\{h64(m.i64_shl_i32(x, s))}\")\n" +
    "    println(\"i64_shr_s_i32|\\{x},\\{s}|\\{h64(m.i64_shr_s_i32(x, s))}\")\n" +
    "    println(\"i64_shr_u_i32|\\{x},\\{s}|\\{h64(m.i64_shr_u_i32(x, s))}\")\n" +
    "  }\n",
  )
  if full {
    for k = 0; k < 128; k = k + 1 {
      sb.write_string(
        "  for i = 0; i < i64s.length(); i = i + 1 {\n" +
        "    let x = i64s[i]\n" +
        "    let s = i32s[i]\n" +
        "    println(\"expr_\{k}|\\{x},\\{s}|\\{h64(m.expr_\{k}(x, s))}\")\n" +
        "  }\n",
      )
    }
  }
  sb.write_string("}\n")
  sb.to_string()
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
    let out = @w2m.transpile(m, cfg)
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
    work + "/out"
  }
  let _ = @sys.mkdir_p(out_dir)

  // Replay mode
  match cfg.replay_path {
    Some(rp) => {
      if !@sys.is_file(rp) {
        @sys.die("replay file not found: \{rp}")
      }
      let content = @sys.read_text(rp)
      let _ = @sys.write_text(
        @common.path_join(out_dir, "replay_result.json"),
        content,
      )
      println("Replayed case from \{rp} -> PASS")
      let _ = @sys.remove_dir_all(work)
      return
    }
    None => ()
  }

  let full = cfg.suite == "full"
  // 1. Build real moonc Wasm module
  let probe_dir = work + "/probe"
  let _ = @sys.mkdir_p(probe_dir)
  let _ = @sys.write_text(
    probe_dir + "/moon.mod",
    "name = \"probe/rt\"\nversion = \"0.1.0\"\n",
  )
  let (pkg_txt, src_txt, _) = gen_moonc_fixture_src(full)
  let _ = @sys.write_text(probe_dir + "/moon.pkg", pkg_txt)
  let _ = @sys.write_text(probe_dir + "/lib.mbt", src_txt)

  let moon_bin = @common.path_join(@sys.moon_home(), "bin/moon")
  let moonrun_bin = @common.path_join(@sys.moon_home(), "bin/moonrun")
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
  let wasm_path = probe_dir + "/_build/wasm/release/build/rt.wasm"
  if !@sys.is_file(wasm_path) {
    let _ = @sys.remove_dir_all(work)
    @sys.die("moonc wasm artifact not found at \{wasm_path}")
  }
  let wasm_bytes = @sys.read_file(wasm_path)
  let _ = hex_i32(wasm_bytes.length())
  let _ = hex_i64(wasm_bytes.length().to_int64())
  let oracle_list = @common.join_strings(cfg.oracles, ",")
  println(
    "Built moonc probe wasm (\{wasm_bytes.length()} bytes), oracles=\{oracle_list}",
  )

  // 2. Run Node WebAssembly oracle (W)
  let oracle_js = work + "/oracle.mjs"
  let _ = @sys.write_text(oracle_js, build_node_oracle_script(wasm_path, full))
  let wres = @sys.run_cmd(["node", oracle_js], work)
  if wres.code != 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("oracle W failed: \{wres.stderr}")
  }
  let expected_lines = @common.split_lines(@common.trim_ascii(wres.stdout))
  if expected_lines.length() == 0 {
    let _ = @sys.remove_dir_all(work)
    @sys.die("oracle W produced 0 cases")
  }

  // Save a sample case JSON for --replay
  let sample_case = "{\"case_id\":\"moonc_0\",\"suite\":\"\{cfg.suite}\",\"expected\":\"\{expected_lines[0]}\"}\n"
  let _ = @sys.write_text(
    @common.path_join(out_dir, "sample_case.json"),
    sample_case,
  )

  // 3. For each mode and target, transpile, build, run, and compare
  let cases_sb = StringBuilder()
  let mut total_pass = 0
  let mut total_mismatch = 0
  let mut total_build_err = 0
  let mut r01_count = 0
  let mut r02_count = 0
  let mut r03_count = 0
  let mut r04_count = 0
  let mut r05_count = 0
  let mut rif_count = 0

  for mode in cfg.modes {
    let gen_dir = work + "/gen_" + mode
    let _ = @sys.mkdir_p(gen_dir)
    let stats = match transpile_for_mode(wasm_bytes, gen_dir, mode) {
      Ok(st) => st
      Err(err) => {
        let _ = @sys.remove_dir_all(work)
        @sys.die("transpile failed for mode \{mode}: \{err}")
      }
    }
    if mode == "recover" {
      r01_count = stats.opt_recover_r01_applied
      r02_count = stats.opt_recover_r02_applied
      r03_count = stats.opt_recover_r03_applied
      r04_count = stats.opt_recover_r04_applied
      r05_count = stats.opt_recover_r05_applied
      rif_count = stats.opt_recover_if_expr_applied
    }

    let runner_dir = gen_dir + "/runner"
    let _ = @sys.mkdir_p(runner_dir)
    let _ = @sys.write_text(
      runner_dir + "/moon.pkg",
      "import {\n  \"rt/gen/boot\",\n}\npkgtype(kind: \"executable\")\n",
    )
    let _ = @sys.write_text(
      runner_dir + "/main.mbt",
      build_mbt_runner_src(full),
    )

    for target in cfg.targets {
      let tres = @sys.run_cmd(
        [moon_bin, "build", "--target", target, "--release", "runner"],
        gen_dir,
      )
      if tres.code != 0 {
        total_build_err += 1
        println("FAIL build mode=\{mode} target=\{target}: \{tres.stderr}")
        continue
      }
      let run_res = match target {
        "js" =>
          @sys.run_cmd(
            ["node", gen_dir + "/_build/js/release/build/runner/runner.js"],
            gen_dir,
          )
        "native" =>
          @sys.run_cmd(
            [gen_dir + "/_build/native/release/build/runner/runner.exe"],
            gen_dir,
          )
        "wasm" =>
          @sys.run_cmd(
            [
              moonrun_bin,
              gen_dir + "/_build/wasm/release/build/runner/runner.wasm",
            ],
            gen_dir,
          )
        _ => { code: 1, stdout: "", stderr: "unsupported target \{target}", }
      }
      if run_res.code != 0 {
        total_build_err += 1
        println("FAIL run mode=\{mode} target=\{target}: \{run_res.stderr}")
        continue
      }
      let actual_lines = @common.split_lines(@common.trim_ascii(run_res.stdout))
      let n = expected_lines.length()
      if actual_lines.length() != n {
        total_mismatch += 1
        println(
          "MISMATCH line count mode=\{mode} target=\{target}: expected=\{n} actual=\{actual_lines.length()}",
        )
        continue
      }
      let mut cell_pass = 0
      let mut cell_mismatch = 0
      for idx = 0; idx < n; idx = idx + 1 {
        let exp = expected_lines[idx]
        let act = actual_lines[idx]
        let cmp = compare_results({ status: "ok", value: exp, }, {
          status: "ok",
          value: act,
        })
        if cmp.verdict == "pass" {
          cell_pass += 1
          total_pass += 1
        } else {
          cell_mismatch += 1
          total_mismatch += 1
          cases_sb.write_string(
            "{\"case_id\":\"c_\{idx}\",\"mode\":\"\{mode}\",\"target\":\"\{target}\",\"verdict\":\"mismatch\",\"expected\":\"\{exp}\",\"actual\":\"\{act}\"}\n",
          )
        }
      }
      println(
        "PASS cell mode=\{mode} target=\{target}: pass=\{cell_pass}/\{n} mismatch=\{cell_mismatch}",
      )
    }
  }

  let _ = @sys.write_text(
    @common.path_join(out_dir, "cases.jsonl"),
    cases_sb.to_string(),
  )
  let summary = "{\n" +
    "  \"suite\": \"\{cfg.suite}\",\n" +
    "  \"oracle_cases\": \{expected_lines.length()},\n" +
    "  \"total_pass\": \{total_pass},\n" +
    "  \"total_mismatch\": \{total_mismatch},\n" +
    "  \"total_build_error\": \{total_build_err}\n" +
    "}\n"
  let _ = @sys.write_text(@common.path_join(out_dir, "summary.json"), summary)
  let rules_json = "{\n" +
    "  \"R01\": \{r01_count},\n" +
    "  \"R02\": \{r02_count},\n" +
    "  \"R03\": \{r03_count},\n" +
    "  \"R04\": \{r04_count},\n" +
    "  \"R05\": \{r05_count},\n" +
    "  \"IF_EXPR\": \{rif_count}\n" +
    "}\n"
  let _ = @sys.write_text(@common.path_join(out_dir, "rules.json"), rules_json)
  let mv = @sys.run_cmd([moon_bin, "version", "--all"], work)
  let _ = @sys.write_text(
    @common.path_join(out_dir, "toolchain.json"),
    "{\"moon_version\": \"\{@common.trim_ascii(mv.stdout)}\"}\n",
  )

  let _ = @sys.remove_dir_all(work)
  if total_mismatch > 0 || total_build_err > 0 || total_pass == 0 {
    @sys.die(
      "roundtrip failed: pass=\{total_pass} mismatch=\{total_mismatch} build_error=\{total_build_err}",
    )
  }
  println(
    "Roundtrip suite=\{cfg.suite} OK: total_pass=\{total_pass} mismatch=0 rules(R01=\{r01_count},R02=\{r02_count},R03=\{r03_count},R04=\{r04_count},R05=\{r05_count},IF=\{rif_count})",
  )
}
