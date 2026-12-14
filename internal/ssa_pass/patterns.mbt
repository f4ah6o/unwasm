///|
/// Phase 5 規則が使う構文パターン判定（値レベルの事実伝播はしない）。
///
/// ここで判定するのは「SSA の定義形」だけであり、Legacy の `ValFact` のような
/// 範囲解析・定数伝播は行わない（phase5-plan §1.1 の否定条件）。したがって
/// 判定は決定的で、値の意味論に対する仮定は各規則のコメントに書く補題だけである。

///|
/// 比較の補元。`I32Eqz(Cmp(op, a, b))` の値は `Cmp(dual_cmp_op(op), a, b)` に等しい:
/// `eqz` は 0 を 1、1 を 0 に写し、比較結果は常に 0/1（design §4.3）。
///
/// Phase 6 の float 比較は NaN に対して `lt` と `ge` が同時に false になるため、
/// 補元が同じ CmpOp で表せない（IEEE 754 の順序は全順序ではない）。よって float は
/// `None` を返し、R03 は書換えない（`i32.eqz(f32.eq)` → `f32.ne` も、NaN では
/// `eqz(false)=true` と `ne=true` が一致するが、`lt`/`gt`/`le`/`ge` の補元は
/// 存在しないため、一律に不適用とする）。
fn dual_cmp_op(op : @ssa.CmpOp) -> @ssa.CmpOp? {
  match op {
    @ssa.I32Eq => Some(@ssa.I32Ne)
    @ssa.I32Ne => Some(@ssa.I32Eq)
    @ssa.I32LtS => Some(@ssa.I32GeS)
    @ssa.I32GeS => Some(@ssa.I32LtS)
    @ssa.I32LtU => Some(@ssa.I32GeU)
    @ssa.I32GeU => Some(@ssa.I32LtU)
    @ssa.I32GtS => Some(@ssa.I32LeS)
    @ssa.I32LeS => Some(@ssa.I32GtS)
    @ssa.I32GtU => Some(@ssa.I32LeU)
    @ssa.I32LeU => Some(@ssa.I32GtU)
    @ssa.I64Eq => Some(@ssa.I64Ne)
    @ssa.I64Ne => Some(@ssa.I64Eq)
    @ssa.I64LtS => Some(@ssa.I64GeS)
    @ssa.I64GeS => Some(@ssa.I64LtS)
    @ssa.I64LtU => Some(@ssa.I64GeU)
    @ssa.I64GeU => Some(@ssa.I64LtU)
    @ssa.I64GtS => Some(@ssa.I64LeS)
    @ssa.I64LeS => Some(@ssa.I64GtS)
    @ssa.I64GtU => Some(@ssa.I64LeU)
    @ssa.I64LeU => Some(@ssa.I64GtU)
    // float 比較（NaN のため補元なし）。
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
    | @ssa.F64Ge => None
  }
}

///|
fn RuleCtx::const_i32(self : RuleCtx, v : @ssa.ValueId) -> Int32? {
  match self.def_kind(v) {
    Some(@ssa.Const(@ssa.I32(c), _)) => Some(c)
    _ => None
  }
}

///|
fn RuleCtx::const_i64(self : RuleCtx, v : @ssa.ValueId) -> Int64? {
  match self.def_kind(v) {
    Some(@ssa.Const(@ssa.I64(c), _)) => Some(c)
    _ => None
  }
}

///|
/// `i64` の上位 32bit がゼロと構文だけで判定できるか（R05 の適用条件）。
///
/// 対応する形（有限深さの構文判定。fact 伝播・範囲解析はしない）:
/// - `i64.const c` で `0 <= c <= 0xffffffff`（unsigned 解釈）
/// - `i64.extend_i32_u(x)`（ゼロ拡張）
/// - `i64.clz / i64.ctz / i64.popcnt`（結果は 0..64）
/// - `i64.and(a, b)` の片側が上位ゼロ
/// - `i64.or / i64.xor` の両側が上位ゼロ
/// - `i64.shr_u(a, k)` で `k & 63 >= 32`、または a が上位ゼロ
/// - `i64.shl(a, k)` で `k & 63 == 0` かつ a が上位ゼロ
/// - `select(_, a, b)` の両枝が上位ゼロ
/// - `local.tee(_, v, out)`（out は v と同値）
///
/// 負例: 任意の i64 引数、`i64.extend_i32_s`、`i64.extend8_s/16_s/32_s`、
/// `i64.const -1`、`i64.const 0x100000000`、`i64.shr_s`、`i64.mul/add/sub` など。
fn RuleCtx::upper32_zero(
  self : RuleCtx,
  v : @ssa.ValueId,
  depth : Int32,
) -> Bool {
  if depth > 6 {
    return false
  }
  match self.def_kind(v) {
    Some(@ssa.Const(@ssa.I64(c), _)) =>
      c.reinterpret_as_uint64() <= 0xFFFFFFFFUL
    Some(@ssa.Un(@ssa.I64ExtendI32U, _, _)) => true
    Some(@ssa.Un(@ssa.I64Clz, _, _)) => true
    Some(@ssa.Un(@ssa.I64Ctz, _, _)) => true
    Some(@ssa.Un(@ssa.I64Popcnt, _, _)) => true
    Some(@ssa.Bin(@ssa.I64And, lhs, rhs, _)) =>
      self.upper32_zero(lhs, depth + 1) || self.upper32_zero(rhs, depth + 1)
    Some(@ssa.Bin(@ssa.I64Or, lhs, rhs, _)) =>
      self.upper32_zero(lhs, depth + 1) && self.upper32_zero(rhs, depth + 1)
    Some(@ssa.Bin(@ssa.I64Xor, lhs, rhs, _)) =>
      self.upper32_zero(lhs, depth + 1) && self.upper32_zero(rhs, depth + 1)
    Some(@ssa.Bin(@ssa.I64ShrU, a, shift, _)) =>
      self.upper32_zero(a, depth + 1) || self.shift_amount_at_least_32(shift)
    Some(@ssa.Bin(@ssa.I64Shl, a, shift, _)) =>
      self.shift_amount_is_zero(shift) && self.upper32_zero(a, depth + 1)
    Some(@ssa.Select(_, a, b, _)) =>
      self.upper32_zero(a, depth + 1) && self.upper32_zero(b, depth + 1)
    Some(@ssa.LocalTee(_, src, _)) => self.upper32_zero(src, depth + 1)
    _ => false
  }
}

///|
/// シフト量の定数 `k` が `k & 63 >= 32` か（i64 右シフトの上位ゼロ条件）。
fn RuleCtx::shift_amount_at_least_32(self : RuleCtx, v : @ssa.ValueId) -> Bool {
  match self.const_i64(v) {
    Some(c) => (c & 63L) >= 32L
    None => false
  }
}

///|
/// シフト量の定数 `k` が `k & 63 == 0` か（i64 左シフトの恒等条件）。
fn RuleCtx::shift_amount_is_zero(self : RuleCtx, v : @ssa.ValueId) -> Bool {
  match self.const_i64(v) {
    Some(c) => (c & 63L) == 0L
    None => false
  }
}
