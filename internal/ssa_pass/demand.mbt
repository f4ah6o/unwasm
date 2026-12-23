///|
/// Phase 19 Agent A: 需要ビット・需要レーン解析と表現選択（実験的・既定 OFF）。
///
/// 位置づけ:
/// - SSA IR は変更しない。lower が参照する「スカラー表現へ狭めてよい値」の
///   計画だけを返す（expr / licm と同じ lower 時計画）。`demand_pass` は同じ
///   計画を数え、適用件数と拒否理由だけを統計へ出す。
/// - i64 の需要は 32bit 単位の粗いマスク（下位 32bit / 上位 32bit）で表す。
///   下位 32bit だけが需要され、定義が安全に狭められる演算（i64.const、
///   add/sub/mul/and/or/xor、定数 shift、extend_i32_s/u）なら Int 式へ狭める。
///   上位ビットを使う use が 1 つでもあれば元の i64 計算を維持する。
/// - v128 の需要は i32x4 / f32x4 の 4 レーン（4bit マスク）で表す。
///   extract_lane を起点に、splat / replace_lane / i32x4.add/sub/mul /
///   f32x4.add/sub/mul/div / v128.const の連鎖だけをスカラー式へ狭める。
///   4 レーンすべてが必要、または対応外の use があれば従来の v128 表現。
/// - Region の入口値・出口値・分岐引数・local/global/呼び出し/メモリは
///   すべて全需要として扱う（ループ運搬値へ部分的表現を持ち込まない）。
/// - 決定論: ops 配列順と値 ID 昇順のみ。Map の反復順に依存しない。

///|
/// 需要解析の結果。lower はこの計画に従って式を生成する。
pub(all) struct DemandPlan {
  /// 値 ID -> 定義 op（単一出力の非構造 op のみ）。
  defs : Map[Int32, @ssa.Op]
  /// i64 の値を Int 式として計算し直す（通常の let を出さない）。
  narrow_i64 : Map[Int32, Bool]
  /// i32.wrap_i64 の結果を、入力の狭い Int 式で置き換える。
  narrow_wrap : Map[Int32, Bool]
  /// v128 の値を必要なレーンだけのスカラー式で計算し直す。
  lane_vec : Map[Int32, Bool]
  /// extract_lane の結果値 -> 起点レーン（スカラー式で置き換える）。
  lane_root : Map[Int32, Int32]
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
pub fn DemandPlan::def_of(self : DemandPlan, v : @ssa.ValueId) -> @ssa.Op? {
  self.defs.get(v.index)
}

///|
pub fn DemandPlan::narrows_i64(self : DemandPlan, v : @ssa.ValueId) -> Bool {
  match self.narrow_i64.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
pub fn DemandPlan::narrows_wrap(self : DemandPlan, v : @ssa.ValueId) -> Bool {
  match self.narrow_wrap.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
pub fn DemandPlan::scalarizes_vec(self : DemandPlan, v : @ssa.ValueId) -> Bool {
  match self.lane_vec.get(v.index) {
    Some(true) => true
    _ => false
  }
}

///|
pub fn DemandPlan::extract_lane_of(
  self : DemandPlan,
  v : @ssa.ValueId,
) -> Int32? {
  self.lane_root.get(v.index)
}

///|
fn demand_empty_plan() -> DemandPlan {
  {
    defs: Map([]),
    narrow_i64: Map([]),
    narrow_wrap: Map([]),
    lane_vec: Map([]),
    lane_root: Map([]),
    applied: 0,
    rejected: [],
  }
}

///|
/// Region を DFS で走査し、単一出力の非構造 op を平坦化する。
fn demand_collect_ops(region : @ssa.Region, out : Array[@ssa.Op]) -> Unit {
  for op in region.ops {
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        demand_collect_ops(child, out)
      @ssa.If(_, _, then_r, else_r, _) => {
        demand_collect_ops(then_r, out)
        demand_collect_ops(else_r, out)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        demand_collect_ops(body, out)
        for c in catches {
          demand_collect_ops(c.region, out)
        }
      }
      _ => out.push(op)
    }
  }
}

///|
fn demand_build_defs(
  f : @ssa.Func,
  ops : Array[@ssa.Op],
) -> Map[Int32, @ssa.Op] {
  let defs : Map[Int32, @ssa.Op] = Map([])
  let n = f.values.length()
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) => if v.index >= 0 && v.index < n { defs[v.index] = op }
      None => ()
    }
  }
  defs
}

///|
fn demand_const_i64(defs : Map[Int32, @ssa.Op], v : @ssa.ValueId) -> Int64? {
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
  if v.index < 0 || v.index >= f.values.length() {
    return false
  }
  if f.values[v.index] != @ssa.I64 {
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
/// 1 演算分の i64 需要を逆伝播する。`masks` は値 ID -> 需要マスク
/// （bit0 = 下位 32bit、bit1 = 上位 32bit）。
fn demand_i64_op(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  defs : Map[Int32, @ssa.Op],
  kind : @ssa.OpKind,
) -> Bool {
  match kind {
    @ssa.Const(_, _) => false
    // i32.wrap_i64 は入力の下位 32bit だけを必要とする。
    @ssa.Un(@ssa.I32WrapI64, x, _) => demand_i64_add(f, masks, x, 1)
    @ssa.Bin(op, a, b, out) =>
      match op {
        @ssa.I64Add
        | @ssa.I64Sub
        | @ssa.I64Mul
        | @ssa.I64And
        | @ssa.I64Or
        | @ssa.I64Xor => {
          let m = masks[out.index]
          if m == 0 {
            false
          } else {
            let c1 = demand_i64_add(f, masks, a, m)
            let c2 = demand_i64_add(f, masks, b, m)
            c1 || c2
          }
        }
        @ssa.I64Shl => {
          let m = masks[out.index]
          if m == 0 {
            false
          } else {
            match demand_const_i64(defs, b) {
              Some(c) => {
                let s = c.to_int() & 63
                let need = if s == 0 || s < 32 {
                  m
                } else if (m & 2) != 0 {
                  // 左 32〜63: 下位結果は 0 だが、上位需要は入力の下位に依存する。
                  3
                } else {
                  // 下位結果は 0。入力の評価（trap 等）を残すため下位需要とする。
                  1
                }
                let c1 = demand_i64_add(f, masks, a, need)
                // shift 量 b は、shl 自体が別 use で非狭小化されたときに通常の
                // i64 値として必要になる。b を狭めて定義を消さないよう全需要。
                let c2 = demand_i64_add(f, masks, b, 3)
                c1 || c2
              }
              None => {
                // 非定数 shift は安全に狭められないので両入力を全需要にする。
                let c1 = demand_i64_add(f, masks, a, 3)
                let c2 = demand_i64_add(f, masks, b, 3)
                c1 || c2
              }
            }
          }
        }
        _ => demand_i64_full_inputs(f, masks, kind)
      }
    _ => demand_i64_full_inputs(f, masks, kind)
  }
}

///|
fn demand_i64_step(
  f : @ssa.Func,
  region : @ssa.Region,
  masks : FixedArray[Int32],
  defs : Map[Int32, @ssa.Op],
) -> Bool {
  let mut changed = false
  for op in region.ops {
    match op.kind {
      @ssa.Block(entry, child, _) | @ssa.Loop(entry, child, _) => {
        for v in entry {
          if demand_i64_add(f, masks, v, 3) {
            changed = true
          }
        }
        if demand_i64_step(f, child, masks, defs) {
          changed = true
        }
      }
      @ssa.If(_, entry, then_r, else_r, _) => {
        for v in entry {
          if demand_i64_add(f, masks, v, 3) {
            changed = true
          }
        }
        if demand_i64_step(f, then_r, masks, defs) {
          changed = true
        }
        if demand_i64_step(f, else_r, masks, defs) {
          changed = true
        }
      }
      @ssa.LegacyTry(entry, body, catches, _, _) => {
        for v in entry {
          if demand_i64_add(f, masks, v, 3) {
            changed = true
          }
        }
        if demand_i64_step(f, body, masks, defs) {
          changed = true
        }
        for c in catches {
          if demand_i64_step(f, c.region, masks, defs) {
            changed = true
          }
        }
      }
      _ => if demand_i64_op(f, masks, defs, op.kind) { changed = true }
    }
  }
  match region.term {
    @ssa.Yield(args)
    | @ssa.Return(args)
    | @ssa.Br(_, args)
    | @ssa.Throw(_, _, args) =>
      for v in args {
        if demand_i64_add(f, masks, v, 3) {
          changed = true
        }
      }
    @ssa.BrTable(_, _, args) =>
      for v in args {
        if demand_i64_add(f, masks, v, 3) {
          changed = true
        }
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
  changed
}

///|
/// i64 値を狭められる演算か（下位 32bit 需要のとき Int 式で再構成できる）。
fn demand_i64_kind_narrowable(
  kind : @ssa.OpKind,
  defs : Map[Int32, @ssa.Op],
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
          match demand_const_i64(defs, b) {
            Some(_) => true
            None => false
          }
        _ => false
      }
    @ssa.Un(@ssa.I64ExtendI32S, _, _) | @ssa.Un(@ssa.I64ExtendI32U, _, _) =>
      true
    _ => false
  }
}

///|
/// v128 値のレーン種別: 0 = スカラー化対象外、1 = i32x4、2 = f32x4、
/// 3 = v128.const（i32x4 / f32x4 のどちらとしても読める）。
fn demand_lane_kind_of(kind : @ssa.OpKind) -> Int32 {
  match kind {
    @ssa.Const(@ssa.V128(_, _), _) => 3
    @ssa.Splat(@ssa.I32x4, _, _) => 1
    @ssa.ReplaceLane(@ssa.I32x4, _, _, _, _) => 1
    @ssa.Bin(@ssa.I32x4Add, _, _, _)
    | @ssa.Bin(@ssa.I32x4Sub, _, _, _)
    | @ssa.Bin(@ssa.I32x4Mul, _, _, _) => 1
    @ssa.F32x4Splat(_, _) => 2
    @ssa.F32x4ReplaceLane(_, _, _, _) => 2
    @ssa.F32x4Bin(@ssa.Add, _, _, _)
    | @ssa.F32x4Bin(@ssa.Sub, _, _, _)
    | @ssa.F32x4Bin(@ssa.Mul, _, _, _)
    | @ssa.F32x4Bin(@ssa.Div, _, _, _) => 2
    _ => 0
  }
}

///|
fn demand_lane_add(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  v : @ssa.ValueId,
  bits : Int32,
) -> Bool {
  if v.index < 0 || v.index >= f.values.length() {
    return false
  }
  if f.values[v.index] != @ssa.V128 {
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
fn demand_lane_full_inputs(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  kind : @ssa.OpKind,
) -> Bool {
  let mut changed = false
  for v in op_inputs(kind) {
    if demand_lane_add(f, masks, v, 15) {
      changed = true
    }
  }
  changed
}

///|
/// 1 演算分のレーン需要を逆伝播する。`masks` は値 ID -> 4bit レーンマスク。
fn demand_lane_op(
  f : @ssa.Func,
  masks : FixedArray[Int32],
  kinds : FixedArray[Int32],
  escape : FixedArray[Bool],
  kind : @ssa.OpKind,
) -> Bool {
  match kind {
    @ssa.Const(_, _) => false
    @ssa.ExtractLane(@ssa.I32x4, lane, v, _) =>
      if lane >= 0 && lane < 4 && (kinds[v.index] == 1 || kinds[v.index] == 3) {
        demand_lane_add(f, masks, v, 1 << lane)
      } else {
        // 幅の合わない入力・葉値は通常の v128 extract のまま。入力の通常の
        // 使用は他の use 側の伝播で全需要になるため、ここでは何も足さない。
        // ただし通常 extract が消費する値はスカラー化で消してはいけない。
        if kinds[v.index] == 2 {
          escape[v.index] = true
        }
        false
      }
    @ssa.F32x4ExtractLane(lane, v, _) =>
      if lane >= 0 && lane < 4 && (kinds[v.index] == 2 || kinds[v.index] == 3) {
        demand_lane_add(f, masks, v, 1 << lane)
      } else {
        if kinds[v.index] == 1 {
          escape[v.index] = true
        }
        false
      }
    @ssa.Splat(@ssa.I32x4, _, _) | @ssa.F32x4Splat(_, _) => false
    @ssa.ReplaceLane(@ssa.I32x4, lane, vec, _, out) => {
      let m = masks[out.index]
      if m == 0 {
        false
      } else if kinds[vec.index] == 1 || kinds[vec.index] == 3 {
        if m == 15 {
          // 親をスカラー化しないので、vec の定義を消してはならない。
          demand_lane_add(f, masks, vec, 15)
        } else {
          demand_lane_add(f, masks, vec, m & (15 ^ (1 << lane)))
        }
      } else {
        if kinds[vec.index] != 0 {
          // 異なるレーン種別の v128 は通常表現のまま extract で読む。
          escape[vec.index] = true
        }
        false
      }
    }
    @ssa.F32x4ReplaceLane(lane, vec, _, out) => {
      let m = masks[out.index]
      if m == 0 {
        false
      } else if kinds[vec.index] == 2 || kinds[vec.index] == 3 {
        if m == 15 {
          demand_lane_add(f, masks, vec, 15)
        } else {
          demand_lane_add(f, masks, vec, m & (15 ^ (1 << lane)))
        }
      } else {
        if kinds[vec.index] != 0 {
          escape[vec.index] = true
        }
        false
      }
    }
    @ssa.Bin(@ssa.I32x4Add, a, b, out)
    | @ssa.Bin(@ssa.I32x4Sub, a, b, out)
    | @ssa.Bin(@ssa.I32x4Mul, a, b, out) => {
      let m = masks[out.index]
      if m == 0 {
        false
      } else {
        let mut ch = false
        if kinds[a.index] == 1 || kinds[a.index] == 3 {
          if demand_lane_add(f, masks, a, m) {
            ch = true
          }
        } else if kinds[a.index] != 0 {
          escape[a.index] = true
        }
        if kinds[b.index] == 1 || kinds[b.index] == 3 {
          if demand_lane_add(f, masks, b, m) {
            ch = true
          }
        } else if kinds[b.index] != 0 {
          escape[b.index] = true
        }
        ch
      }
    }
    @ssa.F32x4Bin(@ssa.Add, a, b, out)
    | @ssa.F32x4Bin(@ssa.Sub, a, b, out)
    | @ssa.F32x4Bin(@ssa.Mul, a, b, out)
    | @ssa.F32x4Bin(@ssa.Div, a, b, out) => {
      let m = masks[out.index]
      if m == 0 {
        false
      } else {
        let mut ch = false
        if kinds[a.index] == 2 || kinds[a.index] == 3 {
          if demand_lane_add(f, masks, a, m) {
            ch = true
          }
        } else if kinds[a.index] != 0 {
          escape[a.index] = true
        }
        if kinds[b.index] == 2 || kinds[b.index] == 3 {
          if demand_lane_add(f, masks, b, m) {
            ch = true
          }
        } else if kinds[b.index] != 0 {
          escape[b.index] = true
        }
        ch
      }
    }
    _ => demand_lane_full_inputs(f, masks, kind)
  }
}

///|
fn demand_lane_step(
  f : @ssa.Func,
  region : @ssa.Region,
  masks : FixedArray[Int32],
  kinds : FixedArray[Int32],
  escape : FixedArray[Bool],
) -> Bool {
  let mut changed = false
  for op in region.ops {
    match op.kind {
      @ssa.Block(entry, child, _) | @ssa.Loop(entry, child, _) => {
        for v in entry {
          if demand_lane_add(f, masks, v, 15) {
            changed = true
          }
        }
        if demand_lane_step(f, child, masks, kinds, escape) {
          changed = true
        }
      }
      @ssa.If(_, entry, then_r, else_r, _) => {
        for v in entry {
          if demand_lane_add(f, masks, v, 15) {
            changed = true
          }
        }
        if demand_lane_step(f, then_r, masks, kinds, escape) {
          changed = true
        }
        if demand_lane_step(f, else_r, masks, kinds, escape) {
          changed = true
        }
      }
      @ssa.LegacyTry(entry, body, catches, _, _) => {
        for v in entry {
          if demand_lane_add(f, masks, v, 15) {
            changed = true
          }
        }
        if demand_lane_step(f, body, masks, kinds, escape) {
          changed = true
        }
        for c in catches {
          if demand_lane_step(f, c.region, masks, kinds, escape) {
            changed = true
          }
        }
      }
      _ =>
        if demand_lane_op(f, masks, kinds, escape, op.kind) {
          changed = true
        }
    }
  }
  match region.term {
    @ssa.Yield(args)
    | @ssa.Return(args)
    | @ssa.Br(_, args)
    | @ssa.Throw(_, _, args) =>
      for v in args {
        if demand_lane_add(f, masks, v, 15) {
          changed = true
        }
      }
    @ssa.BrTable(_, _, args) =>
      for v in args {
        if demand_lane_add(f, masks, v, 15) {
          changed = true
        }
      }
    @ssa.Rethrow(_) | @ssa.Unreachable => ()
  }
  changed
}

///|
/// i64 の狭められる定義が参照する i64 入力。
fn demand_i64_children(kind : @ssa.OpKind) -> Array[@ssa.ValueId] {
  match kind {
    @ssa.Bin(op, a, b, _) =>
      match op {
        @ssa.I64Add
        | @ssa.I64Sub
        | @ssa.I64Mul
        | @ssa.I64And
        | @ssa.I64Or
        | @ssa.I64Xor => [a, b]
        @ssa.I64Shl => [a]
        _ => []
      }
    _ => []
  }
}

///|
/// スカラー化した v128 定義が参照する v128 入力（幅の一致しない入力は
/// 通常の v128 値として lane 抽出するので対象外）。
fn demand_lane_children(kind : @ssa.OpKind) -> Array[@ssa.ValueId] {
  match kind {
    @ssa.ReplaceLane(@ssa.I32x4, _, vec, _, _)
    | @ssa.F32x4ReplaceLane(_, vec, _, _) => [vec]
    @ssa.Bin(@ssa.I32x4Add, a, b, _)
    | @ssa.Bin(@ssa.I32x4Sub, a, b, _)
    | @ssa.Bin(@ssa.I32x4Mul, a, b, _)
    | @ssa.F32x4Bin(@ssa.Add, a, b, _)
    | @ssa.F32x4Bin(@ssa.Sub, a, b, _)
    | @ssa.F32x4Bin(@ssa.Mul, a, b, _)
    | @ssa.F32x4Bin(@ssa.Div, a, b, _) => [a, b]
    _ => []
  }
}

///|
/// 狭めた i64 値が root ごとに何回評価されるかを数える（共有チェーンの
/// 複製を避けるため、2 回以上なら狭めない）。
fn demand_count_i64(
  defs : Map[Int32, @ssa.Op],
  narrow_i64 : Map[Int32, Bool],
  v : @ssa.ValueId,
  evals : FixedArray[Int32],
) -> Unit {
  if narrow_i64.get(v.index) != Some(true) {
    return
  }
  evals[v.index] = evals[v.index] + 1
  match defs.get(v.index) {
    Some(op) =>
      for c in demand_i64_children(op.kind) {
        demand_count_i64(defs, narrow_i64, c, evals)
      }
    None => ()
  }
}

///|
/// スカラー化した v128 値が root ごとに何回評価されるかを数える。
fn demand_count_lane(
  defs : Map[Int32, @ssa.Op],
  lane_vec : Map[Int32, Bool],
  kinds : FixedArray[Int32],
  v : @ssa.ValueId,
  lane : Int32,
  evals : FixedArray[Int32],
) -> Unit {
  if lane_vec.get(v.index) != Some(true) {
    return
  }
  evals[v.index] = evals[v.index] + 1
  match defs.get(v.index) {
    Some(op) =>
      match op.kind {
        @ssa.ReplaceLane(@ssa.I32x4, l, vec, _, _) =>
          if l != lane {
            demand_count_lane(defs, lane_vec, kinds, vec, lane, evals)
          }
        @ssa.F32x4ReplaceLane(l, vec, _, _) =>
          if l != lane {
            demand_count_lane(defs, lane_vec, kinds, vec, lane, evals)
          }
        _ =>
          for c in demand_lane_children(op.kind) {
            if kinds[c.index] == 1 || kinds[c.index] == 2 || kinds[c.index] == 3 {
              demand_count_lane(defs, lane_vec, kinds, c, lane, evals)
            }
          }
      }
    None => ()
  }
}

///|
/// 需要ビット・需要レーンの計画を求める（IR は変更しない）。
/// `enable == false` なら空の計画を返し、lower の生成コードは従来と一致する。
pub fn plan_demand(f : @ssa.Func, enable : Bool) -> DemandPlan {
  if !enable {
    return demand_empty_plan()
  }
  let n = f.values.length()
  let ops : Array[@ssa.Op] = []
  demand_collect_ops(f.body, ops)
  let defs = demand_build_defs(f, ops)
  let rejected : Map[String, Int32] = Map([])
  let reject = fn(key : String) {
    match rejected.get(key) {
      Some(c) => rejected[key] = c + 1
      None => rejected[key] = 1
    }
  }
  // --- i64 demanded bits ---
  let i64_masks = FixedArray::make(n, 0)
  let mut changed = true
  let mut iter = 0
  while changed && iter < 256 {
    changed = demand_i64_step(f, f.body, i64_masks, defs)
    iter = iter + 1
  }
  let narrow_i64_cand : Map[Int32, Bool] = Map([])
  for op in ops {
    match op.kind {
      @ssa.Const(@ssa.I64(_), out) =>
        if i64_masks[out.index] == 1 {
          match defs.get(out.index) {
            Some(d) =>
              if demand_i64_kind_narrowable(d.kind, defs) {
                narrow_i64_cand[out.index] = true
              }
            None => ()
          }
        }
      @ssa.Bin(_, _, _, out) =>
        if i64_masks[out.index] == 1 &&
          demand_i64_kind_narrowable(op.kind, defs) {
          narrow_i64_cand[out.index] = true
        }
      @ssa.Un(op_un, _, out) =>
        if (op_un == @ssa.I64ExtendI32S || op_un == @ssa.I64ExtendI32U) &&
          i64_masks[out.index] == 1 &&
          demand_i64_kind_narrowable(op.kind, defs) {
          narrow_i64_cand[out.index] = true
        }
      _ => ()
    }
  }
  // 複数の wrap root から同じ狭いチェーンを参照する場合は複製になるため、
  // そのチェーン（と下流）を狭めない。root は通常の `.to_int()` に戻る。
  let i64_evals = FixedArray::make(n, 0)
  for op in ops {
    match op.kind {
      @ssa.Un(@ssa.I32WrapI64, x, _) =>
        if narrow_i64_cand.get(x.index) == Some(true) {
          demand_count_i64(defs, narrow_i64_cand, x, i64_evals)
        }
      _ => ()
    }
  }
  let prune_i64 = FixedArray::make(n, false)
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) =>
        if narrow_i64_cand.get(v.index) == Some(true) && i64_evals[v.index] > 1 {
          prune_i64[v.index] = true
        }
      None => ()
    }
  }
  let mut ch = true
  while ch {
    ch = false
    for op in ops {
      match expr_single_output(op.kind) {
        Some(v) =>
          if narrow_i64_cand.get(v.index) == Some(true) {
            for c in demand_i64_children(op.kind) {
              if narrow_i64_cand.get(c.index) == Some(true) &&
                (prune_i64[v.index] || prune_i64[c.index]) &&
                (!prune_i64[v.index] || !prune_i64[c.index]) {
                // 共有されたチェーンは親子まとめて従来表現へ戻す。
                prune_i64[v.index] = true
                prune_i64[c.index] = true
                ch = true
              }
            }
          }
        None => ()
      }
    }
  }
  let narrow_i64 : Map[Int32, Bool] = Map([])
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) =>
        if narrow_i64_cand.get(v.index) == Some(true) && !prune_i64[v.index] {
          narrow_i64[v.index] = true
        }
      None => ()
    }
  }
  let narrow_wrap : Map[Int32, Bool] = Map([])
  let mut applied = 0
  narrow_i64.each(fn(_k, _v) { applied = applied + 1 })
  for op in ops {
    match op.kind {
      @ssa.Un(@ssa.I32WrapI64, x, out) =>
        if narrow_i64.get(x.index) == Some(true) {
          narrow_wrap[out.index] = true
          applied = applied + 1
        } else {
          let m = i64_masks[x.index]
          if (m & 2) != 0 {
            reject("demand:i64-upper-demanded")
          } else if m == 0 {
            reject("demand:i64-unused")
          } else if narrow_i64_cand.get(x.index) == Some(true) {
            reject("demand:i64-multi-use")
          } else {
            match defs.get(x.index) {
              Some(d) =>
                if demand_i64_kind_narrowable(d.kind, defs) {
                  reject("demand:i64-not-narrowed")
                } else {
                  reject("demand:i64-unsupported")
                }
              None => reject("demand:i64-leaf")
            }
          }
        }
      _ => ()
    }
  }
  // --- v128 demanded lanes ---
  let kinds = FixedArray::make(n, 0)
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) =>
        if v.index >= 0 && v.index < n && f.values[v.index] == @ssa.V128 {
          kinds[v.index] = demand_lane_kind_of(op.kind)
        }
      None => ()
    }
  }
  let lane_masks = FixedArray::make(n, 0)
  let lane_escape = FixedArray::make(n, false)
  changed = true
  iter = 0
  while changed && iter < 256 {
    changed = demand_lane_step(f, f.body, lane_masks, kinds, lane_escape)
    iter = iter + 1
  }
  let lane_vec_cand : Map[Int32, Bool] = Map([])
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) =>
        if v.index >= 0 &&
          v.index < n &&
          f.values[v.index] == @ssa.V128 &&
          kinds[v.index] != 0 &&
          !lane_escape[v.index] &&
          lane_masks[v.index] != 15 {
          // mask 0 は需要レーンが replaced lane の裏で消えた純粋な上流値。
          // どの use もスカラー化されるので通常の v128 定義を出さない。
          lane_vec_cand[v.index] = true
        }
      None => ()
    }
  }
  let lane_evals = FixedArray::make(n, 0)
  for op in ops {
    match op.kind {
      @ssa.ExtractLane(@ssa.I32x4, lane, v, _)
      | @ssa.F32x4ExtractLane(lane, v, _) =>
        if lane_vec_cand.get(v.index) == Some(true) {
          demand_count_lane(defs, lane_vec_cand, kinds, v, lane, lane_evals)
        }
      _ => ()
    }
  }
  let prune_lane = FixedArray::make(n, false)
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) => {
        if lane_vec_cand.get(v.index) == Some(true) && lane_evals[v.index] > 1 {
          prune_lane[v.index] = true
        }
        if lane_escape[v.index] {
          prune_lane[v.index] = true
        }
        if kinds[v.index] != 0 && lane_masks[v.index] == 15 {
          // 全レーン需要で通常表現の親。その子も通常表現へ戻す。
          prune_lane[v.index] = true
        }
      }
      None => ()
    }
  }
  ch = true
  while ch {
    ch = false
    for op in ops {
      match expr_single_output(op.kind) {
        Some(v) =>
          for c in demand_lane_children(op.kind) {
            if lane_vec_cand.get(c.index) == Some(true) {
              // 通常表現の親（escape 含む）が使う子はスキップしない。
              if prune_lane[v.index] && !prune_lane[c.index] {
                prune_lane[c.index] = true
                ch = true
              }
              // 共有・escape で子を通常表現へ戻すなら親も通常表現へ戻す。
              if prune_lane[c.index] &&
                !prune_lane[v.index] &&
                lane_vec_cand.get(v.index) == Some(true) {
                prune_lane[v.index] = true
                ch = true
              }
            }
          }
        None => ()
      }
    }
  }
  let lane_vec : Map[Int32, Bool] = Map([])
  for op in ops {
    match expr_single_output(op.kind) {
      Some(v) =>
        if lane_vec_cand.get(v.index) == Some(true) && !prune_lane[v.index] {
          lane_vec[v.index] = true
          if lane_masks[v.index] != 0 {
            applied = applied + 1
          }
        }
      None => ()
    }
  }
  let lane_root : Map[Int32, Int32] = Map([])
  for op in ops {
    match op.kind {
      @ssa.ExtractLane(@ssa.I32x4, lane, v, out) =>
        if lane_vec.get(v.index) == Some(true) && lane_masks[v.index] != 0 {
          lane_root[out.index] = lane
          applied = applied + 1
        } else if lane >= 0 && lane < 4 {
          if lane_masks[v.index] == 15 {
            reject("demand:lanes-all-required")
          } else if kinds[v.index] == 2 {
            reject("demand:lanes-kind-mismatch")
          } else if lane_vec_cand.get(v.index) == Some(true) {
            reject("demand:lanes-multi-use")
          } else {
            match defs.get(v.index) {
              Some(_) => reject("demand:lanes-unsupported")
              None => reject("demand:lanes-leaf")
            }
          }
        }
      @ssa.F32x4ExtractLane(lane, v, out) =>
        if lane_vec.get(v.index) == Some(true) && lane_masks[v.index] != 0 {
          lane_root[out.index] = lane
          applied = applied + 1
        } else if lane >= 0 && lane < 4 {
          if lane_masks[v.index] == 15 {
            reject("demand:lanes-all-required")
          } else if kinds[v.index] == 1 {
            reject("demand:lanes-kind-mismatch")
          } else if lane_vec_cand.get(v.index) == Some(true) {
            reject("demand:lanes-multi-use")
          } else {
            match defs.get(v.index) {
              Some(_) => reject("demand:lanes-unsupported")
              None => reject("demand:lanes-leaf")
            }
          }
        }
      _ => ()
    }
  }
  {
    defs,
    narrow_i64,
    narrow_wrap,
    lane_vec,
    lane_root,
    applied,
    rejected: rejected_list(rejected),
  }
}

///|
fn demand_pass(f : @ssa.Func, config : PassConfig) -> RuleOutcome {
  let _ = config
  let plan = plan_demand(f, true)
  { func: f, applied: plan.applied, rejected: plan.rejected, }
}
