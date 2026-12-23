///|
/// Phase 20 D: D1（store→load forwarding）の独立解析のみ。
///
/// 位置づけ:
/// - **解析のみ**の独立パス。IR は一切変更しない。`PassConfig` / CLI /
///   lowering / `simplify` には配線しない（Parent 管理）。したがって既定・
///   `all`・任意の設定で生成コードは変わらない。
/// - 目的は、trap 安全な D1 候補（元 store を保持したまま、後続 load を store
///   値へ置換できる位置）を安全条件付きで列挙し、拒否理由を機械可読に残すこと。
///   実際の書き換えは行わないため、ここでの証明が不完全でも IR の意味は変わらない。
///
/// 安全条件（D1）:
/// 1. **known memory model**: `info.has_memory` が真（非共有・単一メモリ 0 を前提）。
///    不明なら解析全体を拒否する。
/// 2. **frame/pointer provenance**: アドレスは `i32.add/sub` の定数連鎖と
///    `local.tee` だけを剥がして `(base ValueId, wrap_disp, memarg.offset)` に
///    正規化する。`wrap_disp` は i32 の mod 2^32 加算、`memarg.offset` は
///    u32 の非 wrap 加算であり、**別々に保持**する。
///    - exact match: 同じ base・同じ wrap_disp・同じ offset・同じ幅/種別なら
///      演算が完全に同一なので、範囲事実なしでも同一実効アドレス。
///    - normalized match: 両アクセスについて
///      `base.umin + acc >= 0` かつ `base.umax + acc + offset + width <= 0x7FFFFFF0`
///      を証明できた場合だけ、`base + acc + offset` を厳密な実効アドレスとして
///      比較する。i32.add の途中 wrap は最終値がこの範囲なら消えるが、
///      memarg.offset の非 wrap 加算はこの上界に含める（#98 alias-mem の穴）。
///      証明できない場合は normalized match を拒否し `sroa-d1:wrap-unproven`。
/// 3. **escape**: 基底・派生値（address, i32.add/sub const, local.tee の連鎖）が
///    メモリアクセスの address、i32.add/sub const、local.tee、drop 以外で使われたら
///    解析全体を拒否する（call 引数・store 値・return/br 引数・select・
///    global.set の非 SP 更新・未知演算）。imported/host call は barrier。
/// 4. **exact byte interval / must alias**: 幅・種別は i32/i64/f32/f64 の
///    フル幅同一組のみ。部分幅（store8/16/32, load8/16/32）や lane は対象外。
///    同一 base で区間が重なるが同一でない場合は `sroa-d1:partial-overlap`。
/// 5. **must-execute**: 単一 Region の直線区間だけを対象にする。制御境界
///    （Block/Loop/If/LegacyTry）は pending を破棄し子領域を独立に解析する。
/// 6. **must-not-trap**: 元 store は保持される。store と同一実効アドレス・
///    同一幅の load は、store が成功して到達したならメモリは縮小せず同じ
///    アドレス範囲が存在するため trap しない。load の trap を消す変換は行わない。
/// 7. **barrier**: store と load の間は `phase10_op_transparent` の純粋・非 trap
///    演算のみ。別 store（同一アドレスを含む）、load、call/host、grow、bulk、
///    atomic、制御、trap し得る演算は pending を破棄する（load は観測点だが
///    ここでは保守的に barrier として扱う）。
///
/// 統計:
/// - `forwards`: 安全と証明できた D1 候補。
/// - `rejected`: 件数 > 0 の理由キー（`sroa-d1:...`）。

///|
/// 正規化済み D1 アドレス。
priv struct D1Addr {
  /// 正規化基底の ValueId index。定数アドレスは -1。
  base : Int32
  /// i32.add/sub 定数列の mod 2^32 符号付き代表。
  wrap_disp : Int64
  /// memarg.offset の u32 値（非 wrap 加算）。
  offset : Int64
  width : Int32
  /// no-wrap 証明が成り立つか。
  no_wrap : Bool
  /// no-wrap が成り立つ場合の base からの厳密変位（定数 base では実効値）。
  total : Int64
}

///|
/// D1 の転送候補 1 件。`load_pos` の load を `value`（`store_pos` の store 値）
/// へ置換できる、という解析結果だけを表す（IR は未変更）。
pub(all) struct SroaD1Forward {
  load_pos : Int32
  store_pos : Int32
  value : @ssa.ValueId
  width : Int32
  base : Int32
  /// no-wrap 証明付きの厳密変位。exact match のみなら wrap_disp + offset。
  disp : Int64
  no_wrap : Bool
}

///|
/// D1 独立解析の結果。
pub(all) struct SroaD1Analysis {
  forwards : Array[SroaD1Forward]
  rejected : Array[(String, Int32)]
}

///|
fn d1_signed32(x : Int64) -> Int64 {
  let m = x & 0xFFFFFFFFL
  if m >= 0x80000000L {
    m - 0x100000000L
  } else {
    m
  }
}

///|
fn d1_const_i32(ranges : RangeAnalysis, v : @ssa.ValueId) -> Int64? {
  match ranges.get(v) {
    Some(f) =>
      if f.ty == @ssa.I32 {
        match f.constant {
          Some(bits) => Some(d1_signed32(bits))
          None => None
        }
      } else {
        None
      }
    None => None
  }
}

///|
/// `addr` を `(base, wrap_disp)` へ正規化する。定数アドレスは base = -1 で
/// `const_value` を返す。剥がせない演算に当たったら現在の値を base とする。
priv struct D1Peel {
  base : Int32
  const_value : Int64?
  wrap_disp : Int64
  /// 剥がした途中の値（基底・LocalTee 出力・i32.add/sub 出力）の index。
  chain : Array[Int32]
}

///|
fn d1_peel(
  ranges : RangeAnalysis,
  defs : Map[Int32, @ssa.OpKind],
  addr : @ssa.ValueId,
) -> D1Peel {
  let chain : Array[Int32] = [addr.index]
  let mut cur = addr
  let mut acc = 0L
  let mut depth = 0
  while depth < 16 {
    match d1_const_i32(ranges, cur) {
      Some(c) =>
        return {
          base: -1,
          const_value: Some(c),
          wrap_disp: d1_signed32(acc),
          chain,
        }
      None => ()
    }
    match defs.get(cur.index) {
      Some(@ssa.LocalTee(_, src, _)) => {
        chain.push(src.index)
        cur = src
      }
      Some(@ssa.Bin(@ssa.I32Add, a, b, _)) =>
        match d1_const_i32(ranges, b) {
          Some(c) => {
            acc = d1_signed32(acc + c)
            chain.push(a.index)
            cur = a
          }
          None =>
            match d1_const_i32(ranges, a) {
              Some(c) => {
                acc = d1_signed32(acc + c)
                chain.push(b.index)
                cur = b
              }
              None => break
            }
        }
      Some(@ssa.Bin(@ssa.I32Sub, a, b, _)) =>
        match d1_const_i32(ranges, b) {
          Some(c) => {
            acc = d1_signed32(acc - c)
            chain.push(a.index)
            cur = a
          }
          None => break
        }
      _ => break
    }
    depth = depth + 1
  }
  { base: cur.index, const_value: None, wrap_disp: d1_signed32(acc), chain, }
}

///|
fn d1_addr_of(
  ranges : RangeAnalysis,
  defs : Map[Int32, @ssa.OpKind],
  addr : @ssa.ValueId,
  offset : Int32,
  width : Int32,
) -> D1Addr {
  let peel = d1_peel(ranges, defs, addr)
  let offset_u = offset.reinterpret_as_uint().to_uint64().reinterpret_as_int64()
  match peel.const_value {
    Some(c) => {
      let total = c + peel.wrap_disp + offset_u
      let ok = total >= 0L && total <= 0x7FFFFFF0L
      {
        base: -1,
        wrap_disp: peel.wrap_disp,
        offset: offset_u,
        width,
        no_wrap: ok,
        total,
      }
    }
    None => {
      let mut ok = false
      let mut total = 0L
      let bv : @ssa.ValueId = { index: peel.base, }
      match ranges.get(bv) {
        Some(f) =>
          if f.ty == @ssa.I32 {
            let umin = f.umin.reinterpret_as_int64()
            let umax = f.umax.reinterpret_as_int64()
            let low = umin + peel.wrap_disp
            let high = umax + peel.wrap_disp + offset_u
            if low >= 0L && high + width.to_int64() <= 0x7FFFFFF0L {
              ok = true
              total = peel.wrap_disp + offset_u
            }
          } else {
            ()
          }
        None => ()
      }
      {
        base: peel.base,
        wrap_disp: peel.wrap_disp,
        offset: offset_u,
        width,
        no_wrap: ok,
        total,
      }
    }
  }
}

///|
/// 2 アクセスが同一実効アドレスと証明できるか。
fn d1_same_effective(a : D1Addr, b : D1Addr) -> Bool {
  if a.base == b.base &&
    a.base >= 0 &&
    a.wrap_disp == b.wrap_disp &&
    a.offset == b.offset {
    // exact match: 同じ演算列。
    return true
  }
  if a.no_wrap && b.no_wrap && a.base == b.base && a.total == b.total {
    return true
  }
  false
}

///|
/// 2 アクセスが（実効アドレスが違っても）同一 base 上で重なり得るか。
/// 幅は別に扱う。
fn d1_may_overlap(a : D1Addr, b : D1Addr) -> Bool {
  if a.base != b.base {
    // 定数同士以外、異なる基底は may-alias。
    return a.base < 0 || b.base < 0
  }
  if a.no_wrap && b.no_wrap {
    a.total < b.total + b.width.to_int64() &&
    b.total < a.total + a.width.to_int64()
  } else if a.base >= 0 && a.wrap_disp == b.wrap_disp && a.offset == b.offset {
    true
  } else {
    // 実効アドレスが不明なら may-alias とみなす。
    true
  }
}

///|
/// D1 でビット列をそのまま転送できる store/load の組（フル幅のみ）。
fn d1_forward_compatible(
  store_kind : @ssa.StoreKind,
  load_kind : @ssa.LoadKind,
) -> Bool {
  match (store_kind, load_kind) {
    (@ssa.I32Store, @ssa.I32Load) => true
    (@ssa.I64Store, @ssa.I64Load) => true
    (@ssa.F32Store, @ssa.F32Load) => true
    (@ssa.F64Store, @ssa.F64Load) => true
    _ => false
  }
}

///|
priv struct D1Pending {
  pos : Int32
  addr : D1Addr
  kind : @ssa.StoreKind
  value : @ssa.ValueId
}

///|
priv struct D1Ctx {
  ranges : RangeAnalysis
  defs : Map[Int32, @ssa.OpKind]
  forwards : Array[SroaD1Forward]
  rejected : Map[String, Int32]
}

///|
fn d1_reject(ctx : D1Ctx, key : String) -> Unit {
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
fn d1_collect_defs_region(
  region : @ssa.Region,
  defs : Map[Int32, @ssa.OpKind],
) -> Unit {
  for op in region.ops {
    match op_output(op.kind) {
      Some(out) => defs[out.index] = op.kind
      None => ()
    }
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        d1_collect_defs_region(child, defs)
      @ssa.If(_, _, then_region, else_region, _) => {
        d1_collect_defs_region(then_region, defs)
        d1_collect_defs_region(else_region, defs)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        d1_collect_defs_region(body, defs)
        for c in catches {
          d1_collect_defs_region(c.region, defs)
        }
      }
      _ => ()
    }
  }
}

///|
fn d1_mark_chain(
  ranges : RangeAnalysis,
  defs : Map[Int32, @ssa.OpKind],
  addr : @ssa.ValueId,
  derived : Map[Int32, Bool],
) -> Unit {
  let peel = d1_peel(ranges, defs, addr)
  for idx in peel.chain {
    derived[idx] = true
  }
}

///|
fn d1_collect_derived_region(
  region : @ssa.Region,
  ranges : RangeAnalysis,
  defs : Map[Int32, @ssa.OpKind],
  derived : Map[Int32, Bool],
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Load(_, _, addr, _)
      | @ssa.LoadLane(_, _, _, addr, _, _)
      | @ssa.Store(_, _, addr, _)
      | @ssa.StoreLane(_, _, _, addr, _) =>
        d1_mark_chain(ranges, defs, addr, derived)
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        d1_collect_derived_region(child, ranges, defs, derived)
      @ssa.If(_, _, then_region, else_region, _) => {
        d1_collect_derived_region(then_region, ranges, defs, derived)
        d1_collect_derived_region(else_region, ranges, defs, derived)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        d1_collect_derived_region(body, ranges, defs, derived)
        for c in catches {
          d1_collect_derived_region(c.region, ranges, defs, derived)
        }
      }
      _ => ()
    }
  }
}

///|
/// `v` がフレーム派生値として許される使われ方か。
fn d1_use_allowed(
  ranges : RangeAnalysis,
  kind : @ssa.OpKind,
  v : @ssa.ValueId,
) -> Bool {
  match kind {
    @ssa.Load(_, _, addr, _) => addr.index == v.index
    @ssa.LoadLane(_, _, _, addr, _, _) => addr.index == v.index
    @ssa.Store(_, _, addr, val) => addr.index == v.index && val.index != v.index
    @ssa.StoreLane(_, _, _, addr, _) => addr.index == v.index
    @ssa.Bin(@ssa.I32Add, a, b, _) =>
      (a.index == v.index && d1_const_i32(ranges, b) is Some(_)) ||
      (b.index == v.index && d1_const_i32(ranges, a) is Some(_))
    @ssa.Bin(@ssa.I32Sub, a, b, _) =>
      a.index == v.index && d1_const_i32(ranges, b) is Some(_)
    @ssa.LocalTee(_, src, _) => src.index == v.index
    @ssa.Drop(x) => x.index == v.index
    _ => false
  }
}

///|
fn d1_region_escapes(
  region : @ssa.Region,
  ranges : RangeAnalysis,
  derived : Map[Int32, Bool],
) -> Bool {
  for op in region.ops {
    for v in op_inputs(op.kind) {
      match derived.get(v.index) {
        Some(true) => if !d1_use_allowed(ranges, op.kind, v) { return true }
        _ => ()
      }
    }
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        if d1_region_escapes(child, ranges, derived) {
          return true
        }
      @ssa.If(_, _, then_region, else_region, _) => {
        if d1_region_escapes(then_region, ranges, derived) {
          return true
        }
        if d1_region_escapes(else_region, ranges, derived) {
          return true
        }
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        if d1_region_escapes(body, ranges, derived) {
          return true
        }
        for c in catches {
          if d1_region_escapes(c.region, ranges, derived) {
            return true
          }
        }
      }
      _ => ()
    }
  }
  let term_values : Array[@ssa.ValueId] = []
  match region.term {
    @ssa.Yield(args) | @ssa.Return(args) | @ssa.Br(_, args) =>
      for v in args {
        term_values.push(v)
      }
    @ssa.BrTable(index, _, args) => {
      term_values.push(index)
      for v in args {
        term_values.push(v)
      }
    }
    @ssa.Throw(_, _, args) =>
      for v in args {
        term_values.push(v)
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
  for v in term_values {
    match derived.get(v.index) {
      Some(true) => return true
      _ => ()
    }
  }
  false
}

///|
fn d1_region(ctx : D1Ctx, region : @ssa.Region) -> Unit {
  let pending : Array[D1Pending] = []
  for op in region.ops {
    if op.pos < 0 {
      continue
    }
    match op.kind {
      @ssa.Store(kind, memarg, addr, val) => {
        // 別 store は（同一アドレスでも別アドレスでも）保守的に barrier。
        pending.clear()
        let a = d1_addr_of(
          ctx.ranges,
          ctx.defs,
          addr,
          memarg.offset,
          kind.width(),
        )
        pending.push({ pos: op.pos, addr: a, kind, value: val, })
      }
      @ssa.Load(kind, memarg, addr, _) => {
        let a = d1_addr_of(
          ctx.ranges,
          ctx.defs,
          addr,
          memarg.offset,
          kind.width(),
        )
        for st in pending {
          let same = d1_same_effective(st.addr, a)
          if same {
            if d1_forward_compatible(st.kind, kind) {
              ctx.forwards.push({
                load_pos: op.pos,
                store_pos: st.pos,
                value: st.value,
                width: kind.width(),
                base: a.base,
                disp: if a.no_wrap {
                  a.total
                } else {
                  a.wrap_disp + a.offset
                },
                no_wrap: a.no_wrap,
              })
            } else {
              d1_reject(ctx, "sroa-d1:width-mismatch")
            }
          } else if st.addr.base == a.base &&
            st.addr.base >= 0 &&
            d1_signed32(st.addr.wrap_disp + st.addr.offset) ==
            d1_signed32(a.wrap_disp + a.offset) {
            // mod 2^32 の和だけが一致するが no-wrap を証明できない。
            d1_reject(ctx, "sroa-d1:wrap-unproven")
          } else if d1_may_overlap(st.addr, a) {
            d1_reject(ctx, "sroa-d1:partial-overlap")
          }
        }
        // load は観測点。ここでは保守的に pending を維持する（メモリは不変）。
      }
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => {
        pending.clear()
        d1_region(ctx, child)
      }
      @ssa.If(_, _, then_region, else_region, _) => {
        pending.clear()
        d1_region(ctx, then_region)
        d1_region(ctx, else_region)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        pending.clear()
        d1_region(ctx, body)
        for c in catches {
          d1_region(ctx, c.region)
        }
      }
      kind => if !phase10_op_transparent(kind) { pending.clear() }
    }
  }
}

///|
/// D1（store→load forwarding）の独立解析。IR は変更しない。
/// 安全と証明できた候補だけを `forwards` に返す。
///
/// `shared` は対象モジュールのメモリが共有メモリ（threads/atomic 用）か。
/// `MemPlanInfo` には共有フラグが無いため明示的な引数で受け取り、true の場合は
/// atomic/同期・ホスト再入の意味論を安全に扱えないので全候補を拒否する
/// （`sroa-d1:shared-memory`）。未配線の解析 API だが、将来の配線時に
/// 呼び出し側が共有メモリを渡し忘れないよう必須引数にしている。
pub fn analyze_sroa_d1(
  f : @ssa.Func,
  info : MemPlanInfo,
  shared : Bool,
) -> SroaD1Analysis {
  let rejected : Map[String, Int32] = Map([])
  let empty : Array[SroaD1Forward] = []
  if shared {
    rejected["sroa-d1:shared-memory"] = 1
    return { forwards: empty, rejected: rejected_list(rejected), }
  }
  if !info.has_memory {
    rejected["sroa-d1:unknown-memory-model"] = 1
    return { forwards: empty, rejected: rejected_list(rejected), }
  }
  let ranges = analyze_ranges(f)
  let defs : Map[Int32, @ssa.OpKind] = Map([])
  d1_collect_defs_region(f.body, defs)
  let derived : Map[Int32, Bool] = Map([])
  d1_collect_derived_region(f.body, ranges, defs, derived)
  if d1_region_escapes(f.body, ranges, derived) {
    rejected["sroa-d1:escaped-base"] = 1
    return { forwards: empty, rejected: rejected_list(rejected), }
  }
  let ctx : D1Ctx = { ranges, defs, forwards: [], rejected, }
  d1_region(ctx, f.body)
  { forwards: ctx.forwards, rejected: rejected_list(ctx.rejected), }
}
