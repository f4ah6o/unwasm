///|
/// Phase 19 D: #98 alias-mem の反例を BASE の保守的解析が変換しないことを固定する
/// 回帰テスト。i32 の wrap と memarg.offset の非 wrap 加算を混同しないこと、
/// store→load 転送・load→load 転送・上書き削除のいずれでも trap と trap 時メモリ状態を
/// 保存することを IR レベルで検査する。E2E の実測は tools/phase19_alias を参照。

///|
test "phase19 alias counterexample: load(p) then load((p-1)+offset1) is never forwarded" {
  // (module (memory 1) (func (export "f") (param $p i32) (result i32)
  //   local.get $p i32.load
  //   local.get $p i32.const -1 i32.add i32.load offset=1
  //   i32.add))
  // p=0 では 2 回目の実効アドレスが 2^32 となり trap する。#98 は memarg.offset を
  // mod 2^32 で畳み込み、2 回目の load を最初の load へ転送して trap を消した。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(1, -1, 2),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(2), t_v(3))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 1), t_v(3), t_v(4))),
      t_op(4, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(4), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let cfg = { ..t_only("load-fwd"), has_memory: true, mem_min_pages: 1, }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4])
  // 全 15 規則を有効にしても 2 回目の load と trap は残る。
  let all = {
    ..PassConfig::all(),
    verify_each_pass: false,
    has_memory: true,
    mem_min_pages: 1,
  }
  let ra = simplify(f, all)
  assert_eq(t_dump(ra.func), t_dump(f))
  assert_eq(t_error_codes(ra.func), "")
}

///|
test "phase19 alias counterexample: store(p) then load((p-1)+offset1) is not forwarded" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 42, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(2, -1, 2),
      t_op(3, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(2), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 1), t_v(3), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let cfg = { ..t_only("load-fwd"), has_memory: true, mem_min_pages: 1, }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  let all = {
    ..PassConfig::all(),
    verify_each_pass: false,
    has_memory: true,
    mem_min_pages: 1,
  }
  let ra = simplify(f, all)
  assert_eq(t_dump(ra.func), t_dump(f))
  assert_eq(t_error_codes(ra.func), "")
}

///|
test "phase19 alias counterexample: trapping overwrite keeps prior store for trap-time memory" {
  // load(p); drop; store(p, 0x11223344); store((p-1)+offset1, 0x55667788); return 0
  // p=0 では 2 回目の store が trap するが、その時点で最初の store の書き込みが
  // メモリに残る。BASE は最初の store を削除しない。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32, // v0 param
      @ssa.I32, // v1 load
      @ssa.I32, // v2 const 0x11223344
      @ssa.I32, // v3 const -1
      @ssa.I32, // v4 p-1
      @ssa.I32, // v5 const 0x55667788
      @ssa.I32, // v6 const 0
    ],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(1, @ssa.Drop(t_v(1))),
      p10_c_i32(2, 0x11223344, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
      p10_c_i32(4, -1, 3),
      t_op(5, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(3), t_v(4))),
      p10_c_i32(6, 0x55667788, 5),
      t_op(7, @ssa.Store(@ssa.I32Store, p10_memarg(2, 1), t_v(4), t_v(5))),
      p10_c_i32(8, 0, 6),
    ],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(f), "")
  let cfg = { ..t_only("store-elim"), has_memory: true, mem_min_pages: 1, }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "store-elim"), 0)
  // 最初の store と trap し得る 2 回目の store の両方が残る。
  assert_true(
    t_dump(r.func).contains("store i32.store value=v2 addr=v0 offset=0"),
  )
  assert_true(
    t_dump(r.func).contains("store i32.store value=v5 addr=v4 offset=1"),
  )
  let all = {
    ..PassConfig::all(),
    verify_each_pass: false,
    has_memory: true,
    mem_min_pages: 1,
  }
  let ra = simplify(f, all)
  assert_true(
    t_dump(ra.func).contains("store i32.store value=v2 addr=v0 offset=0"),
  )
  assert_true(
    t_dump(ra.func).contains("store i32.store value=v5 addr=v4 offset=1"),
  )
  assert_eq(t_error_codes(ra.func), "")
}

///|
test "phase19 alias counterexample: no-wrap proof rejects arbitrary base with non-zero offset" {
  // パラメータ p は範囲事実が ⊤（umax=0xFFFFFFFF）なので、同じ SSA 値でも
  // offset 付きアクセスの no-wrap は証明できず disjoint 判定は false。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(1)))],
    @ssa.Yield([t_v(1)]),
  )
  let a = analyze_ranges(f)
  assert_false(phase10_addr_span_no_wrap(a, t_v(0), 0, 4))
  assert_false(phase10_addr_span_no_wrap(a, t_v(0), 1, 4))
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 4, 4))
  assert_false(phase10_mem_disjoint(a, t_v(0), 0, 4, t_v(0), 1, 4))
}
