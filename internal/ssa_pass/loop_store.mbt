///|
/// Phase 12 (P10-6): ループ内ストアの末尾 1 回化（Legacy `sink_loop_stores` の
/// SSA 版）。解析・計画のみで IR と `Op.pos` は変更しない。lower が計画を引き、
/// ループ本体から store を省いてループ直後に 1 回だけ出す。
///
/// 対象（すべて満たす Loop op のみ）:
/// - ループ本体が直線（ネストした Block/Loop/If なし）。store は 1 個だけで、
///   他のメモリ演算（load/store/grow/bulk/atomic 等）を含まない。
/// - store より前に制御分岐がなく、store は毎反復必ず実行される。store 後の
///   分岐はループ自身への continue（`br` / `br_if`）のみで、他ラベル・return・
///   br_table への出口がない。領域の終端は `Yield` のみ。
/// - store の値が `Yield` の値結果のいずれか（index k）と同一 SSA 値であり、
///   ループ終了時の `outs[k]` が最終反復で書かれた値に等しい。
/// - store のアドレスがループ不変（ループ外で定義された値、またはループ内の
///   `Const` で lower が再材料化できるもの）。
/// - store が trap しないと BCE 条件（`mem_bce_provable`）で証明できる。
/// - メモリが shared でない（他スレッドからストアを観測しない）。
/// - store 以外に trap・副作用・call を含まない（`phase10_op_transparent`）。
///
/// 正当性: store は非 trap、ループ内の他演算も非 trap・call/別名メモリなし。
/// store のアドレスは反復で不変なので、メモリに残るのは最終反復の値のみ。
/// 最終反復の値は `Yield` の値結果 `outs[k]` としてループ後に利用できる。
/// よってループ直後の 1 回の store と元の毎反復 store は、ループ後のメモリ・
/// 制御・trap 観測が一致する（ループが無限なら観測点に到達しない。shared は
/// 除外）。lower の `hoist_skip` と同じく、SSA IR の `Op.pos`・ValueId・
/// Verifier は不変に保つ。

///|
/// 1 つの Loop op に対する store 末尾化の計画。
pub(all) struct LoopStoreSink {
  /// ループ本体から省く store の `Op.pos`。
  store_pos : Int32
  kind : @ssa.StoreKind
  memarg : @ssa.MemArg
  /// アドレスがループ外で定義済みならその値（lower がループ後にも参照できる）。
  addr_outer : @ssa.ValueId?
  /// アドレスがループ内の `Const` ならそのリテラル（lower が再材料化する）。
  addr_const : @ssa.ConstLit?
  /// ループ後に store する値（Loop op の `outs[k]`）。
  value_out : @ssa.ValueId
}

///|
pub(all) struct LoopStoreSinkPlan {
  entries : Map[Int32, LoopStoreSink]
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
pub fn LoopStoreSinkPlan::get(
  self : LoopStoreSinkPlan,
  loop_pos : Int32,
) -> LoopStoreSink? {
  self.entries.get(loop_pos)
}

///|
fn loop_sink_reject(rejected : Map[String, Int32], key : String) -> Unit {
  match rejected.get(key) {
    Some(n) => rejected[key] = n + 1
    None => rejected[key] = 1
  }
}

///|
/// `region` 内で定義される値か（領域 params も含む）。ループ内の値は
/// store アドレスの不変性判定で「ループ外」とみなさない。
fn loop_sink_defined_in_region(region : @ssa.Region, v : @ssa.ValueId) -> Bool {
  let mut found = false
  for pv in region.param_values {
    if pv.index == v.index {
      found = true
    }
  }
  if found {
    return true
  }
  for op in region.ops {
    match op_output(op.kind) {
      Some(out) => if out.index == v.index { found = true }
      None => ()
    }
  }
  found
}

///|
/// ループ内の `Const` 定義ならそのリテラルを返す。
fn loop_sink_const_lit(
  region : @ssa.Region,
  v : @ssa.ValueId,
) -> @ssa.ConstLit? {
  for op in region.ops {
    match op.kind {
      @ssa.Const(lit, out) => if out.index == v.index { return Some(lit) }
      _ => ()
    }
  }
  None
}

///|
fn analyze_loop_store_sink(
  f : @ssa.Func,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  loop_pos : Int32,
  child : @ssa.Region,
  outs : Array[@ssa.ValueId],
  entries : Map[Int32, LoopStoreSink],
  rejected : Map[String, Int32],
) -> Unit {
  let label_idx = match child.label {
    Some(l) => l.index
    None => -1
  }
  if label_idx < 0 {
    loop_sink_reject(rejected, "loop-store:unlabeled")
    return
  }
  let mut has_store = false
  let mut seen_store = false
  let mut has_backedge = false
  let mut store_pos = 0
  let mut store_kind : @ssa.StoreKind = @ssa.I32Store
  let mut store_memarg : @ssa.MemArg = { align: 0, offset: 0, }
  let mut store_addr : @ssa.ValueId = { index: 0, }
  let mut store_val : @ssa.ValueId = { index: 0, }
  let mut bad_key : String? = None
  for op in child.ops {
    if op.pos < 0 {
      continue
    }
    if bad_key is Some(_) {
      break
    }
    match op.kind {
      @ssa.Store(kind, memarg, addr, val) =>
        if has_store {
          bad_key = Some("loop-store:multiple-stores")
        } else {
          has_store = true
          seen_store = true
          store_pos = op.pos
          store_kind = kind
          store_memarg = memarg
          store_addr = addr
          store_val = val
        }
      @ssa.Load(_, _, _, _)
      | @ssa.LoadLane(_, _, _, _, _, _)
      | @ssa.StoreLane(_, _, _, _, _)
      | @ssa.AtomicLoad(_, _, _, _)
      | @ssa.AtomicStore(_, _, _, _)
      | @ssa.AtomicRmw(_, _, _, _, _, _)
      | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
      | @ssa.AtomicWait(_, _, _, _, _, _)
      | @ssa.AtomicNotify(_, _, _, _)
      | @ssa.AtomicFence
      | @ssa.MemoryGrow(_, _, _)
      | @ssa.MemoryInit(_, _, _, _, _)
      | @ssa.MemoryCopy(_, _, _, _, _)
      | @ssa.MemoryFill(_, _, _, _)
      | @ssa.DataDrop(_) => bad_key = Some("loop-store:other-memory")
      @ssa.MemorySize(_, _) => bad_key = Some("loop-store:memory-op")
      @ssa.Block(_, _, _)
      | @ssa.Loop(_, _, _)
      | @ssa.If(_, _, _, _, _)
      | @ssa.LegacyTry(_, _, _, _, _) =>
        bad_key = Some("loop-store:nested-control")
      @ssa.BrIf(_, target, _) =>
        if !seen_store {
          bad_key = Some("loop-store:control-before-store")
        } else {
          match target {
            @ssa.Label(l) =>
              if l.index == label_idx {
                has_backedge = true
              } else {
                bad_key = Some("loop-store:exit-branch")
              }
            @ssa.Function => bad_key = Some("loop-store:exit-branch")
          }
        }
      kind =>
        if !phase10_op_transparent(kind) {
          bad_key = Some("loop-store:opaque-op")
        }
    }
  }
  match bad_key {
    Some(key) => {
      loop_sink_reject(rejected, key)
      return
    }
    None => ()
  }
  if !has_store {
    loop_sink_reject(rejected, "loop-store:no-store")
    return
  }
  if !has_backedge {
    loop_sink_reject(rejected, "loop-store:no-backedge")
    return
  }
  let yield_args = match child.term {
    @ssa.Yield(args) => args
    _ => {
      loop_sink_reject(rejected, "loop-store:non-yield-exit")
      return
    }
  }
  // 結果は Wasm 値結果 ++ 状態結果の順に並ぶ。ループが mutable local を運ぶ
  // 場合（vr=0）は状態結果側に一致するので、全結果を対象に探す。
  let nres = yield_args.length()
  let mut out_index = -1
  let mut k = 0
  while k < nres && k < outs.length() {
    if yield_args[k].index == store_val.index {
      out_index = k
    }
    k = k + 1
  }
  if out_index < 0 {
    loop_sink_reject(rejected, "loop-store:value-not-yielded")
    return
  }
  let addr_const = loop_sink_const_lit(child, store_addr)
  let addr_outer : @ssa.ValueId? = if addr_const is Some(_) {
    None
  } else if loop_sink_defined_in_region(child, store_addr) {
    loop_sink_reject(rejected, "loop-store:addr-not-invariant")
    return
  } else {
    Some(store_addr)
  }
  // trap 保存: store は BCE 条件で非 trap と証明できたものだけを末尾化する。
  if !mem_bce_provable(
      ranges.fact_or_top(f, store_addr),
      store_memarg.offset,
      store_kind.width(),
      info,
    ) {
    loop_sink_reject(rejected, "loop-store:trap-preserved")
    return
  }
  entries[loop_pos] = {
    store_pos,
    kind: store_kind,
    memarg: store_memarg,
    addr_outer,
    addr_const,
    value_out: outs[out_index],
  }
}

///|
fn walk_region_loop_store_sink(
  f : @ssa.Func,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  region : @ssa.Region,
  entries : Map[Int32, LoopStoreSink],
  rejected : Map[String, Int32],
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Loop(_, child, outs) => {
        analyze_loop_store_sink(
          f,
          ranges,
          info,
          op.pos,
          child,
          outs,
          entries,
          rejected,
        )
        walk_region_loop_store_sink(f, ranges, info, child, entries, rejected)
      }
      @ssa.Block(_, child, _) =>
        walk_region_loop_store_sink(f, ranges, info, child, entries, rejected)
      @ssa.If(_, _, then_region, else_region, _) => {
        walk_region_loop_store_sink(
          f, ranges, info, then_region, entries, rejected,
        )
        walk_region_loop_store_sink(
          f, ranges, info, else_region, entries, rejected,
        )
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        walk_region_loop_store_sink(f, ranges, info, body, entries, rejected)
        for c in catches {
          walk_region_loop_store_sink(
            f,
            ranges,
            info,
            c.region,
            entries,
            rejected,
          )
        }
      }
      _ => ()
    }
  }
}

///|
/// Phase 12 (P10-6): ループ内 store の末尾 1 回化計画。
/// `enable=false` / shared メモリ / メモリなしでは空計画を返す。
pub fn plan_loop_store_sink(
  f : @ssa.Func,
  enable : Bool,
  has_memory : Bool,
  mem_min_pages : Int32,
  mem_shared : Bool,
) -> LoopStoreSinkPlan {
  let entries : Map[Int32, LoopStoreSink] = Map([])
  let rejected_map : Map[String, Int32] = Map([])
  if !enable || !has_memory || mem_shared {
    return { entries, applied: 0, rejected: [], }
  }
  let info : MemPlanInfo = {
    has_memory,
    mem_min_pages,
    enable_addr: false,
    enable_bce: true,
  }
  let ranges = analyze_ranges(f)
  walk_region_loop_store_sink(f, ranges, info, f.body, entries, rejected_map)
  let applied = entries.length()
  { entries, applied, rejected: rejected_list(rejected_map), }
}

///|
/// テスト・診断用: 計画の不適用理由件数。
pub fn LoopStoreSinkPlan::rejected_count(
  self : LoopStoreSinkPlan,
  key : String,
) -> Int32 {
  let mut n = 0
  for entry in self.rejected {
    if entry.0 == key {
      n = entry.1
    }
  }
  n
}
