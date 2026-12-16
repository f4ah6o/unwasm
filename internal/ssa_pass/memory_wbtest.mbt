///|
/// Phase 7-memory-1: 簡約パス（R01-R05）が基本 load/store を
/// 削除・書換え・並べ替えしないことの whitebox テスト。
/// `engine.mbt` の `op_inputs`/`op_is_removable`/`rebuild_kind` の Load/Store 対応と、
/// DCE が「未使用になっても movable でないメモリ op を残す」ことを固定する。

///|
fn m7p_memarg(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
/// R01 が `wrap(popcnt(zext(x)))` を `popcnt32(x)` に差し替えると、`x` を定義する
/// Load だけが未使用になる。movable でないため DCE は Load を削除しない。
test "phase7 simplify: load survives DCE when its only user is removed by r01" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      // v1 = i32.load(addr = v0)
      t_op(0, @ssa.Load(@ssa.I32Load, m7p_memarg(2, 4), t_v(0), t_v(1))),
      // v2 = i64.extend_i32_u v1 / v3 = i64.popcnt v2 / v4 = i32.wrap_i64 v3
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I64Popcnt, t_v(2), t_v(3))),
      t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  // R01 単独: Load は残り、不要になった extend/popcnt は削除される。
  let r01_only = simplify(f, t_only("r01"))
  assert_eq(t_applied(r01_only, "r01"), 1)
  let ops = r01_only.func.body.ops
  assert_eq(ops.length(), 2)
  match ops[0].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.I32Load)
      assert_eq(ma, m7p_memarg(2, 4))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 1)
    }
    _ => abort("phase7-simplify-load-dce: expected Load to survive DCE")
  }
  assert_eq(ops[0].pos, 0)
  match ops[1].kind {
    @ssa.Un(op, v, out) => {
      assert_eq(op, @ssa.I32Popcnt)
      assert_eq(v.index, 1) // Load の結果を直接使う
      assert_eq(out.index, 4)
    }
    _ => abort("phase7-simplify-load-dce: expected rewritten i32.popcnt")
  }
  assert_eq(ops[1].pos, 3)
  assert_eq(t_error_codes(r01_only.func), "")
  // 全パス ON: 独立 DCE が未使用の i32.popcnt も削除し、Load だけが残る。
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r01"), 1)
  assert_eq(t_applied(result, "dce"), 1)
  let all_ops = result.func.body.ops
  assert_eq(all_ops.length(), 1)
  match all_ops[0].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.I32Load)
      assert_eq(ma, m7p_memarg(2, 4))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 1)
    }
    _ => abort("phase7-simplify-load-dce: expected Load to survive full DCE")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// R01-R05 は Load/Store を書換え対象にせず、DCE/再構築でも削除・並べ替えしない
/// （パス後 IR が byte 同一 = dump も同一）。
test "phase7 simplify: load/store are never rewritten, removed or reordered" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(5), t_v(1))),
      t_op(1, @ssa.Store(@ssa.I32Store, m7p_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, m7p_memarg(2, 8), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, PassConfig::all())
  // Phase 11: store の value に単一使用の const が渡るため expr は 1 件計画する
  // （IR と dump は不変。生成コードは store 引数へ literal を直接埋める）。
  assert_eq(t_applied(result, "expr"), 1)
  assert_eq(t_applied_total(result), 1)
  assert_eq(t_positions(result.func), [0, 1, 2])
  assert_eq(t_dump(result.func), before)
  assert_true(
    t_dump(result.func).contains(
      "store i32.store value=v1 addr=v0 offset=0 align=2",
    ),
  )
  assert_true(
    t_dump(result.func).contains("v2 = i32.load offset=8 align=2 addr=v0 : i32"),
  )
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 置換写像（R02: wrap(extend_u(x)) = x）が Load の addr 入力に伝播し、
/// 形・pos・出力は変わらないこと（`rebuild_kind` の Load 対応）。
test "phase7 simplify: r02 substitution reaches load address" {
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(0), t_v(0))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(1))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, m7p_memarg(2, 0), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  let ops = result.func.body.ops
  assert_eq(ops.length(), 2) // const と Load（extend/wrap は削除）
  assert_eq(ops[0].pos, 0)
  assert_eq(ops[1].pos, 3)
  match ops[1].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.I32Load)
      assert_eq(ma, m7p_memarg(2, 0))
      assert_eq(addr.index, 0) // v2 -> v0 に解決
      assert_eq(out.index, 3)
    }
    _ => abort("phase7-simplify-load-subst: expected Load")
  }
  assert_eq(t_error_codes(result.func), "")
}

///|
/// 置換写像が Store の val 入力に伝播し、memarg・addr・pos は不変であること。
test "phase7 simplify: r02 substitution reaches store value" {
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I32(7), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I64ExtendI32U, t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Store(@ssa.I32Store, m7p_memarg(0, 4), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r02"), 1)
  let ops = result.func.body.ops
  assert_eq(ops.length(), 2)
  assert_eq(ops[1].pos, 3)
  match ops[1].kind {
    @ssa.Store(kind, ma, addr, value) => {
      assert_eq(kind, @ssa.I32Store)
      assert_eq(ma, m7p_memarg(0, 4))
      assert_eq(addr.index, 0)
      assert_eq(value.index, 1) // v3 -> v1 に解決
    }
    _ => abort("phase7-simplify-store-subst: expected Store")
  }
  assert_eq(t_error_codes(result.func), "")
}

// ---------------------------------------------------------------------------
// SIMD S3a: v128.load / v128.store（Phase 5 pass の DCE/書換え対象外）。
// ---------------------------------------------------------------------------

///|
/// S3a の load/store も Phase 7 と同じ `op_inputs`/`op_is_removable`/
/// `rebuild_kind` の網羅 arm を通り、R01-R05 で書換え・削除・並べ替えされない
/// （パス後 IR の dump が byte 一致）。
test "simd s3a simplify: v128 load/store are never rewritten, removed or reordered" {
  let f = t_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Load(@ssa.V128Load, m7p_memarg(4, 8), t_v(0), t_v(2))),
      t_op(1, @ssa.Store(@ssa.V128Store, m7p_memarg(4, 16), t_v(0), t_v(1))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied_total(result), 0)
  assert_eq(t_positions(result.func), [0, 1])
  assert_eq(t_dump(result.func), before)
  assert_true(
    t_dump(result.func).contains(
      "v2 = v128.load offset=8 align=4 addr=v0 : v128",
    ),
  )
  assert_true(
    t_dump(result.func).contains(
      "store v128.store value=v1 addr=v0 offset=16 align=4",
    ),
  )
  assert_eq(t_error_codes(result.func), "")
}

///|
/// `v128.load` の結果が未使用でも movable でないため削除しない（比較のため、
/// R01 で不要になった extend/popcnt は削除される）。
test "simd s3a simplify: unused v128.load survives dce" {
  let f = t_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.V128],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
      t_op(3, @ssa.Load(@ssa.V128Load, m7p_memarg(4, 0), t_v(0), t_v(5))),
      t_op(4, @ssa.Store(@ssa.V128Store, m7p_memarg(4, 16), t_v(0), t_v(1))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  // R01 単独: popcnt へ書き換えた 1 op（pos 2）+ load + store。
  let r01_only = simplify(f, t_only("r01"))
  assert_eq(t_applied(r01_only, "r01"), 1)
  let ops = r01_only.func.body.ops
  assert_eq(ops.length(), 3)
  assert_eq(t_positions(r01_only.func), [2, 3, 4])
  match ops[0].kind {
    @ssa.Un(op, v, out) => {
      assert_eq(op, @ssa.I32Popcnt)
      assert_eq(v.index, 0)
      assert_eq(out.index, 4)
    }
    _ => abort("simd-s3a-simplify-load-dce: expected rewritten i32.popcnt")
  }
  match ops[1].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.V128Load)
      assert_eq(ma, m7p_memarg(4, 0))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 5)
    }
    _ => abort("simd-s3a-simplify-load-dce: expected v128.load to survive DCE")
  }
  match ops[2].kind {
    @ssa.Store(kind, ma, addr, value) => {
      assert_eq(kind, @ssa.V128Store)
      assert_eq(ma, m7p_memarg(4, 16))
      assert_eq(addr.index, 0)
      assert_eq(value.index, 1)
    }
    _ => abort("simd-s3a-simplify-load-dce: expected v128.store to survive DCE")
  }
  assert_eq(t_error_codes(r01_only.func), "")
  // 全パス ON: 独立 DCE が未使用の i32.popcnt も削除し、load + store が残る。
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r01"), 1)
  assert_eq(t_applied(result, "dce"), 1)
  let all_ops = result.func.body.ops
  assert_eq(all_ops.length(), 2)
  assert_eq(t_positions(result.func), [3, 4])
  match all_ops[0].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.V128Load)
      assert_eq(ma, m7p_memarg(4, 0))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 5)
    }
    _ =>
      abort(
        "simd-s3a-simplify-load-dce: expected v128.load to survive full DCE",
      )
  }
  match all_ops[1].kind {
    @ssa.Store(kind, ma, addr, value) => {
      assert_eq(kind, @ssa.V128Store)
      assert_eq(ma, m7p_memarg(4, 16))
      assert_eq(addr.index, 0)
      assert_eq(value.index, 1)
    }
    _ => abort("simd-s3a-simplify-load-dce: expected v128.store to survive")
  }
  assert_eq(t_error_codes(result.func), "")
}

// ---------------------------------------------------------------------------
// SIMD S3b: 残り 20 メモリ命令（widen/splat/zero/lane load/lane store）。
// ---------------------------------------------------------------------------

///|
/// S3b の widen/splat/zero load と lane load/store も Phase 7/S3a と同じ
/// `op_inputs`/`op_is_removable`/`rebuild_kind` の網羅 arm を通り、R01-R05 で
/// 書換え・削除・並べ替えされない（パス後 IR の dump が byte 一致）。
test "simd s3b simplify: lane and widen/splat/zero loads are never rewritten, removed or reordered" {
  let f = t_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Load(@ssa.V128Load8x8S, m7p_memarg(3, 0), t_v(0), t_v(2))),
      t_op(1, @ssa.Load(@ssa.V128Load8Splat, m7p_memarg(0, 4), t_v(0), t_v(3))),
      t_op(2, @ssa.Load(@ssa.V128Load32Zero, m7p_memarg(2, 8), t_v(0), t_v(4))),
      t_op(
        3,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          m7p_memarg(0, 16),
          3,
          t_v(0),
          t_v(1),
          t_v(5),
        ),
      ),
      t_op(
        4,
        @ssa.StoreLane(
          @ssa.V128Store16Lane,
          m7p_memarg(0, 20),
          2,
          t_v(0),
          t_v(1),
        ),
      ),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied_total(result), 0)
  assert_eq(t_positions(result.func), [0, 1, 2, 3, 4])
  assert_eq(t_dump(result.func), before)
  let text = t_dump(result.func)
  assert_true(
    text.contains("v2 = v128.load8x8_s offset=0 align=3 addr=v0 : v128"),
  )
  assert_true(
    text.contains("v3 = v128.load8_splat offset=4 align=0 addr=v0 : v128"),
  )
  assert_true(
    text.contains("v4 = v128.load32_zero offset=8 align=2 addr=v0 : v128"),
  )
  assert_true(
    text.contains("v5 = v128.load8_lane 3 offset=16 align=0 addr=v0, v1 : v128"),
  )
  assert_true(
    text.contains(
      "store v128.store16_lane 2 value=v1 addr=v0 offset=20 align=0",
    ),
  )
  assert_eq(t_error_codes(result.func), "")
}

///|
/// S3b の lane load / splat load が未使用になっても movable でない（may_trap +
/// メモリ効果）ため DCE は削除しない。R01 で不要になった extend/popcnt だけが
/// 削除される。lane store も常に残る。
test "simd s3b simplify: unused lane load and splat load survive dce" {
  let f = t_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      t_op(0, @ssa.Un(@ssa.I64ExtendI32U, t_v(0), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I64Popcnt, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
      t_op(
        3,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          m7p_memarg(0, 24),
          5,
          t_v(0),
          t_v(1),
          t_v(5),
        ),
      ),
      t_op(
        4,
        @ssa.Load(@ssa.V128Load64Splat, m7p_memarg(3, 32), t_v(0), t_v(6)),
      ),
      t_op(
        5,
        @ssa.StoreLane(
          @ssa.V128Store8Lane,
          m7p_memarg(0, 40),
          7,
          t_v(0),
          t_v(1),
        ),
      ),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  // R01 単独: 書き換えた i32.popcnt（pos 2）+ lane load + splat load + lane store。
  let r01_only = simplify(f, t_only("r01"))
  assert_eq(t_applied(r01_only, "r01"), 1)
  let ops = r01_only.func.body.ops
  assert_eq(ops.length(), 4)
  assert_eq(t_positions(r01_only.func), [2, 3, 4, 5])
  match ops[0].kind {
    @ssa.Un(op, v, out) => {
      assert_eq(op, @ssa.I32Popcnt)
      assert_eq(v.index, 0)
      assert_eq(out.index, 4)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected rewritten i32.popcnt")
  }
  match ops[1].kind {
    @ssa.LoadLane(kind, ma, lane, addr, vec, out) => {
      assert_eq(kind, @ssa.V128Load8Lane)
      assert_eq(ma, m7p_memarg(0, 24))
      assert_eq(lane, 5)
      assert_eq(addr.index, 0)
      assert_eq(vec.index, 1)
      assert_eq(out.index, 5)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected load8_lane to survive DCE")
  }
  match ops[2].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.V128Load64Splat)
      assert_eq(ma, m7p_memarg(3, 32))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 6)
    }
    _ =>
      abort("simd-s3b-simplify-lane-dce: expected load64_splat to survive DCE")
  }
  match ops[3].kind {
    @ssa.StoreLane(kind, ma, lane, addr, vec) => {
      assert_eq(kind, @ssa.V128Store8Lane)
      assert_eq(ma, m7p_memarg(0, 40))
      assert_eq(lane, 7)
      assert_eq(addr.index, 0)
      assert_eq(vec.index, 1)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected store8_lane to survive")
  }
  assert_eq(t_error_codes(r01_only.func), "")
  // 全パス ON: 独立 DCE が未使用の i32.popcnt も削除し、load/store 3 op が残る。
  let result = simplify(f, PassConfig::all())
  assert_eq(t_applied(result, "r01"), 1)
  assert_eq(t_applied(result, "dce"), 1)
  let all_ops = result.func.body.ops
  assert_eq(all_ops.length(), 3)
  assert_eq(t_positions(result.func), [3, 4, 5])
  match all_ops[0].kind {
    @ssa.LoadLane(kind, ma, lane, addr, vec, out) => {
      assert_eq(kind, @ssa.V128Load8Lane)
      assert_eq(ma, m7p_memarg(0, 24))
      assert_eq(lane, 5)
      assert_eq(addr.index, 0)
      assert_eq(vec.index, 1)
      assert_eq(out.index, 5)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected load8_lane to survive")
  }
  match all_ops[1].kind {
    @ssa.Load(kind, ma, addr, out) => {
      assert_eq(kind, @ssa.V128Load64Splat)
      assert_eq(ma, m7p_memarg(3, 32))
      assert_eq(addr.index, 0)
      assert_eq(out.index, 6)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected load64_splat to survive")
  }
  match all_ops[2].kind {
    @ssa.StoreLane(kind, ma, lane, addr, vec) => {
      assert_eq(kind, @ssa.V128Store8Lane)
      assert_eq(ma, m7p_memarg(0, 40))
      assert_eq(lane, 7)
      assert_eq(addr.index, 0)
      assert_eq(vec.index, 1)
    }
    _ => abort("simd-s3b-simplify-lane-dce: expected store8_lane to survive")
  }
  assert_eq(t_error_codes(result.func), "")
}
