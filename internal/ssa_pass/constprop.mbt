///|
/// Phase 9: 定数伝播・定数折り畳みパス（独立 ON/OFF）。
///
/// 契約（`docs/ssa/design.md` §10、§12.29）:
/// - 対象は **i32/i64 の純粋整数演算**（`int_fold.mbt` の折り畳み）と `select` だけ。
///   - `Bin`（add/sub/mul/and/or/xor/shl/shr_s/shr_u/rotl/rotr/div/rem）:
///     両オペランドが定数なら、trap しない限り `Const` に差し替える。
///   - `Un`（clz/ctz/popcnt/eqz/wrap/extend8_s/16_s/32_s/extend_i32_s/u）:
///     オペランドが定数なら `Const` に差し替える。
///   - `Cmp`（整数比較）: 両オペランドが定数なら結果 0/1 の `Const` にする。
///   - `Select`: cond が定数なら選ばれた枝の既存値へ置換する（cond ≠ 0 なら a、
///     cond = 0 なら b）。cond が非定数でも a と b が同一 SSA 値なら a へ置換し、
///     a と b が同じ定数値なら `Const` に差し替える。
/// - 適用条件（すべて）:
///   1. 演算のオペランドが「定数として定義されている」こと。定数は `Const` のほか、
///      `LocalTee` の出力（入力と同値）を辿って解決する。**値レベル解析は使わない**
///      （範囲解析 OFF でも同じ結果になる）。
///   2. 差し替えは既存の出力 ValueId と `Op.pos` を保つ（`Const(lit, out)`）。
///      置換は `select` の出力を既存値へ向けるだけで、新しい Op/ValueId を作らない。
///   3. trap し得る div/rem は「trap しないと値レベルで確認できる」場合だけ折り畳む。
///      `b == 0`、`div_s(MIN, -1)` は折り畳まず元の op と trap を残す
///      （`constprop:trap-preserved`）。`rem_s(MIN, -1) = 0` は trap しないので折り畳む。
/// - 不適用（適用禁止例）:
///   - f32/f64（NaN payload・丸め・符号付きゼロ・`snan` の自由）: 折り畳まない
///     （`constprop:unsupported-op`）。`nan` 効果を持つ演算は一律対象外。
///   - v128/SIMD・参照型・浮動小数点変換（trunc/reinterpret）: 対象外。
///   - 片方だけ定数・両方非定数: `constprop:operand-not-constant`。
///   - `select` の cond が非定数で両枝が異なる: `constprop:cond-not-constant`。
/// - 独立動作: 折り畳みで未使用になった定数・演算は **このパスでは削除しない**
///   （未使用の除去は独立 DCE パスの担当）。したがって OFF の IR は完全に不変で、
///   ON は差し替え・置換の分だけ変化する。
/// - 正当性: `internal/lemmas/p9` の値レベル補題と `internal/lemmas/p5` の整数モデル。
///   折り畳み結果は `int_fold.mbt` が実行時ヘルパ（`@rt.*`）と同じ式で計算する。
///   整数演算は決定的で、オペランドは SSA 値として既に評価済みのため、
///   定数同士の畳み込みは評価順序・単一評価を変えない。trap は保存する。

///|
fn RuleCtx::const_lit_of(
  self : RuleCtx,
  v : @ssa.ValueId,
  depth : Int32,
) -> @ssa.ConstLit? {
  if depth > 16 {
    return None
  }
  let resolved = self.resolve(v)
  match self.def_kind(resolved) {
    Some(@ssa.Const(lit, _)) => Some(lit)
    // local.tee の出力は入力値と同一（状態更新自体は削除しない）。
    Some(@ssa.LocalTee(_, src, _)) => self.const_lit_of(src, depth + 1)
    _ => None
  }
}

///|
/// 定数伝播パスの 1 関数分の適用。
fn constprop_pass(f : @ssa.Func) -> RuleOutcome {
  let ctx = RuleCtx::new(f)
  constprop_region(ctx, f.body)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  // 置換された select の入力は seed されるが、ここでは remove_dead を呼ばない
  // （未使用除去は独立 DCE パスの責務）。
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}

///|
fn constprop_region(ctx : RuleCtx, root_region : @ssa.Region) -> Unit {
  let stack : Array[(@ssa.Region, Int32)] = [(root_region, 0)]
  while stack.length() > 0 {
    let top = stack.length() - 1
    let (region, idx) = stack[top]
    if idx >= region.ops.length() {
      let _ = stack.pop()
      continue
    }
    stack[top] = (region, idx + 1)
    let op = region.ops[idx]
    if op.pos < 0 {
      continue
    }
    constprop_op(ctx, op)
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => stack.push((child, 0))
      @ssa.If(_, _, then_region, else_region, _) => {
        stack.push((else_region, 0))
        stack.push((then_region, 0))
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          stack.push((catches[i].region, 0))
        }
        stack.push((body, 0))
      }
      _ => ()
    }
  }
}

///|
fn constprop_op(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Bin(binop, lhs, rhs, out) => {
      if !binop_is_int(binop) {
        ctx.reject_with("constprop", "unsupported-op")
        return
      }
      let lhs = ctx.resolve(lhs)
      let rhs = ctx.resolve(rhs)
      match (ctx.const_lit_of(lhs, 0), ctx.const_lit_of(rhs, 0)) {
        (Some(a), Some(b)) =>
          match fold_bin_const(binop, a, b) {
            Folded(lit) => {
              ctx.set_kind(out, op.pos, @ssa.Const(lit, out))
              ctx.apply()
            }
            Traps => ctx.reject_with("constprop", "trap-preserved")
            Unsupported => ctx.reject_with("constprop", "unsupported-op")
          }
        _ => ctx.reject_with("constprop", "operand-not-constant")
      }
    }
    @ssa.Un(unop, input, out) => {
      if !unop_is_int(unop) {
        ctx.reject_with("constprop", "unsupported-op")
        return
      }
      let input = ctx.resolve(input)
      match ctx.const_lit_of(input, 0) {
        Some(a) =>
          match fold_un_const(unop, a) {
            Folded(lit) => {
              ctx.set_kind(out, op.pos, @ssa.Const(lit, out))
              ctx.apply()
            }
            Traps => ctx.reject_with("constprop", "trap-preserved")
            Unsupported => ctx.reject_with("constprop", "unsupported-op")
          }
        None => ctx.reject_with("constprop", "operand-not-constant")
      }
    }
    @ssa.Cmp(cmpop, lhs, rhs, out) => {
      if !cmpop_is_int(cmpop) {
        ctx.reject_with("constprop", "unsupported-op")
        return
      }
      let lhs = ctx.resolve(lhs)
      let rhs = ctx.resolve(rhs)
      match (ctx.const_lit_of(lhs, 0), ctx.const_lit_of(rhs, 0)) {
        (Some(a), Some(b)) =>
          match fold_cmp_const(cmpop, a, b) {
            Folded(lit) => {
              ctx.set_kind(out, op.pos, @ssa.Const(lit, out))
              ctx.apply()
            }
            Traps => ctx.reject_with("constprop", "trap-preserved")
            Unsupported => ctx.reject_with("constprop", "unsupported-op")
          }
        _ => ctx.reject_with("constprop", "operand-not-constant")
      }
    }
    @ssa.Select(cond, a, b, out) => {
      let cond = ctx.resolve(cond)
      let a = ctx.resolve(a)
      let b = ctx.resolve(b)
      match ctx.const_lit_of(cond, 0) {
        Some(@ssa.I32(c)) => {
          let chosen = if c != 0 { a } else { b }
          ctx.substitute(out, chosen)
          ctx.apply()
        }
        Some(_) =>
          // select の cond は Verifier が i32 を要求する。非 i32 は防御的に不適用。
          ctx.reject_with("constprop", "unsupported-op")
        None =>
          if a.index == b.index {
            // select(_, x, x) = x（両枝が同じ SSA 値）。
            ctx.substitute(out, a)
            ctx.apply()
          } else {
            match (ctx.const_lit_of(a, 0), ctx.const_lit_of(b, 0)) {
              (Some(la), Some(lb)) =>
                if la == lb {
                  // 両枝が同じ定数値なら cond に関係なくその値。
                  ctx.set_kind(out, op.pos, @ssa.Const(la, out))
                  ctx.apply()
                } else {
                  ctx.reject_with("constprop", "cond-not-constant")
                }
              _ => ctx.reject_with("constprop", "cond-not-constant")
            }
          }
      }
    }
    // Phase 8 atomic: constprop の対象外（trap/sync を保存し折り畳まない）。
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _)
    | @ssa.AtomicFence => ctx.reject_with("constprop", "unsupported-op")
    _ => ()
  }
}
