///|
/// Phase 5: 独立 SSA 簡約規則（R01-R05）の 3 者比較 e2e。
///
/// 各ケースは 1 関数の Wasm を持ち、境界入力の各 variant について
/// **簡約 ON（規則を明示）**・**簡約 OFF（規則なし）**・**Node engine オラクル**
/// の 3 者を比較する。結果は i64 で比較し、trap も status/value の一致で検査する。
/// 適用回数は ON で規則別に `ssa_simplify_applied` を assert し、OFF では
/// 全規則 0 であることを assert する。1 ケースにつき ON/OFF 各 1 回だけ
/// native release ビルドし、variant は runner 内で順に呼ぶ（実行時間の抑制）。
///
/// 規則の適用 >0 ケースと =0（非適用）ケースを規則ごとに置く。
/// trap variant は runner が途中終了するため、trap を含むケースは
/// variant を 1 個だけにする（e2e_runner_source_multi の契約）。

///|
struct SimplifyVariant {
  /// Node engine オラクルへ渡す引数（`i32:0x..` / `i64:0x..`）。
  args : Array[String]
  expected_status : String // "ok" | "trap"
  expected_value : String // "i32:0x.." / "i64:0x.." / "void" / "trap:<kind>"
}

///|
struct SimplifyCase {
  id : String
  fixture : String
  title : String
  bytes : Bytes
  /// ON で有効化する規則（`"r01"`..`"r05"`）。1 規則に限定して集計を交絡させない。
  rules : Array[String]
  /// ON 時の規則別適用回数。`rules` の各規則についてこの値と一致すること
  /// （>0 = 適用ケース、0 = 非適用ケース）。全規則 ON のケースでは
  /// 規則ごとに異なる回数を書ける。
  expected_applied : Array[(String, Int32)]
  variants : Array[SimplifyVariant]
}

///|
struct SimplifyOutcome {
  id : String
  fixture : String
  title : String
  mut passed : Bool
  mut cells : Int32
  mut cells_passed : Int32
  failures : Array[String]
  mut off_stats : @w2m.TranspileStats?
  mut on_stats : @w2m.TranspileStats?
  off_values : Array[OracleResult]
  on_values : Array[OracleResult]
  oracle_values : Array[OracleResult]
}

///|
fn SimplifyOutcome::check(
  self : SimplifyOutcome,
  ok : Bool,
  what : String,
) -> Unit {
  self.cells = self.cells + 1
  if ok {
    self.cells_passed = self.cells_passed + 1
  } else {
    self.passed = false
    self.failures.push(what)
  }
}

///|
fn e2e_simplify_count(list : Array[(String, Int32)], key : String) -> Int32 {
  for pair in list {
    let (k, n) = pair
    if k == key {
      return n
    }
  }
  0
}

///|
fn e2e_simplify_total(list : Array[(String, Int32)]) -> Int32 {
  let mut total = 0
  for pair in list {
    let (_, n) = pair
    total += n
  }
  total
}

///|
/// モジュール内の関数数（SSA 統計の期待値）。簡約ケースは通常 1 関数だが、
/// Phase 11 の多値 call / call-once ケースのように補助関数を含むモジュール
/// （2 関数）もあるため、バイト列から決定的に数える。
fn e2e_simplify_expected_funcs(bytes : Bytes) -> Int32 {
  @w2m.decode(bytes).codes.length() catch {
    _ => -1
  }
}

///|
/// OFF（規則なし）の統計: SSA 経路で全関数、適用・不適用とも 0。
fn e2e_simplify_off_stats_ok(
  stats : @w2m.TranspileStats,
  funcs : Int32,
) -> Bool {
  stats.ssa_functions == funcs &&
  funcs > 0 &&
  e2e_simplify_total(stats.ssa_simplify_applied) == 0 &&
  e2e_simplify_total(stats.ssa_simplify_rejected) == 0
}

///|
/// ON の統計: 有効規則の適用回数が期待どおりで、合計も一致する
/// （ケースは 1 規則だけを有効化するため、他規則の混入は不一致になる）。
fn e2e_simplify_applied_match(
  stats : @w2m.TranspileStats,
  rule : String,
  expected : Int32,
) -> Bool {
  e2e_simplify_count(stats.ssa_simplify_applied, rule) == expected
}

///|
fn e2e_simplify_on_stats_ok(
  stats : @w2m.TranspileStats,
  c : SimplifyCase,
  funcs : Int32,
) -> Bool {
  if stats.ssa_functions != funcs || funcs <= 0 {
    return false
  }
  let mut ok = true
  let mut expected_total = 0
  for pair in c.expected_applied {
    let (rule, expected) = pair
    expected_total += expected
    if !e2e_simplify_applied_match(stats, rule, expected) {
      ok = false
    }
  }
  if e2e_simplify_total(stats.ssa_simplify_applied) != expected_total {
    ok = false
  }
  ok
}

///|
fn e2e_simplify_stats_format(stats : @w2m.TranspileStats) -> String {
  "applied=[\{e2e_format_reasons(stats.ssa_simplify_applied)}] " +
  "rejected=[\{e2e_format_reasons(stats.ssa_simplify_rejected)}]"
}

///|
/// variant の期待値と 1 個の結果を比較する。
fn e2e_simplify_value_ok(v : SimplifyVariant, r : OracleResult) -> Bool {
  r.status == v.expected_status && r.value == v.expected_value
}

///|
/// 2 つの結果（status/value）が一致するか。host_calls は e2e fixture では
/// 常に 0 だが、意味論比較なので status/value を正とする。
fn e2e_simplify_results_equal(a : OracleResult, b : OracleResult) -> Bool {
  a.status == b.status && a.value == b.value
}

///|
fn e2e_simplify_variant_exprs(
  variants : Array[SimplifyVariant],
) -> Array[Array[String]] {
  variants.map(fn(v) { v.args.map(fn(s) { e2e_arg_expr(s) }) })
}

///|
/// 指定の簡約設定で 1 関数を transpile する。strict で SSA 経路を固定し、
/// フォールバック（= 規則が実行されない）を検出できるようにする。
fn e2e_simplify_transpile(
  c : SimplifyCase,
  mod_name : String,
  rules : Array[String],
) -> Result[@w2m.TranspileOutput, String] {
  let res : Result[@w2m.TranspileOutput, String] = try {
    let m = @w2m.decode(c.bytes)
    let cfg : @w2m.TranspileConfig = @w2m.TranspileConfig::default(mod_name)
    let ssa : @w2m.SsaOptions = { simplify: rules, verify_each_pass: false, }
    Ok(@w2m.transpile_with_ssa(m, cfg, ssa))
  } catch {
    e => Err("\{e}")
  }
  res
}

///|
/// ON または OFF の生成パッケージを書き出し、native release ビルドして
/// 全 variant を実行する。エラー時は失敗セルを追加して空列を返す。
fn e2e_simplify_build_and_run(
  c : SimplifyCase,
  o : SimplifyOutcome,
  opts : E2eOptions,
  gen_dir : String,
  mod_name : String,
  out : @w2m.TranspileOutput,
  tag : String,
) -> Array[OracleResult] {
  let result : Array[OracleResult] = []
  match e2e_write_package(gen_dir, out) {
    Ok(_) => ()
    Err(e) => {
      o.check(false, "\{tag}-write-package: \{e}")
      return result
    }
  }
  let kind = match e2e_detect_result_kind(c.bytes) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "\{tag}-result-kind: \{e}")
      return result
    }
  }
  let exprs = e2e_simplify_variant_exprs(c.variants)
  match e2e_runner_build_multi(gen_dir, mod_name, kind, exprs, opts.moon_bin) {
    Ok(_) => ()
    Err(e) => {
      o.check(false, "\{tag}-runner-build: \{e}")
      return result
    }
  }
  match e2e_runner_run_multi(gen_dir) {
    Ok(values) => values
    Err(e) => {
      o.check(false, "\{tag}-runner-run: \{e}")
      result
    }
  }
}

///|
fn e2e_simplify_outcome(c : SimplifyCase) -> SimplifyOutcome {
  {
    id: c.id,
    fixture: c.fixture,
    title: c.title,
    passed: true,
    cells: 0,
    cells_passed: 0,
    failures: [],
    off_stats: None,
    on_stats: None,
    off_values: [],
    on_values: [],
    oracle_values: [],
  }
}

///|
fn e2e_run_simplify_case(
  c : SimplifyCase,
  opts : E2eOptions,
) -> SimplifyOutcome {
  let o = e2e_simplify_outcome(c)
  let case_dir = @common.path_join(
    opts.work_root,
    "simplify_" + e2e_sanitize(c.id),
  )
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
  // 1. オラクル（variant ごとに独立実行）
  let oracle_kind = match e2e_detect_result_kind(c.bytes) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "oracle-result-kind: \{e}")
      return o
    }
  }
  let mut oracle_ok = true
  for i, v in c.variants {
    match oracle_run_engine(wasm_path, v.args, "f", oracle_kind, case_dir) {
      Ok(r) => {
        o.oracle_values.push(r)
        o.check(
          e2e_simplify_value_ok(v, r),
          "oracle-expectation[\{i}] expected=(\{v.expected_status},\{v.expected_value}) " +
          "actual=(\{r.status},\{r.value})",
        )
      }
      Err(e) => {
        o.check(false, "oracle-expectation[\{i}]: \{e}")
        oracle_ok = false
      }
    }
  }
  if !oracle_ok {
    return o
  }
  // 2. OFF（規則なし）: 既存経路の意味論を固定する
  let off_dir = @common.path_join(case_dir, "off")
  let off_name = "ssa_e2e_" + e2e_sanitize(c.id) + "_off"
  let off_out = match e2e_simplify_transpile(c, off_name, []) {
    Ok(out) => out
    Err(e) => {
      o.check(false, "off-transpile: \{e}")
      return o
    }
  }
  o.off_stats = Some(off_out.stats)
  let expected_funcs = e2e_simplify_expected_funcs(c.bytes)
  o.check(
    e2e_simplify_off_stats_ok(off_out.stats, expected_funcs),
    "off-ssa-stats functions=\{off_out.stats.ssa_functions} " +
    e2e_simplify_stats_format(off_out.stats),
  )
  o.off_values.append(
    e2e_simplify_build_and_run(c, o, opts, off_dir, off_name, off_out, "off"),
  )
  // 3. ON（規則を明示）: 適用回数を assert し、意味論を OFF/オラクルと比較する
  let on_dir = @common.path_join(case_dir, "on")
  let on_name = "ssa_e2e_" + e2e_sanitize(c.id) + "_on"
  let on_out = match e2e_simplify_transpile(c, on_name, c.rules) {
    Ok(out) => out
    Err(e) => {
      o.check(false, "on-transpile: \{e}")
      return o
    }
  }
  o.on_stats = Some(on_out.stats)
  let expected_applied_text = StringBuilder()
  for i, pair in c.expected_applied {
    let (rule, expected) = pair
    if i > 0 {
      expected_applied_text.write_char(',')
    }
    expected_applied_text.write_string(rule + "=" + expected.to_string())
  }
  o.check(
    e2e_simplify_on_stats_ok(on_out.stats, c, expected_funcs),
    "on-ssa-stats rules=[\{@common.join_strings(c.rules, ",")}] " +
    "expected_applied=[\{expected_applied_text.to_string()}] " +
    e2e_simplify_stats_format(on_out.stats),
  )
  o.on_values.append(
    e2e_simplify_build_and_run(c, o, opts, on_dir, on_name, on_out, "on"),
  )
  // 4. variant ごとの 3 者比較
  let n = c.variants.length()
  if o.off_values.length() != n {
    o.check(false, "off-values length=\{o.off_values.length()} expected \{n}")
  }
  if o.on_values.length() != n {
    o.check(false, "on-values length=\{o.on_values.length()} expected \{n}")
  }
  for i = 0; i < n; i = i + 1 {
    if i < o.off_values.length() {
      let v = c.variants[i]
      let r = o.off_values[i]
      o.check(
        e2e_simplify_value_ok(v, r),
        "off-value[\{i}] expected=(\{v.expected_status},\{v.expected_value}) " +
        "actual=(\{r.status},\{r.value})",
      )
    }
    if i < o.on_values.length() {
      let v = c.variants[i]
      let r = o.on_values[i]
      o.check(
        e2e_simplify_value_ok(v, r),
        "on-value[\{i}] expected=(\{v.expected_status},\{v.expected_value}) " +
        "actual=(\{r.status},\{r.value})",
      )
    }
    if i < o.off_values.length() &&
      i < o.on_values.length() &&
      i < o.oracle_values.length() {
      let off = o.off_values[i]
      let on = o.on_values[i]
      let or = o.oracle_values[i]
      o.check(
        e2e_simplify_results_equal(on, off) &&
        e2e_simplify_results_equal(on, or) &&
        e2e_simplify_results_equal(off, or),
        "differential[\{i}] on=(\{on.status},\{on.value}) " +
        "off=(\{off.status},\{off.value}) " +
        "oracle=(\{or.status},\{or.value})",
      )
    }
  }
  o
}

///|
/// `--self-check`（Phase 5 分）: 簡約ケースの比較器が次の改ざんを検出できること。
/// (a) 期待値の 1 ビット改ざん → オラクル比較が不一致
/// (b) 適用回数期待の +1 改ざん → 統計比較が不一致
/// (c) ON 結果の改ざん → OFF/オラクルとの 3 者比較が不一致
fn e2e_self_check_simplify(
  cases : Array[SimplifyCase],
  outcomes : Array[SimplifyOutcome],
) -> (Int32, Int32) {
  let mut detected = 0
  let mut total = 0
  for i, c in cases {
    let o = outcomes[i]
    match (o.off_values, o.on_values, o.oracle_values) {
      ([off, ..], [on, ..], [or, ..]) => {
        // (a) 期待値の改ざん（先頭 variant）
        total += 1
        let tampered_expected : SimplifyVariant = {
          args: c.variants[0].args,
          expected_status: c.variants[0].expected_status,
          expected_value: e2e_tamper_value(c.variants[0].expected_value),
        }
        if !e2e_simplify_value_ok(tampered_expected, or) {
          detected += 1
        }
        // (b) 適用回数期待の改ざん
        total += 1
        match o.on_stats {
          Some(stats) => {
            let (rule, expected) = c.expected_applied[0]
            if !e2e_simplify_applied_match(stats, rule, expected + 1) {
              detected += 1
            }
          }
          None => ()
        }
        // (b') OFF 統計の改ざん（適用 1 回の捏造）→ OFF 統計比較で検出
        total += 1
        match o.off_stats {
          Some(stats) => {
            let tampered : @w2m.TranspileStats = {
              ..stats,
              ssa_simplify_applied: [("r01", 1)],
            }
            if !e2e_simplify_off_stats_ok(
                tampered,
                e2e_simplify_expected_funcs(c.bytes),
              ) {
              detected += 1
            }
          }
          None => ()
        }
        // (c) ON 結果の改ざん → OFF/オラクル比較で検出
        total += 1
        let tampered_on : OracleResult = {
          status: on.status,
          value: e2e_tamper_value(on.value),
          host_calls: on.host_calls,
        }
        if !e2e_simplify_results_equal(tampered_on, off) ||
          !e2e_simplify_results_equal(tampered_on, or) {
          detected += 1
        }
      }
      _ => ()
    }
  }
  (detected, total)
}

///|
/// ON 実行の規則別適用回数を全ケースで合計し、キー昇順で返す。
fn e2e_simplify_applied_totals(
  outcomes : Array[SimplifyOutcome],
) -> Array[(String, Int32)] {
  let totals : Map[String, Int32] = Map([])
  for o in outcomes {
    match o.on_stats {
      Some(stats) =>
        for pair in stats.ssa_simplify_applied {
          let (key, n) = pair
          if n > 0 {
            let prev = match totals.get(key) {
              Some(v) => v
              None => 0
            }
            totals[key] = prev + n
          }
        }
      None => ()
    }
  }
  let out : Array[(String, Int32)] = []
  totals.each(fn(k, v) { out.push((k, v)) })
  out.sort_by(fn(a, b) { a.0.compare(b.0) })
  out
}

///|
/// ON 実行の不適用理由件数を全ケースで合計し、キー昇順で返す。
fn e2e_simplify_rejected_totals(
  outcomes : Array[SimplifyOutcome],
) -> Array[(String, Int32)] {
  let totals : Map[String, Int32] = Map([])
  for o in outcomes {
    match o.on_stats {
      Some(stats) =>
        for pair in stats.ssa_simplify_rejected {
          let (key, n) = pair
          if n > 0 {
            let prev = match totals.get(key) {
              Some(v) => v
              None => 0
            }
            totals[key] = prev + n
          }
        }
      None => ()
    }
  }
  let out : Array[(String, Int32)] = []
  totals.each(fn(k, v) { out.push((k, v)) })
  out.sort_by(fn(a, b) { a.0.compare(b.0) })
  out
}

///|
fn e2e_addr_offset_case(
  id : String,
  title : String,
  arg : String,
  status : String,
  value : String,
) -> SimplifyCase {
  {
    id,
    fixture: "S10",
    title,
    bytes: e2e_module_mem(
      [0x7F],
      [0x7F],
      [0],
      [
        0x20, 0x00, 0x28, 0x02, 0x04, // local.get 0; i32.load align=2 offset=4
      ],
      1,
      None,
      [],
    ),
    rules: ["addr"],
    expected_applied: [("addr", 0)],
    variants: [{ args: [arg], expected_status: status, expected_value: value, }],
  }
}

///|
/// Phase 5 の簡約ケース定義（境界入力つき）。
///
/// 入力境界は 0, 1, 31, 32, 63, 64, 65, -1, i32.min と負の左辺を含む。
/// 期待値は Wasm 仕様から独立に計算した固定値（engine オラクルとは
/// `oracle-expectation` セルで、ON/OFF 出力とは `differential` セルで
/// 別々に突き合わせる）。
fn e2e_simplify_cases() -> Array[SimplifyCase] {
  [
    // =================================================================
    // R01 Count64: I32WrapI64(I64Popcnt(I64ExtendI32U(x))) -> I32Popcnt(x)
    // =================================================================
    // S-R01-pos: i32 境界をゼロ拡張して 64bit popcnt し、wrap する形。
    {
      id: "S-R01-pos",
      fixture: "S01",
      title: "R01 applies: popcnt of a zero-extended i32 (boundary popcounts)",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, // local.get 0
         0xAD, // i64.extend_i32_u
         0x7B, // i64.popcnt
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r01"],
      expected_applied: [("r01", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000020",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000001f",
        },
        {
          args: ["i32:0x0000ffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000010",
        },
        {
          args: ["i32:0xffff0000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000010",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000d",
        },
      ],
    },
    // S-R01-neg: 任意 i64 の popcnt（ゼロ拡張でない）は不適用。
    {
      id: "S-R01-neg",
      fixture: "S01",
      title: "R01 non-applicable: popcnt of an arbitrary i64 argument",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, // local.get 0（i64）
         0x7B, // i64.popcnt
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r01"],
      expected_applied: [("r01", 0)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000040",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
      ],
    },
    // S-R01-neg-s: 符号拡張版（`i64.extend_i32_s`）も不適用。
    {
      id: "S-R01-neg-s",
      fixture: "S01",
      title: "R01 non-applicable: popcnt of a sign-extended i32",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, // local.get 0（i32）
         0xAC, // i64.extend_i32_s
         0x7B, // i64.popcnt
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r01"],
      expected_applied: [("r01", 0)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000040",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000021",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000001f",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000d",
        },
      ],
    },
    // =================================================================
    // R02 extend/wrap: I32WrapI64(I64ExtendI32S/U(x)) -> x
    // =================================================================
    // S-R02-pos: ゼロ拡張と符号拡張の両形を 1 関数に含める（適用 2 回）。
    {
      id: "S-R02-pos",
      fixture: "S02",
      title: "R02 applies twice: zero- and sign-extend then wrap (2 * zext x)",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, 0xAD, 0xA7, 0xAD, // zext_u(x); wrap; zext_u
         0x20, 0x00, 0xAC, 0xA7, 0xAD, // zext_s(x); wrap; zext_u
         0x7C, // i64.add
      ]),
      rules: ["r02"],
      expected_applied: [("r02", 2)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000001fffffffe",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000100000000",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000fffffffe",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x000000002468acf0",
        },
      ],
    },
    // S-R02-neg: i64->i64 の符号拡張（extend8_s）は in-width-extend で不適用。
    {
      id: "S-R02-neg",
      fixture: "S02",
      title: "R02 non-applicable: wrap after an in-width i64 extend8_s",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, // local.get 0（i64）
         0xC2, // i64.extend8_s
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r02"],
      expected_applied: [("r02", 0)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0x000000000000007f"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000007f",
        },
        {
          args: ["i64:0x0000000000000080"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffff80",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
      ],
    },
    // =================================================================
    // R03 Complement / 0-1
    // =================================================================
    // S-R03-pos-cmp: eqz(cmp) -> dual(cmp)。lt_s を ge_s にする。
    {
      id: "S-R03-pos-cmp",
      fixture: "S03",
      title: "R03 applies: eqz(i32.lt_s) becomes i32.ge_s",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x48, // i32.lt_s
         0x45, // i32.eqz
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 1)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x00000001", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000000", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x80000000", "i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x7fffffff", "i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x80000000", "i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
      ],
    },
    // S-R03-pos-xor: eqz(xor(x, -1)) -> (x == -1)。
    {
      id: "S-R03-pos-xor",
      fixture: "S03",
      title: "R03 applies: eqz(x xor -1) becomes (x == -1)",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, // x
         0x41, 0x7F, // i32.const -1
         0x73, // i32.xor
         0x45, // i32.eqz
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 1)],
      variants: [
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
      ],
    },
    // S-R03-pos-double-eqz: eqz(eqz(cmp)) は 2 回適用され元の cmp に戻る。
    {
      id: "S-R03-pos-double-eqz",
      fixture: "S03",
      title: "R03 applies twice: eqz(eqz(i32.lt_s)) returns to i32.lt_s",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x48, // i32.lt_s
         0x45, // i32.eqz
         0x45, // i32.eqz
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 2)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x00000000", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x80000000", "i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x7fffffff", "i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x80000000", "i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
      ],
    },
    // S-R03-pos-double-xor-i32: xor(x,-1);xor(x,-1) -> x。
    {
      id: "S-R03-pos-double-xor-i32",
      fixture: "S03",
      title: "R03 applies: double i32 complement returns the original bits",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, 0x41, 0x7F, 0x73, // x ^ -1
         0x41, 0x7F, 0x73, // ^ -1
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000000",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x000000007fffffff",
        },
      ],
    },
    // S-R03-pos-double-xor-i64: i64 の二重 complement も値置換で適用。
    {
      id: "S-R03-pos-double-xor-i64",
      fixture: "S03",
      title: "R03 applies: double i64 complement returns the original bits",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, // x
         0x42, 0x7F, // i64.const -1
         0x85, // i64.xor
         0x42, 0x7F, // i64.const -1
         0x85, // i64.xor
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 1)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0xffffffffffffffff",
        },
        {
          args: ["i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x123456789abcdef0",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x8000000000000000",
        },
      ],
    },
    // S-R03-neg: nested eqz without const / xor without const operand は不適用。
    {
      id: "S-R03-neg",
      fixture: "S03",
      title: "R03 non-applicable: nested eqz and xor without a constant",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x45, 0x45, 0xAD, // eqz(eqz(x))
         0x20, 0x00, 0x20, 0x01, 0x73, 0x45, 0xAD, // eqz(x ^ y)
         0x7C, // i64.add
      ]),
      rules: ["r03"],
      expected_applied: [("r03", 0)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x00000001", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0x00000000", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff", "i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i32:0x80000000", "i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i32:0x12345678", "i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i32:0x12345678", "i32:0x9abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
      ],
    },
    // =================================================================
    // R04 シフト量
    // =================================================================
    // S-R04-pos-const: 定数シフト量が幅の倍数（32/64/0）→ 左辺へ置換。
    {
      id: "S-R04-pos-const",
      fixture: "S04",
      title: "R04 applies: shifts by 0/32/64 become the left operand",
      bytes: e2e_module([0x7F, 0x7E], [0x7E], [0], [
        0x20, 0x00, 0x41, 0x20, 0x74, 0xAD, // i32.shl x, 32 -> x
         0x20, 0x01, 0x42, 0xC0, 0x00, 0x87, // i64.shr_s z, 64 -> z
         0x7C, // +
         0x20, 0x00, 0x41, 0x00, 0x76, 0xAD, // i32.shr_u x, 0 -> x
         0x7C, // +
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 3)],
      variants: [
        {
          args: ["i32:0x00000000", "i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001", "i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000003",
        },
        {
          args: ["i32:0xffffffff", "i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000001fffffffd",
        },
        {
          args: ["i32:0x80000000", "i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x8000000100000000",
        },
        {
          args: ["i32:0x12345678", "i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x12345678bf258be0",
        },
        {
          args: ["i32:0x7fffffff", "i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x80000000fffffffe",
        },
      ],
    },
    // S-R04-pos-mask-i64: i64.and(n, 63) の再マスクを省く（動的シフト量）。
    {
      id: "S-R04-pos-mask-i64",
      fixture: "S04",
      title: "R04 applies: i64 shift by a 63-masked amount skips the mask",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0x00, // a
         0x20, 0x01, 0x42, 0x3F, 0x83, // n & 63
         0x86, // i64.shl
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 1)],
      variants: [
        {
          args: ["i64:0x0000000000000000", "i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001", "i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x0000000000000040"],
          expected_status: "ok",
          expected_value: "i64:0xffffffffffffffff",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x0000000000000041"],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffe",
        },
        {
          args: ["i64:0x123456789abcdef0", "i64:0x000000000000001f"],
          expected_status: "ok",
          expected_value: "i64:0x4d5e6f7800000000",
        },
        {
          args: ["i64:0x8000000000000000", "i64:0x0000000000000020"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x000000000000003f"],
          expected_status: "ok",
          expected_value: "i64:0x8000000000000000",
        },
      ],
    },
    // S-R04-pos-mask-i32: i32 版の 31 マスク。
    {
      id: "S-R04-pos-mask-i32",
      fixture: "S04",
      title: "R04 applies: i32 shift by a 31-masked amount skips the mask",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, // a
         0x20, 0x01, 0x41, 0x1F, 0x71, // n & 31
         0x74, // i32.shl
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 1)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000020"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i32:0xffffffff", "i32:0x0000003f"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000000",
        },
        {
          args: ["i32:0x12345678", "i32:0x0000001f"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x80000000", "i32:0x00000040"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000000",
        },
        {
          args: ["i32:0x7fffffff", "i32:0x00000041"],
          expected_status: "ok",
          expected_value: "i64:0x00000000fffffffe",
        },
      ],
    },
    // S-R04-pos-ext: shl/shr_s/shr_u × 符号/ゼロ拡張の 6 パターン（適用 6 回）。
    {
      id: "S-R04-pos-ext",
      fixture: "S04",
      title: "R04 applies 6x: shl/shr_s/shr_u over sign/zero extend of a wrap",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0xA7, 0xAD, 0x86, // shl,  zext(wrap(y))
         0x20, 0x00, 0x20, 0x01, 0xA7, 0xAD, 0x87, // shr_s,zext(wrap(y))
         0x20, 0x00, 0x20, 0x01, 0xA7, 0xAD, 0x88, // shr_u,zext(wrap(y))
         0x7C, 0x7C, // +
         0x20, 0x00, 0x20, 0x01, 0xA7, 0xAC, 0x86, // shl,  sext(wrap(y))
         0x20, 0x00, 0x20, 0x01, 0xA7, 0xAC, 0x87, // shr_s,sext(wrap(y))
         0x20, 0x00, 0x20, 0x01, 0xA7, 0xAC, 0x88, // shr_u,sext(wrap(y))
         0x7C, 0x7C, 0x7C, // +
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 6)],
      variants: [
        {
          args: ["i64:0x0000000000000000", "i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001", "i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000004",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x000000000000001f"],
          expected_status: "ok",
          expected_value: "i64:0x00000002fffffffc",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x0000000000000020"],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffc",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x000000000000003f"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x0000000000000040"],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffa",
        },
        {
          args: ["i64:0x123456789abcdef0", "i64:0x0000000000000041"],
          expected_status: "ok",
          expected_value: "i64:0x6d3a06d3a06d39a0",
        },
        {
          args: ["i64:0x123456789abcdef0", "i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x8000000000000000", "i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x00000000ffffffff", "i64:0x0000000080000000"],
          expected_status: "ok",
          expected_value: "i64:0x00000005fffffffa",
        },
        {
          args: ["i64:0x0123456789abcdef", "i64:0x0000000100000000"],
          expected_status: "ok",
          expected_value: "i64:0x06d3a06d3a06d39a",
        },
      ],
    },
    // S-R04-neg: 非ゼロ定数・下位ビットを保存しないマスク・wrap なし拡張は不適用。
    {
      id: "S-R04-neg",
      fixture: "S04",
      title: "R04 non-applicable: nonzero/mask32/extend without wrap",
      bytes: e2e_module([0x7E, 0x7E, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x42, 0x01, 0x86, // a << 1L
         0x20, 0x00, 0x20, 0x01, 0x42, 0x20, 0x83, 0x86, // a << (x & 32)
         0x85, // xor
         0x20, 0x00, 0x20, 0x02, 0xAD, 0x86, // a << zext(y)
         0x85, // xor
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 0)],
      variants: [
        {
          args: [
            "i64:0x0000000000000000", "i64:0x0000000000000000", "i32:0x00000000",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: [
            "i64:0x0000000000000001", "i64:0x0000000000000000", "i32:0x00000000",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000002",
        },
        {
          args: [
            "i64:0xffffffffffffffff", "i64:0x0000000000000000", "i32:0x00000000",
          ],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffe",
        },
        {
          args: [
            "i64:0x123456789abcdef0", "i64:0x8000000000000000", "i32:0xffffffff",
          ],
          expected_status: "ok",
          expected_value: "i64:0x365cfa89afc56310",
        },
        {
          args: [
            "i64:0xffffffffffffffff", "i64:0x0000000000000020", "i32:0x00000020",
          ],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffe",
        },
        {
          args: [
            "i64:0x8000000000000000", "i64:0x000000000000001f", "i32:0x0000001f",
          ],
          expected_status: "ok",
          expected_value: "i64:0x8000000000000000",
        },
      ],
    },
    // =================================================================
    // R05 上位ゼロ
    // =================================================================
    // S-R05-pos-ext: ゼロ拡張由来の i64 は wrap しても extend_u が冗長。
    {
      id: "S-R05-pos-ext",
      fixture: "S05",
      title: "R05 applies: wrap of a zero-extended value re-extends to the same",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, 0xAD, // i64.extend_i32_u
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000000",
        },
        {
          args: ["i32:0x7fffffff"],
          expected_status: "ok",
          expected_value: "i64:0x000000007fffffff",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x0000000012345678",
        },
      ],
    },
    // S-R05-pos-and: (x & 0xffffffff) は上位 32bit ゼロと構文で判明。
    {
      id: "S-R05-pos-and",
      fixture: "S05",
      title: "R05 applies: i64.and with 0xffffffff proves the upper 32 bits",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, // x
         0x42, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, // i64.const 0xffffffff
         0x83, // i64.and
         0xA7, // i32.wrap_i64
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 1)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0x00000000ffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i64:0x0000000100000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x000000009abcdef0",
        },
      ],
    },
    // S-R05-pos-shr: k >= 32 の shr_u 結果は上位 32bit ゼロ。
    {
      id: "S-R05-pos-shr",
      fixture: "S05",
      title: "R05 applies: i64.shr_u by 32 proves the upper 32 bits are zero",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, 0x42, 0x20, 0x88, // x >>u 32
         0xA7, 0xAD, // wrap; extend_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 1)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000000",
        },
        {
          args: ["i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x0000000012345678",
        },
        {
          args: ["i64:0xffffffff00000000"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
      ],
    },
    // S-R05-pos-popcnt: 計数結果（0..64）も上位 32bit ゼロ。
    {
      id: "S-R05-pos-popcnt",
      fixture: "S05",
      title: "R05 applies: i64.popcnt proves the upper 32 bits are zero",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, 0x7B, // popcnt
         0xA7, 0xAD, // wrap; extend_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 1)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000040",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000020",
        },
      ],
    },
    // S-R05-neg: 任意 i64 引数は上位ゼロ未証明で不適用。
    {
      id: "S-R05-neg",
      fixture: "S05",
      title: "R05 non-applicable: wrap/extend of an arbitrary i64 argument",
      bytes: e2e_module([0x7E], [0x7E], [0], [
        0x20, 0x00, 0xA7, 0xAD, // wrap; extend_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 0)],
      variants: [
        {
          args: ["i64:0x0000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
        {
          args: ["i64:0x8000000000000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0x123456789abcdef0"],
          expected_status: "ok",
          expected_value: "i64:0x000000009abcdef0",
        },
      ],
    },
    // S-R05-neg-const: -1 と 2^32 の定数は上位ゼロ未証明で不適用。
    {
      id: "S-R05-neg-const",
      fixture: "S05",
      title: "R05 non-applicable: i64.const -1 and 2^32 are not upper-zero",
      bytes: e2e_module([], [0x7E], [0], [
        0x42, 0x7F, 0xA7, 0xAD, // (-1L) wrap; extend_u
         0x42, 0x80, 0x80, 0x80, 0x80, 0x10, 0xA7, 0xAD, // (2^32) wrap; extend_u
         0x85, // i64.xor
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 0)],
      variants: [
        {
          args: [],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
      ],
    },
    // =================================================================
    // トラップ保存（簡約しても trap の種類・順序を変えない）
    // =================================================================
    // S-R01-trap: 除算 trap を R01 の入力に置いても trap する。
    {
      id: "S-R01-trap",
      fixture: "S01",
      title: "R01 preserves the div-by-zero trap in the popcnt operand",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x6D, // i32.div_s (traps if b = 0)
         0xAD, 0x7B, 0xA7, 0xAD, // extend_u; popcnt; wrap; extend_u
      ]),
      rules: ["r01"],
      expected_applied: [("r01", 1)],
      variants: [
        {
          args: ["i32:0x00000007", "i32:0x00000000"],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // S-R02-trap: wrap(extend(div)) の div trap を保存。
    {
      id: "S-R02-trap",
      fixture: "S02",
      title: "R02 preserves the div-by-zero trap in the extend/wrap chain",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x6D, // i32.div_s
         0xAD, 0xA7, 0xAD, // extend_u; wrap; extend_u
      ]),
      rules: ["r02"],
      expected_applied: [("r02", 1)],
      variants: [
        {
          args: ["i32:0x00000007", "i32:0x00000000"],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // S-R04-trap: シフト量の div trap を保存（i64.div_s）。
    {
      id: "S-R04-trap",
      fixture: "S04",
      title: "R04 preserves the div-by-zero trap in the shift amount",
      bytes: e2e_module([0x7E, 0x7E, 0x7E], [0x7E], [0], [
        0x20, 0x00, // a
         0x20, 0x01, 0x20, 0x02, 0x7F, // i64.div_s (traps if divisor = 0)
         0xA7, 0xAD, // wrap; extend_u
         0x86, // i64.shl
      ]),
      rules: ["r04"],
      expected_applied: [("r04", 1)],
      variants: [
        {
          args: [
            "i64:0x0000000000000001", "i64:0x0000000000000007", "i64:0x0000000000000000",
          ],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // S-R05-trap: extend_u(div) の trap を保存。
    {
      id: "S-R05-trap",
      fixture: "S05",
      title: "R05 preserves the div-by-zero trap in the proven value",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x6D, // i32.div_s
         0xAD, 0xA7, 0xAD, // extend_u; wrap; extend_u
      ]),
      rules: ["r05"],
      expected_applied: [("r05", 1)],
      variants: [
        {
          args: ["i32:0x00000007", "i32:0x00000000"],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // =================================================================
    // 全規則同時 ON（R01->R05 の固定順・相互作用の確認）
    // =================================================================
    // S-ALL: R01/R02/R03/R04/R05 の互いに素な形を 1 関数に含める。
    // R01 は先に走るため、R05 が R01 の wrap を二重に数えることはない。
    {
      id: "S-ALL",
      fixture: "S06",
      title: "all rules on: one disjoint pattern per rule applies exactly once",
      bytes: e2e_module([0x7F, 0x7E, 0x7E], [0x7E], [0], [
        // R01: zext_u(popcnt32(zext_u(x)))
        0x20, 0x00, 0xAD, 0x7B, 0xA7, 0xAD,
        // R02: wrap(zext_u(x)) を i32.gt_s の左辺に使う
         0x20, 0x00, 0xAD, 0xA7, 0x41, 0x00, 0x4A, 0xAD, 0x7C, // +
        // R03: eqz(i32.lt_s(x, 0)) -> ge_s
         0x20, 0x00, 0x41, 0x00, 0x48, 0x45, 0xAD, 0x7C, // +
        // R04: u << (v & 63)
         0x20, 0x01, 0x20, 0x02, 0x42, 0x3F, 0x83, 0x86, 0x7C, // +
        // R05: zext_u(wrap(u & 0xffffffff))
         0x20, 0x01, 0x42, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, 0x83, 0xA7, 0xAD, 0x7C, // +
      ]),
      rules: ["r01", "r02", "r03", "r04", "r05"],
      expected_applied: [
        ("r01", 1),
        ("r02", 1),
        ("r03", 1),
        ("r04", 1),
        ("r05", 1),
      ],
      variants: [
        {
          args: [
            "i32:0x00000000", "i64:0x0000000000000000", "i64:0x0000000000000000",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: [
            "i32:0x00000001", "i64:0x0000000000000001", "i64:0x0000000000000001",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000006",
        },
        {
          args: [
            "i32:0xffffffff", "i64:0xffffffffffffffff", "i64:0x0000000000000040",
          ],
          expected_status: "ok",
          expected_value: "i64:0x000000010000001e",
        },
        {
          args: [
            "i32:0x80000000", "i64:0x0000000100000000", "i64:0x0000000000000041",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000200000001",
        },
        {
          args: [
            "i32:0x7fffffff", "i64:0x8000000000000000", "i64:0x0000000000000020",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000021",
        },
        {
          args: [
            "i32:0x12345678", "i64:0x123456789abcdef0", "i64:0x000000000000003f",
          ],
          expected_status: "ok",
          expected_value: "i64:0x000000009abcdeff",
        },
        {
          args: [
            "i32:0xffff0000", "i64:0x0000000080000000", "i64:0x000000000000001f",
          ],
          expected_status: "ok",
          expected_value: "i64:0x4000000080000010",
        },
        {
          args: [
            "i32:0x80000000", "i64:0xffffffffffffffff", "i64:0x0000000000000000",
          ],
          expected_status: "ok",
          expected_value: "i64:0x00000000ffffffff",
        },
      ],
    },
    // =================================================================
    // Phase 9: 独立最適化パス（constprop / cse / dce / range）の 3 者比較。
    // 各ケースは 1 パスだけを ON にし、OFF / ON / engine オラクルを比較する。
    // =================================================================
    // S-CONSTPROP-pos: i64.const 7 * 5 を折り畳み、引数 x を足す。
    {
      id: "S-CONSTPROP-pos",
      fixture: "S09",
      title: "constprop folds i64.const 7 * 5 before adding x",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x42, 0x07, 0x42, 0x05, 0x7E, // i64.const 7; i64.const 5; i64.mul
         0x20, 0x00, 0xAD, // local.get 0; i64.extend_i32_u
         0x7C, // i64.add
      ]),
      rules: ["constprop"],
      expected_applied: [("constprop", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000023",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000024",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000100000022",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000080000023",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i64:0x000000001234569b",
        },
      ],
    },
    // S-CONSTPROP-trap: 定数 7 / 0 は trap するので折り畳まない（trap 保存）。
    {
      id: "S-CONSTPROP-trap",
      fixture: "S09",
      title: "constprop preserves the div-by-zero trap (does not fold)",
      bytes: e2e_module([], [0x7F], [0], [
        0x41, 0x07, 0x41, 0x00, 0x6D, // i32.const 7; i32.const 0; i32.div_s
      ]),
      rules: ["constprop"],
      expected_applied: [("constprop", 0)],
      variants: [
        {
          args: [],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // S-CSE-pos: 同じ i32.add(x,y) と extend_u の重複を 2 件統合する。
    {
      id: "S-CSE-pos",
      fixture: "S09",
      title: "cse merges duplicate add and extend (2 applications)",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x6A, 0xAD, // zext_u(x + y)
         0x20, 0x00, 0x20, 0x01, 0x6A, 0xAD, // zext_u(x + y) (duplicate)
         0x7C, // i64.add
      ]),
      rules: ["cse"],
      expected_applied: [("cse", 2)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001", "i32:0x00000002"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000006",
        },
        {
          args: ["i32:0x7fffffff", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000100000000",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0xffffffff", "i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x00000001fffffffc",
        },
        {
          args: ["i32:0x80000000", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000100000000",
        },
      ],
    },
    // S-CSE-neg: 同じ i32.div_s は trap し得るため統合しない（0 件）。
    {
      id: "S-CSE-neg",
      fixture: "S09",
      title: "cse does not merge trapping divisions",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x20, 0x00, 0x20, 0x01, 0x6D, // i32.div_s
         0x20, 0x00, 0x20, 0x01, 0x6D, // i32.div_s (duplicate, trapping)
         0x6A, // i32.add
      ]),
      rules: ["cse"],
      expected_applied: [("cse", 0)],
      variants: [
        {
          args: ["i32:0x00000007", "i32:0x00000002"],
          expected_status: "ok",
          expected_value: "i32:0x00000006",
        },
        {
          args: ["i32:0xffffffff", "i32:0x00000002"],
          expected_status: "ok",
          expected_value: "i32:0x00000000",
        },
        {
          args: ["i32:0x00000007", "i32:0xfffffffe"],
          expected_status: "ok",
          expected_value: "i32:0xfffffffa",
        },
        {
          args: ["i32:0x00000064", "i32:0x00000007"],
          expected_status: "ok",
          expected_value: "i32:0x0000001c",
        },
      ],
    },
    // S-DCE-pos: drop された純粋な加算・乗算チエーンを 6 個削除する。
    {
      id: "S-DCE-pos",
      fixture: "S09",
      title: "dce removes dropped pure chains (drop + 4 defs + 2 consts)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0x00, 0x41, 0x03, 0x6A, 0x1A, // (x + 3); drop
         0x20, 0x00, 0x41, 0x05, 0x6C, 0x1A, // (x * 5); drop
         0x20, 0x00, // x
      ]),
      rules: ["dce"],
      expected_applied: [("dce", 6)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x00000000",
        },
        {
          args: ["i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i32:0x12345678",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i32:0xffffffff",
        },
        {
          args: ["i32:0x80000000"],
          expected_status: "ok",
          expected_value: "i32:0x80000000",
        },
      ],
    },
    // S-DCE-trap: drop だけを消し、div の trap は保存する。
    {
      id: "S-DCE-trap",
      fixture: "S09",
      title: "dce removes the drop but preserves the div-by-zero trap",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0x00, 0x41, 0x00, 0x6D, 0x1A, // (x / 0); drop（常に trap）
         0x41, 0x07, // 7
      ]),
      rules: ["dce"],
      expected_applied: [("dce", 1)],
      variants: [
        {
          args: ["i32:0x00000007"],
          expected_status: "trap",
          expected_value: "trap:divide_by_zero",
        },
      ],
    },
    // S-RANGE-pos: 解析のみ（IR 不変）。and の既知ビットと extend_u の範囲で 2 件。
    {
      id: "S-RANGE-pos",
      fixture: "S09",
      title: "range analysis refines an and-mask and its zero extension (IR unchanged)",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0x00, 0x41, 0x0F, 0x71, // x & 0x0f
         0xAD, // i64.extend_i32_u
      ]),
      rules: ["range"],
      expected_applied: [("range", 2)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000f",
        },
        {
          args: ["i32:0x8000000f"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000f",
        },
        {
          args: ["i32:0x1234567a"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000a",
        },
        {
          args: ["i32:0xfffffff0"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
      ],
    },
    // S-RANGE-neg: 不明な i64.mul は範囲を確定できず適用 0（IR 不変）。
    {
      id: "S-RANGE-neg",
      fixture: "S09",
      title: "range analysis leaves an unknown i64.mul as top (no applications)",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0x00, 0x20, 0x01, 0x7E, // i64.mul
      ]),
      rules: ["range"],
      expected_applied: [("range", 0)],
      variants: [
        {
          args: ["i64:0x0000000000000003", "i64:0x0000000000000005"],
          expected_status: "ok",
          expected_value: "i64:0x000000000000000f",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0xffffffffffffffff"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000001",
        },
        {
          args: ["i64:0x8000000000000000", "i64:0x0000000000000002"],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: ["i64:0xffffffffffffffff", "i64:0x0000000000000002"],
          expected_status: "ok",
          expected_value: "i64:0xfffffffffffffffe",
        },
        {
          args: ["i64:0x123456789abcdef0", "i64:0x0000000000000001"],
          expected_status: "ok",
          expected_value: "i64:0x123456789abcdef0",
        },
      ],
    },
    // =================================================================
    // Phase 10: メモリ・ループ最適化（addr / bce / load-fwd / store-elim / licm）。
    // 各ケースは ON（規則明示）・OFF（規則なし）・engine オラクルの 3 者比較。
    // trap を含むケースは runner の契約により variant を 1 個にする。
    // =================================================================
    // S-ADDR-pos: 1 page メモリ・data 8B。offset=0 の checked load で mem_addr を
    // 省略（addr=1）。境界内外の通常アドレスで値が一致する。
    {
      id: "S-ADDR-pos",
      fixture: "S10",
      title: "addr elides mem_addr for offset=0 checked load (in-bounds)",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        [
          0x20, 0x00, 0x28, 0x02, 0x00, // local.get 0; i32.load align=2 offset=0
        ],
        1,
        None,
        [(0, [0x44, 0x33, 0x22, 0x11, 0x88, 0x77, 0x66, 0x55])],
      ),
      rules: ["addr"],
      expected_applied: [("addr", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x11223344",
        },
        {
          args: ["i32:0x00000004"],
          expected_status: "ok",
          expected_value: "i32:0x55667788",
        },
        {
          args: ["i32:0x00000008"],
          expected_status: "ok",
          expected_value: "i32:0x00000000",
        },
      ],
    },
    // S-ADDR-oob: mem_addr 省略後も checked wrapper の OOB trap が同じ語彙で残る。
    {
      id: "S-ADDR-oob",
      fixture: "S10",
      title: "addr elision keeps the checked OOB trap for addr > 0x7ffffff0",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        [0x20, 0x00, 0x28, 0x02, 0x00],
        1,
        None,
        [],
      ),
      rules: ["addr"],
      expected_applied: [("addr", 1)],
      variants: [
        {
          args: ["i32:0x7ffffff1"],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-ADDR-const-off: const addr 0 + offset 4 を addr + 4 へ即値化（addr=1）。
    {
      id: "S-ADDR-const-off",
      fixture: "S10",
      title: "addr folds mem_addr(const 0, 4) to const + 4",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0x00, 0x28, 0x02, 0x04, // i32.const 0; i32.load align=2 offset=4
        ],
        1,
        None,
        [(0, [0x44, 0x33, 0x22, 0x11, 0x88, 0x77, 0x66, 0x55])],
      ),
      rules: ["addr"],
      expected_applied: [("addr", 1)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x55667788", },
      ],
    },
    // S-ADDR-wrap: param addr + offset 4 は u32 wrap と mem_addr trap を保存し
    // 即値化しない（addr=0）。0xfffffffc + 4 を u32 加算で 0 に折ると誤って成功する。
    e2e_addr_offset_case(
      "S-ADDR-wrap", "addr keeps mem_addr for unknown addr + offset (u32 wrap trap preserved)",
      "i32:0xfffffffc", "trap", "trap:out_of_bounds",
    ),
    e2e_addr_offset_case(
      "S-ADDR-offset-edge", "i32.load offset=4 at 64 KiB boundary succeeds", "i32:0x0000fff8",
      "ok", "i32:0x00000000",
    ),
    e2e_addr_offset_case(
      "S-ADDR-offset-oob", "i32.load offset=4 one byte past 64 KiB traps", "i32:0x0000fff9",
      "trap", "trap:out_of_bounds",
    ),
    e2e_addr_offset_case(
      "S-ADDR-offset-ceiling", "i32.load offset=4 past 0x7FFFFFF0 ceiling traps",
      "i32:0x7fffffed", "trap", "trap:out_of_bounds",
    ),
    // S-BCE-pos: const 0 への 4B load は min 1 page で BCE 証明でき checked を
    // 省略する（bce=1）。
    {
      id: "S-BCE-pos",
      fixture: "S10",
      title: "bce removes the bounds check for a proved const addr",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0x00, 0x28, 0x02, 0x00, // i32.const 0; i32.load align=2 offset=0
        ],
        1,
        None,
        [(0, [0x44, 0x33, 0x22, 0x11])],
      ),
      rules: ["bce"],
      expected_applied: [("bce", 1)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x11223344", },
      ],
    },
    // S-BCE-oob: const 65534 + 4B は 65536 超なので BCE せず OOB trap を残す。
    // addr は offset=0 の checked なので省略される（addr=1, bce=0）。
    {
      id: "S-BCE-oob",
      fixture: "S10",
      title: "bce does not remove the OOB trap for const 65534 + i32.load",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0xFE, 0xFF, 0x03, // i32.const 65534
           0x28, 0x02, 0x00, // i32.load align=2 offset=0
        ],
        1,
        None,
        [],
      ),
      rules: ["bce", "addr"],
      expected_applied: [("addr", 1), ("bce", 0)],
      variants: [
        {
          args: [],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-BCE-zero: 0 page メモリでは下限が 0 なので BCE しない。
    {
      id: "S-BCE-zero",
      fixture: "S10",
      title: "bce rejects when the module has 0 pages of minimum memory",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [0x41, 0x00, 0x28, 0x02, 0x00],
        0,
        None,
        [],
      ),
      rules: ["bce"],
      expected_applied: [("bce", 0)],
      variants: [
        {
          args: [],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-LOAD-FWD: store i32(42) → load i32 同一アドレスを値へ転送（load-fwd=1）。
    {
      id: "S-LOAD-FWD-pos",
      fixture: "S10",
      title: "load-fwd forwards a same-width store to the following load",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        [
          0x20, 0x00, 0x41, 0x2A, 0x36, 0x02, 0x00, // store 42 at addr
           0x20, 0x00, 0x28, 0x02, 0x00, // load i32 at addr
        ],
        1,
        None,
        [],
      ),
      rules: ["load-fwd"],
      expected_applied: [("load-fwd", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x0000002a",
        },
        {
          args: ["i32:0x00000004"],
          expected_status: "ok",
          expected_value: "i32:0x0000002a",
        },
        {
          args: ["i32:0x0000fffc"],
          expected_status: "ok",
          expected_value: "i32:0x0000002a",
        },
      ],
    },
    // S-LOAD-FWD-trap: load を転送しても store の OOB trap は残る。
    {
      id: "S-LOAD-FWD-trap",
      fixture: "S10",
      title: "load-fwd keeps the store trap when the forwarded memory access is OOB",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        [0x20, 0x00, 0x41, 0x2A, 0x36, 0x02, 0x00, 0x20, 0x00, 0x28, 0x02, 0x00],
        1,
        None,
        [],
      ),
      rules: ["load-fwd"],
      expected_applied: [("load-fwd", 1)],
      variants: [
        {
          args: ["i32:0x0000fffe"],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-LOAD-FWD-width: i32.store → i32.load8_u は幅・拡張が違うので転送しない。
    {
      id: "S-LOAD-FWD-width",
      fixture: "S10",
      title: "load-fwd does not forward a partial-width load (i32.load8_u)",
      bytes: e2e_module_mem(
        [0x7F, 0x7F],
        [0x7F],
        [0],
        [
          0x20, 0x00, 0x20, 0x01, 0x36, 0x02, 0x00, // store i32 val at addr
           0x20, 0x00, 0x2D, 0x00, 0x00, // i32.load8_u at addr
        ],
        1,
        None,
        [],
      ),
      rules: ["load-fwd"],
      expected_applied: [("load-fwd", 0)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x0000012c"],
          expected_status: "ok",
          expected_value: "i32:0x0000002c",
        },
        {
          args: ["i32:0x00000004", "i32:0x12345678"],
          expected_status: "ok",
          expected_value: "i32:0x00000078",
        },
        {
          args: ["i32:0x0000fffc", "i32:0x00000080"],
          expected_status: "ok",
          expected_value: "i32:0x00000080",
        },
      ],
    },
    // S-LOAD-FWD-alias: 重なる別アドレスへの store を挟むので転送しない。
    // 誤って第一 store を転送すると 0x11223344 になり、正しくは 0x77883344。
    {
      id: "S-LOAD-FWD-alias",
      fixture: "S10",
      title: "load-fwd does not forward across an overlapping store to addr+2",
      bytes: e2e_module_mem(
        [0x7F, 0x7F, 0x7F],
        [0x7F],
        [0],
        [
          0x20, 0x00, 0x20, 0x01, 0x36, 0x02, 0x00, // store v1 at addr
           0x20, 0x00, 0x41, 0x02, 0x6A, // addr + 2
           0x20, 0x02, 0x36, 0x02, 0x00, // store v2 at addr+2
           0x20, 0x00, 0x28, 0x02, 0x00, // load i32 at addr
        ],
        1,
        None,
        [],
      ),
      rules: ["load-fwd"],
      expected_applied: [("load-fwd", 0)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x11223344", "i32:0x55667788"],
          expected_status: "ok",
          expected_value: "i32:0x77883344",
        },
        {
          args: ["i32:0x00000008", "i32:0x01020304", "i32:0x0a0b0c0d"],
          expected_status: "ok",
          expected_value: "i32:0x0c0d0304",
        },
      ],
    },
    // S-STORE-ELIM-pos: const addr 0 への同幅 2 連続 store。先行 store を除去（1）。
    {
      id: "S-STORE-ELIM-pos",
      fixture: "S10",
      title: "store-elim removes the overwritten store at a proved const address",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0x00, 0x41, 0x01, 0x36, 0x02, 0x00, // store 1 at 0
           0x41, 0x00, 0x41, 0x02, 0x36, 0x02, 0x00, // store 2 at 0
           0x41, 0x00, 0x28, 0x02, 0x00, // load i32 at 0 -> 2
        ],
        1,
        None,
        [],
      ),
      rules: ["store-elim"],
      expected_applied: [("store-elim", 1)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x00000002", },
      ],
    },
    // S-STORE-ELIM-trap: OOB になる 2 連続 store は BCE できないので除去しない
    // （store-elim=0。trap は保存される）。
    {
      id: "S-STORE-ELIM-trap",
      fixture: "S10",
      title: "store-elim keeps stores that may trap (OOB const 65534)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0xFE, 0xFF, 0x03, 0x41, 0x01, 0x36, 0x02, 0x00, 0x41, 0xFE, 0xFF,
          0x03, 0x41, 0x02, 0x36, 0x02, 0x00, 0x41, 0x00,
        ],
        1,
        None,
        [],
      ),
      rules: ["store-elim"],
      expected_applied: [("store-elim", 0)],
      variants: [
        {
          args: [],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-STORE-ELIM-read: store → load → store。間に load があるので先行 store を
    // 除去しない（store-elim=0。除去すると load が初期値 0 を返すはずで検出可能）。
    {
      id: "S-STORE-ELIM-read",
      fixture: "S10",
      title: "store-elim keeps a store observed by an intervening load",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0x00, 0x41, 0x2A, 0x36, 0x02, 0x00, // store 42 at 0
           0x41, 0x00, 0x28, 0x02, 0x00, // load i32 at 0 -> 42
           0x41, 0x00, 0x41, 0x07, 0x36, 0x02, 0x00, // store 7 at 0
        ],
        1,
        None,
        [],
      ),
      rules: ["store-elim"],
      expected_applied: [("store-elim", 0)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x0000002a", },
      ],
    },
    // S-LICM-pos: loop 内の n+n（不変・純粋）をループ外へ hoist し、n 回加算する。
    // n=0 は本体の加算が実行されない zero-trip だが、hoist は同じ制御位置なので
    // 余分な trap/副作用はなく結果は 0 のまま。
    {
      id: "S-LICM-pos",
      fixture: "S10",
      title: "licm hoists invariant n+n out of a loop (zero-trip n=0 safe)",
      bytes: e2e_module([0x7F], [0x7F], [0x01, 0x02, 0x7F], [
        0x20, 0x00, 0x21, 0x01, // local1 = n
         0x02, 0x40, // block
         0x03, 0x40, // loop
         0x20, 0x01, 0x45, 0x0D, 0x01, // if local1 == 0 br_if 1 (exit block)
         0x20, 0x02, // acc
         0x20, 0x00, 0x20, 0x00, 0x6A, // n + n (invariant)
         0x6A, 0x21, 0x02, // acc + (n+n) -> acc
         0x20, 0x01, 0x41, 0x01, 0x6B, 0x21, 0x01, // local1 -= 1
         0x0C, 0x00, // br 0 (continue)
         0x0B, // end loop
         0x0B, // end block
         0x20, 0x02, // return acc
      ]),
      rules: ["licm"],
      expected_applied: [("licm", 1)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x00000000",
        },
        {
          args: ["i32:0x00000001"],
          expected_status: "ok",
          expected_value: "i32:0x00000002",
        },
        {
          args: ["i32:0x00000002"],
          expected_status: "ok",
          expected_value: "i32:0x00000008",
        },
        {
          args: ["i32:0x00000005"],
          expected_status: "ok",
          expected_value: "i32:0x00000032",
        },
      ],
    },
    // S-LICM-trap: loop 内の不変な x / d は trap し得るので hoist しない（licm=0）。
    // cond=1, d=0 では div を実行せず exit するため、誤って hoist すると trap する。
    {
      id: "S-LICM-trap",
      fixture: "S10",
      title: "licm does not hoist a potentially trapping div past the loop guard",
      bytes: e2e_module([0x7F, 0x7F, 0x7F], [0x7F], [0], [
        0x02, 0x40, // block
         0x03, 0x40, // loop
         0x20, 0x00, 0x0D, 0x01, // cond != 0 -> br_if 1 (exit block)
         0x20, 0x01, 0x20, 0x02, 0x6D, 0x1A, // x / d; drop (may trap)
         0x0C, 0x01, // br 1 (exit block)
         0x0B, // end loop
         0x0B, // end block
         0x20, 0x01, // return x
      ]),
      rules: ["licm"],
      expected_applied: [("licm", 0)],
      variants: [
        {
          args: ["i32:0x00000001", "i32:0x0000002a", "i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x0000002a",
        },
        {
          args: ["i32:0x00000000", "i32:0x0000002a", "i32:0x00000002"],
          expected_status: "ok",
          expected_value: "i32:0x0000002a",
        },
      ],
    },

    // =================================================================
    // Phase 11: 式復元 (expr)。単一使用の純粋・非 trap 式を lower が使用箇所へ
    // 展開する。ON（expr 明示）・OFF（規則なし）・engine オラクルの 3 者比較と
    // ssa_simplify_applied で、重複評価・消失・早過ぎる評価・trap 順序を検出する。
    // =================================================================
    // S-EXPR-pos: x * 5 + 7。定数 2 個と mul/add がすべて単一使用の純粋式なので
    // 4 値が展開され、生成コードから let が消える。
    {
      id: "S-EXPR-pos",
      fixture: "S11",
      title: "expr inlines a single-use pure chain (x*5+7)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0x00, // local.get 0
         0x41, 0x05, // i32.const 5
         0x6C, // i32.mul
         0x41, 0x07, // i32.const 7
         0x6A, // i32.add
      ]),
      rules: ["expr"],
      expected_applied: [("expr", 4)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x00000007",
        },
        {
          args: ["i32:0x00000005"],
          expected_status: "ok",
          expected_value: "i32:0x00000020",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i32:0x00000002",
        },
      ],
    },
    // S-EXPR-mem: store(addr, val+1) → load(addr)。純粋な const 1 と add は
    // store の値へ展開されるが、store/load の順序は変わらない。
    {
      id: "S-EXPR-mem",
      fixture: "S11",
      title: "expr inlines pure store value but keeps store-before-load order",
      bytes: e2e_module_mem(
        [0x7F, 0x7F],
        [0x7F],
        [0],
        [
          0x20, 0x00, // local.get 0 (addr)
           0x20, 0x01, // local.get 1 (val)
           0x41, 0x01, // i32.const 1
           0x6A, // i32.add
           0x36, 0x02, 0x00, // i32.store align=2 offset=0
           0x20, 0x00, // local.get 0
           0x28, 0x02, 0x00, // i32.load align=2 offset=0
        ],
        1,
        None,
        [],
      ),
      rules: ["expr"],
      expected_applied: [("expr", 2)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x00000005"],
          expected_status: "ok",
          expected_value: "i32:0x00000006",
        },
        {
          args: ["i32:0x00000004", "i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i32:0x00000000",
        },
        {
          args: ["i32:0x00000008", "i32:0x0000007b"],
          expected_status: "ok",
          expected_value: "i32:0x0000007c",
        },
      ],
    },
    // S-EXPR-load-multi: load の結果を local.tee で保存し、別アドレスへ store した
    // 後に 2 回使う。load を式展開して後続の使用箇所で再読込すると store 後の値が
    // 混ざる（副作用の重複/移動の検出）。正しい結果は 2 * 元の値。
    {
      id: "S-EXPR-load-multi",
      fixture: "S11",
      title: "expr does not duplicate or move a load used around a store",
      bytes: e2e_s11_load_multi_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 2)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x0000000a",
        },
        {
          args: ["i32:0x00000004"],
          expected_status: "ok",
          expected_value: "i32:0x00000020",
        },
      ],
    },
    // S-EXPR-i64-store8: i64.add の結果を単一使用の store 値として i64.store8 へ
    // 展開する。`.to_int()` のレシーバが括弧で包まれた有効な MoonBit 式になること
    // （括弧なしだと `p_1 + p_2.to_int()` になり型エラー）をビルドで固定する。
    {
      id: "S-EXPR-i64-store8",
      fixture: "S11",
      title: "expr inlines i64.add into i64.store8 value with parenthesized to_int",
      bytes: e2e_module_mem(
        [0x7F, 0x7E, 0x7E],
        [0x7E],
        [0],
        [
          0x20, 0x00, // local.get 0 (addr)
           0x20, 0x01, // local.get 1
           0x20, 0x02, // local.get 2
           0x7C, // i64.add
           0x3C, 0x00, 0x00, // i64.store8 align=0 offset=0
           0x42, 0x00, // i64.const 0
        ],
        1,
        None,
        [],
      ),
      rules: ["expr"],
      expected_applied: [("expr", 2)],
      variants: [
        {
          args: [
            "i32:0x00000000", "i64:0x0000000000000005", "i64:0x0000000000000003",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
        {
          args: [
            "i32:0x00000001", "i64:0xffffffffffffffff", "i64:0x0000000000000002",
          ],
          expected_status: "ok",
          expected_value: "i64:0x0000000000000000",
        },
      ],
    },
    // S-EXPR-trap-order: load を if の前に実行し、その結果を then 枝でのみ使う。
    // cond=0 でも OOB load は trap しなければならない（load を枝へ遅らせると
    // trap が消える）。単一 trap variant。
    {
      id: "S-EXPR-trap-order",
      fixture: "S11",
      title: "expr does not delay a trapping load into an untaken branch",
      bytes: e2e_s11_trap_order_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 0)],
      variants: [
        {
          args: ["i32:0x00000000", "i32:0x7fffffff"],
          expected_status: "trap",
          expected_value: "trap:out_of_bounds",
        },
      ],
    },
    // S-EXPR-multi-call: 多値結果 (x, x) を返す call の 2 結果を add で消費する。
    // call は効果 op なので展開せず、戻り値の add だけが展開される。
    {
      id: "S-EXPR-multi-call",
      fixture: "S11",
      title: "expr leaves a multi-value call intact and inlines only the result add",
      bytes: e2e_s11_multi_call_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 1)],
      variants: [
        {
          args: ["i32:0x00000005"],
          expected_status: "ok",
          expected_value: "i32:0x0000000a",
        },
        {
          args: ["i32:0xffffffff"],
          expected_status: "ok",
          expected_value: "i32:0xfffffffe",
        },
      ],
    },
    // S-EXPR-call-once: グローバルを +1 して返す関数を 1 回呼び、結果を 2 回使う。
    // call を式展開すると呼び出しが 2 回になり結果が変わる（副作用の重複検出）。
    {
      id: "S-EXPR-call-once",
      fixture: "S11",
      title: "expr never duplicates a side-effecting call used twice",
      bytes: e2e_s11_call_once_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 3)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x00000002", },
      ],
    },
    // S-EXPR-simd: v128.const 3 個 + v128.xor 2 個 + i32x4.extract_lane。
    // すべて単一使用の純粋整数 SIMD 式。6 値が展開され、描画式は 240 文字を
    // 超えるが文字数ではなくコストで判断される（native ビルドも通す）。
    {
      id: "S-EXPR-simd",
      fixture: "S11",
      title: "expr inlines a pure integer SIMD expression over 240 rendered chars",
      bytes: e2e_s11_simd_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 6)],
      variants: [
        { args: [], expected_status: "ok", expected_value: "i32:0x55555555", },
      ],
    },
    // S-EXPR-atomic: shared memory の i32.atomic.load は単一使用でも展開しない
    // （sync/trap/メモリ効果）。ON/OFF/engine の結果一致と expr=0 を固定する。
    {
      id: "S-EXPR-atomic",
      fixture: "S11",
      title: "expr leaves an atomic load uninlined (expr=0)",
      bytes: e2e_s11_atomic_bytes(),
      rules: ["expr"],
      expected_applied: [("expr", 0)],
      variants: [
        {
          args: ["i32:0x00000000"],
          expected_status: "ok",
          expected_value: "i32:0x11223344",
        },
        {
          args: ["i32:0x00000004"],
          expected_status: "ok",
          expected_value: "i32:0x55667788",
        },
      ],
    },
  ]
}

///|
/// S11: load の結果を local.tee で保存し、store の後に 2 回使う関数。
fn e2e_s11_load_multi_bytes() -> Bytes {
  e2e_module_mem(
    [0x7F],
    [0x7F],
    [1, 1, 0x7F],
    [
      0x20, 0x00, // local.get 0 (addr)
       0x28, 0x02, 0x00, // i32.load align=2 offset=0
       0x22, 0x01, // local.tee 1 (save loaded value)
       0x20, 0x00, // local.get 0
       0x41, 0x01, // i32.const 1
       0x36, 0x02, 0x00, // i32.store align=2 offset=0
       0x20, 0x01, // local.get 1 (original loaded value)
       0x6A, // i32.add
    ],
    1,
    None,
    [(0, [0x05, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00])],
  )
}

///|
/// S11: load を if の前に実行し、その結果を then 枝でのみ使う関数。
fn e2e_s11_trap_order_bytes() -> Bytes {
  e2e_module_mem(
    [0x7F, 0x7F],
    [0x7F],
    [1, 1, 0x7F],
    [
      0x20, 0x01, // local.get 1 (addr)
       0x28, 0x02, 0x00, // i32.load align=2 offset=0
       0x21, 0x02, // local.set 2
       0x20, 0x00, // local.get 0 (cond)
       0x04, 0x7F, // if (result i32)
       0x20, 0x02, // local.get 2
       0x05, // else
       0x20, 0x00, // local.get 0
       0x0B, // end if
    ],
    1,
    None,
    [],
  )
}

///|
/// S11: callee(x) -> (x, x) の多値 call を caller(x) が add で消費する。
fn e2e_s11_multi_call_bytes() -> Bytes {
  let callee : Array[Int32] = [
    0x20, 0x00, // local.get 0
     0x20, 0x00, // local.get 0
  ]
  let caller : Array[Int32] = [
    0x20, 0x00, // local.get 0
     0x10, 0x00, // call 0 (two results)
     0x6A, // i32.add
  ]
  e2e_module_calls(
    [([0x7F], [0x7F, 0x7F]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], callee), ([0], caller)],
    None,
    None,
    [],
  )
}

///|
/// S11: global を +1 して返す helper を 1 回呼び、結果を 2 回使う関数。
fn e2e_s11_call_once_bytes() -> Bytes {
  let helper : Array[Int32] = [
    0x23, 0x00, // global.get 0
     0x41, 0x01, // i32.const 1
     0x6A, // i32.add
     0x24, 0x00, // global.set 0
     0x23, 0x00, // global.get 0
  ]
  let caller : Array[Int32] = [
    0x10, 0x00, // call 0 (side effect: global += 1)
     0x21, 0x00, // local.set 0（caller は引数なしなので local 0）
     0x20, 0x00, // local.get 0
     0x20, 0x00, // local.get 0
     0x6A, // i32.add
  ]
  e2e_module_calls(
    [([], [0x7F])],
    [0, 0],
    [("f", 1)],
    [([0], helper), ([1, 1, 0x7F], caller)],
    Some(e2e_globals([e2e_global_i32(0, true)])),
    None,
    [],
  )
}

///|
/// S11: v128.const A/B/C + xor + xor + i32x4.extract_lane 3。結果は
/// 0x44444444 ^ 0x01010101 ^ 0x10101010 = 0x55555555。
fn e2e_s11_simd_bytes() -> Bytes {
  e2e_module([], [0x7F], [0], [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, // v128.const A
     0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, // v128.const B
     0xFD, 0x51, // v128.xor
     0xFD, 0x0C, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10,
    0x10, 0x10, 0x10, 0x10, 0x10, // v128.const C
     0xFD, 0x51, // v128.xor
     0xFD, 0x1B, 0x03, // i32x4.extract_lane 3
  ])
}

///|
/// S11: shared memory 上の i32.atomic.load。単一使用でも式展開しない。
fn e2e_s11_atomic_bytes() -> Bytes {
  e2e_module_mem_shared(
    [0x7F],
    [0x7F],
    [0],
    [
      0x20, 0x00, // local.get 0 (addr)
       0xFE, 0x10, 0x02, 0x00, // i32.atomic.load align=2 offset=0
    ],
    1,
    1,
    [(0, [0x44, 0x33, 0x22, 0x11, 0x88, 0x77, 0x66, 0x55])],
  )
}
