///|
/// Phase 9: 共通部分式除去（CSE、独立 ON/OFF）。
///
/// 契約（`docs/ssa/design.md` §10、§12.29）:
/// - 対象: **同一基本領域（Region）内**で、同じ純粋・非 trap の整数演算が
///   同じ SSA 値 ID の入力（と即値）を持つ場合、後者を前者の定義値へ置換して
///   後者の op を削除する。
///   対象は `Const`(i32/i64) / 整数 `Bin`（div/rem を除く）/ 整数 `Un`
///   （trunc を除く）/ 整数 `Cmp` / i32/i64 結果の `Select` のみ。
/// - 適用条件:
///   1. 演算が movable かつ非 trap かつ integer のみ。`nan` 効果を持つ浮動小数点
///      演算は対象外（NaN payload・丸め・符号付きゼロの自由度を共有しない）。
///   2. 先行定義と同じ領域にあり、走査順で先に定義されている（SSA の支配関係）。
///      同一領域内では先行 op が後続 op を支配する。
///   3. 出力型が同じ（同じ演算・同じ入力 ValueId なので型も同じ。`Select` は
///      出力型 i32/i64 を明示的に確認する）。
///   4. 置換先は既存値。新しい Op/ValueId を作らず、`Op.pos` も再採番しない。
///      残った op の `pos` は元のまま。
/// - 不適用（適用禁止例）:
///   - trap し得る演算（div/rem、trunc）: `cse:trap-op`（評価回数・trap 回数を
///     変えないため、たとえ同じ入力でも統合しない）。
///   - 浮動小数点演算・浮動小数点比較・浮動小数点 select: `cse:float-nan`。
///   - メモリ/グローバル/テーブル/呼び出し/bulk/atomic/state/control:
///     `cse:effectful-op` / `cse:state-op`（SSA 値が同じでも読み取りの再実行を
///     まとめない）。
///   - v128/SIMD・参照型の純粋演算: `cse:unsupported-op`（Phase 9 の範囲外。
///     NaN を含む SIMD float は `cse:float-nan`）。
///   - **領域を跨ぐ同一式**（親と子、then と else、別ループ）: 支配関係・
///     スコープを安全側に倒し、統合しない。各領域の `seen` は独立である。
///   - **可換な入力順の入れ替え**（`add a, b` と `add b, a`）: 入力 ValueId が
///     一致する場合だけを同一とみなす（可換性の正規化はしない）。これにより
///     「元の命令列の評価順・値の同一性」に依存しない安全側の判定になる。
///   - 合成ゼロ初期化 Const（pos < 0）と `local_inits` 値: 候補にしない。
/// - 独立動作: 重複 op を削除するだけで、その入力を未使用になっても削除しない
///   （未使用除去は独立 DCE パスの責務）。
/// - 正当性: 対象演算は決定的で副作用・trap がなく、同じ入力値に対して同じ値を返す。
///   先行定義と同じ領域にあるため、置換先は使用点を支配し、型も一致する。
///   `internal/lemmas/p9` の `cse_*` 補題（同一入力・同一演算の参照透過性）を参照。
///   領域を跨ぐ移動をしないため、ループ運搬値・分岐合流の値は統合しない。

///|
priv enum CseDecision {
  /// CSE 候補（正規キー）。
  Key(String)
  /// 候補だが適用禁止（理由キー）。件数を記録する。
  Reject(String)
  /// 値定義でない（状態更新・制御など）ため CSE の対象外。
  NotCandidate
}

///|
fn binop_is_float(op : @ssa.BinOp) -> Bool {
  match op {
    @ssa.F32Add
    | @ssa.F32Sub
    | @ssa.F32Mul
    | @ssa.F32Div
    | @ssa.F32Min
    | @ssa.F32Max
    | @ssa.F32Copysign
    | @ssa.F64Add
    | @ssa.F64Sub
    | @ssa.F64Mul
    | @ssa.F64Div
    | @ssa.F64Min
    | @ssa.F64Max
    | @ssa.F64Copysign => true
    _ => false
  }
}

///|
fn unop_is_float(op : @ssa.UnOp) -> Bool {
  match op {
    @ssa.F32Abs
    | @ssa.F32Neg
    | @ssa.F32Ceil
    | @ssa.F32Floor
    | @ssa.F32Trunc
    | @ssa.F32Nearest
    | @ssa.F32Sqrt
    | @ssa.F64Abs
    | @ssa.F64Neg
    | @ssa.F64Ceil
    | @ssa.F64Floor
    | @ssa.F64Trunc
    | @ssa.F64Nearest
    | @ssa.F64Sqrt
    | @ssa.F32ConvertI32S
    | @ssa.F32ConvertI32U
    | @ssa.F32ConvertI64S
    | @ssa.F32ConvertI64U
    | @ssa.F64ConvertI32S
    | @ssa.F64ConvertI32U
    | @ssa.F64ConvertI64S
    | @ssa.F64ConvertI64U
    | @ssa.I32TruncF32S
    | @ssa.I32TruncF32U
    | @ssa.I32TruncF64S
    | @ssa.I32TruncF64U
    | @ssa.I64TruncF32S
    | @ssa.I64TruncF32U
    | @ssa.I64TruncF64S
    | @ssa.I64TruncF64U
    | @ssa.I32TruncSatF32S
    | @ssa.I32TruncSatF32U
    | @ssa.I32TruncSatF64S
    | @ssa.I32TruncSatF64U
    | @ssa.I64TruncSatF32S
    | @ssa.I64TruncSatF32U
    | @ssa.I64TruncSatF64S
    | @ssa.I64TruncSatF64U
    | @ssa.F32DemoteF64
    | @ssa.F64PromoteF32
    | @ssa.I32ReinterpretF32
    | @ssa.I64ReinterpretF64
    | @ssa.F32ReinterpretI32
    | @ssa.F64ReinterpretI64 => true
    _ => false
  }
}

///|
/// CSE キー用の整数二項演算名（一意・決定論的）。
fn binop_cse_name(op : @ssa.BinOp) -> String {
  match op {
    @ssa.I32Add => "i32.add"
    @ssa.I32Sub => "i32.sub"
    @ssa.I32Mul => "i32.mul"
    @ssa.I32DivS => "i32.div_s"
    @ssa.I32DivU => "i32.div_u"
    @ssa.I32RemS => "i32.rem_s"
    @ssa.I32RemU => "i32.rem_u"
    @ssa.I32And => "i32.and"
    @ssa.I32Or => "i32.or"
    @ssa.I32Xor => "i32.xor"
    @ssa.I32Shl => "i32.shl"
    @ssa.I32ShrS => "i32.shr_s"
    @ssa.I32ShrU => "i32.shr_u"
    @ssa.I32Rotl => "i32.rotl"
    @ssa.I32Rotr => "i32.rotr"
    @ssa.I64Add => "i64.add"
    @ssa.I64Sub => "i64.sub"
    @ssa.I64Mul => "i64.mul"
    @ssa.I64DivS => "i64.div_s"
    @ssa.I64DivU => "i64.div_u"
    @ssa.I64RemS => "i64.rem_s"
    @ssa.I64RemU => "i64.rem_u"
    @ssa.I64And => "i64.and"
    @ssa.I64Or => "i64.or"
    @ssa.I64Xor => "i64.xor"
    @ssa.I64Shl => "i64.shl"
    @ssa.I64ShrS => "i64.shr_s"
    @ssa.I64ShrU => "i64.shr_u"
    @ssa.I64Rotl => "i64.rotl"
    @ssa.I64Rotr => "i64.rotr"
    _ => "other"
  }
}

///|
/// CSE キー用の整数単項演算名。
fn unop_cse_name(op : @ssa.UnOp) -> String {
  match op {
    @ssa.I32Clz => "i32.clz"
    @ssa.I32Ctz => "i32.ctz"
    @ssa.I32Popcnt => "i32.popcnt"
    @ssa.I32Eqz => "i32.eqz"
    @ssa.I64Clz => "i64.clz"
    @ssa.I64Ctz => "i64.ctz"
    @ssa.I64Popcnt => "i64.popcnt"
    @ssa.I64Eqz => "i64.eqz"
    @ssa.I32WrapI64 => "i32.wrap_i64"
    @ssa.I32Extend8S => "i32.extend8_s"
    @ssa.I32Extend16S => "i32.extend16_s"
    @ssa.I64Extend8S => "i64.extend8_s"
    @ssa.I64Extend16S => "i64.extend16_s"
    @ssa.I64Extend32S => "i64.extend32_s"
    @ssa.I64ExtendI32S => "i64.extend_i32_s"
    @ssa.I64ExtendI32U => "i64.extend_i32_u"
    _ => "other"
  }
}

///|
/// CSE キー用の整数比較名。
fn cmpop_cse_name(op : @ssa.CmpOp) -> String {
  match op {
    @ssa.I32Eq => "i32.eq"
    @ssa.I32Ne => "i32.ne"
    @ssa.I32LtS => "i32.lt_s"
    @ssa.I32LtU => "i32.lt_u"
    @ssa.I32GtS => "i32.gt_s"
    @ssa.I32GtU => "i32.gt_u"
    @ssa.I32LeS => "i32.le_s"
    @ssa.I32LeU => "i32.le_u"
    @ssa.I32GeS => "i32.ge_s"
    @ssa.I32GeU => "i32.ge_u"
    @ssa.I64Eq => "i64.eq"
    @ssa.I64Ne => "i64.ne"
    @ssa.I64LtS => "i64.lt_s"
    @ssa.I64LtU => "i64.lt_u"
    @ssa.I64GtS => "i64.gt_s"
    @ssa.I64GtU => "i64.gt_u"
    @ssa.I64LeS => "i64.le_s"
    @ssa.I64LeU => "i64.le_u"
    @ssa.I64GeS => "i64.ge_s"
    @ssa.I64GeU => "i64.ge_u"
    _ => "other"
  }
}

///|
fn cse_lit_key(lit : @ssa.ConstLit) -> String? {
  match lit {
    @ssa.I32(x) => Some("i32:" + x.to_string())
    @ssa.I64(x) => Some("i64:" + x.to_string())
    _ => None
  }
}

///|
fn cse_type_key(ty : @ssa.SType) -> String {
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
/// 1 演算の CSE 判定（候補キー / 不適用理由 / 対象外）。入力は置換解決済みの
/// ValueId でキーを作る（先行 CSE で置換された値も正規化される）。
fn cse_decision(ctx : RuleCtx, f : @ssa.Func, op : @ssa.Op) -> CseDecision {
  match op.kind {
    @ssa.Const(lit, _) =>
      match cse_lit_key(lit) {
        Some(k) => Key("const:" + k)
        None =>
          match lit {
            @ssa.F32Bits(_) | @ssa.F64Bits(_) => Reject("float-nan")
            _ => Reject("unsupported-op")
          }
      }
    @ssa.Bin(binop, lhs, rhs, _) =>
      if !binop_is_int(binop) {
        if binop_is_float(binop) {
          Reject("float-nan")
        } else {
          Reject("unsupported-op")
        }
      } else if binop.may_trap() {
        Reject("trap-op")
      } else {
        let lhs = ctx.resolve(lhs)
        let rhs = ctx.resolve(rhs)
        Key(
          "bin:" +
          binop_cse_name(binop) +
          ":" +
          lhs.index.to_string() +
          ":" +
          rhs.index.to_string(),
        )
      }
    @ssa.Un(unop, input, _) =>
      if !unop_is_int(unop) {
        if unop.may_trap() {
          Reject("trap-op")
        } else if unop_is_float(unop) {
          Reject("float-nan")
        } else {
          Reject("unsupported-op")
        }
      } else {
        let input = ctx.resolve(input)
        Key("un:" + unop_cse_name(unop) + ":" + input.index.to_string())
      }
    @ssa.Cmp(cmpop, lhs, rhs, _) =>
      if !cmpop_is_int(cmpop) {
        Reject("float-nan")
      } else {
        let lhs = ctx.resolve(lhs)
        let rhs = ctx.resolve(rhs)
        Key(
          "cmp:" +
          cmpop_cse_name(cmpop) +
          ":" +
          lhs.index.to_string() +
          ":" +
          rhs.index.to_string(),
        )
      }
    @ssa.Select(cond, a, b, out) => {
      let ty = if out.index >= 0 && out.index < f.values.length() {
        f.values[out.index]
      } else {
        @ssa.I32
      }
      match ty {
        @ssa.I32 | @ssa.I64 => {
          let cond = ctx.resolve(cond)
          let a = ctx.resolve(a)
          let b = ctx.resolve(b)
          Key(
            "select:" +
            cse_type_key(ty) +
            ":" +
            cond.index.to_string() +
            ":" +
            a.index.to_string() +
            ":" +
            b.index.to_string(),
          )
        }
        @ssa.F32 | @ssa.F64 => Reject("float-nan")
        _ => Reject("unsupported-op")
      }
    }
    @ssa.LocalTee(_, _, _) => Reject("state-op")
    @ssa.GlobalGet(_, _, _)
    | @ssa.GlobalSet(_, _, _)
    | @ssa.Load(_, _, _, _)
    | @ssa.Store(_, _, _, _)
    | @ssa.LoadLane(_, _, _, _, _, _)
    | @ssa.StoreLane(_, _, _, _, _)
    | @ssa.MemorySize(_, _)
    | @ssa.MemoryGrow(_, _, _)
    | @ssa.MemoryInit(_, _, _, _, _)
    | @ssa.MemoryCopy(_, _, _, _, _)
    | @ssa.MemoryFill(_, _, _, _)
    | @ssa.TableGet(_, _, _, _)
    | @ssa.TableSet(_, _, _, _)
    | @ssa.TableSize(_, _)
    | @ssa.TableGrow(_, _, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.Call(_, _, _, _, _, _, _)
    | @ssa.CallIndirect(_, _, _, _, _, _, _, _)
    | @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _)
    // Phase 8 atomic: sync・memory 効果を持つため CSE 対象外。
    | @ssa.AtomicFence => Reject("effectful-op")
    // 参照型・SIMD は pure でも Phase 9 の対象外（NaN を含む float SIMD は別理由）。
    @ssa.F32x4Splat(_, _)
    | @ssa.F64x2Splat(_, _)
    | @ssa.F32x4ExtractLane(_, _, _)
    | @ssa.F64x2ExtractLane(_, _, _)
    | @ssa.F32x4ReplaceLane(_, _, _, _)
    | @ssa.F64x2ReplaceLane(_, _, _, _)
    | @ssa.F32x4Un(_, _, _)
    | @ssa.F64x2Un(_, _, _)
    | @ssa.F32x4Bin(_, _, _, _)
    | @ssa.F64x2Bin(_, _, _, _)
    | @ssa.F32x4Cmp(_, _, _, _)
    | @ssa.F64x2Cmp(_, _, _, _)
    | @ssa.V128Convert(_, _, _) => Reject("float-nan")
    @ssa.RefIsNull(_, _)
    | @ssa.RefFunc(_, _)
    | @ssa.ExtractLane(_, _, _, _)
    | @ssa.ReplaceLane(_, _, _, _, _)
    | @ssa.Splat(_, _, _)
    | @ssa.Bitmask(_, _, _)
    | @ssa.AllTrue(_, _, _)
    | @ssa.AnyTrue(_, _)
    | @ssa.V128Bitselect(_, _, _, _)
    | @ssa.I8x16Shuffle(_, _, _, _)
    | @ssa.V128Shift(_, _, _, _, _)
    | @ssa.V128Cmp(_, _, _, _)
    | @ssa.V128Narrow(_, _, _, _)
    | @ssa.V128Extend(_, _, _)
    | @ssa.V128ExtMul(_, _, _, _)
    | @ssa.V128ExtAddPairwise(_, _, _)
    | @ssa.V128Dot(_, _, _) => Reject("unsupported-op")
    // 出力なし・構造 op はここには来ない（呼び出し側が op_output を確認する）。
    _ => NotCandidate
  }
}

///|
fn cse_pass(f : @ssa.Func) -> RuleOutcome {
  let ctx = RuleCtx::new(f)
  cse_region(ctx, f, f.body)
  let rejected = rejected_list(ctx.rejected)
  if ctx.applied == 0 {
    return { func: f, applied: 0, rejected, }
  }
  // 重複 op を削除し、使用を正規の定義値へ置換した Func を返す。
  // seed は使わない（未使用除去は独立 DCE パスの責務）。
  let rewritten = ctx.rebuild_func()
  { func: rewritten, applied: ctx.applied, rejected, }
}

///|
/// 領域ごとに独立した `seen` を持つ CSE 走査。子領域の定義は親へ漏らさず、
/// 親の定義も子へ持ち込まない（同一領域限定の安全側設計）。
fn cse_region(ctx : RuleCtx, f : @ssa.Func, region : @ssa.Region) -> Unit {
  let seen : Map[String, Int32] = Map([])
  for op in region.ops {
    if op.pos < 0 {
      continue
    }
    match op.kind {
      @ssa.Block(_, child, _) | @ssa.Loop(_, child, _) =>
        cse_region(ctx, f, child)
      @ssa.If(_, _, then_region, else_region, _) => {
        cse_region(ctx, f, then_region)
        cse_region(ctx, f, else_region)
      }
      @ssa.LegacyTry(_, body, catches, _, _) => {
        cse_region(ctx, f, body)
        for c in catches {
          cse_region(ctx, f, c.region)
        }
      }
      _ =>
        match op_output(op.kind) {
          Some(out) =>
            match cse_decision(ctx, f, op) {
              Key(key) =>
                match seen.get(key) {
                  Some(canonical) => {
                    ctx.substitute(out, { index: canonical, })
                    ctx.apply()
                  }
                  None => seen[key] = out.index
                }
              Reject(reason) => ctx.reject_with("cse", reason)
              NotCandidate => ()
            }
          None => ()
        }
    }
  }
}
