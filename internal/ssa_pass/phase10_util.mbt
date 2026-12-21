///|
/// Phase 10 の SSA 最適化パス向けの共通分類。

///|
/// 2 つの i32 アドレス値が同じ実効アドレスを指すと証明できるか。
///
/// - 同じ SSA 値なら当然等しい。
/// - 異なる ValueId でも、範囲解析の事実が同じ i32 定数（ビット列）を持つなら
///   実行時アドレスは等しい。Wasm の `i32.const` は命令ごとに別 ValueId を
///   作るため、定数アドレスへの store→load / 冗長 store を扱うにはこの
///   等価性が必要。
/// - オフセットは呼び出し側で別に一致検査する。定数でないアドレス同士は
///   別名の可能性があるので等しいとみなさない。
fn phase10_addr_equal(
  ranges : RangeAnalysis,
  a : @ssa.ValueId,
  b : @ssa.ValueId,
) -> Bool {
  if a.index == b.index {
    return true
  }
  match (ranges.get(a), ranges.get(b)) {
    (Some(fa), Some(fb)) =>
      if fa.ty != @ssa.I32 || fb.ty != @ssa.I32 {
        false
      } else {
        match (fa.constant, fb.constant) {
          (Some(ca), Some(cb)) => ca == cb
          _ => false
        }
      }
    _ => false
  }
}

///|
/// メモリの観測・変更・trap・同期・制御を一切行わない演算か。
///
/// load-fwd / store-elim が「間接 effect のない区間」を判定するために使う。
/// `GlobalGet`/`GlobalSet` はメモリを読み書きせず trap もしないため透過と
/// みなす（global の変更はメモリ内容に影響しない）。`MemorySize` は
/// `reads_memory` を持つため保守的に透過にしない。`LocalGet`/`LocalSet`/
/// `LocalTee` はメモリに触れず trap しないため透過。
fn phase10_op_transparent(kind : @ssa.OpKind) -> Bool {
  match kind {
    @ssa.Const(_, _)
    | @ssa.LocalGet(_, _)
    | @ssa.LocalSet(_, _)
    | @ssa.LocalTee(_, _, _)
    | @ssa.Select(_, _, _, _)
    | @ssa.Drop(_)
    | @ssa.Cmp(_, _, _, _) => true
    // 整数・浮動小数点の Bin/Un は trap しないものだけ透過（div/rem/trunc は
    // may_trap なので不透過）。
    @ssa.Bin(op, _, _, _) => !op.may_trap()
    @ssa.Un(op, _, _) => !op.may_trap()
    // global はメモリ効果なし・trap なし。
    @ssa.GlobalGet(_, _, _) | @ssa.GlobalSet(_, _, _) => true
    // 参照型の pure 演算。
    @ssa.RefIsNull(_, _) | @ssa.RefFunc(_, _) => true
    // 整数 SIMD の pure 演算。
    @ssa.ExtractLane(_, _, _, _)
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
    | @ssa.V128Dot(_, _, _) => true
    // 浮動小数点 SIMD は NaN 自由度を持つが trap もメモリ効果も持たない。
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
    | @ssa.V128Convert(_, _, _) => true
    _ => false
  }
}

///|
/// LICM で hoist してよい二項演算か。整数（i32/i64）と整数 SIMD の BinOp は
/// 決定的・非 trap・NaN 自由度なし。浮動小数点（f32/f64）は NaN 自由度を持つ
/// ため除外する。
fn phase10_binop_hoistable(op : @ssa.BinOp) -> Bool {
  if op.may_trap() {
    false
  } else if binop_is_int(op) {
    true
  } else {
    // BinOp の残りは整数 SIMD（V128Xor..I64x2Mul）で、float 系だけを除外する。
    !binop_is_float(op)
  }
}

///|
/// LICM で hoist してよい単項演算か。整数（i32/i64）と整数 SIMD の UnOp は
/// 決定的・非 trap・NaN 自由度なし。浮動小数点・trunc・reinterpret 等は除外する。
fn phase10_unop_hoistable(op : @ssa.UnOp) -> Bool {
  if op.may_trap() {
    false
  } else if unop_is_int(op) {
    true
  } else {
    match op {
      @ssa.V128Not
      | @ssa.I8x16Abs
      | @ssa.I8x16Neg
      | @ssa.I8x16Popcnt
      | @ssa.I16x8Abs
      | @ssa.I16x8Neg
      | @ssa.I32x4Abs
      | @ssa.I32x4Neg
      | @ssa.I64x2Abs
      | @ssa.I64x2Neg => true
      _ => false
    }
  }
}

///|
/// LICM でループ外へ hoist してよい演算か（決定的・非 trap・副作用なし・
/// メモリ読み書きなし・NaN 自由度なし）。
///
/// 浮動小数点演算・浮動小数点 SIMD・trunc 変換は NaN payload や非決定性を
/// 持ち得るため除外する。load・global.get・local.get・memory.size は
/// ループ内の書き込みや状態更新で値が変わり得るため除外する。
fn phase10_op_hoistable(kind : @ssa.OpKind) -> Bool {
  match kind {
    @ssa.Bin(op, _, _, _) => phase10_binop_hoistable(op)
    @ssa.Un(op, _, _) => phase10_unop_hoistable(op)
    @ssa.Cmp(op, _, _, _) => cmpop_is_int(op)
    @ssa.Select(_, _, _, _) => true
    @ssa.ExtractLane(_, _, _, _)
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
    | @ssa.V128Dot(_, _, _) => true
    @ssa.RefIsNull(_, _) | @ssa.RefFunc(_, _) => true
    _ => false
  }
}

///|
/// hoist 不能な演算の不適用理由。`None` は LICM の候補として数えない
/// （定数・drop・制御 op）。
fn phase10_licm_exclusion_reason(kind : @ssa.OpKind) -> String? {
  match kind {
    @ssa.Const(_, _) | @ssa.Drop(_) => None
    @ssa.Block(_, _, _)
    | @ssa.Loop(_, _, _)
    | @ssa.If(_, _, _, _, _)
    | @ssa.LegacyTry(_, _, _, _, _) => None
    @ssa.BrIf(_, _, _) => None
    @ssa.Bin(op, _, _, _) =>
      if op.may_trap() {
        Some("trap")
      } else if binop_is_float(op) {
        Some("float-nan")
      } else {
        Some("unsupported")
      }
    @ssa.Un(op, _, _) =>
      if op.may_trap() {
        Some("trap")
      } else if unop_is_float(op) {
        Some("float-nan")
      } else {
        Some("unsupported")
      }
    @ssa.Cmp(op, _, _, _) =>
      if !cmpop_is_int(op) {
        Some("float-nan")
      } else {
        Some("unsupported")
      }
    @ssa.Load(_, _, _, _)
    | @ssa.LoadLane(_, _, _, _, _, _)
    | @ssa.Store(_, _, _, _)
    | @ssa.StoreLane(_, _, _, _, _)
    | @ssa.MemorySize(_, _)
    | @ssa.MemoryGrow(_, _, _)
    | @ssa.MemoryInit(_, _, _, _, _)
    | @ssa.DataDrop(_)
    | @ssa.MemoryCopy(_, _, _, _, _)
    | @ssa.MemoryFill(_, _, _, _) => Some("memory")
    @ssa.Call(_, _, _, _, _, _, _)
    | @ssa.CallIndirect(_, _, _, _, _, _, _, _) => Some("call")
    @ssa.AtomicLoad(_, _, _, _)
    | @ssa.AtomicStore(_, _, _, _)
    | @ssa.AtomicRmw(_, _, _, _, _, _)
    | @ssa.AtomicCmpxchg(_, _, _, _, _, _)
    | @ssa.AtomicWait(_, _, _, _, _, _)
    | @ssa.AtomicNotify(_, _, _, _)
    | @ssa.AtomicFence => Some("atomic")
    @ssa.GlobalGet(_, _, _) | @ssa.GlobalSet(_, _, _) => Some("global")
    @ssa.LocalGet(_, _) | @ssa.LocalSet(_, _) | @ssa.LocalTee(_, _, _) =>
      Some("state")
    @ssa.TableGet(_, _, _, _)
    | @ssa.TableSet(_, _, _, _)
    | @ssa.TableSize(_, _)
    | @ssa.TableGrow(_, _, _, _, _)
    | @ssa.TableFill(_, _, _, _, _)
    | @ssa.TableCopy(_, _, _, _, _)
    | @ssa.TableInit(_, _, _, _, _)
    | @ssa.ElemDrop(_) => Some("table")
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
    | @ssa.V128Convert(_, _, _) => Some("float-nan")
    _ => Some("unsupported")
  }
}
