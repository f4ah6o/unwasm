///|
/// Phase 8: atomic 67 命令の strict SSA whitebox テスト。
/// 対象: `types.mbt`（AtomicShape / AtomicRmwOp / AtomicWaitKind / OpKind / 効果）、
/// `builder.mbt`（構築 API・memarg align）、`verify.mbt`（型・align・効果順序）、
/// `dump.mbt`（決定的 dump 形式）。
/// 契約は `docs/ssa/memory-effects.md` §11 と `docs/ssa/design.md` §12.28。

///|
fn a8_memarg(align : Int32, offset : Int32) -> MemArg {
  { align, offset, }
}

///|
/// 7 つの atomic shape（67 命令を覆う）。
fn a8_shapes() -> Array[AtomicShape] {
  [
    AtomicI32,
    AtomicI64,
    AtomicI32_8U,
    AtomicI32_16U,
    AtomicI64_8U,
    AtomicI64_16U,
    AtomicI64_32U,
  ]
}

///|
/// 6 つの RMW 演算（xchg を含む。cmpxchg は別系統）。
fn a8_rmw_ops() -> Array[AtomicRmwOp] {
  [RmwAdd, RmwSub, RmwAnd, RmwOr, RmwXor, RmwXchg]
}

///|
fn a8_wait_kinds() -> Array[AtomicWaitKind] {
  [Wait32, Wait64]
}

///|
/// 67 命令の wasm mnemonic を独立表として列挙する（メソッド実装の取り違え検出）。
fn a8_all_mnemonics() -> Array[String] {
  let out : Array[String] = [
    "i32.atomic.load", "i64.atomic.load", "i32.atomic.load8_u", "i32.atomic.load16_u",
    "i64.atomic.load8_u", "i64.atomic.load16_u", "i64.atomic.load32_u", "i32.atomic.store",
    "i64.atomic.store", "i32.atomic.store8", "i32.atomic.store16", "i64.atomic.store8",
    "i64.atomic.store16", "i64.atomic.store32",
  ]
  for op_name in ["add", "sub", "and", "or", "xor", "xchg"] {
    out.push("i32.atomic.rmw." + op_name)
    out.push("i64.atomic.rmw." + op_name)
    out.push("i32.atomic.rmw8." + op_name + "_u")
    out.push("i32.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw8." + op_name + "_u")
    out.push("i64.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw32." + op_name + "_u")
  }
  out.push("i32.atomic.rmw.cmpxchg")
  out.push("i64.atomic.rmw.cmpxchg")
  out.push("i32.atomic.rmw8.cmpxchg_u")
  out.push("i32.atomic.rmw16.cmpxchg_u")
  out.push("i64.atomic.rmw8.cmpxchg_u")
  out.push("i64.atomic.rmw16.cmpxchg_u")
  out.push("i64.atomic.rmw32.cmpxchg_u")
  out.push("memory.atomic.wait32")
  out.push("memory.atomic.wait64")
  out.push("memory.atomic.notify")
  out.push("atomic.fence")
  out
}

///|
/// 生成された 67 mnemonic と独立表が完全一致（件数・一意性・全件）すること。
test "phase8 atomic: all 67 commands are covered with unique mnemonics" {
  let generated : Array[String] = []
  for shape in a8_shapes() {
    generated.push(shape.load_mnemonic())
    generated.push(shape.store_mnemonic())
    generated.push(shape.cmpxchg_mnemonic())
    for op in a8_rmw_ops() {
      generated.push(shape.rmw_mnemonic(op))
    }
  }
  for kind in a8_wait_kinds() {
    generated.push(kind.mnemonic())
  }
  generated.push("memory.atomic.notify")
  generated.push("atomic.fence")
  assert_eq(generated.length(), 67)
  let expected = a8_all_mnemonics()
  assert_eq(expected.length(), 67)
  // 集合一致（生成側に重複・欠落がないこと）。
  for m in expected {
    let mut found = false
    for g in generated {
      if g == m {
        found = true
      }
    }
    assert_true(found)
  }
  // 生成側の一意性。
  for i, a in generated {
    for j, b in generated {
      if i != j {
        assert_true(a != b)
      }
    }
  }
}

///|
/// 形状の幅・結果型・自然アラインメント指数・Runtime メソッド名の対応表。
test "phase8 atomic: shape metadata width/type/alignment/methods" {
  let cases : Array[(AtomicShape, Int32, SType, Int32, String, String)] = [
    (AtomicI32, 4, I32, 2, "atomic_load_i32", "atomic_store_i32"),
    (AtomicI64, 8, I64, 3, "atomic_load_i64", "atomic_store_i64"),
    (AtomicI32_8U, 1, I32, 0, "atomic_load_i8_u", "atomic_store_8"),
    (AtomicI32_16U, 2, I32, 1, "atomic_load_i16_u", "atomic_store_16"),
    (AtomicI64_8U, 1, I64, 0, "atomic_load_i64_8_u", "atomic_store_8"),
    (AtomicI64_16U, 2, I64, 1, "atomic_load_i64_16_u", "atomic_store_16"),
    (AtomicI64_32U, 4, I64, 2, "atomic_load_i64_32_u", "atomic_store_i32"),
  ]
  for entry in cases {
    let (shape, width, ty, align, load_method, store_method) = entry
    assert_eq(shape.width(), width)
    assert_eq(shape.result_type(), ty)
    assert_eq(shape.align_exp(), align)
    assert_eq(shape.load_method(), load_method)
    assert_eq(shape.store_method(), store_method)
  }
  // RMW / cmpxchg の Runtime メソッド名（Legacy emitter と 1:1）。
  assert_eq(AtomicI32.rmw_method(RmwAdd), "atomic_rmw_add_i32")
  assert_eq(AtomicI64.rmw_method(RmwSub), "atomic_rmw_sub_i64")
  assert_eq(AtomicI32_8U.rmw_method(RmwXchg), "atomic_rmw8_xchg_u")
  assert_eq(AtomicI32_16U.rmw_method(RmwAnd), "atomic_rmw16_and_u")
  assert_eq(AtomicI64_32U.rmw_method(RmwXor), "atomic_rmw32_xor_u")
  assert_eq(AtomicI64_16U.rmw_method(RmwOr), "atomic_rmw16_or_u")
  assert_eq(AtomicI32.cmpxchg_method(), "atomic_rmw_cmpxchg_i32")
  assert_eq(AtomicI64.cmpxchg_method(), "atomic_rmw_cmpxchg_i64")
  assert_eq(AtomicI32_8U.cmpxchg_method(), "atomic_rmw8_cmpxchg_u")
  assert_eq(AtomicI32_16U.cmpxchg_method(), "atomic_rmw16_cmpxchg_u")
  assert_eq(AtomicI64_8U.cmpxchg_method(), "atomic_rmw8_cmpxchg_u")
  assert_eq(AtomicI64_16U.cmpxchg_method(), "atomic_rmw16_cmpxchg_u")
  assert_eq(AtomicI64_32U.cmpxchg_method(), "atomic_rmw32_cmpxchg_u")
  // i64 sub-width の変換規則（Legacy の i64_subword / to_int と一致）。
  assert_true(AtomicI64_8U.is_i64_subword())
  assert_true(AtomicI64_16U.is_i64_subword())
  assert_true(!AtomicI64_32U.is_i64_subword())
  assert_true(!AtomicI32_8U.is_i64_subword())
  assert_true(AtomicI64_8U.store_needs_to_int())
  assert_true(AtomicI64_16U.store_needs_to_int())
  assert_true(AtomicI64_32U.store_needs_to_int())
  assert_true(!AtomicI32_8U.store_needs_to_int())
  assert_true(!AtomicI64.store_needs_to_int())
  // wait 種別のメタデータ。
  assert_eq(Wait32.mnemonic(), "memory.atomic.wait32")
  assert_eq(Wait64.mnemonic(), "memory.atomic.wait64")
  assert_eq(Wait32.runtime_method(), "atomic_wait32")
  assert_eq(Wait64.runtime_method(), "atomic_wait64")
  assert_eq(Wait32.expected_type(), I32)
  assert_eq(Wait64.expected_type(), I64)
  assert_eq(Wait32.width(), 4)
  assert_eq(Wait64.width(), 8)
  assert_eq(Wait32.align_exp(), 2)
  assert_eq(Wait64.align_exp(), 3)
}

///|
/// 全 7 形状の atomic load を Builder で構築し、Verifier と dump を通す。
test "phase8 atomic builder/verify/dump: all 7 atomic loads" {
  for shape in a8_shapes() {
    let ma = a8_memarg(shape.align_exp(), 12)
    let b = Builder::new([I32], [shape.result_type()], [])
    b.local_get(0)
    let out = b.atomic_load(shape, ma)
    b.fallthrough()
    let f = b.finish()
    expect_verify_ok(f, "phase8-load-" + shape.load_mnemonic())
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      AtomicLoad(got_shape, got_ma, addr, got_out) => {
        assert_eq(got_shape, shape)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(got_out.index, out.index)
      }
      _ => abort("phase8 load: expected AtomicLoad op")
    }
    let text = dump(f)
    let expected_frag = shape.load_mnemonic() +
      " offset=12 align=" +
      shape.align_exp().to_string() +
      " addr=v0 : " +
      (if shape.result_type() == I32 { "i32" } else { "i64" })
    assert_true(text.contains(expected_frag))
  }
}

///|
/// 全 7 形状の atomic store。addr → val のスタック順（val を先に pop）を確認。
test "phase8 atomic builder/verify/dump: all 7 atomic stores" {
  for shape in a8_shapes() {
    let ma = a8_memarg(shape.align_exp(), 16)
    let b = Builder::new([I32], [], [])
    b.local_get(0) // addr
    match shape.result_type() {
      I32 => b.const_i32(7)
      I64 => b.const_i64(0x1122334455667788L)
      _ => abort("phase8 store: unexpected value type")
    }
    b.atomic_store(shape, ma)
    b.fallthrough()
    let f = b.finish()
    expect_verify_ok(f, "phase8-store-" + shape.store_mnemonic())
    assert_eq(f.body.ops.length(), 2)
    match f.body.ops[1].kind {
      AtomicStore(got_shape, got_ma, addr, val) => {
        assert_eq(got_shape, shape)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(val.index, 1)
      }
      _ => abort("phase8 store: expected AtomicStore op")
    }
    let text = dump(f)
    let expected_frag = "store " +
      shape.store_mnemonic() +
      " value=v1 addr=v0 offset=16 align=" +
      shape.align_exp().to_string()
    assert_true(text.contains(expected_frag))
  }
}

///|
/// 全 42 RMW（6 演算 × 7 形状）。結果（旧値）を push し、val/out の型を検証する。
test "phase8 atomic builder/verify/dump: all 42 atomic RMW ops" {
  let mut count = 0
  for op in a8_rmw_ops() {
    for shape in a8_shapes() {
      count += 1
      let ma = a8_memarg(shape.align_exp(), 4)
      let b = Builder::new([I32], [shape.result_type()], [])
      b.local_get(0) // addr
      match shape.result_type() {
        I32 => b.const_i32(3)
        I64 => b.const_i64(3L)
        _ => abort("phase8 rmw: unexpected value type")
      }
      let out = b.atomic_rmw(op, shape, ma)
      b.fallthrough()
      let f = b.finish()
      expect_verify_ok(f, "phase8-rmw-" + shape.rmw_mnemonic(op))
      assert_eq(f.body.ops.length(), 2)
      match f.body.ops[1].kind {
        AtomicRmw(got_op, got_shape, got_ma, addr, val, got_out) => {
          assert_eq(got_op, op)
          assert_eq(got_shape, shape)
          assert_eq(got_ma, ma)
          assert_eq(addr.index, 0)
          assert_eq(val.index, 1)
          assert_eq(got_out.index, out.index)
        }
        _ => abort("phase8 rmw: expected AtomicRmw op")
      }
      let expected_frag = shape.rmw_mnemonic(op) +
        " offset=4 align=" +
        shape.align_exp().to_string() +
        " addr=v0, v1 : " +
        (if shape.result_type() == I32 { "i32" } else { "i64" })
      assert_true(dump(f).contains(expected_frag))
    }
  }
  assert_eq(count, 42)
}

///|
/// 全 7 cmpxchg。スタック順 `[addr, expected, replacement]` と dump 形式を確認。
test "phase8 atomic builder/verify/dump: all 7 atomic cmpxchg ops" {
  for shape in a8_shapes() {
    let ma = a8_memarg(shape.align_exp(), 8)
    let ty = shape.result_type()
    let b = Builder::new([I32, ty, ty], [ty], [])
    b.local_get(0)
    b.local_get(1)
    b.local_get(2)
    let out = b.atomic_cmpxchg(shape, ma)
    b.fallthrough()
    let f = b.finish()
    expect_verify_ok(f, "phase8-cmpxchg-" + shape.cmpxchg_mnemonic())
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      AtomicCmpxchg(got_shape, got_ma, addr, expected, replacement, got_out) => {
        assert_eq(got_shape, shape)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(expected.index, 1)
        assert_eq(replacement.index, 2)
        assert_eq(got_out.index, out.index)
      }
      _ => abort("phase8 cmpxchg: expected AtomicCmpxchg op")
    }
    let expected_frag = shape.cmpxchg_mnemonic() +
      " offset=8 align=" +
      shape.align_exp().to_string() +
      " addr=v0, expected=v1, replacement=v2 : " +
      (if ty == I32 { "i32" } else { "i64" })
    assert_true(dump(f).contains(expected_frag))
  }
}

///|
/// wait32 / wait64 と notify。引数型（wait32 expected=i32 / wait64=i64、
/// timeout=i64）と address/count= i32、出力 i32、dump 形式を確認。
test "phase8 atomic builder/verify/dump: wait32/wait64 and notify" {
  for kind in a8_wait_kinds() {
    let ma = a8_memarg(kind.align_exp(), 0)
    let b = Builder::new([I32, kind.expected_type(), I64], [I32], [])
    b.local_get(0)
    b.local_get(1)
    b.local_get(2)
    let out = b.atomic_wait(kind, ma)
    b.fallthrough()
    let f = b.finish()
    expect_verify_ok(f, "phase8-" + kind.mnemonic())
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      AtomicWait(got_kind, got_ma, addr, expected, timeout, got_out) => {
        assert_eq(got_kind, kind)
        assert_eq(got_ma, ma)
        assert_eq(addr.index, 0)
        assert_eq(expected.index, 1)
        assert_eq(timeout.index, 2)
        assert_eq(got_out.index, out.index)
      }
      _ => abort("phase8 wait: expected AtomicWait op")
    }
    let expected_frag = kind.mnemonic() +
      " offset=0 align=" +
      kind.align_exp().to_string() +
      " addr=v0, expected=v1, timeout=v2 : i32"
    assert_true(dump(f).contains(expected_frag))
  }
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  let out = b.atomic_notify(a8_memarg(2, 24))
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "phase8-notify")
  match f.body.ops[0].kind {
    AtomicNotify(ma, addr, count, got_out) => {
      assert_eq(ma, a8_memarg(2, 24))
      assert_eq(addr.index, 0)
      assert_eq(count.index, 1)
      assert_eq(got_out.index, out.index)
    }
    _ => abort("phase8 notify: expected AtomicNotify op")
  }
  assert_true(
    dump(f).contains(
      "v2 = memory.atomic.notify offset=24 align=2 addr=v0, count=v1 : i32",
    ),
  )
}

///|
/// atomic.fence はスタック効果なし（既存の値を消費せず、結果も push しない）。
test "phase8 atomic builder/verify/dump: atomic.fence has no stack effect" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.atomic_fence()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "phase8-fence-stack")
  assert_eq(f.body.ops.length(), 1)
  match f.body.ops[0].kind {
    AtomicFence => ()
    _ => abort("phase8 fence: expected AtomicFence op")
  }
  assert_eq(
    dump(f),
    "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  atomic.fence\n  yield v0\n",
  )
}

///|
/// 代表 dump golden（load / store / rmw / cmpxchg / wait / notify / fence の行形式）。
test "phase8 dump: deterministic line formats for all atomic families" {
  let b = Builder::new([], [], [])
  b.const_i32(0) // v0
  let _ = b.atomic_load(AtomicI32, a8_memarg(2, 4)) // v1
  b.const_i32(0)
  b.const_i32(9)
  b.atomic_store(AtomicI32_16U, a8_memarg(1, 2))
  b.const_i32(0)
  b.const_i32(1)
  let _ = b.atomic_rmw(RmwAdd, AtomicI32_8U, a8_memarg(0, 1))
  b.const_i32(0)
  b.const_i32(2)
  b.const_i32(3)
  let _ = b.atomic_cmpxchg(AtomicI32, a8_memarg(2, 0))
  b.const_i32(0)
  b.const_i32(0)
  b.const_i64(100L)
  let _ = b.atomic_wait(Wait32, a8_memarg(2, 0))
  b.const_i32(0)
  b.const_i32(1)
  let _ = b.atomic_notify(a8_memarg(2, 0))
  b.atomic_fence()
  b.fallthrough()
  let f = b.finish()
  expect_verify_ok(f, "phase8-dump-golden")
  let text = dump(f)
  assert_true(
    text.contains("v1 = i32.atomic.load offset=4 align=2 addr=v0 : i32\n"),
  )
  assert_true(
    text.contains(
      "store i32.atomic.store16 value=v3 addr=v2 offset=2 align=1\n",
    ),
  )
  assert_true(
    text.contains(
      "v6 = i32.atomic.rmw8.add_u offset=1 align=0 addr=v4, v5 : i32\n",
    ),
  )
  assert_true(
    text.contains(
      "v10 = i32.atomic.rmw.cmpxchg offset=0 align=2 addr=v7, expected=v8, replacement=v9 : i32\n",
    ),
  )
  assert_true(
    text.contains(
      "v14 = memory.atomic.wait32 offset=0 align=2 addr=v11, expected=v12, timeout=v13 : i32\n",
    ),
  )
  assert_true(
    text.contains(
      "v17 = memory.atomic.notify offset=0 align=2 addr=v15, count=v16 : i32\n",
    ),
  )
  assert_true(text.contains("  atomic.fence\n"))
}

///|
/// 効果フラグ: atomic 67 命令は sync=true・orders_ops=true。family ごとの
/// trap / mem-r / mem-w / reenter を検証する。
test "phase8 atomic op_effect: sync/order and family flags" {
  let ma = a8_memarg(2, 0)
  for shape in a8_shapes() {
    let e = op_effect(AtomicLoad(shape, ma, t_v(0), t_v(1)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(!e.host_reentry)
    assert_true(e.sync)
    assert_true(e.orders_ops())
    assert_true(!e.nan)
    let e = op_effect(AtomicStore(shape, ma, t_v(0), t_v(1)))
    assert_true(e.may_trap)
    assert_true(!e.reads_memory)
    assert_true(e.writes_memory)
    assert_true(!e.host_reentry)
    assert_true(e.sync)
    assert_true(e.orders_ops())
    let e = op_effect(AtomicRmw(RmwAdd, shape, ma, t_v(0), t_v(1), t_v(2)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(e.writes_memory)
    assert_true(!e.host_reentry)
    assert_true(e.sync)
    assert_true(e.orders_ops())
    let e = op_effect(AtomicCmpxchg(shape, ma, t_v(0), t_v(1), t_v(2), t_v(3)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(e.writes_memory)
    assert_true(!e.host_reentry)
    assert_true(e.sync)
    assert_true(e.orders_ops())
  }
  for kind in a8_wait_kinds() {
    let e = op_effect(AtomicWait(kind, ma, t_v(0), t_v(1), t_v(2), t_v(3)))
    assert_true(e.may_trap)
    assert_true(e.reads_memory)
    assert_true(!e.writes_memory)
    assert_true(e.host_reentry)
    assert_true(e.sync)
    assert_true(e.orders_ops())
  }
  let notify = op_effect(AtomicNotify(ma, t_v(0), t_v(1), t_v(2)))
  assert_true(notify.may_trap)
  assert_true(notify.reads_memory)
  assert_true(!notify.writes_memory)
  assert_true(notify.host_reentry)
  assert_true(notify.sync)
  assert_true(notify.orders_ops())
  // fence は trap / メモリ操作 / reenter を持たず sync のみ。
  let fence = op_effect(AtomicFence)
  assert_true(!fence.may_trap)
  assert_true(!fence.reads_memory)
  assert_true(!fence.writes_memory)
  assert_true(!fence.host_reentry)
  assert_true(fence.sync)
  assert_true(fence.orders_ops())
}

///|
/// Builder は atomic 命令の memarg align が自然アラインメントに一致しない
/// 場合に E_SSA_BUILD_TYPE_MISMATCH で拒否する（過大・過小の両方）。
test "phase8 atomic builder rejects non-natural alignment" {
  expect_build_error(TypeMismatch, "atomic load align high", fn() raise BuildError {
    let b = Builder::new([I32], [I32], [])
    b.local_get(0)
    let _ = b.atomic_load(AtomicI32, a8_memarg(3, 0))
  })
  expect_build_error(TypeMismatch, "atomic load align low", fn() raise BuildError {
    let b = Builder::new([I32], [I32], [])
    b.local_get(0)
    let _ = b.atomic_load(AtomicI32, a8_memarg(1, 0))
  })
  expect_build_error(TypeMismatch, "atomic store align low", fn() raise BuildError {
    let b = Builder::new([I32], [], [])
    b.local_get(0)
    b.const_i32(1)
    b.atomic_store(AtomicI32, a8_memarg(1, 0))
  })
  expect_build_error(TypeMismatch, "atomic rmw align high", fn() raise BuildError {
    let b = Builder::new([I32], [I32], [])
    b.local_get(0)
    b.const_i32(1)
    let _ = b.atomic_rmw(RmwAdd, AtomicI32, a8_memarg(3, 0))
  })
  expect_build_error(TypeMismatch, "atomic cmpxchg align low", fn() raise BuildError {
    let b = Builder::new([I32], [I32], [])
    b.local_get(0)
    b.const_i32(1)
    b.const_i32(2)
    let _ = b.atomic_cmpxchg(AtomicI32, a8_memarg(1, 0))
  })
  expect_build_error(TypeMismatch, "atomic wait align low", fn() raise BuildError {
    let b = Builder::new([I32, I32, I64], [I32], [])
    b.local_get(0)
    b.local_get(1)
    b.local_get(2)
    let _ = b.atomic_wait(Wait32, a8_memarg(1, 0))
  })
  expect_build_error(TypeMismatch, "atomic wait64 align high", fn() raise BuildError {
    let b = Builder::new([I32, I64, I64], [I32], [])
    b.local_get(0)
    b.local_get(1)
    b.local_get(2)
    let _ = b.atomic_wait(Wait64, a8_memarg(4, 0))
  })
  expect_build_error(TypeMismatch, "atomic notify align high", fn() raise BuildError {
    let b = Builder::new([I32, I32], [I32], [])
    b.local_get(0)
    b.local_get(1)
    let _ = b.atomic_notify(a8_memarg(3, 0))
  })
}

///|
/// Verifier は手組み IR の atomic 型・align 違反を検出する。
test "phase8 atomic verify: types and alignment" {
  // 1. load: address が i32 でない。
  let f = t_func(
    [I64],
    [],
    [I64, I32],
    t_body(
      [],
      [t_op(0, AtomicLoad(AtomicI32, a8_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("i32.atomic.load addr"))
  // 2. load: 出力型が shape の結果型でない。
  let f = t_func(
    [I32],
    [],
    [I32, I64],
    t_body(
      [],
      [t_op(0, AtomicLoad(AtomicI32, a8_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("i32.atomic.load"))
  // 3. load: align 不一致（過小・過大とも）。
  for bad_align in [0, 1, 3] {
    let f = t_func(
      [I32],
      [],
      [I32, I32],
      t_body(
        [],
        [
          t_op(
            0,
            AtomicLoad(AtomicI32, a8_memarg(bad_align, 0), t_v(0), t_v(1)),
          ),
        ],
        Yield([]),
      ),
    )
    let errors = verify(f)
    assert_true(errors.length() > 0)
    assert_eq(errors[0].code, TypeMismatch)
    assert_true(errors[0].message.contains("must equal natural alignment 2"))
  }
  // 4. store: 値型が shape の結果型でない。
  let f = t_func(
    [I32, I64],
    [],
    [I32, I64],
    t_body(
      [],
      [t_op(0, AtomicStore(AtomicI32, a8_memarg(2, 0), t_v(0), t_v(1)))],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("i32.atomic.store value"))
  // 5. RMW: value の型。
  let f = t_func(
    [I32, I32],
    [],
    [I32, I32, I64],
    t_body(
      [],
      [
        t_op(
          0,
          AtomicRmw(RmwAnd, AtomicI64, a8_memarg(3, 0), t_v(0), t_v(1), t_v(2)),
        ),
      ],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("i64.atomic.rmw.and value"))
  // 6. cmpxchg: align と replacement の型。
  let f = t_func(
    [I32, I32, I32],
    [],
    [I32, I32, I32, I32],
    t_body(
      [],
      [
        t_op(
          0,
          AtomicCmpxchg(
            AtomicI32,
            a8_memarg(1, 0),
            t_v(0),
            t_v(1),
            t_v(2),
            t_v(3),
          ),
        ),
      ],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("must equal natural alignment 2"))
  let f = t_func(
    [I32, I32, I64],
    [],
    [I32, I32, I64, I32],
    t_body(
      [],
      [
        t_op(
          0,
          AtomicCmpxchg(
            AtomicI32,
            a8_memarg(2, 0),
            t_v(0),
            t_v(1),
            t_v(2),
            t_v(3),
          ),
        ),
      ],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("replacement"))
  // 7. wait64: expected は i64、timeout は i64、out は i32。
  let f = t_func(
    [I32, I32, I32],
    [],
    [I32, I32, I32, I64],
    t_body(
      [],
      [
        t_op(
          0,
          AtomicWait(Wait64, a8_memarg(3, 0), t_v(0), t_v(1), t_v(2), t_v(3)),
        ),
      ],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("memory.atomic.wait64 expected"))
  // 8. notify: count は i32、align は 2。
  let f = t_func(
    [I32, I64],
    [],
    [I32, I64, I32],
    t_body(
      [],
      [t_op(0, AtomicNotify(a8_memarg(2, 0), t_v(0), t_v(1), t_v(2)))],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("memory.atomic.notify count"))
  let f = t_func(
    [I32, I32],
    [],
    [I32, I32, I32],
    t_body(
      [],
      [t_op(0, AtomicNotify(a8_memarg(1, 0), t_v(0), t_v(1), t_v(2)))],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  assert_eq(errors[0].code, TypeMismatch)
  assert_true(errors[0].message.contains("must equal natural alignment 2"))
}

///|
/// 効果順序: atomic 命令は pos が狭義単調でないと E_SSA_EFFECT_ORDER。
/// fence も sync 効果を持つため順序固定対象。
test "phase8 atomic verify: effect order includes fence and atomics" {
  let f = t_func(
    [],
    [],
    [I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(0), t_v(0))),
        t_op(5, AtomicLoad(AtomicI32, a8_memarg(2, 0), t_v(0), t_v(1))),
        t_op(6, AtomicFence),
      ],
      Yield([]),
    ),
  )
  expect_verify_ok(f, "phase8-atomic-order-fence")
  let f = t_func(
    [],
    [],
    [I32, I32],
    t_body(
      [],
      [
        t_op(0, Const(I32(0), t_v(0))),
        t_op(5, AtomicFence),
        t_op(3, AtomicLoad(AtomicI32, a8_memarg(2, 0), t_v(0), t_v(1))),
      ],
      Yield([]),
    ),
  )
  let errors = verify(f)
  assert_true(errors.length() > 0)
  let mut saw_effect_order = false
  for e in errors {
    if e.code == EffectOrder {
      saw_effect_order = true
    }
  }
  assert_true(saw_effect_order)
}
