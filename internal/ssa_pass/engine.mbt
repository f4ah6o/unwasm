///|
/// Phase 5 簡約パスの内部エンジン。
///
/// 契約（`docs/ssa/design.md` §10 / `.local/coordination/phase5-plan.md` §1.1）:
/// - パスは `Func -> Func` の純粋関数。`Op.pos` は再採番しない（design §6.2-3）。
/// - 各規則は「既存 op の kind 差し替え（pos 不変）」または「純粋な値の置換」だけを行い、
///   新しい `Op` / `ValueId` を生成しない。これにより `pos` の狭義単調増加を保ったまま
///   `values` 配列（ValueId.index -> 型）も変えずに済む。
/// - 削除対象は **movable**（非 trap・副作用なし）で、かつ今回の書換えで未使用になった
///   演算だけ。trap / 副作用を持つ演算は結果が未使用でも残す（評価順序・trap 保存）。
///   `pos < 0` の合成ゼロ初期化 Const と `local_inits` 参照値は削除しない。
/// - 削除した値の `ValueId` は `values` に残る（未定義・未使用）。Verifier は使用されない
///   未定義値を違反にしないため、最終 Verifier で使用漏れだけを検査できる。

///|
/// Phase 5 の規則 ID。並びは r01..r05 の固定順（CLI・統計キーと一致）。
priv enum Rule {
  R01
  R02
  R03
  R04
  R05
}

///|
fn Rule::key(self : Rule) -> String {
  match self {
    R01 => "r01"
    R02 => "r02"
    R03 => "r03"
    R04 => "r04"
    R05 => "r05"
  }
}

///|
/// 1 規則分の走査・書換え状態。
///
/// - `defs`: 関数全体の単一出力演算（`Const`/`Bin`/`Un`/`Cmp`/`Select`/`LocalTee`）の
///   出力 ValueId -> 元の Op。`LocalGet` の out は別名であり定義ではないので含めない。
/// - `subst`: 出力値を別の既存値へ置換する写像（R02/R03(d)/R04(a)/R05）。
/// - `rewrites`: 出力値はそのままで op の kind だけ差し替える写像（R01/R03(a)(b)/R04(b)(c)）。
/// - `seeds`: 書換えで使用されなくなった値。スコープ付き DCE の開始点。
priv struct RuleCtx {
  f : @ssa.Func
  defs : FixedArray[@ssa.Op?]
  subst : Map[Int32, @ssa.ValueId]
  rewrites : Map[Int32, @ssa.Op]
  // Phase 10: 出力を持たない op（冗長ストア等）を pos 指定で削除する写像。
  // 既存規則はこの写像を使わないため、未設定なら従来と完全に同一の再構築。
  removed : Map[Int32, Bool]
  seeds : Array[Int32]
  mut applied : Int32
  rejected : Map[String, Int32]
}

///|
/// 1 規則を 1 回走査した結果。
priv struct RuleOutcome {
  func : @ssa.Func
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
/// 単一出力演算の出力。`LocalGet` は現在状態値の別名（新規定義ではない）ため
/// `None`。構造 op は複数出力を持つため規則の対象外。
fn op_output(kind : @ssa.OpKind) -> @ssa.ValueId? {
  match kind {
    @ssa.Const(_, out) => Some(out)
    @ssa.Bin(_, _, _, out) => Some(out)
    @ssa.Un(_, _, out) => Some(out)
    @ssa.Cmp(_, _, _, out) => Some(out)
    @ssa.Select(_, _, _, out) => Some(out)
    @ssa.LocalTee(_, _, out) => Some(out)
    // Phase 7-global: global.get は単一出力、global.set は出力なし。
    @ssa.GlobalGet(_, _, out) => Some(out)
    @ssa.GlobalSet(_, _, _) => None
    // Phase 7-memory-1: load は単一出力（store は出力なし）。
    @ssa.Load(_, _, _, out) => Some(out)
    // SIMD S3b: lane load は単一出力、lane store は出力なし。
    @ssa.LoadLane(_, _, _, _, _, out) => Some(out)
    @ssa.StoreLane(_, _, _, _, _) => None
    // Phase 8: atomic は load/rmw/cmpxchg/wait/notify が単一出力、
    // store/fence は出力なし。
    @ssa.AtomicLoad(_, _, _, out) => Some(out)
    @ssa.AtomicRmw(_, _, _, _, _, out) => Some(out)
    @ssa.AtomicCmpxchg(_, _, _, _, _, out) => Some(out)
    @ssa.AtomicWait(_, _, _, _, _, out) => Some(out)
    @ssa.AtomicNotify(_, _, _, out) => Some(out)
    @ssa.AtomicStore(_, _, _, _) | @ssa.AtomicFence => None
    // Phase 7-bulk: memory.size / memory.grow は単一出力、bulk 系は出力なし。
    @ssa.MemorySize(_, out) => Some(out)
    @ssa.MemoryGrow(_, _, out) => Some(out)
    @ssa.MemoryInit(_, _, _, _, _) => None
    @ssa.DataDrop(_) => None
    @ssa.MemoryCopy(_, _, _, _, _) => None
    @ssa.MemoryFill(_, _, _, _) => None
    // Phase 7-ref/table: 単一出力の参照型・table op。
    @ssa.RefIsNull(_, out) | @ssa.RefFunc(_, out) => Some(out)
    @ssa.TableGet(_, _, _, out) | @ssa.TableSize(_, out) => Some(out)
    @ssa.TableGrow(_, _, _, _, out) => Some(out)
    @ssa.TableSet(_, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.ElemDrop(_) => None
    // Phase 7-call: 呼び出しは 1 結果なら単一出力、0 結果は出力なし。
    // 多値結果は Phase 7-multi で対応したため、全結果を扱う。
    // 防御的に None（規則の対象にもしない）。
    @ssa.Call(_, _, _, _, _, _, results) =>
      if results.length() == 1 {
        Some(results[0])
      } else {
        None
      }
    // Phase 7-indirect: 間接呼び出しは 1 結果なら単一出力、0 結果は出力なし。
    // 多値結果は Phase 7-multi で対応したため、全結果を扱う。
    // 防御的に None（規則の対象にもしない）。
    @ssa.CallIndirect(_, _, _, _, _, _, _, results) =>
      if results.length() == 1 {
        Some(results[0])
      } else {
        None
      }
    // SIMD S4a: bitselect / shuffle は単一出力。
    @ssa.V128Bitselect(_, _, _, out) => Some(out)
    @ssa.I8x16Shuffle(_, _, _, out) => Some(out)
    // SIMD S4b/S4d/S4e: shift は単一出力。
    @ssa.V128Shift(_, _, _, _, out) => Some(out)
    // SIMD S4c: 整数比較は単一出力（v128 のマスク）。
    @ssa.V128Cmp(_, _, _, out) => Some(out)
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot は単一出力。
    @ssa.V128Narrow(_, _, _, out) => Some(out)
    @ssa.V128Extend(_, _, out) => Some(out)
    @ssa.V128ExtMul(_, _, _, out) => Some(out)
    @ssa.V128ExtAddPairwise(_, _, out) => Some(out)
    @ssa.V128Dot(_, _, out) => Some(out)
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令は単一出力。
    @ssa.F32x4Splat(_, out) | @ssa.F64x2Splat(_, out) => Some(out)
    @ssa.F32x4ExtractLane(_, _, out) | @ssa.F64x2ExtractLane(_, _, out) =>
      Some(out)
    @ssa.F32x4ReplaceLane(_, _, _, out)
    | @ssa.F64x2ReplaceLane(_, _, _, out)
    | @ssa.F32x4Un(_, _, out)
    | @ssa.F64x2Un(_, _, out)
    | @ssa.F32x4Bin(_, _, _, out)
    | @ssa.F64x2Bin(_, _, _, out) => Some(out)
    // SIMD S5b: 比較・変換も単一出力（v128）。
    @ssa.F32x4Cmp(_, _, _, out)
    | @ssa.F64x2Cmp(_, _, _, out)
    | @ssa.V128Convert(_, _, out) => Some(out)
    _ => None
  }
}

///|
/// 値を使用する入力（DCE の依存方向）。`Const` は入力なし、`LocalGet` は
/// 状態値の別名で使用ではない。構造 op は規則で削除しないため対象外。
fn op_inputs(kind : @ssa.OpKind) -> Array[@ssa.ValueId] {
  match kind {
    @ssa.Bin(_, lhs, rhs, _) => [lhs, rhs]
    @ssa.Un(_, v, _) => [v]
    @ssa.Cmp(_, lhs, rhs, _) => [lhs, rhs]
    @ssa.ExtractLane(_, _, v, _) => [v]
    // SIMD S2（整数 lane 命令）。lead 承認済みの加算のみ。
    @ssa.ReplaceLane(_, _, vec, scalar, _) => [vec, scalar]
    @ssa.Splat(_, scalar, _) => [scalar]
    @ssa.Bitmask(_, v, _) | @ssa.AllTrue(_, v, _) | @ssa.AnyTrue(v, _) => [v]
    // SIMD S4a: bitselect は a, b, mask、shuffle は a, b を入力として辿る。
    @ssa.V128Bitselect(a, b, mask, _) => [a, b, mask]
    @ssa.I8x16Shuffle(_, a, b, _) => [a, b]
    // SIMD S4b/S4d/S4e: shift は vec（v128）と shift（i32）を入力として辿る。
    @ssa.V128Shift(_, _, shift, vec, _) => [vec, shift]
    // SIMD S4c: 整数比較は a, b（ともに v128）を入力として辿る。
    @ssa.V128Cmp(_, a, b, _) => [a, b]
    // SIMD S4f: 2 入力（narrow / extmul / dot）は a, b、1 入力（extend /
    // extadd_pairwise）は v を入力として辿る。
    @ssa.V128Narrow(_, a, b, _) => [a, b]
    @ssa.V128Extend(_, v, _) => [v]
    @ssa.V128ExtMul(_, a, b, _) => [a, b]
    @ssa.V128ExtAddPairwise(_, v, _) => [v]
    @ssa.V128Dot(a, b, _) => [a, b]
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令の入力（DCE の依存方向）。
    @ssa.F32x4Splat(scalar, _) | @ssa.F64x2Splat(scalar, _) => [scalar]
    @ssa.F32x4ExtractLane(_, v, _) | @ssa.F64x2ExtractLane(_, v, _) => [v]
    @ssa.F32x4ReplaceLane(_, v, scalar, _)
    | @ssa.F64x2ReplaceLane(_, v, scalar, _) => [v, scalar]
    @ssa.F32x4Un(_, v, _) | @ssa.F64x2Un(_, v, _) => [v]
    @ssa.F32x4Bin(_, a, b, _) | @ssa.F64x2Bin(_, a, b, _) => [a, b]
    // SIMD S5b: 比較は a, b、変換は v を入力として辿る。
    @ssa.F32x4Cmp(_, a, b, _) | @ssa.F64x2Cmp(_, a, b, _) => [a, b]
    @ssa.V128Convert(_, v, _) => [v]
    @ssa.Select(cond, a, b, _) => [cond, a, b]
    @ssa.LocalSet(_, v) => [v]
    @ssa.LocalTee(_, v, _) => [v]
    @ssa.Drop(v) => [v]
    // Phase 7-global: global.set は値を入力として辿る（global.get は入力なし）。
    @ssa.GlobalGet(_, _, _) => []
    @ssa.GlobalSet(_, _, val) => [val]
    @ssa.BrIf(cond, _, args) => {
      let out : Array[@ssa.ValueId] = [cond]
      for v in args {
        out.push(v)
      }
      out
    }
    @ssa.Block(entry, _, _)
    | @ssa.Loop(entry, _, _)
    | @ssa.LegacyTry(entry, _, _, _, _) => entry
    @ssa.If(cond, entry, _, _, _) => {
      let out : Array[@ssa.ValueId] = [cond]
      for v in entry {
        out.push(v)
      }
      out
    }
    // Phase 7-memory-1: メモリ op は移動不可（DCE の依存方向だけを辿る）。
    @ssa.Load(_, _, addr, _) => [addr]
    @ssa.Store(_, _, addr, val) => [addr, val]
    // SIMD S3b: lane load/store も移動不可。addr と vec を入力として辿る。
    @ssa.LoadLane(_, _, _, addr, vec, _) => [addr, vec]
    @ssa.StoreLane(_, _, _, addr, vec) => [addr, vec]
    // Phase 8: atomic の入力値（DCE の依存方向）。順序固定・DCE 不可。
    @ssa.AtomicLoad(_, _, addr, _) => [addr]
    @ssa.AtomicStore(_, _, addr, val) => [addr, val]
    @ssa.AtomicRmw(_, _, _, addr, val, _) => [addr, val]
    @ssa.AtomicCmpxchg(_, _, addr, expected, replacement, _) =>
      [addr, expected, replacement]
    @ssa.AtomicWait(_, _, addr, expected, timeout, _) =>
      [addr, expected, timeout]
    @ssa.AtomicNotify(_, addr, count, _) => [addr, count]
    @ssa.AtomicFence => []
    // Phase 7-bulk: 入力を辿る（出力なしの op は効果保持のため削除しない）。
    @ssa.MemorySize(_, _) => []
    @ssa.MemoryGrow(_, delta, _) => [delta]
    @ssa.MemoryInit(_, _, dst, src, len) => [dst, src, len]
    @ssa.DataDrop(_) => []
    @ssa.MemoryCopy(_, _, dst, src, len) => [dst, src, len]
    @ssa.MemoryFill(_, dst, val, len) => [dst, val, len]
    // Phase 7-ref/table: 入力値の依存方向。
    @ssa.RefIsNull(v, _) => [v]
    @ssa.RefFunc(_, _) => []
    @ssa.TableGet(_, _, index, _) => [index]
    @ssa.TableSet(_, _, index, val) => [index, val]
    @ssa.TableSize(_, _) => []
    @ssa.TableGrow(_, _, init_v, delta, _) => [init_v, delta]
    @ssa.TableFill(_, _, dst, val, len) => [dst, val, len]
    @ssa.TableCopy(_, _, dst, src, len) => [dst, src, len]
    @ssa.TableInit(_, _, dst, src, len) => [dst, src, len]
    @ssa.ElemDrop(_) => []
    // Phase 7-call: 引数はすべて使用として辿る（呼び出し自体は効果 op）。
    @ssa.Call(_, _, _, _, _, args, _) => args.copy()
    // Phase 7-indirect: 引数（左→右）と table 要素索引を入力として辿る。
    @ssa.CallIndirect(_, _, _, _, _, index, args, _) => {
      let out : Array[@ssa.ValueId] = []
      for v in args {
        out.push(v)
      }
      out.push(index)
      out
    }
    @ssa.Const(_, _) | @ssa.LocalGet(_, _) => []
  }
}

///|
/// 結果が未使用になったときに削除してよい演算か（movable の十分条件）。
/// div/rem と float→int の trunc 変換は may_trap のため削除しない。
/// `LocalSet`/`LocalTee` は state 更新、
/// 構造 op は制御、`Drop` は効果の保持、`LocalGet` は状態別名のため削除しない。
fn op_is_removable(kind : @ssa.OpKind) -> Bool {
  match kind {
    @ssa.Const(_, _) | @ssa.Cmp(_, _, _, _) => true
    @ssa.Select(_, _, _, _) => true
    @ssa.Bin(op, _, _, _) => !op.may_trap()
    @ssa.Un(op, _, _) => !op.may_trap()
    // Phase 7-global: global.get は読み取りのみで観測不能（未使用なら DCE 可）。
    // global.set は書き込み効果（観測可能）なので削除しない。
    @ssa.GlobalGet(_, _, _) => true
    @ssa.GlobalSet(_, _, _) => false
    // Phase 7-memory-1: load/store は may_trap かつメモリ効果を持つため削除しない。
    @ssa.Load(_, _, _, _) | @ssa.Store(_, _, _, _) => false
    // SIMD S3b: lane load/store も may_trap + メモリ効果のため削除しない。
    @ssa.LoadLane(_, _, _, _, _, _) | @ssa.StoreLane(_, _, _, _, _) => false
    // Phase 8: atomic 命令は sync 効果・メモリ読み書き・trap を持ち、結果が
    // 未使用でも順序と副作用を保持するため DCE 不可。
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _)
    | @ssa.AtomicFence => false
    // Phase 7-bulk: memory.size は純粋な読み取りのみで未使用なら削除可。
    // memory.grow は副作用、bulk 系は書き込み・trap 効果のため削除しない。
    @ssa.MemorySize(_, _) => true
    @ssa.MemoryGrow(_, _, _) => false
    @ssa.MemoryInit(_, _, _, _, _)
    | @ssa.DataDrop(_)
    | @ssa.MemoryCopy(_, _, _, _, _)
    | @ssa.MemoryFill(_, _, _, _) => false
    // Phase 7-ref/table: ref.is_null / ref.func / table.size は pure で DCE 可。
    // table.get は may_trap、table.set/fill/copy/init/grow/elem.drop は効果を
    // 持つため削除しない。
    @ssa.RefIsNull(_, _) | @ssa.RefFunc(_, _) | @ssa.TableSize(_, _) => true
    @ssa.TableGet(_, _, _, _)
    | @ssa.TableSet(_, _, _, _)
    | @ssa.TableGrow(_, _, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.ElemDrop(_) => false
    // Phase 7-call: 呼び出しは calls/may_trap 等の効果を持ち、結果が未使用でも
    // 呼び出し自体と引数評価を保持する（DCE 不可）。
    @ssa.Call(_, _, _, _, _, _, _) => false
    // Phase 7-indirect: 間接呼び出しは calls/may_trap 等の効果を持ち、結果が
    // 未使用でも呼び出し自体と index/引数評価を保持する（DCE 不可）。
    @ssa.CallIndirect(_, _, _, _, _, _, _, _) => false
    // SIMD S4a: 論理・bitselect・shuffle/swizzle は pure（may_trap=false、
    // 副作用なし）なので movable として DCE で削除できる。
    @ssa.V128Bitselect(_, _, _, _) | @ssa.I8x16Shuffle(_, _, _, _) => true
    // SIMD S4b/S4d/S4e: shift も pure（may_trap=false、副作用なし）なので DCE 可能。
    @ssa.V128Shift(_, _, _, _, _) => true
    // SIMD S4c: 整数比較も pure（may_trap=false、副作用なし）なので DCE 可能。
    @ssa.V128Cmp(_, _, _, _) => true
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot も pure
    // （may_trap=false、副作用なし）なので movable として DCE で削除できる。
    @ssa.V128Narrow(_, _, _, _)
    | @ssa.V128Extend(_, _, _)
    | @ssa.V128ExtMul(_, _, _, _)
    | @ssa.V128ExtAddPairwise(_, _, _)
    | @ssa.V128Dot(_, _, _) => true
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令も pure（may_trap=false、副作用
    // なし）なので movable として DCE で削除できる。
    @ssa.F32x4Splat(_, _)
    | @ssa.F64x2Splat(_, _)
    | @ssa.F32x4ExtractLane(_, _, _)
    | @ssa.F64x2ExtractLane(_, _, _)
    | @ssa.F32x4ReplaceLane(_, _, _, _)
    | @ssa.F64x2ReplaceLane(_, _, _, _)
    | @ssa.F32x4Un(_, _, _)
    | @ssa.F64x2Un(_, _, _)
    | @ssa.F32x4Bin(_, _, _, _)
    | @ssa.F64x2Bin(_, _, _, _) => true
    // SIMD S5b: 比較・変換も pure（may_trap=false、副作用なし、trunc_sat も
    // 飽和で trap しない）なので movable として DCE で削除できる。
    @ssa.F32x4Cmp(_, _, _, _)
    | @ssa.F64x2Cmp(_, _, _, _)
    | @ssa.V128Convert(_, _, _) => true
    _ => false
  }
}

///|
fn RuleCtx::new(f : @ssa.Func) -> RuleCtx {
  let defs : FixedArray[@ssa.Op?] = FixedArray::make(f.values.length(), None)
  collect_defs_arr(f.body, defs)
  {
    f,
    defs,
    subst: Map([]),
    rewrites: Map([]),
    removed: Map([]),
    seeds: [],
    applied: 0,
    rejected: Map([]),
  }
}

///|
fn RuleCtx::new_with_defs(
  f : @ssa.Func,
  defs : FixedArray[@ssa.Op?],
) -> RuleCtx {
  {
    f,
    defs,
    subst: Map([]),
    rewrites: Map([]),
    removed: Map([]),
    seeds: [],
    applied: 0,
    rejected: Map([]),
  }
}

///|
fn RuleCtx::new_without_defs(f : @ssa.Func) -> RuleCtx {
  {
    f,
    defs: FixedArray::make(0, None),
    subst: Map([]),
    rewrites: Map([]),
    removed: Map([]),
    seeds: [],
    applied: 0,
    rejected: Map([]),
  }
}

///|
fn collect_defs_arr(
  root_region : @ssa.Region,
  defs : FixedArray[@ssa.Op?],
) -> Unit {
  let n = defs.length()
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      match op_output(op.kind) {
        Some(out) =>
          if out.index >= 0 && out.index < n {
            defs[out.index] = Some(op)
          }
        None => ()
      }
      if op.pos < 0 {
        continue
      }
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
/// 置換写像を推移的に解決する（置換先は常に先行定義なので停止する）。
fn RuleCtx::resolve(self : RuleCtx, v : @ssa.ValueId) -> @ssa.ValueId {
  if self.subst.is_empty() {
    return v
  }
  let mut cur = v
  let mut depth = 0
  let mut more = true
  while more && depth < 64 {
    match self.subst.get(cur.index) {
      Some(next) => {
        cur = next
        depth = depth + 1
      }
      None => more = false
    }
  }
  cur
}

///|
/// 現在の書換え結果を反映した実効 Op（kind 差し替え済み）。
fn RuleCtx::effective_op(self : RuleCtx, op : @ssa.Op) -> @ssa.Op {
  if self.rewrites.is_empty() {
    return op
  }
  match op_output(op.kind) {
    Some(out) =>
      match self.rewrites.get(out.index) {
        Some(rewritten) => rewritten
        None => op
      }
    None => op
  }
}

///|
fn RuleCtx::def_of(self : RuleCtx, v : @ssa.ValueId) -> @ssa.Op? {
  let resolved = self.resolve(v)
  match self.rewrites.get(resolved.index) {
    Some(op) => Some(op)
    None =>
      if resolved.index >= 0 && resolved.index < self.defs.length() {
        self.defs[resolved.index]
      } else {
        None
      }
  }
}

///|
fn RuleCtx::def_kind(self : RuleCtx, v : @ssa.ValueId) -> @ssa.OpKind? {
  match self.def_of(v) {
    Some(op) => Some(op.kind)
    None => None
  }
}

///|
fn RuleCtx::value_type(self : RuleCtx, v : @ssa.ValueId) -> @ssa.SType? {
  let resolved = self.resolve(v)
  if resolved.index >= 0 && resolved.index < self.f.values.length() {
    Some(self.f.values[resolved.index])
  } else {
    None
  }
}

///|
fn RuleCtx::substitute(
  self : RuleCtx,
  from : @ssa.ValueId,
  to : @ssa.ValueId,
) -> Unit {
  self.subst[from.index] = self.resolve(to)
}

///|
fn RuleCtx::set_kind(
  self : RuleCtx,
  out : @ssa.ValueId,
  pos : Int32,
  kind : @ssa.OpKind,
) -> Unit {
  self.rewrites[out.index] = { pos, kind, }
}

///|
fn RuleCtx::apply(self : RuleCtx) -> Unit {
  self.applied = self.applied + 1
}

///|
fn RuleCtx::seed(self : RuleCtx, v : @ssa.ValueId) -> Unit {
  self.seeds.push(v.index)
}

///|
fn RuleCtx::reject(self : RuleCtx, rule : Rule, reason : String) -> Unit {
  self.reject_with(rule.key(), reason)
}

///|
/// パス名を明示した不適用理由の計上（Phase 9 の dce/cse/constprop/range は
/// `Rule` 列に属さないため、キーは `<pass>:<reason>` を直接渡す）。
fn RuleCtx::reject_with(
  self : RuleCtx,
  prefix : String,
  reason : String,
) -> Unit {
  let key = prefix + ":" + reason
  match self.rejected.get(key) {
    Some(n) => self.rejected[key] = n + 1
    None => self.rejected[key] = 1
  }
}

///|
/// 各領域を深さ優先で走査し、規則を 1 箇所ずつ適用する。走査は元の `ops` 配列順
/// （= pos 昇順）で、定義が使用より先に来ることを利用する。構造 op の子領域も走査する。
fn scan_rule_region(
  ctx : RuleCtx,
  rule : Rule,
  root_region : @ssa.Region,
) -> Unit {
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
    let effective = ctx.effective_op(op)
    apply_rule_at(ctx, rule, effective)
    match effective.kind {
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
/// 1 規則を 1 回走査し、書換えとスコープ付き DCE を適用した Func を返す。
fn scan_rule_with_defs(
  f : @ssa.Func,
  rule : Rule,
  defs : FixedArray[@ssa.Op?],
) -> RuleOutcome {
  let ctx = RuleCtx::new_with_defs(f, defs)
  scan_rule_region(ctx, rule, f.body)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  let rewritten = ctx.rebuild_func()
  let filtered = ctx.remove_dead(rewritten)
  { func: filtered, applied: ctx.applied, rejected, }
}

///|
fn rejected_list(rejected : Map[String, Int32]) -> Array[(String, Int32)] {
  let out : Array[(String, Int32)] = []
  rejected.each(fn(key, count) { if count > 0 { out.push((key, count)) } })
  out.sort_by(fn(a, b) { a.0.compare(b.0) })
  out
}

///|
/// 書換え写像を適用した Func を再構築する。`subst` に出力が入っている op は削除する
/// （その値の使用は全て置換先へ解決済み）。削除した op の入力を DCE の seed に加える。
fn RuleCtx::rebuild_func(self : RuleCtx) -> @ssa.Func {
  let body = self.rebuild_region(self.f.body)
  { ..self.f, body, }
}

///|
priv enum RebuildFrameKind {
  RbRoot
  RbBlock(Int32, Array[@ssa.ValueId], Array[@ssa.ValueId])
  RbLoop(Int32, Array[@ssa.ValueId], Array[@ssa.ValueId])
  RbIfThen(
    Int32,
    @ssa.ValueId,
    Array[@ssa.ValueId],
    @ssa.Region,
    Array[@ssa.ValueId],
  )
  RbIfElse(
    Int32,
    @ssa.ValueId,
    Array[@ssa.ValueId],
    @ssa.Region,
    Array[@ssa.ValueId],
  )
  RbTryBody(
    Int32,
    Array[@ssa.ValueId],
    Array[@ssa.LegacyCatchRegion],
    Int32?,
    Array[@ssa.ValueId],
  )
  RbTryCatch(
    Int32,
    Array[@ssa.ValueId],
    @ssa.Region,
    Array[@ssa.LegacyCatchRegion],
    Array[@ssa.LegacyCatchRegion],
    Int32,
    Int32?,
    Array[@ssa.ValueId],
  )
}

///|
priv struct RebuildFrame {
  region : @ssa.Region
  mut idx : Int32
  ops : Array[@ssa.Op]
  kind : RebuildFrameKind
}

///|
fn RuleCtx::rebuild_region(
  self : RuleCtx,
  root_region : @ssa.Region,
) -> @ssa.Region {
  let frames : Array[RebuildFrame] = [
    { region: root_region, idx: 0, ops: [], kind: RbRoot, },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.region.ops.length() {
      let done = frames.pop().unwrap()
      let term = self.rebuild_term(done.region.term)
      let rebuilt : @ssa.Region = { ..done.region, ops: done.ops, term, }
      match done.kind {
        RbRoot => return rebuilt
        RbBlock(pos, entry, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.Block(entry, rebuilt, out),
          })
        RbLoop(pos, entry, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.Loop(entry, rebuilt, out),
          })
        RbIfThen(pos, cond, entry, else_region, out) =>
          frames.push({
            region: else_region,
            idx: 0,
            ops: [],
            kind: RbIfElse(pos, cond, entry, rebuilt, out),
          })
        RbIfElse(pos, cond, entry, then_rebuilt, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.If(cond, entry, then_rebuilt, rebuilt, out),
          })
        RbTryBody(pos, entry, catches, delegate_skip, out) =>
          if catches.is_empty() {
            frames[frames.length() - 1].ops.push({
              pos,
              kind: @ssa.LegacyTry(entry, rebuilt, [], delegate_skip, out),
            })
          } else {
            frames.push({
              region: catches[0].region,
              idx: 0,
              ops: [],
              kind: RbTryCatch(
                pos,
                entry,
                rebuilt,
                catches,
                [],
                0,
                delegate_skip,
                out,
              ),
            })
          }
        RbTryCatch(
          pos,
          entry,
          body_rebuilt,
          catches,
          new_catches,
          ci,
          delegate_skip,
          out,
        ) => {
          new_catches.push({
            tag: catches[ci].tag,
            payload_types: catches[ci].payload_types,
            region: rebuilt,
          })
          let next_ci = ci + 1
          if next_ci < catches.length() {
            frames.push({
              region: catches[next_ci].region,
              idx: 0,
              ops: [],
              kind: RbTryCatch(
                pos, entry, body_rebuilt, catches, new_catches, next_ci, delegate_skip,
                out,
              ),
            })
          } else {
            frames[frames.length() - 1].ops.push({
              pos,
              kind: @ssa.LegacyTry(
                entry, body_rebuilt, new_catches, delegate_skip, out,
              ),
            })
          }
        }
      }
      continue
    }
    let op = frame.region.ops[frame.idx]
    frame.idx += 1
    if op.pos < 0 {
      // 合成ゼロ初期化 Const。local_inits と 1:1 対応するため内容も位置も変えない。
      frame.ops.push(op)
      continue
    }
    match self.removed.get(op.pos) {
      Some(true) => {
        for v in op_inputs(op.kind) {
          self.seeds.push(v.index)
        }
        continue
      }
      _ => ()
    }
    let effective = self.effective_op(op)
    let mut keep = true
    match op_output(effective.kind) {
      Some(out) =>
        match self.subst.get(out.index) {
          Some(_) => {
            for v in op_inputs(effective.kind) {
              self.seeds.push(v.index)
            }
            keep = false
          }
          None => ()
        }
      None => ()
    }
    if keep {
      match effective.kind {
        @ssa.Block(entry, child, out) =>
          frames.push({
            region: child,
            idx: 0,
            ops: [],
            kind: RbBlock(effective.pos, self.resolve_array(entry), out),
          })
        @ssa.Loop(entry, child, out) =>
          frames.push({
            region: child,
            idx: 0,
            ops: [],
            kind: RbLoop(effective.pos, self.resolve_array(entry), out),
          })
        @ssa.If(cond, entry, then_region, else_region, out) =>
          frames.push({
            region: then_region,
            idx: 0,
            ops: [],
            kind: RbIfThen(
              effective.pos,
              self.resolve(cond),
              self.resolve_array(entry),
              else_region,
              out,
            ),
          })
        @ssa.LegacyTry(entry, body, catches, delegate_skip, out) =>
          frames.push({
            region: body,
            idx: 0,
            ops: [],
            kind: RbTryBody(
              effective.pos,
              self.resolve_array(entry),
              catches,
              delegate_skip,
              out,
            ),
          })
        _ => {
          let kind = self.rebuild_kind(effective.kind)
          frame.ops.push({ pos: effective.pos, kind, })
        }
      }
    }
  }
  root_region
}

///|
fn RuleCtx::resolve_array(
  self : RuleCtx,
  values : Array[@ssa.ValueId],
) -> Array[@ssa.ValueId] {
  let out : Array[@ssa.ValueId] = []
  for v in values {
    out.push(self.resolve(v))
  }
  out
}

///|
/// 演算の入力 ValueId を全て置換写像で解決する。`LocalGet` の out は「現在状態値の
/// 別名」なので、状態値が置換された場合は out も同じ置換先へ揃える（Verifier の
/// LocalGet identity 検査を保つ）。構造 op の子領域は再帰的に再構築する。
fn RuleCtx::rebuild_kind(self : RuleCtx, kind : @ssa.OpKind) -> @ssa.OpKind {
  match kind {
    @ssa.Const(lit, out) => @ssa.Const(lit, out)
    @ssa.Bin(op, lhs, rhs, out) =>
      @ssa.Bin(op, self.resolve(lhs), self.resolve(rhs), out)
    @ssa.Un(op, v, out) => @ssa.Un(op, self.resolve(v), out)
    @ssa.Cmp(op, lhs, rhs, out) =>
      @ssa.Cmp(op, self.resolve(lhs), self.resolve(rhs), out)
    @ssa.ExtractLane(kind, lane, v, out) =>
      @ssa.ExtractLane(kind, lane, self.resolve(v), out)
    // SIMD S2（整数 lane 命令）。入力だけを置換写像で解決する。
    @ssa.ReplaceLane(kind, lane, vec, scalar, out) =>
      @ssa.ReplaceLane(kind, lane, self.resolve(vec), self.resolve(scalar), out)
    @ssa.Splat(kind, scalar, out) => @ssa.Splat(kind, self.resolve(scalar), out)
    @ssa.Bitmask(kind, v, out) => @ssa.Bitmask(kind, self.resolve(v), out)
    @ssa.AllTrue(kind, v, out) => @ssa.AllTrue(kind, self.resolve(v), out)
    @ssa.AnyTrue(v, out) => @ssa.AnyTrue(self.resolve(v), out)
    // SIMD S4a: 入力（a, b, mask / a, b）だけを置換写像で解決する
    // （lanes と入出力の形は変えない）。
    @ssa.V128Bitselect(a, b, mask, out) =>
      @ssa.V128Bitselect(
        self.resolve(a),
        self.resolve(b),
        self.resolve(mask),
        out,
      )
    @ssa.I8x16Shuffle(lanes, a, b, out) =>
      @ssa.I8x16Shuffle(lanes, self.resolve(a), self.resolve(b), out)
    // SIMD S4b/S4d/S4e: shift は入力（shift, vec）だけを置換写像で解決する
    // （shape/kind と入出力の形は変えない）。
    @ssa.V128Shift(shape, kind, shift, vec, out) =>
      @ssa.V128Shift(shape, kind, self.resolve(shift), self.resolve(vec), out)
    // SIMD S4c: 比較は入力（a, b）だけを置換写像で解決する
    // （kind と入出力の形は変えない）。
    @ssa.V128Cmp(kind, a, b, out) =>
      @ssa.V128Cmp(kind, self.resolve(a), self.resolve(b), out)
    // SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot も入力だけを
    // 置換写像で解決する（kind と入出力の形は変えない）。
    @ssa.V128Narrow(kind, a, b, out) =>
      @ssa.V128Narrow(kind, self.resolve(a), self.resolve(b), out)
    @ssa.V128Extend(kind, v, out) => @ssa.V128Extend(kind, self.resolve(v), out)
    @ssa.V128ExtMul(kind, a, b, out) =>
      @ssa.V128ExtMul(kind, self.resolve(a), self.resolve(b), out)
    @ssa.V128ExtAddPairwise(kind, v, out) =>
      @ssa.V128ExtAddPairwise(kind, self.resolve(v), out)
    @ssa.V128Dot(a, b, out) =>
      @ssa.V128Dot(self.resolve(a), self.resolve(b), out)
    // SIMD S5a: f32x4 / f64x2 浮動小数点命令も入力だけを置換写像で解決する
    // （op・lane と入出力の形は変えない）。
    @ssa.F32x4Splat(scalar, out) => @ssa.F32x4Splat(self.resolve(scalar), out)
    @ssa.F64x2Splat(scalar, out) => @ssa.F64x2Splat(self.resolve(scalar), out)
    @ssa.F32x4ExtractLane(lane, v, out) =>
      @ssa.F32x4ExtractLane(lane, self.resolve(v), out)
    @ssa.F64x2ExtractLane(lane, v, out) =>
      @ssa.F64x2ExtractLane(lane, self.resolve(v), out)
    @ssa.F32x4ReplaceLane(lane, v, scalar, out) =>
      @ssa.F32x4ReplaceLane(lane, self.resolve(v), self.resolve(scalar), out)
    @ssa.F64x2ReplaceLane(lane, v, scalar, out) =>
      @ssa.F64x2ReplaceLane(lane, self.resolve(v), self.resolve(scalar), out)
    @ssa.F32x4Un(op, v, out) => @ssa.F32x4Un(op, self.resolve(v), out)
    @ssa.F64x2Un(op, v, out) => @ssa.F64x2Un(op, self.resolve(v), out)
    @ssa.F32x4Bin(op, a, b, out) =>
      @ssa.F32x4Bin(op, self.resolve(a), self.resolve(b), out)
    @ssa.F64x2Bin(op, a, b, out) =>
      @ssa.F64x2Bin(op, self.resolve(a), self.resolve(b), out)
    // SIMD S5b: 比較・変換も入力だけを置換写像で解決する
    // （op・kind と入出力の形は変えない）。
    @ssa.F32x4Cmp(op, a, b, out) =>
      @ssa.F32x4Cmp(op, self.resolve(a), self.resolve(b), out)
    @ssa.F64x2Cmp(op, a, b, out) =>
      @ssa.F64x2Cmp(op, self.resolve(a), self.resolve(b), out)
    @ssa.V128Convert(kind, v, out) =>
      @ssa.V128Convert(kind, self.resolve(v), out)
    // Phase 7-memory-1: メモリ op は入力（addr, val）だけを置換写像で解決する
    // （memarg・入出力の形は変えない）。
    @ssa.Load(kind, memarg, addr, out) =>
      @ssa.Load(kind, memarg, self.resolve(addr), out)
    @ssa.Store(kind, memarg, addr, val) =>
      @ssa.Store(kind, memarg, self.resolve(addr), self.resolve(val))
    // SIMD S3b: lane load/store も入力（addr, vec）だけを置換写像で解決する
    // （lane・memarg・入出力の形は変えない）。
    @ssa.LoadLane(kind, memarg, lane, addr, vec, out) =>
      @ssa.LoadLane(
        kind,
        memarg,
        lane,
        self.resolve(addr),
        self.resolve(vec),
        out,
      )
    @ssa.StoreLane(kind, memarg, lane, addr, vec) =>
      @ssa.StoreLane(kind, memarg, lane, self.resolve(addr), self.resolve(vec))
    // Phase 8: atomic は入力値だけを置換写像で解決する（memarg・shape・op・
    // 入出力の形は変えない）。
    @ssa.AtomicLoad(shape, memarg, addr, out) =>
      @ssa.AtomicLoad(shape, memarg, self.resolve(addr), out)
    @ssa.AtomicStore(shape, memarg, addr, val) =>
      @ssa.AtomicStore(shape, memarg, self.resolve(addr), self.resolve(val))
    @ssa.AtomicRmw(op, shape, memarg, addr, val, out) =>
      @ssa.AtomicRmw(
        op,
        shape,
        memarg,
        self.resolve(addr),
        self.resolve(val),
        out,
      )
    @ssa.AtomicCmpxchg(shape, memarg, addr, expected, replacement, out) =>
      @ssa.AtomicCmpxchg(
        shape,
        memarg,
        self.resolve(addr),
        self.resolve(expected),
        self.resolve(replacement),
        out,
      )
    @ssa.AtomicWait(kind, memarg, addr, expected, timeout, out) =>
      @ssa.AtomicWait(
        kind,
        memarg,
        self.resolve(addr),
        self.resolve(expected),
        self.resolve(timeout),
        out,
      )
    @ssa.AtomicNotify(memarg, addr, count, out) =>
      @ssa.AtomicNotify(memarg, self.resolve(addr), self.resolve(count), out)
    @ssa.AtomicFence => @ssa.AtomicFence
    // Phase 7-bulk: 入力だけを置換写像で解決する。
    @ssa.MemorySize(memidx, out) => @ssa.MemorySize(memidx, out)
    @ssa.MemoryGrow(memidx, delta, out) =>
      @ssa.MemoryGrow(memidx, self.resolve(delta), out)
    @ssa.MemoryInit(dataidx, memidx, dst, src, len) =>
      @ssa.MemoryInit(
        dataidx,
        memidx,
        self.resolve(dst),
        self.resolve(src),
        self.resolve(len),
      )
    @ssa.DataDrop(dataidx) => @ssa.DataDrop(dataidx)
    @ssa.MemoryCopy(dst_mem, src_mem, dst, src, len) =>
      @ssa.MemoryCopy(
        dst_mem,
        src_mem,
        self.resolve(dst),
        self.resolve(src),
        self.resolve(len),
      )
    @ssa.MemoryFill(memidx, dst, val, len) =>
      @ssa.MemoryFill(
        memidx,
        self.resolve(dst),
        self.resolve(val),
        self.resolve(len),
      )
    // Phase 7-ref/table: 入力だけを置換写像で解決する。
    @ssa.RefIsNull(v, out) => @ssa.RefIsNull(self.resolve(v), out)
    @ssa.RefFunc(fidx, out) => @ssa.RefFunc(fidx, out)
    @ssa.TableGet(tidx, ty, index, out) =>
      @ssa.TableGet(tidx, ty, self.resolve(index), out)
    @ssa.TableSet(tidx, ty, index, val) =>
      @ssa.TableSet(tidx, ty, self.resolve(index), self.resolve(val))
    @ssa.TableSize(tidx, out) => @ssa.TableSize(tidx, out)
    @ssa.TableGrow(tidx, ty, init_v, delta, out) =>
      @ssa.TableGrow(tidx, ty, self.resolve(init_v), self.resolve(delta), out)
    @ssa.TableFill(tidx, ty, dst, val, len) =>
      @ssa.TableFill(
        tidx,
        ty,
        self.resolve(dst),
        self.resolve(val),
        self.resolve(len),
      )
    @ssa.TableCopy(dst_tidx, src_tidx, dst, src, len) =>
      @ssa.TableCopy(
        dst_tidx,
        src_tidx,
        self.resolve(dst),
        self.resolve(src),
        self.resolve(len),
      )
    @ssa.TableInit(eidx, tidx, dst, src, len) =>
      @ssa.TableInit(
        eidx,
        tidx,
        self.resolve(dst),
        self.resolve(src),
        self.resolve(len),
      )
    @ssa.ElemDrop(eidx) => @ssa.ElemDrop(eidx)
    // Phase 7-call: 引数だけを置換写像で解決する（func_idx/sig_id/slot/型列/
    // 出力 ValueId は不変）。
    @ssa.Call(func_idx, sig_id, slot, param_types, result_types, args, results) =>
      @ssa.Call(
        func_idx,
        sig_id,
        slot,
        param_types,
        result_types,
        self.resolve_array(args),
        results,
      )
    // Phase 7-indirect: index と引数だけを置換写像で解決する
    // （table_idx/type_idx/sig_id/型列/出力 ValueId は不変）。
    @ssa.CallIndirect(
      table_idx,
      type_idx,
      sig_id,
      param_types,
      result_types,
      index,
      args,
      results,
    ) =>
      @ssa.CallIndirect(
        table_idx,
        type_idx,
        sig_id,
        param_types,
        result_types,
        self.resolve(index),
        self.resolve_array(args),
        results,
      )
    @ssa.LocalGet(idx, out) => @ssa.LocalGet(idx, self.resolve(out))
    @ssa.LocalSet(idx, v) => @ssa.LocalSet(idx, self.resolve(v))
    @ssa.LocalTee(idx, v, out) => @ssa.LocalTee(idx, self.resolve(v), out)
    // Phase 7-global: global.get は形そのまま、global.set は値入力だけ置換解決。
    @ssa.GlobalGet(gidx, ty, out) => @ssa.GlobalGet(gidx, ty, out)
    @ssa.GlobalSet(gidx, ty, val) => @ssa.GlobalSet(gidx, ty, self.resolve(val))
    @ssa.Select(cond, a, b, out) =>
      @ssa.Select(self.resolve(cond), self.resolve(a), self.resolve(b), out)
    @ssa.Drop(v) => @ssa.Drop(self.resolve(v))
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _) => kind
    @ssa.BrIf(cond, target, args) =>
      @ssa.BrIf(self.resolve(cond), target, self.resolve_array(args))
  }
}

///|
fn RuleCtx::rebuild_term(
  self : RuleCtx,
  term : @ssa.Terminator,
) -> @ssa.Terminator {
  match term {
    @ssa.Yield(args) => @ssa.Yield(self.resolve_array(args))
    @ssa.Br(label, args) => @ssa.Br(label, self.resolve_array(args))
    @ssa.BrTable(index, targets, args) =>
      @ssa.BrTable(self.resolve(index), targets, self.resolve_array(args))
    @ssa.Return(args) => @ssa.Return(self.resolve_array(args))
    @ssa.Throw(tag, payload_types, args) =>
      @ssa.Throw(tag, payload_types, self.resolve_array(args))
    @ssa.Rethrow(label) => @ssa.Rethrow(label)
    @ssa.Unreachable => @ssa.Unreachable
  }
}

///|
/// `Func` 全体の値使用回数を数える（定義は数えない）。`LocalGet` の out は
/// 状態値の別名であり使用ではない。構造 op の子領域・終端も走査する。
fn count_uses_region_arr(
  root_region : @ssa.Region,
  counts : FixedArray[Int32],
) -> Unit {
  let n = counts.length()
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      for v in op_inputs(op.kind) {
        let idx = v.index
        if idx >= 0 && idx < n {
          counts[idx] = counts[idx] + 1
        }
      }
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
    match region.term {
      @ssa.Yield(args)
      | @ssa.Br(_, args)
      | @ssa.Return(args)
      | @ssa.Throw(_, _, args) =>
        for v in args {
          let idx = v.index
          if idx >= 0 && idx < n {
            counts[idx] = counts[idx] + 1
          }
        }
      @ssa.BrTable(index, _, args) => {
        let ii = index.index
        if ii >= 0 && ii < n {
          counts[ii] = counts[ii] + 1
        }
        for v in args {
          let idx = v.index
          if idx >= 0 && idx < n {
            counts[idx] = counts[idx] + 1
          }
        }
      }
      @ssa.Rethrow(_) | @ssa.Unreachable => ()
    }
  }
}

///|
/// スコープ付き DCE。`seeds` から「使用回数 0 かつ movable な定義」を削除し、
/// その入力を再帰的に候補へ広げる。trap・副作用・state 更新・構造・local init は
/// 候補でも削除しない。
fn RuleCtx::remove_dead(self : RuleCtx, f : @ssa.Func) -> @ssa.Func {
  let n = f.values.length()
  let defs : FixedArray[@ssa.Op?] = FixedArray::make(n, None)
  collect_defs_arr(f.body, defs)
  let counts : FixedArray[Int32] = FixedArray::make(n, 0)
  count_uses_region_arr(f.body, counts)
  let init_values : FixedArray[Bool] = FixedArray::make(n, false)
  for pair in f.local_inits {
    let idx = pair.1.index
    if idx >= 0 && idx < n {
      init_values[idx] = true
    }
  }
  let queued : FixedArray[Bool] = FixedArray::make(n, false)
  let work : Array[Int32] = []
  for seed in self.seeds {
    if seed >= 0 && seed < n && !queued[seed] {
      queued[seed] = true
      work.push(seed)
    }
  }
  let removed : FixedArray[Bool] = FixedArray::make(n, false)
  let mut removed_count = 0
  let mut cursor = 0
  while cursor < work.length() {
    let vi = work[cursor]
    cursor = cursor + 1
    if vi < 0 || vi >= n || counts[vi] > 0 {
      continue
    }
    match defs[vi] {
      Some(op) =>
        if op.pos >= 0 && op_is_removable(op.kind) && !init_values[vi] {
          removed[vi] = true
          removed_count = removed_count + 1
          for input in op_inputs(op.kind) {
            let ii = input.index
            if ii >= 0 && ii < n {
              let left = counts[ii] - 1
              counts[ii] = left
              if left == 0 && !queued[ii] {
                queued[ii] = true
                work.push(ii)
              }
            }
          }
        }
      None => ()
    }
  }
  if removed_count == 0 {
    return f
  }
  let body = filter_removed_arr(f.body, removed)
  { ..f, body, }
}

///|
fn filter_removed_arr(
  root_region : @ssa.Region,
  removed : FixedArray[Bool],
) -> @ssa.Region {
  let n = removed.length()
  let frames : Array[RebuildFrame] = [
    { region: root_region, idx: 0, ops: [], kind: RbRoot, },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.region.ops.length() {
      let done = frames.pop().unwrap()
      let rebuilt : @ssa.Region = { ..done.region, ops: done.ops, }
      match done.kind {
        RbRoot => return rebuilt
        RbBlock(pos, entry, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.Block(entry, rebuilt, out),
          })
        RbLoop(pos, entry, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.Loop(entry, rebuilt, out),
          })
        RbIfThen(pos, cond, entry, else_region, out) =>
          frames.push({
            region: else_region,
            idx: 0,
            ops: [],
            kind: RbIfElse(pos, cond, entry, rebuilt, out),
          })
        RbIfElse(pos, cond, entry, then_rebuilt, out) =>
          frames[frames.length() - 1].ops.push({
            pos,
            kind: @ssa.If(cond, entry, then_rebuilt, rebuilt, out),
          })
        RbTryBody(pos, entry, catches, delegate_skip, out) =>
          if catches.is_empty() {
            frames[frames.length() - 1].ops.push({
              pos,
              kind: @ssa.LegacyTry(entry, rebuilt, [], delegate_skip, out),
            })
          } else {
            frames.push({
              region: catches[0].region,
              idx: 0,
              ops: [],
              kind: RbTryCatch(
                pos,
                entry,
                rebuilt,
                catches,
                [],
                0,
                delegate_skip,
                out,
              ),
            })
          }
        RbTryCatch(
          pos,
          entry,
          body_rebuilt,
          catches,
          new_catches,
          ci,
          delegate_skip,
          out,
        ) => {
          new_catches.push({
            tag: catches[ci].tag,
            payload_types: catches[ci].payload_types,
            region: rebuilt,
          })
          let next_ci = ci + 1
          if next_ci < catches.length() {
            frames.push({
              region: catches[next_ci].region,
              idx: 0,
              ops: [],
              kind: RbTryCatch(
                pos, entry, body_rebuilt, catches, new_catches, next_ci, delegate_skip,
                out,
              ),
            })
          } else {
            frames[frames.length() - 1].ops.push({
              pos,
              kind: @ssa.LegacyTry(
                entry, body_rebuilt, new_catches, delegate_skip, out,
              ),
            })
          }
        }
      }
      continue
    }
    let op = frame.region.ops[frame.idx]
    frame.idx += 1
    let mut keep = true
    match op_output(op.kind) {
      Some(out) =>
        if out.index >= 0 && out.index < n && removed[out.index] {
          keep = false
        }
      None => ()
    }
    if keep {
      match op.kind {
        @ssa.Block(entry, child, out) =>
          frames.push({
            region: child,
            idx: 0,
            ops: [],
            kind: RbBlock(op.pos, entry, out),
          })
        @ssa.Loop(entry, child, out) =>
          frames.push({
            region: child,
            idx: 0,
            ops: [],
            kind: RbLoop(op.pos, entry, out),
          })
        @ssa.If(cond, entry, then_region, else_region, out) =>
          frames.push({
            region: then_region,
            idx: 0,
            ops: [],
            kind: RbIfThen(op.pos, cond, entry, else_region, out),
          })
        @ssa.LegacyTry(entry, body, catches, delegate_skip, out) =>
          frames.push({
            region: body,
            idx: 0,
            ops: [],
            kind: RbTryBody(op.pos, entry, catches, delegate_skip, out),
          })
        _ => frame.ops.push(op)
      }
    }
  }
  root_region
}
