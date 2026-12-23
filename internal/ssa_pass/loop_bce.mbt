///|
/// Phase 19 Agent C: 構造化 SSI 範囲事実と軽量 SCEV によるループ BCE（実験的・既定 OFF）。
/// このファイルは Agent C が所有する。
fn loop_bce_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  { func: f, applied: 0, rejected: [], }
}
