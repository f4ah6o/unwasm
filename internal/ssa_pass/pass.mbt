///|
/// Phase 5/9/10/11 の独立 SSA 簡約パス・解析の公開 API
/// （R01-R05 + constprop / cse / dce / range + load-fwd / store-elim /
/// licm / addr / bce + expr）。
///
/// 位置づけ（`docs/ssa/design.md` §2/§10/§12.29）:
///   Builder → Verifier → **本パス（独立・ON/OFF 可）** → 再検証 → lower
///
/// 決定論:
/// - 規則は r01 → r02 → r03 → r04 → r05 → constprop → cse → dce → range →
///   load-fwd → store-elim → licm → addr → bce → expr の固定順で 1 回ずつ走査する
///   （Phase 9 は r01..r05 の後、Phase 10 はさらにその後、Phase 11 は最後）。
/// - `applied` は常に 15 要素（上記固定順、0 件も含む）。`rejected` は件数 > 0 の
///   理由キーだけを `String::compare`（shortlex）昇順で返す。
/// - Map の反復順・ハッシュ順に依存しない。
///
/// 意味保存:
/// - 書き換えは既存 op の kind 差し替えと既存値への置換だけで、新しい演算・値を作らない
///   （`Op.pos` を再採番しない。design §6.2 追記）。
/// - trap・副作用を持つ演算は削除しない。R01-R05 の scoped DCE は今回の書換えで
///   未使用になった movable 値だけ、独立 DCE は使われない movable 値と no-op の
///   `Drop` を削除する（`dce.mbt`）。`local_inits` の合成 init Const は削除しない。
/// - 書換え対象は整数演算・`select` と R01-R05 の構文パターンのみ。浮動小数点
///   （NaN 自由度）・メモリ・呼び出し・制御・状態写像には触れない。
/// - `range` は解析のみで IR を変更しない。
///
/// Verifier:
/// - `verify_each_pass = true`（テスト・`--verify-each-pass`）では、有効化された
///   パスの後ごとに `@ssa.verify` を通し、DCE / store-elim は直前に前検査も
///   行う。違反はバグとして `SimplifyError` を raise し、握り潰さない
///   （design §1-6）。root は前後でも verify してよい（二重検査は許容）。
/// - `verify_each_pass = false`（通常ビルドの既定）では、パスごとの全走査を
///   省き、`simplify` の入口（前検査）と出口で 1 回ずつ集約して検証する。
///   DCE / store-elim の直前検査は安全のため通常モードでも残す。
/// - 無効化された規則のパスは存在しないため、全規則 OFF では何もしない（恒等）。
///
/// 解析キャッシュ:
/// - `simplify` 内で `analyze_ranges` の結果を共有し、IR が変わらない連続パス
///   （range → load-fwd → store-elim → addr/bce）では再計算しない。IR を実際に
///   変更したパス（`applied > 0`）の後だけ破棄する。
/// - `plan_licm` の結果は licm と expr で共有する（IR 不変のため 1 回だけ）。

///|
/// 簡約パス・解析の個別 ON/OFF。既定は全 OFF（既存経路の出力を変えない）。
///
/// Phase 5 の R01-R05 に加え、Phase 9 の独立パス
/// `constprop`（定数伝播）/ `cse`（共通部分式除去）/ `dce`（未使用値除去）/
/// `range`（範囲解析・解析のみで IR 不変）を個別に制御する。Phase 10 で
/// `addr`（アドレス簡約）/ `bce`（境界検査除去）/ `load-fwd`（ロード転送）/
/// `store-elim`（冗長ストア除去）/ `licm`（ループ不変式移動）を追加した。
/// `addr` / `bce` / `licm` は lower 時の解析・コード生成フラグとして適用され、
/// `simplify` では同じ規則名で計画・適用件数を観測できる（IR は不変）。
/// Phase 11 の `expr`（式復元）も lower 時のコード生成計画で、IR は不変。
/// 規則の実行順は `simplify` の固定順
/// （r01→r05→constprop→cse→dce→range→load-fwd→store-elim→licm→addr→bce→expr）。
///
/// `has_memory` / `mem_min_pages` は Phase 10 の BCE・冗長ストア除去が
/// モジュールの初期メモリ下限を使うための入力。既定は「不明」（false / 0）で、
/// この場合 BCE は適用されず、ストアの非 trap 証明はガードアクセスに限る。
/// メモリは grow で拡大するだけで縮小しないため、初期 min ページ数は関数実行中の
/// 安全な下限として使える。
pub(all) struct PassConfig {
  enable_r01 : Bool
  enable_r02 : Bool
  enable_r03 : Bool
  enable_r04 : Bool
  enable_r05 : Bool
  enable_constprop : Bool
  enable_cse : Bool
  enable_dce : Bool
  enable_range : Bool
  enable_addr : Bool
  enable_bce : Bool
  enable_load_fwd : Bool
  enable_store_elim : Bool
  enable_licm : Bool
  enable_expr : Bool
  /// Phase 19 B 候補: i64 demanded-bits 計画（lower 時、既定 OFF）。
  enable_demand_i64 : Bool
  /// Phase 24: 保守的・trap 安全な opt-in SROA パス（D1 store→load forwarding、既定 OFF）。
  enable_sroa : Bool
  has_memory : Bool
  mem_min_pages : Int32
  mem_shared : Bool
  /// 各パスの直後に `@ssa.verify` を実行するか。既定 false（入口・出口で集約）。
  /// テスト（`PassConfig::all` / `t_only`）と CLI `--verify-each-pass` で true。
  verify_each_pass : Bool
}

///|
pub fn PassConfig::default() -> PassConfig {
  {
    enable_r01: false,
    enable_r02: false,
    enable_r03: false,
    enable_r04: false,
    enable_r05: false,
    enable_constprop: false,
    enable_cse: false,
    enable_dce: false,
    enable_range: false,
    enable_addr: false,
    enable_bce: false,
    enable_load_fwd: false,
    enable_store_elim: false,
    enable_licm: false,
    enable_expr: false,
    enable_demand_i64: false,
    enable_sroa: false,
    has_memory: false,
    mem_min_pages: 0,
    mem_shared: false,
    verify_each_pass: false,
  }
}

///|
/// 全規則 ON（テスト・`--ssa-simplify=all` 相当）。実運用の既定には使わない。
/// `has_memory=false` / `mem_min_pages=0` のため、BCE / store-elim のメモリ依存
/// 証明はこの config 単体では効かない。CLI の `all` と同等にするには
/// `ModulePlan` のメモリ情報（`has_memory` / `mem_min_pages`）を設定すること。
pub fn PassConfig::all() -> PassConfig {
  {
    enable_r01: true,
    enable_r02: true,
    enable_r03: true,
    enable_r04: true,
    enable_r05: true,
    enable_constprop: true,
    enable_cse: true,
    enable_dce: true,
    enable_range: true,
    enable_addr: true,
    enable_bce: true,
    enable_load_fwd: true,
    enable_store_elim: true,
    enable_licm: true,
    enable_expr: true,
    enable_demand_i64: false,
    enable_sroa: false,
    has_memory: false,
    mem_min_pages: 0,
    mem_shared: false,
    verify_each_pass: true,
  }
}

///|
/// 1 関数分の簡約結果。
/// - `func`: 簡約後 IR（規則 OFF なら入力と同一）。
/// - `applied`: 規則別適用回数（常に 15 要素: r01..r05, constprop, cse, dce,
///   range, load-fwd, store-elim, licm, addr, bce, expr の固定順。0 件も含む）。
/// - `rejected`: 不適用理由キー別件数（件数 > 0 のみ、キー昇順）。
///
/// 件数は Int32。root は関数横断で加算して `TranspileStats` に記録する。
pub(all) struct SimplifyResult {
  func : @ssa.Func
  applied : Array[(String, Int32)]
  rejected : Array[(String, Int32)]
}

///|
/// Phase 21 (Agent D): `simplify_with_plans` が最終 IR 上で計算した lower 用計画。
/// lower 側での重複再計算を省くためにそのまま渡す（結果はビット同一）。
pub(all) struct PrecomputedPlans {
  memory : MemoryPlan?
  licm : LicmPlan?
  expr : ExprPlan?
  demand_i64 : DemandI64Plan?
  validity : PlanValidity?
}

///|
pub fn PrecomputedPlans::none() -> PrecomputedPlans {
  { memory: None, licm: None, expr: None, demand_i64: None, validity: None, }
}

///|
/// 簡約パスの内部エラー（Verifier 失敗 = 実装バグの表面化）。
pub(all) suberror SimplifyError {
  VerifyFailed(String)
}

///|
pub impl Show for SimplifyError with fn output(self, logger) {
  match self {
    VerifyFailed(msg) => {
      logger.write_string("SimplifyError: ")
      logger.write_string(msg)
    }
  }
}

///|
pub fn simplify(
  f : @ssa.Func,
  config : PassConfig,
) -> SimplifyResult raise SimplifyError {
  simplify_with_plans(f, config).0
}

///|
/// `simplify` と同一の簡約を行い、最終 IR 上で計算した lower 用計画も返す。
pub fn simplify_with_plans(
  f : @ssa.Func,
  config : PassConfig,
  already_verified~ : Bool = false,
) -> (SimplifyResult, PrecomputedPlans) raise SimplifyError {
  let applied_totals : Map[String, Int32] = Map([])
  let rejected_totals : Map[String, Int32] = Map([])
  let mut current = f
  let verify_each = config.verify_each_pass
  let any_enabled = config.enable_r01 ||
    config.enable_r02 ||
    config.enable_r03 ||
    config.enable_r04 ||
    config.enable_r05 ||
    config.enable_constprop ||
    config.enable_cse ||
    config.enable_dce ||
    config.enable_range ||
    config.enable_load_fwd ||
    config.enable_store_elim ||
    config.enable_addr ||
    config.enable_bce ||
    config.enable_licm ||
    config.enable_expr ||
    config.enable_demand_i64 ||
    config.enable_sroa
  // 通常モード（verify_each_pass=false）は入口で 1 回検証する（不正 IR を
  // 最初のパスで隠さない）。verify_each_pass=true では各パスの直後に検証し、
  // 既存の「パス後 Verifier」メッセージを維持する。
  if any_enabled && !verify_each && !already_verified {
    check_verified_before("simplify", current)
  }
  // 連続する非変更パスで共有する解析キャッシュ。IR を変更したパスの後だけ
  // 破棄する。
  let mut cached_ranges : RangeAnalysis? = None
  let mut cached_memory : MemoryPlan? = None
  let mut cached_licm : LicmPlan? = None
  let mut cached_expr : ExprPlan? = None
  let mut cached_demand_i64 : DemandI64Plan? = None
  let mut cached_defs : FixedArray[@ssa.Op?]? = None
  let get_defs = fn(func : @ssa.Func) -> FixedArray[@ssa.Op?] {
    match cached_defs {
      Some(d) => d
      None => {
        let d : FixedArray[@ssa.Op?] = FixedArray::make(
          func.values.length(),
          None,
        )
        collect_defs_arr(func.body, d)
        cached_defs = Some(d)
        d
      }
    }
  }
  if config.enable_r01 {
    let outcome = scan_rule_with_defs(current, R01, get_defs(current))
    current = outcome.func
    if outcome.applied > 0 {
      cached_defs = None
    }
    accumulate(applied_totals, "r01", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("r01", current)
    }
  }
  if config.enable_r02 {
    let outcome = scan_rule_with_defs(current, R02, get_defs(current))
    current = outcome.func
    if outcome.applied > 0 {
      cached_defs = None
    }
    accumulate(applied_totals, "r02", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("r02", current)
    }
  }
  if config.enable_r03 {
    let outcome = scan_rule_with_defs(current, R03, get_defs(current))
    current = outcome.func
    if outcome.applied > 0 {
      cached_defs = None
    }
    accumulate(applied_totals, "r03", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("r03", current)
    }
  }
  if config.enable_r04 {
    let outcome = scan_rule_with_defs(current, R04, get_defs(current))
    current = outcome.func
    if outcome.applied > 0 {
      cached_defs = None
    }
    accumulate(applied_totals, "r04", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("r04", current)
    }
  }
  if config.enable_r05 {
    let outcome = scan_rule_with_defs(current, R05, get_defs(current))
    current = outcome.func
    if outcome.applied > 0 {
      cached_defs = None
    }
    accumulate(applied_totals, "r05", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("r05", current)
    }
  }
  // Phase 9: 独立パス（r01..r05 の後、固定順で 1 回ずつ走査する）。
  if config.enable_constprop {
    let outcome = constprop_pass(current)
    current = outcome.func
    accumulate(applied_totals, "constprop", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("constprop", current)
    }
  }
  if config.enable_cse {
    let outcome = cse_pass(current)
    current = outcome.func
    accumulate(applied_totals, "cse", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("cse", current)
    }
  }
  if config.enable_dce {
    // DCE 前の検証を維持する（通常モードは入口で検証済み）。
    if verify_each {
      check_verified_before("dce", current)
    }
    let outcome = dce_pass(current)
    current = outcome.func
    accumulate(applied_totals, "dce", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if verify_each {
      check_verified("dce", current)
    }
  }
  if config.enable_range {
    // 範囲解析は解析のみ（IR 不変）。事実は analyze_ranges(f) の公開 API から引く。
    // 結果は後続の load-fwd / store-elim / addr・bce と共有する。
    let analysis = match cached_ranges {
      Some(a) => a
      None => {
        let a = analyze_ranges(current)
        cached_ranges = Some(a)
        a
      }
    }
    accumulate(applied_totals, "range", analysis.applied)
    accumulate_rejected(rejected_totals, analysis.rejected)
    if verify_each {
      check_verified("range", current)
    }
  }
  // Phase 10: SSA レベルのメモリ最適化（固定順）。
  if config.enable_load_fwd {
    let ranges = match cached_ranges {
      Some(a) => a
      None => {
        let a = analyze_ranges(current)
        cached_ranges = Some(a)
        a
      }
    }
    let outcome = load_fwd_pass_with_ranges(current, ranges)
    current = outcome.func
    accumulate(applied_totals, "load-fwd", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if outcome.applied > 0 {
      // IR が変わったので範囲キャッシュを破棄する。
      cached_ranges = None
    }
    if verify_each {
      check_verified("load-fwd", current)
    }
  }
  if config.enable_store_elim {
    if verify_each {
      check_verified_before("store-elim", current)
    }
    let ranges = match cached_ranges {
      Some(a) => a
      None => {
        let a = analyze_ranges(current)
        cached_ranges = Some(a)
        a
      }
    }
    let outcome = store_elim_pass_with_ranges(current, config, ranges)
    current = outcome.func
    accumulate(applied_totals, "store-elim", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if outcome.applied > 0 {
      cached_ranges = None
    }
    if verify_each {
      check_verified("store-elim", current)
    }
  }
  // Phase 24: 保守的・trap 安全な opt-in SROA（store-elim の後、addr/bce の前）。
  if config.enable_sroa {
    let outcome = sroa_pass(
      current,
      mem_plan_info_of(config),
      config.mem_shared,
    )
    current = outcome.func
    accumulate(applied_totals, "sroa", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    if outcome.applied > 0 {
      cached_ranges = None
      cached_defs = None
    }
    if verify_each {
      check_verified("sroa", current)
    }
  }
  // Phase 10: addr / bce / licm は lower 時の解析・コード生成フラグ。
  // simplify では計画・適用件数を観測する（IR は解析のみで不変）。
  if config.enable_addr || config.enable_bce {
    let ranges = match cached_ranges {
      Some(a) => a
      None => {
        let a = analyze_ranges(current)
        cached_ranges = Some(a)
        a
      }
    }
    let plan = plan_memory_with_ranges(
      current,
      mem_plan_info_of(config),
      ranges,
    )
    cached_memory = Some(plan)
    accumulate(applied_totals, "addr", plan.addr_applied)
    accumulate(applied_totals, "bce", plan.bce_applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    if verify_each {
      check_verified("addr/bce", current)
    }
  }
  if config.enable_licm {
    let plan = plan_licm(current, true)
    cached_licm = Some(plan)
    accumulate(applied_totals, "licm", plan.applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    if verify_each {
      check_verified("licm", current)
    }
  }
  // Phase 11: 式復元は lower 時のコード生成計画（IR は不変）。
  // LICM が有効なら hoist 対象を式展開から除外し、LICM の効果を保つ。
  if config.enable_expr {
    let hoist_excluded = if config.enable_licm {
      let plan = match cached_licm {
        Some(p) => p
        None => plan_licm(current, true)
      }
      plan.hoisted_positions()
    } else {
      Map([])
    }
    let plan = plan_expr(current, true, hoist_excluded)
    cached_expr = Some(plan)
    accumulate(applied_totals, "expr", plan.applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    if verify_each {
      check_verified("expr", current)
    }
  }
  // Phase 19 (B): i64 demanded-bits は lower 時計画（IR は不変）。
  // IR を変更する全パスの後に置き、lower が最終 IR から再計算する計画と
  // 同じ適用件数・拒否理由を統計へ出す。
  if config.enable_demand_i64 {
    let plan = plan_demand_i64(current, true)
    cached_demand_i64 = Some(plan)
    accumulate(applied_totals, "demand-i64", plan.applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    // Phase 20 (B): 適用失敗の統計も同じ集約へ載せる（`demand-i64:*` キー）。
    accumulate_rejected(rejected_totals, plan.stats_entries())
    if verify_each {
      check_verified("demand-i64", current)
    }
  }
  // 通常モードは IR を変更したパスがあった場合のみ出口検証する（無変更時は入口検証済み）。
  if any_enabled && !verify_each {
    let mut mutated_ir = false
    for
      k in [
        "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "load-fwd",
        "store-elim",
      ] {
      match applied_totals.get(k) {
        Some(n) => if n > 0 { mutated_ir = true }
        None => ()
      }
    }
    if mutated_ir || !already_verified {
      check_verified("simplify", current)
    }
  }
  // 全規則 OFF は恒等（root 側も空規則列では呼ばない）。Verifier も通さない。
  let applied : Array[(String, Int32)] = []
  let keys : Array[String] = [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ]
  if config.enable_demand_i64 {
    keys.push("demand-i64")
  }
  for key in keys {
    let count = match applied_totals.get(key) {
      Some(n) => n
      None => 0
    }
    applied.push((key, count))
  }
  let rejected = rejected_list(rejected_totals)
  (
    { func: current, applied, rejected, },
    {
      memory: cached_memory,
      licm: cached_licm,
      expr: cached_expr,
      demand_i64: cached_demand_i64,
      validity: if cached_memory is Some(_) ||
        cached_licm is Some(_) ||
        cached_expr is Some(_) ||
        cached_demand_i64 is Some(_) {
        Some(make_plan_validity(current, config))
      } else {
        None
      },
    },
  )
}

///|
fn accumulate(totals : Map[String, Int32], key : String, count : Int32) -> Unit {
  if count <= 0 {
    return
  }
  match totals.get(key) {
    Some(n) => totals[key] = n + count
    None => totals[key] = count
  }
}

///|
fn accumulate_rejected(
  totals : Map[String, Int32],
  rejected : Array[(String, Int32)],
) -> Unit {
  for pair in rejected {
    accumulate(totals, pair.0, pair.1)
  }
}

///|
/// パス前 Verifier（DCE の前検査）。不正な IR をパスで隠さない。
fn check_verified_before(
  pass : String,
  f : @ssa.Func,
) -> Unit raise SimplifyError {
  let errors = @ssa.verify(f)
  if errors.length() > 0 {
    let sb = StringBuilder()
    sb.write_string("verifier failed before ")
    sb.write_string(pass)
    sb.write_string(" (")
    sb.write_string(errors.length().to_string())
    sb.write_string(" error(s)): ")
    let mut first = true
    for e in errors {
      if !first {
        sb.write_string("; ")
      }
      first = false
      sb.write_string("\{e}")
    }
    raise VerifyFailed(sb.to_string())
  }
}

///|
/// パス後 Verifier。1 件でも違反があれば、位置とコードを含む決定的なメッセージで
/// `SimplifyError` を raise する（実装バグを隠さない）。
fn check_verified(rule : String, f : @ssa.Func) -> Unit raise SimplifyError {
  let errors = @ssa.verify(f)
  if errors.length() > 0 {
    let sb = StringBuilder()
    sb.write_string("verifier failed after ")
    sb.write_string(rule)
    sb.write_string(" (")
    sb.write_string(errors.length().to_string())
    sb.write_string(" error(s)): ")
    let mut first = true
    for e in errors {
      if !first {
        sb.write_string("; ")
      }
      first = false
      sb.write_string("\{e}")
    }
    raise VerifyFailed(sb.to_string())
  }
}
