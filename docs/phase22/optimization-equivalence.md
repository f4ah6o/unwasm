# Phase 22 — Optimization Equivalence (R22-07)

## Root Cause

`PrecomputedPlans` passed from `internal/ssa_pass/pass.mbt` into `internal/moon_backend/lower.mbt` previously trusted the caller without verifying that the plans matched the exact `Func` IR, memory configuration (`has_memory`, `mem_min_pages`), or optimization flags (`enable_addr`, `enable_bce`, `enable_licm`, `enable_expr`, `enable_demand_i64`). Reusing stale or mismatched plans could silently produce invalid lowering decisions.

## Design & Fix

1. **`internal/ssa_pass/plan_validity.mbt`**:
   - Introduced `PlanValidity` storing:
     - `func_fingerprint : UInt64` — deterministic, zero-allocation 64-bit FNV-1a hash (`func_plan_fingerprint`) over the function's structural IR (params, results, locals, mutable locals, operations, operands, and nested regions).
     - `has_memory : Bool`, `mem_min_pages : Int`.
     - Per-plan enable flags (`enable_addr`, `enable_bce`, `enable_licm`, `enable_expr`, `enable_demand_i64`).
   - Added validation predicates: `matches_func`, `valid_memory`, `valid_licm`, `valid_demand_i64`, and `valid_expr`.
2. **`internal/ssa_pass/pass.mbt` & `internal/moon_backend/lower.mbt`**:
   - Populates `PlanValidity` when building `PrecomputedPlans`.
   - `lower.mbt` checks the corresponding validity guard before consuming each precomputed plan; on any mismatch, it safely falls back to live recomputation instead of using a stale plan.
3. **Test Alignment (`internal/ssa_pass/licm_scaling_wbtest.mbt`)**:
   - Updated the `expr` plan comparison test to pass `standalone_licm.hoisted_positions()` when comparing `plans.expr` against standalone `plan_expr(res.func, true, ...)`.

## Verification

- **Whitebox Invalidation & Equivalence Suite (`internal/moon_backend/phase22_scaling_and_equiv_wbtest.mbt`)**:
  - Verifies identical generated MoonBit output between cached (`PrecomputedPlans`) and uncached lowering.
  - Tests the full invalidation matrix: `mem_min_pages` change, `has_memory` change, toggling `enable_addr`, `enable_bce`, `enable_licm`, `enable_expr`, `enable_demand_i64`, and passing a different `Func`.
- **Seeded Differential Test (`tools/phase22/differential.test.mjs`)**:
  - Compares transpiled MoonBit JS execution against Node.js `WebAssembly.Instance` across 4 optimization profiles:
    - `--ssa-simplify=none`
    - default (omitted)
    - `--ssa-simplify=all`
    - `--ssa-simplify=all,demand-i64`
  - All 4 profiles match native `WebAssembly.Instance` outputs identically.
