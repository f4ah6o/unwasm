///|
/// Phase 20 D: trap-safe shadow-stack SROA の回帰テスト。
///
/// Phase 19 で実測した反例を BASE（現行 15 規則 + loop 既定）が変換しないこと、
/// および trap 時メモリ・区間内 trap・wrap・部分重複・escape/call barrier を
/// IR レベルで固定する。Phase 20 では SROA 変換自体は配線しない。
/// E2E の差分は tools/phase20_sroa/ の harness を参照。

///|
fn p20_all_mem_cfg() -> PassConfig {
  let all = {
    ..PassConfig::all(),
    verify_each_pass: false,
    has_memory: true,
    mem_min_pages: 1,
  }
  all
}

///|
test "phase20 sroa regression: alias-mem wrap counterexample keeps both loads (all rules)" {
  // (module (memory 1)
  //   (func (export "f") (param $p i32) (result i32)
  //     local.get $p i32.load
  //     local.get $p i32.const -1 i32.add i32.load offset=1
  //     i32.add))
  // p=0 では 2 回目の実効アドレスが 2^32 となり OOB trap。#98 alias-mem は
  // i32.add の wrap と memarg.offset の非 wrap 加算を mod 2^32 で畳み、2 回目の
  // load を最初の load に転送して trap を消した。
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
  let r = simplify(f, p20_all_mem_cfg())
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_applied(r, "store-elim"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4])
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase20 sroa regression: wrap store->load is not forwarded by BASE all rules" {
  // store p[0]=42; load (p-1)[offset=1]。p=0 で 2 回目は実効アドレス 2^32 で trap。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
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
  let r = simplify(f, p20_all_mem_cfg())
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_applied(r, "store-elim"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_error_codes(r.func), "")
  // 保守的解析は wrap する変位と memarg.offset の合成を同一アドレスとみなさない。
  let ranges = analyze_ranges(f)
  assert_false(phase10_mem_disjoint(ranges, t_v(0), 0, 4, t_v(3), 1, 4))
  assert_false(phase10_addr_span_no_wrap(ranges, t_v(3), 1, 4))
}

///|
test "phase20 sroa regression: trapping load between stores keeps the intermediate store" {
  // store p[0]=1; store p[0]=2; load p[offset=65536] (OOB for most p);
  // store p[0]=3。p が小さいとき trap し、trap 時点のメモリは 2 でなければならない。
  // 中間 store を消すと trap 時メモリが 1 に変わる。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 1, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 65536), t_v(0), t_v(3))),
      p10_c_i32(5, 3, 4),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p20_all_mem_cfg())
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6])
  assert_true(
    t_dump(r.func).contains("store i32.store value=v1 addr=v0 offset=0"),
  )
  assert_true(
    t_dump(r.func).contains("store i32.store value=v2 addr=v0 offset=0"),
  )
  assert_true(
    t_dump(r.func).contains("store i32.store value=v4 addr=v0 offset=0"),
  )
  assert_true(t_dump(r.func).contains("i32.load offset=65536"))
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase20 sroa regression: masked frame slot keeps store 2 across OOB load (trap memory stays 2)" {
  // base = p & 0xfff0 (range: umax 0xfff0)。mem_min_pages=1 なので base+0 の
  // i32 store は BCE で非 trap。したがって store 1 は store 2 に完全上書きされ
  // 削除されてよいが、OOB load base+65536 が trap する時点で観測されるのは
  // store 2 の値 2 でなければならない。store 2 を消してはならない。
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0xfff0, 1),
      t_op(1, @ssa.Bin(@ssa.I32And, t_v(0), t_v(1), t_v(2))),
      p10_c_i32(2, 1, 3),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(3))),
      p10_c_i32(4, 2, 4),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(4))),
      t_op(6, @ssa.Load(@ssa.I32Load, p10_memarg(2, 65536), t_v(2), t_v(5))),
      p10_c_i32(7, 3, 6),
      t_op(8, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(6))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p20_all_mem_cfg())
  // store 1 (pos3) だけが BCE で安全な完全上書きとして削除される。
  assert_eq(t_applied(r, "store-elim"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 4, 5, 6, 7, 8])
  // trap 時点で残っているべき store 2 (value=v4)。
  assert_true(
    t_dump(r.func).contains("store i32.store value=v4 addr=v2 offset=0"),
  )
  // OOB load は trap を保存したまま残る。
  assert_true(t_dump(r.func).contains("i32.load offset=65536"))
  // 後続 store 3 (value=v6) も残る。
  assert_true(
    t_dump(r.func).contains("store i32.store value=v6 addr=v2 offset=0"),
  )
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase20 sroa regression: partial-width store8 is never forwarded into i32.load" {
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0x11, 1),
      t_op(1, @ssa.Store(@ssa.I32Store8, p10_memarg(0, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p20_all_mem_cfg())
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase20 sroa regression: unknown call and memory.grow are barriers for forwarding" {
  // store p[0]=7; call host(p); load p[0] -> 転送不可（host がメモリを書き換え得る）。
  let callf = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Call(1, 0, 0, [@ssa.I32], [], [t_v(0)], [])),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rc = simplify(callf, p20_all_mem_cfg())
  assert_eq(t_applied(rc, "load-fwd"), 0)
  assert_eq(t_applied(rc, "store-elim"), 0)
  assert_eq(t_dump(rc.func), t_dump(callf))
  assert_eq(t_error_codes(rc.func), "")

  // store p[0]=7; drop(memory.grow 1); load p[0] -> grow は barrier。
  let growf = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 7, 1),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(2, 1, 2),
      t_op(3, @ssa.MemoryGrow(0, t_v(2), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let rg = simplify(growf, p20_all_mem_cfg())
  assert_eq(t_applied(rg, "load-fwd"), 0)
  assert_eq(t_applied(rg, "store-elim"), 0)
  assert_eq(t_dump(rg.func), t_dump(growf))
  assert_eq(t_error_codes(rg.func), "")
}
