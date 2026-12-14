///|
/// Phase 3: 構造化制御を含む dump（design §7.4 スキーマ v1 の追加行）。
/// 平坦行（Phase 1/2a）の byte 一致は dump_wbtest.mbt が担保する。

///|
test "dump S01 stateful loop golden with vp/vr and continue arguments" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [], [0])
  b.loop_([], [I32])
  b.const_i32(1)
  b.br_if(0)
  b.const_i32(5)
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  assert_eq(
    dump(f),
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  op pos=0 loop entry=[v0] out=[v4, v5]\n" +
    "    region label=L0 params=[i32 : v1] results=[i32 : v3, i32 : v1] vp=0 vr=1\n" +
    "      v2 = const 1 : i32\n" +
    "      op pos=2 br_if cond=v2 target=L0 args=[v1]\n" +
    "      v3 = const 5 : i32\n" +
    "      yield v3, v1\n" +
    "  yield v4\n",
  )
}

///|
test "dump S02 multi-value block prints both result values" {
  let b = Builder::new([], [I32, I64], [])
  b.block([], [I32, I64])
  b.const_i32(1)
  b.const_i64(2L)
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  assert_eq(
    dump(f),
    "func params=[] results=[i32, i64] locals=[]\n" +
    "  op pos=0 block entry=[] out=[v2, v3]\n" +
    "    region label=L0 params=[] results=[i32 : v0, i64 : v1]\n" +
    "      v0 = const 1 : i32\n" +
    "      v1 = const 2L : i64\n" +
    "      yield v0, v1\n" +
    "  yield v2, v3\n",
  )
  // 状態を持たない関数の region 行には vp=/vr= を付けない。
  assert_false(dump(f).contains("vp="))
}

///|
test "dump S03 br_table term renders labels, function target and arguments" {
  let b = Builder::new([], [I32], [])
  b.block([], [I32])
  b.const_i32(7)
  b.const_i32(0)
  b.br_table([0, 1])
  b.end_block()
  b.fallthrough()
  let f = b.finish()
  let text = dump(f)
  assert_true(text.contains("    region label=L0 params=[] results=[i32]\n"))
  assert_true(text.contains("      br_table [L0, fn] v1 v0\n"))
}

///|
test "dump S04 stateful if arms golden with shared label and state slots" {
  let b = Builder::new_with_mutable_locals([], [], [I32], [0])
  b.const_i32(1)
  b.if_([], [])
  b.const_i32(10)
  b.local_set(0)
  b.else_()
  b.const_i32(20)
  b.local_set(0)
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  assert_eq(
    dump(f),
    "func params=[] results=[] locals=[i32]\n" +
    "  init l0 -> v0 : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  op pos=1 if cond=v1 entry=[v0] out=[v6]\n" +
    "    region label=L0 params=[i32 : v2] results=[i32 : v3] vp=0 vr=0\n" +
    "      v3 = const 10 : i32\n" +
    "      op pos=3 local.set l0 v3\n" +
    "      yield v3\n" +
    "    region label=L0 params=[i32 : v4] results=[i32 : v5] vp=0 vr=0\n" +
    "      v5 = const 20 : i32\n" +
    "      op pos=5 local.set l0 v5\n" +
    "      yield v5\n" +
    "  yield\n",
  )
}

///|
test "dump S05 nested block in loop renders increasing region depth" {
  let b = Builder::new([], [], [])
  b.loop_([], [])
  b.block([], [])
  b.const_i32(1)
  b.br_if(1)
  b.end_block()
  b.end_loop()
  b.fallthrough()
  let f = b.finish()
  let text = dump(f)
  assert_true(text.contains("  op pos=0 loop entry=[] out=[]\n"))
  assert_true(text.contains("    region label=L0 params=[] results=[]\n"))
  assert_true(text.contains("      op pos=1 block entry=[] out=[]\n"))
  assert_true(text.contains("        region label=L1 params=[] results=[]\n"))
}

///|
test "dump S06 function that ends unreachable has no yield line" {
  let b = Builder::new([], [], [])
  b.block([], [])
  b.return_()
  b.end_block()
  let f = b.finish()
  let text = dump(f)
  assert_true(text.contains("  op pos=0 block entry=[] out=[]\n"))
  assert_true(text.contains("      return\n"))
  assert_true(text.has_suffix("  unreachable\n"))
}
