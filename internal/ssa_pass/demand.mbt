///|
/// Phase 19 Agent A: 需要ビット・需要レーン解析と表現選択（実験的・既定 OFF）。
/// このファイルは Agent A が所有する。`demand_pass` は IR を書き換える場合に
/// RuleOutcome を返し、lower 向け計画は別 API として公開する。
fn demand_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  { func: f, applied: 0, rejected: [], }
}
