///|
/// Phase 7-global（scalar / v128 global の SSA）whitebox テスト。
/// 対象: `types.mbt`（GlobalGet/GlobalSet/効果）、`builder.mbt`、`verify.mbt`、
/// `dump.mbt`。契約は `.local/coordination/phase7-global-plan.md` §1 と
/// `docs/ssa/memory-effects.md`。

///|
fn g7_global_types() -> Array[SType] {
  [I32, I64, F32, F64, V128]
}

///|
fn g7_type_text(ty : SType) -> String {
  match ty {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
  }
}

///|
fn g7_global_positions(f : Func) -> Array[Int32] {
  let out : Array[Int32] = []
  for op in f.body.ops {
    out.push(op.pos)
  }
  out
}

///|
fn g7_expect_positions(
  f : Func,
  expected : Array[Int32],
  label : String,
) -> Unit {
  let actual = g7_global_positions(f)
  if actual.length() != expected.length() {
    abort(
      "fixture \{label}: pos arity \{actual.length()} != expected \{expected.length()}",
    )
  }
  for i, want in expected {
    if actual[i] != want {
      abort("fixture \{label}: pos[\{i}] = \{actual[i]} != expected \{want}")
    }
  }
}

///|
/// 全 5 型（i32/i64/f32/f64/v128）で Builder の global.get / global.set が
/// 型付き op を発行し、Verifier を通ること（出力型 = ty、set は値入力 1 つ）。
test "phase7 global builder: get/set for all supported types verify" {
  for i, ty in g7_global_types() {
    // global.get: 出力 1、型は ty。
    let b = Builder::new([], [ty], [])
    let out = b.global_get(0, ty)
    b.fallthrough()
    let f = b.finish()
    assert_eq(out.index, 0)
    assert_eq(f.values[out.index], ty)
    assert_eq(f.body.ops.length(), 1)
    match f.body.ops[0].kind {
      GlobalGet(gidx, got_ty, got_out) => {
        assert_eq(gidx, 0)
        assert_eq(got_ty, ty)
        assert_eq(got_out.index, out.index)
      }
      _ => abort("phase7 global get #\{i}: expected GlobalGet")
    }
    let text = dump(f)
    assert_true(text.contains("v0 = global.get 0 : \{g7_type_text(ty)}"))
    expect_verify_ok(f, "phase7-global-get-\{i}")
    // global.set: param（v0）を pop し、出力なし。
    let sb = Builder::new([ty], [], [])
    sb.local_get(0)
    sb.global_set(3, ty)
    sb.fallthrough()
    let sf = sb.finish()
    assert_eq(sf.body.ops.length(), 1)
    match sf.body.ops[0].kind {
      GlobalSet(gidx, got_ty, val) => {
        assert_eq(gidx, 3)
        assert_eq(got_ty, ty)
        assert_eq(val.index, 0)
      }
      _ => abort("phase7 global set #\{i}: expected GlobalSet")
    }
    let stext = dump(sf)
    assert_true(
      stext.contains("store global.set 3 value=v0 : \{g7_type_text(ty)}"),
    )
    expect_verify_ok(sf, "phase7-global-set-\{i}")
  }
}

///|
/// dump golden: `global.get` は `v<out> = global.get <gidx> : <ty>`、
/// `global.set` は `store global.set <gidx> value=v<val> : <ty>`（pos 非表示）。
test "phase7 global dump golden: i32 get and set" {
  let b = Builder::new([], [I32], [])
  let out = b.global_get(0, I32)
  assert_eq(out.index, 0)
  b.fallthrough()
  let text = dump(b.finish())
  assert_eq(
    text, "func params=[] results=[i32] locals=[]\n  v0 = global.get 0 : i32\n  yield v0\n",
  )
  let sb = Builder::new([I32], [], [])
  sb.local_get(0)
  sb.const_i32(42)
  sb.global_set(2, I32)
  sb.fallthrough()
  let stext = dump(sb.finish())
  assert_eq(
    stext, "func params=[i32] results=[] locals=[]\n  v0: param : i32\n  v1 = const 42 : i32\n  store global.set 2 value=v1 : i32\n  yield\n",
  )
}

///|
/// dump golden: v128 global の get/set も同じ形式で型 `v128` を描画する。
test "phase7 global dump golden: v128 set then get" {
  let b = Builder::new([V128], [V128], [])
  b.local_get(0)
  b.global_set(1, V128)
  let out = b.global_get(1, V128)
  b.fallthrough()
  let f = b.finish()
  assert_eq(out.index, 1)
  let text = dump(f)
  assert_eq(
    text, "func params=[v128] results=[v128] locals=[]\n  v0: param : v128\n  store global.set 1 value=v0 : v128\n  v1 = global.get 1 : v128\n  yield v1\n",
  )
  expect_verify_ok(f, "phase7-global-dump-v128")
}

///|
/// Builder の型規則: global.get/global.set は i32/i64/f32/f64/v128 のみ。
/// 参照型は E_SSA_BUILD_TYPE_MISMATCH、set の型不一致も TypeMismatch、
/// 空 stack への set は E_SSA_BUILD_STACK_UNDERFLOW。
test "phase7 global builder rejects unsupported types and type/stack errors" {
  let get_ref = Builder::new([], [FuncRef], [])
  expect_build_error(TypeMismatch, "phase7-global-get-funcref", fn() raise BuildError {
    let _ = get_ref.global_get(0, FuncRef)
  })
  let get_ext = Builder::new([], [ExternRef], [])
  expect_build_error(TypeMismatch, "phase7-global-get-externref", fn() raise BuildError {
    let _ = get_ext.global_get(0, ExternRef)
  })
  let set_ref = Builder::new([FuncRef], [], [])
  set_ref.local_get(0)
  expect_build_error(TypeMismatch, "phase7-global-set-funcref", fn() raise BuildError {
    set_ref.global_set(0, FuncRef)
  })
  // i32 global に i64 値を set しようとする。
  let mismatch = Builder::new([I64], [], [])
  mismatch.local_get(0)
  expect_build_error(TypeMismatch, "phase7-global-set-i64-to-i32", fn() raise BuildError {
    mismatch.global_set(0, I32)
  })
  // v128 global に i32 値。
  let mismatch_v128 = Builder::new([I32], [], [])
  mismatch_v128.local_get(0)
  expect_build_error(TypeMismatch, "phase7-global-set-i32-to-v128", fn() raise BuildError {
    mismatch_v128.global_set(0, V128)
  })
  // f32 global に f64 値。
  let mismatch_float = Builder::new([F64], [], [])
  mismatch_float.local_get(0)
  expect_build_error(TypeMismatch, "phase7-global-set-f64-to-f32", fn() raise BuildError {
    mismatch_float.global_set(0, F32)
  })
  // stack が空のまま global.set。
  let empty = Builder::new([], [], [])
  expect_build_error(StackUnderflow, "phase7-global-set-underflow", fn() raise BuildError {
    empty.global_set(0, I32)
  })
}

///|
/// Verifier: global.get の出力型・global.set の値型が op の `ty` と不一致、
/// および未対応の参照型 global（負例）。1 つ目のエラーは TypeMismatch で、
/// 文言に原因（型/未対応型）が含まれる。
test "phase7 verify rejects global get/set type mismatch" {
  // get: out v0 は I32 だが op の ty は I64。
  let bad_get = t_func(
    [],
    [I32],
    [I32],
    t_body([I32], [t_op(0, GlobalGet(0, I64, t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(
    bad_get,
    TypeMismatch,
    "phase7-verify-global-get-out",
  )
  assert_true(
    verify(bad_get)[0].message.contains(
      "global.get 0: output value 0 has type i32, expected i64",
    ),
  )
  // set: val v0 は I32 だが op の ty は I64。
  let bad_set = t_func(
    [I32],
    [],
    [I32],
    t_body([], [t_op(0, GlobalSet(0, I64, t_v(0)))], Yield([])),
  )
  expect_verify_first_code(
    bad_set,
    TypeMismatch,
    "phase7-verify-global-set-val",
  )
  assert_true(
    verify(bad_set)[0].message.contains(
      "global.set 0 value: value 0 has type i32, expected i64",
    ),
  )
  // 未対応型: get funcref。
  let bad_get_ref = t_func(
    [],
    [FuncRef],
    [FuncRef],
    t_body([FuncRef], [t_op(0, GlobalGet(0, FuncRef, t_v(0)))], Yield([t_v(0)])),
  )
  expect_verify_first_code(
    bad_get_ref,
    TypeMismatch,
    "phase7-verify-global-get-ref",
  )
  assert_true(
    verify(bad_get_ref)[0].message.contains(
      "global.get 0: unsupported global type funcref (i32/i64/f32/f64/v128 only)",
    ),
  )
  // 未対応型: set externref。
  let bad_set_ref = t_func(
    [ExternRef],
    [],
    [ExternRef],
    t_body([], [t_op(0, GlobalSet(0, ExternRef, t_v(0)))], Yield([])),
  )
  expect_verify_first_code(
    bad_set_ref,
    TypeMismatch,
    "phase7-verify-global-set-ref",
  )
  assert_true(
    verify(bad_set_ref)[0].message.contains(
      "global.set 0: unsupported global type externref (i32/i64/f32/f64/v128 only)",
    ),
  )
}

///|
/// Verifier 正常系: 手組み IR でも v128 global の get/set が型整合なら通る。
test "phase7 verify accepts hand-built v128 global get/set" {
  let f = t_func(
    [],
    [V128],
    [V128],
    t_body(
      [V128],
      [
        t_op(0, GlobalGet(10, V128, t_v(0))),
        t_op(1, GlobalSet(11, V128, t_v(0))),
      ],
      Yield([t_v(0)]),
    ),
  )
  expect_verify_ok(f, "phase7-verify-global-v128")
  assert_eq(
    dump(f),
    "func params=[] results=[v128] locals=[]\n  v0 = global.get 10 : v128\n  store global.set 11 value=v0 : v128\n  yield v0\n",
  )
}

///|
/// 効果フラグ: get は reads_global のみ、set は writes_global のみ。
/// どちらも orders_ops=true（pos 順序固定）、may_trap=false、nan=false。
test "phase7 op_effect: global get/set flags and order" {
  for ty in g7_global_types() {
    let get = op_effect(GlobalGet(0, ty, t_v(0)))
    assert_true(get.reads_global)
    assert_true(!get.writes_global)
    assert_true(get.orders_ops())
    assert_true(!get.may_trap)
    assert_true(!get.nan)
    assert_true(!get.reads_memory)
    assert_true(!get.writes_memory)
    assert_true(!get.writes_local)
    assert_true(!get.calls)
    assert_true(!get.control)
    assert_true(!get.reads_table)
    assert_true(!get.writes_table)
    assert_true(!get.host_reentry)
    assert_true(!get.sync)
    let set = op_effect(GlobalSet(0, ty, t_v(0)))
    assert_true(set.writes_global)
    assert_true(!set.reads_global)
    assert_true(set.orders_ops())
    assert_true(!set.may_trap)
    assert_true(!set.nan)
    assert_true(!set.reads_memory)
    assert_true(!set.writes_memory)
    assert_true(!set.writes_local)
    assert_true(!set.calls)
    assert_true(!set.control)
    assert_true(!set.reads_table)
    assert_true(!set.writes_table)
    assert_true(!set.host_reentry)
    assert_true(!set.sync)
  }
}

///|
/// 評価順 / pos: get → const → set → get の順に Builder が狭義単調 pos を
/// 払い出し、dump の行順・Verifier の効果順序検査が一致する。
test "phase7 builder: get/set keep strict pos and order" {
  let b = Builder::new([I32], [I32], [])
  let g1 = b.global_get(0, I32)
  b.const_i32(5)
  b.global_set(1, I32)
  let g2 = b.global_get(0, I32)
  b.fallthrough()
  let f = b.finish()
  assert_eq(g1.index, 1)
  assert_eq(g2.index, 3)
  g7_expect_positions(f, [0, 1, 2, 3], "phase7-global-order")
  let text = dump(f)
  assert_eq(
    text, "func params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = global.get 0 : i32\n  v2 = const 5 : i32\n  store global.set 1 value=v2 : i32\n  v3 = global.get 0 : i32\n  yield v3\n",
  )
  expect_verify_ok(f, "phase7-global-order")
}

///|
/// Verifier: get/set は orders_ops（読み書き効果）なので pos 逆転は
/// E_SSA_EFFECT_ORDER になる。
test "phase7 verify rejects reversed global effect order" {
  let f = t_func(
    [I32],
    [],
    [I32, I32],
    t_body(
      [],
      [t_op(1, GlobalSet(0, I32, t_v(0))), t_op(0, GlobalGet(1, I32, t_v(1)))],
      Yield([]),
    ),
  )
  expect_verify_first_code(f, EffectOrder, "phase7-verify-global-reversed")
}
