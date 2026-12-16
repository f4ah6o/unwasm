///|
/// Phase 10: メモリ・ループ最適化（addr / bce / load-fwd / store-elim / licm）の
/// whitebox テスト。ON/OFF 独立・適用件数・不適用理由・trap/effect/別名/atomic
/// 反例・Verifier・決定性を固定する。

///|
fn p10_memarg(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
fn p10_c_i32(pos : Int32, value : Int32, out : Int32) -> @ssa.Op {
  t_op(pos, @ssa.Const(@ssa.I32(value), t_v(out)))
}

///|
fn p10_cfg_mem(
  rule : String,
  has_memory : Bool,
  mem_min_pages : Int32,
) -> PassConfig {
  let base = t_only(rule)
  { ..base, has_memory, mem_min_pages, }
}

///|
fn t_rejected_licm(plan : LicmPlan, key : String) -> Int32 {
  for pair in plan.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
test "phase10: config defaults, fixed 14 keys and independent switches" {
  let d = PassConfig::default()
  assert_false(d.enable_addr)
  assert_false(d.enable_bce)
  assert_false(d.enable_load_fwd)
  assert_false(d.enable_store_elim)
  assert_false(d.enable_licm)
  assert_false(d.enable_expr)
  assert_false(d.has_memory)
  assert_eq(d.mem_min_pages, 0)
  let all = PassConfig::all()
  assert_true(all.enable_addr)
  assert_true(all.enable_bce)
  assert_true(all.enable_load_fwd)
  assert_true(all.enable_store_elim)
  assert_true(all.enable_licm)
  assert_true(all.enable_expr)
  // 全規則 OFF は恒等。
  let f = t_simple_add()
  let r = simplify(f, PassConfig::default())
  assert_eq(t_dump(r.func), t_dump(f))
  assert_eq(t_applied_total(r), 0)
  assert_eq(t_rejected_total(r), 0)
  // Phase 11: 15 キー化（expr を末尾に追加。全規則 OFF は恒等のまま）。
  assert_eq(
    t_applied_keys(r),
    "r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
  )
  // 新パスは既存 r01..r05 の結果を変えない（独立 ON/OFF）。
  for rule in ["addr", "bce", "load-fwd", "store-elim", "licm"] {
    let r2 = simplify(f, t_only(rule))
    assert_eq(t_dump(r2.func), t_dump(f))
    assert_eq(t_applied_total(r2), 0)
  }
}

///|
test "phase10 load-fwd: store->load and load->load forward, pos/types/verifier preserved" {
  // store i32(v1) at addr(v0), load v2, load v3, yield v3.
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 4), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 4), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 4), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(r, "load-fwd"), 2)
  assert_eq(t_error_codes(r.func), "")
  assert_eq(t_positions(r.func), [1])
  // 置換で yield は store の値 v1 を指す（値型は i32 のまま）。
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("phase10 load-fwd: expected Yield")
  }
  assert_eq(r.func.values, [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32])

  // load->load: 最初の load は残り、2 番目だけが置換される。
  let g = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rg = simplify(g, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 1)
  assert_eq(t_positions(rg.func), [1])
  assert_eq(t_rejected(rg, "load-fwd:no-prior"), 1)
  assert_eq(t_error_codes(rg.func), "")
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("phase10 load-fwd: expected Yield")
  }
}

///|
test "phase10 load-fwd: width/kind/offset mismatches and partial stores are not forwarded" {
  let f = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      // i32.store (幅 4) の後に i32.load8_u (幅 1) / offset 違いの load。
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load8U, p10_memarg(0, 0), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 4), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let r = simplify(f, t_only("load-fwd"))
  assert_eq(t_applied(r, "load-fwd"), 0)
  assert_eq(t_positions(r.func), [1, 2, 3])
  assert_eq(t_rejected(r, "load-fwd:kind-mismatch"), 1)
  assert_eq(t_rejected(r, "load-fwd:no-prior"), 1)
  assert_eq(t_error_codes(r.func), "")

  // 部分幅 store8 の後に load8_u は、値の上位ビットと符号/ゼロ拡張が違うため
  // 転送しない。
  let g = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store8, p10_memarg(0, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Load(@ssa.I32Load8U, p10_memarg(0, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rg = simplify(g, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 0)
  assert_eq(t_dump(rg.func), t_dump(g))
  assert_eq(t_rejected(rg, "load-fwd:kind-mismatch"), 1)
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase10 load-fwd: barriers (call/grow/atomic/store/trap) block forwarding; pure ops allow it" {
  // Call を挟む: 転送しない。
  let callf = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Call(0, 0, 0, [], [], [], [])),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  let rc = simplify(callf, t_only("load-fwd"))
  assert_eq(t_applied(rc, "load-fwd"), 0)
  assert_eq(t_dump(rc.func), t_dump(callf))
  assert_eq(t_error_codes(rc.func), "")

  // memory.grow を挟む。
  let growf = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Const(@ssa.I32(1), t_v(2))),
      t_op(3, @ssa.MemoryGrow(0, t_v(2), t_v(3))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([t_v(4)]),
  )
  let rg = simplify(growf, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 0)
  assert_eq(t_dump(rg.func), t_dump(growf))
  assert_eq(t_error_codes(rg.func), "")

  // atomic load を挟む（sync barrier）。
  let atomf = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.AtomicLoad(@ssa.AtomicI32, p10_memarg(2, 0), t_v(0), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let ra = simplify(atomf, t_only("load-fwd"))
  assert_eq(t_applied(ra, "load-fwd"), 0)
  assert_eq(t_dump(ra.func), t_dump(atomf))
  assert_eq(t_error_codes(ra.func), "")

  // 別アドレスへの store を挟む（別名の可能性）。
  let aliasf = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(0))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  // ここでは直後の store が上書きになるので load はその store の値 v0 へ転送される
  // （2 番目の store は残る）。別名ではなく「直前の store」が正しく使われる確認。
  let ral = simplify(aliasf, t_only("load-fwd"))
  assert_eq(t_applied(ral, "load-fwd"), 1)
  match ral.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(0)])
    _ => abort("phase10 load-fwd alias: expected Yield")
  }

  // 透過な純粋演算を挟むと転送できる。
  let puref = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Bin(@ssa.I32Add, t_v(0), t_v(1), t_v(2))),
      t_op(3, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let rp = simplify(puref, t_only("load-fwd"))
  assert_eq(t_applied(rp, "load-fwd"), 1)
  assert_eq(t_error_codes(rp.func), "")
}

///|
test "phase10 store-elim: BCE-proven consecutive store is removed; trap-unsafe is kept" {
  // const addr 0 の同一アドレスへの 2 連続 store。
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  // メモリ下限の事実がない場合: trap し得るため削除しない。
  let rn = simplify(f, t_only("store-elim"))
  assert_eq(t_applied(rn, "store-elim"), 0)
  assert_eq(t_positions(rn.func), [0, 1, 2, 3, 4])
  assert_eq(t_rejected(rn, "store-elim:trap-preserved"), 2)
  assert_eq(t_error_codes(rn.func), "")
  // min 1 page のメモリ情報: const 0 への 4B store は BCE 証明でき、先行 store を除去。
  let r = simplify(f, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(r, "store-elim"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 4])
  assert_eq(r.func.body.ops.length(), 4)
  assert_eq(t_error_codes(r.func), "")
  // 除去結果に pos 3 の store は無く、pos 4 の store だけが残る。
}

///|
test "phase10 store-elim: earlier load is a guard for later stores; narrower overwrite is kept" {
  // load i32(addr) が先行すると、同じ addr への store は trap しないと分かる。
  let guardf = t_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(2))),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
    ],
    @ssa.Yield([t_v(2)]),
  )
  assert_eq(t_error_codes(guardf), "")
  let rg = simplify(guardf, t_only("store-elim"))
  assert_eq(t_applied(rg, "store-elim"), 1)
  assert_eq(t_positions(rg.func), [0, 2])
  assert_eq(t_error_codes(rg.func), "")

  // ガードは幅 4 の load。上書き側が幅 8 の store なら trap しないと証明できず、
  // 先行 store も保持される（trap 時に観測されるため）。
  let narrowf = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      t_op(0, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Store(@ssa.I64Store, p10_memarg(3, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(narrowf), "")
  let rn = simplify(narrowf, t_only("store-elim"))
  assert_eq(t_applied(rn, "store-elim"), 0)
  assert_eq(t_positions(rn.func), [0, 1, 2])
  assert_eq(t_rejected(rn, "store-elim:trap-preserved"), 2)
  assert_eq(t_error_codes(rn.func), "")

  // 逆に広いガード（i64.load, 幅 8）なら、幅 4 の先行 store は trap しないと
  // 証明でき、幅 8 の store に上書きされて削除される。
  let widef_ok = t_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I64],
    [
      t_op(0, @ssa.Load(@ssa.I64Load, p10_memarg(3, 0), t_v(0), t_v(2))),
      t_op(1, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(2, @ssa.Const(@ssa.I64(9L), t_v(3))),
      t_op(3, @ssa.Store(@ssa.I64Store, p10_memarg(3, 0), t_v(0), t_v(3))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(widef_ok), "")
  let rw = simplify(widef_ok, t_only("store-elim"))
  assert_eq(t_applied(rw, "store-elim"), 1)
  assert_eq(t_positions(rw.func), [0, 2, 3])
  assert_eq(t_error_codes(rw.func), "")
}

///|
test "phase10 store-elim: reads, calls, grow, atomics, lane stores and alias stores block removal" {
  // store A, load (観測), store B。
  let obs = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(0), t_v(3))),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  let ro = simplify(obs, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(ro, "store-elim"), 0)
  assert_eq(t_positions(ro.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_rejected(ro, "store-elim:observed"), 1)
  assert_eq(t_rejected(ro, "store-elim:not-overwritten"), 1)
  assert_eq(t_error_codes(ro.func), "")

  // store A, call, store B。
  let callf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.Call(0, 0, 0, [], [], [], [])),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let rc = simplify(callf, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(rc, "store-elim"), 0)
  assert_eq(t_positions(rc.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_rejected(rc, "store-elim:barrier"), 1)
  assert_eq(t_rejected(rc, "store-elim:not-overwritten"), 1)
  assert_eq(t_error_codes(rc.func), "")

  // store A, memory.grow, store B。
  let growf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      p10_c_i32(3, 1, 3),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(5, @ssa.MemoryGrow(0, t_v(3), t_v(4))),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let rgr = simplify(growf, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(rgr, "store-elim"), 0)
  assert_eq(t_positions(rgr.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_error_codes(rgr.func), "")

  // store A, atomic fence, store B。
  let atomf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(4, @ssa.AtomicFence),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let ra = simplify(atomf, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(ra, "store-elim"), 0)
  assert_eq(t_positions(ra.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_error_codes(ra.func), "")

  // store A, store other-address alias, store A-overwrite。
  let aliasf = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 4, 2),
      p10_c_i32(3, 2, 3),
      p10_c_i32(4, 3, 4),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(2), t_v(3))),
      t_op(7, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(4))),
    ],
    @ssa.Yield([]),
  )
  let ral = simplify(aliasf, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(ral, "store-elim"), 0)
  assert_eq(t_positions(ral.func), [0, 1, 2, 3, 4, 5, 6, 7])
  assert_eq(t_error_codes(ral.func), "")

  // store A, lane store, store B: lane store は対象外かつ barrier。
  let lanef = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.V128],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Const(@ssa.V128(0L, 0L), t_v(3))),
      t_op(4, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(
        5,
        @ssa.StoreLane(
          @ssa.V128Store32Lane,
          p10_memarg(2, 0),
          0,
          t_v(0),
          t_v(3),
        ),
      ),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  let rl = simplify(lanef, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(rl, "store-elim"), 0)
  assert_eq(t_positions(rl.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_rejected(rl, "store-elim:lane-unsupported"), 1)
  assert_eq(t_error_codes(rl.func), "")
}

///|
test "phase10: distinct const ValueIds with the same constant address are equivalent" {
  // store-elim: i32.const 0 が 2 命令（別 ValueId）でも同じ定数アドレス。
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      t_op(3, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(4, 0, 3),
      t_op(5, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(3), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(r, "store-elim"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 4, 5])
  assert_eq(t_error_codes(r.func), "")
  // load-fwd: store のアドレスと load のアドレスが別 ValueId の同じ定数 0。
  let g = t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 42, 1),
      t_op(2, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      p10_c_i32(3, 0, 2),
      t_op(4, @ssa.Load(@ssa.I32Load, p10_memarg(2, 0), t_v(2), t_v(3))),
    ],
    @ssa.Yield([t_v(3)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, t_only("load-fwd"))
  assert_eq(t_applied(rg, "load-fwd"), 1)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3])
  assert_eq(t_error_codes(rg.func), "")
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(1)])
    _ => abort("phase10 const addr load-fwd: expected Yield")
  }
}

///|
test "phase10 licm: plan hoists invariant pure ops, excludes trap/memory/state and changes no IR" {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [], [@ssa.I32], [1])
  b.loop_([], [])
  b.const_i32(7)
  b.local_get(1)
  b.bin(@ssa.I32Add)
  b.local_set(1)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  assert_eq(t_error_codes(f), "")
  let before = t_dump(f)
  let plan = plan_licm(f, true)
  // ループ本体の `const 7 + local.get(1)` は local.get(1)（状態）に依存するため
  // 不変ではない。呼び出し元 param だけで計算する op を別に作って検証する。
  assert_eq(plan.applied, 0)
  assert_eq(t_rejected_licm(plan, "licm:not-invariant"), 1)
  assert_eq(t_dump(f), before)

  // param だけに依存する add は hoist される。
  let b2 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [], [@ssa.I32], [1])
  b2.loop_([], [])
  b2.local_get(0)
  b2.local_get(0)
  b2.bin(@ssa.I32Add)
  b2.local_set(1)
  b2.local_get(0)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let g = b2.finish()
  assert_eq(t_error_codes(g), "")
  let before_g = t_dump(g)
  let plan_g = plan_licm(g, true)
  assert_eq(plan_g.applied, 1)
  assert_eq(t_dump(g), before_g)
  let mut loop_pos = -1
  for op in g.body.ops {
    match op.kind {
      @ssa.Loop(_, _, _) => loop_pos = op.pos
      _ => ()
    }
  }
  assert_true(loop_pos >= 0)
  let hs = plan_g.hoist_positions(loop_pos)
  assert_eq(hs.length(), 1)
  // 無効時は計画しない。
  let off = plan_licm(g, false)
  assert_eq(off.applied, 0)
  assert_eq(off.hoist_positions(loop_pos).length(), 0)

  // trap する div は invariant 入力でも hoist しない。
  let b3 = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32],
    [2],
  )
  b3.loop_([], [])
  b3.local_get(0)
  b3.local_get(1)
  b3.bin_div(@ssa.I32DivU)
  b3.local_set(2)
  b3.local_get(0)
  b3.br_if(0)
  b3.end_loop()
  b3.fallthrough()
  let h = b3.finish()
  assert_eq(t_error_codes(h), "")
  let plan_h = plan_licm(h, true)
  assert_eq(plan_h.applied, 0)
  assert_eq(t_rejected_licm(plan_h, "licm:trap"), 1)
}

///|
test "phase10 licm: load and call in a loop are excluded with reasons" {
  // load は入力（addr param）が不変でもメモリ読み取りなので hoist しない。
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [], [@ssa.I32], [1])
  b.loop_([], [])
  b.local_get(0)
  let _ = b.load(@ssa.I32Load, p10_memarg(2, 0))
  b.local_set(1)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  assert_eq(t_error_codes(f), "")
  let pf = plan_licm(f, true)
  assert_eq(pf.applied, 0)
  assert_eq(t_rejected_licm(pf, "licm:memory"), 1)

  // call はメモリ・global 等の任意効果を持つため hoist しない。
  let b2 = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [], [], [])
  b2.loop_([], [])
  b2.call(0, 0, 0, [], [])
  b2.local_get(0)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let g = b2.finish()
  assert_eq(t_error_codes(g), "")
  let pg = plan_licm(g, true)
  assert_eq(pg.applied, 0)
  assert_eq(t_rejected_licm(pg, "licm:call"), 1)
}

///|
/// 整数 SIMD の Bin/Un は hoist 対象であり、float/NaN 理由へ誤分類しない。
test "phase10 licm: integer SIMD Bin/Un are hoistable and classified separately from float" {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.V128, @ssa.I32], [], [], [])
  b.loop_([], [])
  b.local_get(0)
  b.local_get(0)
  b.bin(@ssa.V128Xor)
  b.drop()
  b.local_get(1)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  assert_eq(t_error_codes(f), "")
  let plan = plan_licm(f, true)
  assert_eq(plan.applied, 1)
  assert_eq(t_rejected_licm(plan, "licm:float-nan"), 0)

  let b2 = @ssa.Builder::new_with_mutable_locals(
    [@ssa.V128, @ssa.I32],
    [],
    [],
    [],
  )
  b2.loop_([], [])
  b2.local_get(0)
  b2.un(@ssa.V128Not)
  b2.drop()
  b2.local_get(1)
  b2.br_if(0)
  b2.end_loop()
  b2.fallthrough()
  let g = b2.finish()
  assert_eq(t_error_codes(g), "")
  let plan2 = plan_licm(g, true)
  assert_eq(plan2.applied, 1)
  assert_eq(t_rejected_licm(plan2, "licm:float-nan"), 0)

  // 浮動小数点 SIMD は引き続き float-nan として除外される。
  let b3 = @ssa.Builder::new_with_mutable_locals(
    [@ssa.V128, @ssa.I32],
    [],
    [],
    [],
  )
  b3.loop_([], [])
  b3.local_get(0)
  b3.local_get(0)
  b3.v128_f32x4_bin(@ssa.Add)
  b3.drop()
  b3.local_get(1)
  b3.br_if(0)
  b3.end_loop()
  b3.fallthrough()
  let h = b3.finish()
  assert_eq(t_error_codes(h), "")
  let plan3 = plan_licm(h, true)
  assert_eq(plan3.applied, 0)
  assert_eq(t_rejected_licm(plan3, "licm:float-nan"), 1)
}

///|
/// const addr + offset の i32.load 1 個を持つ関数（plan_memory の境界テスト用）。
fn p10_plan_load(addr_val : Int32, offset : Int32) -> @ssa.Func {
  t_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, addr_val, 0),
      t_op(1, @ssa.Load(@ssa.I32Load, p10_memarg(2, offset), t_v(0), t_v(1))),
    ],
    @ssa.Yield([t_v(1)]),
  )
}

///|
fn p10_plan_info(
  has_memory : Bool,
  mem_min_pages : Int32,
  addr : Bool,
  bce : Bool,
) -> MemPlanInfo {
  { has_memory, mem_min_pages, enable_addr: addr, enable_bce: bce, }
}

///|
test "phase10 plan_memory: 2GiB boundary, u32 wrap, negative offsets and width limits" {
  // offset=0 の checked 省略は事実なし・メモリ不明では umax <= 0x7FFFFFF0 が必要。
  let p_bound = plan_memory(
    p10_plan_load(0x7FFFFFF0, 0),
    p10_plan_info(false, 0, true, false),
  )
  assert_eq(p_bound.addr_applied, 1)
  assert_true(p_bound.get(1).elide_addr)
  let p_over = plan_memory(
    p10_plan_load(0x7FFFFFF1, 0),
    p10_plan_info(false, 0, true, false),
  )
  assert_eq(p_over.addr_applied, 0)
  assert_false(p_over.get(1).elide_addr)
  // 負の i32 定数は u32 で 0xFFFFFFFF。checked 省略はメモリ下限既知なら
  // checked wrapper の OOB が mem_addr の trap を包含するため行うが、BCE はできない。
  let p_neg_mem = plan_memory(
    p10_plan_load(-1, 0),
    p10_plan_info(true, 1, true, true),
  )
  assert_eq(p_neg_mem.addr_applied, 1)
  assert_true(p_neg_mem.get(1).elide_addr)
  assert_eq(p_neg_mem.bce_applied, 0)
  assert_false(p_neg_mem.get(1).unchecked)
  let p_neg_nomem = plan_memory(
    p10_plan_load(-1, 0),
    p10_plan_info(false, 0, true, false),
  )
  assert_eq(p_neg_nomem.addr_applied, 0)
  // offset>0 の即値化は offset >= 0 かつ umax + offset <= 0x7FFFFFF0。
  let p_off_ok = plan_memory(
    p10_plan_load(0, 2147483632),
    p10_plan_info(false, 0, true, false),
  )
  assert_eq(p_off_ok.addr_applied, 1)
  assert_true(p_off_ok.get(1).elide_addr)
  let p_off_over = plan_memory(
    p10_plan_load(0, 2147483633),
    p10_plan_info(false, 0, true, false),
  )
  assert_eq(p_off_over.addr_applied, 0)
  // 負の offset（u32 で 2^31 以上）は即値化しない（0 + 0xFFFFFFFF で trap）。
  let p_off_neg = plan_memory(
    p10_plan_load(0, -1),
    p10_plan_info(true, 1, true, false),
  )
  assert_eq(p_off_neg.addr_applied, 0)
  // BCE の幅込み境界: 65532 + 4 = 65536 は成功、65533 + 4 は 1B 超過で不可。
  let p_last = plan_memory(
    p10_plan_load(65532, 0),
    p10_plan_info(true, 1, false, true),
  )
  assert_eq(p_last.bce_applied, 1)
  assert_true(p_last.get(1).unchecked)
  let p_cross = plan_memory(
    p10_plan_load(65533, 0),
    p10_plan_info(true, 1, false, true),
  )
  assert_eq(p_cross.bce_applied, 0)
  assert_false(p_cross.get(1).unchecked)
  // offset 込みで 65532 + 4 = 65536 は可、65533 + 4 は不可。
  let p_off_last = plan_memory(
    p10_plan_load(0, 65532),
    p10_plan_info(true, 1, true, true),
  )
  assert_eq(p_off_last.bce_applied, 1)
  assert_eq(p_off_last.addr_applied, 1)
  let p_off_cross = plan_memory(
    p10_plan_load(0, 65533),
    p10_plan_info(true, 1, true, true),
  )
  assert_eq(p_off_cross.bce_applied, 0)
  assert_eq(p_off_cross.addr_applied, 1)
  // mem_min_pages が 32767 超は「下限不明」として BCE しない。
  let p_huge = plan_memory(
    p10_plan_load(0, 0),
    p10_plan_info(true, 32768, false, true),
  )
  assert_eq(p_huge.bce_applied, 0)
}

///|
test "phase10 store-elim: bulk memory.fill is a barrier between stores" {
  let f = t_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      p10_c_i32(0, 0, 0),
      p10_c_i32(1, 1, 1),
      p10_c_i32(2, 2, 2),
      p10_c_i32(3, 0, 3),
      p10_c_i32(4, 0, 4),
      p10_c_i32(5, 8, 5),
      t_op(6, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(1))),
      t_op(7, @ssa.MemoryFill(0, t_v(3), t_v(4), t_v(5))),
      t_op(8, @ssa.Store(@ssa.I32Store, p10_memarg(2, 0), t_v(0), t_v(2))),
    ],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, p10_cfg_mem("store-elim", true, 1))
  assert_eq(t_applied(r, "store-elim"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7, 8])
  assert_eq(t_rejected(r, "store-elim:barrier"), 1)
  assert_eq(t_rejected(r, "store-elim:not-overwritten"), 1)
  assert_eq(t_error_codes(r.func), "")
}
