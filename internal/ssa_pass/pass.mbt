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
/// - 有効化されたパスの後ごとに `@ssa.verify` を通し、DCE は直前に前検査も行う。
///   違反はバグとして `SimplifyError` を raise し、握り潰さない（design §1-6）。
///   root は前後でも verify してよい（二重検査は許容）。
/// - 無効化された規則のパスは存在しないため、全規則 OFF では何もしない（恒等）。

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
  // Phase 19: 実験的最適化（既定 OFF。明示指定時のみ有効）。
  // demand = Agent A（需要ビット・レーン）、alias-mem / stack-sroa = Agent B、
  // loop-bce / unroll = Agent C。
  enable_demand : Bool
  enable_alias_mem : Bool
  enable_stack_sroa : Bool
  enable_loop_bce : Bool
  enable_unroll : Bool
  has_memory : Bool
  mem_min_pages : Int32
  // Phase 19 Agent B: 共有メモリ（threads）では別スレッドが任意の store を
  // 観測・変更し得るため、alias-mem / stack-sroa は共有メモリを丸ごと除外する。
  // 既定 false（不明も保守的に非共有として扱わないよう root が plan.mem_shared を渡す）。
  mem_shared : Bool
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
    enable_demand: false,
    enable_alias_mem: false,
    enable_stack_sroa: false,
    enable_loop_bce: false,
    enable_unroll: false,
    has_memory: false,
    mem_min_pages: 0,
    mem_shared: false,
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
    enable_demand: false,
    enable_alias_mem: false,
    enable_stack_sroa: false,
    enable_loop_bce: false,
    enable_unroll: false,
    has_memory: false,
    mem_min_pages: 0,
    mem_shared: false,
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
  let applied_totals : Map[String, Int32] = Map([])
  let rejected_totals : Map[String, Int32] = Map([])
  let mut current = f
  if config.enable_r01 {
    let outcome = scan_rule(current, R01)
    current = outcome.func
    accumulate(applied_totals, "r01", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("r01", current)
  }
  if config.enable_r02 {
    let outcome = scan_rule(current, R02)
    current = outcome.func
    accumulate(applied_totals, "r02", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("r02", current)
  }
  if config.enable_r03 {
    let outcome = scan_rule(current, R03)
    current = outcome.func
    accumulate(applied_totals, "r03", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("r03", current)
  }
  if config.enable_r04 {
    let outcome = scan_rule(current, R04)
    current = outcome.func
    accumulate(applied_totals, "r04", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("r04", current)
  }
  if config.enable_r05 {
    let outcome = scan_rule(current, R05)
    current = outcome.func
    accumulate(applied_totals, "r05", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("r05", current)
  }
  // Phase 9: 独立パス（r01..r05 の後、固定順で 1 回ずつ走査する）。
  if config.enable_constprop {
    let outcome = constprop_pass(current)
    current = outcome.func
    accumulate(applied_totals, "constprop", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("constprop", current)
  }
  if config.enable_cse {
    let outcome = cse_pass(current)
    current = outcome.func
    accumulate(applied_totals, "cse", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("cse", current)
  }
  if config.enable_dce {
    // DCE 前の検証を維持する（不正 IR を DCE で隠さない）。
    check_verified_before("dce", current)
    let outcome = dce_pass(current)
    current = outcome.func
    accumulate(applied_totals, "dce", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("dce", current)
  }
  if config.enable_range {
    // 範囲解析は解析のみ（IR 不変）。事実は analyze_ranges(f) の公開 API から引く。
    let analysis = analyze_ranges(current)
    accumulate(applied_totals, "range", analysis.applied)
    accumulate_rejected(rejected_totals, analysis.rejected)
    check_verified("range", current)
  }
  // Phase 19: 実験的最適化（既定 OFF・明示指定時のみ）。
  // 実行順は range の事実 → 別名解析・スロット昇格 → 需要解析 → ループ解析。
  if config.enable_alias_mem {
    let outcome = alias_mem_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "alias-mem", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("alias-mem", current)
  }
  if config.enable_stack_sroa {
    let outcome = stack_sroa_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "stack-sroa", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("stack-sroa", current)
  }
  // Phase 10: SSA レベルのメモリ最適化（固定順）。
  if config.enable_load_fwd {
    let outcome = load_fwd_pass(current)
    current = outcome.func
    accumulate(applied_totals, "load-fwd", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("load-fwd", current)
  }
  if config.enable_store_elim {
    check_verified_before("store-elim", current)
    let outcome = store_elim_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "store-elim", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("store-elim", current)
  }
  // Phase 10: addr / bce / licm は lower 時の解析・コード生成フラグ。
  // simplify では計画・適用件数を観測する（IR は解析のみで不変）。
  if config.enable_addr || config.enable_bce {
    let plan = plan_memory(current, mem_plan_info_of(config))
    accumulate(applied_totals, "addr", plan.addr_applied)
    accumulate(applied_totals, "bce", plan.bce_applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    check_verified("addr/bce", current)
  }
  if config.enable_licm {
    let plan = plan_licm(current, true)
    accumulate(applied_totals, "licm", plan.applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    check_verified("licm", current)
  }
  // Phase 11: 式復元は lower 時のコード生成計画（IR は不変）。
  // LICM が有効なら hoist 対象を式展開から除外し、LICM の効果を保つ。
  if config.enable_expr {
    let hoist_excluded = if config.enable_licm {
      plan_licm(current, true).hoisted_positions()
    } else {
      Map([])
    }
    let plan = plan_expr(current, true, hoist_excluded)
    accumulate(applied_totals, "expr", plan.applied)
    accumulate_rejected(rejected_totals, plan.rejected)
    check_verified("expr", current)
  }
  // Phase 19: 実験的パス（需要・ループ）は addr/bce/expr の後段で実行する。
  if config.enable_demand {
    let outcome = demand_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "demand", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("demand", current)
  }
  if config.enable_loop_bce {
    let outcome = loop_bce_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "loop-bce", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("loop-bce", current)
  }
  if config.enable_unroll {
    let outcome = loop_unroll_pass(current, config)
    current = outcome.func
    accumulate(applied_totals, "unroll", outcome.applied)
    accumulate_rejected(rejected_totals, outcome.rejected)
    check_verified("unroll", current)
  }
  // 全規則 OFF は恒等（root 側も空規則列では呼ばない）。Verifier も通さない。
  let applied : Array[(String, Int32)] = []
  let keys : Array[String] = [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ]
  if config.enable_demand {
    keys.push("demand")
  }
  if config.enable_alias_mem {
    keys.push("alias-mem")
  }
  if config.enable_stack_sroa {
    keys.push("stack-sroa")
  }
  if config.enable_loop_bce {
    keys.push("loop-bce")
  }
  if config.enable_unroll {
    keys.push("unroll")
  }
  for key in keys {
    let count = match applied_totals.get(key) {
      Some(n) => n
      None => 0
    }
    applied.push((key, count))
  }
  let rejected = rejected_list(rejected_totals)
  { func: current, applied, rejected, }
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
