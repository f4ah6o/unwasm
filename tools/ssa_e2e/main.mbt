///|
/// tools/ssa_e2e: Structured SSA Phase 1/2a/3/4 の e2e 差分テスト。
///
/// fixtures E01-E16 / E17-E31 / E32-E40（docs/ssa/fixtures.md §7.2）の手書き Wasm を
///   decode → strict/fallback で transpile → 生成パッケージ書き出し →
///   runner パッケージ生成 → `moon build --target native --release runner` →
///   実行 → 期待値比較
/// の順で検証する。期待値は Node engine オラクル（局部実装）でも独立に取得し、
/// runner 出力と完全一致することを確認する（fixtures §7.1.5）。
///
/// `--self-check` は「期待値を 1 ビット改ざんした比較が必ず不一致になること」と
/// 「runner 出力を改ざんするとオラクル比較が不一致になること」に加え、
/// Phase 4 で「統計期待値・op 名期待値の改ざん」も検出できることを検査し、
/// 比較器そのものの有効性を確認する（design §11.5）。
///
/// 決定論的: 乱数・時刻・並列実行を使わない。作業ディレクトリは `--work-root`
/// （既定 `.local/ssa_e2e`、環境変数 `W2M_SSA_E2E_WORK`）配下でケースごとに
/// 再作成する。

///|
struct E2eOptions {
  work_root : String
  oracle : String
  self_check : Bool
  show_help : Bool
  moon_bin : String
}

///|
fn e2e_print_usage() -> Unit {
  println(
    "Usage: moon run --target native tools/ssa_e2e -- [options]\n" +
    "Options:\n" +
    "  --oracle <engine>    Reference oracle (Phase 2a: engine only)\n" +
    "  --self-check         Verify that tampered expectations are detected\n" +
    "  --work-root <dir>    Work directory (default: .local/ssa_e2e or W2M_SSA_E2E_WORK)\n" +
    "  -h, --help           Show this help\n" +
    "exit code: 0 = all cases pass, 1 = failure, 2 = usage error",
  )
}

///|
fn e2e_parse_options(args : Array[String]) -> Result[E2eOptions, String] {
  let mut work_root_opt : String? = None
  let mut oracle = "engine"
  let mut self_check = false
  let mut show_help = false
  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      show_help = true
    } else if a == "--oracle" {
      if i + 1 >= args.length() {
        return Err("--oracle requires a value")
      }
      i += 1
      oracle = args[i]
    } else if a == "--work-root" {
      if i + 1 >= args.length() {
        return Err("--work-root requires a value")
      }
      i += 1
      work_root_opt = Some(args[i])
    } else if a == "--self-check" {
      self_check = true
    } else if a.has_prefix("-") {
      return Err("unknown option: \{a}")
    } else {
      return Err("unexpected argument: \{a}")
    }
    i += 1
  }
  if oracle != "engine" {
    return Err(
      "unsupported oracle '\{oracle}' (Phase 2a supports only 'engine'; wasm5 is not wired yet)",
    )
  }
  let raw_root = match work_root_opt {
    Some(p) => p
    None => @sys.get_env_or("W2M_SSA_E2E_WORK", ".local/ssa_e2e")
  }
  let moon_candidate = @common.path_join(@sys.moon_home(), "bin/moon")
  let moon_bin = if @sys.is_file(moon_candidate) {
    moon_candidate
  } else {
    "moon"
  }
  Ok({
    work_root: @sys.abs_path(raw_root),
    oracle,
    self_check,
    show_help,
    moon_bin,
  })
}

///|
struct CaseOutcome {
  id : String
  fixture : String
  title : String
  mut passed : Bool
  mut cells : Int32
  mut cells_passed : Int32
  failures : Array[String]
  mut actual : OracleResult?
  mut oracle : OracleResult?
  mut reject_message : String?
  /// strict/fallback 変換の統計（self-check の統計期待値改ざん検出用）。
  mut stats : @w2m.TranspileStats?
}

///|
fn CaseOutcome::check(self : CaseOutcome, ok : Bool, what : String) -> Unit {
  self.cells = self.cells + 1
  if ok {
    self.cells_passed = self.cells_passed + 1
  } else {
    self.passed = false
    self.failures.push(what)
  }
}

///|
fn e2e_reason_present(list : Array[(String, Int32)], key : String) -> Bool {
  for pair in list {
    let (k, _) = pair
    if k == key {
      return true
    }
  }
  false
}

///|
/// 統計（ssa_functions / fallback 数 / fallback 理由）がケースの期待値と
/// 一致するか。self-check が「期待値の 1 ビット改ざん」を検出できることの
/// 検査にも同じ関数を使う。
fn e2e_stats_match(stats : @w2m.TranspileStats, c : E2eCase) -> Bool {
  let reason_ok = match c.expected_reason {
    Some(key) => e2e_reason_present(stats.ssa_fallback_reasons, key)
    None => stats.ssa_fallback_reasons.length() == 0
  }
  stats.ssa_functions == c.expected_ssa_functions &&
  stats.ssa_fallback_functions == c.expected_fallback &&
  reason_ok
}

///|
/// Phase 4 の各ケースで `ssa_op_counts` に載るべき op 名（plan §4:
/// 統計に新 op 名が載ることを assert する）。空配列は「特に断言しない」。
fn e2e_expected_ops(id : String) -> Array[String] {
  match id {
    "E04" | "E05" | "E32" => ["i64.const"]
    "E10" => ["i32.rem_s"]
    "E33" => ["i64.add", "i64.mul"]
    "E34" => ["i32.div_s", "i32.rem_s", "i32.add"]
    "E35" => ["i64.div_s", "i64.rem_s", "i64.div_u", "i64.rem_u"]
    "E36" => ["i32.shl", "i64.shl", "i64.extend_i32_u"]
    "E37" => ["i32.clz", "i32.ctz", "i32.popcnt"]
    "E38" =>
      [
        "i64.extend_i32_s", "i64.extend_i32_u", "i32.extend8s", "i32.extend16s",
        "i64.extend8s", "i64.extend16s", "i64.extend32s", "i32.wrap_i64",
      ]
    "E39" =>
      ["i32.lt_s", "i32.lt_u", "i32.gt_s", "i32.gt_u", "i32.le_s", "i32.ge_s"]
    "E40" => ["i64.rotl", "i64.rotr"]
    "E42" =>
      ["v128.const", "v128.xor", "local.set", "local.get", "i32x4.extract_lane"]
    // E43: 整数 lane 23 命令のすべてが統計に載ることを固定する。
    "E43" =>
      [
        "i8x16.extract_lane_s", "i8x16.extract_lane_u", "i16x8.extract_lane_s", "i16x8.extract_lane_u",
        "i32x4.extract_lane", "i64x2.extract_lane", "i8x16.replace_lane", "i16x8.replace_lane",
        "i32x4.replace_lane", "i64x2.replace_lane", "i8x16.splat", "i16x8.splat",
        "i32x4.splat", "i64x2.splat", "i8x16.bitmask", "i16x8.bitmask", "i32x4.bitmask",
        "i64x2.bitmask", "i8x16.all_true", "i16x8.all_true", "i32x4.all_true", "i64x2.all_true",
        "v128.any_true",
      ]
    // E44: f32/f64 の二項 14・単項 14・比較 12・定数 2 が統計に載る。
    "E44" =>
      [
        "f32.add", "f32.sub", "f32.mul", "f32.div", "f32.min", "f32.max", "f32.copysign",
        "f32.abs", "f32.neg", "f32.ceil", "f32.floor", "f32.trunc", "f32.nearest",
        "f32.sqrt", "f64.add", "f64.sub", "f64.mul", "f64.div", "f64.min", "f64.max",
        "f64.copysign", "f64.abs", "f64.neg", "f64.ceil", "f64.floor", "f64.trunc",
        "f64.nearest", "f64.sqrt", "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le",
        "f32.ge", "f64.eq", "f64.ne", "f64.lt", "f64.gt", "f64.le", "f64.ge", "f32.const",
        "f64.const",
      ]
    "E44-nan-cmp" =>
      [
        "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le", "f32.ge", "f64.eq", "f64.ne",
        "f64.lt", "f64.gt", "f64.le", "f64.ge",
      ]
    "E44-nan-f32" => ["f32.const", "f32.min"]
    "E44-nan-f64" => ["f64.const", "f64.min"]
    // E45: 変換 22 命令のすべて。
    "E45" =>
      [
        "f32.convert_i32_s", "f32.convert_i32_u", "f32.convert_i64_s", "f32.convert_i64_u",
        "f64.convert_i32_s", "f64.convert_i32_u", "f64.convert_i64_s", "f64.convert_i64_u",
        "i32.trunc_f32_s", "i32.trunc_f32_u", "i32.trunc_f64_s", "i32.trunc_f64_u",
        "i64.trunc_f32_s", "i64.trunc_f32_u", "i64.trunc_f64_s", "i64.trunc_f64_u",
        "f32.demote_f64", "f64.promote_f32", "i32.reinterpret_f32", "i64.reinterpret_f64",
        "f32.reinterpret_i32", "f64.reinterpret_i64",
      ]
    "E45-nan-trap" | "E45-range-trap" => []
    // P2-3: trunc の成功境界と s/u × i32/i64 の trap 境界。各ケースの
    // trunc 命令と（成功側は）畳み込み命令が統計に載ることを固定する。
    "E45-trunc-bounds" =>
      [
        "i32.trunc_f32_s", "i32.trunc_f32_u", "i64.extend_i32_s", "i64.extend_i32_u",
        "i64.add",
      ]
    "E45-trap-i32s-low" => ["f32.const", "i32.trunc_f32_s"]
    "E45-trap-i32u-neg" | "E45-trap-i32u-high" =>
      ["f32.const", "i32.trunc_f32_u"]
    "E45-trap-i32s-f64-nan" | "E45-trap-i32s-f64-high" =>
      ["f64.const", "i32.trunc_f64_s"]
    "E45-trap-i64s-f32-nan" | "E45-trap-i64s-f32-high" =>
      ["f32.const", "i64.trunc_f32_s"]
    "E45-trap-i64u-f64-neg" | "E45-trap-i64u-f64-high" =>
      ["f64.const", "i64.trunc_f64_u"]
    _ => []
  }
}

///|
/// Node engine オラクルが実行する export 名。通常は "f"。S2 の E42 は
/// 元 Wasm の export "f" が v128 引数/戻りを持つため JS engine から呼べない
/// （WebAssembly JS API は v128 を境界で扱わない）。同じ lane 演算を行う
/// i32 戻り関数 "g" をオラクルとして実行し、runner（export "f"）と比較する。
fn e2e_oracle_export(id : String) -> String {
  if id == "E42" {
    "g"
  } else {
    "f"
  }
}

///|
/// Node engine オラクルへ渡す引数 spec。E42 のオラクル export "g" は引数を
/// 取らないため空（runner 側の v128 引数は runner が構築する）。
fn e2e_oracle_arg_specs(
  id : String,
  runner_specs : Array[String],
) -> Array[String] {
  if id == "E42" {
    []
  } else {
    runner_specs
  }
}

///|
/// 期待 op 名がすべて `ssa_op_counts` に件数 > 0 で現れるか。
fn e2e_ops_match(
  stats : @w2m.TranspileStats,
  expected_ops : Array[String],
) -> Bool {
  for op in expected_ops {
    let mut found = false
    for pair in stats.ssa_op_counts {
      let (k, n) = pair
      if k == op && n > 0 {
        found = true
      }
    }
    if !found {
      return false
    }
  }
  true
}

///|
fn e2e_run_reject(c : E2eCase, o : CaseOutcome, case_dir : String) -> Unit {
  let mod_name = "ssa_e2e_" + e2e_sanitize(c.id)
  let reject_msg : String? = try {
    let m = @w2m.decode(c.bytes)
    let cfg : @w2m.TranspileConfig = @w2m.TranspileConfig::default(mod_name)
    let ssa : @w2m.SsaOptions = { mode: SsaOn, strict: true, simplify: [], }
    let _ = @w2m.transpile_with_ssa(m, cfg, ssa)
    None
  } catch {
    e => Some("\{e}")
  }
  o.check(reject_msg is Some(_), "strict raised TranspileError")
  match reject_msg {
    Some(msg) => {
      o.reject_message = Some(msg)
      let expected_ok = match c.expected_error {
        Some(s) => msg.contains(s)
        None => true
      }
      o.check(
        msg.contains("strict SSA") && expected_ok,
        "strict error identifies the unsupported instruction: \{msg}",
      )
    }
    None => o.check(false, "strict error message missing")
  }
  let files = @sys.list_dir(case_dir)
  o.check(
    !@sys.is_file(@common.path_join(case_dir, "moon.mod")) &&
    files.length() == 1 &&
    files[0] == "input.wasm",
    "no generated output after strict error (files=\{files.length()})",
  )
}

///|
fn e2e_run_exec(
  c : E2eCase,
  o : CaseOutcome,
  opts : E2eOptions,
  case_dir : String,
  wasm_path : String,
) -> Unit {
  let mod_name = "ssa_e2e_" + e2e_sanitize(c.id)
  let strict = match c.mode {
    Strict => true
    Fallback => false
    StrictReject => true
  }
  // 1. 期待値を Node engine オラクルで独立に取得
  let oracle_kind = match
    e2e_detect_result_kind_for(c.bytes, e2e_oracle_export(c.id)) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "oracle result kind: \{e}")
      return
    }
  }
  let oracle_res = oracle_run_engine(
    wasm_path,
    e2e_oracle_arg_specs(c.id, c.arg_specs),
    e2e_oracle_export(c.id),
    oracle_kind,
    case_dir,
  )
  let oracle = match oracle_res {
    Ok(r) => {
      o.oracle = Some(r)
      Some(r)
    }
    Err(e) => {
      o.check(false, "oracle run: \{e}")
      None
    }
  }
  match oracle {
    Some(r) =>
      o.check(
        r.status == c.expected_status && r.value == c.expected_value,
        "oracle-expectation expected=(\{c.expected_status},\{c.expected_value}) actual=(\{r.status},\{r.value})",
      )
    None => o.check(false, "oracle-expectation (oracle unavailable)")
  }
  // 2. strict/fallback で transpile し、strict の統計断言を行う
  let out_res : Result[@w2m.TranspileOutput, String] = try {
    let m = @w2m.decode(c.bytes)
    let cfg : @w2m.TranspileConfig = @w2m.TranspileConfig::default(mod_name)
    let ssa : @w2m.SsaOptions = { mode: SsaOn, strict, simplify: [], }
    Ok(@w2m.transpile_with_ssa(m, cfg, ssa))
  } catch {
    e => Err("\{e}")
  }
  let out = match out_res {
    Ok(v) => v
    Err(e) => {
      o.check(false, "transpile: \{e}")
      return
    }
  }
  o.stats = Some(out.stats)
  let expected_reason_text = match c.expected_reason {
    Some(r) => r
    None => "-"
  }
  o.check(
    e2e_stats_match(out.stats, c),
    "ssa-stats expected=(\{c.expected_ssa_functions}/\{c.expected_fallback}/\{expected_reason_text}) " +
    "actual=(\{out.stats.ssa_functions}/\{out.stats.ssa_fallback_functions}/[\{e2e_format_reasons(out.stats.ssa_fallback_reasons)}])",
  )
  let expected_ops = e2e_expected_ops(c.id)
  o.check(
    e2e_ops_match(out.stats, expected_ops),
    "ssa-op-counts expected=[\{@common.join_strings(expected_ops, ",")}] " +
    "actual=[\{e2e_format_reasons(out.stats.ssa_op_counts)}]",
  )
  // 3. 生成パッケージを書き出す
  match e2e_write_package(case_dir, out) {
    Ok(_) => o.check(true, "write-package")
    Err(e) => {
      o.check(false, "write-package: \{e}")
      return
    }
  }
  // 4. runner を生成して native release ビルド
  let kind = match e2e_detect_result_kind(c.bytes) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "detect result kind: \{e}")
      return
    }
  }
  let arg_exprs = c.arg_specs.map(fn(s) { e2e_arg_expr(s) })
  match e2e_runner_build(case_dir, mod_name, kind, arg_exprs, opts.moon_bin) {
    Ok(_) => o.check(true, "runner-build")
    Err(e) => {
      o.check(false, "runner-build: \{e}")
      return
    }
  }
  // 5. 実行して期待値と比較
  let actual = match e2e_runner_run(case_dir) {
    Ok(r) => {
      o.actual = Some(r)
      r
    }
    Err(e) => {
      o.check(false, "runner-run: \{e}")
      return
    }
  }
  o.check(
    actual.status == c.expected_status && actual.value == c.expected_value,
    "runner-value expected=(\{c.expected_status},\{c.expected_value}) actual=(\{actual.status},\{actual.value})",
  )
  match o.oracle {
    Some(or) =>
      o.check(
        actual == or,
        "differential oracle=(\{or.status},\{or.value},host=\{or.host_calls}) runner=(\{actual.status},\{actual.value},host=\{actual.host_calls})",
      )
    None => o.check(false, "differential (oracle unavailable)")
  }
}

///|
fn e2e_run_case(c : E2eCase, opts : E2eOptions) -> CaseOutcome {
  let o : CaseOutcome = {
    id: c.id,
    fixture: c.fixture,
    title: c.title,
    passed: true,
    cells: 0,
    cells_passed: 0,
    failures: [],
    actual: None,
    oracle: None,
    reject_message: None,
    stats: None,
  }
  let case_dir = @common.path_join(opts.work_root, e2e_sanitize(c.id))
  let _ = @sys.remove_dir_all(case_dir)
  if @sys.mkdir_p(case_dir) != 0 {
    o.check(false, "failed to create work directory: \{case_dir}")
    return o
  }
  let wasm_path = @common.path_join(case_dir, "input.wasm")
  if @sys.write_file(wasm_path, c.bytes) != 0 {
    o.check(false, "failed to write input.wasm")
    return o
  }
  match c.mode {
    StrictReject => e2e_run_reject(c, o, case_dir)
    Strict | Fallback => e2e_run_exec(c, o, opts, case_dir, wasm_path)
  }
  o
}

///|
/// 値の 1 ニブル（または trap 名・void）を改ざんした文字列を作る。
fn e2e_tamper_value(v : String) -> String {
  if v == "void" {
    return "i32:0x00000000"
  }
  if v.has_prefix("trap:") {
    return "trap:tampered"
  }
  let n = v.length()
  if n == 0 {
    return "tampered"
  }
  let sb = StringBuilder()
  for i = 0; i < n - 1; i = i + 1 {
    sb.write_char(v.get_char(i).unwrap())
  }
  let last = v.get_char(n - 1).unwrap()
  sb.write_char(if last == '0' { '1' } else { '0' })
  sb.to_string()
}

///|
/// `--self-check`。比較器が改ざんを検出できることを確認する。
/// (a) 期待値の 1 ビット改ざん → runner 値比較で不一致になること
/// (b) runner 出力の改ざん → オラクル比較で不一致になること
/// (c) strict 拒否ケースの期待エラー文字列の改ざん → 検出できること
fn e2e_self_check(
  cases : Array[E2eCase],
  outcomes : Array[CaseOutcome],
) -> (Int32, Int32) {
  let mut detected = 0
  let mut total = 0
  for i, c in cases {
    let o = outcomes[i]
    match c.mode {
      StrictReject =>
        match o.reject_message {
          Some(msg) => {
            total += 1
            let base = match c.expected_error {
              Some(e) => e
              None => ""
            }
            let tampered = base + "_tampered"
            let would_pass = msg.contains("strict SSA") &&
              msg.contains(tampered)
            if !would_pass {
              detected += 1
            }
          }
          None => ()
        }
      _ => {
        match o.actual {
          Some(actual) => {
            total += 1
            let tampered_expected : OracleResult = {
              status: c.expected_status,
              value: e2e_tamper_value(c.expected_value),
              host_calls: actual.host_calls,
            }
            if tampered_expected != actual {
              detected += 1
            }
          }
          None => ()
        }
        match (o.actual, o.oracle) {
          (Some(actual), Some(or)) => {
            total += 1
            let tampered_actual : OracleResult = {
              status: actual.status,
              value: e2e_tamper_value(actual.value),
              host_calls: actual.host_calls,
            }
            if tampered_actual != or {
              detected += 1
            }
          }
          _ => ()
        }
        // (d) Phase 4: 統計期待値の改ざん（fallback 数を +1）を検出できること。
        match o.stats {
          Some(stats) => {
            total += 1
            let tampered_stats : @w2m.TranspileStats = {
              ..stats,
              ssa_fallback_functions: stats.ssa_fallback_functions + 1,
            }
            if !e2e_stats_match(tampered_stats, c) {
              detected += 1
            }
            // (e) 期待 op 名の改ざん（存在しない op 名の追加）を検出できること。
            let expected_ops = e2e_expected_ops(c.id)
            if expected_ops.length() > 0 {
              total += 1
              let tampered_ops : Array[String] = []
              for op in expected_ops {
                tampered_ops.push(op)
              }
              tampered_ops.push("tampered.op")
              if !e2e_ops_match(stats, tampered_ops) {
                detected += 1
              }
            }
          }
          None => ()
        }
      }
    }
  }
  (detected, total)
}

///|
fn main {
  let opts = match e2e_parse_options(@env.args()) {
    Ok(o) => o
    Err(e) => {
      println("error: \{e}")
      e2e_print_usage()
      @env.exit(2)
    }
  }
  if opts.show_help {
    e2e_print_usage()
    return
  }
  println(
    "ssa_e2e: oracle=\{opts.oracle} work_root=\{opts.work_root} moon=\{opts.moon_bin}",
  )
  let cases = e2e_cases()
  let outcomes : Array[CaseOutcome] = []
  for c in cases {
    let o = e2e_run_case(c, opts)
    outcomes.push(o)
    if o.passed {
      println("PASS \{o.id} (\{o.cells_passed}/\{o.cells} cells): \{o.title}")
    } else {
      println("FAIL \{o.id}: \{o.title}")
      for f in o.failures {
        println("  - \{f}")
      }
    }
  }
  // Phase 5: 簡約 ON/OFF/オラクルの 3 者比較ケース
  let simplify_cases = e2e_simplify_cases()
  let simplify_outcomes : Array[SimplifyOutcome] = []
  for c in simplify_cases {
    let o = e2e_run_simplify_case(c, opts)
    simplify_outcomes.push(o)
    if o.passed {
      println("PASS \{o.id} (\{o.cells_passed}/\{o.cells} cells): \{o.title}")
    } else {
      println("FAIL \{o.id}: \{o.title}")
      for f in o.failures {
        println("  - \{f}")
      }
    }
  }
  // サマリ
  let mut passed = 0
  let mut cells = 0
  let mut cells_passed = 0
  let fixtures : Map[String, Bool] = Map([])
  for o in outcomes {
    if o.passed {
      passed += 1
    }
    cells += o.cells
    cells_passed += o.cells_passed
    fixtures[o.fixture] = true
  }
  for o in simplify_outcomes {
    if o.passed {
      passed += 1
    }
    cells += o.cells
    cells_passed += o.cells_passed
    fixtures[o.fixture] = true
  }
  let total_cases = outcomes.length() + simplify_outcomes.length()
  let failed = total_cases - passed
  if simplify_cases.length() > 0 {
    println(
      "ssa_e2e simplify: cases=\{simplify_outcomes.length()} " +
      "applied=[\{e2e_format_reasons(e2e_simplify_applied_totals(simplify_outcomes))}] " +
      "rejected=[\{e2e_format_reasons(e2e_simplify_rejected_totals(simplify_outcomes))}]",
    )
  }
  let (sc_detected, sc_total) = if opts.self_check {
    let r = e2e_self_check(cases, outcomes)
    let s = e2e_self_check_simplify(simplify_cases, simplify_outcomes)
    println("self_check: \{r.0 + s.0}/\{r.1 + s.1} tampered cases detected")
    (r.0 + s.0, r.1 + s.1)
  } else {
    println("self_check: skipped (use --self-check)")
    (0, 0)
  }
  println(
    "ssa_e2e: cases=\{total_cases} fixtures=\{fixtures.length()} passed=\{passed} failed=\{failed} cells=\{cells_passed}/\{cells}",
  )
  let self_check_ok = if opts.self_check {
    sc_detected == sc_total && sc_total > 0
  } else {
    true
  }
  if failed > 0 || !self_check_ok {
    @env.exit(1)
  }
}
