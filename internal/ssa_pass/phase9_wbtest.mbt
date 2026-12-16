///|
/// Phase 9: 独立 ON/OFF パス（constprop / cse / dce / range）の wbtest。
///
/// 方針: 各パスを単独で有効化して他パスと交絡させない。適用条件・不適用理由・
/// trap/副作用保存・構造/スコープ・Verifier 前後・決定論・事実 API を固定する。
/// 実行意味論の差分は root の `ssa_wbtest` と `tools/ssa_e2e` の S-* が担う。

///|
fn p9_c_i32(pos : Int32, c : Int32, out : Int32) -> @ssa.Op {
  t_op(pos, @ssa.Const(@ssa.I32(c), t_v(out)))
}

///|
fn p9_c_i64(pos : Int32, c : Int64, out : Int32) -> @ssa.Op {
  t_op(pos, @ssa.Const(@ssa.I64(c), t_v(out)))
}

///|
/// 1 パスだけ有効なら、他の 8 キーは 0 であること（独立性の共通検査）。
fn p9_assert_only(
  result : SimplifyResult,
  key : String,
  expected : Int32,
) -> Unit raise {
  for pair in result.applied {
    if pair.0 == key {
      assert_eq(pair.1, expected)
    } else {
      assert_eq(pair.1, 0)
    }
  }
}

///|
fn p9_memarg(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
// ---------------------------------------------------------------------------
// 設定・独立性
// ---------------------------------------------------------------------------

test "phase9: default config has 9 keys and every new pass is independently OFF" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 1),
      p9_c_i32(1, 5, 2),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let d = PassConfig::default()
  assert_false(d.enable_constprop)
  assert_false(d.enable_cse)
  assert_false(d.enable_dce)
  assert_false(d.enable_range)
  let all = PassConfig::all()
  assert_true(all.enable_constprop)
  assert_true(all.enable_cse)
  assert_true(all.enable_dce)
  assert_true(all.enable_range)
  let result = simplify(f, PassConfig::default())
  assert_eq(t_dump(result.func), t_dump(f))
  assert_eq(t_applied_total(result), 0)
  assert_eq(t_rejected_total(result), 0)
  // Phase 11: 15 キー化（expr を末尾に追加。既存規則の順序は不変）。
  assert_eq(
    t_applied_keys(result),
    "r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
  )
}

///|
test "phase9: constprop is independent (only constprop applies on a const add)" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 0),
      p9_c_i32(1, 5, 1),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("constprop"))
  p9_assert_only(result, "constprop", 1)
  assert_eq(t_rejected_total(result), 0)
  assert_true(t_dump(result.func).contains("v2 = const 12 : i32"))
  assert_false(t_dump(result.func).contains("i32.add"))
  assert_eq(t_error_codes(result.func), "")
  // DCE を単独で有効にしても constprop は走らない（IR 恒等）。
  let dce_only = simplify(f, t_only("dce"))
  assert_eq(t_dump(dce_only.func), t_dump(f))
  assert_eq(t_applied_total(dce_only), 0)
  // CSE 単独でも add は 1 個だけなので変化なし。
  let cse_only = simplify(f, t_only("cse"))
  assert_eq(t_dump(cse_only.func), t_dump(f))
  assert_eq(t_applied_total(cse_only), 0)
}

///|
test "phase9: cse is independent (one duplicate removed, others do nothing)" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Mul, t_v(0), t_v(1), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("cse"))
  p9_assert_only(result, "cse", 1)
  assert_eq(t_rejected_total(result), 0)
  // pos は再採番されない（pos 0 と pos 2 が残る）。
  assert_eq(t_positions(result.func), [0, 2])
  assert_eq(result.func.body.ops.length(), 2)
  assert_true(t_dump(result.func).contains("v2 = i32.add v0, v1"))
  assert_true(t_dump(result.func).contains("v4 = i32.mul v0, v1"))
  assert_false(t_dump(result.func).contains("v3 ="))
  assert_eq(t_error_codes(result.func), "")
  // constprop / range 単独では重複を消さず IR 恒等。dce 単独は重複ではなく
  // 未使用の v2 だけを削除する（v2 は mul の入力ではない）。
  for rule in ["constprop", "range"] {
    let other = simplify(f, t_only(rule))
    assert_eq(t_dump(other.func), t_dump(f))
  }
  let dce_only = simplify(f, t_only("dce"))
  // 未使用の add 2 個（v2, v3）を削除する。重複 op の片方だけを残す CSE とは異なる。
  assert_eq(t_applied(dce_only, "dce"), 2)
  assert_eq(t_positions(dce_only.func), [2])
  assert_true(t_dump(dce_only.func).contains("v4 = i32.mul v0, v1"))
}

///|
test "phase9: dce is independent (removes only dead movable definitions)" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 0),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(0), t_v(1))),
      p9_c_i32(2, 5, 2),
    ],
    @ssa.Yield([t_v(0)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("dce"))
  p9_assert_only(result, "dce", 2)
  assert_eq(t_rejected_total(result), 0)
  assert_eq(t_positions(result.func), [0])
  assert_true(t_dump(result.func).contains("v0 = const 7 : i32"))
  assert_eq(t_error_codes(result.func), "")
  // 他パスはこの入力で何もしない（constprop は定数加算を折り畳むが単独では
  // 死んだ定義を消さない）。
  let cp = simplify(f, t_only("constprop"))
  assert_eq(t_applied(cp, "constprop"), 1)
  assert_eq(cp.func.body.ops.length(), 3)
  let range_only = simplify(f, t_only("range"))
  assert_eq(t_dump(range_only.func), t_dump(f))
}

///|
test "phase9: range is analysis-only; all other passes leave it untouched" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 0xFF, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let before = t_dump(f)
  let result = simplify(f, t_only("range"))
  p9_assert_only(result, "range", 1)
  assert_eq(t_rejected_total(result), 0)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
  let analysis = analyze_ranges(f)
  assert_eq(analysis.applied, 1)
  assert_eq(analysis.rejected, [])
  match analysis.get(t_v(2)) {
    Some(fact) => {
      assert_eq(fact.umin, 0UL)
      assert_eq(fact.umax, 255UL)
      assert_eq(fact.smin, 0L)
      assert_eq(fact.smax, 255L)
      assert_eq(fact.known_zero & 0xFFFFFF00L, 0xFFFFFF00L)
      assert_false(fact.is_top())
    }
    None => abort("phase9 range: expected a fact for v2")
  }
  match analysis.get(t_v(1)) {
    Some(fact) => assert_eq(fact.constant_i32(), Some(255))
    None => abort("phase9 range: expected const fact for v1")
  }
  assert_true(analysis.get(t_v(0)) is None)
  assert_true(analysis.fact_or_top(f, t_v(0)).is_top())
  let dump = analysis.dump(f)
  assert_true(dump.contains("v0 : i32 ?"))
  assert_true(dump.contains("v1 : i32 const=0xff"))
  assert_true(dump.contains("v2 : i32 const=- umin=0 umax=255"))
  assert_true(dump.contains("kz=0xffffff00"))
  // 決定論: 2 回解析しても同じ dump / 事実。
  assert_eq(analyze_ranges(f).dump(f), dump)
  // 全パス ON でも範囲解析は IR を変えない（and は非定数入力なので他パスも不適用）。
  let all = simplify(f, PassConfig::all())
  assert_eq(t_dump(all.func), before)
  assert_eq(t_applied(all, "range"), 1)
  assert_eq(t_error_codes(all.func), "")
}

///|
/// 単項 1 個だけの関数を constprop に通し、結果が `Const` に畳まれたらその
/// リテラルを返す（畳まれなければ None）。
fn p9_fold_un_lit(
  in_ty : @ssa.SType,
  op : @ssa.UnOp,
  input : @ssa.ConstLit,
  out_ty : @ssa.SType,
) -> @ssa.ConstLit? raise {
  let f = t_func(
    [],
    [out_ty],
    [in_ty, out_ty],
    [t_op(0, @ssa.Const(input, t_v(0))), t_op(1, @ssa.Un(op, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  let r = simplify(f, t_only("constprop"))
  match r.func.body.ops[1].kind {
    @ssa.Const(lit, _) => Some(lit)
    _ => None
  }
}

///|
fn p9_fold_bin_lit(
  ty : @ssa.SType,
  op : @ssa.BinOp,
  a : @ssa.ConstLit,
  b : @ssa.ConstLit,
) -> @ssa.ConstLit? raise {
  let f = t_func(
    [],
    [ty],
    [ty, ty, ty],
    [
      t_op(0, @ssa.Const(a, t_v(0))),
      t_op(1, @ssa.Const(b, t_v(1))),
      t_op(2, @ssa.Bin(op, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r = simplify(f, t_only("constprop"))
  match r.func.body.ops[2].kind {
    @ssa.Const(lit, _) => Some(lit)
    _ => None
  }
}

///|
fn p9_fold_cmp_lit(
  ty : @ssa.SType,
  op : @ssa.CmpOp,
  a : @ssa.ConstLit,
  b : @ssa.ConstLit,
) -> @ssa.ConstLit? raise {
  let f = t_func(
    [],
    [@ssa.I32],
    [ty, ty, @ssa.I32],
    [
      t_op(0, @ssa.Const(a, t_v(0))),
      t_op(1, @ssa.Const(b, t_v(1))),
      t_op(2, @ssa.Cmp(op, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r = simplify(f, t_only("constprop"))
  match r.func.body.ops[2].kind {
    @ssa.Const(lit, _) => Some(lit)
    _ => None
  }
}

///|
/// Phase 9: 畳み込みの i32/i64 境界意味論（@rt ヘルパと一致する固定値）。
test "phase9 constprop: boundary semantics for counts/rotates/shifts/div/rem/extend" {
  let i32 : @ssa.SType = @ssa.SType::I32
  let i64 : @ssa.SType = @ssa.SType::I64
  // 単項: clz/ctz/popcnt/eqz/wrap/extend。
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Clz, @ssa.I64(0L), i64),
    Some(@ssa.I64(64L)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Ctz, @ssa.I64(0L), i64),
    Some(@ssa.I64(64L)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Popcnt, @ssa.I64(-1L), i64),
    Some(@ssa.I64(64L)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Clz, @ssa.I32(0), i32),
    Some(@ssa.I32(32)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Ctz, @ssa.I32(-2147483648), i32),
    Some(@ssa.I32(31)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Popcnt, @ssa.I32(-2147483647), i32),
    Some(@ssa.I32(2)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Eqz, @ssa.I32(0), i32),
    Some(@ssa.I32(1)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Eqz, @ssa.I64(0L), i32),
    Some(@ssa.I32(1)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I32WrapI64, @ssa.I64(0x1FFFFFFFFL), i32),
    Some(@ssa.I32(-1)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I64ExtendI32S, @ssa.I32(-1), i64),
    Some(@ssa.I64(-1L)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I64ExtendI32U, @ssa.I32(-1), i64),
    Some(@ssa.I64(4294967295L)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Extend8S, @ssa.I32(0x80), i32),
    Some(@ssa.I32(-128)),
  )
  assert_eq(
    p9_fold_un_lit(i32, @ssa.I32Extend16S, @ssa.I32(0x8000), i32),
    Some(@ssa.I32(-32768)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Extend8S, @ssa.I64(0xFFL), i64),
    Some(@ssa.I64(-1L)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Extend16S, @ssa.I64(0xFFFFL), i64),
    Some(@ssa.I64(-1L)),
  )
  assert_eq(
    p9_fold_un_lit(i64, @ssa.I64Extend32S, @ssa.I64(0xFFFFFFFFL), i64),
    Some(@ssa.I64(-1L)),
  )
  // 二項: wrap 演算・シフト量マスク・回転・除算/剰余（truncate toward zero）。
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Add, @ssa.I32(2147483647), @ssa.I32(1)),
    Some(@ssa.I32(-2147483648)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Sub, @ssa.I32(-2147483648), @ssa.I32(1)),
    Some(@ssa.I32(2147483647)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Mul, @ssa.I32(65536), @ssa.I32(65536)),
    Some(@ssa.I32(0)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32DivS, @ssa.I32(7), @ssa.I32(2)),
    Some(@ssa.I32(3)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32DivS, @ssa.I32(-7), @ssa.I32(2)),
    Some(@ssa.I32(-3)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32DivU, @ssa.I32(-1), @ssa.I32(2)),
    Some(@ssa.I32(2147483647)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32RemS, @ssa.I32(-7), @ssa.I32(2)),
    Some(@ssa.I32(-1)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32RemS, @ssa.I32(-2147483648), @ssa.I32(-1)),
    Some(@ssa.I32(0)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32RemU, @ssa.I32(-1), @ssa.I32(10)),
    Some(@ssa.I32(5)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Shl, @ssa.I32(1), @ssa.I32(32)),
    Some(@ssa.I32(1)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32ShrS, @ssa.I32(-8), @ssa.I32(1)),
    Some(@ssa.I32(-4)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32ShrU, @ssa.I32(-1), @ssa.I32(1)),
    Some(@ssa.I32(2147483647)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Rotl, @ssa.I32(-2147483647), @ssa.I32(1)),
    Some(@ssa.I32(3)),
  )
  assert_eq(
    p9_fold_bin_lit(i32, @ssa.I32Rotr, @ssa.I32(-2147483647), @ssa.I32(1)),
    Some(@ssa.I32(-1073741824)),
  )
  assert_eq(
    p9_fold_bin_lit(
      i64,
      @ssa.I64Add,
      @ssa.I64(9223372036854775807L),
      @ssa.I64(1L),
    ),
    Some(@ssa.I64(-9223372036854775807L - 1L)),
  )
  assert_eq(
    p9_fold_bin_lit(i64, @ssa.I64Shl, @ssa.I64(1L), @ssa.I64(64L)),
    Some(@ssa.I64(1L)),
  )
  assert_eq(
    p9_fold_bin_lit(i64, @ssa.I64ShrU, @ssa.I64(-1L), @ssa.I64(1L)),
    Some(@ssa.I64(9223372036854775807L)),
  )
  assert_eq(
    p9_fold_bin_lit(
      i64,
      @ssa.I64Rotl,
      @ssa.I64(-9223372036854775807L),
      @ssa.I64(1L),
    ),
    Some(@ssa.I64(3L)),
  )
  assert_eq(
    p9_fold_bin_lit(i64, @ssa.I64DivS, @ssa.I64(-7L), @ssa.I64(2L)),
    Some(@ssa.I64(-3L)),
  )
  assert_eq(
    p9_fold_bin_lit(
      i64,
      @ssa.I64RemS,
      @ssa.I64(-9223372036854775807L - 1L),
      @ssa.I64(-1L),
    ),
    Some(@ssa.I64(0L)),
  )
  // trap 条件が成り立つ場合は折り畳まない。
  assert_true(
    p9_fold_bin_lit(i32, @ssa.I32DivS, @ssa.I32(7), @ssa.I32(0)) is None,
  )
  assert_true(
    p9_fold_bin_lit(i32, @ssa.I32DivS, @ssa.I32(-2147483648), @ssa.I32(-1))
    is None,
  )
  assert_true(
    p9_fold_bin_lit(i32, @ssa.I32RemS, @ssa.I32(7), @ssa.I32(0)) is None,
  )
  assert_true(
    p9_fold_bin_lit(i64, @ssa.I64DivS, @ssa.I64(7L), @ssa.I64(0L)) is None,
  )
  assert_true(
    p9_fold_bin_lit(i64, @ssa.I64RemU, @ssa.I64(7L), @ssa.I64(0L)) is None,
  )
  // 比較は符号付き/符号なしで結果が変わる。
  assert_eq(
    p9_fold_cmp_lit(i32, @ssa.I32LtS, @ssa.I32(-1), @ssa.I32(0)),
    Some(@ssa.I32(1)),
  )
  assert_eq(
    p9_fold_cmp_lit(i32, @ssa.I32LtU, @ssa.I32(-1), @ssa.I32(0)),
    Some(@ssa.I32(0)),
  )
  assert_eq(
    p9_fold_cmp_lit(i64, @ssa.I64GtS, @ssa.I64(-1L), @ssa.I64(0L)),
    Some(@ssa.I32(0)),
  )
  assert_eq(
    p9_fold_cmp_lit(i64, @ssa.I64GeU, @ssa.I64(-1L), @ssa.I64(0L)),
    Some(@ssa.I32(1)),
  )
  assert_eq(
    p9_fold_cmp_lit(i64, @ssa.I64Ne, @ssa.I64(5L), @ssa.I64(5L)),
    Some(@ssa.I32(0)),
  )
}

///|
test "phase9 cse: duplicates of integer un/cmp/select are merged" {
  let f = t_func(
    [@ssa.I32, @ssa.I64],
    [@ssa.I64],
    [
      @ssa.I32, // v0 param
      @ssa.I64, // v1 param (unused)
      @ssa.I64, // v2 extend_u(v0)
      @ssa.I64, // v3 extend_u(v0) (dup)
      @ssa.I32, // v4 cmp lt_s(v0, v0)
      @ssa.I32, // v5 cmp lt_s(v0, v0) (dup)
      @ssa.I64, // v6 select(v4, v2, v3)
      @ssa.I64, // v7 select(v5, v2, v3) (置換後に v6 と同式)
    ],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(3))),
      t_op(2, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(0), t_v(4))),
      t_op(3, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(0), t_v(5))),
      t_op(4, @ssa.Select(t_v(4), t_v(2), t_v(3), t_v(6))),
      t_op(5, @ssa.Select(t_v(5), t_v(2), t_v(3), t_v(7))),
    ],
    @ssa.Yield([t_v(7)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("cse"))
  assert_eq(t_applied(r, "cse"), 3)
  assert_eq(t_rejected_total(r), 0)
  assert_eq(t_positions(r.func), [0, 2, 4])
  assert_eq(result_op_count(r, "i64.extend_i32_u"), 1)
  let text = t_dump(r.func)
  assert_eq(text.contains("select"), true)
  assert_true(text.contains("yield v6"))
  assert_eq(t_error_codes(r.func), "")
}

///|
fn result_op_count(result : SimplifyResult, needle : String) -> Int32 {
  let mut n = 0
  for line in t_dump(result.func).split("\n") {
    if line.contains(needle) {
      n = n + 1
    }
  }
  n
}

///|
// ---------------------------------------------------------------------------
// 定数伝播（constprop）
// ---------------------------------------------------------------------------

test "phase9 constprop: folds integer bin/un/cmp/select and propagates chains" {
  let f = t_func(
    [],
    [@ssa.I32],
    [
      @ssa.I32, // v0 const 7
      @ssa.I32, // v1 const 5
      @ssa.I32, // v2 add(v0,v1) = 12
      @ssa.I32, // v3 const 1
      @ssa.I32, // v4 select(v3,v2,v1) = 12
      @ssa.I32, // v5 mul(v2,v1) = 60
      @ssa.I32, // v6 cmp lt_s(v0,v1) = 0
      @ssa.I64, // v7 const 1L
      @ssa.I64, // v8 const 63L
      @ssa.I64, // v9 shl(v7,v8) = i64.min
      @ssa.I32, // v10 wrap(v9) = 0
      @ssa.I32, // v11 clz(v1) = 29
      @ssa.I32, // v12 eqz(v6) = 1
      @ssa.I64, // v13 extend_u(v0) = 7
    ],
    [
      p9_c_i32(0, 7, 0),
      p9_c_i32(1, 5, 1),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      p9_c_i32(3, 1, 3),
      t_op(4, @ssa.Select(t_v(3), t_v(2), t_v(1), t_v(4))),
      t_op(5, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(1), t_v(5))),
      t_op(6, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(6))),
      p9_c_i64(7, 1L, 7),
      p9_c_i64(8, 63L, 8),
      t_op(9, @ssa.Bin(@ssa.I64Shl, t_v(7), t_v(8), t_v(9))),
      t_op(10, @ssa.Un(@ssa.I32WrapI64, t_v(9), t_v(10))),
      t_op(11, @ssa.Un(@ssa.I32Clz, t_v(1), t_v(11))),
      t_op(12, @ssa.Un(@ssa.I32Eqz, t_v(6), t_v(12))),
      t_op(13, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(13))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let before_types = t_value_types(f)
  let result = simplify(f, t_only("constprop"))
  assert_eq(t_applied(result, "constprop"), 9)
  p9_assert_only(result, "constprop", 9)
  assert_eq(t_rejected_total(result), 0)
  let text = t_dump(result.func)
  assert_true(text.contains("v2 = const 12 : i32"))
  assert_true(text.contains("v5 = const 60 : i32"))
  assert_true(text.contains("v6 = const 0 : i32"))
  assert_true(text.contains("v10 = const 0 : i32"))
  assert_true(text.contains("v11 = const 29 : i32"))
  assert_true(text.contains("v12 = const 1 : i32"))
  assert_true(text.contains("v13 = const 7L : i64"))
  assert_false(text.contains("i32.add"))
  assert_false(text.contains("i32.mul"))
  assert_false(text.contains("i64.shl"))
  assert_false(text.contains("i32.eqz"))
  // select は置換で消え、yield は v2 を参照する。
  assert_false(text.contains("select"))
  assert_true(text.contains("yield v2"))
  // select の op（pos 4）だけが消え、他の op の pos は元のまま。
  assert_eq(t_positions(result.func), [
    0, 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13,
  ])
  // values 配列（ValueId -> 型）は不変。
  assert_eq(t_value_types(result.func).length(), before_types.length())
  for i, ty in before_types {
    assert_eq(result.func.values[i], ty)
  }
  assert_eq(t_error_codes(result.func), "")
  // 2 回目は新規適用なし（冪等）。
  let second = simplify(result.func, t_only("constprop"))
  assert_eq(t_applied(second, "constprop"), 0)
  assert_eq(t_dump(second.func), t_dump(result.func))
}

///|
test "phase9 constprop: div/rem traps are preserved; rem_s(MIN,-1) folds" {
  // 0 除算: 折り畳まない（trap を保存）。
  let div0 = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 0),
      p9_c_i32(1, 0, 1),
      t_op(2, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let div0_before = t_dump(div0)
  let r0 = simplify(div0, t_only("constprop"))
  assert_eq(t_applied(r0, "constprop"), 0)
  assert_eq(t_rejected(r0, "constprop:trap-preserved"), 1)
  assert_eq(t_dump(r0.func), div0_before)
  assert_true(t_dump(r0.func).contains("i32.div_s"))
  assert_eq(t_error_codes(r0.func), "")
  // 全パス ON でも div は残る（constprop は trap 保存、DCE は trap op を残す）。
  let all = simplify(div0, PassConfig::all())
  assert_true(t_dump(all.func).contains("i32.div_s"))
  assert_eq(t_applied(all, "dce"), 0)
  assert_eq(t_error_codes(all.func), "")

  // div_s(MIN, -1) も trap。
  let divmin = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, -2147483648, 0),
      p9_c_i32(1, -1, 1),
      t_op(2, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rmin = simplify(divmin, t_only("constprop"))
  assert_eq(t_applied(rmin, "constprop"), 0)
  assert_eq(t_rejected(rmin, "constprop:trap-preserved"), 1)
  assert_eq(t_dump(rmin.func), t_dump(divmin))

  // rem_s(MIN, -1) = 0（trap しない）なので折り畳む。
  let remmin = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, -2147483648, 0),
      p9_c_i32(1, -1, 1),
      t_op(2, @ssa.Bin(@ssa.I32RemS, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rr = simplify(remmin, t_only("constprop"))
  assert_eq(t_applied(rr, "constprop"), 1)
  assert_eq(t_rejected_total(rr), 0)
  assert_true(t_dump(rr.func).contains("v2 = const 0 : i32"))
  assert_false(t_dump(rr.func).contains("rem_s"))

  // rem_u(7, 3) = 1、div_u(7, 2) = 3、i64.rem_u(7, 0) は trap 保存。
  let remu = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 0),
      p9_c_i32(1, 3, 1),
      t_op(2, @ssa.Bin(@ssa.I32RemU, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let ru = simplify(remu, t_only("constprop"))
  assert_eq(t_applied(ru, "constprop"), 1)
  assert_true(t_dump(ru.func).contains("v2 = const 1 : i32"))

  let rem64 = t_func(
    [],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [
      p9_c_i64(0, 7L, 0),
      p9_c_i64(1, 0L, 1),
      t_op(2, @ssa.Bin(@ssa.I64RemU, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let r64 = simplify(rem64, t_only("constprop"))
  assert_eq(t_applied(r64, "constprop"), 0)
  assert_eq(t_rejected(r64, "constprop:trap-preserved"), 1)
  assert_true(t_dump(r64.func).contains("i64.rem_u"))
}

///|
test "phase9 constprop: float/trunc/reinterpret and v128 are never folded" {
  let f = t_func(
    [],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [
      t_op(0, @ssa.Const(@ssa.F32Bits(0x3F800000), t_v(0))),
      t_op(1, @ssa.Const(@ssa.F32Bits(0x40000000), t_v(1))),
      t_op(2, @ssa.Bin(@ssa.F32Add, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let r = simplify(f, t_only("constprop"))
  assert_eq(t_applied(r, "constprop"), 0)
  assert_eq(t_rejected(r, "constprop:unsupported-op"), 1)
  assert_eq(t_dump(r.func), before)
  assert_true(t_dump(r.func).contains("f32.add"))
  assert_eq(t_error_codes(r.func), "")
  // 全パス ON でも f32 は折り畳まれない。
  let all = simplify(f, PassConfig::all())
  assert_eq(t_dump(all.func), before)
  assert_eq(t_error_codes(all.func), "")
  // f32.eq（結果 i32）と trunc も対象外。
  let g = t_func(
    [],
    [@ssa.I32],
    [@ssa.F32, @ssa.F32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.F32Bits(0x7FC00000), t_v(0))),
      t_op(1, @ssa.Const(@ssa.F32Bits(0x7FC00000), t_v(1))),
      t_op(2, @ssa.Cmp(@ssa.F32Eq, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rg = simplify(g, t_only("constprop"))
  assert_eq(t_applied(rg, "constprop"), 0)
  assert_eq(t_rejected(rg, "constprop:unsupported-op"), 1)
  assert_eq(t_dump(rg.func), t_dump(g))
}

///|
test "phase9 constprop: select cond-not-constant, same-value and equal-const cases" {
  // cond 非定数・両枝異なる -> 不適用。
  let diff = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(3), t_v(2))),
      t_op(1, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let rd = simplify(diff, t_only("constprop"))
  assert_eq(t_applied(rd, "constprop"), 0)
  assert_eq(t_rejected(rd, "constprop:cond-not-constant"), 1)
  assert_eq(t_dump(rd.func), t_dump(diff))
  // cond 非定数・両枝が同じ SSA 値 -> 置換。
  let same = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Select(t_v(0), t_v(1), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(2)]),
  )
  let rs = simplify(same, t_only("constprop"))
  assert_eq(t_applied(rs, "constprop"), 1)
  assert_false(t_dump(rs.func).contains("select"))
  assert_true(t_dump(rs.func).contains("yield v1"))
  assert_eq(t_error_codes(rs.func), "")
  // cond 非定数・両枝が同じ定数値（別 ValueId）-> その定数へ差し替え。
  let eqc = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 9, 1),
      p9_c_i32(1, 9, 2),
      t_op(2, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let re = simplify(eqc, t_only("constprop"))
  assert_eq(t_applied(re, "constprop"), 1)
  assert_true(t_dump(re.func).contains("v3 = const 9 : i32"))
  assert_false(t_dump(re.func).contains("select"))
  // cond が定数 0 なら b を選ぶ。
  let zero = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 0, 0),
      p9_c_i32(1, 11, 1),
      p9_c_i32(2, 22, 2),
      t_op(3, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let rz = simplify(zero, t_only("constprop"))
  assert_eq(t_applied(rz, "constprop"), 1)
  assert_true(t_dump(rz.func).contains("yield v2"))
  assert_eq(t_error_codes(rz.func), "")
}

///|
// ---------------------------------------------------------------------------
// CSE
// ---------------------------------------------------------------------------

test "phase9 cse: merges identical integer bin/const/cmp in the same region" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param
      @ssa.I32, // v1 param
      @ssa.I32, // v2 add
      @ssa.I32, // v3 add (dup)
      @ssa.I32, // v4 const 7
      @ssa.I32, // v5 const 7 (dup)
      @ssa.I32, // v6 cmp
      @ssa.I32, // v7 cmp (dup)
      @ssa.I32, // v8 add(v3,v5)
      @ssa.I32, // v9 add(v2,v4) -> v8 と同式
    ],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(3))),
      p9_c_i32(2, 7, 4),
      p9_c_i32(3, 7, 5),
      t_op(4, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(6))),
      t_op(5, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(1), t_v(7))),
      t_op(6, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(5), t_v(8))),
      t_op(7, @ssa.Bin(@ssa.I32Add, t_v(2), t_v(4), t_v(9))),
    ],
    @ssa.Yield([t_v(9)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("cse"))
  // v3, v5, v7 の重複と、置換後に入力が揃う v9 の 4 件。
  assert_eq(t_applied(result, "cse"), 4)
  p9_assert_only(result, "cse", 4)
  assert_eq(t_rejected_total(result), 0)
  let text = t_dump(result.func)
  assert_eq(t_positions(result.func), [0, 2, 4, 6])
  assert_eq(result.func.body.ops.length(), 4)
  assert_true(text.contains("v2 = i32.add v0, v1"))
  assert_true(text.contains("v4 = const 7 : i32"))
  assert_true(text.contains("v6 = i32.lt_s v0, v1"))
  assert_true(text.contains("v8 = i32.add v2, v4"))
  assert_true(text.contains("yield v8"))
  assert_false(text.contains("v3 ="))
  assert_eq(t_error_codes(result.func), "")
  // 2 回目は適用なし（冪等）で IR 不変。
  let second = simplify(result.func, t_only("cse"))
  assert_eq(t_applied(second, "cse"), 0)
  assert_eq(t_dump(second.func), text)
}

///|
test "phase9 cse: does not merge trapping or effectful operations" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [],
    [
      @ssa.I32, // v0
      @ssa.I32, // v1
      @ssa.I32, // v2 div
      @ssa.I32, // v3 div (dup)
      @ssa.I32, // v4 global.get
      @ssa.I32, // v5 global.get (dup)
      @ssa.I32, // v6 load
      @ssa.I32, // v7 load (dup)
      @ssa.I32, // v8 call result
      @ssa.I32, // v9 call result (dup)
    ],
    [
      t_op(0, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(3))),
      t_op(2, @ssa.GlobalGet(0, @ssa.I32, t_v(4))),
      t_op(3, @ssa.GlobalGet(0, @ssa.I32, t_v(5))),
      t_op(4, @ssa.Load(@ssa.I32Load, p9_memarg(2, 0), t_v(0), t_v(6))),
      t_op(5, @ssa.Load(@ssa.I32Load, p9_memarg(2, 0), t_v(0), t_v(7))),
      t_op(6, @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [t_v(0)], [t_v(8)])),
      t_op(7, @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [t_v(0)], [t_v(9)])),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, t_only("cse"))
  assert_eq(t_applied(result, "cse"), 0)
  assert_eq(t_rejected(result, "cse:trap-op"), 2)
  assert_eq(t_rejected(result, "cse:effectful-op"), 6)
  assert_eq(t_rejected_total(result), 8)
  assert_eq(t_dump(result.func), before)
  assert_eq(t_error_codes(result.func), "")
  // 全パス ON: trap は残り、未使用の global.get/load/call 結果も CSE されない。
  let all = simplify(f, PassConfig::all())
  assert_true(t_dump(all.func).contains("i32.div_s"))
  assert_true(t_dump(all.func).contains("i32.load"))
  // 未使用の global.get は読み取りのみで副作用がないため独立 DCE が削除する
  // （CSE は統合しない）。
  assert_false(t_dump(all.func).contains("global.get"))
  assert_eq(t_applied(all, "cse"), 0)
  assert_eq(t_applied(all, "dce"), 2)
  assert_eq(t_error_codes(all.func), "")
}

///|
test "phase9 cse: does not merge float (NaN) or SIMD/ref operations" {
  let f = t_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.F32, @ssa.F32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.F32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.F32Add, t_v(0), t_v(1), t_v(3))),
      t_op(2, @ssa.Cmp(@ssa.F32Eq, t_v(0), t_v(1), t_v(4))),
      t_op(3, @ssa.Cmp(@ssa.F32Eq, t_v(0), t_v(1), t_v(5))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let r = simplify(f, t_only("cse"))
  assert_eq(t_applied(r, "cse"), 0)
  assert_eq(t_rejected(r, "cse:float-nan"), 4)
  assert_eq(t_dump(r.func), before)
  // ref.is_null は pure でも Phase 9 の CSE 対象外（unsupported-op）。
  let ref_func = t_func(
    [@ssa.FuncRef],
    [@ssa.I32],
    [@ssa.FuncRef, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.RefIsNull(t_v(0), t_v(1))),
      t_op(1, @ssa.RefIsNull(t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rr = simplify(ref_func, t_only("cse"))
  assert_eq(t_applied(rr, "cse"), 0)
  assert_eq(t_rejected(rr, "cse:unsupported-op"), 2)
  assert_eq(t_dump(rr.func), t_dump(ref_func))
}

///|
/// 両枝が同じ式でも、then/else の別領域は統合しない（支配関係なし）。
fn p9_if_two_branches() -> @ssa.Func {
  let then_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [t_op(1, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(2), t_v(3)))],
    @ssa.Yield([t_v(3)]),
  )
  let else_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [t_op(2, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(2), t_v(4)))],
    @ssa.Yield([t_v(4)]),
  )
  t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 cond
      @ssa.I32, // v1
      @ssa.I32, // v2
      @ssa.I32, // v3 then add
      @ssa.I32, // v4 else add
      @ssa.I32, // v5 if result
    ],
    [t_op(0, @ssa.If(t_v(0), [], then_region, else_region, [t_v(5)]))],
    @ssa.Yield([t_v(5)]),
  )
}

///|
/// 親領域と block 子領域に同じ式。子は親の定義を再利用しない。
fn p9_block_parent_child() -> @ssa.Func {
  let child = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(3)))],
    @ssa.Yield([t_v(3)]),
  )
  t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0
      @ssa.I32, // v1
      @ssa.I32, // v2 parent add
      @ssa.I32, // v3 child add
      @ssa.I32, // v4 block result
    ],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Block([], child, [t_v(4)])),
    ],
    @ssa.Yield([t_v(4)]),
  )
}

///|
test "phase9 cse: cross-region duplicates are never merged" {
  let branches = p9_if_two_branches()
  assert_eq(t_error_codes(branches), "")
  let before_branches = t_dump(branches)
  let r = simplify(branches, t_only("cse"))
  assert_eq(t_applied(r, "cse"), 0)
  assert_eq(t_rejected_total(r), 0)
  assert_eq(t_dump(r.func), before_branches)
  assert_eq(t_error_codes(r.func), "")

  let parent_child = p9_block_parent_child()
  assert_eq(t_error_codes(parent_child), "")
  let before_pc = t_dump(parent_child)
  let r2 = simplify(parent_child, t_only("cse"))
  assert_eq(t_applied(r2, "cse"), 0)
  assert_eq(t_dump(r2.func), before_pc)
  assert_eq(t_error_codes(r2.func), "")
}

///|
test "phase9 cse: commutative swapped operands and different inputs are not merged" {
  let swapped = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(0), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(swapped), "")
  let r = simplify(swapped, t_only("cse"))
  assert_eq(t_applied(r, "cse"), 0)
  assert_eq(t_rejected_total(r), 0)
  assert_eq(t_dump(r.func), t_dump(swapped))
  let diff = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(0), t_v(3))),
      t_op(2, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let rd = simplify(diff, t_only("cse"))
  assert_eq(t_applied(rd, "cse"), 0)
  assert_eq(t_dump(rd.func), t_dump(diff))
}

///|
test "phase9 cse: LocalTee state updates are not merged; duplicate inputs still are" {
  let f = t_func_mut(
    [],
    [],
    [@ssa.I32],
    [0],
    [(0, t_v(0))],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(0))),
      p9_c_i32(0, 5, 1),
      t_op(1, @ssa.LocalTee(0, t_v(1), t_v(2))),
      p9_c_i32(2, 5, 3),
      t_op(3, @ssa.LocalTee(0, t_v(3), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("cse"))
  // 2 個目の const 5 は置換される（1 件）が、local.tee は状態更新なので統合しない。
  assert_eq(t_applied(r, "cse"), 1)
  assert_eq(t_rejected(r, "cse:state-op"), 2)
  let text = t_dump(r.func)
  assert_eq(r.func.body.ops.length(), 4)
  assert_true(text.contains("local.tee l0 v1 -> v2"))
  assert_true(text.contains("local.tee l0 v1 -> v4"))
  assert_eq(t_error_codes(r.func), "")
}

///|
// ---------------------------------------------------------------------------
// DCE
// ---------------------------------------------------------------------------

test "phase9 dce: removes dead pure chains and prunes transitively" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 0),
      p9_c_i32(1, 5, 1),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      p9_c_i32(3, 3, 3),
      t_op(4, @ssa.Bin(@ssa.I32Mul, t_v(3), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(0)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, t_only("dce"))
  // v2 -> v1, v4 -> v3 の連鎖で 4 個（v2, v4, v1, v3）を削除。
  assert_eq(t_applied(result, "dce"), 4)
  p9_assert_only(result, "dce", 4)
  assert_eq(t_rejected_total(result), 0)
  assert_eq(t_positions(result.func), [0])
  assert_eq(result.func.body.ops.length(), 1)
  assert_true(t_dump(result.func).contains("v0 = const 7 : i32"))
  assert_true(t_dump(result.func).contains("yield v0"))
  assert_eq(t_error_codes(result.func), "")
  // 2 回目は削除対象なし（冪等）。
  let second = simplify(result.func, t_only("dce"))
  assert_eq(t_applied(second, "dce"), 0)
  assert_eq(t_dump(second.func), t_dump(result.func))
}

///|
test "phase9 dce: removes dead ops inside block and if regions" {
  // block: 子領域の死んだ const/add を削除し、外側の死んだ const も削除。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param
      @ssa.I32, // v1 dead const
      @ssa.I32, // v2 live const
      @ssa.I64, // v3 dead const in block
      @ssa.I64, // v4 dead const in block
      @ssa.I64, // v5 dead add in block
      @ssa.I32, // v6 block result
    ],
    [
      p9_c_i32(0, 5, 1),
      p9_c_i32(1, 7, 2),
      t_op(
        2,
        @ssa.Block(
          [],
          t_region(
            Some(t_l(0)),
            [],
            [],
            [@ssa.I32],
            0,
            1,
            [
              p9_c_i64(3, 3L, 3),
              p9_c_i64(4, 4L, 4),
              t_op(5, @ssa.Bin(@ssa.I64Add, t_v(3), t_v(4), t_v(5))),
            ],
            @ssa.Yield([t_v(2)]),
          ),
          [t_v(6)],
        ),
      ),
    ],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("dce"))
  assert_eq(t_applied(r, "dce"), 4) // v1, v3, v4, v5
  assert_eq(t_positions(r.func), [1, 2])
  match r.func.body.ops[1].kind {
    @ssa.Block(_, inner, _) => {
      assert_eq(inner.ops.length(), 0)
      match inner.term {
        @ssa.Yield(args) => assert_eq(args, [t_v(2)])
        _ => abort("phase9 dce: expected Yield in block")
      }
    }
    _ => abort("phase9 dce: expected Block to survive")
  }
  assert_eq(t_error_codes(r.func), "")

  // if: 両枝の死んだ const/add を削除し、分岐構造と Yield は保存。
  let then_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [p9_c_i32(1, 3, 3), t_op(2, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(3), t_v(4)))],
    @ssa.Yield([t_v(1)]),
  )
  let else_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [p9_c_i32(3, 4, 5), t_op(4, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(5), t_v(6)))],
    @ssa.Yield([t_v(1)]),
  )
  let if_func = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 cond
      @ssa.I32, // v1 value
      @ssa.I32, // v2 if result
      @ssa.I32, // v3 then const
      @ssa.I32, // v4 then add
      @ssa.I32, // v5 else const
      @ssa.I32, // v6 else add
    ],
    [t_op(0, @ssa.If(t_v(0), [], then_region, else_region, [t_v(2)]))],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(if_func), "")
  let ri = simplify(if_func, t_only("dce"))
  assert_eq(t_applied(ri, "dce"), 4)
  assert_eq(ri.func.body.ops.length(), 1)
  match ri.func.body.ops[0].kind {
    @ssa.If(cond, entry, then_r, else_r, out) => {
      assert_eq(cond, t_v(0))
      assert_eq(entry, [])
      assert_eq(out, [t_v(2)])
      assert_eq(then_r.ops.length(), 0)
      assert_eq(else_r.ops.length(), 0)
    }
    _ => abort("phase9 dce: expected If to survive")
  }
  assert_eq(t_error_codes(ri.func), "")
}

///|
test "phase9 dce: loop region dead ops are pruned too" {
  let loop_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [p9_c_i32(1, 3, 1), t_op(2, @ssa.Bin(@ssa.I32Mul, t_v(1), t_v(1), t_v(2)))],
    @ssa.Yield([t_v(0)]),
  )
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Loop([], loop_region, [t_v(3)]))],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("dce"))
  assert_eq(t_applied(r, "dce"), 2) // v1 const と v2 mul
  match r.func.body.ops[0].kind {
    @ssa.Loop(_, inner, out) => {
      assert_eq(inner.ops.length(), 0)
      assert_eq(out, [t_v(3)])
    }
    _ => abort("phase9 dce: expected Loop to survive")
  }
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase9 dce: keeps traps, effects and calls with unused results; drop is transparent" {
  let f = t_func(
    [@ssa.I32],
    [],
    [
      @ssa.I32, // v0 addr
      @ssa.I32, // v1 const 7
      @ssa.I32, // v2 const 0
      @ssa.I32, // v3 div result (unused, trap)
      @ssa.I32, // v4 load result (unused, trap)
      @ssa.I32, // v5 dead const 9
    ],
    [
      p9_c_i32(0, 7, 1),
      p9_c_i32(1, 0, 2),
      t_op(2, @ssa.Bin(@ssa.I32DivS, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.Load(@ssa.I32Load, p9_memarg(2, 0), t_v(0), t_v(4))),
      t_op(4, @ssa.Store(@ssa.I32Store, p9_memarg(2, 0), t_v(0), t_v(1))),
      t_op(5, @ssa.GlobalSet(0, @ssa.I32, t_v(1))),
      t_op(6, @ssa.Call(1, 0, 0, [@ssa.I32], [], [t_v(1)], [])),
      t_op(7, @ssa.Drop(t_v(1))),
      p9_c_i32(8, 9, 5),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("dce"))
  // 削除は no-op の Drop（pos 7）と死んだ const 9（v5）の 2 個。
  assert_eq(t_applied(r, "dce"), 2)
  assert_eq(t_rejected(r, "dce:kept-trap"), 2) // div, load
  assert_eq(t_rejected_total(r), 2)
  // Drop の pos 7 だけが消え、効果 op の pos は変わらない。
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6])
  let text = t_dump(r.func)
  assert_true(text.contains("i32.div_s"))
  assert_true(text.contains("i32.load"))
  assert_true(text.contains("store i32.store"))
  assert_true(text.contains("store global.set"))
  assert_true(text.contains("call 1"))
  assert_false(text.contains("drop"))
  assert_false(text.contains("const 9"))
  assert_eq(t_error_codes(r.func), "")
  // 全パス ON でも trap / 効果は消えない（constprop は div の trap を保存）。
  let all = simplify(f, PassConfig::all())
  assert_true(t_dump(all.func).contains("i32.div_s"))
  assert_true(t_dump(all.func).contains("i32.load"))
  assert_true(t_dump(all.func).contains("call 1"))
  assert_eq(t_applied(all, "dce"), 2)
  assert_eq(t_error_codes(all.func), "")
}

///|
test "phase9 dce: a pure value used only by drop is removed with the drop" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 7, 1),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Drop(t_v(2))),
      p9_c_i32(3, 5, 3),
      t_op(4, @ssa.Drop(t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("dce"))
  // Drop 2 個 + 死んだ add + const 7 + const 5 = 5 個削除。
  assert_eq(t_applied(r, "dce"), 5)
  assert_eq(t_rejected_total(r), 0)
  assert_eq(r.func.body.ops.length(), 0)
  assert_eq(t_error_codes(r.func), "")
  // Drop の入力が trap なら、Drop だけ消えて trap op は残る。
  let trap_drop = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 1, 1),
      t_op(1, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Drop(t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(trap_drop), "")
  let rt = simplify(trap_drop, t_only("dce"))
  assert_eq(t_applied(rt, "dce"), 1) // Drop のみ
  assert_eq(t_rejected(rt, "dce:kept-trap"), 1)
  assert_true(t_dump(rt.func).contains("i32.div_s"))
  assert_false(t_dump(rt.func).contains("drop"))
  assert_eq(t_error_codes(rt.func), "")
}

///|
test "phase9 dce: keeps local_inits synthetic consts and state updates" {
  let f = t_func_mut(
    [],
    [],
    [@ssa.I32],
    [0],
    [(0, t_v(0))],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(0))),
      p9_c_i32(0, 5, 1),
      t_op(1, @ssa.LocalTee(0, t_v(1), t_v(2))),
      p9_c_i32(2, 9, 3),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("dce"))
  assert_eq(t_applied(r, "dce"), 1) // v3
  assert_eq(t_rejected(r, "dce:kept-local-init"), 1)
  assert_eq(t_rejected(r, "dce:kept-state"), 1)
  assert_eq(r.func.local_inits, [(0, t_v(0))])
  let text = t_dump(r.func)
  assert_true(text.contains("init l0 -> v0"))
  assert_true(text.contains("local.tee l0 v1 -> v2"))
  assert_false(text.contains("const 9"))
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase9 dce: runs the pre-verifier before DCE and surfaces failures" {
  let invalid = t_func([], [@ssa.I32], [@ssa.I32], [], @ssa.Yield([t_v(0)]))
  let mut caught = false
  try {
    let _ = simplify(invalid, t_only("dce"))
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught = true
      assert_true(msg.contains("verifier failed before dce"))
      assert_true(msg.contains("E_SSA_"))
    }
  }
  assert_true(caught)
  // 他の新パスもパス後 Verifier で失敗を表面化する。
  let mut caught_constprop = false
  try {
    let _ = simplify(invalid, t_only("constprop"))
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught_constprop = true
      assert_true(msg.contains("verifier failed after constprop"))
    }
  }
  assert_true(caught_constprop)
  let mut caught_cse = false
  try {
    let _ = simplify(invalid, t_only("cse"))
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught_cse = true
      assert_true(msg.contains("verifier failed after cse"))
    }
  }
  assert_true(caught_cse)
  let mut caught_range = false
  try {
    let _ = simplify(invalid, t_only("range"))
    abort("expected SimplifyError")
  } catch {
    VerifyFailed(msg) => {
      caught_range = true
      assert_true(msg.contains("verifier failed after range"))
    }
  }
  assert_true(caught_range)
}

///|
test "phase9 dce: result is deterministic and stats keys are sorted" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p9_c_i64(0, 7L, 1),
      p9_c_i64(1, 0L, 2),
      t_op(2, @ssa.Bin(@ssa.I64RemU, t_v(1), t_v(2), t_v(3))),
      t_op(3, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let a = simplify(f, t_only("dce"))
  let b = simplify(f, t_only("dce"))
  assert_eq(t_applied(a, "dce"), 0)
  assert_eq(t_rejected(a, "dce:kept-trap"), 2)
  assert_eq(t_dump(a.func), t_dump(f))
  assert_eq(t_dump(a.func), t_dump(b.func))
  for i, pair in a.rejected {
    assert_eq(pair.0, b.rejected[i].0)
    assert_eq(pair.1, b.rejected[i].1)
    if i > 0 {
      assert_true(a.rejected[i - 1].0.compare(pair.0) < 0)
    }
  }
}

///|
// ---------------------------------------------------------------------------
// 範囲解析（range）
// ---------------------------------------------------------------------------

test "phase9 range: add/sub/mul bounds and overflow fallback" {
  // v0 param; v1=0xff; v2=v0&0xff; v3=0x0f; v4=v0&0x0f;
  // v5=v2+v4 [0,270]; v6=v2*2 [0,510]; v7=v0-v0 const 0; v8=v0+v0 top.
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0
      @ssa.I32, // v1 const 0xff
      @ssa.I32, // v2 and
      @ssa.I32, // v3 const 0x0f
      @ssa.I32, // v4 and
      @ssa.I32, // v5 add
      @ssa.I32, // v6 const 2
      @ssa.I32, // v7 mul
      @ssa.I32, // v8 sub(v0,v0)
      @ssa.I32, // v9 add(v0,v0)
    ],
    [
      p9_c_i32(0, 0xFF, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p9_c_i32(2, 0x0F, 3),
      t_op(3, @ssa.Bin(@ssa.I32And, t_v(0), t_v(3), t_v(4))),
      t_op(4, @ssa.Bin(@ssa.I32Add, t_v(2), t_v(4), t_v(5))),
      p9_c_i32(5, 2, 6),
      t_op(6, @ssa.Bin(@ssa.I32Mul, t_v(2), t_v(6), t_v(7))),
      t_op(7, @ssa.Bin(@ssa.I32Sub, t_v(0), t_v(0), t_v(8))),
      t_op(8, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(0), t_v(9))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_ranges(f)
  let v5 = match a.get(t_v(5)) {
    Some(x) => x
    None => abort("range v5")
  }
  assert_eq(v5.umin, 0UL)
  assert_eq(v5.umax, 270UL)
  assert_eq(v5.smin, 0L)
  assert_eq(v5.smax, 270L)
  let v7 = match a.get(t_v(7)) {
    Some(x) => x
    None => abort("range v7")
  }
  assert_eq(v7.umin, 0UL)
  assert_eq(v7.umax, 510UL)
  let v8 = match a.get(t_v(8)) {
    Some(x) => x
    None => abort("range v8")
  }
  assert_eq(v8.constant_i32(), Some(0))
  // オーバーフローし得る加算は ⊤（不明）に落ちる。
  assert_true(a.get(t_v(9)) is None)
  assert_true(a.rejected.contains(("range:unbounded", 1)))
  // 2 回解析しても同じ。
  assert_eq(analyze_ranges(f).dump(f), a.dump(f))
  // range 単独では IR 不変。
  let r = simplify(f, t_only("range"))
  assert_eq(t_dump(r.func), t_dump(f))
  assert_true(r.func.body.ops.length() == f.body.ops.length())
  // applied は v2, v4, v5, v7, v8 の 5 件（Const と v9 の ⊤ は除く）。
  assert_eq(t_applied(r, "range"), 5)
}

///|
test "phase9 range: shifts, rotations and sign/zero extensions" {
  // v0 param i32
  // v1 = 0xff; v2 = v0 & v1 [0,255]
  // v3 = 4; v4 = v2 << 4 [0, 4080]
  // v5 = v2 >>u 4 [0, 15]
  // v6 = v0 >>s 4 [-2^27, 2^27-1]
  // v7 = v0 rotl 8 (known bits none -> 不明)
  // v8 = extend_i32_u(v0) [0, 2^32-1]
  // v9 = 0xffff; v10 = v8 & v9 (i64) [0, 65535]
  // v11 = wrap(v10) [0, 65535]
  // v12 = extend8_s(v0) [-128,127]
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0
      @ssa.I32, // v1 const 0xff
      @ssa.I32, // v2 and
      @ssa.I32, // v3 const 4
      @ssa.I32, // v4 shl
      @ssa.I32, // v5 shr_u
      @ssa.I32, // v6 shr_s
      @ssa.I32, // v7 rotl
      @ssa.I64, // v8 extend_u
      @ssa.I64, // v9 const 0xffff
      @ssa.I64, // v10 i64 and
      @ssa.I32, // v11 wrap
      @ssa.I32, // v12 extend8_s
    ],
    [
      p9_c_i32(0, 0xFF, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p9_c_i32(2, 4, 3),
      t_op(3, @ssa.Bin(@ssa.I32Shl, t_v(2), t_v(3), t_v(4))),
      t_op(4, @ssa.Bin(@ssa.I32ShrU, t_v(2), t_v(3), t_v(5))),
      t_op(5, @ssa.Bin(@ssa.I32ShrS, t_v(0), t_v(3), t_v(6))),
      t_op(7, @ssa.Bin(@ssa.I32Rotl, t_v(0), t_v(3), t_v(7))),
      t_op(8, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(8))),
      p9_c_i64(9, 0xFFFFL, 9),
      t_op(10, @ssa.Bin(@ssa.I64And, t_v(8), t_v(9), t_v(10))),
      t_op(11, @ssa.Un(@ssa.I32WrapI64, t_v(10), t_v(11))),
      t_op(12, @ssa.Un(@ssa.I32Extend8S, t_v(0), t_v(12))),
    ],
    @ssa.Yield([t_v(12)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_ranges(f)
  let v4 = match a.get(t_v(4)) {
    Some(x) => x
    None => abort("range v4")
  }
  assert_eq(v4.umax, 4080UL)
  assert_eq(v4.known_zero & 0xF, 0xF)
  let v5 = match a.get(t_v(5)) {
    Some(x) => x
    None => abort("range v5")
  }
  assert_eq(v5.umax, 15UL)
  let v6 = match a.get(t_v(6)) {
    Some(x) => x
    None => abort("range v6")
  }
  assert_eq(v6.smin, -134217728L)
  assert_eq(v6.smax, 134217727L)
  assert_true(a.get(t_v(7)) is None) // 既知ビットなしの rotl は不明
  let v8 = match a.get(t_v(8)) {
    Some(x) => x
    None => abort("range v8")
  }
  assert_eq(v8.umin, 0UL)
  assert_eq(v8.umax, 0xFFFFFFFFUL)
  assert_eq(v8.known_zero, -4294967296L) // 上位 32bit が既知 0
  let v10 = match a.get(t_v(10)) {
    Some(x) => x
    None => abort("range v10")
  }
  assert_eq(v10.umax, 65535UL)
  let v11 = match a.get(t_v(11)) {
    Some(x) => x
    None => abort("range v11")
  }
  assert_eq(v11.umax, 65535UL)
  let v12 = match a.get(t_v(12)) {
    Some(x) => x
    None => abort("range v12")
  }
  assert_eq(v12.smin, -128L)
  assert_eq(v12.smax, 127L)
}

///|
test "phase9 range: eqz/cmp/select facts and known-zero inference" {
  // v1 = v0 | 1 -> bit0 既知 1 -> eqz は定数 0
  // v3 = cmp lt_s(v0, 1) -> [0,1]
  // v4 = select(v0, v2, v5) where v2 = v0 & 0xff [0,255], v5 = const 5
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0
      @ssa.I32, // v1 const 1
      @ssa.I32, // v2 or
      @ssa.I32, // v3 eqz(v2) = 0
      @ssa.I32, // v4 const 1
      @ssa.I32, // v5 cmp lt_s
      @ssa.I32, // v6 const 0xff
      @ssa.I32, // v7 and
      @ssa.I32, // v8 const 5
      @ssa.I32, // v9 select
    ],
    [
      p9_c_i32(0, 1, 1),
      t_op(1, @ssa.Bin(@ssa.I32Or, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32Eqz, t_v(2), t_v(3))),
      p9_c_i32(3, 1, 4),
      t_op(4, @ssa.Cmp(@ssa.I32LtS, t_v(0), t_v(4), t_v(5))),
      p9_c_i32(5, 0xFF, 6),
      t_op(6, @ssa.Bin(@ssa.I32And, t_v(0), t_v(6), t_v(7))),
      p9_c_i32(7, 5, 8),
      t_op(8, @ssa.Select(t_v(0), t_v(7), t_v(8), t_v(9))),
    ],
    @ssa.Yield([t_v(9)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_ranges(f)
  let v3 = match a.get(t_v(3)) {
    Some(x) => x
    None => abort("range v3")
  }
  assert_eq(v3.constant_i32(), Some(0))
  let v5 = match a.get(t_v(5)) {
    Some(x) => x
    None => abort("range v5")
  }
  assert_eq(v5.umin, 0UL)
  assert_eq(v5.umax, 1UL)
  let v9 = match a.get(t_v(9)) {
    Some(x) => x
    None => abort("range v9")
  }
  assert_eq(v9.umin, 0UL)
  assert_eq(v9.umax, 255UL)
  assert_eq(v9.known_zero & 0xFFFFFF00L, 0xFFFFFF00L)
  // select の cond が定数なら選んだ枝の事実になる。
  let cond_zero = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 0, 0),
      p9_c_i32(1, 7, 1),
      p9_c_i32(2, 9, 2),
      t_op(3, @ssa.Select(t_v(0), t_v(1), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let ac = analyze_ranges(cond_zero)
  match ac.get(t_v(3)) {
    Some(fact) => assert_eq(fact.constant_i32(), Some(9))
    None => abort("range select const")
  }
}

///|
test "phase9 range: unsupported and unknown operations stay conservative (top)" {
  // v0 param; v1 load; v2 = v0 / v0 (trap し得る); v3 = f32.eq は i32 結果だが対象外
  let then_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [],
    @ssa.Yield([t_v(0)]),
  )
  let else_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [],
    @ssa.Yield([t_v(0)]),
  )
  let f = t_func(
    [@ssa.I32, @ssa.F32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param
      @ssa.F32, // v1 param
      @ssa.I32, // v2 load
      @ssa.I32, // v3 div_s
      @ssa.I32, // v4 f32.eq
      @ssa.I32, // v5 if result
    ],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p9_memarg(2, 0), t_v(0), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I32DivS, t_v(0), t_v(0), t_v(3))),
      t_op(2, @ssa.Cmp(@ssa.F32Eq, t_v(1), t_v(1), t_v(4))),
      t_op(3, @ssa.If(t_v(0), [], then_region, else_region, [t_v(5)])),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let a = analyze_ranges(f)
  assert_true(a.get(t_v(2)) is None) // load
  assert_true(a.get(t_v(3)) is None) // div は trap し得るので ⊤
  assert_true(a.get(t_v(4)) is None) // float cmp
  assert_true(a.get(t_v(5)) is None) // if の結果
  assert_eq(a.rejected.contains(("range:unsupported-op", 2)), true) // load, f32.eq
  assert_eq(a.rejected.contains(("range:unbounded", 1)), true) // div
  assert_eq(a.rejected.contains(("range:control-result", 1)), true) // if
  let dump = a.dump(f)
  assert_true(dump.contains("v2 : i32 ?"))
  assert_true(dump.contains("v5 : i32 ?"))
  // range 単独は IR 恒等・Verifier 通過。
  let r = simplify(f, t_only("range"))
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_applied(r, "range"), 0)
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase9 range: facts API is usable for Phase 10 (known-zero / max checks)" {
  // v0 param i32; v1 = 0xffff; v2 = v0 & v1 -> umax 65535, known_zero 上位16bit
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p9_c_i32(0, 0xFFFF, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let a = analyze_ranges(f)
  let fact = a.fact_or_top(f, t_v(2))
  assert_false(fact.is_top())
  assert_true(fact.umax <= 65535UL)
  assert_true((fact.known_zero & 0xFFFF0000L) == 0xFFFF0000L)
  assert_true(fact.umin == 0UL)
  // 不明な値は top を返し、その場合は umax が型の上限になる。
  let top = a.fact_or_top(f, t_v(0))
  assert_true(top.is_top())
  assert_eq(top.umax, 0xFFFFFFFFUL)
  let _ = a.get(t_v(2))
  let dump = a.dump(f)
  assert_true(dump.contains("v1 : i32 const=0xffff"))
  assert_true(dump.contains("v2 : i32 const=- umin=0 umax=65535"))
}

///|
/// range の applied は「⊤ より精密な transfer 結果」を数え、`Const` 単体と
/// 単なる `LocalTee` 別名は数えない（docs/ssa/design.md §12.29）。
test "phase9 range: LocalTee alias propagates fact but is not counted as applied" {
  let f = t_func_mut(
    [],
    [],
    [@ssa.I32],
    [0],
    [(0, t_v(0))],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(-1, @ssa.Const(@ssa.I32(0), t_v(0))),
      p9_c_i32(0, 5, 1),
      t_op(1, @ssa.LocalTee(0, t_v(1), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("range"))
  assert_eq(t_applied(r, "range"), 0)
  let a = analyze_ranges(f)
  let fact = a.fact_or_top(f, t_v(2))
  assert_eq(fact.constant, Some(5L))
  assert_true(t_dump(r.func) == t_dump(f))
}
