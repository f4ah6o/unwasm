///|
/// Phase 19 Agent B: Shadow-Stack SROA（stack-sroa）の whitebox テスト。
/// 定義使用関係からのフレーム基底認識・複数フィールドの中間 store 削除と値の
/// 局所保持・隣接/1 バイト重複/幅違い・異なる基底・wrap・未整列・初期未定義
/// 読取り・途中 trap・制御境界・エスケープ・共有メモリ・候補数上限を固定する。

///|
fn sroa_cfg() -> PassConfig {
  { ..PassConfig::default(), enable_stack_sroa: true, }
}

///|
fn sroa_memarg(offset : Int32) -> @ssa.MemArg {
  { align: 0, offset, }
}

///|
fn sroa_push(ops : Array[@ssa.Op], kind : @ssa.OpKind) -> Unit {
  ops.push(t_op(ops.length(), kind))
}

///|
/// 標準的なプロローグ: v_base = global.get g; v_new = v_base - 32; global.set g, v_new。
fn sroa_prologue(
  ops : Array[@ssa.Op],
  g : Int32,
  v_base : Int32,
  v_const : Int32,
  v_new : Int32,
) -> Unit {
  sroa_push(ops, @ssa.GlobalGet(g, @ssa.I32, t_v(v_base)))
  sroa_push(ops, @ssa.Const(@ssa.I32(-32), t_v(v_const)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(v_base), t_v(v_const), t_v(v_new)))
  sroa_push(ops, @ssa.GlobalSet(g, @ssa.I32, t_v(v_new)))
}

///|
test "phase19 stack-sroa: global.get outputs across a call are independent bases (regression)" {
  // global.get g (v1) → call f() → global.get g (v4)。call は g を変更し得るため
  // v1 と v4 を同一基底へ統合してはならない。
  let ops : Array[@ssa.Op] = []
  sroa_push(ops, @ssa.GlobalGet(0, @ssa.I32, t_v(1)))
  sroa_push(ops, @ssa.Call(0, 0, 0, [], [], [], []))
  sroa_push(ops, @ssa.GlobalGet(0, @ssa.I32, t_v(4)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(4), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(5)))
  // g を SP として確定させる read-modify-write（最初の set より前の get が基底）。
  sroa_push(ops, @ssa.Const(@ssa.I32(-32), t_v(2)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(1), t_v(2), t_v(3)))
  sroa_push(ops, @ssa.GlobalSet(0, @ssa.I32, t_v(3)))
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // どの store も消さず、load も置換しない（v4 の store が挟まるため）。
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(5)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_true(t_rejected(r, "stack-sroa:different-base") >= 2)
  assert_eq(t_rejected(r, "stack-sroa:call"), 1)
}

///|
test "phase19 stack-sroa: two SP globals may alias (different bases are never disjoint)" {
  // g0 と g1 が同じ実効アドレスを指す場合でも、異なる基底を互いに素とみなして
  // store 転送・削除をしてはならない。
  let ops : Array[@ssa.Op] = []
  sroa_push(ops, @ssa.GlobalGet(0, @ssa.I32, t_v(1)))
  sroa_push(ops, @ssa.GlobalGet(1, @ssa.I32, t_v(2)))
  sroa_push(ops, @ssa.Const(@ssa.I32(-32), t_v(3)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(1), t_v(3), t_v(4)))
  sroa_push(ops, @ssa.GlobalSet(0, @ssa.I32, t_v(4)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(2), t_v(3), t_v(5)))
  sroa_push(ops, @ssa.GlobalSet(1, @ssa.I32, t_v(5)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(6)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(2), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(7)))
  let f = t_func(
    [@ssa.I32],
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
    ops,
    @ssa.Yield([t_v(6), t_v(7)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // base v1 の区間で中間 store pos9 だけを削除する。v2 の store pos10 は
  // 別基底アクセスとして境界になり、load pos11 は v1 の値へ置換されない。
  assert_eq(t_applied(r, "stack-sroa"), 1)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(6), t_v(7)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_true(t_rejected(r, "stack-sroa:different-base") >= 2)
}

///|
test "phase19 stack-sroa: SP global write only accepts its own get/update; cross-global pointer write escapes" {
  // g0 の SP 更新（自分の get - 32）と g1 の SP 更新は許可。
  // その後に g1 由来の基底 v2 を g0 へ直接書くのはエスケープ。
  let ops : Array[@ssa.Op] = []
  sroa_push(ops, @ssa.GlobalGet(0, @ssa.I32, t_v(1)))
  sroa_push(ops, @ssa.GlobalGet(1, @ssa.I32, t_v(2)))
  sroa_push(ops, @ssa.Const(@ssa.I32(-32), t_v(3)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(1), t_v(3), t_v(4)))
  sroa_push(ops, @ssa.GlobalSet(0, @ssa.I32, t_v(4)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(2), t_v(3), t_v(5)))
  sroa_push(ops, @ssa.GlobalSet(1, @ssa.I32, t_v(5)))
  sroa_push(ops, @ssa.GlobalSet(0, @ssa.I32, t_v(2)))
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7])
  assert_eq(t_rejected(r, "stack-sroa:base-escapes"), 1)
  assert_eq(t_error_codes(r.func), "")

  // 自分の基底の復元（global.set g0, base0）は正当な SP 更新として許可し、
  // SROA も通常どおり適用される。
  let ops2 : Array[@ssa.Op] = []
  sroa_prologue(ops2, 0, 1, 2, 3)
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.GlobalSet(0, @ssa.I32, t_v(1)))
  let g = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops2,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, sroa_cfg())
  assert_eq(t_applied(rg, "stack-sroa"), 1)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3, 4, 6, 7])
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 stack-sroa: single store->load is not counted as SROA; two unsafe-first stores are rejected" {
  // store 1 回 + load 1 回の隣接転送は SROA と数えない。
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5])
  assert_eq(t_rejected(r, "stack-sroa:insufficient-updates"), 1)
  assert_eq(t_error_codes(r.func), "")

  // store 2 回でも、最初の store の非 trap 証明（BCE/先行ガード）が無ければ
  // 最初の store を削除できず、SROA しない（load 置換も数えない）。
  let ops2 : Array[@ssa.Op] = []
  sroa_prologue(ops2, 0, 1, 2, 3)
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  let g = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops2,
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, sroa_cfg())
  // load は最初の store より後なので最初の store の先行ガードにならず、拒否。
  assert_eq(t_applied(rg, "stack-sroa"), 0)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_rejected(rg, "stack-sroa:first-store-unproven"), 1)
  assert_eq(t_error_codes(rg.func), "")

  // 先行 load が無い 2 store（最初の store が非 trap 不証明）は拒否。
  let ops3 : Array[@ssa.Op] = []
  sroa_prologue(ops3, 0, 1, 2, 3)
  sroa_push(ops3, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops3, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops3, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  let h = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops3,
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, sroa_cfg())
  assert_eq(t_applied(rh, "stack-sroa"), 0)
  assert_eq(t_positions(rh.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_rejected(rh, "stack-sroa:first-store-unproven"), 1)
  assert_eq(t_error_codes(rh.func), "")

  // 最初の store より前に同じスロットの load があれば、その成功がガードとなり
  // 2 store でも最初の store を削除できる（SROA 発火）。
  let ops4 : Array[@ssa.Op] = []
  sroa_prologue(ops4, 0, 1, 2, 3)
  sroa_push(ops4, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  sroa_push(ops4, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops4, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops4, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(5)))
  let k = t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops4,
    @ssa.Yield([t_v(4), t_v(5)]),
  )
  assert_eq(t_error_codes(k), "")
  let rk = simplify(k, sroa_cfg())
  assert_eq(t_applied(rk, "stack-sroa"), 2)
  assert_eq(t_positions(rk.func), [0, 1, 2, 3, 4, 6])
  match rk.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(4), t_v(0)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_eq(t_rejected(rk, "stack-sroa:load-before-store"), 1)
  assert_eq(t_error_codes(rk.func), "")
}

///|
test "phase19 stack-sroa: multiple fields delete intermediate stores and keep values local" {
  let ops : Array[@ssa.Op] = []
  // params: v0=valA, v1=valB, v2=valC。v3..v10 は values 配列。
  // v3 = global.get SP, v4 = -32, v5 = v3 - 32, v6..v10 = load 結果。
  sroa_prologue(ops, 0, 3, 4, 5)
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(3), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(4), t_v(3), t_v(1)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(3), t_v(6)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(4), t_v(3), t_v(7)))
  // field0 の中間 store（valB）→ 最後の store（valC）。
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(3), t_v(1)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(3), t_v(8)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(3), t_v(2)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(3), t_v(9)))
  // field1 の中間 store（valA）→ 最後の store（valC）。
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(4), t_v(3), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(4), t_v(3), t_v(2)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(4), t_v(3), t_v(10)))
  let f = t_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    ops,
    @ssa.Yield([t_v(6), t_v(7), t_v(8), t_v(9), t_v(10)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // 削除: field0 pos8, field1 pos12 の 2 store。置換: 5 load。合計 7。
  assert_eq(t_applied(r, "stack-sroa"), 7)
  // 残るのは prologue(0..3)、field0 の最初/最後(4,10)、field1 の最初/最後(5,13)。
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 10, 13])
  match r.func.body.term {
    @ssa.Yield(args) =>
      assert_eq(args, [t_v(0), t_v(1), t_v(1), t_v(2), t_v(2)])
    _ => abort("stack-sroa: expected Yield")
  }
  // 最後の store が書き戻しとして残り、中間 store が消えている。
  let dump = t_dump(r.func)
  assert_true(dump.contains("store i32.store value=v2 addr=v3 offset=0"))
  assert_true(dump.contains("store i32.store value=v2 addr=v3 offset=4"))
  // SP 更新は残る。
  assert_true(dump.contains("global.set 0 value=v5"))
}

///|
test "phase19 stack-sroa: adjacent slots are separate; 1-byte overlap and width mismatch conflict" {
  // offset 0 と 3 の i32 スロットは 1 バイト重複 → 両方昇格しない。
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(3), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([t_v(4)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6])
  assert_eq(t_rejected(r, "stack-sroa:overlap-conflict"), 3)
  assert_eq(t_error_codes(r.func), "")

  // offset 0 の i32 と i64 は幅違いで同じ開始 → 衝突。
  let ops2 : Array[@ssa.Op] = []
  sroa_prologue(ops2, 0, 2, 3, 4)
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(2), t_v(0)))
  sroa_push(ops2, @ssa.Store(@ssa.I64Store, sroa_memarg(0), t_v(2), t_v(1)))
  sroa_push(ops2, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(2), t_v(5)))
  let g = t_func(
    [@ssa.I32, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops2,
    @ssa.Yield([t_v(5)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, sroa_cfg())
  assert_eq(t_applied(rg, "stack-sroa"), 0)
  assert_eq(t_rejected(rg, "stack-sroa:overlap-conflict"), 3)
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 stack-sroa: unknown pointer access (different base, same address) is a barrier" {
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  // v0 は任意ポインタ（フレーム基底ではない）。同じ実効アドレスになり得るが
  // 非別名とはみなさない。
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(0), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(0), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7, 8])
  assert_eq(t_rejected(r, "stack-sroa:unknown-access"), 2)
  assert_eq(t_rejected(r, "stack-sroa:insufficient-updates"), 3)
  assert_eq(t_error_codes(r.func), "")
}

///|
test "phase19 stack-sroa: add/sub constant chains and wrap normalize to the same slot; unaligned slots work" {
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Const(@ssa.I32(-4), t_v(4)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Add, t_v(1), t_v(4), t_v(5)))
  sroa_push(ops, @ssa.Const(@ssa.I32(4), t_v(6)))
  sroa_push(ops, @ssa.Const(@ssa.I32(8), t_v(7)))
  sroa_push(ops, @ssa.Bin(@ssa.I32Sub, t_v(1), t_v(7), t_v(8)))
  // 3 通りの書き方で実効アドレスはすべて frame base + 0。
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(4), t_v(5), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(8), t_v(8), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(9)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(4), t_v(5), t_v(10)))
  let f = t_func(
    [@ssa.I32],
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
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    ops,
    @ssa.Yield([t_v(9), t_v(10)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // 中間 store pos10 の削除 1 + load 置換 2。
  assert_eq(t_applied(r, "stack-sroa"), 3)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(0), t_v(0)])
    _ => abort("stack-sroa: expected Yield")
  }

  // 未整列スロット（offset 1, align 0）も通常の線形メモリなので昇格できる。
  let ops2 : Array[@ssa.Op] = []
  sroa_prologue(ops2, 0, 1, 2, 3)
  let unaligned : @ssa.MemArg = { align: 0, offset: 1, }
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, unaligned, t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, unaligned, t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Store(@ssa.I32Store, unaligned, t_v(1), t_v(0)))
  sroa_push(ops2, @ssa.Load(@ssa.I32Load, unaligned, t_v(1), t_v(4)))
  sroa_push(ops2, @ssa.Load(@ssa.I32Load, unaligned, t_v(1), t_v(5)))
  let g = t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops2,
    @ssa.Yield([t_v(4), t_v(5)]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, sroa_cfg())
  assert_eq(t_applied(rg, "stack-sroa"), 3)
  assert_eq(t_positions(rg.func), [0, 1, 2, 3, 4, 6])
  match rg.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(0), t_v(0)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_eq(t_error_codes(rg.func), "")
}

///|
test "phase19 stack-sroa: load before first store reads initial memory and is not zeroed" {
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(4)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(5)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(6)))
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([t_v(4), t_v(5), t_v(6)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // 最初の load pos4 は残り、v4 のまま。store pos5, pos7 が削除され、load 2 件置換。
  assert_eq(t_applied(r, "stack-sroa"), 4)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 8])
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(4), t_v(0), t_v(0)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_eq(t_rejected(r, "stack-sroa:load-before-store"), 1)
  let dump = t_dump(r.func)
  // 初期読取りは i32.load のまま（ゼロ定数に置き換わらない）。
  assert_true(dump.contains("v4 = i32.load"))
}

///|
test "phase19 stack-sroa: mid-trap keeps the last store before the trap and final writeback" {
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  // trap し得る未知ポインタ load の前に 3 store、後に 3 store。
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(0), t_v(4)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Load(@ssa.I32Load, sroa_memarg(0), t_v(1), t_v(5)))
  let f = t_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([t_v(4), t_v(5)]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // 前半: pos5 削除、pos4/pos6 保持。後半: pos8,pos9 削除、pos10 保持。load pos11 置換。
  assert_eq(t_applied(r, "stack-sroa"), 4)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 6, 7, 10])
  // trap 直前の最後の store pos6 と、trap し得る load pos7 が残る。
  assert_true(t_positions(r.func).contains(6))
  assert_true(t_positions(r.func).contains(7))
  assert_true(t_positions(r.func).contains(10))
  match r.func.body.term {
    @ssa.Yield(args) => assert_eq(args, [t_v(4), t_v(0)])
    _ => abort("stack-sroa: expected Yield")
  }
  assert_eq(t_rejected(r, "stack-sroa:unknown-access"), 1)
}

///|
test "phase19 stack-sroa: control-flow boundary keeps writeback before Block and optimizes children separately" {
  let child = t_region(Some(t_l(0)), [], [], [], 0, 0, [], @ssa.Yield([]))
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Block([], child, []))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_error_codes(r.func), "")
  // 前半: pos5 削除、pos4/pos6 保持（Block の前に書き戻し）。後半: pos8,pos9 削除、pos10 保持。
  assert_eq(t_applied(r, "stack-sroa"), 3)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4, 6, 7, 10])
  assert_eq(t_rejected(r, "stack-sroa:control"), 1)
}

///|
test "phase19 stack-sroa: base escape rejects, no frame base rejects, shared memory rejects" {
  // フレーム基底を store 値としてメモリへ保存 → エスケープ。
  let ops : Array[@ssa.Op] = []
  sroa_prologue(ops, 0, 1, 2, 3)
  sroa_push(ops, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(1)))
  let f = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_positions(r.func), [0, 1, 2, 3, 4])
  assert_eq(t_rejected(r, "stack-sroa:base-escapes"), 1)
  assert_eq(t_error_codes(r.func), "")

  // SP パターンが無ければフレーム基底なし。
  let g = t_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [t_op(0, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(0), t_v(1)))],
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(g), "")
  let rg = simplify(g, sroa_cfg())
  assert_eq(t_applied(rg, "stack-sroa"), 0)
  assert_eq(t_rejected(rg, "stack-sroa:no-frame-base"), 1)
  assert_eq(t_positions(rg.func), [0])

  // 共有メモリでは拒否。
  let ops3 : Array[@ssa.Op] = []
  sroa_prologue(ops3, 0, 1, 2, 3)
  sroa_push(ops3, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops3, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  sroa_push(ops3, @ssa.Store(@ssa.I32Store, sroa_memarg(0), t_v(1), t_v(0)))
  let h = t_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    ops3,
    @ssa.Yield([]),
  )
  assert_eq(t_error_codes(h), "")
  let rh = simplify(h, { ..sroa_cfg(), mem_shared: true, })
  assert_eq(t_applied(rh, "stack-sroa"), 0)
  assert_eq(t_rejected(rh, "stack-sroa:shared-memory"), 1)
  assert_eq(t_positions(rh.func), [0, 1, 2, 3, 4, 5, 6])
}

///|
test "phase19 stack-sroa: candidate limit rejects oversized regions" {
  let ops : Array[@ssa.Op] = []
  let values : Array[@ssa.SType] = [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32]
  // v0=value param, v1=base, v2=-32, v3=newsp。v4.. は load 出力。
  sroa_prologue(ops, 0, 1, 2, 3)
  for i in 0..<260 {
    values.push(@ssa.I32)
    sroa_push(
      ops,
      @ssa.Load(@ssa.I32Load, sroa_memarg(i * 4), t_v(1), t_v(4 + i)),
    )
  }
  let f = t_func([@ssa.I32], [@ssa.I32], values, ops, @ssa.Yield([t_v(263)]))
  assert_eq(t_error_codes(f), "")
  let r = simplify(f, sroa_cfg())
  assert_eq(t_applied(r, "stack-sroa"), 0)
  assert_eq(t_rejected(r, "stack-sroa:candidate-limit"), 1)
  assert_eq(t_positions(r.func).length(), 264)
  assert_eq(t_error_codes(r.func), "")
}
