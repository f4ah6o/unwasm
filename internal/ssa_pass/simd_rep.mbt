///|
/// Step 3: SIMD representation selection and demand-driven lane mask analysis.
///
/// This pass is analysis-only (it never mutates the SSA function). It produces
/// a `@moon_ast.SimdRepPlan` consumed by the scalar pretty-printer:
///
/// - Every V128 SSA value gets a `SimdRep` (`RepI32x4`, `RepF32x4`, `RepF64x2`
///   or `RepPacked`). Votes come from the defining op and all use ops; neutral
///   values (loads, stores, constants, selects, loop/block params, locals,
///   calls and globals) inherit the affinity of connected values by
///   deterministic label propagation. Loop-carried values prioritize votes
///   from uses inside the loop body (loop parameter inputs count double).
/// - Every V128 SSA value gets a backward lane demand mask (`1 << k` per
///   32-bit lane; 4 bits for 4-lane values, 2 bits for f64x2). `extract_lane`
///   demands one lane; lane-independent binary/unary ops propagate the output
///   mask to their inputs; stores, calls, returns, bitmask/all_true/any_true
///   and unknown ops demand all lanes. Loads have no V128 inputs but their
///   trap check is preserved by codegen regardless of demand.
/// - V128 locals get a representation chosen from their parameter value,
///   `local.set`/`local.tee` sources and `local.get` results. Local demand is
///   conservatively the full mask because local state can be observed across
///   loop iterations and control-flow joins.

///|
/// `true` when `id` is a V128 value in `f`.
fn simd_rep_is_v128(f : @ssa.Func, id : @ssa.ValueId) -> Bool {
  id.index >= 0 &&
  id.index < f.values.length() &&
  f.values[id.index] == @ssa.V128
}

///|
/// All outputs of an op (multi-result calls return every result).
fn simd_rep_op_outputs(kind : @ssa.OpKind) -> Array[@ssa.ValueId] {
  match kind {
    @ssa.Call(_, _, _, _, _, _, results) => results.copy()
    @ssa.CallIndirect(_, _, _, _, _, _, _, results) => results.copy()
    // Integer lane ops predate `op_output` and are not listed there.
    @ssa.ExtractLane(_, _, _, out) => [out]
    @ssa.ReplaceLane(_, _, _, _, out) => [out]
    @ssa.Splat(_, _, out) => [out]
    @ssa.Bitmask(_, _, out) | @ssa.AllTrue(_, _, out) | @ssa.AnyTrue(_, out) =>
      [out]
    _ =>
      match op_output(kind) {
        Some(v) => [v]
        None => []
      }
  }
}

///|
/// `true` for integer SIMD binops (all V128 `Bin` ops are integer/bitwise).
fn simd_rep_bin_is_v128(op : @ssa.BinOp) -> Bool {
  match op {
    @ssa.V128Xor
    | @ssa.V128And
    | @ssa.V128AndNot
    | @ssa.V128Or
    | @ssa.I8x16Swizzle
    | @ssa.I8x16Add
    | @ssa.I8x16AddSatS
    | @ssa.I8x16AddSatU
    | @ssa.I8x16Sub
    | @ssa.I8x16SubSatS
    | @ssa.I8x16SubSatU
    | @ssa.I8x16MinS
    | @ssa.I8x16MinU
    | @ssa.I8x16MaxS
    | @ssa.I8x16MaxU
    | @ssa.I8x16AvgrU
    | @ssa.I16x8Q15MulrSatS
    | @ssa.I16x8Add
    | @ssa.I16x8AddSatS
    | @ssa.I16x8AddSatU
    | @ssa.I16x8Sub
    | @ssa.I16x8SubSatS
    | @ssa.I16x8SubSatU
    | @ssa.I16x8Mul
    | @ssa.I16x8MinS
    | @ssa.I16x8MinU
    | @ssa.I16x8MaxS
    | @ssa.I16x8MaxU
    | @ssa.I16x8AvgrU
    | @ssa.I32x4Add
    | @ssa.I32x4Sub
    | @ssa.I32x4Mul
    | @ssa.I32x4MinS
    | @ssa.I32x4MinU
    | @ssa.I32x4MaxS
    | @ssa.I32x4MaxU
    | @ssa.I64x2Add
    | @ssa.I64x2Sub
    | @ssa.I64x2Mul => true
    _ => false
  }
}

///|
/// `true` for integer SIMD unops.
fn simd_rep_un_is_v128(op : @ssa.UnOp) -> Bool {
  match op {
    @ssa.V128Not
    | @ssa.I8x16Abs
    | @ssa.I8x16Neg
    | @ssa.I8x16Popcnt
    | @ssa.I16x8Abs
    | @ssa.I16x8Neg
    | @ssa.I32x4Abs
    | @ssa.I32x4Neg
    | @ssa.I64x2Abs
    | @ssa.I64x2Neg => true
    _ => false
  }
}

///|
/// Input representation affinity for shape-changing float/int conversions.
fn simd_rep_convert_input_rep(kind : @ssa.V128ConvertKind) -> @moon_ast.SimdRep {
  match kind {
    @ssa.F32x4DemoteF64x2Zero
    | @ssa.I32x4TruncSatF64x2SZero
    | @ssa.I32x4TruncSatF64x2UZero => @moon_ast.RepF64x2
    @ssa.F64x2PromoteLowF32x4
    | @ssa.I32x4TruncSatF32x4S
    | @ssa.I32x4TruncSatF32x4U => @moon_ast.RepF32x4
    _ => @moon_ast.RepI32x4
  }
}

///|
/// Mutable analysis context shared by the collection and demand passes.

///|
pub(all) struct SimdRepStats {
  v128_values : Int32
  iterations : Int32
  visited_ops : Int64
  propagated_edges : Int64
}

///|
priv struct SimdRepCtx {
  f : @ssa.Func
  n : Int32
  vf32 : Array[Int32]
  vf64 : Array[Int32]
  vi32 : Array[Int32]
  hard_packed : Array[Bool]
  is_float_arith_def : Array[Bool]
  must_preserve_bits : Array[Bool]
  local_must_preserve_bits : Array[Bool]
  loop_params : Array[Bool]
  adj : Array[Array[Int32]]
  label_params : Map[Int32, Array[@ssa.ValueId]]
  label_results : Map[Int32, Array[@ssa.ValueId]]
  demand : Array[Int32]
  reps : Array[@moon_ast.SimdRep]
  mut prop_iters : Int32
  mut prop_visited_ops : Int64
  mut prop_edges : Int64
}

///|
fn SimdRepCtx::new(f : @ssa.Func) -> SimdRepCtx {
  let n = f.values.length()
  let vf32 : Array[Int32] = []
  let vf64 : Array[Int32] = []
  let vi32 : Array[Int32] = []
  let hard_packed : Array[Bool] = []
  let is_float_arith_def : Array[Bool] = []
  let must_preserve_bits : Array[Bool] = []
  let local_must_preserve_bits : Array[Bool] = []
  let loop_params : Array[Bool] = []
  let adj : Array[Array[Int32]] = []
  let demand : Array[Int32] = []
  let reps : Array[@moon_ast.SimdRep] = []
  for i = 0; i < n; i = i + 1 {
    vf32.push(0)
    vf64.push(0)
    vi32.push(0)
    hard_packed.push(false)
    is_float_arith_def.push(false)
    must_preserve_bits.push(false)
    loop_params.push(false)
    adj.push([])
    demand.push(0)
    reps.push(@moon_ast.RepI32x4)
  }
  let nlocals = f.local_count()
  for _i = 0; _i < nlocals; _i = _i + 1 {
    local_must_preserve_bits.push(false)
  }
  {
    f,
    n,
    vf32,
    vf64,
    vi32,
    hard_packed,
    is_float_arith_def,
    must_preserve_bits,
    local_must_preserve_bits,
    loop_params,
    adj,
    label_params: Map([]),
    label_results: Map([]),
    demand,
    reps,
    prop_iters: 0,
    prop_visited_ops: 0L,
    prop_edges: 0L,
  }
}

///|
fn SimdRepCtx::add_edge(
  self : SimdRepCtx,
  a : @ssa.ValueId,
  b : @ssa.ValueId,
) -> Unit {
  if !simd_rep_is_v128(self.f, a) || !simd_rep_is_v128(self.f, b) {
    return
  }
  if a.index == b.index {
    return
  }
  self.adj[a.index].push(b.index)
  self.adj[b.index].push(a.index)
}

///|
fn SimdRepCtx::vote(
  self : SimdRepCtx,
  id : @ssa.ValueId,
  rep : @moon_ast.SimdRep,
  weight : Int32,
) -> Unit {
  if !simd_rep_is_v128(self.f, id) {
    return
  }
  let w = if self.loop_params[id.index] { weight * 2 } else { weight }
  match rep {
    @moon_ast.RepF32x4 => self.vf32[id.index] = self.vf32[id.index] + w
    @moon_ast.RepF64x2 => self.vf64[id.index] = self.vf64[id.index] + w
    @moon_ast.RepI32x4 => self.vi32[id.index] = self.vi32[id.index] + w
    @moon_ast.RepPacked => ()
  }
}

///|
fn SimdRepCtx::vote_inputs(
  self : SimdRepCtx,
  kind : @ssa.OpKind,
  rep : @moon_ast.SimdRep,
  weight : Int32,
) -> Unit {
  let seen : Array[Int32] = []
  for id in op_inputs(kind) {
    if id.index >= 0 && id.index < self.n && !seen.contains(id.index) {
      seen.push(id.index)
      self.vote(id, rep, weight)
    }
  }
}

///|
fn SimdRepCtx::vote_outputs(
  self : SimdRepCtx,
  kind : @ssa.OpKind,
  rep : @moon_ast.SimdRep,
  weight : Int32,
) -> Unit {
  for id in simd_rep_op_outputs(kind) {
    self.vote(id, rep, weight)
  }
}

///|
fn SimdRepCtx::pack_outputs(self : SimdRepCtx, kind : @ssa.OpKind) -> Unit {
  for id in simd_rep_op_outputs(kind) {
    if simd_rep_is_v128(self.f, id) {
      self.hard_packed[id.index] = true
    }
  }
}

///|
/// Pre-pass: mark loop-carried parameter values and record branch targets.
fn SimdRepCtx::collect_structure(
  self : SimdRepCtx,
  region : @ssa.Region,
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Block(_, inner, out) => {
        match inner.label {
          Some(l) => self.label_results[l.index] = out
          None => ()
        }
        self.collect_structure(inner)
      }
      @ssa.Loop(_, inner, _) => {
        match inner.label {
          Some(l) => self.label_params[l.index] = inner.param_values
          None => ()
        }
        for pv in inner.param_values {
          if simd_rep_is_v128(self.f, pv) {
            self.loop_params[pv.index] = true
          }
        }
        self.collect_structure(inner)
      }
      @ssa.If(_, _, then_r, else_r, out) => {
        match then_r.label {
          Some(l) => self.label_results[l.index] = out
          None => ()
        }
        match else_r.label {
          Some(l) => self.label_results[l.index] = out
          None => ()
        }
        self.collect_structure(then_r)
        self.collect_structure(else_r)
      }
      @ssa.LegacyTry(_, body, catches, _, out) => {
        match body.label {
          Some(l) => self.label_results[l.index] = out
          None => ()
        }
        self.collect_structure(body)
        for c in catches {
          self.collect_structure(c.region)
        }
      }
      _ => ()
    }
  }
}

///|
/// Collect type-affinity votes and neutral-flow adjacency.
fn SimdRepCtx::collect_region(
  self : SimdRepCtx,
  region : @ssa.Region,
  result_values : Array[@ssa.ValueId]?,
) -> Unit {
  for op in region.ops {
    let kind = op.kind
    match kind {
      @ssa.Block(entry, inner, out) => {
        for i, pv in inner.param_values {
          if i < entry.length() {
            self.add_edge(entry[i], pv)
          }
        }
        self.collect_region(inner, Some(out))
        continue
      }
      @ssa.Loop(entry, inner, out) => {
        for i, pv in inner.param_values {
          if i < entry.length() {
            self.add_edge(entry[i], pv)
          }
        }
        self.collect_region(inner, Some(out))
        continue
      }
      @ssa.If(_, entry, then_r, else_r, out) => {
        for i, pv in then_r.param_values {
          if i < entry.length() {
            self.add_edge(entry[i], pv)
          }
        }
        for i, pv in else_r.param_values {
          if i < entry.length() {
            self.add_edge(entry[i], pv)
          }
        }
        self.collect_region(then_r, Some(out))
        self.collect_region(else_r, Some(out))
        continue
      }
      @ssa.LegacyTry(entry, body, catches, _, out) => {
        for i, pv in body.param_values {
          if i < entry.length() {
            self.add_edge(entry[i], pv)
          }
        }
        self.collect_region(body, Some(out))
        for c in catches {
          self.collect_region(c.region, Some(out))
        }
        continue
      }
      _ => ()
    }
    // Votes from float/int SIMD ops.
    match kind {
      // Phase 21: Bit-preserving F32x4 ops MUST stay in raw Int words (RepI32x4)
      // because JS Float (Number) quietens binary32 signaling NaNs (bit 22 set).
      @ssa.F32x4Splat(_, _)
      | @ssa.F32x4ReplaceLane(_, _, _, _)
      | @ssa.F32x4Un(@ssa.Abs | @ssa.Neg, _, _)
      | @ssa.F32x4Bin(@ssa.Pmin | @ssa.Pmax, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepI32x4, 10)
        self.vote_outputs(kind, @moon_ast.RepI32x4, 10)
      }
      @ssa.F32x4ExtractLane(_, _, _) =>
        self.vote_inputs(kind, @moon_ast.RepI32x4, 2)
      @ssa.F32x4Un(_, _, _) | @ssa.F32x4Bin(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepF32x4, 10)
        self.vote_outputs(kind, @moon_ast.RepF32x4, 10)
      }
      @ssa.F64x2Splat(_, _)
      | @ssa.F64x2ExtractLane(_, _, _)
      | @ssa.F64x2ReplaceLane(_, _, _, _)
      | @ssa.F64x2Un(_, _, _)
      | @ssa.F64x2Bin(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepF64x2, 10)
        self.vote_outputs(kind, @moon_ast.RepF64x2, 10)
      }
      @ssa.F32x4Cmp(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepF32x4, 10)
        self.pack_outputs(kind)
      }
      @ssa.F64x2Cmp(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepF64x2, 10)
        self.pack_outputs(kind)
      }
      @ssa.V128Convert(convert_kind, _, _) => {
        self.vote_inputs(kind, simd_rep_convert_input_rep(convert_kind), 8)
        self.pack_outputs(kind)
      }
      @ssa.I8x16Shuffle(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepI32x4, 4)
        self.pack_outputs(kind)
      }
      @ssa.V128Narrow(_, _, _, _)
      | @ssa.V128Extend(_, _, _)
      | @ssa.V128ExtMul(_, _, _, _)
      | @ssa.V128ExtAddPairwise(_, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepI32x4, 4)
        self.pack_outputs(kind)
      }
      @ssa.V128Dot(_, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepI32x4, 6)
        self.vote_outputs(kind, @moon_ast.RepI32x4, 6)
      }
      @ssa.V128Shift(shape, _, _, _, _) =>
        match shape {
          @ssa.I32x4 => {
            self.vote_inputs(kind, @moon_ast.RepI32x4, 6)
            self.vote_outputs(kind, @moon_ast.RepI32x4, 6)
          }
          _ => {
            self.vote_inputs(kind, @moon_ast.RepI32x4, 4)
            self.pack_outputs(kind)
          }
        }
      @ssa.Bin(binop, _, _, _) =>
        if simd_rep_bin_is_v128(binop) {
          self.vote_inputs(kind, @moon_ast.RepI32x4, 6)
          self.vote_outputs(kind, @moon_ast.RepI32x4, 6)
        }
      @ssa.Un(unop, _, _) =>
        if simd_rep_un_is_v128(unop) {
          self.vote_inputs(kind, @moon_ast.RepI32x4, 6)
          self.vote_outputs(kind, @moon_ast.RepI32x4, 6)
        }
      @ssa.ExtractLane(_, _, _, _)
      | @ssa.ReplaceLane(_, _, _, _, _)
      | @ssa.Splat(_, _, _)
      | @ssa.Bitmask(_, _, _)
      | @ssa.AllTrue(_, _, _)
      | @ssa.AnyTrue(_, _)
      | @ssa.V128Bitselect(_, _, _, _)
      | @ssa.V128Cmp(_, _, _, _) => {
        self.vote_inputs(kind, @moon_ast.RepI32x4, 6)
        self.vote_outputs(kind, @moon_ast.RepI32x4, 6)
      }
      _ => ()
    }
    match kind {
      @ssa.BrIf(_, target, args) => self.add_branch_edges(args, target)
      _ => ()
    }
    // Neutral-flow adjacency between every V128 input and output of the op.
    let inputs = op_inputs(kind)
    let outputs = simd_rep_op_outputs(kind)
    for i in inputs {
      for o in outputs {
        self.add_edge(i, o)
      }
    }
  }
  // Terminator flow edges.
  match region.term {
    @ssa.Yield(args) =>
      match result_values {
        Some(res) =>
          for i, arg in args {
            if i < res.length() {
              self.add_edge(arg, res[i])
            }
          }
        None => ()
      }
    @ssa.Br(label, args) =>
      self.add_branch_edges(args, @ssa.BranchTarget::Label(label))
    @ssa.BrTable(_, targets, args) =>
      for target in targets {
        self.add_branch_edges(args, target)
      }
    _ => ()
  }
}

///|
fn SimdRepCtx::add_branch_edges(
  self : SimdRepCtx,
  args : Array[@ssa.ValueId],
  target : @ssa.BranchTarget,
) -> Unit {
  match target {
    @ssa.Function => ()
    @ssa.Label(label) => {
      let dst = match self.label_params.get(label.index) {
        Some(v) => Some(v)
        None => self.label_results.get(label.index)
      }
      match dst {
        Some(values) =>
          for i, arg in args {
            if i < values.length() {
              self.add_edge(arg, values[i])
            }
          }
        None => ()
      }
    }
  }
}

///|
/// Returns `true` when `kind` produces canonical IEEE-754 float arithmetic
/// results (which already quieten sNaNs per Wasm spec), rather than preserving
/// arbitrary raw input bit patterns.
fn simd_rep_is_canonical_float_arith(kind : @ssa.OpKind) -> Bool {
  match kind {
    @ssa.F32x4Un(@ssa.Abs | @ssa.Neg, _, _)
    | @ssa.F32x4Bin(@ssa.Pmin | @ssa.Pmax, _, _, _)
    | @ssa.F64x2Un(@ssa.Abs | @ssa.Neg, _, _)
    | @ssa.F64x2Bin(@ssa.Pmin | @ssa.Pmax, _, _, _) => false
    @ssa.F32x4Un(_, _, _)
    | @ssa.F32x4Bin(_, _, _, _)
    | @ssa.F64x2Un(_, _, _)
    | @ssa.F64x2Bin(_, _, _, _) => true
    _ => false
  }
}

///|
fn SimdRepCtx::mark_float_arith_defs(
  self : SimdRepCtx,
  region : @ssa.Region,
) -> Unit {
  for op in region.ops {
    if simd_rep_is_canonical_float_arith(op.kind) {
      for out in simd_rep_op_outputs(op.kind) {
        if simd_rep_is_v128(self.f, out) {
          self.is_float_arith_def[out.index] = true
        }
      }
    }
    match op.kind {
      @ssa.Block(_, inner, _) | @ssa.Loop(_, inner, _) =>
        self.mark_float_arith_defs(inner)
      @ssa.If(_, _, then_r, else_r, _) => {
        self.mark_float_arith_defs(then_r)
        self.mark_float_arith_defs(else_r)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        self.mark_float_arith_defs(body)
        for c in catches {
          self.mark_float_arith_defs(c.region)
        }
      }
      _ => ()
    }
  }
}

///|
fn SimdRepCtx::mark_must_preserve(self : SimdRepCtx, id : @ssa.ValueId) -> Bool {
  if !simd_rep_is_v128(self.f, id) {
    return false
  }
  if self.is_float_arith_def[id.index] || self.must_preserve_bits[id.index] {
    return false
  }
  self.must_preserve_bits[id.index] = true
  self.prop_edges = self.prop_edges + 1L
  true
}

///|
fn SimdRepCtx::mark_local_must_preserve(self : SimdRepCtx, idx : Int32) -> Bool {
  if idx < 0 || idx >= self.local_must_preserve_bits.length() {
    return false
  }
  match self.f.local_type(idx) {
    Some(@ssa.V128) => ()
    _ => return false
  }
  if self.local_must_preserve_bits[idx] {
    return false
  }
  self.local_must_preserve_bits[idx] = true
  self.prop_edges = self.prop_edges + 1L
  true
}

///|
/// Phase 22 (R22-01): Seed mandatory raw-bit preservation constraints from
/// every op that observes raw v128 bit patterns (memory stores, integer/bitwise
/// SIMD ops, lane extracts/replaces, shuffles, bitselect, bit-preserving f32x4
/// ops, and ABI escape boundaries). Weighted voting can never override this.
fn SimdRepCtx::seed_must_preserve_region(
  self : SimdRepCtx,
  region : @ssa.Region,
  result_values : Array[@ssa.ValueId]?,
) -> Unit {
  for op in region.ops {
    let kind = op.kind
    match kind {
      @ssa.Block(_, inner, out) | @ssa.Loop(_, inner, out) => {
        self.seed_must_preserve_region(inner, Some(out))
        continue
      }
      @ssa.If(_, _, then_r, else_r, out) => {
        self.seed_must_preserve_region(then_r, Some(out))
        self.seed_must_preserve_region(else_r, Some(out))
        continue
      }
      @ssa.LegacyTry(_, body, catches, _, out) => {
        self.seed_must_preserve_region(body, Some(out))
        for c in catches {
          self.seed_must_preserve_region(c.region, Some(out))
        }
        continue
      }
      // Bit-preserving f32x4 ops: inputs and outputs must never be held in RepF32x4.
      @ssa.F32x4Splat(_, out) => ignore(self.mark_must_preserve(out))
      @ssa.F32x4ExtractLane(_, vec, _) => ignore(self.mark_must_preserve(vec))
      @ssa.F32x4ReplaceLane(_, vec, _, out) => {
        ignore(self.mark_must_preserve(vec))
        ignore(self.mark_must_preserve(out))
      }
      @ssa.F32x4Un(@ssa.Abs | @ssa.Neg, a, out) => {
        ignore(self.mark_must_preserve(a))
        ignore(self.mark_must_preserve(out))
      }
      @ssa.F32x4Bin(@ssa.Pmin | @ssa.Pmax, a, b, out) => {
        ignore(self.mark_must_preserve(a))
        ignore(self.mark_must_preserve(b))
        ignore(self.mark_must_preserve(out))
      }
      // Memory stores and lane loads/stores observe raw bytes.
      @ssa.Store(@ssa.V128Store, _, _, val) =>
        ignore(self.mark_must_preserve(val))
      @ssa.StoreLane(_, _, _, _, vec) => ignore(self.mark_must_preserve(vec))
      @ssa.LoadLane(_, _, _, _, vec, out) => {
        ignore(self.mark_must_preserve(vec))
        ignore(self.mark_must_preserve(out))
      }
      // Raw bit observers / integer & bitwise SIMD ops.
      @ssa.ExtractLane(_, _, vec, _) => ignore(self.mark_must_preserve(vec))
      @ssa.ReplaceLane(_, _, vec, _, out) => {
        ignore(self.mark_must_preserve(vec))
        ignore(self.mark_must_preserve(out))
      }
      @ssa.Bitmask(_, vec, _)
      | @ssa.AllTrue(_, vec, _)
      | @ssa.AnyTrue(vec, _) => ignore(self.mark_must_preserve(vec))
      @ssa.V128Bitselect(a, b, c, out) => {
        ignore(self.mark_must_preserve(a))
        ignore(self.mark_must_preserve(b))
        ignore(self.mark_must_preserve(c))
        ignore(self.mark_must_preserve(out))
      }
      @ssa.I8x16Shuffle(_, a, b, _) => {
        ignore(self.mark_must_preserve(a))
        ignore(self.mark_must_preserve(b))
      }
      @ssa.V128Cmp(_, a, b, _)
      | @ssa.V128Dot(a, b, _)
      | @ssa.V128Narrow(_, a, b, _)
      | @ssa.V128ExtMul(_, a, b, _) => {
        ignore(self.mark_must_preserve(a))
        ignore(self.mark_must_preserve(b))
      }
      @ssa.V128Shift(_, _, a, _, _)
      | @ssa.V128Extend(_, a, _)
      | @ssa.V128ExtAddPairwise(_, a, _) => ignore(self.mark_must_preserve(a))
      @ssa.Bin(binop, a, b, _) =>
        if simd_rep_bin_is_v128(binop) {
          ignore(self.mark_must_preserve(a))
          ignore(self.mark_must_preserve(b))
        }
      @ssa.Un(unop, a, _) =>
        if simd_rep_un_is_v128(unop) {
          ignore(self.mark_must_preserve(a))
        }
      // ABI / external boundaries: values escaping the function may have raw bits observed.
      @ssa.Call(_, _, _, _, _, args, _) =>
        for a in args {
          ignore(self.mark_must_preserve(a))
        }
      @ssa.CallIndirect(_, _, _, _, _, _, args, _) =>
        for a in args {
          ignore(self.mark_must_preserve(a))
        }
      @ssa.GlobalSet(_, _, val) => ignore(self.mark_must_preserve(val))
      @ssa.BrIf(_, @ssa.Function, args) =>
        for a in args {
          ignore(self.mark_must_preserve(a))
        }
      _ => ()
    }
  }
  match region.term {
    @ssa.Return(args) | @ssa.Throw(_, _, args) =>
      for a in args {
        ignore(self.mark_must_preserve(a))
      }
    @ssa.Yield(args) =>
      match result_values {
        None =>
          for a in args {
            ignore(self.mark_must_preserve(a))
          }
        Some(_) => ()
      }
    @ssa.BrTable(_, targets, args) => {
      let mut escapes = false
      for t in targets {
        match t {
          @ssa.Function => escapes = true
          @ssa.Label(_) => ()
        }
      }
      if escapes {
        for a in args {
          ignore(self.mark_must_preserve(a))
        }
      }
    }
    _ => ()
  }
}

///|
fn SimdRepCtx::add_rev_dep_edge(
  rev_deps : Array[Array[Int32]],
  dst : Int32,
  src : Int32,
) -> Unit {
  if dst >= 0 &&
    dst < rev_deps.length() &&
    src >= 0 &&
    src < rev_deps.length() &&
    dst != src {
    rev_deps[dst].push(src)
  }
}

///|
fn SimdRepCtx::build_rev_deps_branch(
  self : SimdRepCtx,
  rev_deps : Array[Array[Int32]],
  args : Array[@ssa.ValueId],
  target : @ssa.BranchTarget,
) -> Unit {
  match target {
    @ssa.Function =>
      for a in args {
        ignore(self.mark_must_preserve(a))
      }
    @ssa.Label(label) => {
      let dst = match self.label_params.get(label.index) {
        Some(v) => Some(v)
        None => self.label_results.get(label.index)
      }
      match dst {
        Some(values) =>
          for i, arg in args {
            if i < values.length() &&
              simd_rep_is_v128(self.f, values[i]) &&
              simd_rep_is_v128(self.f, arg) {
              SimdRepCtx::add_rev_dep_edge(rev_deps, values[i].index, arg.index)
            }
          }
        None => ()
      }
    }
  }
}

///|
/// Phase 22 (P2-01): Build reverse dependency graph in a single O(ops) pass.
/// Nodes 0 .. n-1 are SSA values; nodes n .. n + nlocals - 1 are locals.
/// An edge `dst -> src` means: if `dst` becomes `must_preserve_bits`, then
/// `src` must also become `must_preserve_bits`.
fn SimdRepCtx::build_rev_deps_region(
  self : SimdRepCtx,
  rev_deps : Array[Array[Int32]],
  region : @ssa.Region,
  result_values : Array[@ssa.ValueId]?,
) -> Unit {
  let n = self.n
  let nlocals = self.local_must_preserve_bits.length()
  for op in region.ops {
    self.prop_visited_ops = self.prop_visited_ops + 1L
    match op.kind {
      @ssa.Select(_, a, b, out) =>
        if simd_rep_is_v128(self.f, out) {
          if simd_rep_is_v128(self.f, a) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, out.index, a.index)
          }
          if simd_rep_is_v128(self.f, b) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, out.index, b.index)
          }
        }
      @ssa.LocalGet(idx, out) =>
        if simd_rep_is_v128(self.f, out) && idx >= 0 && idx < nlocals {
          SimdRepCtx::add_rev_dep_edge(rev_deps, out.index, n + idx)
        }
      @ssa.LocalSet(idx, v) =>
        if idx >= 0 && idx < nlocals && simd_rep_is_v128(self.f, v) {
          SimdRepCtx::add_rev_dep_edge(rev_deps, n + idx, v.index)
        }
      @ssa.LocalTee(idx, v, out) => {
        if simd_rep_is_v128(self.f, out) && idx >= 0 && idx < nlocals {
          SimdRepCtx::add_rev_dep_edge(rev_deps, out.index, n + idx)
        }
        if simd_rep_is_v128(self.f, out) && simd_rep_is_v128(self.f, v) {
          SimdRepCtx::add_rev_dep_edge(rev_deps, out.index, v.index)
        }
        if idx >= 0 && idx < nlocals && simd_rep_is_v128(self.f, v) {
          SimdRepCtx::add_rev_dep_edge(rev_deps, n + idx, v.index)
        }
      }
      @ssa.Block(entry, inner, out) | @ssa.Loop(entry, inner, out) => {
        for i, pv in inner.param_values {
          if i < entry.length() &&
            simd_rep_is_v128(self.f, pv) &&
            simd_rep_is_v128(self.f, entry[i]) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, pv.index, entry[i].index)
          }
        }
        self.build_rev_deps_region(rev_deps, inner, Some(out))
      }
      @ssa.If(_, entry, then_r, else_r, out) => {
        for i, pv in then_r.param_values {
          if i < entry.length() &&
            simd_rep_is_v128(self.f, pv) &&
            simd_rep_is_v128(self.f, entry[i]) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, pv.index, entry[i].index)
          }
        }
        for i, pv in else_r.param_values {
          if i < entry.length() &&
            simd_rep_is_v128(self.f, pv) &&
            simd_rep_is_v128(self.f, entry[i]) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, pv.index, entry[i].index)
          }
        }
        self.build_rev_deps_region(rev_deps, then_r, Some(out))
        self.build_rev_deps_region(rev_deps, else_r, Some(out))
      }
      @ssa.LegacyTry(entry, body, catches, _, out) => {
        for i, pv in body.param_values {
          if i < entry.length() &&
            simd_rep_is_v128(self.f, pv) &&
            simd_rep_is_v128(self.f, entry[i]) {
            SimdRepCtx::add_rev_dep_edge(rev_deps, pv.index, entry[i].index)
          }
        }
        self.build_rev_deps_region(rev_deps, body, Some(out))
        for c in catches {
          self.build_rev_deps_region(rev_deps, c.region, Some(out))
        }
      }
      @ssa.BrIf(_, target, args) =>
        self.build_rev_deps_branch(rev_deps, args, target)
      _ => ()
    }
  }
  match region.term {
    @ssa.Yield(args) =>
      match result_values {
        Some(res) =>
          for i, arg in args {
            if i < res.length() &&
              simd_rep_is_v128(self.f, res[i]) &&
              simd_rep_is_v128(self.f, arg) {
              SimdRepCtx::add_rev_dep_edge(rev_deps, res[i].index, arg.index)
            }
          }
        None => ()
      }
    @ssa.Br(label, args) =>
      self.build_rev_deps_branch(
        rev_deps,
        args,
        @ssa.BranchTarget::Label(label),
      )
    @ssa.BrTable(_, targets, args) =>
      for target in targets {
        self.build_rev_deps_branch(rev_deps, args, target)
      }
    _ => ()
  }
}

///|
/// Phase 22 (P2-01): Linear O(ops + V + E) monotone backward fixpoint for
/// `must_preserve_bits` via reverse dependency graph + worklist propagation.
/// Only nodes transitioning `false -> true` are enqueued, so every node and
/// reverse edge is processed at most once.
fn SimdRepCtx::compute_must_preserve_bits(self : SimdRepCtx) -> Unit {
  self.mark_float_arith_defs(self.f.body)
  self.seed_must_preserve_region(self.f.body, None)
  let n = self.n
  let nlocals = self.local_must_preserve_bits.length()
  let total = n + nlocals
  let rev_deps : Array[Array[Int32]] = []
  for _i = 0; _i < total; _i = _i + 1 {
    rev_deps.push([])
  }
  // Parameter values initialize their matching mutable local slot.
  for i = 0; i < self.f.params.length(); i = i + 1 {
    if i < nlocals && self.f.params[i] == @ssa.V128 {
      SimdRepCtx::add_rev_dep_edge(rev_deps, n + i, i)
    }
  }
  self.prop_iters = 1
  self.build_rev_deps_region(rev_deps, self.f.body, None)
  let worklist : Array[Int32] = []
  for i = 0; i < n; i = i + 1 {
    if self.must_preserve_bits[i] {
      worklist.push(i)
    }
  }
  for i = 0; i < nlocals; i = i + 1 {
    if self.local_must_preserve_bits[i] {
      worklist.push(n + i)
    }
  }
  let mut head = 0
  while head < worklist.length() {
    let u = worklist[head]
    head = head + 1
    for v in rev_deps[u] {
      if v < n {
        if self.mark_must_preserve({ index: v, }) {
          worklist.push(v)
        }
      } else {
        let local_idx = v - n
        if self.mark_local_must_preserve(local_idx) {
          worklist.push(v)
        }
      }
    }
  }
}

///|
fn simd_rep_choose(f32 : Int32, f64 : Int32, i32 : Int32) -> @moon_ast.SimdRep? {
  if f32 == 0 && f64 == 0 && i32 == 0 {
    return None
  }
  // Deterministic tie-break: integer default first, then f32, then f64.
  if i32 >= f32 && i32 >= f64 {
    Some(@moon_ast.RepI32x4)
  } else if f32 >= f64 {
    Some(@moon_ast.RepF32x4)
  } else {
    Some(@moon_ast.RepF64x2)
  }
}

///|
fn SimdRepCtx::decide_value_reps(self : SimdRepCtx) -> Unit {
  let decided : Array[Bool] = []
  for i = 0; i < self.n; i = i + 1 {
    decided.push(false)
  }
  for i = 0; i < self.n; i = i + 1 {
    if self.f.values[i] != @ssa.V128 {
      continue
    }
    if self.hard_packed[i] {
      self.reps[i] = @moon_ast.RepPacked
      decided[i] = true
      continue
    }
    if self.must_preserve_bits[i] {
      // Mandatory raw-bit preservation: forbid RepF32x4 regardless of vote weights.
      self.reps[i] = match simd_rep_choose(0, self.vf64[i], self.vi32[i]) {
        Some(rep) => rep
        None => @moon_ast.RepI32x4
      }
      decided[i] = true
      continue
    }
    match simd_rep_choose(self.vf32[i], self.vf64[i], self.vi32[i]) {
      Some(rep) => {
        self.reps[i] = rep
        decided[i] = true
      }
      None => ()
    }
  }
  // Phase 22 (P2-01): O(V + E) frontier worklist label propagation through
  // neutral/flow edges. Only undecided neighbours of newly decided nodes are
  // visited, preserving deterministic majority selection per wave.
  let mut frontier : Array[Int32] = []
  let in_candidates : Array[Bool] = []
  for i = 0; i < self.n; i = i + 1 {
    in_candidates.push(false)
    if self.f.values[i] == @ssa.V128 && decided[i] {
      frontier.push(i)
    }
  }
  while frontier.length() > 0 {
    let candidates : Array[Int32] = []
    for u in frontier {
      for nb in self.adj[u] {
        if nb >= 0 &&
          nb < self.n &&
          self.f.values[nb] == @ssa.V128 &&
          !decided[nb] &&
          !in_candidates[nb] {
          in_candidates[nb] = true
          candidates.push(nb)
        }
      }
    }
    let next_frontier : Array[Int32] = []
    for i in candidates {
      in_candidates[i] = false
      let mut c32 = 0
      let mut c64 = 0
      let mut ci = 0
      for nb in self.adj[i] {
        if nb >= 0 && nb < self.n && decided[nb] {
          match self.reps[nb] {
            @moon_ast.RepF32x4 => c32 = c32 + 1
            @moon_ast.RepF64x2 => c64 = c64 + 1
            @moon_ast.RepI32x4 => ci = ci + 1
            @moon_ast.RepPacked => ()
          }
        }
      }
      match simd_rep_choose(c32, c64, ci) {
        Some(rep) => {
          self.reps[i] = rep
          decided[i] = true
          next_frontier.push(i)
        }
        None => ()
      }
    }
    frontier = next_frontier
  }
  for i = 0; i < self.n; i = i + 1 {
    if self.f.values[i] == @ssa.V128 && !decided[i] {
      self.reps[i] = @moon_ast.RepI32x4
    }
  }
}

///|
fn simd_rep_decide_local_reps(
  f : @ssa.Func,
  value_reps : Array[@moon_ast.SimdRep],
  local_must : Array[Bool],
) -> (Map[Int32, @moon_ast.SimdRep], Map[Int32, Int32]) {
  let nlocals = f.local_count()
  let lf32 : Array[Int32] = []
  let lf64 : Array[Int32] = []
  let li32 : Array[Int32] = []
  for _i = 0; _i < nlocals; _i = _i + 1 {
    lf32.push(0)
    lf64.push(0)
    li32.push(0)
  }
  let add_local = fn(idx : Int32, rep : @moon_ast.SimdRep, w : Int32) -> Unit {
    if idx < 0 || idx >= nlocals {
      return
    }
    match f.local_type(idx) {
      Some(@ssa.V128) => ()
      _ => return
    }
    match rep {
      @moon_ast.RepF32x4 => lf32[idx] = lf32[idx] + w
      @moon_ast.RepF64x2 => lf64[idx] = lf64[idx] + w
      @moon_ast.RepI32x4 => li32[idx] = li32[idx] + w
      @moon_ast.RepPacked => ()
    }
  }
  // Parameter values feed their matching local slot.
  for i, ty in f.params {
    if ty == @ssa.V128 {
      add_local(i, value_reps[i], 10)
    }
  }
  fn scan_locals(region : @ssa.Region) -> Unit {
    for op in region.ops {
      match op.kind {
        @ssa.LocalSet(idx, v) =>
          if simd_rep_is_v128(f, v) {
            add_local(idx, value_reps[v.index], 8)
          }
        @ssa.LocalTee(idx, v, _) =>
          if simd_rep_is_v128(f, v) {
            add_local(idx, value_reps[v.index], 8)
          }
        @ssa.LocalGet(idx, out) =>
          if simd_rep_is_v128(f, out) {
            add_local(idx, value_reps[out.index], 6)
          }
        @ssa.Block(_, inner, _) | @ssa.Loop(_, inner, _) => scan_locals(inner)
        @ssa.If(_, _, then_r, else_r, _) => {
          scan_locals(then_r)
          scan_locals(else_r)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          scan_locals(body)
          for c in catches {
            scan_locals(c.region)
          }
        }
        _ => ()
      }
    }
  }
  scan_locals(f.body)
  let reps : Map[Int32, @moon_ast.SimdRep] = Map([])
  let demands : Map[Int32, Int32] = Map([])
  for idx = 0; idx < nlocals; idx = idx + 1 {
    match f.local_type(idx) {
      Some(@ssa.V128) => {
        let eff_f32 = if idx < local_must.length() && local_must[idx] {
          0
        } else {
          lf32[idx]
        }
        let rep = match simd_rep_choose(eff_f32, lf64[idx], li32[idx]) {
          Some(r) => r
          None => @moon_ast.RepI32x4
        }
        reps[idx] = rep
        // Local state is observed across control-flow joins and loops, so the
        // demand mask is conservatively full.
        demands[idx] = rep.full_mask()
      }
      _ => ()
    }
  }
  (reps, demands)
}

///|
fn simd_rep_word_mask(lane : @ssa.V128LaneKind, idx : Int32) -> Int32 {
  match lane {
    @ssa.I8x16S | @ssa.I8x16U => 1 << (idx / 4)
    @ssa.I16x8S | @ssa.I16x8U => 1 << (idx / 2)
    @ssa.I32x4 => 1 << idx
    @ssa.I64x2 => 3 << (idx * 2)
  }
}

///|
/// Convert a 4-word mask to the lane mask of a value representation.
fn simd_rep_word_mask_to_rep(
  rep : @moon_ast.SimdRep,
  word_mask : Int32,
) -> Int32 {
  match rep {
    @moon_ast.RepF64x2 => {
      let mut out = 0
      if (word_mask & 0x3) != 0 {
        out = out | 1
      }
      if (word_mask & 0xC) != 0 {
        out = out | 2
      }
      out
    }
    @moon_ast.RepPacked => word_mask & 0xF
    _ => word_mask & 0xF
  }
}

///|
/// Convert an output mask to an input value's lane granularity. Different lane
/// counts (for example f64x2 -> i32x4) are conservatively widened to full.
fn simd_rep_propagate_mask(
  out_rep : @moon_ast.SimdRep,
  in_rep : @moon_ast.SimdRep,
  mask : Int32,
) -> Int32 {
  if out_rep.lane_count() == in_rep.lane_count() {
    mask & in_rep.full_mask()
  } else {
    in_rep.full_mask()
  }
}

///|
fn SimdRepCtx::demand_input(
  self : SimdRepCtx,
  out_id : @ssa.ValueId,
  in_id : @ssa.ValueId,
  mask : Int32,
) -> Unit {
  if !simd_rep_is_v128(self.f, in_id) || !simd_rep_is_v128(self.f, out_id) {
    return
  }
  let out_rep = self.reps[out_id.index]
  let in_rep = self.reps[in_id.index]
  let m = simd_rep_propagate_mask(out_rep, in_rep, mask)
  self.demand[in_id.index] = self.demand[in_id.index] | m
}

///|
fn SimdRepCtx::demand_full(self : SimdRepCtx, id : @ssa.ValueId) -> Unit {
  if !simd_rep_is_v128(self.f, id) {
    return
  }
  let rep = self.reps[id.index]
  self.demand[id.index] = self.demand[id.index] | rep.full_mask()
}

///|
/// Demand mask (in `rep` lane space) for extracting lane `lane` of a value
/// with `width_bits` (32 or 64) lanes.
fn simd_rep_extract_mask(
  rep : @moon_ast.SimdRep,
  width_bits : Int32,
  lane : Int32,
) -> Int32 {
  match rep {
    @moon_ast.RepF64x2 =>
      if width_bits == 32 {
        1 << (lane / 2)
      } else {
        1 << lane
      }
    _ => if width_bits == 32 { 1 << lane } else { 3 << (lane * 2) }
  }
}

///|
/// Demand mask for the vector input of a replace_lane whose output has
/// `out_mask` in `out_rep` lane space and overwrites `lane` of `width_bits`.
fn simd_rep_replace_keep(
  out_rep : @moon_ast.SimdRep,
  vec_rep : @moon_ast.SimdRep,
  out_mask : Int32,
  width_bits : Int32,
  lane : Int32,
) -> Int32 {
  let word_mask = if width_bits == 32 { 1 << lane } else { 3 << (lane * 2) }
  match out_rep {
    @moon_ast.RepF64x2 =>
      if width_bits == 64 {
        let keep = out_mask & ((1 << lane) ^ -1)
        match vec_rep {
          @moon_ast.RepF64x2 => keep
          _ => {
            let mut w = 0
            if (keep & 1) != 0 {
              w = w | 0x3
            }
            if (keep & 2) != 0 {
              w = w | 0xC
            }
            w
          }
        }
      } else {
        // A 32-bit replace into an f64x2-held value overwrites one word of a
        // double lane. `out_mask` is in f64 lane space, so widen it to words
        // first, drop the overwritten word, then map back to the vector
        // input's own representation.
        let out_words = (if (out_mask & 1) != 0 { 0x3 } else { 0 }) |
          (if (out_mask & 2) != 0 { 0xC } else { 0 })
        let keep_words = out_words & ((1 << lane) ^ -1)
        simd_rep_word_mask_to_rep(vec_rep, keep_words)
      }
    _ => {
      let keep_words = out_mask & (word_mask ^ -1)
      simd_rep_word_mask_to_rep(vec_rep, keep_words)
    }
  }
}

///|
fn SimdRepCtx::demand_word_input(
  self : SimdRepCtx,
  in_id : @ssa.ValueId,
  word_mask : Int32,
) -> Unit {
  if !simd_rep_is_v128(self.f, in_id) {
    return
  }
  let rep = self.reps[in_id.index]
  let m = simd_rep_word_mask_to_rep(rep, word_mask)
  self.demand[in_id.index] = self.demand[in_id.index] | m
}

///|
fn SimdRepCtx::demand_region(
  self : SimdRepCtx,
  region : @ssa.Region,
  result_values : Array[@ssa.ValueId]?,
) -> Unit {
  // Terminator demand.
  match region.term {
    @ssa.Yield(args) =>
      match result_values {
        Some(res) =>
          for i, arg in args {
            if i < res.length() && simd_rep_is_v128(self.f, arg) {
              if simd_rep_is_v128(self.f, res[i]) {
                let m = simd_rep_propagate_mask(
                  self.reps[res[i].index],
                  self.reps[arg.index],
                  self.demand[res[i].index],
                )
                self.demand[arg.index] = self.demand[arg.index] | m
              } else {
                self.demand_full(arg)
              }
            }
          }
        None =>
          for arg in args {
            self.demand_full(arg)
          }
      }
    @ssa.Br(label, args) =>
      self.demand_branch_args(args, @ssa.BranchTarget::Label(label))
    @ssa.BrTable(_, targets, args) =>
      for target in targets {
        self.demand_branch_args(args, target)
      }
    @ssa.Return(args) =>
      for arg in args {
        self.demand_full(arg)
      }
    @ssa.Throw(_, _, args) =>
      for arg in args {
        self.demand_full(arg)
      }
    _ => ()
  }

  // Reverse-order backward traversal so acyclic chains converge in 1 pass.
  for op_idx = region.ops.length() - 1; op_idx >= 0; op_idx = op_idx - 1 {
    let op = region.ops[op_idx]
    let kind = op.kind
    match kind {
      @ssa.Block(entry, inner, out) => {
        self.demand_region(inner, Some(out))
        for i, pv in inner.param_values {
          if i < entry.length() && simd_rep_is_v128(self.f, pv) {
            let m = simd_rep_propagate_mask(
              self.reps[pv.index],
              self.reps[entry[i].index],
              self.demand[pv.index],
            )
            if simd_rep_is_v128(self.f, entry[i]) {
              self.demand[entry[i].index] = self.demand[entry[i].index] | m
            }
          }
        }
        continue
      }
      @ssa.Loop(entry, inner, out) => {
        self.demand_region(inner, Some(out))
        for i, pv in inner.param_values {
          if i < entry.length() && simd_rep_is_v128(self.f, pv) {
            let m = simd_rep_propagate_mask(
              self.reps[pv.index],
              self.reps[entry[i].index],
              self.demand[pv.index],
            )
            if simd_rep_is_v128(self.f, entry[i]) {
              self.demand[entry[i].index] = self.demand[entry[i].index] | m
            }
          }
        }
        continue
      }
      @ssa.If(_, entry, then_r, else_r, out) => {
        self.demand_region(then_r, Some(out))
        self.demand_region(else_r, Some(out))
        for r in [then_r, else_r] {
          for i, pv in r.param_values {
            if i < entry.length() && simd_rep_is_v128(self.f, pv) {
              let m = simd_rep_propagate_mask(
                self.reps[pv.index],
                self.reps[entry[i].index],
                self.demand[pv.index],
              )
              if simd_rep_is_v128(self.f, entry[i]) {
                self.demand[entry[i].index] = self.demand[entry[i].index] | m
              }
            }
          }
        }
        continue
      }
      @ssa.LegacyTry(entry, body, catches, _, out) => {
        for c in catches {
          self.demand_region(c.region, Some(out))
        }
        self.demand_region(body, Some(out))
        for i, pv in body.param_values {
          if i < entry.length() && simd_rep_is_v128(self.f, pv) {
            let m = simd_rep_propagate_mask(
              self.reps[pv.index],
              self.reps[entry[i].index],
              self.demand[pv.index],
            )
            if simd_rep_is_v128(self.f, entry[i]) {
              self.demand[entry[i].index] = self.demand[entry[i].index] | m
            }
          }
        }
        continue
      }
      _ => ()
    }
    let outputs = simd_rep_op_outputs(kind)
    let out_id = if outputs.length() == 1 {
      outputs[0]
    } else {
      @ssa.ValueId::{ index: -1, }
    }
    let out_mask = if out_id.index >= 0 && simd_rep_is_v128(self.f, out_id) {
      self.demand[out_id.index]
    } else {
      0
    }
    match kind {
      @ssa.ExtractLane(lane_kind, lane, input, _) => {
        let word_mask = simd_rep_word_mask(lane_kind, lane)
        self.demand_word_input(input, word_mask)
      }
      @ssa.F32x4ExtractLane(lane, input, _) =>
        if simd_rep_is_v128(self.f, input) {
          let m = simd_rep_extract_mask(self.reps[input.index], 32, lane)
          self.demand[input.index] = self.demand[input.index] | m
        }
      @ssa.F64x2ExtractLane(lane, input, _) =>
        if simd_rep_is_v128(self.f, input) {
          let m = simd_rep_extract_mask(self.reps[input.index], 64, lane)
          self.demand[input.index] = self.demand[input.index] | m
        }
      @ssa.ReplaceLane(lane_kind, lane, vec, _, _) =>
        if simd_rep_is_v128(self.f, vec) && simd_rep_is_v128(self.f, out_id) {
          let width = match lane_kind {
            @ssa.I64x2 => 64
            _ => 32
          }
          let keep = simd_rep_replace_keep(
            self.reps[out_id.index],
            self.reps[vec.index],
            out_mask,
            width,
            lane,
          )
          self.demand[vec.index] = self.demand[vec.index] | keep
        }
      @ssa.F32x4ReplaceLane(lane, vec, _, _) =>
        if simd_rep_is_v128(self.f, vec) && simd_rep_is_v128(self.f, out_id) {
          let keep = simd_rep_replace_keep(
            self.reps[out_id.index],
            self.reps[vec.index],
            out_mask,
            32,
            lane,
          )
          self.demand[vec.index] = self.demand[vec.index] | keep
        }
      @ssa.F64x2ReplaceLane(lane, vec, _, _) =>
        if simd_rep_is_v128(self.f, vec) && simd_rep_is_v128(self.f, out_id) {
          let keep = simd_rep_replace_keep(
            self.reps[out_id.index],
            self.reps[vec.index],
            out_mask,
            64,
            lane,
          )
          self.demand[vec.index] = self.demand[vec.index] | keep
        }
      @ssa.LoadLane(_, _, _, _, vec, _) => self.demand_full(vec)
      @ssa.StoreLane(_, _, _, _, vec) => self.demand_full(vec)
      @ssa.Store(store_kind, _, _, val) =>
        match store_kind {
          @ssa.V128Store => self.demand_full(val)
          _ => ()
        }
      @ssa.GlobalSet(_, ty, val) => if ty == @ssa.V128 { self.demand_full(val) }
      @ssa.Call(_, _, _, _, _, args, results) => {
        for a in args {
          self.demand_full(a)
        }
        for r in results {
          self.demand_full(r)
        }
      }
      @ssa.CallIndirect(_, _, _, _, _, index, args, results) => {
        for a in args {
          self.demand_full(a)
        }
        for r in results {
          self.demand_full(r)
        }
        ignore(index)
      }
      @ssa.Select(_, a, b, _) =>
        if simd_rep_is_v128(self.f, out_id) {
          self.demand_input(out_id, a, out_mask)
          self.demand_input(out_id, b, out_mask)
        }
      @ssa.LocalSet(_, v) | @ssa.LocalTee(_, v, _) => self.demand_full(v)
      @ssa.BrIf(_, target, args) => self.demand_branch_args(args, target)
      @ssa.Drop(v) => self.demand_full(v)
      @ssa.Bin(binop, a, b, _) =>
        if simd_rep_bin_is_v128(binop) {
          match binop {
            @ssa.V128And
            | @ssa.V128Or
            | @ssa.V128Xor
            | @ssa.V128AndNot
            | @ssa.I32x4Add
            | @ssa.I32x4Sub
            | @ssa.I32x4Mul
            | @ssa.I32x4MinS
            | @ssa.I32x4MinU
            | @ssa.I32x4MaxS
            | @ssa.I32x4MaxU => {
              self.demand_input(out_id, a, out_mask)
              self.demand_input(out_id, b, out_mask)
            }
            _ => {
              self.demand_full(a)
              self.demand_full(b)
            }
          }
        }
      @ssa.Un(unop, v, _) =>
        if simd_rep_un_is_v128(unop) {
          match unop {
            @ssa.V128Not | @ssa.I32x4Abs | @ssa.I32x4Neg =>
              self.demand_input(out_id, v, out_mask)
            _ => self.demand_full(v)
          }
        }
      @ssa.V128Bitselect(a, b, mask, _) => {
        // `out_mask` is in the output representation's lane space. Widen it to
        // a 4-word mask before asking for word-wise demands, otherwise an
        // f64x2 output (two double lanes) would be misread as word bits.
        let word_mask = match self.reps[out_id.index] {
          @moon_ast.RepF64x2 =>
            (if (out_mask & 1) != 0 { 0x3 } else { 0 }) |
            (if (out_mask & 2) != 0 { 0xC } else { 0 })
          _ => out_mask
        }
        self.demand_word_input(a, word_mask)
        self.demand_word_input(b, word_mask)
        self.demand_word_input(mask, word_mask)
      }
      @ssa.I8x16Shuffle(lanes, a, b, _) => {
        let mut ma = 0
        let mut mb = 0
        for j = 0; j < 4; j = j + 1 {
          if (out_mask & (1 << j)) != 0 {
            for q = 0; q < 4; q = q + 1 {
              let src = lanes[j * 4 + q]
              if src < 16 {
                ma = ma | (1 << (src / 4))
              } else {
                mb = mb | (1 << ((src - 16) / 4))
              }
            }
          }
        }
        self.demand_word_input(a, ma)
        self.demand_word_input(b, mb)
      }
      @ssa.V128Shift(shape, _, _, vec, _) =>
        match shape {
          @ssa.I32x4 => self.demand_input(out_id, vec, out_mask)
          _ => self.demand_full(vec)
        }
      @ssa.V128Cmp(cmp_kind, a, b, _) => {
        let lane_wise = match cmp_kind {
          @ssa.I64x2Eq
          | @ssa.I64x2Ne
          | @ssa.I64x2LtS
          | @ssa.I64x2GtS
          | @ssa.I64x2LeS
          | @ssa.I64x2GeS => false
          _ => true
        }
        if lane_wise {
          self.demand_word_input(a, out_mask)
          self.demand_word_input(b, out_mask)
        } else {
          self.demand_full(a)
          self.demand_full(b)
        }
      }
      @ssa.F32x4Un(_, v, _) | @ssa.F64x2Un(_, v, _) =>
        self.demand_input(out_id, v, out_mask)
      @ssa.F32x4Bin(_, a, b, _) | @ssa.F64x2Bin(_, a, b, _) => {
        self.demand_input(out_id, a, out_mask)
        self.demand_input(out_id, b, out_mask)
      }
      @ssa.F32x4Cmp(_, a, b, _) => {
        self.demand_word_input(a, out_mask)
        self.demand_word_input(b, out_mask)
      }
      @ssa.F64x2Cmp(_, a, b, _) => {
        // The comparison result is RepPacked, so `out_mask` is already a word
        // mask; `demand_word_input` maps it to each operand's representation.
        self.demand_word_input(a, out_mask)
        self.demand_word_input(b, out_mask)
      }
      @ssa.Bitmask(_, v, _) | @ssa.AllTrue(_, v, _) | @ssa.AnyTrue(v, _) =>
        self.demand_full(v)
      @ssa.V128Narrow(_, a, b, _)
      | @ssa.V128ExtMul(_, a, b, _)
      | @ssa.V128Dot(a, b, _) => {
        self.demand_full(a)
        self.demand_full(b)
      }
      @ssa.V128Extend(_, v, _)
      | @ssa.V128ExtAddPairwise(_, v, _)
      | @ssa.V128Convert(_, v, _) => self.demand_full(v)
      _ => ()
    }
  }
}

///|
fn SimdRepCtx::demand_branch_args(
  self : SimdRepCtx,
  args : Array[@ssa.ValueId],
  target : @ssa.BranchTarget,
) -> Unit {
  match target {
    @ssa.Function =>
      for arg in args {
        self.demand_full(arg)
      }
    @ssa.Label(label) => {
      let dst = match self.label_params.get(label.index) {
        Some(v) => Some(v)
        None => self.label_results.get(label.index)
      }
      match dst {
        Some(values) =>
          for i, arg in args {
            if i < values.length() &&
              simd_rep_is_v128(self.f, arg) &&
              simd_rep_is_v128(self.f, values[i]) {
              let m = simd_rep_propagate_mask(
                self.reps[values[i].index],
                self.reps[arg.index],
                self.demand[values[i].index],
              )
              self.demand[arg.index] = self.demand[arg.index] | m
            } else {
              self.demand_full(arg)
            }
          }
        None =>
          for arg in args {
            self.demand_full(arg)
          }
      }
    }
  }
}

///|
fn SimdRepCtx::compute_demands(self : SimdRepCtx) -> Unit {
  // Monotone backward fixpoint; at most 4 bits per value, so the number of
  // value updates is bounded. The iteration cap is defensive.
  for _iter = 0; _iter < self.n + 8; _iter = _iter + 1 {
    let before = self.demand.copy()
    self.demand_region(self.f.body, None)
    let mut changed = false
    for i = 0; i < self.n; i = i + 1 {
      if self.demand[i] != before[i] {
        changed = true
        break
      }
    }
    if !changed {
      break
    }
  }
  // Values that are never demanded (dead pure chains) stay at mask 0; codegen
  // then only preserves trap checks of their loads.
  for i = 0; i < self.n; i = i + 1 {
    if self.f.values[i] == @ssa.V128 {
      self.demand[i] = self.demand[i] & self.reps[i].full_mask()
    }
  }
}

///|
/// Analyze SIMD representation selection and lane demand for an SSA function.
pub fn analyze_simd_rep(f : @ssa.Func) -> @moon_ast.SimdRepPlan {
  analyze_simd_rep_with_stats(f).0
}

///|
pub fn analyze_simd_rep_with_stats(
  f : @ssa.Func,
) -> (@moon_ast.SimdRepPlan, SimdRepStats) {
  // Phase 22 (P2-01): Fast-path early return for non-SIMD functions to avoid
  // all analysis array allocations and AST walks when no V128 exists.
  let mut v128_count = 0
  for ty in f.values {
    if ty == @ssa.V128 {
      v128_count = v128_count + 1
    }
  }
  let mut has_v128_local = false
  if v128_count == 0 {
    for ty in f.params {
      if ty == @ssa.V128 {
        has_v128_local = true
        break
      }
    }
    if !has_v128_local {
      for ty in f.locals {
        if ty == @ssa.V128 {
          has_v128_local = true
          break
        }
      }
    }
    if !has_v128_local {
      return (
        @moon_ast.SimdRepPlan::empty(),
        {
          v128_values: 0,
          iterations: 0,
          visited_ops: 0L,
          propagated_edges: 0L,
        },
      )
    }
  }
  let ctx = SimdRepCtx::new(f)
  ctx.collect_structure(f.body)
  ctx.collect_region(f.body, None)
  ctx.compute_must_preserve_bits()
  ctx.decide_value_reps()
  let (local_reps, local_demands) = simd_rep_decide_local_reps(
    f,
    ctx.reps,
    ctx.local_must_preserve_bits,
  )
  ctx.compute_demands()
  let plan = @moon_ast.SimdRepPlan::empty()
  let pcount = f.params.length()
  for i = 0; i < f.values.length(); i = i + 1 {
    if f.values[i] != @ssa.V128 {
      continue
    }
    let rep = ctx.reps[i]
    let demand = ctx.demand[i]
    plan.value_reps[i] = rep
    plan.value_demands[i] = demand
    let name = if i < pcount {
      "p_" + i.to_string()
    } else {
      "v_" + i.to_string()
    }
    plan.name_reps[name] = rep
    plan.name_demands[name] = demand
  }
  for idx = 0; idx < f.local_count(); idx = idx + 1 {
    match f.local_type(idx) {
      Some(@ssa.V128) => {
        let rep = local_reps.get(idx).unwrap_or(@moon_ast.RepI32x4)
        let demand = local_demands.get(idx).unwrap_or(rep.full_mask())
        plan.local_reps[idx] = rep
        plan.local_demands[idx] = demand
        plan.name_reps["l_" + idx.to_string()] = rep
        plan.name_demands["l_" + idx.to_string()] = demand
      }
      _ => ()
    }
  }
  let stats : SimdRepStats = {
    v128_values: v128_count,
    iterations: ctx.prop_iters,
    visited_ops: ctx.prop_visited_ops,
    propagated_edges: ctx.prop_edges,
  }
  (plan, stats)
}
