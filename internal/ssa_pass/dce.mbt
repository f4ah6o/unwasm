///|
/// Phase 9: 独立 DCE（未使用値除去）パス。
///
/// 契約（`docs/ssa/design.md` §10、§12.29）:
/// - 関数全体（block/loop/if の子領域を含む）の使用回数を数え、使用回数 0 の
///   **movable**（`op_is_removable` = 純粋・非 trap・副作用なし）な定義だけを削除する。
///   削除で新たに使用回数 0 になった入力へ再帰的に伝播する（スコープ付き）。
/// - 残すもの（削除しない）:
///   - trap し得る演算（div/rem、float→int trunc、load/table.get 等）: 結果が
///     未使用でも trap を保存する（`dce:kept-trap`）。
///   - 副作用・状態更新・制御: store/global.set/memory.grow/bulk/table 書き込み/
///     call/call_indirect（`dce:kept-effect` / `dce:kept-call`）、
///     local.set/local.tee（`dce:kept-state`）、block/loop/if/br_if
///     （`dce:kept-control`）。
///   - `Drop` は評価結果を捨てるだけで追加の効果を持たない（`op_effect(Drop)` は
///     pure）。そこで DCE は `Drop` を除去し、その入力が pure なら連鎖して削除する。
///     入力が trap/効果を持つ場合は入力の定義 op を残すため、trap・副作用は保存される。
///   - `local_inits` が参照する合成ゼロ初期化 Const（pos < 0）と状態写像の値:
///     `dce:kept-local-init`（`Func.local_inits` と 1:1 対応を壊さない）。
///   - 領域引数（`param_values`）・構造 op の出力・関数引数は定義 op を持たないため
///     そもそも削除候補にならない。`LocalGet.out` は状態値の別名であり使用では
///     ない（既存 `count_uses_region` と同じ扱い）。状態値を使う `LocalSet`/
///     `LocalTee` は op 入力として数えるため、生きた状態は削除されない。
/// - DCE 前の Verifier と DCE 後の Verifier: `simplify` が DCE の直前に
///   `@ssa.verify`（違反は `SimplifyError`）、直後に同じく `@ssa.verify` を通す。
///   不正な IR を DCE で隠さない。
/// - 独立動作: 他のパスと無関係に未使用 movable だけを削除する。OFF なら関数は
///   そのまま。既存の lower DCE（`internal/moon_backend`）は変更しない。
/// - 決定論: 定義を DFS の op 順で列挙し、削除はその順で判定する。Map の反復順に
///   依存しない。`applied` は削除した op 数、`rejected` は削除しなかった
///   未使用定義の理由別件数。
/// - 正当性: movable な op は trap せず、メモリ・global・table・呼び出し・
///   状態・制御の効果を持たないため、結果が未使用なら評価を消しても観測可能な
///   挙動（返り値・trap・副作用・順序）は変わらない。SSA 値は単一評価で、
///   削除した値を使用する op が残っていないことは使用回数 0 で保証される。
///   削除後の IR は Verifier を通す（未定義値の使用が無いことの確認）。

///|
/// 定義を DFS の op 順で列挙する（`collect_defs` と同じ集合・決定的順序）。
fn has_drop_region(root_region : @ssa.Region) -> Bool {
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      match op.kind {
        @ssa.Drop(_) => if op.pos >= 0 { return true }
        @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) => stack.push(child)
        @ssa.If(_, _, t, e, _) => {
          stack.push(e)
          stack.push(t)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for c in catches {
            stack.push(c.region)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
  false
}

///|
fn collect_def_order_arr(
  root_region : @ssa.Region,
  defs : FixedArray[@ssa.Op?],
  order : Array[Int32],
) -> Unit {
  let n = defs.length()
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
    match op_output(op.kind) {
      Some(out) =>
        if out.index >= 0 && out.index < n {
          defs[out.index] = Some(op)
          order.push(out.index)
        }
      None => ()
    }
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
/// `Drop` を透過的に除去する。SSA では値の評価は定義 op が担い、`Drop` 自身は
/// 評価結果を捨てるだけで追加の効果を持たない（`op_effect(Drop)` は pure）。
/// 効果・trap を持つ入力の定義 op は削除しないため、`Drop` を消しても
/// 観測可能な挙動は変わらない。除去した `Drop` の個数を返す。
fn strip_drops_region(root_region : @ssa.Region) -> (@ssa.Region, Int32) {
  let mut removed : Int32 = 0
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
        RbRoot => return (rebuilt, removed)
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
    match op.kind {
      @ssa.Drop(_) =>
        if op.pos >= 0 {
          removed = removed + 1
        } else {
          frame.ops.push(op)
        }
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
  (root_region, removed)
}

///|
/// 未使用だが削除しなかった定義の理由キー（`dce:<reason>`）。
fn dce_keep_reason(kind : @ssa.OpKind) -> String {
  match kind {
    @ssa.LocalSet(_, _) | @ssa.LocalTee(_, _, _) => "dce:kept-state"
    @ssa.Drop(_) => "dce:kept-effect"
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _) => "dce:kept-control"
    @ssa.BrIf(_, _, _) => "dce:kept-control"
    @ssa.Call(_, _, _, _, _, _, _)
    | @ssa.CallIndirect(_, _, _, _, _, _, _, _) => "dce:kept-call"
    @ssa.Bin(op, _, _, _) =>
      if op.may_trap() {
        "dce:kept-trap"
      } else {
        "dce:kept-effect"
      }
    @ssa.Un(op, _, _) =>
      if op.may_trap() {
        "dce:kept-trap"
      } else {
        "dce:kept-effect"
      }
    @ssa.Load(_, _, _, _)
    | @ssa.LoadLane(_, _, _, _, _, _)
    | @ssa.TableGet(_, _, _, _) => "dce:kept-trap"
    // Phase 8 atomic: load/RMW/cmpxchg/wait/notify は trap し得る。
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _) => "dce:kept-trap"
    @ssa.GlobalSet(_, _, _)
    | @ssa.Store(_, _, _, _)
    | @ssa.StoreLane(_, _, _, _, _)
    | @ssa.MemoryGrow(_, _, _)
    | @ssa.MemoryInit(_, _, _, _, _)
    | @ssa.DataDrop(_)
    | @ssa.MemoryCopy(_, _, _, _, _)
    | @ssa.MemoryFill(_, _, _, _)
    | @ssa.TableSet(_, _, _, _)
    | @ssa.TableGrow(_, _, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.ElemDrop(_)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicFence => "dce:kept-effect"
    _ => "dce:kept-effect"
  }
}

///|
fn dce_pass(f : @ssa.Func) -> RuleOutcome {
  // Drop は評価を捨てるだけの no-op（入力の効果は入力の定義 op が保持する）。
  let (body0, drops_removed) = if has_drop_region(f.body) {
    strip_drops_region(f.body)
  } else {
    (f.body, 0)
  }
  let n = f.values.length()
  let defs : FixedArray[@ssa.Op?] = FixedArray::make(n, None)
  let order : Array[Int32] = []
  collect_def_order_arr(body0, defs, order)
  let counts : FixedArray[Int32] = FixedArray::make(n, 0)
  count_uses_region_arr(body0, counts)
  let init_values : FixedArray[Bool] = FixedArray::make(n, false)
  for pair in f.local_inits {
    let idx = pair.1.index
    if idx >= 0 && idx < n {
      init_values[idx] = true
    }
  }
  let work : Array[Int32] = []
  let queued : FixedArray[Bool] = FixedArray::make(n, false)
  for vi in order {
    if vi >= 0 && vi < n && counts[vi] == 0 && !queued[vi] {
      queued[vi] = true
      work.push(vi)
    }
  }
  let removed : FixedArray[Bool] = FixedArray::make(n, false)
  let mut removed_defs : Int32 = 0
  let rejected : Map[String, Int32] = Map([])
  let mut cursor = 0
  while cursor < work.length() {
    let vi = work[cursor]
    cursor = cursor + 1
    if vi < 0 || vi >= n || counts[vi] > 0 {
      continue
    }
    match defs[vi] {
      Some(op) =>
        if op.pos < 0 || init_values[vi] {
          // 合成ゼロ初期化 Const / local_inits 参照値は削除しない。
          bump_dce_reject(rejected, "dce:kept-local-init")
        } else if op_is_removable(op.kind) {
          removed[vi] = true
          removed_defs = removed_defs + 1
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
        } else {
          bump_dce_reject(rejected, dce_keep_reason(op.kind))
        }
      None => ()
    }
  }
  let rejected_list_out = rejected_list(rejected)
  let applied = drops_removed + removed_defs
  if applied == 0 {
    return { func: f, applied: 0, rejected: rejected_list_out, }
  }
  let body = if removed_defs > 0 {
    filter_removed_arr(body0, removed)
  } else {
    body0
  }
  { func: { ..f, body, }, applied, rejected: rejected_list_out, }
}

///|
fn bump_dce_reject(rejected : Map[String, Int32], key : String) -> Unit {
  match rejected.get(key) {
    Some(n) => rejected[key] = n + 1
    None => rejected[key] = 1
  }
}
