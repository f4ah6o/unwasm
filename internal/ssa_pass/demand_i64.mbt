///|
/// Phase 19 (B): i64 の需要ビット解析と lower 時計画（実験的・既定 OFF）。
///
/// 位置づけ:
/// - SSA IR は変更しない。lower が参照する「i64 値のうち下位 32bit だけを
///   Int として計算してよい」計画だけを返す（expr / licm と同じ lower 時計画）。
///   `demand_i64_pass` は同じ計画を数え、適用件数と拒否理由だけを統計へ出す。
/// - 起点は `i32.wrap_i64`（下位 32bit だけを観測する）。需要は値 ID ごとの
///   2bit マスクで表す: bit0 = 下位 32bit、bit1 = 上位 32bit。
///   全 use の要求の和集合を取り、`i64.add/sub/mul/and/or/xor` と定数
///   `i64.shl` は下位 32bit の結果が両オペランドの下位 32bit だけで決まる
///   ため、出力の需要マスクをそのまま入力へ逆伝播する。
/// - `i64.const` と `i64.extend_i32_s/u` も下位 32bit を Int で表せる。
///   下位 32bit だけが需要され、定義がこれらの安全な演算だけで構成される値は
///   `narrow_i64` に入り、lower はその定義を Int 式として出力する。
///   各値は元の定義位置で 1 回だけ Int として評価される（wrap 箇所へ複製しない）。
///   そのため複数 use・複数 wrap でも同じ Int 値を共有でき、評価順序も保たれる。
/// - 上位ビットを観測する use、右シフト、比較、除算、剰余、call、store、
///   global、local、分岐引数、領域入口・出口などはすべて full（3）を要求する。
///   不明な use は `op_inputs` の全入力を full にする（保守的）。
/// - 制御の合流・ループ境界では入口引数・終端引数を full にする。解析は
///   マスクが変化しなくなるまで反復する（不動点）。反復上限に達した場合は
///   安全側へ倒し、空の計画（何も狭めない）を返す。
/// - 副作用・trap は消さない: 狭めるのは純粋・非 trap の演算だけで、trap を
///   持ち得る定義（div/rem 等）は元の i64 文として残る。`i64.shl` の定数シフト
///   量だけは、狭めた shl が定数値を直接埋め込むため、その定数以外に use が
///   なければ i64 定数の let を省略できる（`elide_i64`）。
/// - 決定論: ops 配列順と値 ID だけを見る。Map の反復順に依存しない。

///|
/// i64 需要解析の計画。lower はこの計画に従って i64 値を Int として出力する。
pub(all) struct DemandI64Plan {
  /// 値 ID -> 定義 op（単一出力の非構造 op のみ）。
  defs : Map[Int32, @ssa.Op]
  /// i64 の値 ID -> その定義を Int（下位 32bit）として出力する。
  narrow_i64 : Map[Int32, Bool]
  /// i32.wrap_i64 の出力値 ID -> 入力をそのまま Int として使う（wrap を消す）。
  narrow_wrap : Map[Int32, Bool]
  /// i64.const の値 ID -> その let を出力しない（狭めた shl のシフト量として
  /// 定数を直接埋め込んだので、他の参照がない）。
  elide_i64 : Map[Int32, Bool]
  /// 狭めた i64 定義の数 + wrap を恒等にした数。
  applied : Int32
  /// 不適用理由キー別件数（件数 > 0 のみ、キー昇順）。
  rejected : Array[(String, Int32)]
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
fn demand_i64_empty_plan() -> DemandI64Plan {
  {
    defs: Map([]),
    narrow_i64: Map([]),
    narrow_wrap: Map([]),
    elide_i64: Map([]),
    applied: 0,
    rejected: [],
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
fn demand_i64_build_defs(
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
          let m = if out.index >= 0 && out.index < masks.length() {
            masks[out.index]
          } else {
            3
          }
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
        @ssa.I64Shl => {
          let m = if out.index >= 0 && out.index < masks.length() {
            masks[out.index]
          } else {
            3
          }
          if m == 0 {
            false
          } else {
            match demand_i64_const(defs, b) {
              Some(c) => {
                let s = c.to_int() & 63
                let need = if s == 0 || s < 32 {
                  // 下位 32bit は入力の下位 32bit だけで決まる。
                  // 上位需要があれば full のまま。
                  m
                } else if (m & 2) != 0 {
                  // 左 32〜63: 下位結果は 0、上位結果は入力の下位に依存する。
                  // 保守的に両方針を full とする。
                  3
                } else {
                  // 下位結果は 0。入力は評価だけ残す（lower が `a & 0` を出す）。
                  1
                }
                let c1 = demand_i64_add(f, masks, a, need)
                // シフト量 b は、この shl が別 use で狭められない場合に通常の
                // i64 値として参照され得る。b を狭めて定義を消さないよう full。
                let c2 = demand_i64_add(f, masks, b, 3)
                c1 || c2
              }
              None => {
                // 非定数シフトは安全に狭められないので両入力を full にする。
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
/// 下位 32bit の結果を Int 式で再構成できる i64 演算か。
fn demand_i64_narrowable(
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
          match demand_i64_const(defs, b) {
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
/// 全 op・終端の use を 1 回走査し、生成コードから実際に参照される値を
/// `referenced` に立てる。狭めた `i64.shl` の右辺（定数シフト量）だけは、
/// lower が定数値を直接埋め込むので参照しない。
fn demand_i64_mark_uses(
  region : @ssa.Region,
  narrow_i64 : Map[Int32, Bool],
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
        demand_i64_mark_uses(child, narrow_i64, referenced)
      }
      @ssa.If(cond, entry, then_r, else_r, _) => {
        mark(cond)
        for v in entry {
          mark(v)
        }
        demand_i64_mark_uses(then_r, narrow_i64, referenced)
        demand_i64_mark_uses(else_r, narrow_i64, referenced)
      }
      @ssa.LegacyTry(entry, body, catches, _, _) => {
        for v in entry {
          mark(v)
        }
        demand_i64_mark_uses(body, narrow_i64, referenced)
        for c in catches {
          demand_i64_mark_uses(c.region, narrow_i64, referenced)
        }
      }
      @ssa.Bin(@ssa.I64Shl, a, _b, out) =>
        if narrow_i64.get(out.index) == Some(true) {
          mark(a)
        } else {
          mark(a)
          mark(_b)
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
  // 需要マスクの不動点。各 i64 値は bit0/bit1 を高々 1 回ずつ立てるだけなので、
  // 変化の回数は 2 * n 以下。上限は安全マージン込みで、超えたら狭めない。
  let masks = FixedArray::make(n, 0)
  let max_iters = 2 * n + 8
  let mut changed = true
  let mut iter = 0
  while changed && iter < max_iters {
    changed = demand_i64_step(f, f.body, masks, defs)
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
          demand_i64_narrowable(op.kind, defs) {
          narrow_i64[out.index] = true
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
        if demand_i64_is_i64(f, x) && narrow_i64.get(x.index) == Some(true) {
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
                if demand_i64_narrowable(d.kind, defs) {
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
  // 狭めた shl の定数シフト量としてだけ使われる i64.const は let を省く。
  let referenced = FixedArray::make(n, false)
  demand_i64_mark_uses(f.body, narrow_i64, referenced)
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
  {
    defs,
    narrow_i64,
    narrow_wrap,
    elide_i64,
    applied,
    rejected: rejected_list(rejected),
  }
}
