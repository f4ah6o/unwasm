///|
/// Phase 19 (B): i64 demanded-bits の lower 統合テスト。
/// OFF 恒等・ON の生成コード差分・統計・trap 保持・複数 use・シフト境界を固定する。

///|
fn demand_i64_opts(on : Bool) -> LowerMemOpts {
  { ..LowerMemOpts::none(), enable_demand_i64: on, }
}

///|
test "demand-i64 lower: OFF is identical to none and reports zero" {
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let base = p10_lower(f, LowerMemOpts::none())
  let off = p10_lower(f, demand_i64_opts(false))
  assert_eq(off, base)
  assert_eq(p10_lower_stats(f, demand_i64_opts(false)).demand_i64_applied, 0)
  // ON: i64.add が Int の加算になり、wrap が消える。
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("let v_2 = p_0.to_int() + p_1.to_int()"))
  assert_false(on.contains("p_0 + p_1"))
  assert_false(on.contains("L"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 2)
}

///|
test "demand-i64 lower: mul/add chain emits Int ops and no L literal" {
  // ((a * b) + c) ^ (a - b) を wrap。
  let f = p10_func(
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I64,
      @ssa.I32,
    ],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Mul, p10_v(0), p10_v(1), p10_v(3))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(3), p10_v(2), p10_v(4))),
      p10_op(2, @ssa.Bin(@ssa.I64Sub, p10_v(0), p10_v(1), p10_v(5))),
      p10_op(3, @ssa.Bin(@ssa.I64Xor, p10_v(4), p10_v(5), p10_v(6))),
      p10_op(4, @ssa.Un(@ssa.I32WrapI64, p10_v(6), p10_v(7))),
    ],
    @ssa.Yield([p10_v(7)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("p_0.to_int() * p_1.to_int()"))
  assert_true(on.contains("+ p_2.to_int()"))
  assert_true(on.contains("^"))
  assert_false(on.contains("L"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 5)
}

///|
test "demand-i64 lower: constant chain has no BigInt literal and uses Int constants" {
  let f = p10_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Const(@ssa.I64(0x100000001L), p10_v(1))),
      p10_op(1, @ssa.Bin(@ssa.I64Mul, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Const(@ssa.I64(-1L), p10_v(3))),
      p10_op(3, @ssa.Bin(@ssa.I64Add, p10_v(2), p10_v(3), p10_v(4))),
      p10_op(4, @ssa.Un(@ssa.I32WrapI64, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("let v_1 = 1"))
  assert_true(on.contains("p_0.to_int() * v_1"))
  assert_true(on.contains("let v_3 = -1"))
  assert_true(on.contains("v_2 + v_3"))
  assert_false(on.contains("L"))
  assert_false(on.contains("4294967297"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 5)
}

///|
test "demand-i64 lower: constant shl embeds Int shift count and elides the i64 const" {
  for c in [0L, 1L, 3L, 31L, 32L, 40L, 63L, 64L, -1L] {
    let f = p10_func(
      [@ssa.I64],
      [@ssa.I32],
      [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
      [
        p10_op(0, @ssa.Const(@ssa.I64(c), p10_v(1))),
        p10_op(1, @ssa.Bin(@ssa.I64Shl, p10_v(0), p10_v(1), p10_v(2))),
        p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      ],
      @ssa.Yield([p10_v(3)]),
    )
    let on = p10_lower(f, demand_i64_opts(true))
    assert_false(on.contains("L"))
    let s = c.to_int() & 63
    if s == 0 {
      assert_true(on.contains("let v_2 = p_0.to_int()"))
      assert_false(on.contains("@rt.i32_shl"))
    } else if s < 32 {
      assert_true(on.contains("@rt.i32_shl(p_0.to_int(), \{s})"))
    } else {
      assert_true(on.contains("p_0.to_int() & 0"))
    }
    assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 2)
  }
}

///|
test "demand-i64 lower: multi-use shared Int value is emitted once" {
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(4))),
      p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(3), p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  // let v_2 = p_0.to_int() + p_1.to_int(); を 1 回だけ出し、wrap 2 個は参照。
  assert_true(on.contains("let v_2 = p_0.to_int() + p_1.to_int()"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 3)
  let count = fn(hay : String, needle : String) -> Int32 {
    let mut n = 0
    let mut i = 0
    while i + needle.length() <= hay.length() {
      if hay[i:i + needle.length()] == needle {
        n = n + 1
      }
      i = i + 1
    }
    n
  }
  assert_eq(count(on, "let v_2 ="), 1)
}

///|
test "demand-i64 lower: upper-bit uses keep the i64 computation and trap ops stay" {
  // wrap と比較の両方で使う加算は i64 のまま。
  let cmp = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Cmp(@ssa.I64LtS, p10_v(2), p10_v(0), p10_v(4))),
      p10_op(3, @ssa.Bin(@ssa.I32Add, p10_v(3), p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on = p10_lower(cmp, demand_i64_opts(true))
  assert_true(on.contains("p_0 + p_1"))
  assert_true(on.contains("to_int()"))
  assert_eq(p10_lower_stats(cmp, demand_i64_opts(true)).demand_i64_applied, 0)
  // 狭められる加算の入力に除算があっても、除算の文と trap は残る。
  let div = p10_func(
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64DivS, p10_v(0), p10_v(1), p10_v(3))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(3), p10_v(2), p10_v(4))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(4), p10_v(5))),
    ],
    @ssa.Yield([p10_v(5)]),
  )
  let on2 = p10_lower(div, demand_i64_opts(true))
  assert_true(on2.contains("@rt.i64_div_s"))
  assert_true(on2.contains("v_3.to_int() + p_2.to_int()"))
  assert_eq(p10_lower_stats(div, demand_i64_opts(true)).demand_i64_applied, 2)
  // 除算結果が未使用でも trap を残す。
  let div_drop = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Bin(@ssa.I64DivS, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Const(@ssa.I32(7), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let on3 = p10_lower(div_drop, demand_i64_opts(true))
  assert_true(on3.contains("@rt.i64_div_s"))
}

///|
test "demand-i64 lower: partial load narrows to same-width i32 load; 64bit load stays" {
  let f = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Load(@ssa.I64Load32U, p10_ma(2, 0), p10_v(0), p10_v(1))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(1), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("rt.mem.load_i32("))
  assert_false(on.contains("load_i64"))
  assert_false(on.contains("L"))
  // 64bit load は trap 幅が 8B なので i32 load へ写さない。
  let g = p10_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Load(@ssa.I64Load, p10_ma(3, 0), p10_v(0), p10_v(1))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(1), p10_v(1), p10_v(2))),
      p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
    ],
    @ssa.Yield([p10_v(3)]),
  )
  let on2 = p10_lower(g, demand_i64_opts(true))
  assert_true(on2.contains("rt.mem.load_i64("))
  assert_eq(p10_lower_stats(g, demand_i64_opts(true)).demand_i64_applied, 2)
}

///|
test "demand-i64 lower: partial store32/16/8 lowers narrowed value directly to i32 store without BigInt round-trip" {
  for sk in [@ssa.I64Store32, @ssa.I64Store16, @ssa.I64Store8] {
    let f = p10_func(
      [@ssa.I32, @ssa.I64],
      [@ssa.I32],
      [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I32],
      [
        p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(1), p10_v(1), p10_v(2))),
        p10_op(1, @ssa.Store(sk, p10_ma(0, 0), p10_v(0), p10_v(2))),
        p10_op(2, @ssa.Un(@ssa.I32WrapI64, p10_v(2), p10_v(3))),
      ],
      @ssa.Yield([p10_v(3)]),
    )
    let on = p10_lower(f, demand_i64_opts(true))
    assert_false(on.contains("to_int64()"))
    assert_false(on.contains("L"))
    assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 2)
  }
}

///|
test "demand-i64 lower: i64.and with 32-bit zero-upper mask narrows input even under full 64-bit output demand" {
  // (p_0 + p_1) & 0xFFFFFFFFL returned as full i64:
  // upper 32 bits of (p_0 + p_1) are masked to 0, so the add narrows to Int.
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Const(@ssa.I64(0xFFFF_FFFFL), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64And, p10_v(2), p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("let v_2 = p_0.to_int() + p_1.to_int()"))
  assert_true(on.contains("v_2.to_int64() & v_3"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 1)
  // Negative soundness test: mask with upper bit set (0x1_0000_0000L) must NOT narrow.
  let f_hi = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Const(@ssa.I64(0x1_0000_0000L), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64And, p10_v(2), p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let on_hi = p10_lower(f_hi, demand_i64_opts(true))
  assert_true(on_hi.contains("let v_2 = p_0 + p_1"))
  assert_eq(p10_lower_stats(f_hi, demand_i64_opts(true)).demand_i64_applied, 0)
}

///|
test "demand-i64 lower: i64.or with all-ones-upper mask narrows input even under full 64-bit output demand" {
  // (p_0 + p_1) | -256L (upper 32 bits are 0xFFFFFFFF): add narrows to Int.
  let f = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Const(@ssa.I64(-256L), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64Or, p10_v(2), p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("let v_2 = p_0.to_int() + p_1.to_int()"))
  assert_true(on.contains("v_2.to_int64() | v_3"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 1)
  // Negative soundness test: mask with non-all-ones upper bits must NOT narrow.
  let f_hi = p10_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Bin(@ssa.I64Add, p10_v(0), p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Const(@ssa.I64(0x7FFF_FFFF_0000_0000L), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64Or, p10_v(2), p10_v(3), p10_v(4))),
    ],
    @ssa.Yield([p10_v(4)]),
  )
  let on_hi = p10_lower(f_hi, demand_i64_opts(true))
  assert_true(on_hi.contains("let v_2 = p_0 + p_1"))
  assert_eq(p10_lower_stats(f_hi, demand_i64_opts(true)).demand_i64_applied, 0)
}

///|
test "demand-i64 lower: narrowed select evaluates both operands as Int" {
  let f = p10_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64, @ssa.I32],
    [
      p10_op(0, @ssa.Un(@ssa.I64ExtendI32U, p10_v(1), p10_v(2))),
      p10_op(1, @ssa.Bin(@ssa.I64Add, p10_v(2), p10_v(2), p10_v(3))),
      p10_op(2, @ssa.Bin(@ssa.I64Mul, p10_v(2), p10_v(2), p10_v(4))),
      p10_op(3, @ssa.Select(p10_v(0), p10_v(3), p10_v(4), p10_v(5))),
      p10_op(4, @ssa.Un(@ssa.I32WrapI64, p10_v(5), p10_v(6))),
    ],
    @ssa.Yield([p10_v(6)]),
  )
  let on = p10_lower(f, demand_i64_opts(true))
  assert_true(on.contains("if "))
  assert_true(on.contains(" else "))
  assert_false(on.contains("L"))
  assert_eq(p10_lower_stats(f, demand_i64_opts(true)).demand_i64_applied, 5)
}

///|
test "demand-i64 lower: two-constant I64And/I64Or keeps one constant full i64" {
  // Regression for P0-01: relaxing both constants simultaneously would narrow
  // both to Int and sign-extend bit 31 when widened back to Int64.
  let f_and = p10_func(
    [],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Const(@ssa.I64(0x0000_0000_8000_0000L), p10_v(0))),
      p10_op(1, @ssa.Const(@ssa.I64(0x0000_0000_8000_0000L), p10_v(1))),
      p10_op(2, @ssa.Bin(@ssa.I64And, p10_v(0), p10_v(1), p10_v(2))),
    ],
    @ssa.Yield([p10_v(2)]),
  )
  let on_and = p10_lower(f_and, demand_i64_opts(true))
  // v_1 must remain Int64 (0x80000000L = 2147483648L) so upper 32 bits are 0.
  assert_true(on_and.contains("2147483648L"))
  assert_true(on_and.contains("v_0.to_int64() & v_1"))
  let f_or = p10_func(
    [],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64],
    [
      p10_op(0, @ssa.Const(@ssa.I64(0xFFFF_FFFF_0000_0000L), p10_v(0))),
      p10_op(1, @ssa.Const(@ssa.I64(0xFFFF_FFFF_0000_0000L), p10_v(1))),
      p10_op(2, @ssa.Bin(@ssa.I64Or, p10_v(0), p10_v(1), p10_v(2))),
    ],
    @ssa.Yield([p10_v(2)]),
  )
  let on_or = p10_lower(f_or, demand_i64_opts(true))
  // v_1 must remain Int64 (-4294967296L) so upper 32 bits are 0xFFFF_FFFF.
  assert_true(on_or.contains("-4294967296L"))
  assert_true(on_or.contains("v_0.to_int64() | v_1"))
}
