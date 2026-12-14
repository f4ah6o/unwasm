///|
/// Phase 5 の Structured SSA 簡約パス（R01-R05）公開 API。
///
/// 位置づけ（`docs/ssa/design.md` §2/§10、`.local/coordination/phase5-plan.md`）:
///   Builder → Verifier → **本パス（独立・ON/OFF 可）** → 再検証 → lower
///
/// 決定論:
/// - 規則は r01 → r02 → r03 → r04 → r05 の固定順で 1 回ずつ走査する。
/// - `applied` は常に r01..r05 の 5 要素（0 件も含む）。`rejected` は件数 > 0 の
///   理由キーだけを `String::compare`（shortlex）昇順で返す。
/// - Map の反復順・ハッシュ順に依存しない。
///
/// 意味保存:
/// - 書き換えは既存 op の kind 差し替えと既存値への置換だけで、新しい演算・値を作らない
///   （`Op.pos` を再採番しない。design §6.2 追記）。
/// - trap・副作用を持つ演算は削除しない。削除するのは movable（純粋・非 trap）で
///   今回の書換えにより未使用になったものだけ（`engine.mbt` のスコープ付き DCE）。
/// - 書換え対象は R01-R05 の構文パターンに一致する純粋整数演算のみで、
///   浮動小数点・メモリ・呼び出し・制御には触れない。
///
/// Verifier:
/// - 有効化された規則の走査・再構築・DCE の後ごとに `@ssa.verify` を通す。
///   違反はバグとして `SimplifyError` を raise し、握り潰さない（design §1-6）。
///   root は前後でも verify してよい（二重検査は許容）。
/// - 無効化された規則のパスは存在しないため、全規則 OFF では何もしない（恒等）。

///|
/// R01-R05 の個別 ON/OFF。既定は全 OFF（既存経路の出力を変えない）。
pub(all) struct PassConfig {
  enable_r01 : Bool
  enable_r02 : Bool
  enable_r03 : Bool
  enable_r04 : Bool
  enable_r05 : Bool
}

///|
pub fn PassConfig::default() -> PassConfig {
  {
    enable_r01: false,
    enable_r02: false,
    enable_r03: false,
    enable_r04: false,
    enable_r05: false,
  }
}

///|
/// 全規則 ON（テスト・`--ssa-simplify=all` 相当）。実運用の既定には使わない。
pub fn PassConfig::all() -> PassConfig {
  {
    enable_r01: true,
    enable_r02: true,
    enable_r03: true,
    enable_r04: true,
    enable_r05: true,
  }
}

///|
/// 1 関数分の簡約結果。
/// - `func`: 簡約後 IR（規則 OFF なら入力と同一）。
/// - `applied`: 規則別適用回数（常に r01..r05 の 5 要素、0 件も含む）。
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
  // 全規則 OFF は恒等（root 側も空規則列では呼ばない）。Verifier も通さない。
  let applied : Array[(String, Int32)] = []
  for key in ["r01", "r02", "r03", "r04", "r05"] {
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
