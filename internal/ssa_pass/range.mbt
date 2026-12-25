///|
/// Phase 9: 独立範囲解析（値の範囲・既知ビット・定数）と、Phase 10（BCE /
/// アドレス簡約）向けの事実 API。`docs/ssa/design.md` §12.29。
///
/// 位置づけ:
/// - **解析のみ**の独立パス。単体では IR を変更しない（`func` は恒等）。
///   `range` を ON にしても dump・生成コードは変わらず、統計（`range` の
///   applied/rejected）だけが増える。OFF なら完全に何もしない。
/// - 値型は i32/i64 の整数のみ。f32/f64・v128・参照型の値は「不明（⊤）」として
///   扱い、事実を記録しない。不明を `?` として dump する（`RangeAnalysis::dump`）。
/// - 事実は `ValueFact`（定数・符号なし範囲・符号付き範囲・既知 0/1 ビット）で、
///   `analyze_ranges(f)` が返す `RangeAnalysis` から ValueId 単位で引く。
///   範囲の問い合わせは `RangeAnalysis::get`、無ければ `ValueFact::top(type)`。
///
/// 健全性（保守性）の約束:
/// - すべての transfer は実際の値集合の上界を返す。i32/i64 の wrap、シフト量の
///   下位 5/6bit、符号拡張、0 除算 trap（trap し得る結果は ⊤）を考慮する。
///   不明・未対応は ⊤ に落とし、trap を削除するような書き換えは一切しない。
/// - ループ・分岐の合流は単一パスの保守的な近似: 領域入口の値は ⊤ から始め、
///   ループ運搬値は反復を跨いだ事実を持たない。`If`/`Block` の結果も ⊤。
/// - 既知ビットから導いた範囲・範囲から導いた符号範囲は交差（intersection）で
///   絞るだけ。矛盾した場合は ⊤ に戻す（false を返さない）。
/// - 定数は `Const`（i32/i64）と `LocalTee` の入力（同一値）から伝播する。
///   値レベル解析の結果は `constprop`/CSE には使わない（パスは独立）。
///
/// 正当性の根拠:
/// - 定数 fold: `int_fold.mbt` の値レベル意味論（`internal/lemmas/p9` の
///   `fold_*` 補題と `internal/lemmas/p5` の整数モデル）。
/// - `and`/`or`/`xor`/シフト/ローテートの既知ビット: ビット単位の定義どおり。
///   既知ゼロ/既知ワンの推移は `internal/lemmas/p9` の `known_bits_*` 補題。
/// - 範囲 transfer: `add/sub/mul` の wrap なし条件、`shl/shr_u/shr_s` の範囲、
///   `extend` の範囲は `internal/lemmas/p9` の `range_*` 補題。
/// - 0 除算・INT_MIN/-1 の trap は「結果を ⊤ にする」だけで、trap を消す判断は
///   しない（BCE 等の trap 削除は Phase 10 の独立パスと証明の責務）。
///
/// 統計:
/// - `applied`: 整数 transfer 規則が ⊤ より精密な事実を得た値の数（`Const` と
///   単なる別名 `LocalTee` は数えない）。
/// - `rejected`: 整数型の出力を持つが事実を得られなかった op の理由別件数
///   （`range:unsupported-op` = load/call/global/trunc/float cmp 等、
///   `range:unbounded` = 整数 transfer は対象内だが入力が不明、
///   `range:control-result` = block/loop/if の整数結果）。
///   浮動小数点・v128・参照型の出力値は範囲解析の対象外なので拒否件数にも数えない。

///|
/// i32/i64 値の範囲・既知ビット・定数からなる事実。
///
/// - `constant`: 既知の定数ビット列。i32 は下位 32bit をゼロ拡張した Int64、
///   i64 は 64bit のビット列そのもの（`reinterpret_as_int64` 相当）。
/// - `umin`/`umax`: 符号なし範囲（閉区間）。i32 は `[0, 0xFFFFFFFF]` が上限。
/// - `smin`/`smax`: 符号付き範囲（閉区間）。
/// - `known_zero`/`known_one`: 各ビットが 0/1 と分かっているマスク（幅の外の
///   ビットは 0）。両マスクは排他。
pub(all) struct ValueFact {
  ty : @ssa.SType
  constant : Int64?
  umin : UInt64
  umax : UInt64
  smin : Int64
  smax : Int64
  known_zero : Int64
  known_one : Int64
}

///|
/// その型の「何も分からない」事実（⊤）。
pub fn ValueFact::top(ty : @ssa.SType) -> ValueFact {
  match ty {
    @ssa.I32 =>
      {
        ty,
        constant: None,
        umin: 0UL,
        umax: 0xFFFFFFFFUL,
        smin: -2147483648L,
        smax: 2147483647L,
        known_zero: 0L,
        known_one: 0L,
      }
    @ssa.I64 =>
      {
        ty,
        constant: None,
        umin: 0UL,
        umax: 0xFFFFFFFFFFFFFFFFUL,
        smin: i64_min_value(),
        smax: 9223372036854775807L,
        known_zero: 0L,
        known_one: 0L,
      }
    _ =>
      {
        ty,
        constant: None,
        umin: 0UL,
        umax: 0UL,
        smin: 0L,
        smax: 0L,
        known_zero: 0L,
        known_one: 0L,
      }
  }
}

///|
/// 事実が ⊤（何も分からない）か。
pub fn ValueFact::is_top(self : ValueFact) -> Bool {
  if self.constant is Some(_) {
    return false
  }
  let top = ValueFact::top(self.ty)
  self.umin == top.umin &&
  self.umax == top.umax &&
  self.smin == top.smin &&
  self.smax == top.smax &&
  self.known_zero == top.known_zero &&
  self.known_one == top.known_one
}

///|
/// 定数 i32（i32 型の事実からのみ意味を持つ。無ければ None）。
pub fn ValueFact::constant_i32(self : ValueFact) -> Int32? {
  match self.constant {
    Some(bits) => Some(bits.to_int())
    None => None
  }
}

///|
/// 定数 i64（i64 型の事実からのみ意味を持つ。無ければ None）。
pub fn ValueFact::constant_i64(self : ValueFact) -> Int64? {
  self.constant
}

///|
fn range_ty_width(ty : @ssa.SType) -> Int32 {
  match ty {
    @ssa.I32 => 32
    @ssa.I64 => 64
    _ => 0
  }
}

///|
fn range_ty_mask_i64(ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => 0xFFFFFFFFL
    @ssa.I64 => -1L
    _ => 0L
  }
}

///|
fn range_ty_mask_u64(ty : @ssa.SType) -> UInt64 {
  match ty {
    @ssa.I32 => 0xFFFFFFFFUL
    @ssa.I64 => 0xFFFFFFFFFFFFFFFFUL
    _ => 0UL
  }
}

///|
fn range_ty_smin(ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => -2147483648L
    @ssa.I64 => i64_min_value()
    _ => 0L
  }
}

///|
fn range_ty_smax(ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => 2147483647L
    @ssa.I64 => 9223372036854775807L
    _ => 0L
  }
}

///|
fn range_ty_sign_bit(ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => 0x80000000L
    @ssa.I64 => i64_min_value()
    _ => 0L
  }
}

///|
/// 符号付き値 `s` を幅 `ty` の符号なしビット列へ写す（2 の補数）。
fn range_signed_to_unsigned(ty : @ssa.SType, s : Int64) -> UInt64 {
  match ty {
    @ssa.I32 => (s & 0xFFFFFFFFL).reinterpret_as_uint64()
    _ => s.reinterpret_as_uint64()
  }
}

///|
/// 符号なし範囲 `[umin, umax]` の値集合に対応する符号付き範囲（上界）。
fn range_signed_from_unsigned(
  ty : @ssa.SType,
  umin : UInt64,
  umax : UInt64,
) -> (Int64, Int64) {
  match ty {
    @ssa.I32 =>
      if umax <= 0x7FFFFFFFUL {
        (umin.reinterpret_as_int64(), umax.reinterpret_as_int64())
      } else if umin >= 0x80000000UL {
        (
          umin.reinterpret_as_int64() - 0x100000000L,
          umax.reinterpret_as_int64() - 0x100000000L,
        )
      } else {
        (-2147483648L, 2147483647L)
      }
    @ssa.I64 =>
      if umax < 0x8000000000000000UL {
        (umin.reinterpret_as_int64(), umax.reinterpret_as_int64())
      } else if umin >= 0x8000000000000000UL {
        (umin.reinterpret_as_int64(), umax.reinterpret_as_int64())
      } else {
        (i64_min_value(), 9223372036854775807L)
      }
    _ => (0L, 0L)
  }
}

///|
/// 幅 `ty` のビット列 `bits` から定数事実を作る。
fn fact_from_bits(ty : @ssa.SType, bits : Int64) -> ValueFact {
  match ty {
    @ssa.I32 => {
      let b = bits & 0xFFFFFFFFL
      let u = b.reinterpret_as_uint64()
      let s = if u >= 0x80000000UL { b - 0x100000000L } else { b }
      {
        ty,
        constant: Some(b),
        umin: u,
        umax: u,
        smin: s,
        smax: s,
        known_zero: b.lnot() & 0xFFFFFFFFL,
        known_one: b & 0xFFFFFFFFL,
      }
    }
    @ssa.I64 => {
      let u = bits.reinterpret_as_uint64()
      {
        ty,
        constant: Some(bits),
        umin: u,
        umax: u,
        smin: bits,
        smax: bits,
        known_zero: bits.lnot(),
        known_one: bits,
      }
    }
    _ => ValueFact::top(ty)
  }
}

///|
fn fact_const_i32(c : Int32) -> ValueFact {
  fact_from_bits(
    @ssa.I32,
    c.reinterpret_as_uint().to_uint64().reinterpret_as_int64(),
  )
}

///|
fn fact_const_i64(c : Int64) -> ValueFact {
  fact_from_bits(@ssa.I64, c)
}

///|
fn fact_of_const_lit(lit : @ssa.ConstLit) -> ValueFact? {
  match lit {
    @ssa.I32(c) => Some(fact_const_i32(c))
    @ssa.I64(c) => Some(fact_const_i64(c))
    _ => None
  }
}

///|
fn const_lit_of_fact(ty : @ssa.SType, bits : Int64) -> @ssa.ConstLit {
  match ty {
    @ssa.I32 => @ssa.I32(bits.to_int())
    @ssa.I64 => @ssa.I64(bits)
    _ => @ssa.I32(0)
  }
}

///|
/// 事実を正規化する（既知ビット・符号範囲・符号なし範囲を交差し、定数なら
/// 完全な定数事実にする）。矛盾した範囲は ⊤ に落とす。
fn ValueFact::normalized(self : ValueFact) -> ValueFact {
  let ty = self.ty
  match ty {
    @ssa.I32 | @ssa.I64 => ()
    _ => return self
  }
  if self.constant is Some(bits) {
    return fact_from_bits(ty, bits)
  }
  let mi = range_ty_mask_i64(ty)
  let mu = range_ty_mask_u64(ty)
  let kz = self.known_zero & mi
  let ko = self.known_one & mi
  if (kz & ko) != 0L {
    return ValueFact::top(ty)
  }
  let mut umin = self.umin
  let mut umax = self.umax
  if umin > mu {
    umin = 0UL
  }
  if umax > mu {
    umax = mu
  }
  if umin > umax {
    umin = 0UL
    umax = mu
  }
  let mut smin = self.smin
  let mut smax = self.smax
  if smin < range_ty_smin(ty) {
    smin = range_ty_smin(ty)
  }
  if smax > range_ty_smax(ty) {
    smax = range_ty_smax(ty)
  }
  if smin > smax {
    smin = range_ty_smin(ty)
    smax = range_ty_smax(ty)
  }
  // 既知ビットから符号なし範囲を絞る: 既知 1 は下限、既知 0 は上限。
  let unknown = kz.lnot() & mi
  let lo_bits = (ko & mi).reinterpret_as_uint64()
  let hi_bits = ((ko | unknown) & mi).reinterpret_as_uint64()
  if lo_bits > umin {
    umin = lo_bits
  }
  if hi_bits < umax {
    umax = hi_bits
  }
  if umin > umax {
    return ValueFact::top(ty)
  }
  let (slo, shi) = range_signed_from_unsigned(ty, umin, umax)
  if slo > smin {
    smin = slo
  }
  if shi < smax {
    smax = shi
  }
  if smin > smax {
    return ValueFact::top(ty)
  }
  // 符号付き範囲が非負または負に閉じているなら符号なし範囲へ戻す。
  if smin >= 0L {
    let slo_u = range_signed_to_unsigned(ty, smin)
    let shi_u = range_signed_to_unsigned(ty, smax)
    if slo_u > umin {
      umin = slo_u
    }
    if shi_u < umax {
      umax = shi_u
    }
  } else if smax < 0L {
    let slo_u = range_signed_to_unsigned(ty, smin)
    let shi_u = range_signed_to_unsigned(ty, smax)
    if slo_u > umin {
      umin = slo_u
    }
    if shi_u < umax {
      umax = shi_u
    }
  }
  if umin > umax || smin > smax {
    return ValueFact::top(ty)
  }
  let (slo2, shi2) = range_signed_from_unsigned(ty, umin, umax)
  if slo2 > smin {
    smin = slo2
  }
  if shi2 < smax {
    smax = shi2
  }
  if smin > smax || umin > umax {
    return ValueFact::top(ty)
  }
  if umin == umax {
    let bits = umin.reinterpret_as_int64() & mi
    return fact_from_bits(ty, bits)
  }
  { ty, constant: None, umin, umax, smin, smax, known_zero: kz, known_one: ko, }
}

///|
fn fact_make(
  ty : @ssa.SType,
  umin : UInt64,
  umax : UInt64,
  smin : Int64,
  smax : Int64,
  known_zero : Int64,
  known_one : Int64,
) -> ValueFact {
  let f : ValueFact = {
    ty,
    constant: None,
    umin,
    umax,
    smin,
    smax,
    known_zero,
    known_one,
  }
  f.normalized()
}

///|
fn fact_unsigned(ty : @ssa.SType, lo : UInt64, hi : UInt64) -> ValueFact {
  fact_make(ty, lo, hi, range_ty_smin(ty), range_ty_smax(ty), 0L, 0L)
}

///|
fn fact_known(ty : @ssa.SType, kz : Int64, ko : Int64) -> ValueFact {
  fact_make(
    ty,
    0UL,
    range_ty_mask_u64(ty),
    range_ty_smin(ty),
    range_ty_smax(ty),
    kz,
    ko,
  )
}

///|
fn fact_zero(ty : @ssa.SType) -> ValueFact {
  match ty {
    @ssa.I32 => fact_const_i32(0)
    _ => fact_const_i64(0L)
  }
}

///|
fn range_low_mask(ty : @ssa.SType, k : Int32) -> Int64 {
  let w = range_ty_width(ty)
  if k <= 0 {
    0L
  } else if k >= w {
    range_ty_mask_i64(ty)
  } else {
    ((1UL << k) - 1UL).reinterpret_as_int64() & range_ty_mask_i64(ty)
  }
}

///|
fn range_high_mask(ty : @ssa.SType, k : Int32) -> Int64 {
  let w = range_ty_width(ty)
  if k <= 0 {
    0L
  } else if k >= w {
    range_ty_mask_i64(ty)
  } else {
    range_ty_mask_i64(ty) & range_low_mask(ty, w - k).lnot()
  }
}

///|
fn range_bits_shl(v : Int64, k : Int32, ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 =>
      ((v & 0xFFFFFFFFL).reinterpret_as_uint64() << k).reinterpret_as_int64() &
      0xFFFFFFFFL
    _ => (v.reinterpret_as_uint64() << k).reinterpret_as_int64()
  }
}

///|
fn range_bits_shr_u(v : Int64, k : Int32, ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 =>
      ((v & 0xFFFFFFFFL).reinterpret_as_uint64() >> k).reinterpret_as_int64() &
      0xFFFFFFFFL
    _ => (v.reinterpret_as_uint64() >> k).reinterpret_as_int64()
  }
}

///|
fn range_bits_rotl(v : Int64, k : Int32, ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => {
      let x : Int32 = (v & 0xFFFFFFFFL).to_int()
      let r = rotl32_bits(x, k)
      r.reinterpret_as_uint().to_uint64().reinterpret_as_int64() & 0xFFFFFFFFL
    }
    _ => rotl64_bits(v, k.to_int64())
  }
}

///|
fn range_bits_rotr(v : Int64, k : Int32, ty : @ssa.SType) -> Int64 {
  match ty {
    @ssa.I32 => {
      let x : Int32 = (v & 0xFFFFFFFFL).to_int()
      let r = rotr32_bits(x, k)
      r.reinterpret_as_uint().to_uint64().reinterpret_as_int64() & 0xFFFFFFFFL
    }
    _ => rotr64_bits(v, k.to_int64())
  }
}

///|
/// 整数二項演算の範囲 transfer（`ty` はオペランド／結果の型）。
fn fact_bin(
  ty : @ssa.SType,
  op : @ssa.BinOp,
  a : ValueFact,
  b : ValueFact,
  same_input : Bool,
) -> ValueFact {
  if !binop_is_int(op) {
    return ValueFact::top(ty)
  }
  // 両オペランドが定数なら値レベル意味論で折り畳む（trap 時は ⊤ に落とす）。
  match (a.constant, b.constant) {
    (Some(x), Some(y)) => {
      let la = const_lit_of_fact(ty, x)
      let lb = const_lit_of_fact(ty, y)
      match fold_bin_const(op, la, lb) {
        Folded(lit) =>
          match fact_of_const_lit(lit) {
            Some(f) => return f
            None => return ValueFact::top(ty)
          }
        _ => return ValueFact::top(ty)
      }
    }
    _ => ()
  }
  match op {
    @ssa.I32And | @ssa.I64And => {
      if same_input {
        return a
      }
      let kz = a.known_zero | b.known_zero
      let ko = a.known_one & b.known_one
      fact_known(ty, kz, ko)
    }
    @ssa.I32Or | @ssa.I64Or => {
      if same_input {
        return a
      }
      let kz = a.known_zero & b.known_zero
      let ko = a.known_one | b.known_one
      fact_known(ty, kz, ko)
    }
    @ssa.I32Xor | @ssa.I64Xor => {
      if same_input {
        return fact_zero(ty)
      }
      let kz = (a.known_zero & b.known_zero) | (a.known_one & b.known_one)
      let ko = (a.known_one & b.known_zero) | (a.known_zero & b.known_one)
      fact_known(ty, kz, ko)
    }
    @ssa.I32Add | @ssa.I64Add => {
      match a.constant {
        Some(0L) => return b
        _ => ()
      }
      match b.constant {
        Some(0L) => return a
        _ => ()
      }
      let mu = range_ty_mask_u64(ty)
      // 符号なしで桁上げが起きない場合だけ範囲を足す（wrap を跨がない）。
      if a.umax <= mu - b.umax {
        fact_unsigned(ty, a.umin + b.umin, a.umax + b.umax)
      } else {
        ValueFact::top(ty)
      }
    }
    @ssa.I32Sub | @ssa.I64Sub => {
      match b.constant {
        Some(0L) => return a
        _ => ()
      }
      if same_input {
        return fact_zero(ty)
      }
      if a.umin >= b.umax {
        fact_unsigned(ty, a.umin - b.umax, a.umax - b.umin)
      } else {
        ValueFact::top(ty)
      }
    }
    @ssa.I32Mul | @ssa.I64Mul => {
      match a.constant {
        Some(0L) => return fact_zero(ty)
        Some(1L) => return b
        _ => ()
      }
      match b.constant {
        Some(0L) => return fact_zero(ty)
        Some(1L) => return a
        _ => ()
      }
      let mu = range_ty_mask_u64(ty)
      if b.umax != 0UL && a.umax <= mu / b.umax {
        fact_unsigned(ty, a.umin * b.umin, a.umax * b.umax)
      } else {
        ValueFact::top(ty)
      }
    }
    @ssa.I32Shl
    | @ssa.I64Shl
    | @ssa.I32ShrS
    | @ssa.I64ShrS
    | @ssa.I32ShrU
    | @ssa.I64ShrU
    | @ssa.I32Rotl
    | @ssa.I64Rotl
    | @ssa.I32Rotr
    | @ssa.I64Rotr =>
      match b.constant {
        None => ValueFact::top(ty)
        Some(kbits) => {
          let w = range_ty_width(ty)
          let k = (kbits & (w - 1).to_int64()).to_int()
          if k == 0 {
            return a
          }
          match op {
            @ssa.I32Shl | @ssa.I64Shl => {
              let kz = (
                  range_bits_shl(a.known_zero, k, ty) | range_low_mask(ty, k)
                ) &
                range_ty_mask_i64(ty)
              let ko = range_bits_shl(a.known_one, k, ty) &
                range_ty_mask_i64(ty)
              let mu = range_ty_mask_u64(ty)
              if a.umax <= mu >> k {
                fact_make(
                  ty,
                  a.umin << k,
                  a.umax << k,
                  range_ty_smin(ty),
                  range_ty_smax(ty),
                  kz,
                  ko,
                )
              } else {
                fact_known(ty, kz, ko)
              }
            }
            @ssa.I32ShrU | @ssa.I64ShrU => {
              let kz = range_bits_shr_u(a.known_zero, k, ty) |
                range_high_mask(ty, k)
              let ko = range_bits_shr_u(a.known_one, k, ty)
              fact_make(
                ty,
                a.umin >> k,
                a.umax >> k,
                range_ty_smin(ty),
                range_ty_smax(ty),
                kz,
                ko,
              )
            }
            @ssa.I32ShrS | @ssa.I64ShrS => {
              let sign = range_ty_sign_bit(ty)
              let high = range_high_mask(ty, k)
              let mi = range_ty_mask_i64(ty)
              let kz_shift = range_bits_shr_u(a.known_zero, k, ty)
              let ko_shift = range_bits_shr_u(a.known_one, k, ty)
              let kz = if (a.known_zero & sign) != 0L {
                kz_shift | high
              } else {
                kz_shift & high.lnot() & mi
              }
              let ko = if (a.known_one & sign) != 0L {
                ko_shift | high
              } else {
                ko_shift & high.lnot() & mi
              }
              fact_make(
                ty,
                0UL,
                range_ty_mask_u64(ty),
                a.smin >> k,
                a.smax >> k,
                kz,
                ko,
              )
            }
            @ssa.I32Rotl | @ssa.I64Rotl => {
              let kz = range_bits_rotl(a.known_zero, k, ty) &
                range_ty_mask_i64(ty)
              let ko = range_bits_rotl(a.known_one, k, ty) &
                range_ty_mask_i64(ty)
              fact_known(ty, kz, ko)
            }
            _ => {
              let kz = range_bits_rotr(a.known_zero, k, ty) &
                range_ty_mask_i64(ty)
              let ko = range_bits_rotr(a.known_one, k, ty) &
                range_ty_mask_i64(ty)
              fact_known(ty, kz, ko)
            }
          }
        }
      }
    _ => ValueFact::top(ty)
  }
}

///|
/// 整数比較の範囲 transfer（結果は i32 の 0/1）。
fn fact_cmp(
  op_ty : @ssa.SType,
  cmpop : @ssa.CmpOp,
  a : ValueFact,
  b : ValueFact,
) -> ValueFact {
  if !cmpop_is_int(cmpop) {
    return ValueFact::top(@ssa.I32)
  }
  match (a.constant, b.constant) {
    (Some(x), Some(y)) => {
      let la = const_lit_of_fact(op_ty, x)
      let lb = const_lit_of_fact(op_ty, y)
      match fold_cmp_const(cmpop, la, lb) {
        Folded(lit) =>
          match fact_of_const_lit(lit) {
            Some(f) => return f
            None => ()
          }
        _ => ()
      }
    }
    _ => ()
  }
  // 結果は常に 0/1（bit0 のみ不明、上位 31bit は既知 0）。
  fact_make(@ssa.I32, 0UL, 1UL, 0L, 1L, 0xFFFFFFFEL, 0L)
}

///|
/// 整数単項演算の範囲 transfer。
fn fact_un(
  op : @ssa.UnOp,
  operand_ty : @ssa.SType,
  result_ty : @ssa.SType,
  a : ValueFact,
) -> ValueFact {
  if !unop_is_int(op) {
    return ValueFact::top(result_ty)
  }
  match a.constant {
    Some(bits) => {
      let l = const_lit_of_fact(operand_ty, bits)
      match fold_un_const(op, l) {
        Folded(lit) =>
          match fact_of_const_lit(lit) {
            Some(f) => return f
            None => ()
          }
        _ => ()
      }
    }
    None => ()
  }
  match op {
    @ssa.I32Clz | @ssa.I32Ctz | @ssa.I32Popcnt =>
      fact_make(@ssa.I32, 0UL, 32UL, 0L, 32L, 0xFFFFFFC0L, 0L)
    @ssa.I64Clz | @ssa.I64Ctz | @ssa.I64Popcnt =>
      fact_make(@ssa.I64, 0UL, 64UL, 0L, 64L, -128L, 0L)
    @ssa.I32Eqz =>
      if a.known_one != 0L {
        fact_const_i32(0)
      } else if a.umax == 0UL {
        fact_const_i32(1)
      } else {
        fact_make(@ssa.I32, 0UL, 1UL, 0L, 1L, 0xFFFFFFFEL, 0L)
      }
    @ssa.I64Eqz =>
      if a.known_one != 0L {
        fact_const_i32(0)
      } else if a.umax == 0UL {
        fact_const_i32(1)
      } else {
        fact_make(@ssa.I32, 0UL, 1UL, 0L, 1L, 0xFFFFFFFEL, 0L)
      }
    @ssa.I32WrapI64 => {
      let kz = a.known_zero & 0xFFFFFFFFL
      let ko = a.known_one & 0xFFFFFFFFL
      if a.umax <= 0xFFFFFFFFUL {
        fact_make(@ssa.I32, a.umin, a.umax, -2147483648L, 2147483647L, kz, ko)
      } else {
        fact_make(
          @ssa.I32,
          0UL,
          0xFFFFFFFFUL,
          -2147483648L,
          2147483647L,
          kz,
          ko,
        )
      }
    }
    @ssa.I64ExtendI32U => {
      // 下位 32bit を引き継ぎ、上位 32bit は既知 0。
      let kz = (a.known_zero & 0xFFFFFFFFL) | 0xFFFFFFFFL.lnot()
      let ko = a.known_one & 0xFFFFFFFFL
      fact_make(@ssa.I64, a.umin, a.umax, 0L, 9223372036854775807L, kz, ko)
    }
    @ssa.I64ExtendI32S => {
      let low = 0xFFFFFFFFL
      let high = 0xFFFFFFFFL.lnot()
      let sign = 0x80000000L
      let mut kz = a.known_zero & low
      let mut ko = a.known_one & low
      if (a.known_zero & sign) != 0L {
        kz = kz | high
      } else if (a.known_one & sign) != 0L {
        ko = ko | high
      }
      let mut umin = 0UL
      let mut umax = range_ty_mask_u64(@ssa.I64)
      if a.smin >= 0L {
        umin = range_signed_to_unsigned(@ssa.I64, a.smin)
        umax = range_signed_to_unsigned(@ssa.I64, a.smax)
      }
      fact_make(@ssa.I64, umin, umax, a.smin, a.smax, kz, ko)
    }
    @ssa.I32Extend8S => {
      let kz = a.known_zero & 0xFFL
      let ko = a.known_one & 0xFFL
      fact_sign_extend_known(@ssa.I32, 0x80L, 0xFFL, -128L, 127L, kz, ko, a)
    }
    @ssa.I32Extend16S => {
      let kz = a.known_zero & 0xFFFFL
      let ko = a.known_one & 0xFFFFL
      fact_sign_extend_known(
        @ssa.I32,
        0x8000L,
        0xFFFFL,
        -32768L,
        32767L,
        kz,
        ko,
        a,
      )
    }
    @ssa.I64Extend8S => {
      let kz = a.known_zero & 0xFFL
      let ko = a.known_one & 0xFFL
      fact_sign_extend_known(@ssa.I64, 0x80L, 0xFFL, -128L, 127L, kz, ko, a)
    }
    @ssa.I64Extend16S => {
      let kz = a.known_zero & 0xFFFFL
      let ko = a.known_one & 0xFFFFL
      fact_sign_extend_known(
        @ssa.I64,
        0x8000L,
        0xFFFFL,
        -32768L,
        32767L,
        kz,
        ko,
        a,
      )
    }
    @ssa.I64Extend32S => {
      let kz = a.known_zero & 0xFFFFFFFFL
      let ko = a.known_one & 0xFFFFFFFFL
      fact_sign_extend_known(
        @ssa.I64,
        0x80000000L,
        0xFFFFFFFFL,
        -2147483648L,
        2147483647L,
        kz,
        ko,
        a,
      )
    }
    _ => ValueFact::top(result_ty)
  }
}

///|
/// 下位 `low_mask` ビットを符号ビット `sign_bit` で上位へ複製する範囲 transfer
/// （extend8_s/16_s/32_s 共通）。結果の符号付き範囲は常に `[smin, smax]`。
fn fact_sign_extend_known(
  ty : @ssa.SType,
  sign_bit : Int64,
  low_mask : Int64,
  smin : Int64,
  smax : Int64,
  low_kz : Int64,
  low_ko : Int64,
  a : ValueFact,
) -> ValueFact {
  let high = range_ty_mask_i64(ty) & low_mask.lnot()
  let mut kz = low_kz
  let mut ko = low_ko
  if (a.known_zero & sign_bit) != 0L {
    kz = kz | high
  } else if (a.known_one & sign_bit) != 0L {
    ko = ko | high
  }
  fact_make(ty, 0UL, range_ty_mask_u64(ty), smin, smax, kz, ko)
}

///|
/// select の範囲 transfer。cond が定数なら選ばれた枝、そうでなければ join。
fn fact_select(cond : ValueFact, a : ValueFact, b : ValueFact) -> ValueFact {
  match cond.constant {
    Some(bits) => if bits != 0L { a } else { b }
    None => {
      let constant = match (a.constant, b.constant) {
        (Some(x), Some(y)) => if x == y { Some(x) } else { None }
        _ => None
      }
      let f : ValueFact = {
        ty: a.ty,
        constant,
        umin: if a.umin < b.umin {
          a.umin
        } else {
          b.umin
        },
        umax: if a.umax > b.umax {
          a.umax
        } else {
          b.umax
        },
        smin: if a.smin < b.smin {
          a.smin
        } else {
          b.smin
        },
        smax: if a.smax > b.smax {
          a.smax
        } else {
          b.smax
        },
        known_zero: a.known_zero & b.known_zero,
        known_one: a.known_one & b.known_one,
      }
      f.normalized()
    }
  }
}

///|
/// 範囲解析の結果。`facts` は「⊤ でない」整数値の事実だけを持つ
/// （無い値は `ValueFact::top` として扱う）。
pub(all) struct RangeAnalysis {
  /// ValueId の index で直接引く稠密配列（長さは解析対象関数の値数）。
  /// 範囲外・未解析の値は `None`。
  facts : FixedArray[ValueFact?]
  applied : Int32
  rejected : Array[(String, Int32)]
}

///|
/// 値 `v` の非自明な事実。未知・非整数・範囲外の ValueId は `None`。
pub fn RangeAnalysis::get(self : RangeAnalysis, v : @ssa.ValueId) -> ValueFact? {
  let i = v.index
  if i < 0 || i >= self.facts.length() {
    return None
  }
  self.facts[i]
}

///|
/// 値 `v` の事実（無ければその型の ⊤）。
pub fn RangeAnalysis::fact_or_top(
  self : RangeAnalysis,
  f : @ssa.Func,
  v : @ssa.ValueId,
) -> ValueFact {
  match self.get(v) {
    Some(fact) => fact
    None => {
      let ty = if v.index >= 0 && v.index < f.values.length() {
        f.values[v.index]
      } else {
        @ssa.I32
      }
      ValueFact::top(ty)
    }
  }
}

///|
fn range_type_name(ty : @ssa.SType) -> String {
  match ty {
    @ssa.I32 => "i32"
    @ssa.I64 => "i64"
    @ssa.F32 => "f32"
    @ssa.F64 => "f64"
    @ssa.V128 => "v128"
    @ssa.FuncRef => "funcref"
    @ssa.ExternRef => "externref"
  }
}

///|
/// 決定的な事実 dump。値 ID 順に 1 行ずつ:
///   `v3 : i32 const=0x... umin=... umax=... smin=... smax=... kz=0x... ko=0x...`
/// 事実が無い値（不明）は `v0 : i32 ?`。数値はすべて 10 進（ビット列・マスクは
/// 16 進）。Map の反復順に依存しない。
pub fn RangeAnalysis::dump(self : RangeAnalysis, f : @ssa.Func) -> String {
  let sb = StringBuilder()
  for i = 0; i < f.values.length(); i = i + 1 {
    let ty = f.values[i]
    sb.write_string("v")
    sb.write_string(i.to_string())
    sb.write_string(" : ")
    sb.write_string(range_type_name(ty))
    let stored : ValueFact? = if i >= 0 && i < self.facts.length() {
      self.facts[i]
    } else {
      None
    }
    match stored {
      Some(fact) =>
        if fact.is_top() {
          sb.write_string(" ?")
        } else {
          sb.write_string(" ")
          match fact.constant {
            Some(bits) => {
              sb.write_string("const=0x")
              sb.write_string(bits.reinterpret_as_uint64().to_string(radix=16))
            }
            None => sb.write_string("const=-")
          }
          sb.write_string(" umin=")
          sb.write_string(fact.umin.to_string(radix=10))
          sb.write_string(" umax=")
          sb.write_string(fact.umax.to_string(radix=10))
          sb.write_string(" smin=")
          sb.write_string(fact.smin.to_string())
          sb.write_string(" smax=")
          sb.write_string(fact.smax.to_string())
          sb.write_string(" kz=0x")
          sb.write_string(
            fact.known_zero.reinterpret_as_uint64().to_string(radix=16),
          )
          sb.write_string(" ko=0x")
          sb.write_string(
            fact.known_one.reinterpret_as_uint64().to_string(radix=16),
          )
        }
      None => sb.write_string(" ?")
    }
    sb.write_string("\n")
  }
  sb.to_string()
}

///|
priv struct RangeCtx {
  f : @ssa.Func
  facts : FixedArray[ValueFact?]
  mut applied : Int32
  rejected : Map[String, Int32]
}

///|
fn range_ctx_fact(ctx : RangeCtx, v : @ssa.ValueId) -> ValueFact {
  let i = v.index
  if i >= 0 && i < ctx.facts.length() {
    match ctx.facts[i] {
      Some(fact) => return fact
      None => ()
    }
  }
  let ty = if i >= 0 && i < ctx.f.values.length() {
    ctx.f.values[i]
  } else {
    @ssa.I32
  }
  ValueFact::top(ty)
}

///|
/// 事実の記録。範囲外の ValueId は無視する（解析は保守的に ⊤ のまま）。
fn range_ctx_set_fact(
  ctx : RangeCtx,
  v : @ssa.ValueId,
  fact : ValueFact,
) -> Unit {
  let i = v.index
  if i >= 0 && i < ctx.facts.length() {
    ctx.facts[i] = Some(fact)
  }
}

///|
fn range_ctx_reject(ctx : RangeCtx, key : String) -> Unit {
  match ctx.rejected.get(key) {
    Some(n) => ctx.rejected[key] = n + 1
    None => ctx.rejected[key] = 1
  }
}

///|
fn range_ctx_value_type(ctx : RangeCtx, v : @ssa.ValueId) -> @ssa.SType {
  if v.index >= 0 && v.index < ctx.f.values.length() {
    ctx.f.values[v.index]
  } else {
    @ssa.I32
  }
}

///|
/// 1 演算の解析。整数型の出力を持つ op だけを対象にする（非整数型の出力は
/// 範囲解析の対象外として静かに飛ばす）。`Const` は事実を記録するが applied に
/// 数えない（定数そのものは規則適用ではない）。
fn range_analyze_op(ctx : RangeCtx, op : @ssa.Op) -> Unit {
  match op_output(op.kind) {
    None => ()
    Some(out) => {
      let ty = range_ctx_value_type(ctx, out)
      match ty {
        @ssa.I32 | @ssa.I64 => range_analyze_int_op(ctx, op, out, ty)
        _ => ()
      }
    }
  }
}

///|
fn range_analyze_int_op(
  ctx : RangeCtx,
  op : @ssa.Op,
  out : @ssa.ValueId,
  ty : @ssa.SType,
) -> Unit {
  match op.kind {
    @ssa.Const(@ssa.I32(c), _) =>
      range_ctx_set_fact(ctx, out, fact_const_i32(c))
    @ssa.Const(@ssa.I64(c), _) =>
      range_ctx_set_fact(ctx, out, fact_const_i64(c))
    @ssa.Const(_, _) => ()
    @ssa.LocalTee(_, src, _) => {
      let f = range_ctx_fact(ctx, src)
      if !f.is_top() {
        range_ctx_set_fact(ctx, out, f)
      }
    }
    @ssa.Bin(binop, lhs, rhs, _) =>
      if !binop_is_int(binop) {
        range_ctx_reject(ctx, "range:unsupported-op")
      } else {
        let a = range_ctx_fact(ctx, lhs)
        let b = range_ctx_fact(ctx, rhs)
        let fact = fact_bin(ty, binop, a, b, lhs.index == rhs.index)
        if fact.is_top() {
          range_ctx_reject(ctx, "range:unbounded")
        } else {
          range_ctx_set_fact(ctx, out, fact)
          ctx.applied = ctx.applied + 1
        }
      }
    @ssa.Un(unop, input, _) =>
      if !unop_is_int(unop) {
        range_ctx_reject(ctx, "range:unsupported-op")
      } else {
        let operand_ty = range_ctx_value_type(ctx, input)
        let a = range_ctx_fact(ctx, input)
        let fact = fact_un(unop, operand_ty, ty, a)
        if fact.is_top() {
          range_ctx_reject(ctx, "range:unbounded")
        } else {
          range_ctx_set_fact(ctx, out, fact)
          ctx.applied = ctx.applied + 1
        }
      }
    @ssa.Cmp(cmpop, lhs, rhs, _) =>
      if !cmpop_is_int(cmpop) {
        range_ctx_reject(ctx, "range:unsupported-op")
      } else {
        let operand_ty = range_ctx_value_type(ctx, lhs)
        let a = range_ctx_fact(ctx, lhs)
        let b = range_ctx_fact(ctx, rhs)
        let fact = fact_cmp(operand_ty, cmpop, a, b)
        if fact.is_top() {
          range_ctx_reject(ctx, "range:unbounded")
        } else {
          range_ctx_set_fact(ctx, out, fact)
          ctx.applied = ctx.applied + 1
        }
      }
    @ssa.Select(cond, a, b, _) => {
      let cf = range_ctx_fact(ctx, cond)
      let af = range_ctx_fact(ctx, a)
      let bf = range_ctx_fact(ctx, b)
      let fact = fact_select(cf, af, bf)
      if fact.is_top() {
        range_ctx_reject(ctx, "range:unbounded")
      } else {
        range_ctx_set_fact(ctx, out, fact)
        ctx.applied = ctx.applied + 1
      }
    }
    _ => range_ctx_reject(ctx, "range:unsupported-op")
  }
}

///|
fn range_analyze_region(ctx : RangeCtx, root_region : @ssa.Region) -> Unit {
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
    match op.kind {
      @ssa.Block(_, child, outs) | @ssa.Loop(_, child, outs) => {
        for v in outs {
          let ty = range_ctx_value_type(ctx, v)
          match ty {
            @ssa.I32 | @ssa.I64 => range_ctx_reject(ctx, "range:control-result")
            _ => ()
          }
        }
        stack.push((child, 0))
      }
      @ssa.If(_, _, then_region, else_region, outs) => {
        for v in outs {
          let ty = range_ctx_value_type(ctx, v)
          match ty {
            @ssa.I32 | @ssa.I64 => range_ctx_reject(ctx, "range:control-result")
            _ => ()
          }
        }
        stack.push((else_region, 0))
        stack.push((then_region, 0))
      }
      @ssa.LegacyTry(_, body, catches, _, outs) => {
        for v in outs {
          let ty = range_ctx_value_type(ctx, v)
          match ty {
            @ssa.I32 | @ssa.I64 => range_ctx_reject(ctx, "range:control-result")
            _ => ()
          }
        }
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          stack.push((catches[i].region, 0))
        }
        stack.push((body, 0))
      }
      _ => range_analyze_op(ctx, op)
    }
  }
}

///|
/// 範囲解析の入口（独立・解析のみ）。IR は変更しない。
pub fn analyze_ranges(f : @ssa.Func) -> RangeAnalysis {
  let facts : FixedArray[ValueFact?] = FixedArray::make(f.values.length(), None)
  let ctx : RangeCtx = { f, facts, applied: 0, rejected: Map([]), }
  range_analyze_region(ctx, f.body)
  {
    facts: ctx.facts,
    applied: ctx.applied,
    rejected: rejected_list(ctx.rejected),
  }
}
