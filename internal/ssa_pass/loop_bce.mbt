///|
/// Phase 19 Agent C: 構造化 SSI 範囲事実と軽量 SCEV によるループ BCE
/// （実験的・既定 OFF）。
///
/// 位置づけ:
/// - 解析・計画のみの独立パス。SSA IR は変更しない（`simplify` の
///   `loop-bce` は適用件数・拒否理由の観測のみ）。lower は
///   `plan_loop_bce` の `LoopBceEntry` を使い、対象ループを
///   「入口ガード付きの unchecked 版」と「従来の checked 版」の 2 版に
///   versioning する（`lower_codegen.mbt` の `lower_loop`）。
/// - 対象は、単一 backedge を持つ内側ループで、先頭に
///   `br_if exit (i >=s/u bound)` または `br_if exit (bound <=s/u i)` の
///   前判定ガードがあり、誘導変数 `i` がループ入口値 `start`（非負）から
///   正の 2 乗ステップで単調増加し、backedge で `i + step` を渡すもの。
///   本体は直線（分岐・call・grow・atomic・EH なし）に限る。
/// - 各メモリアクセス `addr(i)` を `base + (i << k) + c`（base はループ
///   不変、c は定数）のアフィン形に認識し、最終反復値
///   `last = start + floor((bound - 1 - start) / step) * step` における
///   実効アドレスがメモリ内に収まることを入口ガードで動的に確認する。
///   ガードが成立したときだけ unchecked 版を実行し、不成立なら元の checked
///   版をそのまま実行する（事前 trap なし・先行 store 後の trap 順序保存）。
/// - 既存の `bce`（`plan_memory`）が静的に unchecked と証明したアクセスは
///   二重にガードせず対象から外す。ループ内の全メモリアクセスが
///   「静的に証明済み」または「この入口ガードで被覆」される場合だけ
///   versioning する。
///
/// 健全性（要点）:
/// - `start >= 0` を範囲解析で確認する。前判定ガードの継続経路で
///   `i <s bound`（または `i <u bound`）が成立し、`i` は `start` から
///   `step` ずつ単調増加するため、本体で実行される `i` はすべて
///   `start <= i <= last` に収まる。最終更新の wrap は
///   `bound <= MAX - step + 1` または「start と bound がともに step の倍数」
///   で排除する（wrap し得る場合は `loop-bce:bound-wrap-risk` で拒否）。
/// - ガードは 32bit 演算のみで、`last * 2^k`・`+ base`・`+ (c + offset)` の
///   各段でオーバーフロー検査（`<= 0xFFFFFFFF - x`）を行ってから
///   `<= mem.byte_len - width` を確認する。全項が非負なので、途中の wrap が
///   あれば必ずオーバーフロー検査で落ちる。
/// - ループ内に call / memory.grow が無いので実行中の `byte_len` は不変。
///   共有メモリは他スレッドの grow があり得るため対象外。
/// - 効果のない範囲事実は `loop_range.mbt` の `ScopedFacts` で、ガードの
///   継続経路（条件が偽）に限って作る。兄弟・合流・次反復へは漏らさない。

///|
/// ループ入口ガードで被覆する 1 アクセス分のアフィン情報。
pub(all) struct LoopBceAccess {
  pos : Int32
  /// ループ不変のベース値（None は 0）。
  base : Int32?
  /// `i << scale_shift` のシフト量（scale = 2^scale_shift）。
  scale_shift : Int32
  /// 定数項 `c + memarg.offset`（u32 に収まることを確認済み）。
  const_add : UInt64
  width : Int32
}

///|
/// versioning 対象ループ 1 個分の入口ガード情報。
pub(all) struct LoopBceEntry {
  loop_pos : Int32
  /// ループ入口値（外側で定義済み）。定数なら `start_const` を使う。
  start : Int32?
  start_const : Int32?
  /// 上限値（外側で定義済み）。定数なら `bound_const` を使う。
  bound : Int32?
  bound_const : Int32?
  step : Int32
  /// true: 継続条件 `i <s bound`、false: `i <u bound`。
  signed_guard : Bool
  accesses : Array[LoopBceAccess]
}

///|
/// 関数全体の loop-bce 計画。キーは Loop op の `pos`。
pub(all) struct LoopBcePlan {
  entries : Map[Int32, LoopBceEntry]
  /// fast 版で unchecked/AddrDirect にしてよいアクセスの op.pos。
  covered : Map[Int32, Bool]
  /// 入口ガードが参照する外側の値（lower の liveness で needed にする）。
  guard_values : Array[Int32]
  applied : Int32
  loops : Int32
  rejected : Array[(String, Int32)]
}

///|
pub fn LoopBcePlan::empty() -> LoopBcePlan {
  {
    entries: Map([]),
    covered: Map([]),
    guard_values: [],
    applied: 0,
    loops: 0,
    rejected: [],
  }
}

///|
/// `pos` のアクセスが loop-bce の fast 版で unchecked にされるか。
pub fn LoopBcePlan::is_fast_access(self : LoopBcePlan, pos : Int32) -> Bool {
  match self.covered.get(pos) {
    Some(true) => true
    _ => false
  }
}

///|
pub fn LoopBcePlan::get(self : LoopBcePlan, pos : Int32) -> LoopBceEntry? {
  self.entries.get(pos)
}

///|
/// loop-bce 計画の入力（メモリ情報）。
pub(all) struct LoopBceInfo {
  has_memory : Bool
  mem_shared : Bool
}

///|
priv struct LbcCtx {
  f : @ssa.Func
  ranges : RangeAnalysis
  info : LoopBceInfo
  base : MemoryPlan
  entries : Map[Int32, LoopBceEntry]
  mut applied : Int32
  mut loops : Int32
  rejected : Map[String, Int32]
}

///|
fn lbc_reject(ctx : LbcCtx, key : String) -> Unit {
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
/// `OpKind` が定義する値 ID（出力）を列挙する。`LocalGet` は既存値の
/// 別名なので含めない。
fn lbc_op_outputs(kind : @ssa.OpKind) -> Array[Int32] {
  let out : Array[Int32] = []
  match kind {
    @ssa.Const(_, v)
    | @ssa.Bin(_, _, _, v)
    | @ssa.Un(_, _, v)
    | @ssa.Cmp(_, _, _, v)
    | @ssa.LocalTee(_, _, v)
    | @ssa.Select(_, _, _, v)
    | @ssa.GlobalGet(_, _, v)
    | @ssa.ExtractLane(_, _, _, v)
    | @ssa.ReplaceLane(_, _, _, _, v)
    | @ssa.Splat(_, _, v)
    | @ssa.Bitmask(_, _, v)
    | @ssa.AllTrue(_, _, v)
    | @ssa.AnyTrue(_, v)
    | @ssa.V128Bitselect(_, _, _, v)
    | @ssa.I8x16Shuffle(_, _, _, v)
    | @ssa.V128Shift(_, _, _, _, v)
    | @ssa.V128Cmp(_, _, _, v)
    | @ssa.V128Narrow(_, _, _, v)
    | @ssa.V128Extend(_, _, v)
    | @ssa.V128ExtMul(_, _, _, v)
    | @ssa.V128ExtAddPairwise(_, _, v)
    | @ssa.V128Dot(_, _, v)
    | @ssa.F32x4Splat(_, v)
    | @ssa.F64x2Splat(_, v)
    | @ssa.F32x4ExtractLane(_, _, v)
    | @ssa.F64x2ExtractLane(_, _, v)
    | @ssa.F32x4ReplaceLane(_, _, _, v)
    | @ssa.F64x2ReplaceLane(_, _, _, v)
    | @ssa.F32x4Un(_, _, v)
    | @ssa.F64x2Un(_, _, v)
    | @ssa.F32x4Bin(_, _, _, v)
    | @ssa.F64x2Bin(_, _, _, v)
    | @ssa.F32x4Cmp(_, _, _, v)
    | @ssa.F64x2Cmp(_, _, _, v)
    | @ssa.V128Convert(_, _, v)
    | @ssa.Load(_, _, _, v)
    | @ssa.LoadLane(_, _, _, _, _, v)
    | @ssa.AtomicLoad(_, _, _, v)
    | @ssa.AtomicRmw(_, _, _, _, _, v)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, v)
    | @ssa.AtomicWait(_, _, _, _, _, v)
    | @ssa.AtomicNotify(_, _, _, v)
    | @ssa.MemorySize(_, v)
    | @ssa.MemoryGrow(_, _, v)
    | @ssa.RefIsNull(_, v)
    | @ssa.RefFunc(_, v)
    | @ssa.TableGet(_, _, _, v)
    | @ssa.TableSize(_, v)
    | @ssa.TableGrow(_, _, _, _, v) => out.push(v.index)
    @ssa.Call(_, _, _, _, _, _, results)
    | @ssa.CallIndirect(_, _, _, _, _, _, _, results) =>
      for r in results {
        out.push(r.index)
      }
    @ssa.Block(_, _, outs)
    | @ssa.Loop(_, _, outs)
    | @ssa.If(_, _, _, _, outs)
    | @ssa.LegacyTry(_, _, _, _, outs) =>
      for r in outs {
        out.push(r.index)
      }
    _ => ()
  }
  out
}

///|
fn lbc_resolve_outer(
  outer_bind : Map[Int32, @ssa.ValueId],
  v : @ssa.ValueId,
) -> @ssa.ValueId {
  let mut cur = v
  for _i = 0; _i < 64; _i = _i + 1 {
    match outer_bind.get(cur.index) {
      Some(next) => cur = next
      None => return cur
    }
  }
  cur
}

///|
fn lbc_extend_bind(
  outer_bind : Map[Int32, @ssa.ValueId],
  param_values : Array[@ssa.ValueId],
  entry_args : Array[@ssa.ValueId],
) -> Map[Int32, @ssa.ValueId] {
  let next : Map[Int32, @ssa.ValueId] = Map([])
  outer_bind.each(fn(k, v) { next[k] = v })
  for i, pv in param_values {
    if i < entry_args.length() {
      next[pv.index] = entry_args[i]
    }
  }
  next
}

///|
priv struct LbcAffine {
  base : Int32?
  shift : Int32
  c : UInt64
}

///|
fn lbc_affine_add(a : LbcAffine, b : LbcAffine) -> LbcAffine? {
  if a.shift > 0 && b.shift > 0 {
    return None
  }
  let base = match (a.base, b.base) {
    (None, x) => x
    (x, None) => x
    (Some(x), Some(y)) => if x == y { Some(x) } else { return None }
  }
  let shift = if a.shift > 0 { a.shift } else { b.shift }
  let c = a.c + b.c
  if c > 0xFFFFFFFFUL {
    return None
  }
  Some({ base, shift, c, })
}

///|
fn lbc_const_i32(f : @ssa.Func, v : @ssa.ValueId) -> Int32? {
  match lr_find_def(f, v.index) {
    Some(op) =>
      match op.kind {
        @ssa.Const(@ssa.I32(k), _) => Some(k)
        _ => None
      }
    None => None
  }
}

///|
/// 値 `v` を誘導変数 `phi` のアフィン式として評価する。
fn lbc_affine(
  f : @ssa.Func,
  v : @ssa.ValueId,
  phi : @ssa.ValueId,
  inner : Map[Int32, @ssa.Op],
  inv_entry : Map[Int32, Int32],
  loop_params : Map[Int32, Bool],
  depth : Int32,
) -> LbcAffine? {
  if depth > 24 {
    return None
  }
  if v.index == phi.index {
    return Some({ base: None, shift: 0, c: 0UL, })
  }
  match inner.get(v.index) {
    None =>
      // ループ内で定義されていない値。不変ループ引数なら入口の外側値へ
      // 写せる。それ以外のループ引数（反復ごとに変わる値）を base にすると
      // 入口ガードから参照できない（未定義値）ので、非アフィンとして拒否する。
      match inv_entry.get(v.index) {
        Some(entry) => Some({ base: Some(entry), shift: 0, c: 0UL, })
        None =>
          match loop_params.get(v.index) {
            Some(true) => None
            _ => Some({ base: Some(v.index), shift: 0, c: 0UL, })
          }
      }
    Some(op) =>
      match op.kind {
        @ssa.Const(@ssa.I32(k), _) =>
          Some({ base: None, shift: 0, c: k.reinterpret_as_uint().to_uint64(), })
        @ssa.Bin(@ssa.I32Add, a, b, _) =>
          match
            lbc_affine(f, a, phi, inner, inv_entry, loop_params, depth + 1) {
            Some(xa) =>
              match
                lbc_affine(f, b, phi, inner, inv_entry, loop_params, depth + 1) {
                Some(xb) => lbc_affine_add(xa, xb)
                None => None
              }
            None => None
          }
        @ssa.Bin(@ssa.I32Sub, a, b, _) =>
          match
            lbc_affine(f, a, phi, inner, inv_entry, loop_params, depth + 1) {
            Some(xa) =>
              match lbc_const_i32(f, b) {
                Some(k) =>
                  if k < 0 {
                    None
                  } else if xa.c >= k.reinterpret_as_uint().to_uint64() {
                    Some({
                      base: xa.base,
                      shift: xa.shift,
                      c: xa.c - k.reinterpret_as_uint().to_uint64(),
                    })
                  } else {
                    None
                  }
                None => None
              }
            None => None
          }
        @ssa.Bin(@ssa.I32Shl, a, b, _) =>
          match
            lbc_affine(f, a, phi, inner, inv_entry, loop_params, depth + 1) {
            Some(xa) =>
              match lbc_const_i32(f, b) {
                Some(k) =>
                  if k < 0 || k > 31 || xa.base is Some(_) {
                    None
                  } else {
                    let c = xa.c << k
                    if c > 0xFFFFFFFFUL || xa.shift + k > 31 {
                      None
                    } else {
                      Some({ base: None, shift: xa.shift + k, c, })
                    }
                  }
                None => None
              }
            None => None
          }
        @ssa.Bin(@ssa.I32Mul, a, b, _) =>
          match lbc_const_i32(f, a) {
            Some(k) =>
              lbc_affine_mul_const(
                f, b, k, phi, inner, inv_entry, loop_params, depth,
              )
            None =>
              match lbc_const_i32(f, b) {
                Some(k) =>
                  lbc_affine_mul_const(
                    f, a, k, phi, inner, inv_entry, loop_params, depth,
                  )
                None => None
              }
          }
        @ssa.LocalTee(_, value, _) =>
          lbc_affine(f, value, phi, inner, inv_entry, loop_params, depth + 1)
        _ => None
      }
  }
}

///|
fn lbc_affine_mul_const(
  f : @ssa.Func,
  v : @ssa.ValueId,
  k : Int32,
  phi : @ssa.ValueId,
  inner : Map[Int32, @ssa.Op],
  inv_entry : Map[Int32, Int32],
  loop_params : Map[Int32, Bool],
  depth : Int32,
) -> LbcAffine? {
  if k < 0 {
    return None
  }
  match lbc_affine(f, v, phi, inner, inv_entry, loop_params, depth + 1) {
    Some(xa) =>
      if xa.base is Some(_) {
        None
      } else if k == 0 {
        Some({ base: None, shift: 0, c: 0UL, })
      } else if (k & (k - 1)) != 0 {
        // 2 乗でない定数倍はシフト表現できない。
        None
      } else {
        let mut sh = 0
        let mut t = k
        while t > 1 {
          t = t >> 1
          sh = sh + 1
        }
        let c = xa.c * k.reinterpret_as_uint().to_uint64()
        if c > 0xFFFFFFFFUL || xa.shift + sh > 31 {
          None
        } else {
          Some({ base: None, shift: xa.shift + sh, c, })
        }
      }
    None => None
  }
}

///|
fn lbc_analyze_loop(
  ctx : LbcCtx,
  loop_pos : Int32,
  entry_args : Array[@ssa.ValueId],
  child : @ssa.Region,
  outer_bind : Map[Int32, @ssa.ValueId],
) -> Unit {
  let f = ctx.f
  if ctx.info.mem_shared {
    lbc_reject(ctx, "loop-bce:shared-memory")
    return
  }
  let lbl = match child.label {
    Some(l) => l
    None => {
      lbc_reject(ctx, "loop-bce:unlabeled-loop")
      return
    }
  }
  let back_args = match child.term {
    @ssa.Br(target, args) =>
      if target.index == lbl.index &&
        args.length() == child.param_values.length() {
        args
      } else {
        lbc_reject(ctx, "loop-bce:not-single-backedge")
        return
      }
    _ => {
      lbc_reject(ctx, "loop-bce:not-single-backedge")
      return
    }
  }
  // ループ内で定義される値の集合（LocalGet は別名なので除く）。
  let inner : Map[Int32, @ssa.Op] = Map([])
  for op in child.ops {
    for idx in lbc_op_outputs(op.kind) {
      inner[idx] = op
    }
  }
  let loop_params : Map[Int32, Bool] = Map([])
  for pv in child.param_values {
    loop_params[pv.index] = true
  }
  // 不変ループ引数（backedge が同じ値を渡す）→ 入口値。
  let inv_entry : Map[Int32, Int32] = Map([])
  for j, pv in child.param_values {
    let back = lr_resolve_alias(f, back_args[j])
    if back.index == pv.index {
      // ガード・アドレス式は外側の値として参照するため、外側の領域引数も
      // 入口値まで辿っておく（lower で未使用の領域引数が省略されるため）。
      let outer = lbc_resolve_outer(outer_bind, entry_args[j])
      inv_entry[pv.index] = outer.index
    }
  }
  // 先頭の前判定ガードを探す。
  let mut guard_idx = -1
  let mut guard_cond = @ssa.ValueId::{ index: 0, }
  let mut guard_target_is_loop = false
  for i, op in child.ops {
    match op.kind {
      @ssa.BrIf(cond, target, _) => {
        guard_idx = i
        guard_cond = cond
        guard_target_is_loop = match target {
          @ssa.Label(l) => l.index == lbl.index
          @ssa.Function => false
        }
        break
      }
      @ssa.LocalGet(_, _) | @ssa.Const(_, _) | @ssa.Cmp(_, _, _, _) => ()
      @ssa.Bin(bop, _, _, _) =>
        if bop.may_trap() {
          lbc_reject(ctx, "loop-bce:guard-not-at-top")
          return
        }
      @ssa.Un(uop, _, _) =>
        if uop.may_trap() {
          lbc_reject(ctx, "loop-bce:guard-not-at-top")
          return
        }
      _ => {
        lbc_reject(ctx, "loop-bce:guard-not-at-top")
        return
      }
    }
  }
  if guard_idx < 0 {
    lbc_reject(ctx, "loop-bce:no-top-guard")
    return
  }
  if guard_target_is_loop {
    lbc_reject(ctx, "loop-bce:guard-not-exit")
    return
  }
  // ガード条件の比較を分解する。
  let cond = lr_resolve_alias(f, guard_cond)
  let (cmp_op, cmp_a, cmp_b) = match lr_find_def(f, cond.index) {
    Some(op) =>
      match op.kind {
        @ssa.Cmp(cop, a, b, _) => (cop, a, b)
        _ => {
          lbc_reject(ctx, "loop-bce:unsupported-guard")
          return
        }
      }
    None => {
      lbc_reject(ctx, "loop-bce:unsupported-guard")
      return
    }
  }
  let (phi_raw, bound_raw, signed_guard) = match cmp_op {
    @ssa.I32GeS => (cmp_a, cmp_b, true)
    @ssa.I32GeU => (cmp_a, cmp_b, false)
    @ssa.I32LeS => (cmp_b, cmp_a, true)
    @ssa.I32LeU => (cmp_b, cmp_a, false)
    _ => {
      lbc_reject(ctx, "loop-bce:unsupported-guard")
      return
    }
  }
  let phi = lr_resolve_alias(f, phi_raw)
  let bound_operand = lr_resolve_alias(f, bound_raw)
  // phi がループ引数で、backedge が phi + 正の 2 乗定数であること。
  let mut phi_j = -1
  for j, pv in child.param_values {
    if pv.index == phi.index {
      phi_j = j
    }
  }
  if phi_j < 0 {
    lbc_reject(ctx, "loop-bce:unsupported-guard")
    return
  }
  let update = lr_resolve_alias(f, back_args[phi_j])
  let step = match lr_find_def(f, update.index) {
    Some(op) =>
      match op.kind {
        @ssa.Bin(@ssa.I32Add, a, b, _) => {
          let ra = lr_resolve_alias(f, a)
          let rb = lr_resolve_alias(f, b)
          if ra.index == phi.index {
            match lbc_const_i32(f, rb) {
              Some(k) => k
              None => {
                lbc_reject(ctx, "loop-bce:unsupported-induction")
                return
              }
            }
          } else if rb.index == phi.index {
            match lbc_const_i32(f, ra) {
              Some(k) => k
              None => {
                lbc_reject(ctx, "loop-bce:unsupported-induction")
                return
              }
            }
          } else {
            lbc_reject(ctx, "loop-bce:unsupported-induction")
            return
          }
        }
        _ => {
          lbc_reject(ctx, "loop-bce:unsupported-induction")
          return
        }
      }
    None => {
      lbc_reject(ctx, "loop-bce:unsupported-induction")
      return
    }
  }
  if step <= 0 || (step & (step - 1)) != 0 {
    lbc_reject(ctx, "loop-bce:unsupported-step")
    return
  }
  // 上限値はループ不変（外側の値・不変ループ引数・ループ先頭の定数のみ）。
  let mut bound_outer : Int32? = None
  let mut bound_const : Int32? = None
  let mut bound_fact_val : @ssa.ValueId? = None
  if inner.get(bound_operand.index) is Some(bop) {
    match bop.kind {
      @ssa.Const(@ssa.I32(k), _) => {
        bound_const = Some(k)
        bound_fact_val = Some(bound_operand)
      }
      _ => {
        lbc_reject(ctx, "loop-bce:non-invariant-bound")
        return
      }
    }
  } else {
    match inv_entry.get(bound_operand.index) {
      Some(entry) => {
        let outer = lbc_resolve_outer(outer_bind, @ssa.ValueId::{
          index: entry,
        })
        bound_outer = Some(outer.index)
        bound_fact_val = Some(outer)
        match lbc_const_i32(f, outer) {
          Some(k) => bound_const = Some(k)
          None => ()
        }
      }
      None => {
        let outer = lbc_resolve_outer(outer_bind, bound_operand)
        bound_outer = Some(outer.index)
        bound_fact_val = Some(outer)
        match lbc_const_i32(f, outer) {
          Some(k) => bound_const = Some(k)
          None => ()
        }
      }
    }
  }
  let bound_fv = match bound_fact_val {
    Some(v) => v
    None => {
      lbc_reject(ctx, "loop-bce:non-invariant-bound")
      return
    }
  }
  let bfact = ctx.ranges.fact_or_top(f, bound_fv)
  if bfact.ty != @ssa.I32 {
    lbc_reject(ctx, "loop-bce:non-invariant-bound")
    return
  }
  // 開始値は非負であること。
  let start_outer = lbc_resolve_outer(outer_bind, entry_args[phi_j])
  let sfact = ctx.ranges.fact_or_top(f, start_outer)
  if sfact.ty != @ssa.I32 || sfact.smin < 0L {
    lbc_reject(ctx, "loop-bce:start-not-nonnegative")
    return
  }
  let start_const = lbc_const_i32(f, start_outer)
  match start_const {
    Some(k) =>
      if k < 0 {
        lbc_reject(ctx, "loop-bce:start-not-nonnegative")
        return
      }
    None => ()
  }
  // スコープ付き事実: 不変ループ引数に外側の事実を上書きし、ガードの
  // 継続経路（条件が偽）でだけ成立する事実を作る。
  let mut scoped = ScopedFacts::from_ranges(ctx.ranges)
  for pv in child.param_values {
    match inv_entry.get(pv.index) {
      Some(entry) => {
        let outer = lbc_resolve_outer(outer_bind, @ssa.ValueId::{
          index: entry,
        })
        scoped = scoped.with_fact(pv, ctx.ranges.fact_or_top(f, outer))
      }
      None => ()
    }
  }
  let cont = scoped.refine_br_if_continue(f, guard_cond)
  // 継続経路の上限関係 `phi <(s/u) bound` が導出されたことを確認する。
  let mut has_rel = false
  for rel in cont.upper_relations() {
    if rel.lhs == phi.index &&
      rel.rhs == bound_operand.index &&
      rel.signed == signed_guard &&
      rel.strict {
      has_rel = true
    }
  }
  if !has_rel {
    lbc_reject(ctx, "loop-bce:no-guard-relation")
    return
  }
  // 最終更新の wrap 排除。
  let align_mask = step.to_int64() - 1L
  let start_aligned = match start_const {
    Some(k) => (k & (step - 1)) == 0
    None => (sfact.known_zero & align_mask) == align_mask
  }
  let bound_aligned = (bfact.known_zero & align_mask) == align_mask
  let aligned = start_aligned && bound_aligned
  let wrap_safe = if signed_guard {
    bfact.smax <= 2147483647L - step.to_int64() + 1L || aligned
  } else {
    bfact.umax <= 0xFFFFFFFFUL - step.to_uint64() + 1UL || aligned
  }
  if !wrap_safe {
    lbc_reject(ctx, "loop-bce:bound-wrap-risk")
    return
  }
  // 本体（ガードより後）を走査し、メモリアクセスを被覆する。
  let accesses : Array[LoopBceAccess] = []
  let mut total_accesses = 0
  for i, op in child.ops {
    if i <= guard_idx {
      continue
    }
    let width_opt : Int32? = match op.kind {
      @ssa.Block(_, _, _)
      | @ssa.Loop(_, _, _)
      | @ssa.If(_, _, _, _, _)
      | @ssa.LegacyTry(_, _, _, _, _)
      | @ssa.BrIf(_, _, _) => {
        lbc_reject(ctx, "loop-bce:complex-control")
        return
      }
      @ssa.Call(_, _, _, _, _, _, _)
      | @ssa.CallIndirect(_, _, _, _, _, _, _, _)
      | @ssa.MemoryGrow(_, _, _) => {
        lbc_reject(ctx, "loop-bce:call-or-grow")
        return
      }
      @ssa.AtomicLoad(_, _, _, _)
      | @ssa.AtomicStore(_, _, _, _)
      | @ssa.AtomicRmw(_, _, _, _, _, _)
      | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
      | @ssa.AtomicWait(_, _, _, _, _, _)
      | @ssa.AtomicNotify(_, _, _, _) => {
        lbc_reject(ctx, "loop-bce:atomic")
        return
      }
      @ssa.Load(kind, _, _, _) => Some(kind.width())
      @ssa.Store(kind, _, _, _) => Some(kind.width())
      @ssa.LoadLane(kind, _, _, _, _, _) => Some(kind.width())
      @ssa.StoreLane(kind, _, _, _, _) => Some(kind.width())
      _ => None
    }
    match width_opt {
      Some(width) => {
        total_accesses = total_accesses + 1
        let (memarg, addr) = match op.kind {
          @ssa.Load(_, ma, a, _) => (ma, a)
          @ssa.Store(_, ma, a, _) => (ma, a)
          @ssa.LoadLane(_, ma, _, a, _, _) => (ma, a)
          @ssa.StoreLane(_, ma, _, a, _) => (ma, a)
          _ => abort("loop-bce: unreachable memory op")
        }
        // 既存 BCE が静的に unchecked と証明済みなら二重ガードしない。
        let already = match ctx.base.decisions.get(op.pos) {
          Some(d) => d.unchecked
          None => false
        }
        if already {
          continue
        }
        if memarg.offset < 0 {
          // u32 の上位ビットが立つ memarg.offset は AddrDirect の即値加算に
          // 向かないため、初版では対象外（負の即値で wrap を招かない）。
          lbc_reject(ctx, "loop-bce:offset-overflow")
          return
        }
        match lbc_affine(f, addr, phi, inner, inv_entry, loop_params, 0) {
          Some(aff) => {
            let off_u = memarg.offset.reinterpret_as_uint().to_uint64()
            let total = aff.c + off_u
            if total > 0xFFFFFFFFUL {
              lbc_reject(ctx, "loop-bce:offset-overflow")
              return
            }
            accesses.push({
              pos: op.pos,
              base: aff.base,
              scale_shift: aff.shift,
              const_add: total,
              width,
            })
          }
          None => {
            lbc_reject(ctx, "loop-bce:non-affine-access")
            return
          }
        }
      }
      None => ()
    }
  }
  if total_accesses == 0 {
    lbc_reject(ctx, "loop-bce:no-memory-access")
    return
  }
  if accesses.length() == 0 {
    lbc_reject(ctx, "loop-bce:already-unchecked")
    return
  }
  let start_v : Int32? = match start_const {
    Some(_) => None
    None => Some(start_outer.index)
  }
  let bound_v : Int32? = match bound_const {
    Some(_) => None
    None => bound_outer
  }
  let entry : LoopBceEntry = {
    loop_pos,
    start: start_v,
    start_const,
    bound: bound_v,
    bound_const,
    step,
    signed_guard,
    accesses,
  }
  ctx.entries[loop_pos] = entry
  ctx.applied = ctx.applied + accesses.length()
  ctx.loops = ctx.loops + 1
}

///|
fn lbc_walk_region(
  ctx : LbcCtx,
  region : @ssa.Region,
  outer_bind : Map[Int32, @ssa.ValueId],
) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Loop(entry_args, child, _) => {
        lbc_analyze_loop(ctx, op.pos, entry_args, child, outer_bind)
        // 外側ループの param は反復ごとに変わるので、内側ループの
        // 入口値解決では外側の Block/If 引数だけを辿る（Loop param は
        // そのまま「外側ループ内で定義済みの値」として扱う）。
        lbc_walk_region(ctx, child, outer_bind)
      }
      @ssa.Block(entry_args, child, _) => {
        let next = lbc_extend_bind(outer_bind, child.param_values, entry_args)
        lbc_walk_region(ctx, child, next)
      }
      @ssa.If(_, entry_args, then_r, else_r, _) => {
        let next_t = lbc_extend_bind(
          outer_bind,
          then_r.param_values,
          entry_args,
        )
        let next_e = lbc_extend_bind(
          outer_bind,
          else_r.param_values,
          entry_args,
        )
        lbc_walk_region(ctx, then_r, next_t)
        lbc_walk_region(ctx, else_r, next_e)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        lbc_walk_region(ctx, body, outer_bind)
        for c in catches {
          lbc_walk_region(ctx, c.region, outer_bind)
        }
      }
      _ => ()
    }
  }
}

///|
/// ループ BCE の計画を求める（独立・解析のみ）。`base` は既存の
/// `plan_memory` の結果で、静的に unchecked 済みのアクセスを二重に
/// ガードしないために使う。
pub fn plan_loop_bce(
  f : @ssa.Func,
  info : LoopBceInfo,
  base : MemoryPlan,
) -> LoopBcePlan {
  if !info.has_memory {
    return LoopBcePlan::empty()
  }
  let ctx : LbcCtx = {
    f,
    ranges: analyze_ranges(f),
    info,
    base,
    entries: Map([]),
    applied: 0,
    loops: 0,
    rejected: Map([]),
  }
  lbc_walk_region(ctx, f.body, Map([]))
  let covered : Map[Int32, Bool] = Map([])
  let guard_values : Array[Int32] = []
  ctx.entries.each(fn(_pos, entry) {
    match entry.start {
      Some(id) => guard_values.push(id)
      None => ()
    }
    match entry.bound {
      Some(id) => guard_values.push(id)
      None => ()
    }
    for acc in entry.accesses {
      covered[acc.pos] = true
      match acc.base {
        Some(id) => guard_values.push(id)
        None => ()
      }
    }
  })
  {
    entries: ctx.entries,
    covered,
    guard_values,
    applied: ctx.applied,
    loops: ctx.loops,
    rejected: rejected_list(ctx.rejected),
  }
}

///|
/// `simplify` の `loop-bce` 規則: 解析・計画のみで IR は不変。
fn loop_bce_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  if !config.enable_loop_bce || !config.has_memory {
    return { func: f, applied: 0, rejected: [], }
  }
  let base = if config.enable_bce {
    plan_memory(f, mem_plan_info_of(config))
  } else {
    { decisions: Map([]), addr_applied: 0, bce_applied: 0, rejected: [], }
  }
  let plan = plan_loop_bce(
    f,
    { has_memory: config.has_memory, mem_shared: config.mem_shared, },
    base,
  )
  { func: f, applied: plan.applied, rejected: plan.rejected, }
}
