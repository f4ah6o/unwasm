///|
/// Phase 10: ロード転送パス（P10-3）。
///
/// 契約:
/// - 同一 Region 内の直線的な実行順で、
///   1. 直前の Store が同じアドレス SSA 値・同じ u32 オフセットで、幅・ビット
///      表現が完全に一致する Load（`i32.store`→`i32.load`、`i64`、`f32`、
///      `f64`、`v128` のフル幅のみ）なら、Load の結果を Store の値へ置換して
///      Load op を削除する（store→load 転送）。
///   2. 直前の Load が同じアドレス・オフセット・同じ `LoadKind` なら、後の
///      Load 結果を前の Load 結果へ置換して削除する（load→load 転送）。
/// - 間接 effect の判定: 間に `writes_memory`（store/grow/bulk/atomic 書き込み）、
///   `calls` / `host_reentry`（直接・間接呼び出し）、`sync`（atomic/fence）、
///   `control`（block/loop/if/br_if）、trap し得る演算・読み取り（load 以外）
///   が入る場合はキャッシュを無効化する。透過とみなすのは純粋演算・local 状態
///   更新・global get/set・参照/SIMD の非 trap 演算だけ
///   （`phase10_op_transparent`）。したがって call / grow / atomic / 制御境界を
///   跨いだ転送は起きない。
/// - store 境界の別名解析: 新たな store は、キャッシュ済みの load / store の
///   うち **非エイリアスと証明できたものだけ** を残す。証明は
///   `phase10_mem_disjoint`（同じベース SSA 値または同じ i32 定数アドレス、
///   両オフセットが非負で `addr + offset + width <= 0x7FFFFFF0` の no-wrap、
///   バイト区間の非交差）による。証明できない entry は従来どおり全て無効化
///   する。同一ベースの異なるフィールド offset への store は、互いの
///   キャッシュを壊さない（構造体のフィールド store→load 転送が効く）。
/// - trap 保存: store→load では「store が成功して到達したなら同じ幅・同じ
///   実効アドレスの load は必ず境界内」であり、load→load でも前の load が
///   成功して到達したなら後の同一 load は trap しない（メモリは縮小しない）。
///   store/load の trap は元の op に残るため、削除する load の trap が
///   消えることはない。部分幅 store（store8/16/32）や幅違い・符号拡張の
///   異なる load は転送しない。
/// - `Op.pos`・ValueId・値型は不変（既存値への置換と op 削除のみ）。
/// - 不適用理由: `load-fwd:no-prior`（直前の定義なし）、
///   `load-fwd:kind-mismatch`（同一アドレスだが幅/種別不一致）。

///|
priv struct LoadFwdLoad {
  addr : @ssa.ValueId
  offset : Int32
  kind : @ssa.LoadKind
  out : @ssa.ValueId
}

///|
priv struct LoadFwdStore {
  addr : @ssa.ValueId
  offset : Int32
  kind : @ssa.StoreKind
  value : @ssa.ValueId
}

///|
/// store→load 転送でビット列が完全一致する組（フル幅のみ）。
fn load_fwd_store_compatible(
  store_kind : @ssa.StoreKind,
  load_kind : @ssa.LoadKind,
) -> Bool {
  match (store_kind, load_kind) {
    (@ssa.I32Store, @ssa.I32Load) => true
    (@ssa.I64Store, @ssa.I64Load) => true
    (@ssa.F32Store, @ssa.F32Load) => true
    (@ssa.F64Store, @ssa.F64Load) => true
    (@ssa.V128Store, @ssa.V128Load) => true
    _ => false
  }
}

///|
fn load_fwd_region(
  ctx : RuleCtx,
  root_region : @ssa.Region,
  ranges : RangeAnalysis,
) -> Unit {
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    let mut loads : Array[LoadFwdLoad] = []
    let mut stores : Array[LoadFwdStore] = []
    for op in region.ops {
      if op.pos < 0 {
        continue
      }
      match op.kind {
        @ssa.Load(kind, memarg, addr, out) => {
          let addr = ctx.resolve(addr)
          let mut forwarded = false
          let mut mismatch = false
          for s in stores {
            if s.offset == memarg.offset &&
              phase10_addr_equal(ranges, s.addr, addr) {
              if load_fwd_store_compatible(s.kind, kind) {
                ctx.substitute(out, ctx.resolve(s.value))
                ctx.apply()
                forwarded = true
              } else {
                mismatch = true
              }
            }
          }
          if !forwarded {
            for l in loads {
              if l.offset == memarg.offset &&
                phase10_addr_equal(ranges, l.addr, addr) {
                if l.kind == kind {
                  ctx.substitute(out, ctx.resolve(l.out))
                  ctx.apply()
                  forwarded = true
                } else {
                  mismatch = true
                }
              }
            }
          }
          if !forwarded {
            if mismatch {
              ctx.reject_with("load-fwd", "kind-mismatch")
            } else {
              ctx.reject_with("load-fwd", "no-prior")
            }
            loads.push({ addr, offset: memarg.offset, kind, out, })
          }
        }
        @ssa.Store(kind, memarg, addr, val) => {
          // 非エイリアスと証明できた entry だけを残し、それ以外は無効化する。
          // この store 自身は直近の書き込みとして記録する。
          let addr = ctx.resolve(addr)
          let val = ctx.resolve(val)
          let width = kind.width()
          let kept_loads : Array[LoadFwdLoad] = []
          for l in loads {
            if phase10_mem_disjoint(
                ranges,
                l.addr,
                l.offset,
                l.kind.width(),
                addr,
                memarg.offset,
                width,
              ) {
              kept_loads.push(l)
            }
          }
          let kept_stores : Array[LoadFwdStore] = []
          for st in stores {
            if phase10_mem_disjoint(
                ranges,
                st.addr,
                st.offset,
                st.kind.width(),
                addr,
                memarg.offset,
                width,
              ) {
              kept_stores.push(st)
            }
          }
          loads = kept_loads
          stores = kept_stores
          stores.push({ addr, offset: memarg.offset, kind, value: val, })
        }
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => {
          loads.clear()
          stores.clear()
          stack.push(child)
        }
        @ssa.If(_, _, then_region, else_region, _) => {
          loads.clear()
          stores.clear()
          stack.push(else_region)
          stack.push(then_region)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          loads.clear()
          stores.clear()
          for i = catches.length() - 1; i >= 0; i = i - 1 {
            stack.push(catches[i].region)
          }
          stack.push(body)
        }
        kind =>
          if !phase10_op_transparent(kind) {
            loads.clear()
            stores.clear()
          }
      }
    }
  }
}

///|
/// 事前計算済みの `RangeAnalysis` を使う内部入口（`simplify` のキャッシュ用）。
fn load_fwd_pass_with_ranges(
  f : @ssa.Func,
  ranges : RangeAnalysis,
) -> RuleOutcome {
  let ctx = RuleCtx::new(f)
  load_fwd_region(ctx, f.body, ranges)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}
