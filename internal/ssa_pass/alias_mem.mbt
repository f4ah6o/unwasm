///|
/// Phase 19 Agent B: Base+Offset 別名解析に基づくメモリ最適化（実験的・既定 OFF）。
///
/// 契約:
/// - メモリアクセスを (memory 0, 正規化基底 SSA 値, 定数変位, 幅) へ正規化する。
///   `i32.add/sub` の定数連鎖は i32 の mod 2^32 加算として畳み込み、memarg.offset
///   は実効アドレス加算（u32 を非 wrap の加算として足す）として別に扱う。端点は
///   Int64 で計算する。正規化された変位は [0, 2^32) の u32 ビット列で保持し、
///   2 アクセスの差は signed32((b - a) mod 2^32) で比較する。これは非 trap な
///   アクセス（実効アドレス < 2^31）に対して実際のバイト間隔の差と一致する。
/// - 同一基底で半開区間 [disp, disp + width) が非交差と証明できる場合だけ
///   NoAlias とする。異なる SSA 値（別基底）は、定数基底へ正規化できる場合を除き
///   MayAlias とする（別 SSA 値だから非別名、とはしない）。部分重複・幅違い・
///   部分幅 store は安全側に倒す。
/// - store→load 転送: 直近の重なる記録が Store で、区間が一致し幅・ビット表現が
///   一致する（i32/i64/f32/f64/v128 のフル幅）なら Load を Store の値へ置換。
///   非交差な別 store を跨いでも、より新しい重なる store が無ければ転送する。
/// - load→load 転送: 直近の重なる記録が同じ LoadKind・同じ区間の Load なら置換。
/// - store 上書き除去: pending の Store A が、後続の Store B に全バイトを
///   上書きされ（B の区間が A を包含）、A・B とも非 trap と証明できる場合だけ A を
///   削除する。A の非 trap 証明は BCE（範囲解析 + 初期メモリ下限）または同じ Region
///   の先行アクセス（Load/Store）によるガード。B が trap し得る場合は A が trap 時に
///   観測されるため削除しない。A と B の間に A のバイトを観測し得る Load（転送で
///   消えなかったもの）や trap し得る演算があれば削除しない。非交差な store/load は
///   pending を壊さない。
/// - call / host 再入 / grow / bulk / atomic / sync / 不明な制御合流 / lane / trap
///   し得る演算は障壁。共有メモリ（config.mem_shared）ではパス全体を拒否する。
/// - 候補数上限（記録・pending 各 128）を超えたら記録を破棄して
///   `alias-mem:candidate-limit` / `alias-mem:store-candidate-limit` を計上し、
///   二乗化を防ぐ。
/// - 出力を持たない Store の削除は `RuleCtx.removed`、Load は `substitute` で行い、
///   `Op.pos`・ValueId・値型・順序は不変。

///|
/// 正規化済みメモリアクセス。`base == -1` は定数基底（`disp` が実効アドレスの
/// 下位 32bit ビット列そのもの）を表す。
priv struct AliasKey {
  base : Int32
  disp : Int64
  width : Int32
}

///|
fn alias_u32_bits(x : Int32) -> Int64 {
  x.reinterpret_as_uint().to_uint64().reinterpret_as_int64()
}

///|
fn alias_mod32(x : Int64) -> Int64 {
  x & 0xFFFFFFFFL
}

///|
/// 32bit 差分の符号付き代表（[-2^31, 2^31)）。
fn alias_signed32(x : Int64) -> Int64 {
  let d = alias_mod32(x)
  if d >= 0x80000000L {
    d - 0x100000000L
  } else {
    d
  }
}

///|
/// `v` が i32 定数と分かる場合の u32 ビット列。範囲解析の事実を優先し、
/// 事実が無い場合は Const 定義を直接見る（置換で範囲事実が古い場合の保険）。
fn alias_const_bits(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  v : @ssa.ValueId,
) -> Int64? {
  match ranges.get(v) {
    Some(f) =>
      if f.ty == @ssa.I32 {
        match f.constant {
          Some(c) => Some(alias_mod32(c))
          None => alias_const_bits_from_def(ctx, v)
        }
      } else {
        None
      }
    None => alias_const_bits_from_def(ctx, v)
  }
}

///|
fn alias_const_bits_from_def(ctx : RuleCtx, v : @ssa.ValueId) -> Int64? {
  match ctx.def_kind(v) {
    Some(@ssa.Const(@ssa.I32(c), _)) => Some(alias_u32_bits(c))
    _ => None
  }
}

///|
/// i32 の符号付き定数値（[-2^31, 2^31)）。
fn alias_const_signed(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  v : @ssa.ValueId,
) -> Int64? {
  match alias_const_bits(ctx, ranges, v) {
    Some(bits) => Some(alias_signed32(bits))
    None => None
  }
}

///|
/// アドレス値を (基底, 変位, 幅) へ正規化する。
///
/// `i32.add/sub` の定数連鎖は mod 2^32 で畳み込む。途中の wrap は最終的な
/// 実効アドレスに mod 2^32 としてのみ影響し、非 trap なアクセス（実効アドレス
/// < 2^31）では `alias_signed32` による差分比較が実際の差と一致するため、
/// 途中 wrap があっても非交差判定は健全である。memarg.offset は i32.add の
/// wrap と区別し、実効アドレス加算として最後に加える（u32 を Int64 で加算）。
fn alias_normalize(
  ctx : RuleCtx,
  ranges : RangeAnalysis,
  addr : @ssa.ValueId,
  memarg_offset : Int32,
  width : Int32,
) -> AliasKey {
  let mut cur = ctx.resolve(addr)
  let mut acc = 0L
  let mut depth = 0
  let mut done = false
  let offset_bits = alias_u32_bits(memarg_offset)
  while !done && depth < 16 {
    match alias_const_bits(ctx, ranges, cur) {
      Some(c) => {
        let disp = alias_mod32(acc + c + offset_bits)
        return { base: -1, disp, width, }
      }
      None => ()
    }
    let peeled : (@ssa.ValueId, Int64)? = match ctx.def_kind(cur) {
      Some(@ssa.LocalTee(_, src, _)) => Some((ctx.resolve(src), 0L))
      Some(@ssa.Bin(@ssa.I32Add, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        match alias_const_signed(ctx, ranges, b) {
          Some(c) => Some((a, c))
          None =>
            match alias_const_signed(ctx, ranges, a) {
              Some(c) => Some((b, c))
              None => None
            }
        }
      }
      Some(@ssa.Bin(@ssa.I32Sub, a, b, _)) => {
        let a = ctx.resolve(a)
        let b = ctx.resolve(b)
        match alias_const_signed(ctx, ranges, b) {
          Some(c) => Some((a, -c))
          None => None
        }
      }
      _ => None
    }
    match peeled {
      Some((next, delta)) => {
        acc = alias_mod32(acc + delta)
        cur = next
        depth = depth + 1
      }
      None => done = true
    }
  }
  let disp = alias_mod32(acc + offset_bits)
  { base: cur.index, disp, width, }
}

///|
/// 2 つの正規化アクセスの変位差 `b - a`（符号付き 32bit 代表）。
fn alias_disp_diff(a : AliasKey, b : AliasKey) -> Int64 {
  alias_signed32(b.disp - a.disp)
}

///|
/// 同一基底で半開区間が非交差と証明できるか。
fn alias_proven_disjoint(a : AliasKey, b : AliasKey) -> Bool {
  if a.base != b.base {
    return false
  }
  let diff = alias_disp_diff(a, b)
  diff >= a.width.to_int64() || diff <= -b.width.to_int64()
}

///|
/// 同一基底で `outer` が `inner` の全バイトを含むか。
fn alias_proven_contains(outer : AliasKey, inner : AliasKey) -> Bool {
  if outer.base != inner.base {
    return false
  }
  let diff = alias_disp_diff(outer, inner)
  diff >= 0L && diff + inner.width.to_int64() <= outer.width.to_int64()
}

///|
/// 同一基底・同一開始・同一幅か。
fn alias_same_interval(a : AliasKey, b : AliasKey) -> Bool {
  a.base == b.base && a.width == b.width && alias_disp_diff(a, b) == 0L
}

///|
/// 別名の可能性があるか（同一基底で非交差と証明できなければ true）。
fn alias_may_overlap(a : AliasKey, b : AliasKey) -> Bool {
  !alias_proven_disjoint(a, b)
}

///|
/// ガードアクセス `guard` が `target` の全バイトを含むか（同じ基底のみ）。
fn alias_guard_covers(gkey : AliasKey, target : AliasKey) -> Bool {
  alias_proven_contains(gkey, target)
}

///|
/// フル幅 store（ビット列をそのまま保持するもの）。
fn alias_store_full(kind : @ssa.StoreKind) -> Bool {
  match kind {
    @ssa.I32Store
    | @ssa.I64Store
    | @ssa.F32Store
    | @ssa.F64Store
    | @ssa.V128Store => true
    _ => false
  }
}

///|
priv enum AliasRecordKind {
  RecStore(@ssa.StoreKind, @ssa.ValueId)
  RecLoad(@ssa.LoadKind, @ssa.ValueId)
  RecBlocker
}

///|
priv struct AliasRecord {
  key : AliasKey
  kind : AliasRecordKind
}

///|
priv struct AliasPending {
  pos : Int32
  key : AliasKey
}

///|
priv struct AliasGuard {
  key : AliasKey
}

///|
fn alias_mem_flush_pending(
  ctx : RuleCtx,
  pending : Array[AliasPending],
  reason : String,
) -> Unit {
  for _ in pending {
    ctx.reject_with("alias-mem", reason)
  }
  pending.clear()
}

///|
fn alias_mem_push_record(
  ctx : RuleCtx,
  records : Array[AliasRecord],
  rec : AliasRecord,
) -> Unit {
  if records.length() >= 128 {
    records.clear()
    ctx.reject_with("alias-mem", "candidate-limit")
  }
  records.push(rec)
}

///|
fn alias_mem_push_pending(
  ctx : RuleCtx,
  pending : Array[AliasPending],
  p : AliasPending,
) -> Unit {
  if pending.length() >= 128 {
    alias_mem_flush_pending(ctx, pending, "store-candidate-limit")
  }
  pending.push(p)
}

///|
/// アクセスが trap しないと証明できるか（BCE または先行アクセスのガード）。
fn alias_access_safe(
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  addr : @ssa.ValueId,
  memarg_offset : Int32,
  width : Int32,
  key : AliasKey,
  guards : Array[AliasGuard],
) -> Bool {
  match ranges.get(addr) {
    Some(fact) =>
      if mem_bce_provable(fact, memarg_offset, width, info) {
        return true
      }
    None => ()
  }
  for g in guards {
    if alias_guard_covers(g.key, key) {
      return true
    }
  }
  false
}

///|
fn alias_mem_add_guard(guards : Array[AliasGuard], key : AliasKey) -> Unit {
  // 同じ基底・同じ幅で既に包含するガードがあれば追加しない（候補数の抑制）。
  for g in guards {
    if alias_guard_covers(g.key, key) {
      return
    }
  }
  if guards.length() >= 128 {
    guards.clear()
  }
  guards.push({ key, })
}

///|
/// 1 Region の直線的走査。records/pending/guards は Region ごとに新規。
fn alias_mem_region(
  ctx : RuleCtx,
  region : @ssa.Region,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
) -> Unit {
  let records : Array[AliasRecord] = []
  let pending : Array[AliasPending] = []
  let guards : Array[AliasGuard] = []
  for op in region.ops {
    if op.pos < 0 {
      continue
    }
    match op.kind {
      @ssa.Load(kind, memarg, addr, out) => {
        let width = kind.width()
        let key = alias_normalize(ctx, ranges, addr, memarg.offset, width)
        let mut provider_idx = -1
        let mut i = records.length() - 1
        while i >= 0 {
          if alias_may_overlap(records[i].key, key) {
            provider_idx = i
            break
          }
          i = i - 1
        }
        let mut forwarded = false
        let mut reason = "no-prior"
        if provider_idx >= 0 {
          let rec = records[provider_idx]
          match rec.kind {
            RecStore(sk, val) =>
              if alias_same_interval(rec.key, key) &&
                load_fwd_store_compatible(sk, kind) {
                ctx.substitute(out, ctx.resolve(val))
                ctx.apply()
                forwarded = true
              } else {
                reason = "kind-mismatch"
              }
            RecLoad(lk, prev_out) =>
              if alias_same_interval(rec.key, key) && lk == kind {
                ctx.substitute(out, ctx.resolve(prev_out))
                ctx.apply()
                forwarded = true
              } else {
                reason = "kind-mismatch"
              }
            RecBlocker => reason = "kind-mismatch"
          }
        }
        let safe = if forwarded {
          true
        } else {
          alias_access_safe(
            ranges,
            info,
            addr,
            memarg.offset,
            width,
            key,
            guards,
          )
        }
        if pending.length() > 0 {
          if forwarded {
            // Load は SSA 値に置換され削除されるためメモリを観測しない。
            ()
          } else if safe {
            let mut k = 0
            while k < pending.length() {
              if alias_may_overlap(pending[k].key, key) {
                ctx.reject_with("alias-mem", "store-observed")
                ignore(pending.remove(k))
              } else {
                k = k + 1
              }
            }
          } else {
            // trap し得る load は pending の書き込みを trap 時に観測し得る。
            alias_mem_flush_pending(ctx, pending, "store-trap-preserved")
          }
        }
        if !forwarded {
          ctx.reject_with("alias-mem", reason)
          alias_mem_push_record(ctx, records, { key, kind: RecLoad(kind, out), })
        }
        // 到達した時点でこの Load は成功しているため、後続アクセスの動的ガードに
        // なる（転送で消える場合も、同区間の provider が同じ役割を果たす）。
        alias_mem_add_guard(guards, key)
      }
      @ssa.Store(kind, memarg, addr, val) => {
        let width = kind.width()
        let key = alias_normalize(ctx, ranges, addr, memarg.offset, width)
        let safe = alias_access_safe(
          ranges,
          info,
          addr,
          memarg.offset,
          width,
          key,
          guards,
        )
        if !safe {
          // 上書き側 B が trap し得る場合、trap 時に pending の書き込みが
          // 観測されるため pending は全て保持する。
          alias_mem_flush_pending(ctx, pending, "store-trap-preserved")
        } else {
          let mut k = 0
          while k < pending.length() {
            let p = pending[k]
            if alias_may_overlap(p.key, key) {
              if alias_proven_contains(key, p.key) {
                ctx.removed[p.pos] = true
                ctx.apply()
                ignore(pending.remove(k))
              } else {
                ctx.reject_with("alias-mem", "store-partial-overlap")
                ignore(pending.remove(k))
              }
            } else {
              k = k + 1
            }
          }
        }
        // この store が書き換えるバイトを含む古い記録は無効化する。
        let kept : Array[AliasRecord] = []
        for r in records {
          if !alias_may_overlap(r.key, key) {
            kept.push(r)
          }
        }
        records.clear()
        for r in kept {
          records.push(r)
        }
        if alias_store_full(kind) {
          alias_mem_push_record(ctx, records, {
            key,
            kind: RecStore(kind, ctx.resolve(val)),
          })
        } else {
          alias_mem_push_record(ctx, records, { key, kind: RecBlocker, })
        }
        // この Store は（pending で後に消える場合も含め）先行ガード/BCE に
        // 支えられた非 trap アクセスとして後続の動的ガードになる。
        alias_mem_add_guard(guards, key)
        if safe {
          alias_mem_push_pending(ctx, pending, { pos: op.pos, key, })
        }
      }
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => {
        alias_mem_flush_pending(ctx, pending, "store-barrier")
        records.clear()
        alias_mem_region(ctx, child, ranges, info)
      }
      @ssa.If(_, _, then_region, else_region, _) => {
        alias_mem_flush_pending(ctx, pending, "store-barrier")
        records.clear()
        alias_mem_region(ctx, then_region, ranges, info)
        alias_mem_region(ctx, else_region, ranges, info)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        alias_mem_flush_pending(ctx, pending, "store-barrier")
        records.clear()
        alias_mem_region(ctx, body, ranges, info)
        for c in catches {
          alias_mem_region(ctx, c.region, ranges, info)
        }
      }
      kind =>
        if !phase10_op_transparent(kind) {
          alias_mem_flush_pending(ctx, pending, "store-barrier")
          records.clear()
        }
    }
  }
  alias_mem_flush_pending(ctx, pending, "store-not-overwritten")
}

///|
fn alias_mem_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  if config.mem_shared {
    let rejected : Array[(String, Int32)] = [("alias-mem:shared-memory", 1)]
    return { func: f, applied: 0, rejected, }
  }
  let ctx = RuleCtx::new(f)
  let ranges = analyze_ranges(f)
  let info = mem_plan_info_of(config)
  alias_mem_region(ctx, f.body, ranges, info)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}
