///|
/// Phase 9: 整数（i32/i64）の値レベル定数折り畳み。
///
/// ここで実装するのは **Wasm の整数演算の意味論**（`docs/ssa/design.md` §4.3、
/// `internal/moon_backend/lower.mbt` と Legacy `emitter_func.mbt` の `@rt.*`
/// ヘルパと同じ意味）だけである:
/// - add/sub/mul/and/or/xor は 2 の補数 wrap。
/// - shl/shr_s/shr_u/rotl/rotr はシフト量の下位 5bit（i32）/ 6bit（i64）だけを見る。
/// - div_s は `b == 0` または `(a == MIN, b == -1)` で trap、div_u/rem_s/rem_u は
///   `b == 0` で trap、`rem_s(MIN, -1) == 0` は trap しない（design §4.5）。
/// - clz/ctz/popcnt は MoonBit の組込み（`@rt` ヘルパと同じ）を使う。
/// - extend8_s/16_s/32_s はシフトによる符号拡張、extend_i32_s/u は
///   `to_int64()` / `reinterpret_as_uint().to_uint64()` と同値。
///
/// 浮動小数点（NaN payload・丸め・符号付きゼロ・`snan`）と v128/参照型は対象外で、
/// `Unsupported` を返す。trap し得る場合は `Traps` を返し、呼び出し側は
/// 折り畳まず元の演算と trap を保存する（`constprop.mbt`）。
///
/// 証明との対応: 値レベル補題は `internal/lemmas/p9`。整数演算のモデルは
/// `internal/lemmas/p5/p5_models.mbtp` の `low_bits`/`sext64`/`zext64` と整合する。
/// 折り畳み結果と実行時ヘルパの一致は差分テスト（`internal/ssa_pass` の
/// wbtest と `tools/ssa_e2e`）で固定し、MoonBit 組込みとの対応は仮定である
/// （`README.mbt.md` と同じ扱い）。

///|
/// 1 個の定数演算の折り畳み結果。
priv enum FoldOutcome {
  /// 折り畳み成功（結果の定数）。
  Folded(@ssa.ConstLit)
  /// 演算は対象内だが trap 条件が成り立つ（または成り得る）。折り畳まない。
  Traps
  /// 浮動小数点・v128・参照型など、整数折り畳みの対象外。
  Unsupported
}

///|
/// i32 の回転（`@rt.i32_rotl` / `i32_rotr` と同じ式）。
fn rotl32_bits(x : Int32, k : Int32) -> Int32 {
  let k = k & 31
  if k == 0 {
    x
  } else {
    let u = x.reinterpret_as_uint()
    ((u << k) | (u >> (32 - k))).reinterpret_as_int()
  }
}

///|
fn rotr32_bits(x : Int32, k : Int32) -> Int32 {
  let k = k & 31
  if k == 0 {
    x
  } else {
    let u = x.reinterpret_as_uint()
    ((u >> k) | (u << (32 - k))).reinterpret_as_int()
  }
}

///|
/// i64 の回転（`@rt.i64_rotl` / `i64_rotr` と同じ式）。
fn rotl64_bits(x : Int64, k : Int64) -> Int64 {
  let k = (k & 63L).to_int()
  if k == 0 {
    x
  } else {
    let u = x.reinterpret_as_uint64()
    ((u << k) | (u >> (64 - k))).reinterpret_as_int64()
  }
}

///|
fn rotr64_bits(x : Int64, k : Int64) -> Int64 {
  let k = (k & 63L).to_int()
  if k == 0 {
    x
  } else {
    let u = x.reinterpret_as_uint64()
    ((u >> k) | (u << (64 - k))).reinterpret_as_int64()
  }
}

///|
/// i64 の最小値（`-2^63`）。リテラル `-9223372036854775808L` の解釈に依存しない。
fn i64_min_value() -> Int64 {
  -9223372036854775807L - 1L
}

///|
/// i32 の定数二項演算。div/rem の trap 条件を判定し、trap する場合は
/// `Traps` を返す（折り畳みで trap を消さない）。
fn fold_i32_bin(op : @ssa.BinOp, x : Int32, y : Int32) -> FoldOutcome {
  match op {
    @ssa.I32Add => Folded(@ssa.I32(x + y))
    @ssa.I32Sub => Folded(@ssa.I32(x - y))
    @ssa.I32Mul => Folded(@ssa.I32(x * y))
    @ssa.I32DivS =>
      if y == 0 || (x == -2147483648 && y == -1) {
        Traps
      } else {
        Folded(@ssa.I32(x / y))
      }
    @ssa.I32DivU =>
      if y == 0 {
        Traps
      } else {
        Folded(
          @ssa.I32(
            (x.reinterpret_as_uint() / y.reinterpret_as_uint()).reinterpret_as_int(),
          ),
        )
      }
    @ssa.I32RemS =>
      if y == 0 {
        Traps
      } else if x == -2147483648 && y == -1 {
        // Wasm 仕様: rem_s(MIN, -1) = 0（trap しない）。
        Folded(@ssa.I32(0))
      } else {
        Folded(@ssa.I32(x % y))
      }
    @ssa.I32RemU =>
      if y == 0 {
        Traps
      } else {
        Folded(
          @ssa.I32(
            (x.reinterpret_as_uint() % y.reinterpret_as_uint()).reinterpret_as_int(),
          ),
        )
      }
    @ssa.I32And => Folded(@ssa.I32(x & y))
    @ssa.I32Or => Folded(@ssa.I32(x | y))
    @ssa.I32Xor => Folded(@ssa.I32(x ^ y))
    @ssa.I32Shl => Folded(@ssa.I32(x << (y & 31)))
    @ssa.I32ShrS => Folded(@ssa.I32(x >> (y & 31)))
    @ssa.I32ShrU =>
      Folded(
        @ssa.I32((x.reinterpret_as_uint() >> (y & 31)).reinterpret_as_int()),
      )
    @ssa.I32Rotl => Folded(@ssa.I32(rotl32_bits(x, y)))
    @ssa.I32Rotr => Folded(@ssa.I32(rotr32_bits(x, y)))
    _ => Unsupported
  }
}

///|
/// i64 の定数二項演算（trap 条件は i32 と同じ規則）。
fn fold_i64_bin(op : @ssa.BinOp, x : Int64, y : Int64) -> FoldOutcome {
  match op {
    @ssa.I64Add => Folded(@ssa.I64(x + y))
    @ssa.I64Sub => Folded(@ssa.I64(x - y))
    @ssa.I64Mul => Folded(@ssa.I64(x * y))
    @ssa.I64DivS =>
      if y == 0L || (x == i64_min_value() && y == -1L) {
        Traps
      } else {
        Folded(@ssa.I64(x / y))
      }
    @ssa.I64DivU =>
      if y == 0L {
        Traps
      } else {
        Folded(
          @ssa.I64(
            (x.reinterpret_as_uint64() / y.reinterpret_as_uint64()).reinterpret_as_int64(),
          ),
        )
      }
    @ssa.I64RemS =>
      if y == 0L {
        Traps
      } else if x == i64_min_value() && y == -1L {
        Folded(@ssa.I64(0L))
      } else {
        Folded(@ssa.I64(x % y))
      }
    @ssa.I64RemU =>
      if y == 0L {
        Traps
      } else {
        Folded(
          @ssa.I64(
            (x.reinterpret_as_uint64() % y.reinterpret_as_uint64()).reinterpret_as_int64(),
          ),
        )
      }
    @ssa.I64And => Folded(@ssa.I64(x & y))
    @ssa.I64Or => Folded(@ssa.I64(x | y))
    @ssa.I64Xor => Folded(@ssa.I64(x ^ y))
    @ssa.I64Shl => Folded(@ssa.I64(x << (y.to_int() & 63)))
    @ssa.I64ShrS => Folded(@ssa.I64(x >> (y.to_int() & 63)))
    @ssa.I64ShrU =>
      Folded(
        @ssa.I64(
          (x.reinterpret_as_uint64() >> (y.to_int() & 63)).reinterpret_as_int64(),
        ),
      )
    @ssa.I64Rotl => Folded(@ssa.I64(rotl64_bits(x, y)))
    @ssa.I64Rotr => Folded(@ssa.I64(rotr64_bits(x, y)))
    _ => Unsupported
  }
}

///|
/// 定数二項演算の折り畳み。オペランドの型と op の幅が一致しない場合は
/// `Unsupported`（Verifier 済み IR では起きないが、防御的に扱う）。
fn fold_bin_const(
  op : @ssa.BinOp,
  lhs : @ssa.ConstLit,
  rhs : @ssa.ConstLit,
) -> FoldOutcome {
  match (lhs, rhs) {
    (@ssa.I32(x), @ssa.I32(y)) => fold_i32_bin(op, x, y)
    (@ssa.I64(x), @ssa.I64(y)) => fold_i64_bin(op, x, y)
    _ => Unsupported
  }
}

///|
/// i32 の定数単項演算。浮動小数点・trunc・reinterpret は `Unsupported`。
fn fold_i32_un(op : @ssa.UnOp, x : Int32) -> FoldOutcome {
  match op {
    @ssa.I32Clz => Folded(@ssa.I32(x.clz()))
    @ssa.I32Ctz => Folded(@ssa.I32(x.ctz()))
    @ssa.I32Popcnt => Folded(@ssa.I32(x.popcnt()))
    @ssa.I32Eqz => Folded(@ssa.I32(if x == 0 { 1 } else { 0 }))
    @ssa.I32Extend8S => Folded(@ssa.I32(x << 24 >> 24))
    @ssa.I32Extend16S => Folded(@ssa.I32(x << 16 >> 16))
    _ => Unsupported
  }
}

///|
/// i64 の定数単項演算。
fn fold_i64_un(op : @ssa.UnOp, x : Int64) -> FoldOutcome {
  match op {
    @ssa.I64Clz => Folded(@ssa.I64(x.clz().to_int64()))
    @ssa.I64Ctz => Folded(@ssa.I64(x.ctz().to_int64()))
    @ssa.I64Popcnt => Folded(@ssa.I64(x.popcnt().to_int64()))
    @ssa.I64Eqz => Folded(@ssa.I32(if x == 0L { 1 } else { 0 }))
    @ssa.I64Extend8S => Folded(@ssa.I64(x << 56 >> 56))
    @ssa.I64Extend16S => Folded(@ssa.I64(x << 48 >> 48))
    @ssa.I64Extend32S => Folded(@ssa.I64(x << 32 >> 32))
    _ => Unsupported
  }
}

///|
/// 定数単項演算の折り畳み。幅をまたぐ `wrap`/`extend_i32_s/u` も含む。
fn fold_un_const(op : @ssa.UnOp, input : @ssa.ConstLit) -> FoldOutcome {
  match (op, input) {
    (@ssa.I32WrapI64, @ssa.I64(x)) => Folded(@ssa.I32(x.to_int()))
    (@ssa.I64ExtendI32S, @ssa.I32(x)) => Folded(@ssa.I64(x.to_int64()))
    (@ssa.I64ExtendI32U, @ssa.I32(x)) =>
      Folded(
        @ssa.I64(x.reinterpret_as_uint().to_uint64().reinterpret_as_int64()),
      )
    (_, @ssa.I32(x)) => fold_i32_un(op, x)
    (_, @ssa.I64(x)) => fold_i64_un(op, x)
    _ => Unsupported
  }
}

///|
/// 整数比較の 0/1 結果。浮動小数点比較は `Unsupported`（NaN の順序は整数比較の
/// 意味論ではないため、NaN を扱う経路に折り畳みを広げない）。
fn fold_cmp_const(
  op : @ssa.CmpOp,
  lhs : @ssa.ConstLit,
  rhs : @ssa.ConstLit,
) -> FoldOutcome {
  match (lhs, rhs) {
    (@ssa.I32(a), @ssa.I32(b)) =>
      match op {
        @ssa.I32Eq => Folded(@ssa.I32(if a == b { 1 } else { 0 }))
        @ssa.I32Ne => Folded(@ssa.I32(if a != b { 1 } else { 0 }))
        @ssa.I32LtS => Folded(@ssa.I32(if a < b { 1 } else { 0 }))
        @ssa.I32LtU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint() < b.reinterpret_as_uint() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I32GtS => Folded(@ssa.I32(if a > b { 1 } else { 0 }))
        @ssa.I32GtU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint() > b.reinterpret_as_uint() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I32LeS => Folded(@ssa.I32(if a <= b { 1 } else { 0 }))
        @ssa.I32LeU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint() <= b.reinterpret_as_uint() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I32GeS => Folded(@ssa.I32(if a >= b { 1 } else { 0 }))
        @ssa.I32GeU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint() >= b.reinterpret_as_uint() {
                1
              } else {
                0
              },
            ),
          )
        _ => Unsupported
      }
    (@ssa.I64(a), @ssa.I64(b)) =>
      match op {
        @ssa.I64Eq => Folded(@ssa.I32(if a == b { 1 } else { 0 }))
        @ssa.I64Ne => Folded(@ssa.I32(if a != b { 1 } else { 0 }))
        @ssa.I64LtS => Folded(@ssa.I32(if a < b { 1 } else { 0 }))
        @ssa.I64LtU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint64() < b.reinterpret_as_uint64() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I64GtS => Folded(@ssa.I32(if a > b { 1 } else { 0 }))
        @ssa.I64GtU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint64() > b.reinterpret_as_uint64() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I64LeS => Folded(@ssa.I32(if a <= b { 1 } else { 0 }))
        @ssa.I64LeU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint64() <= b.reinterpret_as_uint64() {
                1
              } else {
                0
              },
            ),
          )
        @ssa.I64GeS => Folded(@ssa.I32(if a >= b { 1 } else { 0 }))
        @ssa.I64GeU =>
          Folded(
            @ssa.I32(
              if a.reinterpret_as_uint64() >= b.reinterpret_as_uint64() {
                1
              } else {
                0
              },
            ),
          )
        _ => Unsupported
      }
    _ => Unsupported
  }
}

///|
/// 整数（i32/i64）の二項演算か。浮動小数点と SIMD は false。
/// `constprop`/`cse`/`range` が「整数規則の対象か」を判定する唯一の表。
fn binop_is_int(op : @ssa.BinOp) -> Bool {
  match op {
    @ssa.I32Add
    | @ssa.I32Sub
    | @ssa.I32Mul
    | @ssa.I32DivS
    | @ssa.I32DivU
    | @ssa.I32RemS
    | @ssa.I32RemU
    | @ssa.I32And
    | @ssa.I32Or
    | @ssa.I32Xor
    | @ssa.I32Shl
    | @ssa.I32ShrS
    | @ssa.I32ShrU
    | @ssa.I32Rotl
    | @ssa.I32Rotr
    | @ssa.I64Add
    | @ssa.I64Sub
    | @ssa.I64Mul
    | @ssa.I64DivS
    | @ssa.I64DivU
    | @ssa.I64RemS
    | @ssa.I64RemU
    | @ssa.I64And
    | @ssa.I64Or
    | @ssa.I64Xor
    | @ssa.I64Shl
    | @ssa.I64ShrS
    | @ssa.I64ShrU
    | @ssa.I64Rotl
    | @ssa.I64Rotr => true
    _ => false
  }
}

///|
/// 整数（i32/i64）の単項演算か（定数折り畳み対象）。trunc/reinterpret と
/// 浮動小数点単項は false。
fn unop_is_int(op : @ssa.UnOp) -> Bool {
  match op {
    @ssa.I32Clz
    | @ssa.I32Ctz
    | @ssa.I32Popcnt
    | @ssa.I32Eqz
    | @ssa.I64Clz
    | @ssa.I64Ctz
    | @ssa.I64Popcnt
    | @ssa.I64Eqz
    | @ssa.I32WrapI64
    | @ssa.I32Extend8S
    | @ssa.I32Extend16S
    | @ssa.I64Extend8S
    | @ssa.I64Extend16S
    | @ssa.I64Extend32S
    | @ssa.I64ExtendI32S
    | @ssa.I64ExtendI32U => true
    _ => false
  }
}

///|
/// 整数比較か（結果は常に i32 の 0/1）。
fn cmpop_is_int(op : @ssa.CmpOp) -> Bool {
  match op {
    @ssa.I32Eq
    | @ssa.I32Ne
    | @ssa.I32LtS
    | @ssa.I32LtU
    | @ssa.I32GtS
    | @ssa.I32GtU
    | @ssa.I32LeS
    | @ssa.I32LeU
    | @ssa.I32GeS
    | @ssa.I32GeU
    | @ssa.I64Eq
    | @ssa.I64Ne
    | @ssa.I64LtS
    | @ssa.I64LtU
    | @ssa.I64GtS
    | @ssa.I64GtU
    | @ssa.I64LeS
    | @ssa.I64LeU
    | @ssa.I64GeS
    | @ssa.I64GeU => true
    @ssa.F32Eq
    | @ssa.F32Ne
    | @ssa.F32Lt
    | @ssa.F32Gt
    | @ssa.F32Le
    | @ssa.F32Ge
    | @ssa.F64Eq
    | @ssa.F64Ne
    | @ssa.F64Lt
    | @ssa.F64Gt
    | @ssa.F64Le
    | @ssa.F64Ge => false
  }
}
