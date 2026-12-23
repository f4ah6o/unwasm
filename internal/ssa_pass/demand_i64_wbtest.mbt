///|
/// Phase 19 (B): i64 demanded-bits 計画 `plan_demand_i64` の whitebox テスト。
/// 適用件数・拒否理由・OFF 恒等・複数 use・制御合流・ループ・シフト境界・
/// 上位ビット観測（store / 比較 / 右シフト / 除算 / 剰余）を固定する。

///|
fn demand_i64_rej(plan : DemandI64Plan, key : String) -> Int32 {
  let mut n = 0
  for entry in plan.rejected {
    if entry.0 == key {
      n = n + entry.1
    }
  }
  n
}

///|
fn demand_i64_ma(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
test "demand-i64: add under wrap narrows the add and the wrap; params stay leaves" {
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let plan = plan_demand_i64(f, true)
  assert_eq(plan.applied, 2)
  assert_eq(plan.rejected.length(), 0)
  assert_true(plan.narrows_i64(t_v(2)))
  assert_true(plan.narrows_wrap(t_v(3)))
  assert_false(plan.narrows_i64(t_v(0)))
  assert_false(plan.narrows_i64(t_v(1)))
  assert_false(plan.narrows_wrap(t_v(0)))
  // OFF は空計画（lower の生成コード不変）。
  let off = plan_demand_i64(f, false)
  assert_eq(off.applied, 0)
  assert_eq(off.rejected.length(), 0)
  assert_false(off.narrows_i64(t_v(2)))
  assert_false(off.narrows_wrap(t_v(3)))
  assert_false(off.elides_i64(t_v(2)))
}

///|
test "demand-i64: all binary ops and constants in the narrow cone" {
  // f(a,b) = wrap((a + 5) * (b - 3) ^ (a & b) | (a | -1))
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I64, // v0 a
      @ssa.I64, // v1 b
      @ssa.I64, // v2 const 5
      @ssa.I64, // v3 a + 5
      @ssa.I64, // v4 const 3
      @ssa.I64, // v5 b - 3
      @ssa.I64, // v6 v3 * v5
      @ssa.I64, // v7 a & b
      @ssa.I64, // v8 v6 ^ v7
      @ssa.I64, // v9 const -1
      @ssa.I64, // v10 a | -1
      @ssa.I64, // v11 v8 | v10
      @ssa.I32, // v12 wrap
    ],
    [
      t_op(0, @ssa.Const(@ssa.I64(5L), t_v(2))),
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(2), t_v(3))),
      t_op(2, @ssa.Const(@ssa.I64(3L), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I64Sub, t_v(1), t_v(4), t_v(5))),
      t_op(4, @ssa.Bin(@ssa.I64Mul, t_v(3), t_v(5), t_v(6))),
      t_op(5, @ssa.Bin(@ssa.I64And, t_v(0), t_v(1), t_v(7))),
      t_op(6, @ssa.Bin(@ssa.I64Xor, t_v(6), t_v(7), t_v(8))),
      t_op(7, @ssa.Const(@ssa.I64(-1L), t_v(9))),
      t_op(8, @ssa.Bin(@ssa.I64Or, t_v(0), t_v(9), t_v(10))),
      t_op(9, @ssa.Bin(@ssa.I64Or, t_v(8), t_v(10), t_v(11))),
      t_op(10, @ssa.Un(@ssa.I32WrapI64, t_v(11), t_v(12))),
    ],
    @ssa.Yield([t_v(12)]),
  )
  assert_eq(t_error_codes(f), "")
  let plan = plan_demand_i64(f, true)
  for i = 2; i <= 11; i = i + 1 {
    assert_true(plan.narrows_i64(t_v(i)))
  }
  assert_true(plan.narrows_wrap(t_v(12)))
  assert_false(plan.narrows_i64(t_v(0)))
  assert_false(plan.narrows_i64(t_v(1)))
  // 狭めた i64 定義 10 個 + wrap 1 個。
  assert_eq(plan.applied, 11)
  assert_eq(plan.rejected.length(), 0)
  // シフト量ではない定数は elide しない。
  assert_false(plan.elides_i64(t_v(2)))
  assert_false(plan.elides_i64(t_v(9)))
}

///|
test "demand-i64: zero and sign-boundary constants narrow to their low 32 bits" {
  let consts = [
    (0L, 0),
    (-1L, -1),
    (0x7FFFFFFFL, 0x7FFFFFFF),
    (0x80000000L, -0x80000000),
    (0xFFFFFFFFL, -1),
    (0x100000000L, 0),
    (-0x80000000L, -0x80000000),
    (0x7FFFFFFFFFFFFFFFL, -1),
    (-0x8000000000000000L, 0),
  ]
  for entry in consts {
    let c = entry.0
    let _ = entry.1
    let f = t_func(
      [],
      [@ssa.I32],
      [@ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Const(@ssa.I64(c), t_v(0))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1))),
      ],
      @ssa.Yield([t_v(1)]),
    )
    assert_eq(t_error_codes(f), "")
    let plan = plan_demand_i64(f, true)
    assert_true(plan.narrows_i64(t_v(0)))
    assert_true(plan.narrows_wrap(t_v(1)))
    assert_eq(plan.applied, 2)
  }
}

///|
test "demand-i64: multiple wraps and mixed narrow uses share one Int definition" {
  // v2 = a + b; v3 = wrap(v2); v4 = wrap(v2); v5 = v3 * v4
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I32Mul, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let plan = plan_demand_i64(f, true)
  assert_true(plan.narrows_i64(t_v(2)))
  assert_true(plan.narrows_wrap(t_v(3)))
  assert_true(plan.narrows_wrap(t_v(4)))
  assert_eq(plan.applied, 3)
  assert_eq(plan.rejected.length(), 0)
  // 狭めた値が別の狭めた演算の入力でもある: v2 = v2 + v2 の形。
  let g = t_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Mul, t_v(0), t_v(0), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(1), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(g), "")
  let p2 = plan_demand_i64(g, true)
  assert_true(p2.narrows_i64(t_v(1)))
  assert_true(p2.narrows_i64(t_v(2)))
  assert_true(p2.narrows_wrap(t_v(3)))
  assert_eq(p2.applied, 3)
}

///|
test "demand-i64: upper-bit observations force full demand" {
  // wrap(v2) と i64 比較の両方で v2 を使う。
  let cmp = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Cmp(@ssa.I64LtS, t_v(2), t_v(0), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(cmp), "")
  let p1 = plan_demand_i64(cmp, true)
  assert_eq(p1.applied, 0)
  assert_false(p1.narrows_i64(t_v(2)))
  assert_false(p1.narrows_wrap(t_v(3)))
  assert_eq(demand_i64_rej(p1, "demand-i64:upper-demanded"), 1)

  // wrap と i64.store の両方で使う（full-width store）。
  let store = t_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I32, // v0 addr
      @ssa.I64, // v1 a
      @ssa.I64, // v2 b
      @ssa.I64, // v3 add
      @ssa.I32, // v4 wrap
    ],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
      t_op(2, @ssa.Store(@ssa.I64Store, demand_i64_ma(3, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(store), "")
  let p2 = plan_demand_i64(store, true)
  assert_eq(p2.applied, 0)
  assert_false(p2.narrows_i64(t_v(3)))
  assert_eq(demand_i64_rej(p2, "demand-i64:upper-demanded"), 1)

  // 関数結果として i64 を返す（yield 引数）。
  let ret = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64, @ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(2), t_v(3)]),
  )
  assert_eq(t_error_codes(ret), "")
  let p3 = plan_demand_i64(ret, true)
  assert_eq(p3.applied, 0)
  assert_false(p3.narrows_i64(t_v(2)))
  assert_eq(demand_i64_rej(p3, "demand-i64:upper-demanded"), 1)

  // i64.eqz / i64.clz などの単項も full を要求する。
  let eqz = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I64Eqz, t_v(2), t_v(4))),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(eqz), "")
  let p4 = plan_demand_i64(eqz, true)
  assert_eq(p4.applied, 0)
  assert_eq(demand_i64_rej(p4, "demand-i64:upper-demanded"), 1)
}

///|
test "demand-i64: right shifts, div/rem, loads and calls are not narrowed" {
  let binops : Array[@ssa.BinOp] = [
    @ssa.I64ShrS,
    @ssa.I64ShrU,
    @ssa.I64DivS,
    @ssa.I64DivU,
    @ssa.I64RemS,
    @ssa.I64RemU,
    @ssa.I64Rotl,
    @ssa.I64Rotr,
  ]
  for op in binops {
    let f = t_func(
      [@ssa.I64, @ssa.I64],
      [@ssa.I32],
      [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Bin(op, t_v(0), t_v(1), t_v(2))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      ],
      @ssa.Yield([t_v(3)]),
    )
    assert_eq(t_error_codes(f), "")
    let plan = plan_demand_i64(f, true)
    assert_eq(plan.applied, 0)
    assert_false(plan.narrows_i64(t_v(2)))
    assert_false(plan.narrows_wrap(t_v(3)))
    assert_eq(demand_i64_rej(plan, "demand-i64:unsupported"), 1)
  }
  // 非定数シフトは狭めない。
  let dynf = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(dynf), "")
  let pd = plan_demand_i64(dynf, true)
  assert_eq(pd.applied, 0)
  assert_eq(demand_i64_rej(pd, "demand-i64:unsupported"), 1)
  // i64.load は葉（定義 op はあるが narrowable でない）。
  let load = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.I64Load, demand_i64_ma(3, 0), t_v(0), t_v(1))),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(load), "")
  let pl = plan_demand_i64(load, true)
  assert_eq(pl.applied, 0)
  assert_eq(demand_i64_rej(pl, "demand-i64:unsupported"), 1)
  // i32 引数を直接 wrap するのは葉（パラメータ）。
  let leaf = t_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I32],
    [t_op(0, @ssa.Un(@ssa.I32WrapI64, t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  assert_eq(t_error_codes(leaf), "")
  let pleaf = plan_demand_i64(leaf, true)
  assert_eq(pleaf.applied, 0)
  assert_eq(demand_i64_rej(pleaf, "demand-i64:leaf"), 1)
}

///|
test "demand-i64: i64.extend_i32_s/u narrows; a second full use rejects it" {
  for op in [@ssa.I64ExtendI32S, @ssa.I64ExtendI32U] {
    let f = t_func(
      [@ssa.I32],
      [@ssa.I32],
      [@ssa.I32, @ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Un(op, t_v(0), t_v(1))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(2)]),
    )
    assert_eq(t_error_codes(f), "")
    let plan = plan_demand_i64(f, true)
    assert_true(plan.narrows_i64(t_v(1)))
    assert_true(plan.narrows_wrap(t_v(2)))
    assert_eq(plan.applied, 2)
    assert_eq(plan.rejected.length(), 0)
    // store にも使うと extend は full のまま。
    let store = t_func(
      [@ssa.I32, @ssa.I32],
      [@ssa.I32],
      [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
      [
        t_op(0, @ssa.Un(op, t_v(0), t_v(2))),
        t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
        t_op(2, @ssa.Store(@ssa.I64Store, demand_i64_ma(3, 0), t_v(1), t_v(2))),
      ],
      @ssa.Yield([t_v(3)]),
    )
    assert_eq(t_error_codes(store), "")
    let ps = plan_demand_i64(store, true)
    assert_eq(ps.applied, 0)
    assert_eq(demand_i64_rej(ps, "demand-i64:upper-demanded"), 1)
  }
}

///|
test "demand-i64: constant shl narrows for every shift-count range" {
  // s = 0, 1, 31, 32, 40, 63, 64, -1（wasm の mod 64）。
  let shifts = [0L, 1L, 31L, 32L, 40L, 63L, 64L, -1L]
  for c in shifts {
    let f = t_func(
      [@ssa.I64, @ssa.I64],
      [@ssa.I32],
      [
        @ssa.I64, // v0 a
        @ssa.I64, // v1 b
        @ssa.I64, // v2 const shift
        @ssa.I64, // v3 a + b
        @ssa.I64, // v4 v3 << c
        @ssa.I32, // v5 wrap
      ],
      [
        t_op(0, @ssa.Const(@ssa.I64(c), t_v(2))),
        t_op(1, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(3))),
        t_op(2, @ssa.Bin(@ssa.I64Shl, t_v(3), t_v(2), t_v(4))),
        t_op(3, @ssa.Un(@ssa.I32WrapI64, t_v(4), t_v(5))),
      ],
      @ssa.Yield([t_v(5)]),
    )
    assert_eq(t_error_codes(f), "")
    let plan = plan_demand_i64(f, true)
    assert_true(plan.narrows_i64(t_v(3)))
    assert_true(plan.narrows_i64(t_v(4)))
    assert_true(plan.narrows_wrap(t_v(5)))
    // シフト量の定数は狭めないが、let は省略できる。
    assert_false(plan.narrows_i64(t_v(2)))
    assert_true(plan.elides_i64(t_v(2)))
    assert_eq(plan.applied, 3)
    assert_eq(plan.rejected.length(), 0)
  }
  // シフト量の定数が他でも使われるなら elide しない。
  let shared_shift = t_func(
    [@ssa.I64],
    [@ssa.I32, @ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I64(3L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3), t_v(1)]),
  )
  assert_eq(t_error_codes(shared_shift), "")
  let p2 = plan_demand_i64(shared_shift, true)
  assert_true(p2.narrows_i64(t_v(2)))
  assert_false(p2.narrows_i64(t_v(1)))
  assert_false(p2.elides_i64(t_v(1)))
  // shl の上位ビットも観測されるなら shl 自体を狭めない。
  let upper = t_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Const(@ssa.I64(3L), t_v(1))),
      t_op(1, @ssa.Bin(@ssa.I64Shl, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
      t_op(3, @ssa.Cmp(@ssa.I64LtU, t_v(2), t_v(0), t_v(4))),
      t_op(4, @ssa.Bin(@ssa.I32Add, t_v(3), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(upper), "")
  let p3 = plan_demand_i64(upper, true)
  assert_eq(p3.applied, 0)
  assert_false(p3.narrows_i64(t_v(2)))
  assert_false(p3.elides_i64(t_v(1)))
  assert_eq(demand_i64_rej(p3, "demand-i64:upper-demanded"), 1)
}

///|
test "demand-i64: select, local.set and global.set are full uses" {
  // select は両辺を評価するので full。
  let sel = t_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(1), t_v(2), t_v(3))),
      t_op(1, @ssa.Select(t_v(0), t_v(3), t_v(1), t_v(4))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(sel), "")
  let p1 = plan_demand_i64(sel, true)
  assert_eq(p1.applied, 0)
  assert_false(p1.narrows_i64(t_v(3)))
  assert_false(p1.narrows_wrap(t_v(5)))
  // wrap の入力は Select の出力（狭小化対象外）なので unsupported。
  assert_eq(demand_i64_rej(p1, "demand-i64:unsupported"), 1)

  // local.set は状態へ full で渡す。
  let loc = t_func_mut(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64],
    [2],
    [(2, t_v(4))],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I64],
    [
      t_op(-1, @ssa.Const(@ssa.I64(0L), t_v(4))),
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.LocalSet(2, t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(loc), "")
  let p2 = plan_demand_i64(loc, true)
  assert_eq(p2.applied, 0)
  assert_eq(demand_i64_rej(p2, "demand-i64:upper-demanded"), 1)

  // global.set は full。
  let glob = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.GlobalSet(0, @ssa.I64, t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(glob), "")
  let p3 = plan_demand_i64(glob, true)
  assert_eq(p3.applied, 0)
  assert_eq(demand_i64_rej(p3, "demand-i64:upper-demanded"), 1)
}

///|
test "demand-i64: narrowing is local inside if arms; branch results stay full" {
  // then/else の中で wrap するなら、各腕の加算は狭められる。
  let then_ok = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(1), t_v(2), t_v(3))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let else_ok = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [
      t_op(3, @ssa.Bin(@ssa.I64Sub, t_v(1), t_v(2), t_v(5))),
      t_op(4, @ssa.Un(@ssa.I32WrapI64, t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  let ok = t_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I32, // v0 cond
      @ssa.I64, // v1 a
      @ssa.I64, // v2 b
      @ssa.I64, // v3 then add
      @ssa.I32, // v4 then wrap
      @ssa.I64, // v5 else sub
      @ssa.I32, // v6 else wrap
      @ssa.I32, // v7 if result
    ],
    [t_op(0, @ssa.If(t_v(0), [], then_ok, else_ok, [t_v(7)]))],
    @ssa.Yield([t_v(7)]),
  )
  assert_eq(t_error_codes(ok), "")
  let p1 = plan_demand_i64(ok, true)
  assert_true(p1.narrows_i64(t_v(3)))
  assert_true(p1.narrows_i64(t_v(5)))
  assert_true(p1.narrows_wrap(t_v(4)))
  assert_true(p1.narrows_wrap(t_v(6)))
  assert_eq(p1.applied, 4)
  assert_eq(p1.rejected.length(), 0)

  // 腕の結果を i64 のまま If の外へ出し、外で wrap する形は合流で full。
  let then_out = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I64],
    0,
    1,
    [t_op(1, @ssa.Bin(@ssa.I64Add, t_v(1), t_v(2), t_v(3)))],
    @ssa.Yield([t_v(3)]),
  )
  let else_out = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I64],
    0,
    1,
    [t_op(2, @ssa.Bin(@ssa.I64Sub, t_v(1), t_v(2), t_v(4)))],
    @ssa.Yield([t_v(4)]),
  )
  let merge = t_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I32, // v0 cond
      @ssa.I64, // v1 a
      @ssa.I64, // v2 b
      @ssa.I64, // v3 then add
      @ssa.I64, // v4 else sub
      @ssa.I64, // v5 if result
      @ssa.I32, // v6 wrap
    ],
    [
      t_op(0, @ssa.If(t_v(0), [], then_out, else_out, [t_v(5)])),
      t_op(1, @ssa.Un(@ssa.I32WrapI64, t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(merge), "")
  let p2 = plan_demand_i64(merge, true)
  assert_eq(p2.applied, 0)
  assert_false(p2.narrows_i64(t_v(3)))
  assert_false(p2.narrows_i64(t_v(4)))
  assert_false(p2.narrows_wrap(t_v(6)))
  // If の出力は葉。腕の加減算は終端 Yield の full 需要で狭められない。
  assert_eq(demand_i64_rej(p2, "demand-i64:leaf"), 1)
}

///|
test "demand-i64: loop-carried i64 stays full; pure chains inside loop narrow" {
  // ループ内で完結する add -> wrap は狭められる。
  let inner_ok = t_region(
    Some(t_l(0)),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let ok = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Loop([], inner_ok, [t_v(4)]))],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(ok), "")
  let p1 = plan_demand_i64(ok, true)
  assert_true(p1.narrows_i64(t_v(2)))
  assert_true(p1.narrows_wrap(t_v(3)))
  assert_eq(p1.applied, 2)
  assert_eq(p1.rejected.length(), 0)

  // i64 をループ運搬する（param i64, BrIf で next を渡す）なら full のまま。
  let inner_carried2 = t_region(
    Some(t_l(0)),
    [@ssa.I64],
    [t_v(3)],
    [@ssa.I32],
    1,
    1,
    [
      t_op(1, @ssa.Bin(@ssa.I64Add, t_v(3), t_v(2), t_v(4))),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(4), t_v(5))),
      t_op(3, @ssa.BrIf(t_v(0), @ssa.Label(t_l(0)), [t_v(4)])),
    ],
    @ssa.Yield([t_v(5)]),
  )
  let loop_f = t_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I32, // v0 cond
      @ssa.I64, // v1 a
      @ssa.I64, // v2 b
      @ssa.I64, // v3 loop param
      @ssa.I64, // v4 next
      @ssa.I32, // v5 wrap
      @ssa.I32, // v6 loop result
    ],
    [t_op(0, @ssa.Loop([t_v(1)], inner_carried2, [t_v(6)]))],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(loop_f), "")
  let p2 = plan_demand_i64(loop_f, true)
  assert_eq(p2.applied, 0)
  assert_false(p2.narrows_i64(t_v(4)))
  assert_false(p2.narrows_wrap(t_v(5)))
  // wrap の入力 v4 は加算の結果。BrIf の引数として full を要求される。
  assert_eq(demand_i64_rej(p2, "demand-i64:upper-demanded"), 1)
}

///|
test "demand-i64: call arguments are full uses; call results stay leaves" {
  // v2 = a + b を call の引数に渡し、その結果 v3 を wrap する。
  let f = t_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Bin(@ssa.I64Add, t_v(0), t_v(1), t_v(2))),
      t_op(1, @ssa.Call(5, 1, 2, [@ssa.I64], [@ssa.I64], [t_v(2)], [t_v(3)])),
      t_op(2, @ssa.Un(@ssa.I32WrapI64, t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let plan = plan_demand_i64(f, true)
  assert_eq(plan.applied, 0)
  assert_false(plan.narrows_i64(t_v(2)))
  assert_false(plan.narrows_wrap(t_v(4)))
  // wrap の入力は call の結果（狭小化対象外）なので unsupported。
  assert_eq(demand_i64_rej(plan, "demand-i64:unsupported"), 1)
}
