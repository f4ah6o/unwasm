///|
/// Phase 10: 冗長ストア除去パス（P10-4）。
///
/// 契約:
/// - 同じ Region 内の直線的な実行順で、Store A の直後に（透過演算だけを挟んで）
///   Store B が来て、B が A の全書き込みバイトを上書きする（同じアドレス SSA 値・
///   同じ u32 オフセット・`width(B) >= width(A)`）なら A を削除する。
/// - 次のいずれかに当たる場合は削除しない:
///   - **trap 保存**: A または B が trap し得る場合。OOB で trap すると書き込み
///     は行われないため、A を消すと trap 後のメモリ内容が変わる。A・B とも
///     非 trap と証明できた場合だけ削除する。証明は (1) `RangeAnalysis` の
///     `ValueFact` とモジュール初期メモリ下限による BCE（`mem_bce_provable`）、
///     または (2) 同じ Region で先行する Load/LoadLane が同じアドレス・
///     オフセットで幅 >= 対象幅のガードアクセスになっていること（その load が
///     成功して到達したならメモリは縮小せず、同じ mem_addr も trap しない）。
///     ガードは Load/LoadLane のみ（このパスは load を削除しない）。
///   - **観測・effect**: 間に Load/LoadLane（読み取り）、`may_trap`・
///     `writes_memory`・`calls`・`host_reentry`・`sync`・`control` を持つ演算
///     （store/grow/bulk/call/call_indirect/atomic/table/trap 演算/制御）が
///     入る場合。`phase10_op_transparent` が true の純粋演算・local 状態・
///     global get/set・非 trap 参照/SIMD 演算だけを跨いで pending を保持する。
///   - **store 境界の別名解析**: trap しないと証明できた新しい store は、
///     pending のうち (a) 同じベース・同じ offset・`width(new) >= width(p)` で
///     完全に上書きされるものを削除し、(b) `phase10_mem_disjoint` で
///     非エイリアスと証明できたもの（同じベース SSA 値/同じ i32 定数アドレス、
///     両オフセット非負で `addr + offset + width <= 0x7FFFFFF0` の no-wrap、
///     バイト区間非交差）は pending のまま保持し、(c) それ以外（重なるが
///     完全上書きでない・別名の可能性がある）は `store-elim:barrier` で flush
///     する。trap し得る新しい store は従来どおり全 pending を
///     `store-elim:trap-preserved` で flush する（trap 時の書き込みを守る）。
///   - ガード（先行 Load/LoadLane）は store では無効化しない。メモリは縮小
///     しないため、一度成功した load の範囲はその後の store でも trap しない。
///   - StoreLane は部分書き込みで trap し得るため対象外（`store-elim:lane-unsupported`）。
///     また、後続の読み書きの別名の可能性があるため pending を無効化する。
/// - store は出力を持たないため、削除は `RuleCtx.removed`（pos 指定）で行い、
///   `Op.pos`・ValueId・値型・他の op の順序は不変。
/// - 不適用理由: `store-elim:trap-preserved`（非 trap 証明なし）、
///   `store-elim:observed`（load に観測された）、`store-elim:barrier`
///   （その他の effect / 別名書き込み / 制御）、
///   `store-elim:not-overwritten`（後続の上書きなし）、
///   `store-elim:lane-unsupported`（lane store）。

///|
priv struct StoreElimPending {
  pos : Int32
  addr : @ssa.ValueId
  offset : Int32
  width : Int32
}

///|
priv struct StoreElimGuard {
  addr : @ssa.ValueId
  offset : Int32
  width : Int32
}

///|
fn store_elim_flush(
  ctx : RuleCtx,
  pending : Array[StoreElimPending],
  reason : String,
) -> Unit {
  for _ in pending {
    ctx.reject_with("store-elim", reason)
  }
  pending.clear()
}

///|
/// ストアが trap しないと証明できるか。
fn store_elim_trap_safe(
  ranges : RangeAnalysis,
  info : MemPlanInfo,
  addr : @ssa.ValueId,
  offset : Int32,
  width : Int32,
  guards : Array[StoreElimGuard],
) -> Bool {
  match ranges.get(addr) {
    Some(fact) => if mem_bce_provable(fact, offset, width, info) { return true }
    None => ()
  }
  for g in guards {
    if g.offset == offset &&
      g.width >= width &&
      phase10_addr_equal(ranges, g.addr, addr) {
      return true
    }
  }
  false
}

///|
fn store_elim_region(
  ctx : RuleCtx,
  root_region : @ssa.Region,
  ranges : RangeAnalysis,
  info : MemPlanInfo,
) -> Unit {
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    let pending : Array[StoreElimPending] = []
    let guards : Array[StoreElimGuard] = []
    for op in region.ops {
      if op.pos < 0 {
        continue
      }
      match op.kind {
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => {
          store_elim_flush(ctx, pending, "barrier")
          stack.push(child)
        }
        @ssa.If(_, _, then_region, else_region, _) => {
          store_elim_flush(ctx, pending, "barrier")
          stack.push(else_region)
          stack.push(then_region)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          store_elim_flush(ctx, pending, "barrier")
          for i = catches.length() - 1; i >= 0; i = i - 1 {
            stack.push(catches[i].region)
          }
          stack.push(body)
        }
        @ssa.Store(kind, memarg, addr, _) => {
          let width = kind.width()
          let safe = store_elim_trap_safe(
            ranges,
            info,
            addr,
            memarg.offset,
            width,
            guards,
          )
          if !safe {
            // 上書き側が trap し得る場合、trap 時に pending の書き込みが
            // 観測されるため pending も消せない。
            store_elim_flush(ctx, pending, "trap-preserved")
            ctx.reject_with("store-elim", "trap-preserved")
          } else {
            // trap しない store だけが pending を削除・維持できる。
            // - 完全上書き: 削除（新しい store が trap しないので旧 store も
            //   trap せず、書き込みは新しい store に置き換わる）。
            // - 非エイリアス: pending のまま保持。
            // - それ以外: 重なる/別名の可能性があるため barrier で flush。
            let kept : Array[StoreElimPending] = []
            for p in pending {
              if p.offset == memarg.offset &&
                phase10_addr_equal(ranges, p.addr, addr) &&
                width >= p.width {
                ctx.removed[p.pos] = true
                ctx.apply()
              } else if phase10_mem_disjoint(
                  ranges,
                  p.addr,
                  p.offset,
                  p.width,
                  addr,
                  memarg.offset,
                  width,
                ) {
                kept.push(p)
              } else {
                ctx.reject_with("store-elim", "barrier")
              }
            }
            pending.clear()
            for p in kept {
              pending.push(p)
            }
            pending.push({ pos: op.pos, addr, offset: memarg.offset, width, })
          }
        }
        @ssa.Load(kind, memarg, addr, _) => {
          store_elim_flush(ctx, pending, "observed")
          guards.push({ addr, offset: memarg.offset, width: kind.width(), })
        }
        @ssa.LoadLane(kind, memarg, _, addr, _, _) => {
          store_elim_flush(ctx, pending, "observed")
          guards.push({ addr, offset: memarg.offset, width: kind.width(), })
        }
        @ssa.StoreLane(_, _, _, _, _) => {
          store_elim_flush(ctx, pending, "barrier")
          ctx.reject_with("store-elim", "lane-unsupported")
        }
        kind =>
          if !phase10_op_transparent(kind) {
            store_elim_flush(ctx, pending, "barrier")
          }
      }
    }
    store_elim_flush(ctx, pending, "not-overwritten")
  }
}

///|
/// 事前計算済みの `RangeAnalysis` を使う内部入口（`simplify` のキャッシュ用）。
fn store_elim_pass_with_ranges(
  f : @ssa.Func,
  config : PassConfig,
  ranges : RangeAnalysis,
) -> RuleOutcome {
  let ctx = RuleCtx::new(f)
  let info = mem_plan_info_of(config)
  store_elim_region(ctx, f.body, ranges, info)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}
