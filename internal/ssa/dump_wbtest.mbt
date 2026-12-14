///|
/// dump のスキーマ v1（design §7.4）: 平坦関数の golden・決定性・構造 op の
/// 追加行・全終端の描画。

///|
test "dump D02 golden: const + fallthrough is yield" {
  let b = Builder::new([], [I32], [])
  b.const_i32(42)
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n",
  )
}

///|
test "dump D03 golden: i32.add with params" {
  let b = Builder::new([I32, I32], [I32], [])
  b.local_get(0)
  b.local_get(1)
  b.bin(I32Add)
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[i32, i32] results=[i32] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2 = i32.add v0, v1 : i32\n  yield v2\n",
  )
}

///|
test "dump D04 golden: early return keeps return line" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.const_i32(1)
  b.bin(I32Add)
  b.return_()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = const 1 : i32\n  v2 = i32.add v0, v1 : i32\n  return v2\n",
  )
}

///|
test "dump D05 golden: unreachable" {
  let b = Builder::new([], [I32], [])
  b.unreachable_()
  let text = dump(b.finish())
  assert_eq(text, "func params=[] results=[i32] locals=[]\n  unreachable\n")
}

///|
test "dump is deterministic for the same IR" {
  let b = Builder::new([I32], [I32], [])
  b.local_get(0)
  b.const_i32(5)
  b.bin(I32Mul)
  b.fallthrough()
  let f = b.finish()
  assert_eq(dump(f), dump(f))
  let b2 = Builder::new([I32], [I32], [])
  b2.local_get(0)
  b2.const_i32(5)
  b2.bin(I32Mul)
  b2.fallthrough()
  assert_eq(dump(b2.finish()), dump(f))
}

///|
test "dump i64 literal keeps L suffix and negative values" {
  let b = Builder::new([], [I64], [])
  b.const_i64(-1L)
  b.fallthrough()
  let text = dump(b.finish())
  assert_true(text.contains("v0 = const -1L : i64"))
}

///|
/// 構造 op の追加行（design §7.4 の例）。平坦行の形式は変えない。
test "dump structured block with region params and nested yield" {
  let child = t_region(
    Some(t_l(0)),
    [I32],
    [t_v(1)],
    [I32],
    1,
    1,
    [t_op(2, Const(I32(7), t_v(2)))],
    Yield([t_v(2)]),
  )
  let f = t_func(
    [I32],
    [I32],
    [I32, I32, I32, I32],
    t_body([I32], [t_op(1, Block([t_v(0)], child, [t_v(3)]))], Yield([t_v(3)])),
  )
  let text = dump(f)
  assert_eq(
    text,
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  op pos=1 block entry=[v0] out=[v3]\n" +
    "    region label=L0 params=[i32 : v1] results=[i32 : v2]\n" +
    "      v2 = const 7 : i32\n" +
    "      yield v2\n" +
    "  yield v3\n",
  )
}

///|
test "dump if with two arm regions" {
  let then_region = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(1), t_v(1)))],
    Yield([t_v(1)]),
  )
  let else_region = t_region(
    Some(t_l(2)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(2, Const(I32(2), t_v(2)))],
    Yield([t_v(2)]),
  )
  let f = t_func(
    [],
    [I32],
    [I32, I32, I32, I32],
    t_body(
      [I32],
      [
        t_op(0, Const(I32(0), t_v(0))),
        t_op(1, If(t_v(0), [], then_region, else_region, [t_v(3)])),
      ],
      Yield([t_v(3)]),
    ),
  )
  let text = dump(f)
  assert_true(text.contains("op pos=1 if cond=v0 entry=[] out=[v3]"))
  assert_true(text.contains("region label=L1 params=[] results=[i32 : v1]"))
  assert_true(text.contains("region label=L2 params=[] results=[i32 : v2]"))
  assert_true(text.contains("yield v1"))
  assert_true(text.contains("yield v2"))
}

///|
test "dump branch terminators: br, br_table and function target" {
  let block_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [],
    Br(t_l(0), [t_v(0)]),
  )
  let br_func = t_func(
    [I32],
    [I32],
    [I32, I32],
    t_body([I32], [t_op(0, Block([], block_region, [t_v(1)]))], Yield([t_v(1)])),
  )
  let br_text = dump(br_func)
  assert_true(br_text.contains("br L0 v0"))
  let inner = t_region(
    Some(t_l(1)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(1, Const(I32(7), t_v(1)))],
    BrTable(t_v(0), [Label(t_l(0)), Function], [t_v(1)]),
  )
  let outer = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [t_op(2, Const(I32(1), t_v(2)))],
    BrTable(t_v(2), [Label(t_l(0)), Function], [t_v(2)]),
  )
  let _ = inner
  let table_f = t_func(
    [],
    [I32],
    [I32, I32, I32],
    t_body(
      [I32],
      [t_op(0, Const(I32(0), t_v(0))), t_op(1, Block([], outer, [t_v(1)]))],
      Yield([t_v(1)]),
    ),
  )
  let table_text = dump(table_f)
  assert_true(table_text.contains("br_table [L0, fn] v2 v2"))
}

///|
test "dump br_if and drop structural op lines" {
  let block_region = t_region(
    Some(t_l(0)),
    [],
    [],
    [I32],
    0,
    1,
    [
      t_op(1, Const(I32(0), t_v(1))),
      t_op(2, BrIf(t_v(1), Label(t_l(0)), [t_v(1)])),
      t_op(3, Drop(t_v(1))),
      t_op(4, Const(I32(3), t_v(3))),
    ],
    Yield([t_v(3)]),
  )
  let f = t_func(
    [],
    [I32],
    [I32, I32, I32, I32],
    t_body([I32], [t_op(0, Block([], block_region, [t_v(2)]))], Yield([t_v(2)])),
  )
  let text = dump(f)
  assert_true(text.contains("op pos=2 br_if cond=v1 target=L0 args=[v1]"))
  assert_true(text.contains("op pos=3 drop v1"))
}

///|
/// Phase 2a: 合成ゼロ初期化は `init` 行、local 系は `op pos=` 行。
test "dump mutable local golden: init, local.get/set and tee lines" {
  let b = Builder::new_with_mutable_locals([I32], [I32], [I32], [1])
  b.local_get(0)
  b.local_get(1)
  b.bin(I32Add)
  b.local_tee(1)
  b.const_i32(3)
  b.const_i32(0)
  b.select()
  b.drop()
  b.local_get(1)
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text,
    "func params=[i32] results=[i32] locals=[i32]\n" +
    "  v0: param : i32\n" +
    "  init l1 -> v1 : i32\n" +
    "  op pos=1 local.get l1 -> v1 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  op pos=3 local.tee l1 v2 -> v3\n" +
    "  v4 = const 3 : i32\n" +
    "  v5 = const 0 : i32\n" +
    "  op pos=6 select v5, v3, v4 -> v6 : i32\n" +
    "  op pos=7 drop v6\n" +
    "  op pos=8 local.get l1 -> v2 : i32\n" +
    "  yield v2\n",
  )
}

///|
/// 除算は既存の平坦 Bin 行（`v<out> = <op> v<a>, v<b> : <ty>`）に乗る。
test "dump division uses the frozen flat bin line" {
  let b = Builder::new([], [I32], [])
  b.const_i32(7)
  b.const_i32(2)
  b.bin(I32DivS)
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text,
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 7 : i32\n" +
    "  v1 = const 2 : i32\n" +
    "  v2 = i32.div_s v0, v1 : i32\n" +
    "  yield v2\n",
  )
}
