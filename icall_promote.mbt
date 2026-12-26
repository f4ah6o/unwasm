///|
/// Step 4: 静的 indirect call promotion（pre-SSA Wasm AST rewrite）。
///
/// `table_immutable[t] && table_static_known[t]` なテーブルへの
/// `CallIndirect(typeidx, tableidx)` を、静的に既知の候補スロット
/// `(slot, func_idx)` のうち canonical シグネチャが一致するものだけを集めて
/// 直接 `Call(func_idx)` に昇格する。
///
/// 候補数 |S| が 1〜8 のときだけ書き換える:
///   - |S| == 0: 元の CallIndirect をそのまま残す（常に trap する経路を保存）。
///   - |S| >= 9: コードサイズ増を避けるため書き換えない。
///   - 1 <= |S| <= 4: `idx == k` ガード付きの線形 if-else で分岐し、不一致時は
///     元の CallIndirect にフォールバックする。
///   - 5 <= |S| <= 8: `I32LtU` による平衡二分探索木（最大深さ 4）で分岐し、
///     各葉で `idx == k` を検査して不一致時は CallIndirect にフォールバックする。
///   - ガードは決して省略しない（idx != k は OOB / 未初期化 / 型不一致 trap を
///     維持しなければならない）。
///
/// スタック安全な lower:
///   元の CallIndirect はスタック `[args..., idx]` を消費し、idx は最上位。
///   `LocalSet(tmp_idx)` で idx を一時ローカルへ退避し（スタックは `[args...]`）、
///   `If(TypeIdx(typeidx), then, else)` を使う。TypeIdx(typeidx) のブロック型は
///   関数型そのものなので params = args 型、results = 戻り値型となり、`If` は
///   入口で args をブロック引数として消費し、両枝の入口で args をスタックに
///   持つ。then 枝の `Call(func_idx)` はその args を消費して結果を残し、
///   else 枝のフォールバックは `LocalGet(tmp_idx); CallIndirect(typeidx, tableidx)`
///   で args の上に idx を積み直して元と同じ順序で呼ぶ。
///   これにより引数評価は元の順序のまま 1 回だけ、idx も 1 回だけ評価される。
///
/// 生成コードは `emit_ssa_function` で `inline_small_calls` より前に適用される。
/// そのため昇格後の直接 Call は通常の小関数インライン化の対象になる。

///|
const ICALL_PROMOTE_MAX_CANDIDATES : Int32 = 8

///|
priv struct IcallPromoteResult {
  body : FuncBody
  promoted_sites : Int32
  // 昇格サイトに現れた候補 callee の fidx（重複なし・昇順）。
  promoted_callees : Array[Int32]
}

///|
priv struct IcallPromoteState {
  mut sites : Int32
  callees : Map[Int32, Bool]
}

///|
/// テーブルが promotion 対象として不変・静的既知か。
fn icall_promote_table_eligible(plan : ModulePlan, tableidx : Int32) -> Bool {
  tableidx >= 0 &&
  tableidx.to_int() < plan.table_immutable.length() &&
  plan.table_immutable[tableidx] &&
  plan.table_static_known[tableidx] &&
  plan.table_types[tableidx] == FuncRef
}

///|
/// `CallIndirect(typeidx, tableidx)` の候補集合 S を `(slot, func_idx)` の
/// slot 昇順で返す。型一致は canonical sig_id の比較（Wasm の型検査と同じ
/// 構造的等価）で行い、生の type index 比較はしない。
fn icall_promote_candidates(
  plan : ModulePlan,
  typeidx : Int32,
  tableidx : Int32,
) -> Array[(Int32, Int32)] {
  let out : Array[(Int32, Int32)] = []
  if typeidx < 0 || typeidx >= plan.type_to_sig.length() {
    return out
  }
  if tableidx < 0 || tableidx.to_int() >= plan.table_slots.length() {
    return out
  }
  let want_sid = plan.type_to_sig[typeidx]
  let slots = plan.table_slots[tableidx]
  slots.each(fn(slot, fidx) {
    if fidx >= 0 &&
      fidx < plan.funcs.length() &&
      plan.funcs[fidx].sig_id == want_sid {
      out.push((slot, fidx))
    }
  })
  out.sort_by(fn(a, b) { a.0.compare(b.0) })
  out
}

///|
priv enum IcallFrameKind {
  IcRoot
  IcBlock(BlockType)
  IcLoop(BlockType)
  IcIfThen(BlockType, Array[Instr])
  IcIfElse(BlockType, Array[Instr])
  IcTryBody(BlockType, Array[LegacyCatch], Int32?)
  IcTryCatch(
    BlockType,
    Array[Instr],
    Array[LegacyCatch],
    Array[LegacyCatch],
    Int32,
    Int32?,
  )
}

///|
priv struct IcallFrame {
  src : Array[Instr]
  mut idx : Int32
  out : Array[Instr]
  kind : IcallFrameKind
}

///|
/// 候補 `cands[lo..hi)` のディスパッチ列を構築する。
/// - 1〜4 候補（呼び出し元で直接渡されるか、再帰の葉 `hi - lo <= 2`）は
///   slot 昇順の線形 `if-else` チェーン（単一 fallback）。
/// - 5〜8 候補は `I32LtU` で中央 slot を分割する平衡二分探索木（最大深さ 4）。
///   負の i32 や OOB index・null slot・型不一致 slot は各葉の `I32Eq` で弾かれ、
///   元の `CallIndirect(typeidx, tableidx)` へフォールバックする。
fn icall_promote_build_linear(
  cands : Array[(Int32, Int32)],
  lo : Int32,
  hi : Int32,
  tmp_idx : Int32,
  typeidx : Int32,
  tableidx : Int32,
) -> Array[Instr] {
  let mut nested : Array[Instr] = [
    LocalGet(tmp_idx),
    CallIndirect(typeidx, tableidx),
  ]
  let mut j = hi - 1
  while j >= lo {
    let (slot, fidx) = cands[j]
    nested = [
      LocalGet(tmp_idx),
      I32Const(slot),
      I32Eq,
      If(TypeIdx(typeidx), [Call(fidx)], nested),
    ]
    j -= 1
  }
  nested
}

///|
fn icall_promote_build_binary(
  cands : Array[(Int32, Int32)],
  lo : Int32,
  hi : Int32,
  tmp_idx : Int32,
  typeidx : Int32,
  tableidx : Int32,
) -> Array[Instr] {
  let count = hi - lo
  if count <= 2 {
    return icall_promote_build_linear(cands, lo, hi, tmp_idx, typeidx, tableidx)
  }
  let mid = lo + count / 2
  let split_slot = cands[mid].0
  let left = icall_promote_build_binary(
    cands, lo, mid, tmp_idx, typeidx, tableidx,
  )
  let right = icall_promote_build_binary(
    cands, mid, hi, tmp_idx, typeidx, tableidx,
  )
  [
    LocalGet(tmp_idx),
    I32Const(split_slot),
    I32LtU,
    If(TypeIdx(typeidx), left, right),
  ]
}

///|
/// `instrs` を反復走査し、promotion 可能な CallIndirect を書き換える。
/// 昇格サイトが 1 つ以上あると `st.sites` が増え、候補 callee が
/// `st.callees` に記録される。
fn icall_promote_instrs(
  plan : ModulePlan,
  instrs : Array[Instr],
  tmp_idx : Int32,
  st : IcallPromoteState,
) -> Array[Instr] {
  let frames : Array[IcallFrame] = [
    { src: instrs, idx: 0, out: Array(capacity=instrs.length()), kind: IcRoot, },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.src.length() {
      let done = frames.pop().unwrap()
      match done.kind {
        IcRoot => return done.out
        IcBlock(bt) => frames[frames.length() - 1].out.push(Block(bt, done.out))
        IcLoop(bt) => frames[frames.length() - 1].out.push(Loop(bt, done.out))
        IcIfThen(bt, else_b) =>
          frames.push({
            src: else_b,
            idx: 0,
            out: Array(capacity=else_b.length()),
            kind: IcIfElse(bt, done.out),
          })
        IcIfElse(bt, then_out) =>
          frames[frames.length() - 1].out.push(If(bt, then_out, done.out))
        IcTryBody(bt, catches, delegate) =>
          if catches.is_empty() {
            frames[frames.length() - 1].out.push(
              LegacyTry(bt, done.out, [], delegate),
            )
          } else {
            frames.push({
              src: catches[0].body,
              idx: 0,
              out: Array(capacity=catches[0].body.length()),
              kind: IcTryCatch(bt, done.out, catches, [], 0, delegate),
            })
          }
        IcTryCatch(bt, new_body, catches, new_catches, ci, delegate) => {
          new_catches.push({ tag: catches[ci].tag, body: done.out, })
          let next_ci = ci + 1
          if next_ci < catches.length() {
            frames.push({
              src: catches[next_ci].body,
              idx: 0,
              out: Array(capacity=catches[next_ci].body.length()),
              kind: IcTryCatch(
                bt, new_body, catches, new_catches, next_ci, delegate,
              ),
            })
          } else {
            frames[frames.length() - 1].out.push(
              LegacyTry(bt, new_body, new_catches, delegate),
            )
          }
        }
      }
      continue
    }
    let instr = frame.src[frame.idx]
    frame.idx += 1
    match instr {
      CallIndirect(typeidx, tableidx) =>
        if icall_promote_table_eligible(plan, tableidx) {
          let cands = icall_promote_candidates(plan, typeidx, tableidx)
          if cands.length() >= 1 &&
            cands.length() <= ICALL_PROMOTE_MAX_CANDIDATES {
            let nested = if cands.length() <= 4 {
              icall_promote_build_linear(
                cands,
                0,
                cands.length(),
                tmp_idx,
                typeidx,
                tableidx,
              )
            } else {
              icall_promote_build_binary(
                cands,
                0,
                cands.length(),
                tmp_idx,
                typeidx,
                tableidx,
              )
            }
            frame.out.push(LocalSet(tmp_idx))
            for ins in nested {
              frame.out.push(ins)
            }
            st.sites += 1
            for c in cands {
              st.callees[c.1] = true
            }
          } else {
            frame.out.push(instr)
          }
        } else {
          frame.out.push(instr)
        }
      Block(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          kind: IcBlock(bt),
        })
      Loop(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          kind: IcLoop(bt),
        })
      If(bt, then_b, else_b) =>
        frames.push({
          src: then_b,
          idx: 0,
          out: Array(capacity=then_b.length()),
          kind: IcIfThen(bt, else_b),
        })
      LegacyTry(bt, body, catches, delegate) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          kind: IcTryBody(bt, catches, delegate),
        })
      _ => frame.out.push(instr)
    }
  }
  []
}

///|
/// 1 関数分の promotion。昇格が 1 サイトも無ければ元の `FuncBody` をそのまま
/// 返す（locals も増やさない）。昇格がある場合だけ i32 の一時ローカルを
/// 末尾に 1 個追加する。全サイトで同じ一時ローカルを共有する（各サイトは
/// 使用前に必ず LocalSet するため安全）。
fn icall_promote_func(
  plan : ModulePlan,
  ft : FuncType,
  fb : FuncBody,
) -> IcallPromoteResult {
  let st : IcallPromoteState = { sites: 0, callees: Map([]), }
  let tmp_idx = ft.params.length() + fb.locals.length()
  let body = icall_promote_instrs(plan, fb.body, tmp_idx, st)
  if st.sites == 0 {
    return { body: fb, promoted_sites: 0, promoted_callees: [], }
  }
  let locals = fb.locals.copy()
  locals.push(I32)
  let callees : Array[Int32] = []
  st.callees.each(fn(k, _v) { callees.push(k) })
  callees.sort()
  {
    body: { locals, body, },
    promoted_sites: st.sites,
    promoted_callees: callees,
  }
}
