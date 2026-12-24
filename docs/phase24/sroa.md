# Phase 24 Trap-safe Opt-in SROA

## Design

- **File**: `internal/ssa_pass/sroa.mbt`
- **Tests**: `internal/ssa_pass/sroa_wbtest.mbt` (5 tests)
- **Gating**: `PassConfig.enable_sroa : Bool = false` in both `PassConfig::default()` and `PassConfig::all()`. Excluded from `--ssa-simplify=all`; enabled explicitly with `--ssa-simplify=sroa`.
- **Shared memory safety**: `plan.mem_shared` is threaded through `ssa_build.mbt` → `PassConfig.mem_shared` → `sroa_pass`. Shared-memory modules are conservatively rejected with `sroa-d1:shared-memory`.
- **Trap safety**: Original `Store` ops are always preserved; only proven exact same-address, full-width, non-escaping linear-region `Load` ops are forwarded via `analyze_sroa_d1` and `RuleCtx::substitute`.

## Real-Workload Results (`--ssa-simplify=...,sroa`)

| Workload | `sroa` rejections | Observable effect |
| :--- | :--- | :--- |
| `sqlite3.wasm` | `sroa-d1:escaped-base=2192`, `sroa-d1:partial-overlap=26`, `sroa-d1:width-mismatch=1` | `expr:memory` `46883 -> 46879` (-4), `addr:unproven` `49305 -> 49301` (-4), `bce:not-provable` `65404 -> 65400` (-4) |
| `unkernel-up.wasm` | `sroa-d1:escaped-base=239`, `sroa-d1:partial-overlap=7534`, `sroa-d1:width-mismatch=68` | 0 verifier errors |

Both runs completed cleanly with `@ssa.verify` passing.
