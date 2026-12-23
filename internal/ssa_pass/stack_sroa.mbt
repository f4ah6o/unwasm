///|
/// Phase 19 Agent B: Shadow-Stack SROA（実験的・既定 OFF）。
///
/// 契約:
/// - フレーム基底は global 名ではなく定義使用関係から認識する。関数内で
///   `global.set g, i32.add/sub(global.get g, 定数)` という read-modify-write が
///   ある i32 global g をスタックポインタとみなし、トップレベル Region で最初の
///   `global.set g` より前に現れる `global.get g` の出力をフレーム基底とする。
///   基底から `i32.add/sub` の定数連鎖で導出された SSA 値も同じ基底へ正規化する
///   （`alias_normalize` を再利用）。
/// - 基底（またはその導出値）がメモリアクセスのアドレス・SP 更新・local コピー
///   以外で使われる場合（call 引数、store 値、select、block 引数、return 値、
///   未知の演算等）はエスケープとみなし、パス全体を拒否する
///   （`stack-sroa:base-escapes`）。
/// - 単一 Region 内の直線区間（透過演算と、衝突しないフル幅フレームアクセス
///   だけからなる区間）で、固定変位・固定幅・同一種別のスロットを SSA 値へ昇格
///   する。対象は i32/i64/f32/f64/v128 のフル幅 load/store のみ。部分幅
///   （store8/16/32・load8/16/32・lane）や未対応アクセスは区間境界（障壁）。
/// - 同一基底で区間が重なるが幅・種別・変位が異なるスロット（隣接は可、部分重複・
///   幅違いは不可）は両方とも昇格しない（`stack-sroa:overlap-conflict`）。
/// - SROA と数えるのは、実際に中間 store を削除したスロットに限る。スロットの
///   昇格条件は「同一区間内に store が 2 回以上あり、最初の store が BCE または
///   先行アクセスのガードで非 trap と証明できる」か「store が 3 回以上ある」。
///   最初の store は（非 trap 証明が無ければ）書き戻しの基準として保持し、
///   最後の store は常に保持する。中間 store だけを削除し、そのスロットの
///   読み出し（最初の store より後）を最新の store 値へ置換する。削除が 1 件も
///   起きなかったスロットの load 置換は破棄する（単なる隣接 store→load 転送を
///   SROA と数えない）。
/// - 最初の store より前の load は初期メモリ内容を読むため保持し、ゼロへ置き換え
///   ない。trap し得る演算・未知ポインタのアクセス・call / host 再入 / grow /
///   bulk / atomic / sync / 制御（Block/Loop/If/LegacyTry/BrIf）・例外・早期
///   return は区間境界であり、境界の前に最後の store を書き戻す（保持する）。
///   途中 trap 時にも、それまでに削除されなかった最後の store がメモリに残る。
/// - SP 更新（global.get/set とその加算）は透過として扱い、一括削除しない。
/// - 共有メモリ（config.mem_shared）ではパス全体を拒否する。
/// - 候補数上限（Region あたり 256 フル幅アクセス）を超えた Region は解析しない
///   （`stack-sroa:candidate-limit`）。出力を持たない store の削除は
///   `RuleCtx.removed`、load は `substitute` で行い、`Op.pos`・ValueId・値型・
///   順序は不変。

///|
priv struct SroaFrame {
  base_map : Map[Int32, Int32]
  // 正規化基底 index -> 由来する global index。
  base_global : Map[Int32, Int32]
  sp_globals : Map[Int32, Bool]
  has_frame : Bool
}

///|
/// 現在の単一基底セグメント。異なる基底のアクセスは境界として区切る。
priv struct SroaSegment {
  entries : Array[SroaSegEntry]
  mut base : Int32
}

///|
priv struct SroaSlotKey {
  base : Int32
  disp : Int64
  width : Int32
  group : Int32
}

///|
priv struct SroaSegEntry {
  pos : Int32
  is_store : Bool
  key : SroaSlotKey
  value : @ssa.ValueId
  first_safe : Bool
}

///|
priv struct SroaSlotState {
  key : SroaSlotKey
  mut store_total : Int32
  mut first_safe : Bool
  mut eligible : Bool
  mut store_seen : Int32
  mut known : Bool
  mut value : @ssa.ValueId
  mut pending_pos : Int32
  mut deleted : Int32
  load_subs : Array[(@ssa.ValueId, @ssa.ValueId)]
}

///|
fn sroa_store_group(kind : @ssa.StoreKind) -> Int32 {
  match kind {
    @ssa.I32Store => 1
    @ssa.I64Store => 2
    @ssa.F32Store => 3
    @ssa.F64Store => 4
    @ssa.V128Store => 5
    _ => 0
  }
}

///|
fn sroa_load_group(kind : @ssa.LoadKind) -> Int32 {
  match kind {
    @ssa.I32Load => 1
    @ssa.I64Load => 2
    @ssa.F32Load => 3
    @ssa.F64Load => 4
    @ssa.V128Load => 5
    _ => 0
  }
}

///|
fn sroa_key_eq(a : SroaSlotKey, b : SroaSlotKey) -> Bool {
  a.base == b.base &&
  a.disp == b.disp &&
  a.width == b.width &&
  a.group == b.group
}

///|
/// 2 スロットのバイト区間が重なる可能性があるか（同一基底のみ）。
fn sroa_keys_overlap(a : SroaSlotKey, b : SroaSlotKey) -> Bool {
  if a.base != b.base {
    return false
  }
  let diff = alias_signed32(b.disp - a.disp)
  !(diff >= a.width.to_int64() || diff <= -b.width.to_int64())
}

///|
fn sroa_is_sp(frame : SroaFrame, g : Int32) -> Bool {
  match frame.sp_globals.get(g) {
    Some(true) => true
    _ => false
  }
}

///|
fn sroa_strip_tee(ctx : RuleCtx, v : @ssa.ValueId) -> @ssa.ValueId {
  let mut cur = ctx.resolve(v)
  let mut depth = 0
  while depth < 16 {
    match ctx.def_kind(cur) {
      Some(@ssa.LocalTee(_, src, _)) => {
        cur = ctx.resolve(src)
        depth = depth + 1
      }
      _ => return cur
    }
  }
  cur
}

///|
/// `v` が（local.tee を辿って）`global.get g` に由来するか。
fn sroa_global_prov(ctx : RuleCtx, v : @ssa.ValueId) -> Int32? {
  let cur = sroa_strip_tee(ctx, v)
  match ctx.def_kind(cur) {
    Some(@ssa.GlobalGet(g, @ssa.I32, _)) => Some(g)
    _ => None
  }
}

///|
fn sroa_collect_globals(
  region : @ssa.Region,
  gets : Array[(Int32, @ssa.ValueId)],
  sets : Array[(Int32, @ssa.ValueId)],
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.GlobalGet(g, @ssa.I32, out) => gets.push((g, out))
      @ssa.GlobalSet(g, @ssa.I32, val) => sets.push((g, val))
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        sroa_collect_globals(child, gets, sets)
      @ssa.If(_, _, then_region, else_region, _) => {
        sroa_collect_globals(then_region, gets, sets)
        sroa_collect_globals(else_region, gets, sets)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        sroa_collect_globals(body, gets, sets)
        for c in catches {
          sroa_collect_globals(c.region, gets, sets)
        }
      }
      _ => ()
    }
  }
}

///|
/// 関数内の定義使用関係から SP global とフレーム基底値を認識する。
fn sroa_discover_frame(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  f : @ssa.Func,
) -> SroaFrame {
  let gets : Array[(Int32, @ssa.ValueId)] = []
  let sets : Array[(Int32, @ssa.ValueId)] = []
  sroa_collect_globals(f.body, gets, sets)
  let sp : Map[Int32, Bool] = Map([])
  for pair in sets {
    let g = pair.0
    let val = sroa_strip_tee(ctx, pair.1)
    let is_adjust = match ctx.def_kind(val) {
      Some(@ssa.Bin(@ssa.I32Add, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        let b_const = alias_const_bits(ctx, ranges, b) is Some(_)
        let a_const = alias_const_bits(ctx, ranges, a) is Some(_)
        (b_const && sroa_global_prov(ctx, a) == Some(g)) ||
        (a_const && sroa_global_prov(ctx, b) == Some(g))
      }
      Some(@ssa.Bin(@ssa.I32Sub, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        alias_const_bits(ctx, ranges, b) is Some(_) &&
        sroa_global_prov(ctx, a) == Some(g)
      }
      _ => false
    }
    if is_adjust {
      sp[g] = true
    }
  }
  let base_map : Map[Int32, Int32] = Map([])
  let base_global : Map[Int32, Int32] = Map([])
  let set_seen : Map[Int32, Bool] = Map([])
  let mut has_frame = false
  for op in f.body.ops {
    match op.kind {
      @ssa.GlobalSet(g, @ssa.I32, _) =>
        match sp.get(g) {
          Some(true) => set_seen[g] = true
          _ => ()
        }
      @ssa.GlobalGet(g, @ssa.I32, out) =>
        match sp.get(g) {
          Some(true) =>
            match set_seen.get(g) {
              Some(true) => ()
              _ => {
                // 呼び出しや入れ子制御内の global.set を挟むと同じ global でも
                // 値が変わり得るため、global.get 出力ごとに独立した基底とする
                // （複数 get を同一基底へ統合しない）。
                base_map[out.index] = out.index
                base_global[out.index] = g
                has_frame = true
              }
            }
          _ => ()
        }
      _ => ()
    }
  }
  { base_map, base_global, sp_globals: sp, has_frame, }
}

///|
/// 値がフレーム基底由来（基底そのもの、local.tee 別名、i32.add/sub 定数連鎖）
/// なら正規化基底 index を返す。
fn sroa_origin(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  base_map : Map[Int32, Int32],
  v : @ssa.ValueId,
) -> Int32? {
  let mut cur = ctx.resolve(v)
  let mut depth = 0
  while depth < 16 {
    match base_map.get(cur.index) {
      Some(c) => return Some(c)
      None => ()
    }
    match ctx.def_kind(cur) {
      Some(@ssa.LocalTee(_, src, _)) => {
        cur = ctx.resolve(src)
        depth = depth + 1
      }
      Some(@ssa.Bin(@ssa.I32Add, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        if alias_const_bits(ctx, ranges, b) is Some(_) {
          cur = a
          depth = depth + 1
        } else if alias_const_bits(ctx, ranges, a) is Some(_) {
          cur = b
          depth = depth + 1
        } else {
          return None
        }
      }
      Some(@ssa.Bin(@ssa.I32Sub, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        if alias_const_bits(ctx, ranges, b) is Some(_) {
          cur = a
          depth = depth + 1
        } else {
          return None
        }
      }
      _ => return None
    }
  }
  None
}

///|
/// `global.set g, val` が正当な SP 更新（`global.get g` の復元、または
/// `global.get g ± 定数`）か。任意のフレーム派生値を global へ書き出す操作は
/// エスケープとして拒否する。
fn sroa_is_sp_update_value(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  frame : SroaFrame,
  g : Int32,
  val : @ssa.ValueId,
) -> Bool {
  if !sroa_is_sp(frame, g) {
    return false
  }
  let v = sroa_strip_tee(ctx, val)
  // 保存しておいた元の SP 値（global.get g そのもの）の復元は許可する。
  match sroa_global_prov(ctx, v) {
    Some(gg) => if gg == g { return true }
    None => ()
  }
  let origin_matches = fn(c : Int32) -> Bool {
    match frame.base_global.get(c) {
      Some(gg) => gg == g
      None => false
    }
  }
  match ctx.def_kind(v) {
    Some(@ssa.Bin(@ssa.I32Add, a, b, _)) => {
      let a = ctx.resolve(a)
      let b = ctx.resolve(b)
      if alias_const_bits(ctx, ranges, b) is Some(_) {
        match sroa_origin(ctx, ranges, frame.base_map, a) {
          Some(c) => origin_matches(c)
          None => false
        }
      } else if alias_const_bits(ctx, ranges, a) is Some(_) {
        match sroa_origin(ctx, ranges, frame.base_map, b) {
          Some(c) => origin_matches(c)
          None => false
        }
      } else {
        false
      }
    }
    Some(@ssa.Bin(@ssa.I32Sub, a, b, _)) => {
      let a = ctx.resolve(a)
      let b = ctx.resolve(b)
      if alias_const_bits(ctx, ranges, b) is Some(_) {
        match sroa_origin(ctx, ranges, frame.base_map, a) {
          Some(c) => origin_matches(c)
          None => false
        }
      } else {
        false
      }
    }
    _ => false
  }
}

///|
/// フレーム基底由来の値の使用がエスケープしないか。
fn sroa_use_allowed(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  frame : SroaFrame,
  kind : @ssa.OpKind,
  v : @ssa.ValueId,
) -> Bool {
  match kind {
    @ssa.Load(_, _, addr, _) => v.index == addr.index
    @ssa.Store(_, _, addr, val) => v.index == addr.index && v.index != val.index
    @ssa.LoadLane(_, _, _, addr, _, _) => v.index == addr.index
    @ssa.StoreLane(_, _, _, addr, _) => v.index == addr.index
    @ssa.AtomicLoad(_, _, addr, _) => v.index == addr.index
    @ssa.AtomicStore(_, _, addr, val) =>
      v.index == addr.index && v.index != val.index
    @ssa.AtomicRmw(_, _, _, addr, val, _) =>
      v.index == addr.index && v.index != val.index
    @ssa.AtomicCmpxchg(_, _, addr, expected, replacement, _) =>
      v.index == addr.index &&
      v.index != expected.index &&
      v.index != replacement.index
    @ssa.AtomicWait(_, _, addr, expected, timeout, _) =>
      v.index == addr.index &&
      v.index != expected.index &&
      v.index != timeout.index
    @ssa.AtomicNotify(_, addr, count, _) =>
      v.index == addr.index && v.index != count.index
    @ssa.MemoryInit(_, _, dst, src, len) =>
      (v.index == dst.index || v.index == src.index) && v.index != len.index
    @ssa.MemoryCopy(_, _, dst, src, len) =>
      (v.index == dst.index || v.index == src.index) && v.index != len.index
    @ssa.MemoryFill(_, dst, val, len) =>
      v.index == dst.index && v.index != val.index && v.index != len.index
    @ssa.Bin(@ssa.I32Add, a, b, _) => {
      let a = ctx.resolve(a)
      let b = ctx.resolve(b)
      let vv = ctx.resolve(v)
      (vv.index == a.index && alias_const_bits(ctx, ranges, b) is Some(_)) ||
      (vv.index == b.index && alias_const_bits(ctx, ranges, a) is Some(_))
    }
    @ssa.Bin(@ssa.I32Sub, a, b, _) => {
      let a = ctx.resolve(a)
      let b = ctx.resolve(b)
      let vv = ctx.resolve(v)
      vv.index == a.index && alias_const_bits(ctx, ranges, b) is Some(_)
    }
    @ssa.GlobalSet(g, @ssa.I32, val) =>
      sroa_is_sp_update_value(ctx, ranges, frame, g, val)
    @ssa.LocalGet(_, _)
    | @ssa.LocalSet(_, _)
    | @ssa.LocalTee(_, _, _)
    | @ssa.Drop(_)
    | @ssa.Cmp(_, _, _, _) => true
    _ => false
  }
}

///|
fn sroa_term_escapes(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  base_map : Map[Int32, Int32],
  term : @ssa.Terminator,
) -> Bool {
  let values : Array[@ssa.ValueId] = []
  match term {
    @ssa.Yield(args) | @ssa.Return(args) =>
      for v in args {
        values.push(v)
      }
    @ssa.Br(_, args) =>
      for v in args {
        values.push(v)
      }
    @ssa.BrTable(index, _, args) => {
      values.push(index)
      for v in args {
        values.push(v)
      }
    }
    @ssa.Throw(_, _, args) =>
      for v in args {
        values.push(v)
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
  for v in values {
    if sroa_origin(ctx, ranges, base_map, v) is Some(_) {
      return true
    }
  }
  false
}

///|
fn sroa_region_escapes(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  frame : SroaFrame,
  region : @ssa.Region,
) -> Bool {
  for op in region.ops {
    for v in op_inputs(op.kind) {
      if sroa_origin(ctx, ranges, frame.base_map, v) is Some(_) &&
        !sroa_use_allowed(ctx, ranges, frame, op.kind, v) {
        return true
      }
    }
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        if sroa_region_escapes(ctx, ranges, frame, child) {
          return true
        }
      @ssa.If(_, _, then_region, else_region, _) => {
        if sroa_region_escapes(ctx, ranges, frame, then_region) {
          return true
        }
        if sroa_region_escapes(ctx, ranges, frame, else_region) {
          return true
        }
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        if sroa_region_escapes(ctx, ranges, frame, body) {
          return true
        }
        for c in catches {
          if sroa_region_escapes(ctx, ranges, frame, c.region) {
            return true
          }
        }
      }
      _ => ()
    }
  }
  sroa_term_escapes(ctx, ranges, frame.base_map, region.term)
}

///|
/// フレーム基底アクセスなら (正規化基底, AliasKey) を返す。
fn sroa_frame_key(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  frame : SroaFrame,
  addr : @ssa.ValueId,
  memarg_offset : Int32,
  width : Int32,
) -> (Int32, AliasKey)? {
  let k = alias_normalize(ctx, ranges, addr, memarg_offset, width)
  match frame.base_map.get(k.base) {
    Some(c) => Some((c, { ..k, base: c, }))
    None => None
  }
}

///|
fn sroa_conflicted(conflicts : Array[SroaSlotKey], key : SroaSlotKey) -> Bool {
  for c in conflicts {
    if sroa_key_eq(c, key) {
      return true
    }
  }
  false
}

///|
fn sroa_conflict_add(conflicts : Array[SroaSlotKey], key : SroaSlotKey) -> Unit {
  if !sroa_conflicted(conflicts, key) {
    conflicts.push(key)
  }
}

///|
fn sroa_find_slot(slots : Array[SroaSlotState], key : SroaSlotKey) -> Int32 {
  let mut i = 0
  while i < slots.length() {
    if sroa_key_eq(slots[i].key, key) {
      return i
    }
    i = i + 1
  }
  -1
}

///|
/// 区間内のアクセス列をスロット状態へ集約し、SROA を適用する。
/// 削除は `ctx.removed`、load 置換は `pending_subs` に記録する。
fn sroa_finalize_segment(
  ctx : RuleCtx,
  entries : Array[SroaSegEntry],
  pending_subs : Array[(@ssa.ValueId, @ssa.ValueId)],
) -> Unit {
  if entries.length() == 0 {
    return
  }
  let slots : Array[SroaSlotState] = []
  for e in entries {
    let idx = sroa_find_slot(slots, e.key)
    let pos = if idx >= 0 {
      idx
    } else {
      slots.push({
        key: e.key,
        store_total: 0,
        first_safe: false,
        eligible: false,
        store_seen: 0,
        known: false,
        value: { index: 0, },
        pending_pos: -1,
        deleted: 0,
        load_subs: [],
      })
      slots.length() - 1
    }
    if e.is_store {
      let s = slots[pos]
      s.store_total = s.store_total + 1
      if s.store_total == 1 {
        s.first_safe = e.first_safe
      }
      slots[pos] = s
    }
  }
  let mut i = 0
  while i < slots.length() {
    let s = slots[i]
    s.eligible = (s.store_total >= 2 && s.first_safe) || s.store_total >= 3
    if !s.eligible {
      if s.store_total < 2 {
        ctx.reject_with("stack-sroa", "insufficient-updates")
      } else if s.store_total == 2 && !s.first_safe {
        ctx.reject_with("stack-sroa", "first-store-unproven")
      }
    }
    slots[i] = s
    i = i + 1
  }
  for e in entries {
    let idx = sroa_find_slot(slots, e.key)
    if idx < 0 {
      continue
    }
    let s = slots[idx]
    if !s.eligible {
      // 非昇格スロットへのアクセスは pending 削除の観測/trap 点になり得る。
      let mut j = 0
      while j < slots.length() {
        let t = slots[j]
        t.pending_pos = -1
        slots[j] = t
        j = j + 1
      }
      continue
    }
    if !e.is_store {
      if s.known {
        s.load_subs.push((e.value, s.value))
      } else {
        // 最初の store より前の load。初期メモリ内容を読み、ゼロにしない。
        let mut j = 0
        while j < slots.length() {
          let t = slots[j]
          t.pending_pos = -1
          slots[j] = t
          j = j + 1
        }
        ctx.reject_with("stack-sroa", "load-before-store")
      }
    } else {
      s.store_seen = s.store_seen + 1
      let ord = s.store_seen
      s.known = true
      s.value = e.value
      if ord == 1 {
        if s.first_safe {
          s.pending_pos = e.pos
        } else {
          s.pending_pos = -1
        }
      } else if ord < s.store_total {
        if s.pending_pos >= 0 {
          ctx.removed[s.pending_pos] = true
          ctx.apply()
          s.deleted = s.deleted + 1
        }
        s.pending_pos = e.pos
      } else {
        if s.pending_pos >= 0 {
          ctx.removed[s.pending_pos] = true
          ctx.apply()
          s.deleted = s.deleted + 1
        }
        s.pending_pos = -1
      }
    }
    slots[idx] = s
  }
  // 削除が起きたスロットだけ load 置換を採用する。
  let mut k = 0
  while k < slots.length() {
    let s = slots[k]
    if s.deleted > 0 {
      for pair in s.load_subs {
        pending_subs.push(pair)
      }
    }
    k = k + 1
  }
}

///|
/// 現在の単一基底セグメントを確定し、次のセグメントへ移る。
fn sroa_seg_finalize(
  ctx : RuleCtx,
  seg : SroaSegment,
  pending_subs : Array[(@ssa.ValueId, @ssa.ValueId)],
) -> Unit {
  sroa_finalize_segment(ctx, seg.entries, pending_subs)
  seg.entries.clear()
  seg.base = -1
}

///|
fn sroa_region(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  frame : SroaFrame,
  region : @ssa.Region,
  pending_subs : Array[(@ssa.ValueId, @ssa.ValueId)],
) -> Unit {
  // フル幅フレームアクセスの候補を集め、部分重複・幅違いを検出する。
  let keys : Array[SroaSlotKey] = []
  for op in region.ops {
    if op.pos < 0 {
      continue
    }
    match op.kind {
      @ssa.Load(kind, memarg, addr, _) => {
        let g = sroa_load_group(kind)
        if g != 0 {
          match
            sroa_frame_key(
              ctx,
              ranges,
              frame,
              addr,
              memarg.offset,
              kind.width(),
            ) {
            Some((c, k)) =>
              keys.push({
                base: c,
                disp: k.disp,
                width: kind.width(),
                group: g,
              })
            None => ()
          }
        }
      }
      @ssa.Store(kind, memarg, addr, _) => {
        let g = sroa_store_group(kind)
        if g != 0 {
          match
            sroa_frame_key(
              ctx,
              ranges,
              frame,
              addr,
              memarg.offset,
              kind.width(),
            ) {
            Some((c, k)) =>
              keys.push({
                base: c,
                disp: k.disp,
                width: kind.width(),
                group: g,
              })
            None => ()
          }
        }
      }
      _ => ()
    }
  }
  if keys.length() > 256 {
    ctx.reject_with("stack-sroa", "candidate-limit")
    sroa_recurse_children(ctx, ranges, info, frame, region, pending_subs)
    return
  }
  let conflicts : Array[SroaSlotKey] = []
  let mut i = 0
  while i < keys.length() {
    let mut j = i + 1
    while j < keys.length() {
      let a = keys[i]
      let b = keys[j]
      if !sroa_key_eq(a, b) && sroa_keys_overlap(a, b) {
        sroa_conflict_add(conflicts, a)
        sroa_conflict_add(conflicts, b)
      }
      j = j + 1
    }
    i = i + 1
  }
  let guards : Array[AliasGuard] = []
  let seg : SroaSegment = { entries: [], base: -1, }
  for op in region.ops {
    if op.pos < 0 {
      continue
    }
    if phase10_op_transparent(op.kind) {
      continue
    }
    match op.kind {
      @ssa.Load(kind, memarg, addr, out) => {
        let g = sroa_load_group(kind)
        match
          sroa_frame_key(ctx, ranges, frame, addr, memarg.offset, kind.width()) {
          Some((c, akey)) => {
            alias_mem_add_guard(guards, akey)
            if g == 0 {
              ctx.reject_with("stack-sroa", "partial-width")
              sroa_seg_finalize(ctx, seg, pending_subs)
            } else {
              // 異なる基底は同一実アドレスになり得る（MayAlias）ため、
              // 単一基底セグメントに限定し、基底が変わったら境界とする。
              if seg.base != -1 && seg.base != c {
                ctx.reject_with("stack-sroa", "different-base")
                sroa_seg_finalize(ctx, seg, pending_subs)
              }
              let key : SroaSlotKey = {
                base: c,
                disp: akey.disp,
                width: kind.width(),
                group: g,
              }
              if sroa_conflicted(conflicts, key) {
                ctx.reject_with("stack-sroa", "overlap-conflict")
                sroa_seg_finalize(ctx, seg, pending_subs)
              } else {
                if seg.entries.length() == 0 {
                  seg.base = c
                }
                seg.entries.push({
                  pos: op.pos,
                  is_store: false,
                  key,
                  value: out,
                  first_safe: false,
                })
              }
            }
          }
          None => {
            ctx.reject_with("stack-sroa", "unknown-access")
            sroa_seg_finalize(ctx, seg, pending_subs)
          }
        }
      }
      @ssa.Store(kind, memarg, addr, val) => {
        let g = sroa_store_group(kind)
        match
          sroa_frame_key(ctx, ranges, frame, addr, memarg.offset, kind.width()) {
          Some((c, akey)) => {
            let safe = alias_access_safe(
              ranges,
              info,
              addr,
              memarg.offset,
              kind.width(),
              akey,
              guards,
            )
            alias_mem_add_guard(guards, akey)
            if g == 0 {
              ctx.reject_with("stack-sroa", "partial-width")
              sroa_seg_finalize(ctx, seg, pending_subs)
            } else {
              if seg.base != -1 && seg.base != c {
                ctx.reject_with("stack-sroa", "different-base")
                sroa_seg_finalize(ctx, seg, pending_subs)
              }
              let key : SroaSlotKey = {
                base: c,
                disp: akey.disp,
                width: kind.width(),
                group: g,
              }
              if sroa_conflicted(conflicts, key) {
                ctx.reject_with("stack-sroa", "overlap-conflict")
                sroa_seg_finalize(ctx, seg, pending_subs)
              } else {
                if seg.entries.length() == 0 {
                  seg.base = c
                }
                seg.entries.push({
                  pos: op.pos,
                  is_store: true,
                  key,
                  value: ctx.resolve(val),
                  first_safe: safe,
                })
              }
            }
          }
          None => {
            ctx.reject_with("stack-sroa", "unknown-access")
            sroa_seg_finalize(ctx, seg, pending_subs)
          }
        }
      }
      @ssa.LoadLane(kind, memarg, _, addr, _, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        match
          sroa_frame_key(ctx, ranges, frame, addr, memarg.offset, kind.width()) {
          Some(_) => ctx.reject_with("stack-sroa", "partial-width")
          None => ctx.reject_with("stack-sroa", "unknown-access")
        }
      }
      @ssa.StoreLane(kind, memarg, _, addr, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        match
          sroa_frame_key(ctx, ranges, frame, addr, memarg.offset, kind.width()) {
          Some(_) => ctx.reject_with("stack-sroa", "partial-width")
          None => ctx.reject_with("stack-sroa", "unknown-access")
        }
      }
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "control")
        sroa_region(ctx, ranges, info, frame, child, pending_subs)
      }
      @ssa.If(_, _, then_region, else_region, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "control")
        sroa_region(ctx, ranges, info, frame, then_region, pending_subs)
        sroa_region(ctx, ranges, info, frame, else_region, pending_subs)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "control")
        sroa_region(ctx, ranges, info, frame, body, pending_subs)
        for c in catches {
          sroa_region(ctx, ranges, info, frame, c.region, pending_subs)
        }
      }
      @ssa.BrIf(_, _, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "control")
      }
      @ssa.Call(_, _, _, _, _, _, _)
      | @ssa.CallIndirect(_, _, _, _, _, _, _, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "call")
      }
      @ssa.AtomicLoad(_, _, _, _)
      | @ssa.AtomicStore(_, _, _, _)
      | @ssa.AtomicRmw(_, _, _, _, _, _)
      | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
      | @ssa.AtomicWait(_, _, _, _, _, _)
      | @ssa.AtomicNotify(_, _, _, _)
      | @ssa.AtomicFence => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "atomic")
      }
      @ssa.MemorySize(_, _)
      | @ssa.MemoryGrow(_, _, _)
      | @ssa.MemoryInit(_, _, _, _, _)
      | @ssa.DataDrop(_)
      | @ssa.MemoryCopy(_, _, _, _, _)
      | @ssa.MemoryFill(_, _, _, _) => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        ctx.reject_with("stack-sroa", "memory-barrier")
      }
      kind => {
        sroa_seg_finalize(ctx, seg, pending_subs)
        // trap し得る純粋演算（div/rem/trunc 等）やその他の effect。
        ignore(kind)
        ctx.reject_with("stack-sroa", "trap-or-effect")
      }
    }
  }
  sroa_seg_finalize(ctx, seg, pending_subs)
}

///|
fn sroa_recurse_children(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  frame : SroaFrame,
  region : @ssa.Region,
  pending_subs : Array[(@ssa.ValueId, @ssa.ValueId)],
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        sroa_region(ctx, ranges, info, frame, child, pending_subs)
      @ssa.If(_, _, then_region, else_region, _) => {
        sroa_region(ctx, ranges, info, frame, then_region, pending_subs)
        sroa_region(ctx, ranges, info, frame, else_region, pending_subs)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        sroa_region(ctx, ranges, info, frame, body, pending_subs)
        for c in catches {
          sroa_region(ctx, ranges, info, frame, c.region, pending_subs)
        }
      }
      _ => ()
    }
  }
}

///|
fn stack_sroa_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  if config.mem_shared {
    let rejected : Array[(String, Int32)] = [("stack-sroa:shared-memory", 1)]
    return { func: f, applied: 0, rejected, }
  }
  let ctx = RuleCtx::new(f)
  let ranges = analyze_ranges(f)
  let info = mem_plan_info_of(config)
  let frame = sroa_discover_frame(ctx, ranges, f)
  if !frame.has_frame {
    let rejected : Array[(String, Int32)] = [("stack-sroa:no-frame-base", 1)]
    return { func: f, applied: 0, rejected, }
  }
  if sroa_region_escapes(ctx, ranges, frame, f.body) {
    let rejected : Array[(String, Int32)] = [("stack-sroa:base-escapes", 1)]
    return { func: f, applied: 0, rejected, }
  }
  let pending_subs : Array[(@ssa.ValueId, @ssa.ValueId)] = []
  sroa_region(ctx, ranges, info, frame, f.body, pending_subs)
  for pair in pending_subs {
    ctx.substitute(pair.0, pair.1)
    ctx.apply()
  }
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}
