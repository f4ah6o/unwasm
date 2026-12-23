///|
/// Phase 19 Agent C: ループ展開計画（実験的・既定 OFF）。
/// このファイルは Agent C が所有する。
fn loop_unroll_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  { func: f, applied: 0, rejected: [], }
}
