///|
/// Phase 19 Agent B: Shadow-Stack SROA（実験的・既定 OFF）。
/// このファイルは Agent B が所有する。
fn stack_sroa_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  { func: f, applied: 0, rejected: [], }
}
