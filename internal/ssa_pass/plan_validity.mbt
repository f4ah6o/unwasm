///|
/// Phase 22 (R22-07): Provenance & validity guard for `PrecomputedPlans`.
/// Ensures cached `MemoryPlan` / `LicmPlan` / `ExprPlan` / `DemandI64Plan`
/// are NEVER reused when the target `@ssa.Func` or any relevant lowering option
/// (`has_memory`, `mem_min_pages`, `enable_addr`, `enable_bce`, `enable_licm`,
/// `enable_expr`, `enable_demand_i64`) differs from what produced the cache.

///|
pub(all) struct PlanValidity {
  func_fingerprint : UInt64
  op_count : Int32
  value_count : Int32
  has_memory : Bool
  mem_min_pages : Int32
  enable_addr : Bool
  enable_bce : Bool
  enable_licm : Bool
  enable_expr : Bool
  enable_demand_i64 : Bool
}

///|
fn fnv1a_u64(h : UInt64, x : UInt64) -> UInt64 {
  (h ^ x) * 0x100000001b3UL
}

///|
fn fnv1a_i32(h : UInt64, x : Int32) -> UInt64 {
  fnv1a_u64(h, x.reinterpret_as_uint().to_uint64())
}

///|
fn fnv1a_values(h : UInt64, vs : Array[@ssa.ValueId]) -> UInt64 {
  let mut acc = fnv1a_i32(h, vs.length())
  for v in vs {
    acc = fnv1a_i32(acc, v.index)
  }
  acc
}

///|
fn fnv1a_memarg(h : UInt64, m : @ssa.MemArg) -> UInt64 {
  fnv1a_i32(fnv1a_i32(h, m.align), m.offset)
}

///|
fn fnv1a_op_kind(h : UInt64, kind : @ssa.OpKind) -> UInt64 {
  let mut acc = h
  match kind {
    @ssa.Const(lit, out) => {
      acc = fnv1a_i32(acc, 1)
      acc = fnv1a_i32(acc, out.index)
      match lit {
        @ssa.I32(v) => acc = fnv1a_i32(fnv1a_i32(acc, 1), v)
        @ssa.I64(v) =>
          acc = fnv1a_u64(fnv1a_i32(acc, 2), v.reinterpret_as_uint64())
        @ssa.F32Bits(v) => acc = fnv1a_i32(fnv1a_i32(acc, 3), v)
        @ssa.F64Bits(v) =>
          acc = fnv1a_u64(fnv1a_i32(acc, 4), v.reinterpret_as_uint64())
        @ssa.V128(lo, hi) =>
          acc = fnv1a_u64(
            fnv1a_u64(fnv1a_i32(acc, 5), lo.reinterpret_as_uint64()),
            hi.reinterpret_as_uint64(),
          )
        @ssa.NullRef(_) => acc = fnv1a_i32(acc, 6)
      }
    }
    @ssa.Load(_, mem, addr, out) => {
      acc = fnv1a_i32(acc, 2)
      acc = fnv1a_memarg(acc, mem)
      acc = fnv1a_i32(acc, addr.index)
      acc = fnv1a_i32(acc, out.index)
    }
    @ssa.Store(_, mem, addr, val) => {
      acc = fnv1a_i32(acc, 3)
      acc = fnv1a_memarg(acc, mem)
      acc = fnv1a_i32(acc, addr.index)
      acc = fnv1a_i32(acc, val.index)
    }
    @ssa.LocalGet(idx, out) =>
      acc = fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 4), idx), out.index)
    @ssa.LocalSet(idx, val) =>
      acc = fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 5), idx), val.index)
    @ssa.LocalTee(idx, val, out) =>
      acc = fnv1a_i32(
        fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 6), idx), val.index),
        out.index,
      )
    @ssa.GlobalGet(gidx, _, out) =>
      acc = fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 7), gidx), out.index)
    @ssa.GlobalSet(gidx, _, val) =>
      acc = fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 8), gidx), val.index)
    @ssa.Bin(_, a, b, out) =>
      acc = fnv1a_i32(
        fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 9), a.index), b.index),
        out.index,
      )
    @ssa.Un(_, a, out) =>
      acc = fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 10), a.index), out.index)
    @ssa.Cmp(_, a, b, out) =>
      acc = fnv1a_i32(
        fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 11), a.index), b.index),
        out.index,
      )
    @ssa.Select(c, a, b, out) =>
      acc = fnv1a_i32(
        fnv1a_i32(
          fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 12), c.index), a.index),
          b.index,
        ),
        out.index,
      )
    @ssa.Block(entry, _, out) =>
      acc = fnv1a_values(fnv1a_values(fnv1a_i32(acc, 13), entry), out)
    @ssa.Loop(entry, _, out) =>
      acc = fnv1a_values(fnv1a_values(fnv1a_i32(acc, 14), entry), out)
    @ssa.If(c, entry, _, _, out) =>
      acc = fnv1a_values(
        fnv1a_values(fnv1a_i32(fnv1a_i32(acc, 15), c.index), entry),
        out,
      )
    @ssa.LegacyTry(entry, _, _, _, out) =>
      acc = fnv1a_values(fnv1a_values(fnv1a_i32(acc, 16), entry), out)
    @ssa.BrIf(c, target, args) => {
      acc = fnv1a_i32(fnv1a_i32(acc, 17), c.index)
      match target {
        @ssa.Function => acc = fnv1a_i32(acc, -1)
        @ssa.Label(l) => acc = fnv1a_i32(acc, l.index)
      }
      acc = fnv1a_values(acc, args)
    }
    @ssa.Call(fidx, _, _, _, _, args, results) =>
      acc = fnv1a_values(
        fnv1a_values(fnv1a_i32(fnv1a_i32(acc, 18), fidx), args),
        results,
      )
    @ssa.CallIndirect(tidx, sidx, _, _, _, callee, args, results) =>
      acc = fnv1a_values(
        fnv1a_values(
          fnv1a_i32(
            fnv1a_i32(fnv1a_i32(fnv1a_i32(acc, 19), tidx), sidx),
            callee.index,
          ),
          args,
        ),
        results,
      )
    _ => {
      acc = fnv1a_i32(acc, 20)
      acc = fnv1a_values(acc, op_inputs(kind))
      match op_output(kind) {
        Some(out) => acc = fnv1a_i32(acc, out.index)
        None => acc = fnv1a_i32(acc, -1)
      }
    }
  }
  acc
}

///|
fn fnv1a_region(
  h : UInt64,
  region : @ssa.Region,
  op_count : Ref[Int32],
) -> UInt64 {
  let mut acc = fnv1a_values(h, region.param_values)
  acc = fnv1a_i32(acc, region.ops.length())
  for op in region.ops {
    op_count.val = op_count.val + 1
    acc = fnv1a_i32(acc, op.pos)
    acc = fnv1a_op_kind(acc, op.kind)
    match op.kind {
      @ssa.Block(_, inner, _) | @ssa.Loop(_, inner, _) =>
        acc = fnv1a_region(acc, inner, op_count)
      @ssa.If(_, _, then_r, else_r, _) => {
        acc = fnv1a_region(acc, then_r, op_count)
        acc = fnv1a_region(acc, else_r, op_count)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        acc = fnv1a_region(acc, body, op_count)
        for c in catches {
          acc = fnv1a_region(acc, c.region, op_count)
        }
      }
      _ => ()
    }
  }
  match region.term {
    @ssa.Yield(args) => acc = fnv1a_values(fnv1a_i32(acc, 101), args)
    @ssa.Return(args) => acc = fnv1a_values(fnv1a_i32(acc, 102), args)
    @ssa.Br(label, args) =>
      acc = fnv1a_values(fnv1a_i32(fnv1a_i32(acc, 103), label.index), args)
    @ssa.BrTable(idx, targets, args) => {
      acc = fnv1a_i32(fnv1a_i32(acc, 104), idx.index)
      for t in targets {
        match t {
          @ssa.Function => acc = fnv1a_i32(acc, -1)
          @ssa.Label(l) => acc = fnv1a_i32(acc, l.index)
        }
      }
      acc = fnv1a_values(acc, args)
    }
    @ssa.Unreachable => acc = fnv1a_i32(acc, 105)
    @ssa.Throw(tag, _, args) =>
      acc = fnv1a_values(fnv1a_i32(fnv1a_i32(acc, 106), tag), args)
    @ssa.Rethrow(label) => acc = fnv1a_i32(fnv1a_i32(acc, 107), label.index)
  }
  acc
}

///|
/// Deterministic structural fingerprint of an `@ssa.Func` (O(ops + values),
/// zero string allocations). Returns `(fingerprint, op_count, value_count)`.
pub fn func_plan_fingerprint(f : @ssa.Func) -> (UInt64, Int32, Int32) {
  let mut h : UInt64 = 0xcbf29ce484222325UL
  h = fnv1a_i32(h, f.params.length())
  h = fnv1a_i32(h, f.results.length())
  h = fnv1a_i32(h, f.locals.length())
  h = fnv1a_i32(h, f.values.length())
  h = fnv1a_i32(h, f.mutable_locals.length())
  for idx in f.mutable_locals {
    h = fnv1a_i32(h, idx)
  }
  h = fnv1a_i32(h, f.local_inits.length())
  for pair in f.local_inits {
    h = fnv1a_i32(fnv1a_i32(h, pair.0), pair.1.index)
  }
  let op_count : Ref[Int32] = { val: 0, }
  h = fnv1a_region(h, f.body, op_count)
  (h, op_count.val, f.values.length())
}

///|
fn make_plan_validity(f : @ssa.Func, config : PassConfig) -> PlanValidity {
  let (func_fingerprint, op_count, value_count) = func_plan_fingerprint(f)
  {
    func_fingerprint,
    op_count,
    value_count,
    has_memory: config.has_memory,
    mem_min_pages: config.mem_min_pages,
    enable_addr: config.enable_addr,
    enable_bce: config.enable_bce,
    enable_licm: config.enable_licm,
    enable_expr: config.enable_expr,
    enable_demand_i64: config.enable_demand_i64,
  }
}

///|
/// Returns `true` iff `self` carries validity metadata that matches `f`.
/// Computes `func_plan_fingerprint(f)` only when a precomputed plan is present.
pub fn PrecomputedPlans::matches_func(
  self : PrecomputedPlans,
  f : @ssa.Func,
) -> Bool {
  match self.validity {
    None => false
    Some(v) => {
      let has_any = self.memory is Some(_) ||
        self.licm is Some(_) ||
        self.expr is Some(_) ||
        self.demand_i64 is Some(_)
      if !has_any {
        return false
      }
      if f.values.length() != v.value_count {
        return false
      }
      let (fp, ops, vals) = func_plan_fingerprint(f)
      fp == v.func_fingerprint && ops == v.op_count && vals == v.value_count
    }
  }
}

///|
pub fn PrecomputedPlans::valid_memory(
  self : PrecomputedPlans,
  func_matches : Bool,
  has_memory : Bool,
  mem_min_pages : Int32,
  enable_addr : Bool,
  enable_bce : Bool,
) -> MemoryPlan? {
  if !func_matches || !(enable_addr || enable_bce) {
    return None
  }
  match (self.validity, self.memory) {
    (Some(v), Some(p)) =>
      if v.has_memory == has_memory &&
        v.mem_min_pages == mem_min_pages &&
        v.enable_addr == enable_addr &&
        v.enable_bce == enable_bce {
        Some(p)
      } else {
        None
      }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_licm(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_licm : Bool,
) -> LicmPlan? {
  if !func_matches || !enable_licm {
    return None
  }
  match (self.validity, self.licm) {
    (Some(v), Some(p)) => if v.enable_licm { Some(p) } else { None }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_demand_i64(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_demand_i64 : Bool,
) -> DemandI64Plan? {
  if !func_matches || !enable_demand_i64 {
    return None
  }
  match (self.validity, self.demand_i64) {
    (Some(v), Some(p)) => if v.enable_demand_i64 { Some(p) } else { None }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_expr(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_expr : Bool,
  enable_licm : Bool,
) -> ExprPlan? {
  if !func_matches || !enable_expr {
    return None
  }
  match (self.validity, self.expr) {
    (Some(v), Some(p)) =>
      if v.enable_expr && v.enable_licm == enable_licm {
        Some(p)
      } else {
        None
      }
    _ => None
  }
}
