///|
/// Phase 5 の独立 SSA 簡約規則 R01-R05。
///
/// 共通の不変条件（全規則）:
/// - 書き換えるのは **movable な純粋演算だけ**。trap し得る演算（div/rem）・
///   メモリ/グローバル/テーブル/呼び出し/制御/state 更新は書き換え対象にしない。
/// - 値の置換は「同じ型の既存値」への置換のみ。新しい `Op` / `ValueId` は作らない。
///   kind 差し替えは元の出力 ValueId・`Op.pos` をそのまま使う（design §6.2-3）。
/// - 各適用条件は Legacy の fact 伝播（`ValFact`/`StackMeta`）を写経せず、
///   SSA の定義形（構文パターン）+ 型 + 単一評価の安全性だけで判定する。
/// - 根拠補題は `internal/lemmas` の値レベル補題に対応付ける（不足は報告）。
///   未証明の規則を「証明済み」として扱わない。
///
/// 規則の適用順は `simplify` が r01 → r05 の固定順で 1 回ずつ走査する。
/// 各走査の後で Verifier を通し、失敗は `SimplifyError` として表面化する。

///|
fn apply_rule_at(ctx : RuleCtx, rule : Rule, op : @ssa.Op) -> Unit {
  match rule {
    R01 => r01_try(ctx, op)
    R02 => r02_try(ctx, op)
    R03 => r03_try(ctx, op)
    R04 => r04_try(ctx, op)
    R05 => r05_try(ctx, op)
  }
}

///|
/// R01 Count64（popcnt の幅簡約）。
///
/// パターン:
///   `%c = i64.popcnt %v` / `%v = i64.extend_i32_u %x` / `%out = i32.wrap_i64 %c`
/// 型条件:
///   `%x : i32`, `%v/%c : i64`, `%out : i32`（Verifier 済みの型と一致すること）。
/// 適用:
///   wrap op を `%out = i32.popcnt %x` に差し替える。元の `i64.popcnt` と
///   `i64.extend_i32_u` は他に使用が無ければ削除する（movable のみ）。
/// 根拠:
///   `internal/lemmas/p5/p5_r01.mbtp` の `r01_popcount_zext`（`pop64(zext32(u)) =
///   pop32(u)`）。`internal/lemmas/count.mbt`（FV-05）の 64-step 計数モデルも同じ
///   直観（上位ゼロビットは計数に寄与しない）を与える。同ファイルには
///   `r01_clz_zext` / `r01_ctz_zext`（clz/ctz のゼロ拡張版）もあるが、本パスは
///   新規 op を作らない契約のため clz/ctz を適用しない（下記）。
/// 不適用:
///   `i64.popcnt` の入力が `i64.extend_i32_u` でない場合（`i64.extend_i32_s`・
///   任意の i64 値・`i64.and` 等）は、上位 32bit の寄与が不定なので適用しない。
///   `i64.popcnt` 単体（wrap なし）は値型が i64 のままで簡約しない。
///   clz/ctz は `32 + clz32(x)` / `ctz32(x) or 64` の定数合成が必要であり、
///   新規 op を作らない本パスの範囲外（Phase 9 の定数・代数簡約へ送る）。
fn r01_try(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Un(@ssa.I32WrapI64, operand, out) => {
      let popcnt = ctx.resolve(operand)
      match ctx.def_kind(popcnt) {
        Some(@ssa.Un(@ssa.I64Popcnt, source, _)) => {
          let source = ctx.resolve(source)
          match ctx.def_kind(source) {
            Some(@ssa.Un(@ssa.I64ExtendI32U, x, _)) => {
              let x = ctx.resolve(x)
              if ctx.value_type(x) is Some(@ssa.I32) &&
                ctx.value_type(out) is Some(@ssa.I32) {
                ctx.set_kind(out, op.pos, @ssa.Un(@ssa.I32Popcnt, x, out))
                ctx.seed(popcnt)
                ctx.seed(source)
                ctx.apply()
              } else {
                ctx.reject(R01, "type-mismatch")
              }
            }
            _ => ctx.reject(R01, "popcnt-operand-not-zero-extended-i32")
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
}

///|
/// R02 拡張とラップ（extend → wrap の往復除去）。
///
/// パターン:
///   `%e = i64.extend_i32_s %x` または `%e = i64.extend_i32_u %x`、`%out = i32.wrap_i64 %e`
/// 型条件:
///   `%x : i32`, `%e : i64`, `%out : i32`。
/// 適用:
///   `%out` の使用を `%x` に置換する（`wrap(extend_s/u(x)) = x`）。
///   元の extend/wrap は他に使用が無ければ削除する。
/// 根拠:
///   `internal/lemmas/p5/p5_r02.mbtp` の `r02_extension_low32`（両拡張は i32 へ
///   wrap すると元の `u` に一致し、i64 値としては符号ビットで分岐する）と、
///   `internal/lemmas/r02.mbt`（FV-03）の `r02_signed` / `r02_unsigned`。
///   どちらも下位 32bit は元の i32 ビット列のまま。
/// 不適用:
///   `i64.extend8_s/16_s/32_s`（i64 → i64 の符号拡張）に対する wrap は、下位 32bit が
///   元の i64 値のビット列であって i32 引数ではないため適用しない（`in-width-extend`）。
///   逆順 `extend_u(wrap(x))` は R05 の担当で、R02 では扱わない。
fn r02_try(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Un(@ssa.I32WrapI64, operand, out) => {
      let extended = ctx.resolve(operand)
      match ctx.def_kind(extended) {
        Some(@ssa.Un(@ssa.I64ExtendI32S, x, _)) =>
          r02_apply(ctx, extended, x, out)
        Some(@ssa.Un(@ssa.I64ExtendI32U, x, _)) =>
          r02_apply(ctx, extended, x, out)
        Some(@ssa.Un(@ssa.I64Extend8S, _, _)) =>
          ctx.reject(R02, "in-width-extend")
        Some(@ssa.Un(@ssa.I64Extend16S, _, _)) =>
          ctx.reject(R02, "in-width-extend")
        Some(@ssa.Un(@ssa.I64Extend32S, _, _)) =>
          ctx.reject(R02, "in-width-extend")
        _ => ()
      }
    }
    _ => ()
  }
}

///|
fn r02_apply(
  ctx : RuleCtx,
  extended : @ssa.ValueId,
  x : @ssa.ValueId,
  out : @ssa.ValueId,
) -> Unit {
  let x = ctx.resolve(x)
  if ctx.value_type(x) is Some(@ssa.I32) &&
    ctx.value_type(out) is Some(@ssa.I32) {
    ctx.substitute(out, x)
    ctx.seed(extended)
    ctx.apply()
  } else {
    ctx.reject(R02, "type-mismatch")
  }
}

///|
/// R03 Complement / 0-1 変換の補元簡約。
///
/// パターンと適用:
/// (a) `%out = i32.eqz %c`, `%c = i32/i64.cmp %a, %b`
///     → `%out = cmp(dual(%cmp)) %a, %b`（eqz op を差し替え）。
/// (b) `%out = i32.eqz %c`, `%c = i32.xor %x, %k`（k は i32 定数）
///     → `%out = i32.eq %x, %k`（定数値 %k を再利用）。
/// (c) `(a)` を内側から 2 回適用すると `i32.eqz(i32.eqz(cmp)) = cmp` になる
///     （eqz は 0/1 を反転するため。applied は 2）。
/// (d) `%out = xor(xor(%x, -1), -1)`（i32/i64）
///     → `%out` の使用を `%x` に置換（二重補元）。
/// 型条件:
///   eqz の入力は i32、cmp の結果は常に i32（design §4.3）。xor は同一幅。
/// 根拠:
///   `internal/lemmas/p5/p5_r03.mbtp` の `r03_eqz_dual_cmp`（`eqz(cmp)` の双対）、
///   `r03_complement_i32` / `r03_complement_i64`（`-1` との XOR の二重適用が恒等、
///   かつ補元の値域）、`internal/lemmas/complement.mbt`（FV-06）の `xor_bit`
///   （各ビットの Boolean 不等式）。`eqz(xor(x, c))` の定数比較への書き換えと、
///   単発 `xor(x,-1)` の値モデルとの対応は未証明（報告参照）。
/// 不適用:
///   - `i32.eqz(i32.eqz(x))` で x が比較でない場合: `x != 0` を表すには i32 定数 0 の
///     合成が必要で、既存値の差し替えだけでは表現できない（`nested-eqz-without-const`）。
///     `i32.eqz(i64.eqz(x))` も同様（0L の合成が必要）。
///   - `i32.eqz(xor(x, y))` で y が定数でない場合（`xor-without-const-operand`）。
///   - 単発の `xor(x, -1)` は SSA に bitwise-not op が無いため書き換えない
///     （Legacy R03 の `.lnot()` 復元との既知の差）。
fn r03_try(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Un(@ssa.I32Eqz, operand, out) => {
      let inner = ctx.resolve(operand)
      match ctx.def_kind(inner) {
        Some(@ssa.Cmp(cmpop, lhs, rhs, _)) => {
          let lhs = ctx.resolve(lhs)
          let rhs = ctx.resolve(rhs)
          // Phase 6: float 比較は NaN のため補元を持たない（dual_cmp_op が None）。
          // 型の合う整数比較のときだけ書き換える。
          match dual_cmp_op(cmpop) {
            Some(dual) => {
              ctx.set_kind(out, op.pos, @ssa.Cmp(dual, lhs, rhs, out))
              ctx.seed(inner)
              ctx.apply()
            }
            None => ()
          }
        }
        Some(@ssa.Bin(@ssa.I32Xor, lhs, rhs, _)) => {
          let lhs = ctx.resolve(lhs)
          let rhs = ctx.resolve(rhs)
          match (ctx.const_i32(lhs), ctx.const_i32(rhs)) {
            (Some(_), _) => {
              ctx.set_kind(out, op.pos, @ssa.Cmp(@ssa.I32Eq, rhs, lhs, out))
              ctx.seed(inner)
              ctx.apply()
            }
            (None, Some(_)) => {
              ctx.set_kind(out, op.pos, @ssa.Cmp(@ssa.I32Eq, lhs, rhs, out))
              ctx.seed(inner)
              ctx.apply()
            }
            (None, None) => ctx.reject(R03, "xor-without-const-operand")
          }
        }
        Some(@ssa.Un(@ssa.I32Eqz, _, _)) =>
          ctx.reject(R03, "nested-eqz-without-const")
        Some(@ssa.Un(@ssa.I64Eqz, _, _)) =>
          ctx.reject(R03, "nested-eqz-without-const")
        _ => ()
      }
    }
    @ssa.Bin(@ssa.I32Xor, lhs, rhs, out) =>
      r03_try_double_complement(ctx, lhs, rhs, out, false)
    @ssa.Bin(@ssa.I64Xor, lhs, rhs, out) =>
      r03_try_double_complement(ctx, lhs, rhs, out, true)
    _ => ()
  }
}

///|
fn RuleCtx::is_minus_one(
  self : RuleCtx,
  v : @ssa.ValueId,
  is_i64 : Bool,
) -> Bool {
  if is_i64 {
    match self.const_i64(v) {
      Some(c) => c == -1L
      None => false
    }
  } else {
    match self.const_i32(v) {
      Some(c) => c == -1
      None => false
    }
  }
}

///|
fn r03_try_double_complement(
  ctx : RuleCtx,
  lhs : @ssa.ValueId,
  rhs : @ssa.ValueId,
  out : @ssa.ValueId,
  is_i64 : Bool,
) -> Unit {
  let lhs = ctx.resolve(lhs)
  let rhs = ctx.resolve(rhs)
  let mut outer_const : @ssa.ValueId? = None
  let mut inner_candidate : @ssa.ValueId = lhs
  if ctx.is_minus_one(lhs, is_i64) {
    outer_const = Some(lhs)
    inner_candidate = rhs
  } else if ctx.is_minus_one(rhs, is_i64) {
    outer_const = Some(rhs)
    inner_candidate = lhs
  }
  match outer_const {
    None => ()
    Some(c1) => {
      let inner = ctx.resolve(inner_candidate)
      match ctx.def_kind(inner) {
        Some(@ssa.Bin(inner_op, il, ir, _)) => {
          let is_xor = if is_i64 {
            inner_op is @ssa.I64Xor
          } else {
            inner_op is @ssa.I32Xor
          }
          if is_xor {
            let il = ctx.resolve(il)
            let ir = ctx.resolve(ir)
            let mut source : @ssa.ValueId? = None
            let mut c2 : @ssa.ValueId? = None
            if ctx.is_minus_one(il, is_i64) {
              c2 = Some(il)
              source = Some(ir)
            } else if ctx.is_minus_one(ir, is_i64) {
              c2 = Some(ir)
              source = Some(il)
            }
            match source {
              None => ()
              Some(x) => {
                let expected : @ssa.SType = if is_i64 {
                  @ssa.SType::I64
                } else {
                  @ssa.SType::I32
                }
                if ctx.value_type(x) == Some(expected) &&
                  ctx.value_type(out) == Some(expected) {
                  ctx.substitute(out, x)
                  ctx.seed(inner)
                  ctx.seed(c1)
                  match c2 {
                    Some(v) => ctx.seed(v)
                    None => ()
                  }
                  ctx.apply()
                } else {
                  ctx.reject(R03, "type-mismatch")
                }
              }
            }
          }
        }
        _ => ()
      }
    }
  }
}

///|
/// シフト演算の幅。R04 の対象は shl / shr_s / shr_u の 6 種（rot は対象外）。
fn shift_width(op : @ssa.BinOp) -> @ssa.SType? {
  match op {
    @ssa.I32Shl | @ssa.I32ShrS | @ssa.I32ShrU => Some(@ssa.I32)
    @ssa.I64Shl | @ssa.I64ShrS | @ssa.I64ShrU => Some(@ssa.I64)
    _ => None
  }
}

///|
/// R04 シフト量の正規化。
///
/// パターン:
/// (a) シフト量が定数 `%k = const c` で `(c & (width-1)) == 0`
///     → シフト op を削除し、使用を左辺 `%a` に置換（幅ぶんのシフトは恒等。
///     Wasm のシフト量は下位 5/6bit のみ参照）。
/// (b) シフト量が `%s = i32.and %x, %m`（i64 は i64.and）で、`%m` の下位 width ビットが
///     すべて 1（i32: `(m & 31) == 31`, i64: `(m & 63) == 63`）
///     → シフトの右辺を `%x` に差し替え（マスクはシフト量の下位ビットを保存するので
///     二重マスクになる）。and は他に使用が無ければ削除。
/// (c) i64 シフトでシフト量が `%s = i64.extend_i32_s/u(i32.wrap_i64 %y)`
///     → シフトの右辺を `%y` に差し替え（下位 6bit は符号/ゼロ拡張で変わらない）。
/// 型条件:
///   シフトの左右オペランドは同幅。シフト量の定数・マスクも同幅。
/// 根拠:
///   `internal/lemmas/p5/p5_r04.mbtp` の `r04_shift_amount_low6`（符号/ゼロ拡張が
///   下位 6bit を保存）、`r04_wrap_preserves_low6` / `r04_wrap_preserves_low5`
///   （(c) の wrap 側）、`r04_shift_amount_in_range`（(a) の定数シフト）。
///   (b) の `and` マスク条件と Wasm の「シフトは下位 5/6bit のみ」という仕様前提は
///   `moon prove` の bitwise 非対応のため機械証明されていない（未証明として報告）。
/// 不適用:
///   - 定数シフト量が 0 でない（`nonzero-constant-shift`）。定数シフトの式生成は
///     Phase 9 の定数/代数簡約で扱う。
///   - マスクの下位ビットが揃っていない（`mask-does-not-preserve-low-bits`）。
///   - 拡張の入力が wrap でない（`extend-operand-not-wrap`）。i32 値のままでは
///     i64 シフト量の型にならない。
///   Legacy の式テキスト細工ではなく、SSA の定義形だけで判定する。
fn r04_try(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Bin(binop, lhs, rhs, out) =>
      match shift_width(binop) {
        Some(width) => {
          let lhs = ctx.resolve(lhs)
          let rhs = ctx.resolve(rhs)
          r04_try_shift(ctx, op.pos, binop, width, lhs, rhs, out)
        }
        None => ()
      }
    _ => ()
  }
}

///|
fn r04_try_shift(
  ctx : RuleCtx,
  pos : Int32,
  binop : @ssa.BinOp,
  width : @ssa.SType,
  lhs : @ssa.ValueId,
  rhs : @ssa.ValueId,
  out : @ssa.ValueId,
) -> Unit {
  match ctx.def_kind(rhs) {
    Some(@ssa.Const(lit, _)) =>
      match (width, lit) {
        (@ssa.I32, @ssa.I32(c)) =>
          if (c & 31) == 0 {
            r04_shift_to_lhs(ctx, lhs, rhs, out)
          } else {
            ctx.reject(R04, "nonzero-constant-shift")
          }
        (@ssa.I64, @ssa.I64(c)) =>
          if (c & 63L) == 0L {
            r04_shift_to_lhs(ctx, lhs, rhs, out)
          } else {
            ctx.reject(R04, "nonzero-constant-shift")
          }
        _ => ctx.reject(R04, "type-mismatch")
      }
    Some(@ssa.Bin(and_op, ma, mb, _)) => {
      let and_matches = match (width, and_op) {
        (@ssa.I32, @ssa.I32And) => true
        (@ssa.I64, @ssa.I64And) => true
        _ => false
      }
      if !and_matches {
        return
      }
      let ma = ctx.resolve(ma)
      let mb = ctx.resolve(mb)
      let const_side = if is_some_const(ctx, ma, width) {
        Some(ma)
      } else if is_some_const(ctx, mb, width) {
        Some(mb)
      } else {
        None
      }
      match const_side {
        None => ()
        Some(mask_value) => {
          let value_side = if mask_value.index == ma.index { mb } else { ma }
          if mask_preserves_low_bits(ctx, mask_value, width) {
            ctx.set_kind(out, pos, @ssa.Bin(binop, lhs, value_side, out))
            ctx.seed(rhs)
            ctx.apply()
          } else {
            ctx.reject(R04, "mask-does-not-preserve-low-bits")
          }
        }
      }
    }
    Some(@ssa.Un(@ssa.I64ExtendI32S, extended_operand, _)) =>
      r04_try_extend_rewrap(
        ctx, pos, binop, width, lhs, rhs, extended_operand, out,
      )
    Some(@ssa.Un(@ssa.I64ExtendI32U, extended_operand, _)) =>
      r04_try_extend_rewrap(
        ctx, pos, binop, width, lhs, rhs, extended_operand, out,
      )
    _ => ()
  }
}

///|
fn r04_shift_to_lhs(
  ctx : RuleCtx,
  lhs : @ssa.ValueId,
  rhs : @ssa.ValueId,
  out : @ssa.ValueId,
) -> Unit {
  ctx.substitute(out, lhs)
  ctx.seed(rhs)
  ctx.apply()
}

///|
fn is_some_const(ctx : RuleCtx, v : @ssa.ValueId, width : @ssa.SType) -> Bool {
  match width {
    @ssa.I32 => ctx.const_i32(v) is Some(_)
    @ssa.I64 => ctx.const_i64(v) is Some(_)
    _ => false
  }
}

///|
/// マスク `m` がシフト量の下位ビットを保存するか。
/// i32 シフトは下位 5bit、i64 シフトは下位 6bit だけを見るので、
/// `(m & 31) == 31` / `(m & 63) == 63` なら `x & m` は下位ビットを変えない。
fn mask_preserves_low_bits(
  ctx : RuleCtx,
  mask_value : @ssa.ValueId,
  width : @ssa.SType,
) -> Bool {
  match width {
    @ssa.I32 =>
      match ctx.const_i32(mask_value) {
        Some(m) => (m & 31) == 31
        None => false
      }
    @ssa.I64 =>
      match ctx.const_i64(mask_value) {
        Some(m) => (m & 63L) == 63L
        None => false
      }
    _ => false
  }
}

///|
fn r04_try_extend_rewrap(
  ctx : RuleCtx,
  pos : Int32,
  binop : @ssa.BinOp,
  width : @ssa.SType,
  lhs : @ssa.ValueId,
  extended : @ssa.ValueId,
  extended_operand : @ssa.ValueId,
  out : @ssa.ValueId,
) -> Unit {
  match width {
    @ssa.I64 => ()
    _ => {
      // i32 シフト量が i64 拡張になることは型検査で起きない。
      ctx.reject(R04, "type-mismatch")
      return
    }
  }
  let wrapped = ctx.resolve(extended_operand)
  match ctx.def_kind(wrapped) {
    Some(@ssa.Un(@ssa.I32WrapI64, source, _)) => {
      let source = ctx.resolve(source)
      if ctx.value_type(source) is Some(@ssa.I64) {
        ctx.set_kind(out, pos, @ssa.Bin(binop, lhs, source, out))
        ctx.seed(extended)
        ctx.apply()
      } else {
        ctx.reject(R04, "type-mismatch")
      }
    }
    _ => ctx.reject(R04, "extend-operand-not-wrap")
  }
}

///|
/// R05 上位ゼロ条件（extend_u ∘ wrap の恒等除去）。
///
/// パターン:
///   `%w = i32.wrap_i64 %orig` / `%out = i64.extend_i32_u %w`
///   かつ `%orig` の上位 32bit がゼロと構文判定できる（`RuleCtx::upper32_zero`）。
/// 型条件:
///   `%orig : i64`, `%w : i32`, `%out : i64`。
/// 適用:
///   `%out` の使用を `%orig` に置換する（上位ゼロなので wrap → zero-extend は恒等）。
///   wrap/extend は他に使用が無ければ削除。
/// 根拠:
///   `internal/lemmas/p5/p5_r05.mbtp` の `r05_upper32_zero_iff`
///   （`extend_u(wrap(x)) = x` が `0 <= x <= 2^32-1` と同値）、
///   `r05_count_results_upper_zero`（clz/ctz/popcnt の結果が上位ゼロ）、
///   `r05_umax_implies_identity`。`internal/lemmas/r05.mbt`（FV-02）の
///   `high_bit` / `wrap` と整合する。
/// 不適用:
///   任意の i64 値（引数・メモリ load・演算結果）や `i64.const -1`,
///   `i64.const 0x100000000` など上位ゼロが構文で示せない場合は適用しない
///   （`upper32-not-proven`）。範囲解析・fact 伝播は行わない。
fn r05_try(ctx : RuleCtx, op : @ssa.Op) -> Unit {
  match op.kind {
    @ssa.Un(@ssa.I64ExtendI32U, operand, out) => {
      let wrapped = ctx.resolve(operand)
      match ctx.def_kind(wrapped) {
        Some(@ssa.Un(@ssa.I32WrapI64, orig, _)) => {
          let orig = ctx.resolve(orig)
          if ctx.value_type(orig) is Some(@ssa.I64) &&
            ctx.value_type(out) is Some(@ssa.I64) {
            if ctx.upper32_zero(orig, 0) {
              ctx.substitute(out, orig)
              ctx.seed(wrapped)
              ctx.apply()
            } else {
              ctx.reject(R05, "upper32-not-proven")
            }
          } else {
            ctx.reject(R05, "type-mismatch")
          }
        }
        _ => ()
      }
    }
    _ => ()
  }
}
