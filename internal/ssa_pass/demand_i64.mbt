///|
/// Phase 20 (B): i64 の需要ビット解析と lower 時計画（実験的・既定 OFF）。
///
/// 位置づけ:
/// - SSA IR は変更しない。lower が参照する「i64 値のうち下位 32bit だけを
///   Int として計算してよい」計画だけを返す（expr / licm と同じ lower 時計画）。
/// - 需要は値 ID ごとの 2bit マスクで表す: bit0 = 下位 32bit、bit1 = 上位 32bit。
///   全 use の要求の和集合を取り、不動点まで反復する。
/// - 下位 32bit だけが需要され、定義が Int で再構成できる演算だけで構成される値は
///   `narrow_i64` に入る。対象: i64.const、add/sub/mul/and/or/xor、定数 shl、
///   定数 0 の shr_s/shr_u/rotl/rotr、i64.extend_i32_s/u、i64.extend8/16/32_s、
///   i64.load8/16/32_s/u（幅が同じ i32 load へ写せる）、select、local.tee。
///   各値は元の定義位置で 1 回だけ Int として評価する（複数 use でも共有）。
/// - 需要は制御の合流・ループ運搬・ブロック引数/結果を通って逆伝播する。
///   Loop の入口引数と backedge、Block/If/Try の Yield と分岐引数を同じ
///   パラメータ/結果値の需要へ結び付ける。ループ運搬値そのものは i64 のまま
///   （lower は slot へ `.to_int64()` で符号拡張して格納し、低 32bit 需要の
///   利用側は `.to_int()` で読む）なので、上位 bit を観測する use が一つでも
///   あれば需要が full になり狭小化されない。
/// - i64.store8/16/32 は値の下位 8/16/32bit だけを観測するので下位需要を
///   伝播する。i64.store（64bit）・比較・eqz・右シフト（0 以外）・除算・剰余・
///   call 引数・global.set・return・throw などは full。
/// - 動的シフト量の i64.shl は、範囲解析がシフト量を 0..31 と証明した場合だけ
///   狭める（`@rt.i32_shl` は 0..31 で i64.shl の下位 32bit と一致）。
///   証明できなければ full（`demand-i64:rejected-unknown-range`）。
/// - 副作用・trap は消さない: 狭めるのは純粋・非 trap の演算と、同じ幅の
///   i32 load へ写せる i64.load8/16/32 だけ。除算・64bit load 等は元の i64 文の
///   まま残る。i64.shl 等の定数シフト量は狭めた式へ直接埋め込み、他の参照が
///   なければ i64 定数の let を省略できる（`elide_i64`）。
/// - 決定論: ops 配列順と値 ID だけを見る。Map の反復順に依存しない。

///|
/// 適用失敗の可視化用カウンタ。すべて値（i64 値）単位で数える。
pub(all) struct DemandI64Stats {
  /// i64 型の値のうち、LocalGet の別名・合成 init を除いたもの。
  /// 関数引数・領域引数・構造出力も含む。
  i64_ops : Int32
  /// そのうち定義 opcode が狭小化可能なもの（需要の有無は問わない）。
  narrowable_ops : Int32
  /// 実際に `narrow_i64` へ入った数。
  narrowed : Int32
  /// `i32.wrap_i64` を恒等にした数。
  narrow_wraps : Int32
  /// 下位 32bit だけが観測される可変 local を Int slot として出力する数。
  narrow_state_locals : Int32
  /// 狭めたシフトの定数シフト量として let を省略した i64.const の数。
  elided_consts : Int32
  /// フル幅のまま残る i64 定義の数（i64_ops - narrowed - elided_consts）。
  remaining_bigint_ops : Int32
  /// 狭小化対象外の opcode（call 結果・64bit load・div/rem 等）。
  rejected_opcode : Int32
  /// opcode は狭小化可能だが、上位 bit を観測する use があるため full。
  rejected_use : Int32
  /// 関数引数・領域引数・構造出力など制御/境界の値で狭められないもの。
  rejected_control_flow : Int32
  /// 動的 shl のシフト量範囲が 0..31 と証明できないもの。
  rejected_unknown_range : Int32
  /// 需要が 0（未使用）のもの。
  rejected_unused : Int32
  /// 上記以外（防御的）。
  rejected_other : Int32
}

///|
/// i64 需要解析の計画。lower はこの計画に従って i64 値を Int として出力する。
pub(all) struct DemandI64Plan {
  /// 値 ID -> 定義 op（単一出力の非構造 op のみ。LocalGet は別名なので含めない）。
  defs : Map[Int32, @ssa.Op]
  /// i64 の値 ID -> その定義を Int（下位 32bit）として出力する。
  narrow_i64 : Map[Int32, Bool]
  /// i32.wrap_i64 の出力値 ID -> 入力をそのまま Int として使う（wrap を消す）。
  narrow_wrap : Map[Int32, Bool]
  /// i64.const の値 ID -> その let を出力しない（狭めたシフトのシフト量として
  /// 定数を直接埋め込んだので、他の参照がない）。
  elide_i64 : Map[Int32, Bool]
  /// i64 の可変 local のうち、状態 slot を Int として出力してよい local 添字。
  narrow_state_locals : Map[Int32, Bool]
  /// Int slot から読む状態値（領域引数・構造出力・LocalGet の別名）。
  narrow_state_values : Map[Int32, Bool]
  /// 狭めた i64 定義の数 + wrap を恒等にした数。
  applied : Int32
  /// 不適用理由キー別件数（件数 > 0 のみ、キー昇順）。
  rejected : Array[(String, Int32)]
  /// 適用失敗の内訳（可視化用）。
  stats : DemandI64Stats
}

///|
/// 値 ID -> 定義 op（単一出力の非構造 op のみ）。
pub fn DemandI64Plan::def_of(
  self : DemandI64Plan,
  v : @ssa.ValueId,
) -> @ssa.Op? {
  self.defs.get(v.index)
}

///|
/// この i64 値を Int（下位 32bit）として計算してよいか。
pub fn DemandI64Plan::narrows_i64(
  self : DemandI64Plan,
  v : @ssa.ValueId,
) -> Bool {
  match self.narrow_i64.get(v.index) {
    Some(true) => true
    _ =>
      match self.narrow_state_values.get(v.index) {
        Some(true) => true
        _ => false
      }
  }
}

///|
/// この i64 可変 local の状態 slot を Int として出力してよいか。
pub fn DemandI64Plan::narrows_state_local(
  self : DemandI64Plan,
  idx : Int32,
) -> Bool {
  match self.narrow_state_locals.get(idx) {
    Some(true) => true
    _ => false
  }
}

///|
/// この i32.wrap_i64 の結果を入力をそのまま使う Int にしてよいか。
pub fn DemandI64Plan::narrows_wrap(
  self : DemandI64Plan,
  v : @ssa.ValueId,
) -> Bool {
  match self.narrow_wrap.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
/// この i64.const の let を省略してよいか（狭めた shl が定数を直接埋め込む）。
pub fn DemandI64Plan::elides_i64(
  self : DemandI64Plan,
  v : @ssa.ValueId,
) -> Bool {
  match self.elide_i64.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
/// 統計を `(key, count)` の固定順配列で返す（CLI の `ssa_rejected` へ
/// 統計キーとして混ぜられるようにする。0 件も含む）。
pub fn DemandI64Plan::stats_entries(
  self : DemandI64Plan,
) -> Array[(String, Int32)] {
  let s = self.stats
  [
    ("demand-i64:i64-ops", s.i64_ops),
    ("demand-i64:narrowable-ops", s.narrowable_ops),
    ("demand-i64:narrowed-ops", s.narrowed),
    ("demand-i64:narrow-wraps", s.narrow_wraps),
    ("demand-i64:narrow-state-locals", s.narrow_state_locals),
    ("demand-i64:elided-consts", s.elided_consts),
    ("demand-i64:remaining-bigint-ops", s.remaining_bigint_ops),
    ("demand-i64:rejected-opcode", s.rejected_opcode),
    ("demand-i64:rejected-use", s.rejected_use),
    ("demand-i64:rejected-control-flow", s.rejected_control_flow),
    ("demand-i64:rejected-unknown-range", s.rejected_unknown_range),
    ("demand-i64:rejected-unused", s.rejected_unused),
    ("demand-i64:rejected-other", s.rejected_other),
  ]
}

///|
/// 統計を 1 行の人間向け文字列にする（デバッグ・レポート用）。
pub fn DemandI64Plan::stats_summary(self : DemandI64Plan) -> String {
  let s = self.stats
  let sb = StringBuilder()
  sb.write_string("i64_ops=\{s.i64_ops}")
  sb.write_string(" narrowable_ops=\{s.narrowable_ops}")
  sb.write_string(" narrowed=\{s.narrowed}")
  sb.write_string(" narrow_wraps=\{s.narrow_wraps}")
  sb.write_string(" narrow_state_locals=\{s.narrow_state_locals}")
  sb.write_string(" elided_consts=\{s.elided_consts}")
  sb.write_string(" remaining_bigint_ops=\{s.remaining_bigint_ops}")
  sb.write_string(" rejected_opcode=\{s.rejected_opcode}")
  sb.write_string(" rejected_use=\{s.rejected_use}")
  sb.write_string(" rejected_control_flow=\{s.rejected_control_flow}")
  sb.write_string(" rejected_unknown_range=\{s.rejected_unknown_range}")
  sb.write_string(" rejected_unused=\{s.rejected_unused}")
  sb.write_string(" rejected_other=\{s.rejected_other}")
  sb.to_string()
}

///|
fn demand_i64_zero_stats() -> DemandI64Stats {
  {
    i64_ops: 0,
    narrowable_ops: 0,
    narrowed: 0,
    narrow_wraps: 0,
    narrow_state_locals: 0,
    elided_consts: 0,
    remaining_bigint_ops: 0,
    rejected_opcode: 0,
    rejected_use: 0,
    rejected_control_flow: 0,
    rejected_unknown_range: 0,
    rejected_unused: 0,
    rejected_other: 0,
  }
}

///|
fn demand_i64_empty_plan() -> DemandI64Plan {
  {
    defs: Map([]),
    narrow_i64: Map([]),
    narrow_state_locals: Map([]),
    narrow_state_values: Map([]),
    narrow_wrap: Map([]),
    elide_i64: Map([]),
    applied: 0,
    rejected: [],
    stats: demand_i64_zero_stats(),
  }
}

///|
/// Region を DFS で走査し、単一出力の非構造 op を平坦化する。
fn demand_i64_collect_ops(region : @ssa.Region, out : Array[@ssa.Op]) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        demand_i64_collect_ops(child, out)
      @ssa.If(_, _, then_r, else_r, _) => {
        demand_i64_collect_ops(then_r, out)
        demand_i64_collect_ops(else_r, out)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        demand_i64_collect_ops(body, out)
        for c in catches {
          demand_i64_collect_ops(c.region, out)
        }
      }
      _ => out.push(op)
    }
  }
}

///|
/// 単一出力 op の定義表を作る。LocalGet は状態値の別名（新規定義ではない）ので
/// 本物の定義を上書きしないよう飛ばす。
fn demand_i64_build_defs(
  f : @ssa.Func,
  ops : Array[@ssa.Op],
) -> Map[Int32, @ssa.Op] {
  let defs : Map[Int32, @ssa.Op] = Map([])
  let n = f.values.length()
  for op in ops {
    match op.kind {
      @ssa.LocalGet(_, _) => ()
      _ =>
        match expr_single_output(op.kind) {
          Some(v) => if v.index >= 0 && v.index < n { defs[v.index] = op }
          None => ()
        }
    }
  }
  defs
}

///|
fn demand_i64_is_i64(f : @ssa.Func, v : @ssa.ValueId) -> Bool {
  v.index >= 0 && v.index < f.values.length() && f.values[v.index] == @ssa.I64
}

///|
fn demand_i64_const(defs : Map[Int32, @ssa.Op], v : @ssa.ValueId) -> Int64? {
  match defs.get(v.index) {
    Some(op) =>
      match op.kind {
        @ssa.Const(@ssa.I64(c), _) => Some(c)
        _ => None
      }
    None => None
  }
}

///|
fn demand_i64_add(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  v : @ssa.ValueId,
  bits : Int32,
) -> Bool {
  if !demand_i64_is_i64(f, v) {
    return false
  }
  let old = masks[v.index]
  let nw = old | bits
  if nw != old {
    masks[v.index] = nw
    true
  } else {
    false
  }
}

///|
fn demand_i64_full_inputs(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  kind : @ssa.OpKind,
) -> Bool {
  let mut changed = false
  for v in op_inputs(kind) {
    if demand_i64_add(f, masks, v, 3) {
      changed = true
    }
  }
  changed
}

///|
/// 分岐先の需要伝播先（Loop は params、Block/If/Try は outs）。
priv struct DemandI64Target {
  targets : Array[@ssa.ValueId]
}

///|
fn demand_i64_find_target(
  targets : Array[(Int32, DemandI64Target)],
  label : Int32,
) -> Array[@ssa.ValueId]? {
  let mut i = targets.length() - 1
  while i >= 0 {
    if targets[i].0 == label {
      return Some(targets[i].1.targets)
    }
    i = i - 1
  }
  None
}

///|
/// `from` の需要マスクを `to` へ伝播する（両方 i64 のときだけ）。
fn demand_i64_propagate(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  from : @ssa.ValueId,
  to : @ssa.ValueId,
) -> Bool {
  if !demand_i64_is_i64(f, from) {
    return false
  }
  if from.index < 0 || from.index >= masks.length() {
    return false
  }
  let m = masks[from.index]
  if m == 0 {
    return false
  }
  demand_i64_add(f, masks, to, m)
}

///|
fn demand_i64_mask_of(masks : FixedArray[Int32], v : @ssa.ValueId) -> Int32 {
  if v.index >= 0 && v.index < masks.length() {
    masks[v.index]
  } else {
    3
  }
}

///|
/// 1 演算分の i64 需要を逆伝播する。`dynamic_ok` は範囲解析がシフト量を
/// 0..31 と証明した動的 i64.shl の出力値 ID。
fn demand_i64_op(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  defs : Map[Int32, @ssa.Op],
  dynamic_ok : Map[Int32, Bool],
  kind : @ssa.OpKind,
) -> Bool {
  match kind {
    @ssa.Const(_, _) => false
    // i32.wrap_i64 は入力の下位 32bit だけを必要とする。
    @ssa.Un(@ssa.I32WrapI64, x, _) => demand_i64_add(f, masks, x, 1)
    // i64.extend_i32_s/u の入力は i32 なので i64 の需要は伝播しない。
    @ssa.Un(@ssa.I64ExtendI32S, _, _) | @ssa.Un(@ssa.I64ExtendI32U, _, _) =>
      false
    // i64.extend8_s/16_s/32_s の結果は入力の下位 32bit だけで決まる。
    // 出力が full でも入力は下位 32bit だけ需要される（full 側の lower は
    // 狭めた入力を `.to_int64()` で符号拡張して元の i64 演算へ渡す）。
    @ssa.Un(@ssa.I64Extend8S, x, out)
    | @ssa.Un(@ssa.I64Extend16S, x, out)
    | @ssa.Un(@ssa.I64Extend32S, x, out) => {
      let m = demand_i64_mask_of(masks, out)
      if m == 0 {
        false
      } else {
        demand_i64_add(f, masks, x, 1)
      }
    }
    @ssa.Bin(op, a, b, out) =>
      match op {
        @ssa.I64Add | @ssa.I64Sub | @ssa.I64Mul | @ssa.I64Xor => {
          let m = demand_i64_mask_of(masks, out)
          if m == 0 {
            false
          } else {
            // 下位 32bit の結果は両入力の下位 32bit だけで決まる。
            // full 需要なら両入力も full のまま。
            let c1 = demand_i64_add(f, masks, a, m)
            let c2 = demand_i64_add(f, masks, b, m)
            c1 || c2
          }
        }
        @ssa.I64And => {
          let m = demand_i64_mask_of(masks, out)
          if m == 0 {
            false
          } else {
            // Soundness: if one operand is a constant whose upper 32 bits are
            // all 0, then (x.to_int().to_int64() & c) === (x & c) for all 64-bit
            // x because upper bits are masked to 0 regardless of sign-extension.
            let b_zero_hi = match demand_i64_const(defs, b) {
              Some(c) => c.reinterpret_as_uint64() >> 32 == 0UL
              None => false
            }
            let a_zero_hi = match demand_i64_const(defs, a) {
              Some(c) => c.reinterpret_as_uint64() >> 32 == 0UL
              None => false
            }
            let c1 = demand_i64_add(f, masks, a, if b_zero_hi { 1 } else { m })
            let c2 = demand_i64_add(
              f,
              masks,
              b,
              if !b_zero_hi && a_zero_hi {
                1
              } else {
                m
              },
            )
            c1 || c2
          }
        }
        @ssa.I64Or => {
          let m = demand_i64_mask_of(masks, out)
          if m == 0 {
            false
          } else {
            // Soundness: if one operand is a constant whose upper 32 bits are
            // all 1 (0xFFFFFFFF), then (x.to_int().to_int64() | c) === (x | c)
            // for all 64-bit x because upper bits are forced to 1 regardless of
            // sign-extension.
            let b_ones_hi = match demand_i64_const(defs, b) {
              Some(c) => c.reinterpret_as_uint64() >> 32 == 0xFFFF_FFFFUL
              None => false
            }
            let a_ones_hi = match demand_i64_const(defs, a) {
              Some(c) => c.reinterpret_as_uint64() >> 32 == 0xFFFF_FFFFUL
              None => false
            }
            let c1 = demand_i64_add(f, masks, a, if b_ones_hi { 1 } else { m })
            let c2 = demand_i64_add(
              f,
              masks,
              b,
              if !b_ones_hi && a_ones_hi {
                1
              } else {
                m
              },
            )
            c1 || c2
          }
        }
        @ssa.I64Shl => {
          let m = demand_i64_mask_of(masks, out)
          if m == 0 {
            false
          } else {
            match demand_i64_const(defs, b) {
              Some(c) => {
                let s = c.to_int() & 63
                let need = if s < 32 {
                  // 下位 32bit は入力の下位 32bit だけで決まる。
                  // 上位需要があれば full のまま。
                  m
                } else {
                  // 左 32〜63: 結果の非零ビットは入力の下位 32bit からのみ出る。
                  // 下位需要なら結果は 0（`a & 0`）、full 需要でも入力は下位だけ。
                  1
                }
                let c1 = demand_i64_add(f, masks, a, need)
                // シフト量 b は full のまま（狭めた shl が定数を埋め込む場合は
                // mark_uses 側で参照されない）。
                let c2 = demand_i64_add(f, masks, b, 3)
                c1 || c2
              }
              None =>
                if dynamic_ok.get(out.index) == Some(true) && m == 1 {
                  // シフト量が 0..31 と証明済み: 下位 32bit は i32 shl と同じ。
                  let c1 = demand_i64_add(f, masks, a, 1)
                  let c2 = demand_i64_add(f, masks, b, 3)
                  c1 || c2
                } else {
                  // 範囲不明、または上位需要あり: 安全に狭められない。
                  let c1 = demand_i64_add(f, masks, a, 3)
                  let c2 = demand_i64_add(f, masks, b, 3)
                  c1 || c2
                }
            }
          }
        }
        @ssa.I64ShrS | @ssa.I64ShrU | @ssa.I64Rotl | @ssa.I64Rotr => {
          let m = demand_i64_mask_of(masks, out)
          if m == 0 {
            false
          } else {
            match demand_i64_const(defs, b) {
              Some(c) if (c.to_int() & 63) == 0 => {
                // シフト量 0（mod 64）は恒等。
                let c1 = demand_i64_add(f, masks, a, m)
                let c2 = demand_i64_add(f, masks, b, 3)
                c1 || c2
              }
              _ => demand_i64_full_inputs(f, masks, kind)
            }
          }
        }
        _ => demand_i64_full_inputs(f, masks, kind)
      }
    // select は両辺を評価済み。結果の需要はそのまま両辺へ伝播する。
    @ssa.Select(_cond, a, b, out) => {
      let m = demand_i64_mask_of(masks, out)
      if m == 0 {
        false
      } else {
        let c1 = demand_i64_add(f, masks, a, m)
        let c2 = demand_i64_add(f, masks, b, m)
        c1 || c2
      }
    }
    // LocalGet は状態値の別名。LocalSet は状態値をそのまま指すので、需要は
    // 値 ID 自体の use から伝播する（ここで full を強制しない）。
    @ssa.LocalGet(_, _) | @ssa.LocalSet(_, _) => false
    // local.tee の結果は値の別名。需要は値へ伝播する。
    @ssa.LocalTee(_, v, out) => {
      let m = demand_i64_mask_of(masks, out)
      if m == 0 {
        false
      } else {
        demand_i64_add(f, masks, v, m)
      }
    }
    // Drop は値を観測しない。
    @ssa.Drop(_) => false
    // 部分 store は値の下位 8/16/32bit だけを観測する。
    @ssa.Store(sk, _memarg, _addr, val) =>
      match sk {
        @ssa.I64Store8 | @ssa.I64Store16 | @ssa.I64Store32 =>
          demand_i64_add(f, masks, val, 1)
        _ => demand_i64_full_inputs(f, masks, kind)
      }
    // load のアドレスは i32、出力は定義側。i64 の入力はない。
    @ssa.Load(_, _, _, _) => false
    _ => demand_i64_full_inputs(f, masks, kind)
  }
}

///|
/// 領域を走査して需要を逆伝播する。`targets` は外側のラベル -> 伝播先、
/// `result_ids` はこの領域の結果値（関数本体は空 = 関数結果を full にする）。
fn demand_i64_step_region(
  f : @ssa.Func,
  region : @ssa.Region,
  masks : FixedArray[Int32],
  defs : Map[Int32, @ssa.Op],
  dynamic_ok : Map[Int32, Bool],
  targets : Array[(Int32, DemandI64Target)],
  result_ids : Array[@ssa.ValueId],
) -> Bool {
  let mut changed = false
  for op in region.ops {
    match op.kind {
      @ssa.Block(entry, child, outs) => {
        for i, pv in child.param_values {
          if i < entry.length() && demand_i64_propagate(f, masks, pv, entry[i]) {
            changed = true
          }
        }
        let next = targets.copy()
        match child.label {
          Some(label) => next.push((label.index, { targets: outs, }))
          None => ()
        }
        if demand_i64_step_region(f, child, masks, defs, dynamic_ok, next, outs) {
          changed = true
        }
      }
      @ssa.Loop(entry, child, outs) => {
        for i, pv in child.param_values {
          if i < entry.length() && demand_i64_propagate(f, masks, pv, entry[i]) {
            changed = true
          }
        }
        let next = targets.copy()
        match child.label {
          Some(label) =>
            next.push((label.index, { targets: child.param_values, }))
          None => ()
        }
        if demand_i64_step_region(f, child, masks, defs, dynamic_ok, next, outs) {
          changed = true
        }
      }
      @ssa.If(_cond, entry, then_r, else_r, outs) => {
        for arm in [then_r, else_r] {
          for i, pv in arm.param_values {
            if i < entry.length() &&
              demand_i64_propagate(f, masks, pv, entry[i]) {
              changed = true
            }
          }
        }
        let next = targets.copy()
        match then_r.label {
          Some(label) => next.push((label.index, { targets: outs, }))
          None => ()
        }
        match else_r.label {
          Some(label) =>
            if then_r.label != else_r.label {
              next.push((label.index, { targets: outs, }))
            }
          None => ()
        }
        if demand_i64_step_region(
            f, then_r, masks, defs, dynamic_ok, next, outs,
          ) {
          changed = true
        }
        if demand_i64_step_region(
            f, else_r, masks, defs, dynamic_ok, next, outs,
          ) {
          changed = true
        }
      }
      @ssa.LegacyTry(entry, body, catches, _, outs) => {
        for i, pv in body.param_values {
          if i < entry.length() && demand_i64_propagate(f, masks, pv, entry[i]) {
            changed = true
          }
        }
        let next = targets.copy()
        match body.label {
          Some(label) => next.push((label.index, { targets: outs, }))
          None => ()
        }
        if demand_i64_step_region(f, body, masks, defs, dynamic_ok, next, outs) {
          changed = true
        }
        for c in catches {
          for i, pv in c.region.param_values {
            if i < entry.length() &&
              demand_i64_propagate(f, masks, pv, entry[i]) {
              changed = true
            }
          }
          let next_c = targets.copy()
          match c.region.label {
            Some(label) => next_c.push((label.index, { targets: outs, }))
            None => ()
          }
          if demand_i64_step_region(
              f,
              c.region,
              masks,
              defs,
              dynamic_ok,
              next_c,
              outs,
            ) {
            changed = true
          }
        }
      }
      @ssa.BrIf(_cond, target, args) =>
        match target {
          @ssa.Function =>
            for v in args {
              if demand_i64_add(f, masks, v, 3) {
                changed = true
              }
            }
          @ssa.Label(label) =>
            match demand_i64_find_target(targets, label.index) {
              Some(dest) =>
                for i, v in args {
                  if i < dest.length() &&
                    demand_i64_propagate(f, masks, dest[i], v) {
                    changed = true
                  }
                }
              None =>
                for v in args {
                  if demand_i64_add(f, masks, v, 3) {
                    changed = true
                  }
                }
            }
        }
      _ =>
        if demand_i64_op(f, masks, defs, dynamic_ok, op.kind) {
          changed = true
        }
    }
  }
  match region.term {
    @ssa.Yield(args) =>
      if result_ids.length() == 0 {
        // 関数本体の Yield は関数結果 = 上位 bit まで観測される。
        for v in args {
          if demand_i64_add(f, masks, v, 3) {
            changed = true
          }
        }
      } else {
        for i, v in args {
          if i < result_ids.length() &&
            demand_i64_propagate(f, masks, result_ids[i], v) {
            changed = true
          }
        }
      }
    @ssa.Return(args) | @ssa.Throw(_, _, args) =>
      for v in args {
        if demand_i64_add(f, masks, v, 3) {
          changed = true
        }
      }
    @ssa.Br(label, args) =>
      match demand_i64_find_target(targets, label.index) {
        Some(dest) =>
          for i, v in args {
            if i < dest.length() && demand_i64_propagate(f, masks, dest[i], v) {
              changed = true
            }
          }
        None =>
          for v in args {
            if demand_i64_add(f, masks, v, 3) {
              changed = true
            }
          }
      }
    @ssa.BrTable(_index, br_targets, args) =>
      for target in br_targets {
        match target {
          @ssa.Function =>
            for v in args {
              if demand_i64_add(f, masks, v, 3) {
                changed = true
              }
            }
          @ssa.Label(label) =>
            match demand_i64_find_target(targets, label.index) {
              Some(dest) =>
                for i, v in args {
                  if i < dest.length() &&
                    demand_i64_propagate(f, masks, dest[i], v) {
                    changed = true
                  }
                }
              None =>
                for v in args {
                  if demand_i64_add(f, masks, v, 3) {
                    changed = true
                  }
                }
            }
        }
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
  changed
}

///|
/// 下位 32bit の結果を Int 式で再構成できる i64 演算か。
fn demand_i64_narrowable(
  kind : @ssa.OpKind,
  defs : Map[Int32, @ssa.Op],
  dynamic_ok : Map[Int32, Bool],
  out_index : Int32,
) -> Bool {
  match kind {
    @ssa.Const(@ssa.I64(_), _) => true
    @ssa.Bin(op, _, b, _) =>
      match op {
        @ssa.I64Add
        | @ssa.I64Sub
        | @ssa.I64Mul
        | @ssa.I64And
        | @ssa.I64Or
        | @ssa.I64Xor => true
        @ssa.I64Shl =>
          match demand_i64_const(defs, b) {
            Some(_) => true
            None => dynamic_ok.get(out_index) == Some(true)
          }
        @ssa.I64ShrS | @ssa.I64ShrU | @ssa.I64Rotl | @ssa.I64Rotr =>
          match demand_i64_const(defs, b) {
            Some(c) => (c.to_int() & 63) == 0
            None => false
          }
        _ => false
      }
    @ssa.Un(@ssa.I64ExtendI32S, _, _)
    | @ssa.Un(@ssa.I64ExtendI32U, _, _)
    | @ssa.Un(@ssa.I64Extend8S, _, _)
    | @ssa.Un(@ssa.I64Extend16S, _, _)
    | @ssa.Un(@ssa.I64Extend32S, _, _) => true
    @ssa.Load(kind, _, _, _) =>
      match kind {
        @ssa.I64Load8S
        | @ssa.I64Load8U
        | @ssa.I64Load16S
        | @ssa.I64Load16U
        | @ssa.I64Load32S
        | @ssa.I64Load32U => true
        _ => false
      }
    @ssa.Select(_, _, _, _) => true
    @ssa.LocalTee(_, _, _) => true
    _ => false
  }
}

///|
/// 全 op・終端の use を 1 回走査し、生成コードから実際に参照される値を
/// `referenced` に立てる。狭めたシフトの右辺（定数シフト量）だけは、
/// lower が定数値を直接埋め込むので参照しない。動的シフト量は参照する。
fn demand_i64_mark_uses(
  region : @ssa.Region,
  narrow_i64 : Map[Int32, Bool],
  defs : Map[Int32, @ssa.Op],
  referenced : FixedArray[Bool],
) -> Unit {
  let mark = fn(v : @ssa.ValueId) {
    if v.index >= 0 && v.index < referenced.length() {
      referenced[v.index] = true
    }
  }
  for op in region.ops {
    match op.kind {
      @ssa.Block(entry, child, _) | @ssa.Loop(entry, child, _) => {
        for v in entry {
          mark(v)
        }
        demand_i64_mark_uses(child, narrow_i64, defs, referenced)
      }
      @ssa.If(cond, entry, then_r, else_r, _) => {
        mark(cond)
        for v in entry {
          mark(v)
        }
        demand_i64_mark_uses(then_r, narrow_i64, defs, referenced)
        demand_i64_mark_uses(else_r, narrow_i64, defs, referenced)
      }
      @ssa.LegacyTry(entry, body, catches, _, _) => {
        for v in entry {
          mark(v)
        }
        demand_i64_mark_uses(body, narrow_i64, defs, referenced)
        for c in catches {
          demand_i64_mark_uses(c.region, narrow_i64, defs, referenced)
        }
      }
      @ssa.Bin(op, a, b, out) =>
        if narrow_i64.get(out.index) == Some(true) &&
          demand_i64_const(defs, b) is Some(_) {
          match op {
            @ssa.I64Shl
            | @ssa.I64ShrS
            | @ssa.I64ShrU
            | @ssa.I64Rotl
            | @ssa.I64Rotr => mark(a)
            _ => {
              mark(a)
              mark(b)
            }
          }
        } else {
          mark(a)
          mark(b)
        }
      _ =>
        for v in op_inputs(op.kind) {
          mark(v)
        }
    }
  }
  match region.term {
    @ssa.Yield(args)
    | @ssa.Return(args)
    | @ssa.Br(_, args)
    | @ssa.Throw(_, _, args)
    | @ssa.BrTable(_, _, args) =>
      for v in args {
        mark(v)
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
}

///|
/// 関数引数・領域引数・構造出力（制御/境界の値）を `flags` に立てる。
fn demand_i64_mark_control(
  region : @ssa.Region,
  flags : FixedArray[Bool],
) -> Unit {
  let mark = fn(v : @ssa.ValueId) {
    if v.index >= 0 && v.index < flags.length() {
      flags[v.index] = true
    }
  }
  for pv in region.param_values {
    mark(pv)
  }
  for op in region.ops {
    match op.kind {
      @ssa.Block(_, child, outs) | @ssa.Loop(_, child, outs) => {
        for v in outs {
          mark(v)
        }
        demand_i64_mark_control(child, flags)
      }
      @ssa.If(_, _, then_r, else_r, outs) => {
        for v in outs {
          mark(v)
        }
        demand_i64_mark_control(then_r, flags)
        demand_i64_mark_control(else_r, flags)
      }
      @ssa.LegacyTry(_, body, catches, _, outs) => {
        for v in outs {
          mark(v)
        }
        demand_i64_mark_control(body, flags)
        for c in catches {
          demand_i64_mark_control(c.region, flags)
        }
      }
      _ => ()
    }
  }
}

///|
/// 可変 local の状態値がすべて下位 32bit 需要に収まっているか検査する。
fn demand_i64_state_local_ok(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  region : @ssa.Region,
  ok : Map[Int32, Bool],
) -> Unit {
  let low = fn(v : @ssa.ValueId) -> Bool {
    demand_i64_is_i64(f, v) &&
    v.index >= 0 &&
    v.index < masks.length() &&
    (masks[v.index] & 2) == 0
  }
  let n_state = f.mutable_locals.length()
  // 領域の状態引数。
  for i, pv in region.param_values {
    if i >= region.value_param_count {
      let j = i - region.value_param_count
      if j < n_state {
        let idx = f.mutable_locals[j]
        if !low(pv) {
          ok[idx] = false
        }
      }
    }
  }
  for op in region.ops {
    match op.kind {
      @ssa.LocalSet(idx, v) | @ssa.LocalTee(idx, v, _) =>
        if ok.get(idx) == Some(true) && !low(v) {
          ok[idx] = false
        }
      @ssa.LocalGet(idx, out) =>
        if ok.get(idx) == Some(true) && !low(out) {
          ok[idx] = false
        }
      @ssa.Block(_, child, outs) | @ssa.Loop(_, child, outs) => {
        let vrc = child.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state {
            let idx = f.mutable_locals[k]
            if ok.get(idx) == Some(true) && !low(outs[j]) {
              ok[idx] = false
            }
          }
        }
        demand_i64_state_local_ok(f, masks, child, ok)
      }
      @ssa.If(_, _, then_r, else_r, outs) => {
        let vrc = then_r.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state {
            let idx = f.mutable_locals[k]
            if ok.get(idx) == Some(true) && !low(outs[j]) {
              ok[idx] = false
            }
          }
        }
        demand_i64_state_local_ok(f, masks, then_r, ok)
        demand_i64_state_local_ok(f, masks, else_r, ok)
      }
      @ssa.LegacyTry(_, body, catches, _, outs) => {
        let vrc = body.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state {
            let idx = f.mutable_locals[k]
            if ok.get(idx) == Some(true) && !low(outs[j]) {
              ok[idx] = false
            }
          }
        }
        demand_i64_state_local_ok(f, masks, body, ok)
        for c in catches {
          demand_i64_state_local_ok(f, masks, c.region, ok)
        }
      }
      _ => ()
    }
  }
}

///|
/// 有効な Int slot local の状態値（領域引数・構造出力・LocalGet の別名）を
/// `values` に集める。関数引数は i64 のまま（利用側で `.to_int()`）なので含めない。
fn demand_i64_collect_state_values(
  f : @ssa.Func,
  region : @ssa.Region,
  ok : Map[Int32, Bool],
  values : Map[Int32, Bool],
) -> Unit {
  let n_state = f.mutable_locals.length()
  let n_params = f.params.length()
  for i, pv in region.param_values {
    if i >= region.value_param_count {
      let j = i - region.value_param_count
      if j < n_state &&
        ok.get(f.mutable_locals[j]) == Some(true) &&
        pv.index >= n_params {
        values[pv.index] = true
      }
    }
  }
  for op in region.ops {
    match op.kind {
      @ssa.LocalGet(idx, out) =>
        if ok.get(idx) == Some(true) && out.index >= n_params {
          values[out.index] = true
        }
      @ssa.Block(_, child, outs) | @ssa.Loop(_, child, outs) => {
        let vrc = child.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state && ok.get(f.mutable_locals[k]) == Some(true) {
            values[outs[j].index] = true
          }
        }
        demand_i64_collect_state_values(f, child, ok, values)
      }
      @ssa.If(_, _, then_r, else_r, outs) => {
        let vrc = then_r.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state && ok.get(f.mutable_locals[k]) == Some(true) {
            values[outs[j].index] = true
          }
        }
        demand_i64_collect_state_values(f, then_r, ok, values)
        demand_i64_collect_state_values(f, else_r, ok, values)
      }
      @ssa.LegacyTry(_, body, catches, _, outs) => {
        let vrc = body.value_result_count
        for j = vrc; j < outs.length(); j = j + 1 {
          let k = j - vrc
          if k < n_state && ok.get(f.mutable_locals[k]) == Some(true) {
            values[outs[j].index] = true
          }
        }
        demand_i64_collect_state_values(f, body, ok, values)
        for c in catches {
          demand_i64_collect_state_values(f, c.region, ok, values)
        }
      }
      _ => ()
    }
  }
}

///|
/// i64 の需要ビット計画を求める（IR は変更しない）。
/// `enable == false` なら空の計画を返し、lower の生成コードは従来と一致する。
pub fn plan_demand_i64(f : @ssa.Func, enable : Bool) -> DemandI64Plan {
  if !enable {
    return demand_i64_empty_plan()
  }
  let n = f.values.length()
  let ops : Array[@ssa.Op] = []
  demand_i64_collect_ops(f.body, ops)
  let defs = demand_i64_build_defs(f, ops)
  let rejected : Map[String, Int32] = Map([])
  let reject = fn(key : String) {
    match rejected.get(key) {
      Some(c) => rejected[key] = c + 1
      None => rejected[key] = 1
    }
  }
  // 動的シフト量の i64.shl について、範囲解析がシフト量を 0..31 と証明できるか。
  // 候補が無ければ範囲解析を呼ばない。
  let dynamic_shl : Array[(Int32, @ssa.ValueId)] = []
  for op in ops {
    match op.kind {
      @ssa.Bin(@ssa.I64Shl, _, b, out) =>
        match demand_i64_const(defs, b) {
          Some(_) => ()
          None => dynamic_shl.push((out.index, b))
        }
      _ => ()
    }
  }
  let dynamic_ok : Map[Int32, Bool] = Map([])
  if dynamic_shl.length() > 0 {
    let ranges = analyze_ranges(f)
    for entry in dynamic_shl {
      match ranges.get(entry.1) {
        Some(fact) => if fact.umax <= 31UL { dynamic_ok[entry.0] = true }
        None => ()
      }
    }
  }
  // 需要マスクの不動点。各 i64 値は bit0/bit1 を高々 1 回ずつ立てるだけなので、
  // 変化の回数は 2 * n 以下。上限は安全マージン込みで、超えたら狭めない。
  let masks = FixedArray::make(n, 0)
  let max_iters = 2 * n + 8
  let mut changed = true
  let mut iter = 0
  let no_targets : Array[(Int32, DemandI64Target)] = []
  let no_results : Array[@ssa.ValueId] = []
  while changed && iter < max_iters {
    changed = demand_i64_step_region(
      f,
      f.body,
      masks,
      defs,
      dynamic_ok,
      no_targets,
      no_results,
    )
    iter = iter + 1
  }
  if changed {
    // 収束しなかった（通常は起こらない）。安全側として何も狭めない。
    return {
      ..demand_i64_empty_plan(),
      defs,
      rejected: [("demand-i64:not-converged", 1)],
    }
  }
  let narrow_i64 : Map[Int32, Bool] = Map([])
  for op in ops {
    if op.pos < 0 {
      // 合成ゼロ初期化 Const は通常の i64 文として残す。
      continue
    }
    match expr_single_output(op.kind) {
      Some(out) =>
        if demand_i64_is_i64(f, out) &&
          masks[out.index] == 1 &&
          demand_i64_narrowable(op.kind, defs, dynamic_ok, out.index) {
          narrow_i64[out.index] = true
        }
      None => ()
    }
  }
  // 下位 32bit だけが観測される可変 local は、状態 slot を Int として持つ。
  // これによりループ運搬の i64 値でも反復ごとの Int<->i64 変換が消える。
  let state_ok : Map[Int32, Bool] = Map([])
  for idx in f.mutable_locals {
    state_ok[idx] = true
  }
  for entry in f.local_inits {
    let (idx, vid) = entry
    if state_ok.get(idx) == Some(true) &&
      !(demand_i64_is_i64(f, vid) &&
      vid.index >= 0 &&
      vid.index < n &&
      (masks[vid.index] & 2) == 0) {
      state_ok[idx] = false
    }
  }
  demand_i64_state_local_ok(f, masks, f.body, state_ok)
  let narrow_state_locals : Map[Int32, Bool] = Map([])
  let mut narrow_state_count = 0
  for idx in f.mutable_locals {
    if state_ok.get(idx) == Some(true) {
      narrow_state_locals[idx] = true
      narrow_state_count = narrow_state_count + 1
    }
  }
  let narrow_state_values : Map[Int32, Bool] = Map([])
  if narrow_state_count > 0 {
    demand_i64_collect_state_values(f, f.body, state_ok, narrow_state_values)
  }
  let narrows_any = fn(v : @ssa.ValueId) -> Bool {
    narrow_i64.get(v.index) == Some(true) ||
    narrow_state_values.get(v.index) == Some(true)
  }
  let narrow_wrap : Map[Int32, Bool] = Map([])
  let mut applied = 0
  narrow_i64.each(fn(_k, _v) { applied = applied + 1 })
  for op in ops {
    match op.kind {
      @ssa.Un(@ssa.I32WrapI64, x, out) =>
        if demand_i64_is_i64(f, x) && narrows_any(x) {
          narrow_wrap[out.index] = true
          applied = applied + 1
        } else {
          let m = if x.index >= 0 && x.index < n { masks[x.index] } else { 3 }
          if (m & 2) != 0 {
            reject("demand-i64:upper-demanded")
          } else if m == 0 {
            reject("demand-i64:unused")
          } else {
            match defs.get(x.index) {
              Some(d) =>
                if demand_i64_narrowable(d.kind, defs, dynamic_ok, x.index) {
                  reject("demand-i64:not-narrowed")
                } else {
                  reject("demand-i64:unsupported")
                }
              None => reject("demand-i64:leaf")
            }
          }
        }
      _ => ()
    }
  }
  // 狭めたシフトの定数シフト量としてだけ使われる i64.const は let を省く。
  let referenced = FixedArray::make(n, false)
  demand_i64_mark_uses(f.body, narrow_i64, defs, referenced)
  let elide_i64 : Map[Int32, Bool] = Map([])
  for op in ops {
    match op.kind {
      @ssa.Const(@ssa.I64(_), out) =>
        if op.pos >= 0 &&
          narrow_i64.get(out.index) != Some(true) &&
          out.index >= 0 &&
          out.index < n &&
          !referenced[out.index] {
          elide_i64[out.index] = true
        }
      _ => ()
    }
  }
  // 適用失敗の統計。値単位で数え、合計が i64_ops に一致するようにする。
  let control = FixedArray::make(n, false)
  for i = 0; i < f.params.length() && i < n; i = i + 1 {
    control[i] = true
  }
  demand_i64_mark_control(f.body, control)
  let mut i64_ops = 0
  let mut narrowable_ops = 0
  let mut narrowed = 0
  let mut elided_consts = 0
  let mut rejected_opcode = 0
  let mut rejected_use = 0
  let mut rejected_control_flow = 0
  let mut rejected_unknown_range = 0
  let mut rejected_unused = 0
  for i = 0; i < n; i = i + 1 {
    if f.values[i] != @ssa.I64 {
      continue
    }
    let m = masks[i]
    if control[i] {
      i64_ops = i64_ops + 1
      if narrow_state_values.get(i) == Some(true) {
        narrowed = narrowed + 1
      } else if m == 0 {
        rejected_unused = rejected_unused + 1
      } else {
        rejected_control_flow = rejected_control_flow + 1
      }
      continue
    }
    match defs.get(i) {
      Some(op) => {
        if op.pos < 0 {
          continue
        }
        i64_ops = i64_ops + 1
        let ok = demand_i64_narrowable(op.kind, defs, dynamic_ok, i)
        if ok {
          narrowable_ops = narrowable_ops + 1
        }
        if narrow_i64.get(i) == Some(true) {
          narrowed = narrowed + 1
        } else if elide_i64.get(i) == Some(true) {
          elided_consts = elided_consts + 1
        } else if m == 0 {
          rejected_unused = rejected_unused + 1
        } else if ok {
          rejected_use = rejected_use + 1
        } else {
          let unknown_range = match op.kind {
            @ssa.Bin(@ssa.I64Shl, _, b, out) =>
              match demand_i64_const(defs, b) {
                Some(_) => false
                None => dynamic_ok.get(out.index) != Some(true)
              }
            _ => false
          }
          if unknown_range {
            rejected_unknown_range = rejected_unknown_range + 1
          } else {
            rejected_opcode = rejected_opcode + 1
          }
        }
      }
      None => {
        i64_ops = i64_ops + 1
        if m == 0 {
          rejected_unused = rejected_unused + 1
        } else {
          rejected_opcode = rejected_opcode + 1
        }
      }
    }
  }
  let stats : DemandI64Stats = {
    i64_ops,
    narrowable_ops,
    narrowed,
    narrow_wraps: narrow_wrap.length(),
    narrow_state_locals: narrow_state_count,
    elided_consts,
    remaining_bigint_ops: i64_ops - narrowed - elided_consts,
    rejected_opcode,
    rejected_use,
    rejected_control_flow,
    rejected_unknown_range,
    rejected_unused,
    rejected_other: 0,
  }
  {
    defs,
    narrow_i64,
    narrow_state_locals,
    narrow_state_values,
    narrow_wrap,
    elide_i64,
    applied,
    rejected: rejected_list(rejected),
    stats,
  }
}
