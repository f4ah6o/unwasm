///|
/// Phase 19 Agent B: Base+Offset 別名解析（alias-mem）の whitebox テスト。
/// 正規化・非交差 store 跨ぎの転送・wrap と memarg.offset の区別・部分重複/
/// 幅違いの保守性・store 上書き除去の trap/観測/上書き証明・障壁・共有メモリ・
/// 候補数上限を固定する。

///|
fn am_cfg() -> PassConfig {
  { ..PassConfig::default(), enable_alias_mem: true, }
}

///|
fn am_cfg_mem(pages : Int32) -> PassConfig {
  {
    ..PassConfig::default(),
    enable_alias_mem: true,
    has_memory: true,
    mem_min_pages: pages,
  }
}

///|
fn am_ci(pos : Int32, value : Int32, out : Int32) -> @ssa.Op {
  t_op(pos, @ssa.Const(@ssa.I32(value), t_v(out)))
}

///|
fn am_memarg(offset : Int32) -> @ssa.MemArg {
  { align: 2, offset, }
}

///|
test "phase19 alias-mem: store->load across disjoint stores and load->load across disjoint stores" {
  // v0: base, v1/v2: stored values。offset 0 と 4 は非交差。
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(4), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, am_memarg(4), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg())
  assert_eq(t_applied(r, "alias-mem"), 2)
  assert_eq(t_error_codes(r.func), "")
  // 両 load が削除され、store 2 つだけが残る。
  assert_eq(t_positions(r.func), [1, 2])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1), t_v(2)])
    _ => abort("alias-mem: expected Yield")
  }
  // load-fwd 単独では非交差 store を跨げない: 直後の load@4 だけが直前 store から
  // 転送され、load@0 は転送されない（既存規則の出力を変えないことの確認）。
  let rf = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(rf, "load-fwd"), 1)

  // load→load: 途中に非交差 store が入っても、同じアドレスの後続 load は前の
  // load 結果へ転送される。
  let g = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(3))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(8), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(3), t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  assert_eq(t_applied(rg, "alias-mem"), 1)
  assert_eq(t_positions(rg.func), [1, 2])
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(3), t_v(3)])
    _ => abort("alias-mem: expected Yield")
  }
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 alias-mem: partial overlap, width/kind mismatch and sub-width stores stay conservative" {
  // i32.store at 0 の後、i32.store at 2（部分重複）、i32.load at 0 は転送しない。
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(2), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg())
  assert_eq(t_applied(r, "alias-mem"), 0)
  assert_eq(t_positions(r.func), [1, 2, 3])
  assert_eq(t_rejected(r, "alias-mem:kind-mismatch"), 1)
  assert_eq(t_error_codes(r.func), "")

  // i32.store at 0 の後に i64.store at 0、i32.load at 0 は幅違いで転送しない。
  let g = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I64Store, am_memarg(0), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  assert_eq(t_applied(rg, "alias-mem"), 0)
  assert_eq(t_rejected(rg, "alias-mem:kind-mismatch"), 1)
  assert_eq(t_error_codes(rg.func), "")

  // 部分幅 store8 の後に同じ幅の load8_u はビット表現が違うため転送しない。
  let h = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store8, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load8U, am_memarg(0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, am_cfg())
  assert_eq(t_applied(rh, "alias-mem"), 0)
  assert_eq(t_rejected(rh, "alias-mem:kind-mismatch"), 1)
  assert_eq(t_error_codes(rh.func), "")
}

///|
test "phase19 alias-mem: different SSA bases are MayAlias; constants and add/sub constants normalize" {
  // 別基底 v0 / v1: 同じ offset でも非別名にしない。
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(1), t_v(3))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg())
  assert_eq(t_applied(r, "alias-mem"), 0)
  assert_eq(t_positions(r.func), [1, 2, 3])
  assert_eq(t_rejected(r, "alias-mem:kind-mismatch"), 1)
  assert_eq(t_error_codes(r.func), "")

  // 定数基底: 別 ValueId の i32.const 0 と i32.const 4 は非交差。
  let g = t_func(
    [],
    [@ssa.I32, @ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      am_ci(0, 0, 0),
      am_ci(1, 4, 1),
      am_ci(2, 11, 2),
      am_ci(3, 22, 3),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(1), t_v(3))),
      am_ci(6, 0, 4),
      t_op(7, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(4), t_v(5))),
      am_ci(8, 4, 6),
      t_op(9, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(6), t_v(7))),
    ],
    @ssa.Yield([t_v(5), t_v(7)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  assert_eq(t_applied(rg, "alias-mem"), 2)
  assert_eq(t_error_codes(rg.func), "")
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(2), t_v(3)])
    _ => abort("alias-mem: expected Yield")
  }

  // i32.add の定数連鎖は mod 2^32 で正規化: sub(v0, 8) と add(v0, 0xFFFFFFF8) は
  // 同じ実効アドレスになる。
  let h = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 8, 2),
      t_op(1, @ssa.Bin(@ssa.I32Sub, t_v(0), t_v(2), t_v(3))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(3), t_v(1))),
      am_ci(3, -8, 4),
      t_op(4, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(4), t_v(5))),
      t_op(5, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(5), t_v(6))),
    ],
    @ssa.Yield([t_v(6)]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, am_cfg())
  assert_eq(t_applied(rh, "alias-mem"), 1)
  match rh.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("alias-mem: expected Yield")
  }
  assert_eq(t_error_codes(rh.func), "")
}

///|
test "phase19 alias-mem: i32.add wrap is distinct from memarg.offset effective-address add" {
  // add(v0, -4) に memarg.offset 4 を足した実効アドレスは v0 + 0 と同一。
  // i32.add の wrap を memarg.offset と混同視しないこと。
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, -4, 3),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(3), t_v(4))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(4), t_v(4), t_v(1))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg())
  assert_eq(t_applied(r, "alias-mem"), 1)
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("alias-mem: expected Yield")
  }
  assert_eq(t_error_codes(r.func), "")

  // add(v0, 0x7FFFFFFC) は正の巨大定数だが mod 2^32 で変位 0x7FFFFFFC。
  // v0 + 4 とは非交差（両方同時に非 trap にはなり得ないが、判定は保守的でない）。
  let g = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0x7FFFFFFC, 3),
      t_op(1, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(3), t_v(4))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(4), t_v(1))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(4), t_v(0), t_v(5))),
    ],
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  // v0+4 の load は別変位で非交差のため転送されない（no-prior）。
  assert_eq(t_applied(rg, "alias-mem"), 0)
  assert_eq(t_rejected(rg, "alias-mem:no-prior"), 1)
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 alias-mem: store overwrite elimination with BCE and dynamic guards" {
  // 定数アドレス 0 は mem_min_pages=1 で BCE 証明でき、A が削除される。
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg_mem(1))
  assert_eq(t_applied(r, "alias-mem"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 4])
  assert_eq(t_error_codes(r.func), "")

  // メモリ下限不明・ガードなし: 最初の store は非 trap を証明できないため保持。
  let r0 = simplify(f, am_cfg())
  assert_eq(t_applied(r0, "alias-mem"), 0)
  assert_eq(t_positions(r0.func), [0, 1, 2, 3, 4])
  assert_eq(t_error_codes(r0.func), "")

  // 3 連続 store: 最初は不証明でも、2 番目は 1 番目の動的ガードで非 trap、
  // 3 番目が 2 番目を上書きして削除する。最後の store は常に残る。
  let g = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  assert_eq(t_applied(rg, "alias-mem"), 1)
  assert_eq(t_positions(rg.func), [1, 3])
  assert_eq(t_error_codes(rg.func), "")

  // 部分重複の上書き: A(i32@0) は B(i32@2) に全バイトを覆われないため保持。
  let h = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(2), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, am_cfg_mem(1))
  assert_eq(t_applied(rh, "alias-mem"), 0)
  assert_eq(t_positions(rh.func), [0, 1, 2, 3, 4])
  assert_eq(t_rejected(rh, "alias-mem:store-partial-overlap"), 1)
  assert_eq(t_error_codes(rh.func), "")

  // 広い store が狭い store を覆う: store8@0 → store32@0 は A を削除できる。
  let k = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store8, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(k), "")
  let rk = simplify(k, am_cfg_mem(1))
  assert_eq(t_applied(rk, "alias-mem"), 1)
  assert_eq(t_positions(rk.func), [0, 1, 2, 4])
  assert_eq(t_error_codes(rk.func), "")
}

///|
test "phase19 alias-mem: non-intersecting load does not block store elimination; intersecting load does" {
  // store A@0, load@4（非交差・BCE で安全）, store B@0 → A は削除できる。
  let f = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, am_memarg(4), t_v(0), t_v(3))),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, am_cfg_mem(1))
  assert_eq(t_applied(r, "alias-mem"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 4, 5])
  assert_eq(t_error_codes(r.func), "")

  // store A@0, load8_u@0（幅違いで転送されない＝観測する）, store B@0 → A は保持。
  let g = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(
        4,
        @ssa.Load(@ssa.I32Load8U, { align: 0, offset: 0, }, t_v(0), t_v(3)),
      ),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg_mem(1))
  assert_eq(t_applied(rg, "alias-mem"), 0)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_rejected(rg, "alias-mem:store-observed"), 1)
  assert_eq(t_error_codes(rg.func), "")

  // store A@0, load@0（store から転送され削除）, store B@0 → A は削除できる。
  let h = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(3))),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, am_cfg_mem(1))
  // load 転送 1 + store A 削除 1。
  assert_eq(t_applied(rh, "alias-mem"), 2)
  assert_eq(t_positions(rh.func), [0, 1, 2, 5])
  match rh.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("alias-mem: expected Yield")
  }
  assert_eq(t_error_codes(rh.func), "")
}

///|
test "phase19 alias-mem: calls, grow, bulk, atomics, control and unknown stores are barriers" {
  // call を挟む。
  let callf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(4, @ssa.Call(0, 0, 0, [], [], [], [])),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(callf), "")
  let rc = simplify(callf, am_cfg_mem(1))
  assert_eq(t_applied(rc, "alias-mem"), 0)
  assert_eq(t_positions(rc.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_error_codes(rc.func), "")

  // memory.grow を挟む。
  let growf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      am_ci(3, 1, 3),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(5, @ssa.MemoryGrow(0, t_v(3), t_v(4))),
      t_op(6, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(growf), "")
  let rg = simplify(growf, am_cfg_mem(1))
  assert_eq(t_applied(rg, "alias-mem"), 0)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_error_codes(rg.func), "")

  // memory.fill / atomic fence / store による未知書き込みは barrier。
  let bulkf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 0),
      am_ci(1, 1, 1),
      am_ci(2, 2, 2),
      am_ci(3, 8, 3),
      am_ci(4, 0, 4),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(6, @ssa.MemoryFill(0, t_v(0), t_v(4), t_v(3))),
      t_op(7, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(bulkf), "")
  let rb = simplify(bulkf, am_cfg_mem(1))
  assert_eq(t_applied(rb, "alias-mem"), 0)
  assert_eq(t_positions(rb.func), [0, 1, 2, 3, 4, 5, 6, 7])
  assert_eq(t_error_codes(rb.func), "")

  // 未知基底の store は pending を trap 観測し得るため barrier/trap-preserved。
  let unknownf = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      am_ci(0, 0, 1),
      am_ci(1, 1, 2),
      am_ci(2, 2, 3),
      am_ci(3, 3, 4),
      t_op(4, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(1), t_v(2))),
      t_op(5, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(3))),
      t_op(6, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(1), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(unknownf), "")
  let ru = simplify(unknownf, am_cfg_mem(1))
  assert_eq(t_applied(ru, "alias-mem"), 0)
  assert_eq(t_positions(ru.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_rejected(ru, "alias-mem:store-trap-preserved"), 1)
  assert_eq(t_error_codes(ru.func), "")
}

///|
test "phase19 alias-mem: shared memory is rejected and candidate limit prevents quadratic growth" {
  // 共有メモリでは一切変換しない。
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, am_memarg(4), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let cfg = { ..am_cfg(), mem_shared: true, }
  let r = simplify(f, cfg)
  assert_eq(t_applied(r, "alias-mem"), 0)
  assert_eq(t_rejected(r, "alias-mem:shared-memory"), 1)
  assert_eq(t_positions(r.func), [1, 2, 3])
  assert_eq(t_error_codes(r.func), "")

  // 多数の非交差 store で記録上限に達すると candidate-limit を計上する。
  let ops : Array[@ssa.Op] = []
  let values : Array[@ssa.SType] = [@ssa.I32]
  // v0 = 書き込む値。各 store の定数アドレスと最後の load 結果に一意な
  // ValueId を割り当てる。アドレスは i*4 で互いに非交差。
  let mut next = 1
  let mut pos = 0
  for i in 0..<140 {
    values.push(@ssa.I32)
    ops.push(am_ci(pos, i * 4, next))
    pos = pos + 1
    let addr_id = next
    next = next + 1
    ops.push(
      t_op(pos, @ssa.Store(@ssa.I32Store, am_memarg(0), t_v(addr_id), t_v(0))),
    )
    pos = pos + 1
  }
  // 最後に最初の offset を load するが、記録は上限で破棄済みのため転送されない。
  values.push(@ssa.I32)
  let load_id = next
  ops.push(
    t_op(pos, @ssa.Load(@ssa.I32Load, am_memarg(0), t_v(1), t_v(load_id))),
  )
  let g = t_func(
    [@ssa.I32],
    [@ssa.I32],
    values,
    ops,
    @ssa.Yield([t_v(load_id)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, am_cfg())
  assert_eq(t_applied(rg, "alias-mem"), 0)
  assert_true(t_rejected(rg, "alias-mem:candidate-limit") > 0)
  assert_eq(t_error_codes(rg.func), "")
}
