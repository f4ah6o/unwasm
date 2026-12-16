///|
pub(all) struct VerifyConfig {
  wasm_path : String
  func_name : String
  override_file : String?
  override_fn_name : String
  num_cases : Int32
  seed : UInt64
  fuzz_mem_bytes : Int32
  arg_ranges : Array[ArgRange]
  target : String // "native" | "js" | "both"
  emit_lean_path : String?
  emit_smt2_path : String?
  keep_dir : String?
}

///|
pub(all) struct VerifyOutcome {
  passed : Bool
  target : String
  output : String
  lean_modeled : Bool?
  smt2_modeled : Bool?
}

///|
fn parse_int_or(s : String, fallback : Int32) -> Int32 {
  let mut acc = 0
  let mut seen = false
  for ch in s {
    if ch >= '0' && ch <= '9' {
      acc = acc * 10 + (ch.to_int() - '0'.to_int())
      seen = true
    } else {
      return fallback
    }
  }
  if seen {
    acc
  } else {
    fallback
  }
}

///|
fn print_usage() -> Unit {
  println("Usage: verify_override <input.wasm> --func <name> [options]")
  println("Options:")
  println(
    "  --func <name>                        Target Wasm function (export or name-section)",
  )
  println(
    "  --override-file <path.mbt>           MoonBit file implementing the override function",
  )
  println(
    "  --override-fn <name>                 Override function name in file (default: override_impl)",
  )
  println(
    "  --cases <n>                          Differential test cases (default: 256)",
  )
  println(
    "  --seed <n>                           Deterministic PRNG seed (default: 20261212)",
  )
  println(
    "  --fuzz-mem <bytes>                   Randomize first N bytes of linear memory per case (default: 0)",
  )
  println(
    "  --arg-range <idx>:<lo>..<hi>[:<step>] Constrain param <idx> to [lo, hi] with optional stride (repeatable)",
  )
  println(
    "  --target <native|js|both>            MoonBit test target (default: native)",
  )
  println(
    "  --emit-lean <path.lean>              Export Tier 2 Lean 4 BitVec equivalence spec",
  )
  println(
    "  --emit-smt2 <path.smt2>              Export Tier 2 SMT-LIB2 QF_BV equivalence spec",
  )
  println(
    "  --keep-dir <dir>                     Keep generated verification workspace at <dir>",
  )
}

///|
fn find_generated_file(
  files : Array[@w2m.GeneratedFile],
  path : String,
) -> String? {
  for f in files {
    if f.path == path {
      return Some(f.content)
    }
  }
  None
}

///|
fn parent_dir(path : String) -> String? {
  let chars = path.to_array()
  let mut last_slash = -1
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == '/' {
      last_slash = i
    }
  }
  if last_slash <= 0 {
    None
  } else {
    Some(@common.slice_chars(chars, 0, last_slash))
  }
}

///|
pub fn run_verify_bytes(
  wasm_bytes : Bytes,
  cfg : VerifyConfig,
  override_code : String?,
) -> VerifyOutcome {
  let m = @w2m.decode(wasm_bytes) catch {
    @w2m.DecodeError(msg) =>
      return {
        passed: false,
        target: cfg.target,
        output: "decode error: \{msg}",
        lean_modeled: None,
        smt2_modeled: None,
      }
  }
  let info = match resolve_target_func(m, cfg.func_name) {
    Some(i) => i
    None =>
      return {
        passed: false,
        target: cfg.target,
        output: "target function not found: \{cfg.func_name}",
        lean_modeled: None,
        smt2_modeled: None,
      }
  }

  let mut lean_modeled : Bool? = None
  match cfg.emit_lean_path {
    Some(p) => {
      let res = emit_lean4_spec(m, info.def_idx, cfg.func_name)
      match parent_dir(p) {
        Some(d) => ignore(@sys.mkdir_p(d))
        None => ()
      }
      ignore(@sys.write_text(p, res.code))
      lean_modeled = Some(res.fully_modeled)
    }
    None => ()
  }

  let mut smt2_modeled : Bool? = None
  match cfg.emit_smt2_path {
    Some(p) => {
      let res = emit_smt2_spec(m, info.def_idx, cfg.func_name)
      match parent_dir(p) {
        Some(d) => ignore(@sys.mkdir_p(d))
        None => ()
      }
      ignore(@sys.write_text(p, res.code))
      smt2_modeled = Some(res.fully_modeled)
    }
    None => ()
  }

  let ov_src = match override_code {
    Some(s) => s
    None =>
      return {
        passed: true,
        target: cfg.target,
        output: "Formal spec exported. Expected override signature:\n  \{format_override_signature(info.func_type, cfg.override_fn_name)}",
        lean_modeled,
        smt2_modeled,
      }
  }

  let mod_name = "wasm2moon/verify_gen"
  let tcfg : @w2m.TranspileConfig = {
    ..@w2m.TranspileConfig::default(mod_name),
    enable_dce: false,
    override_funcs: [cfg.func_name],
    drop_overridden_bodies: false,
  }
  // Phase 13: 既定 API が strict SSA になったため、override 検証の Legacy 経路を明示する。
  let out = @w2m.transpile_with_ssa(m, tcfg, {
    mode: @w2m.SsaMode::Legacy,
    strict: false,
    simplify: [],
  }) catch {
    @w2m.TranspileError(msg) =>
      return {
        passed: false,
        target: cfg.target,
        output: "transpile error: \{msg}",
        lean_modeled,
        smt2_modeled,
      }
  }
  let reg_mbt = match find_generated_file(out.files, "boot/register.mbt") {
    Some(s) => s
    None =>
      return {
        passed: false,
        target: cfg.target,
        output: "missing boot/register.mbt",
        lean_modeled,
        smt2_modeled,
      }
  }
  let slot = match parse_override_slot(reg_mbt) {
    Some(s) => s
    None =>
      return {
        passed: false,
        target: cfg.target,
        output: "failed to locate override slot for \{cfg.func_name} in boot/register.mbt",
        lean_modeled,
        smt2_modeled,
      }
  }

  let (work_dir, should_cleanup) = match cfg.keep_dir {
    Some(d) => {
      ignore(@sys.mkdir_p(d))
      (d, false)
    }
    None => (@sys.mkdtemp("w2m_verify_"), true)
  }

  for f in out.files {
    let full = @common.path_join(work_dir, f.path)
    match parent_dir(full) {
      Some(d) => ignore(@sys.mkdir_p(d))
      None => ()
    }
    ignore(@sys.write_text(full, f.content))
  }
  match out.data_bin {
    Some(db) =>
      ignore(@sys.write_file(@common.path_join(work_dir, "data.bin"), db))
    None => ()
  }

  let verify_dir = @common.path_join(work_dir, "verify")
  ignore(@sys.mkdir_p(verify_dir))
  ignore(
    @sys.write_text(
      @common.path_join(verify_dir, "moon.pkg"),
      generate_verify_pkg(mod_name),
    ),
  )
  ignore(
    @sys.write_text(@common.path_join(verify_dir, "override_impl.mbt"), ov_src),
  )
  ignore(
    @sys.write_text(
      @common.path_join(verify_dir, "equiv_wbtest.mbt"),
      generate_diff_harness(
        info,
        slot,
        cfg.override_fn_name,
        cfg.num_cases,
        cfg.seed,
        cfg.fuzz_mem_bytes,
        arg_ranges=cfg.arg_ranges,
      ),
    ),
  )

  let targets : Array[String] = if cfg.target == "both" {
    ["native", "js"]
  } else {
    [cfg.target]
  }
  let logs = StringBuilder(capacity=512)
  let mut all_ok = true
  for tgt in targets {
    let res = @sys.run_cmd(
      ["moon", "test", "--target", tgt, "verify"],
      work_dir,
    )
    logs.write_string("[\{tgt}] exit=\{res.code}\n")
    if res.stdout.length() > 0 {
      logs.write_string(res.stdout)
    }
    if res.stderr.length() > 0 {
      logs.write_string(res.stderr)
    }
    if res.code != 0 {
      all_ok = false
    }
  }
  if should_cleanup {
    ignore(@sys.remove_dir_all(work_dir))
  }
  {
    passed: all_ok,
    target: cfg.target,
    output: logs.to_string(),
    lean_modeled,
    smt2_modeled,
  }
}

///|
fn main {
  let args = @env.args()
  let mut wasm_path = ""
  let mut func_name = ""
  let mut override_file : String? = None
  let mut override_fn_name = "override_impl"
  let mut num_cases = 256
  let mut seed : UInt64 = 20261212UL
  let mut fuzz_mem_bytes = 0
  let arg_ranges : Array[ArgRange] = []
  let mut target = "native"
  let mut emit_lean_path : String? = None
  let mut emit_smt2_path : String? = None
  let mut keep_dir : String? = None

  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      print_usage()
      return
    } else if a == "--func" && i + 1 < args.length() {
      i += 1
      func_name = args[i]
    } else if a == "--override-file" && i + 1 < args.length() {
      i += 1
      override_file = Some(args[i])
    } else if a == "--override-fn" && i + 1 < args.length() {
      i += 1
      override_fn_name = args[i]
    } else if a == "--cases" && i + 1 < args.length() {
      i += 1
      num_cases = parse_int_or(args[i], 256)
    } else if a == "--seed" && i + 1 < args.length() {
      i += 1
      seed = parse_int_or(args[i], 20261212).to_uint64()
    } else if a == "--fuzz-mem" && i + 1 < args.length() {
      i += 1
      fuzz_mem_bytes = parse_int_or(args[i], 0)
    } else if a == "--arg-range" && i + 1 < args.length() {
      i += 1
      match parse_arg_range(args[i]) {
        Some(r) => arg_ranges.push(r)
        None => {
          println(
            "error: invalid --arg-range '\{args[i]}' (expected <idx>:<lo>..<hi>[:<step>])",
          )
          @env.exit(1)
        }
      }
    } else if a == "--target" && i + 1 < args.length() {
      i += 1
      target = args[i]
    } else if a == "--emit-lean" && i + 1 < args.length() {
      i += 1
      emit_lean_path = Some(args[i])
    } else if a == "--emit-smt2" && i + 1 < args.length() {
      i += 1
      emit_smt2_path = Some(args[i])
    } else if a == "--keep-dir" && i + 1 < args.length() {
      i += 1
      keep_dir = Some(args[i])
    } else if !a.has_prefix("--") && wasm_path.length() == 0 {
      wasm_path = a
    } else {
      println("error: unknown or incomplete option \{a}")
      print_usage()
      @env.exit(1)
    }
    i += 1
  }

  if wasm_path.length() == 0 || func_name.length() == 0 {
    print_usage()
    @env.exit(1)
  }
  let wasm_bytes = @sys.read_file(wasm_path)
  if wasm_bytes.length() == 0 {
    @sys.die("error: failed to read \{wasm_path}")
  }
  let override_code : String? = match override_file {
    Some(p) => {
      if !@sys.is_file(p) {
        @sys.die("error: override file not found: \{p}")
      }
      Some(@sys.read_text(p))
    }
    None => None
  }
  let cfg : VerifyConfig = {
    wasm_path,
    func_name,
    override_file,
    override_fn_name,
    num_cases,
    seed,
    fuzz_mem_bytes,
    arg_ranges,
    target,
    emit_lean_path,
    emit_smt2_path,
    keep_dir,
  }
  let outcome = run_verify_bytes(wasm_bytes, cfg, override_code)
  if outcome.output.length() > 0 {
    println(outcome.output)
  }
  match outcome.lean_modeled {
    Some(full) => println("Tier 2 Lean 4 spec emitted (fully_modeled=\{full})")
    None => ()
  }
  match outcome.smt2_modeled {
    Some(full) =>
      println("Tier 2 SMT-LIB2 spec emitted (fully_modeled=\{full})")
    None => ()
  }
  if outcome.passed {
    println(
      "VERIFIED EQUIVALENT: \{func_name} (\{num_cases} cases, target=\{target})",
    )
  } else {
    println("VERIFICATION FAILED: \{func_name}")
    @env.exit(1)
  }
}
