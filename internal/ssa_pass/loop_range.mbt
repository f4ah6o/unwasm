///|
/// Phase 19 Agent C: 構造化 SSI の利用地点スコープ付き範囲事実。
///
/// 位置づけ:
/// - `range.mbt` の `RangeAnalysis` は関数全体の ValueId ごとの事実（定数・
///   符号なし/符号付き範囲・既知ビット）で、ループ運搬値や分岐で絞られた
///   事実は持たない。
/// - 本ファイルは「あるプログラム地点でだけ成立する制約」を、基底の
///   `RangeAnalysis` を書き換えずに重ねる `ScopedFacts` を提供する。
///   事実は ValueId 単位の `ValueFact` の上書きと、変数間の上限関係
///   `UpperRelation`（`x <s y` / `x <=u y` 等）で表す。
/// - `If` の真偽・`br_if` の継続経路（条件が偽）・`br_if` の分岐経路（条件が真）
///   のいずれも `ScopedFacts::refine` で新しいスコープを作る。呼び出し側は
///   その地点の事実だけを使い、兄弟・合流・次反復へは持ち越さない。
///   戻り値は新しい `ScopedFacts` で、元のオブジェクトや `RangeAnalysis` は
///   変更しない。
///
/// 健全性:
/// - 比較 `cmp(a, b)` が真（または偽）の経路でだけ、符号付き/符号なしを
///   分けた上界・下界を課す。符号付き比較から符号なし範囲を導くのは、
///   値が非負側に収まるときだけ（`range_signed_from_unsigned` と同じ規則）。
/// - 矛盾する制約（空範囲）は ⊤ に戻す（false を返さない）。実行されない
///   経路を「不可能」と主張しない。
/// - ループ・合流の事実はここでは作らない。呼び出し側（loop-bce 等）が
///   ループ入口の値に外側の事実を明示的に上書きし、ガードの継続経路で
///   絞った事実だけをその反復の本体に使う。

///|
/// 利用地点でだけ成立する変数間の上限関係。
/// - `signed = true`: `lhs <=s rhs`（`strict` なら `lhs <s rhs`）
/// - `signed = false`: `lhs <=u rhs`（`strict` なら `lhs <u rhs`）
pub(all) struct UpperRelation {
  lhs : Int32
  rhs : Int32
  signed : Bool
  strict : Bool
}

///|
/// 基底の範囲解析に、地点固有の上書き事実と上限関係を重ねたもの。
pub(all) struct ScopedFacts {
  ranges : RangeAnalysis
  facts : Map[Int32, ValueFact]
  relations : Array[UpperRelation]
}

///|
/// 関数全体の範囲解析から、上書きのないスコープを作る。
pub fn ScopedFacts::from_ranges(ranges : RangeAnalysis) -> ScopedFacts {
  { ranges, facts: Map([]), relations: [], }
}

///|
/// 上書き事実を 1 つ加えた新しいスコープを返す（元は不変）。
pub fn ScopedFacts::with_fact(
  self : ScopedFacts,
  v : @ssa.ValueId,
  fact : ValueFact,
) -> ScopedFacts {
  let facts : Map[Int32, ValueFact] = Map([])
  self.facts.each(fn(k, x) { facts[k] = x })
  facts[v.index] = fact
  { ranges: self.ranges, facts, relations: self.relations.copy(), }
}

///|
/// 地点 `v` の事実。上書きがあればそれを、無ければ基底の範囲解析を引く。
pub fn ScopedFacts::get(
  self : ScopedFacts,
  f : @ssa.Func,
  v : @ssa.ValueId,
) -> ValueFact {
  match self.facts.get(v.index) {
    Some(fact) => fact
    None => self.ranges.fact_or_top(f, v)
  }
}

///|
/// この地点で導出済みの上限関係。
pub fn ScopedFacts::upper_relations(self : ScopedFacts) -> Array[UpperRelation] {
  self.relations.copy()
}

///|
/// 値 `v` を定義する op を探す（Const / Bin / Un / Cmp / LocalTee のみ）。
/// `LocalGet` は既存値の別名なので定義として扱わない。
fn lr_find_def(f : @ssa.Func, v : Int32) -> @ssa.Op? {
  match lr_find_def_region(f.body, v) {
    Some(op) => Some(op)
    None => None
  }
}

///|
fn lr_find_def_region(region : @ssa.Region, v : Int32) -> @ssa.Op? {
  for op in region.ops {
    match op.kind {
      @ssa.Const(_, out) => if out.index == v { return Some(op) }
      @ssa.Bin(_, _, _, out) => if out.index == v { return Some(op) }
      @ssa.Un(_, _, out) => if out.index == v { return Some(op) }
      @ssa.Cmp(_, _, _, out) => if out.index == v { return Some(op) }
      @ssa.LocalTee(_, _, out) => if out.index == v { return Some(op) }
      _ => ()
    }
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        match lr_find_def_region(child, v) {
          Some(found) => return Some(found)
          None => ()
        }
      @ssa.If(_, _, then_r, else_r, _) => {
        match lr_find_def_region(then_r, v) {
          Some(found) => return Some(found)
          None => ()
        }
        match lr_find_def_region(else_r, v) {
          Some(found) => return Some(found)
          None => ()
        }
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        match lr_find_def_region(body, v) {
          Some(found) => return Some(found)
          None => ()
        }
        for c in catches {
          match lr_find_def_region(c.region, v) {
            Some(found) => return Some(found)
            None => ()
          }
        }
      }
      _ => ()
    }
  }
  None
}

///|
/// `LocalTee` の別名を剥がす（`LocalGet` は同じ ValueId を返すので不要）。
fn lr_resolve_alias(f : @ssa.Func, v : @ssa.ValueId) -> @ssa.ValueId {
  let mut cur = v
  for _i = 0; _i < 16; _i = _i + 1 {
    match lr_find_def(f, cur.index) {
      Some(op) =>
        match op.kind {
          @ssa.LocalTee(_, value, _) => cur = value
          _ => return cur
        }
      None => return cur
    }
  }
  cur
}

///|
/// 型の幅を 2 の補数で表したビットマスク。
fn lr_ty_mask_u(ty : @ssa.SType) -> UInt64 {
  match ty {
    @ssa.I32 => 0xFFFFFFFFUL
    @ssa.I64 => 0xFFFFFFFFFFFFFFFFUL
    _ => 0UL
  }
}

///|
fn lr_ty_bits(ty : @ssa.SType) -> Int32 {
  match ty {
    @ssa.I32 => 32
    @ssa.I64 => 64
    _ => 0
  }
}

///|
/// 符号付き範囲 `[smin, smax]` を含む符号なし範囲（上界）。
fn lr_unsigned_from_signed(
  ty : @ssa.SType,
  smin : Int64,
  smax : Int64,
) -> (UInt64, UInt64) {
  let bits = lr_ty_bits(ty)
  let mask = lr_ty_mask_u(ty)
  let max_signed = if bits == 32 {
    2147483647L
  } else if bits == 64 {
    9223372036854775807L
  } else {
    0L
  }
  let min_signed = if bits == 32 {
    -2147483648L
  } else if bits == 64 {
    i64_min_value()
  } else {
    0L
  }
  if smin >= 0L {
    (smin.reinterpret_as_uint64() & mask, smax.reinterpret_as_uint64() & mask)
  } else if smax < 0L {
    (smin.reinterpret_as_uint64() & mask, smax.reinterpret_as_uint64() & mask)
  } else if smin <= min_signed && smax >= max_signed {
    (0UL, mask)
  } else {
    (0UL, mask)
  }
}

///|
/// 事実の範囲を交差させ、符号付き/符号なしの整合を回復する。
/// 空になったら ⊤ を返す。
fn lr_refine_fact(
  fact : ValueFact,
  n_umin : UInt64?,
  n_umax : UInt64?,
  n_smin : Int64?,
  n_smax : Int64?,
) -> ValueFact {
  let ty = fact.ty
  if ty != @ssa.I32 && ty != @ssa.I64 {
    return fact
  }
  let mask = lr_ty_mask_u(ty)
  let mut umin = fact.umin
  let mut umax = fact.umax
  let mut smin = fact.smin
  let mut smax = fact.smax
  match n_umin {
    Some(x) => if x > umin { umin = x }
    None => ()
  }
  match n_umax {
    Some(x) => if x < umax { umax = x }
    None => ()
  }
  match n_smin {
    Some(x) => if x > smin { smin = x }
    None => ()
  }
  match n_smax {
    Some(x) => if x < smax { smax = x }
    None => ()
  }
  if umin > umax || smin > smax || umin > mask {
    return ValueFact::top(ty)
  }
  if umax > mask {
    umax = mask
  }
  // 符号なし → 符号付き。
  let (dsmin, dsmax) = range_signed_from_unsigned(ty, umin, umax)
  if dsmin > smin {
    smin = dsmin
  }
  if dsmax < smax {
    smax = dsmax
  }
  if smin > smax {
    return ValueFact::top(ty)
  }
  // 符号付き → 符号なし。
  let (du_min, du_max) = lr_unsigned_from_signed(ty, smin, smax)
  if du_min > umin {
    umin = du_min
  }
  if du_max < umax {
    umax = du_max
  }
  if umin > umax || umin > mask {
    return ValueFact::top(ty)
  }
  let mut constant : Int64? = None
  if umin == umax {
    let raw = umin.reinterpret_as_int64()
    constant = Some(if ty == @ssa.I32 { raw & 0xFFFFFFFFL } else { raw })
  }
  {
    ty,
    constant,
    umin,
    umax,
    smin,
    smax,
    known_zero: fact.known_zero,
    known_one: fact.known_one,
  }
}

///|
/// 比較の正規形（`lhs <op> rhs`）。否定は呼び出し側で反転する。
priv enum LrRel {
  Ineq(Bool, Bool) // signed, strict: lhs <(s/u) rhs または lhs <=(s/u) rhs
  Eq
  Ne
  Other
}

///|
/// `CmpOp` を `a <rel> b` の正規形へ。`swapped` はオペランドを入れ替える。
fn lr_cmp_shape(op : @ssa.CmpOp) -> (LrRel, Bool) {
  match op {
    @ssa.I32LtS => (Ineq(true, true), false)
    @ssa.I32LeS => (Ineq(true, false), false)
    @ssa.I32GtS => (Ineq(true, true), true)
    @ssa.I32GeS => (Ineq(true, false), true)
    @ssa.I32LtU => (Ineq(false, true), false)
    @ssa.I32LeU => (Ineq(false, false), false)
    @ssa.I32GtU => (Ineq(false, true), true)
    @ssa.I32GeU => (Ineq(false, false), true)
    @ssa.I32Eq => (Eq, false)
    @ssa.I32Ne => (Ne, false)
    _ => (Other, false)
  }
}

///|
/// `cond` が `Cmp` で定義されているとき、その比較が `truth` のとき成立する
/// 事実を重ねた新しいスコープを返す。`cond` が比較でなければ無変更。
pub fn ScopedFacts::refine(
  self : ScopedFacts,
  f : @ssa.Func,
  cond : @ssa.ValueId,
  truth : Bool,
) -> ScopedFacts {
  let cond = lr_resolve_alias(f, cond)
  let def = match lr_find_def(f, cond.index) {
    Some(op) => op
    None => return self
  }
  match def.kind {
    @ssa.Cmp(op, a, b, _) => self.refine_cmp_op(f, op, a, b, truth)
    _ => self
  }
}

///|
/// `br_if cond` の分岐経路（`cond` が真）の事実。
pub fn ScopedFacts::refine_br_if_taken(
  self : ScopedFacts,
  f : @ssa.Func,
  cond : @ssa.ValueId,
) -> ScopedFacts {
  self.refine(f, cond, true)
}

///|
/// `br_if cond` の継続経路（`cond` が偽）の事実。分岐しない側でだけ成立する。
pub fn ScopedFacts::refine_br_if_continue(
  self : ScopedFacts,
  f : @ssa.Func,
  cond : @ssa.ValueId,
) -> ScopedFacts {
  self.refine(f, cond, false)
}

///|
/// `If(cond, then, else)` の then（`truth = true`）または else（`false`）の
/// 領域入口でだけ成立する事実。
pub fn ScopedFacts::refine_if(
  self : ScopedFacts,
  f : @ssa.Func,
  cond : @ssa.ValueId,
  truth : Bool,
) -> ScopedFacts {
  self.refine(f, cond, truth)
}

///|
fn ScopedFacts::refine_cmp_op(
  self : ScopedFacts,
  f : @ssa.Func,
  op : @ssa.CmpOp,
  a0 : @ssa.ValueId,
  b0 : @ssa.ValueId,
  truth : Bool,
) -> ScopedFacts {
  let (shape0, swapped0) = lr_cmp_shape(op)
  let mut swapped = swapped0
  let mut shape = shape0
  if !truth {
    match shape0 {
      Ineq(signed, strict) => {
        // ¬(a < b) = b <= a、¬(a <= b) = b < a
        swapped = !swapped
        shape = Ineq(signed, !strict)
      }
      Eq => shape = Ne
      Ne => shape = Eq
      Other => return self
    }
  }
  let a = lr_resolve_alias(f, if swapped { b0 } else { a0 })
  let b = lr_resolve_alias(f, if swapped { a0 } else { b0 })
  match shape {
    Eq =>
      // a == b: 両者の事実の共通部分。片方が定数ならもう片方も定数。
      self.refine_eq(f, a, b)
    Ne =>
      // a != b: 範囲の穴は ValueFact で表せないので制約を課さない。
      self
    Ineq(signed, strict) => {
      let fa = self.get(f, a)
      let fb = self.get(f, b)
      if fa.ty != @ssa.I32 && fa.ty != @ssa.I64 {
        return self
      }
      if fb.ty != fa.ty {
        return self
      }
      let mut result = self
      if signed {
        // a <=s b（strict なら a <= b-1）。b.smin が狭ければ a.smax を絞る。
        let bound_a = if strict {
          if fb.smin > -9223372036854775808L {
            Some(fb.smin - 1L)
          } else {
            None
          }
        } else {
          Some(fb.smin)
        }
        match bound_a {
          Some(x) =>
            if x < fa.smax {
              result = result.with_fact(
                a,
                lr_refine_fact(fa, None, None, None, Some(x)),
              )
            }
          None => ()
        }
        // b.smin >= a.smax + 1（strict）/ a.smax（non-strict）
        let bound_b = if strict {
          if fa.smax < 9223372036854775807L {
            Some(fa.smax + 1L)
          } else {
            None
          }
        } else {
          Some(fa.smax)
        }
        match bound_b {
          Some(x) =>
            if x > fb.smin {
              result = result.with_fact(
                b,
                lr_refine_fact(fb, None, None, Some(x), None),
              )
            }
          None => ()
        }
      } else {
        let mask = lr_ty_mask_u(fa.ty)
        let bound_a = if strict {
          if fb.umin > 0UL {
            Some(fb.umin - 1UL)
          } else {
            None
          }
        } else {
          Some(fb.umin)
        }
        match bound_a {
          Some(x) =>
            if x < fa.umax {
              result = result.with_fact(
                a,
                lr_refine_fact(fa, None, Some(x), None, None),
              )
            }
          None => ()
        }
        let bound_b = if strict {
          if fa.umax < mask {
            Some(fa.umax + 1UL)
          } else {
            None
          }
        } else {
          Some(fa.umax)
        }
        match bound_b {
          Some(x) =>
            if x > fb.umin {
              result = result.with_fact(
                b,
                lr_refine_fact(fb, Some(x), None, None, None),
              )
            }
          None => ()
        }
      }
      result.with_relation({ lhs: a.index, rhs: b.index, signed, strict, })
    }
    Other => self
  }
}

///|
fn ScopedFacts::with_relation(
  self : ScopedFacts,
  rel : UpperRelation,
) -> ScopedFacts {
  let relations = self.relations.copy()
  relations.push(rel)
  { ranges: self.ranges, facts: self.facts, relations, }
}

///|
/// `a == b` の事実を重ねる。
fn ScopedFacts::refine_eq(
  self : ScopedFacts,
  f : @ssa.Func,
  a : @ssa.ValueId,
  b : @ssa.ValueId,
) -> ScopedFacts {
  let fa = self.get(f, a)
  let fb = self.get(f, b)
  let merged = lr_refine_fact(
    fa,
    Some(fb.umin),
    Some(fb.umax),
    Some(fb.smin),
    Some(fb.smax),
  )
  if merged.is_top() {
    return self
  }
  self.with_fact(a, merged).with_fact(b, merged)
}
