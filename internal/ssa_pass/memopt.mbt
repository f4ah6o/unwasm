///|
/// Phase 10: アドレス簡約 (P10-1) と境界検査除去 (P10-2) の計画。
///
/// 位置づけ:
/// - 解析・計画のみの独立パス。IR は変更しない。lower がこの計画を引いて
///   `@rt.mem_addr` の省略・checked wrapper から `*_unchecked` /
///   `check_v128` / `check_bytes` の省略を行う。
/// - 入力は `analyze_ranges(f)` の `ValueFact` と、モジュールの初期メモリ下限
///   (`MemPlanInfo`)。メモリは `memory.grow` で拡大するだけで縮小しないため、
///   初期 min ページ数は関数実行中ずっと有効な境界の下限になる。
///
/// 健全性の根拠:
/// - **BCE**（`unchecked = true`）: アドレス値の符号なし上界 `umax` と
///   u32 オフセット、アクセス幅 `width` について
///     `umax + offset_u32 + width <= min_pages * 65536`
///   を証明できた場合だけ適用する。これが成り立てば
///   1. 実効アドレスは u32 加算で溢れない（`<= 0x7FFF0000 < 2^32`）、
///   2. `sum <= 0x7FFFFFF0` なので `@rt.mem_addr` は trap しない、
///   3. `sum + width <= byte_len` が grow 後も含めて常に成り立ち、境界検査は
///      trap しない、
///   4. アクセスは読み書きする幅の全バイトが既存メモリ内にある。
///   `memory.grow` はサイズを増やすだけ、`call` / 別名 store / atomic は
///   サイズを変えないか増やすだけなので、サイズ不変区間を探す必要はない。
///   OOB になり得るアクセス（事実が ⊤、オフセット巨大、mem_min=0 等）は
///   一切検査を消さない。
/// - **アドレス簡約**（`elide_addr = true`）:
///   - offset=0 の checked アクセス: checked wrapper の境界検査は
///     `addr_u32 > byte_len - width` で trap する。ランタイムのメモリ上限は
///     32767 pages（`0x7FFF0000` バイト）なので `byte_len - width <= 0x7FFEFFF0 <
///     0x7FFFFFF0`。したがって `@rt.mem_addr(addr, 0)` が trap する
///     `addr_u32 > 0x7FFFFFF0` は checked wrapper も必ず trap し、trap の
///     語彙も順序も同じ（両者とも `out of bounds memory access`、式内の
///     他の値は SSA 値として評価済み）。mem_min_pages が不明・32767 超の
///     場合は事実から `umax <= 0x7FFFFFF0` を証明できたときだけ省略する。
///   - offset=0 の unchecked アクセス: BCE の証明から
///     `sum <= min_bytes - width < 0x7FFFFFF0` なので必ず省略できる。
///   - offset>0（定数オフセット即値化）: `offset >= 0` かつ
///     `umax + offset <= 0x7FFFFFF0` を証明できたときだけ `mem_addr` を
///     `addr + offset` に置き換える。加算は wrap せず、`mem_addr` は trap
///     しないので、checked/unchecked のどちらでも意味が保存される。
///     負の Int32 オフセット（u32 で 2^31 以上）は即値化しない。
/// - atomic は対象外（`addr:atomic` / `bce:atomic` として不適用を記録）。
///   atomic は整列検査を `mem_addr` より先に行うため、addr 省略で trap の
///   種類（unaligned vs OOB）が変わる可能性がある。Phase 10 では触れない。

///|
/// Phase 10 メモリ計画の入力。
pub(all) struct MemPlanInfo {
  has_memory : Bool
  mem_min_pages : Int32
  enable_addr : Bool
  enable_bce : Bool
}

///|
/// 1 つのメモリアクセスに対する lower 向けの決定。
pub(all) struct MemOpPlan {
  elide_addr : Bool
  unchecked : Bool
}

///|
/// 関数全体のメモリ計画。キーは op の `pos`。
pub(all) struct MemoryPlan {
  decisions : Map[Int32, MemOpPlan]
  addr_applied : Int32
  bce_applied : Int32
  rejected : Array[(String, Int32)]
}

///|
/// `pos` の決定（無ければ両方 false = 従来どおり checked + mem_addr）。
pub fn MemoryPlan::get(self : MemoryPlan, pos : Int32) -> MemOpPlan {
  match self.decisions.get(pos) {
    Some(d) => d
    None => { elide_addr: false, unchecked: false, }
  }
}

///|
/// `PassConfig` から計画入力を取り出す。
fn mem_plan_info_of(config : PassConfig) -> MemPlanInfo {
  {
    has_memory: config.has_memory,
    mem_min_pages: config.mem_min_pages,
    enable_addr: config.enable_addr,
    enable_bce: config.enable_bce,
  }
}

///|
fn mem_offset_u64(offset : Int32) -> UInt64 {
  offset.reinterpret_as_uint().to_uint64()
}

///|
/// 幅込み境界検査を削除しても trap しないと証明できるか。
fn mem_bce_provable(
  fact : ValueFact,
  offset : Int32,
  width : Int32,
  info : MemPlanInfo,
) -> Bool {
  if !info.has_memory || info.mem_min_pages <= 0 || info.mem_min_pages > 32767 {
    return false
  }
  if fact.ty != @ssa.I32 {
    return false
  }
  let min_bytes = info.mem_min_pages.to_uint64() * 65536UL
  let off_u = mem_offset_u64(offset)
  let width_u = width.to_uint64()
  // fact.umax <= 0xFFFFFFFF、off_u <= 0xFFFFFFFF、width <= 16 の和は
  // UInt64 に余裕で収まる。
  fact.umax + off_u + width_u <= min_bytes
}

///|
/// BCE を適用できない理由キー。
fn mem_bce_reject_reason(info : MemPlanInfo) -> String {
  if !info.has_memory || info.mem_min_pages <= 0 || info.mem_min_pages > 32767 {
    "bce:no-min-memory"
  } else {
    "bce:not-provable"
  }
}

///|
/// `@rt.mem_addr(addr, offset)` を `addr` または `addr + offset` に
/// 置き換えてよいか。
fn mem_addr_foldable(
  fact : ValueFact,
  offset : Int32,
  unchecked : Bool,
  info : MemPlanInfo,
) -> Bool {
  if fact.ty != @ssa.I32 {
    return false
  }
  if offset == 0 {
    if unchecked {
      // BCE の証明により実効アドレスは min_bytes 未満で 0x7FFFFFF0 以下。
      fact.umax <= 0x7FFFFFF0UL
    } else if info.has_memory &&
      info.mem_min_pages >= 0 &&
      info.mem_min_pages <= 32767 {
      // checked wrapper の境界検査が mem_addr の 0x7FFFFFF0 上限を包含する。
      true
    } else {
      fact.umax <= 0x7FFFFFF0UL
    }
  } else {
    if offset < 0 {
      return false
    }
    let off_u = offset.to_uint64()
    if off_u > 0x7FFFFFF0UL {
      return false
    }
    fact.umax <= 0x7FFFFFF0UL - off_u
  }
}

///|
priv struct MemPlanCtx {
  f : @ssa.Func
  ranges : RangeAnalysis
  info : MemPlanInfo
  decisions : Map[Int32, MemOpPlan]
  mut addr_applied : Int32
  mut bce_applied : Int32
  rejected : Map[String, Int32]
}

///|
fn mem_plan_reject(ctx : MemPlanCtx, key : String) -> Unit {
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
fn mem_plan_access(
  ctx : MemPlanCtx,
  pos : Int32,
  memarg : @ssa.MemArg,
  addr : @ssa.ValueId,
  width : Int32,
) -> Unit {
  let fact = ctx.ranges.fact_or_top(ctx.f, addr)
  let mut unchecked = false
  if ctx.info.enable_bce {
    if mem_bce_provable(fact, memarg.offset, width, ctx.info) {
      unchecked = true
      ctx.bce_applied = ctx.bce_applied + 1
    } else {
      mem_plan_reject(ctx, mem_bce_reject_reason(ctx.info))
    }
  }
  let mut elide = false
  if ctx.info.enable_addr {
    if mem_addr_foldable(fact, memarg.offset, unchecked, ctx.info) {
      elide = true
      ctx.addr_applied = ctx.addr_applied + 1
    } else {
      mem_plan_reject(ctx, "addr:unproven")
    }
  }
  if elide || unchecked {
    ctx.decisions[pos] = { elide_addr: elide, unchecked, }
  }
}

///|
fn mem_plan_op(ctx : MemPlanCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Load(kind, memarg, addr, _) =>
      mem_plan_access(ctx, op.pos, memarg, addr, kind.width())
    @ssa.Store(kind, memarg, addr, _) =>
      mem_plan_access(ctx, op.pos, memarg, addr, kind.width())
    @ssa.LoadLane(kind, memarg, _, addr, _, _) =>
      mem_plan_access(ctx, op.pos, memarg, addr, kind.width())
    @ssa.StoreLane(kind, memarg, _, addr, _) =>
      mem_plan_access(ctx, op.pos, memarg, addr, kind.width())
    // Phase 8 atomic は整列検査と OOB 検査の順序があるため対象外。
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _) => {
      if ctx.info.enable_addr {
        mem_plan_reject(ctx, "addr:atomic")
      }
      if ctx.info.enable_bce {
        mem_plan_reject(ctx, "bce:atomic")
      }
    }
    _ => ()
  }
}

///|
fn mem_plan_region(ctx : MemPlanCtx, root_region : @ssa.Region) -> Unit {
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      if op.pos < 0 {
        continue
      }
      mem_plan_op(ctx, op)
      match op.kind {
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => stack.push(child)
        @ssa.If(_, _, then_region, else_region, _) => {
          stack.push(else_region)
          stack.push(then_region)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for i = catches.length() - 1; i >= 0; i = i - 1 {
            stack.push(catches[i].region)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
}

///|
/// メモリアクセスの簡約計画を求める（独立・解析のみ）。
pub fn plan_memory(f : @ssa.Func, info : MemPlanInfo) -> MemoryPlan {
  if !info.enable_addr && !info.enable_bce {
    return {
      decisions: Map([]),
      addr_applied: 0,
      bce_applied: 0,
      rejected: [],
    }
  }
  plan_memory_with_ranges(f, info, analyze_ranges(f))
}

///|
/// 事前計算済みの `RangeAnalysis` を使う内部入口（`simplify` のキャッシュ用）。
fn plan_memory_with_ranges(
  f : @ssa.Func,
  info : MemPlanInfo,
  ranges : RangeAnalysis,
) -> MemoryPlan {
  if !info.enable_addr && !info.enable_bce {
    return {
      decisions: Map([]),
      addr_applied: 0,
      bce_applied: 0,
      rejected: [],
    }
  }
  let ctx : MemPlanCtx = {
    f,
    ranges,
    info,
    decisions: Map([]),
    addr_applied: 0,
    bce_applied: 0,
    rejected: Map([]),
  }
  mem_plan_region(ctx, f.body)
  {
    decisions: ctx.decisions,
    addr_applied: ctx.addr_applied,
    bce_applied: ctx.bce_applied,
    rejected: rejected_list(ctx.rejected),
  }
}
