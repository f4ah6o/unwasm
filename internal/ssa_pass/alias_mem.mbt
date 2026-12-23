///|
/// Phase 19 Agent B: Base+Offset 別名解析に基づくメモリ最適化（実験的・既定 OFF）。
/// このファイルは Agent B が所有する。
fn alias_mem_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  { func: f, applied: 0, rejected: [], }
}
