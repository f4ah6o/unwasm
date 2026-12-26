///|
/// SSI → Moon AST lower の whitebox テスト。
/// Phase 1 の対応形状（add/mul/const/identity/unit/unreachable）、決定性、
/// 生成フォーマット golden、LowerError の形状検査を固定する。
///
/// Phase 6 で f32/f64 の全 64 命令（定数・二項・単項・比較・変換）の lower
/// golden、trunc の trap 保持、float 型エラー、float local/select/block を追加。
///
/// 手組み IR の生成は `test_func_ex` に集約する（`internal/ssa` の型変更時は
/// ここだけを直せばよい）。

///|
fn test_v(index : Int32) -> @ssa.ValueId {
  { index, }
}

///|
fn test_op(pos : Int32, kind : @ssa.OpKind) -> @ssa.Op {
  { pos, kind, }
}

///|
fn empty_types() -> Array[@ssa.SType] {
  []
}

///|
fn empty_values() -> Array[@ssa.ValueId] {
  []
}

///|
/// テスト補助: 単一領域（関数本体のみ）・状態なしの手組み Func。
fn test_func_full(
  params : Array[@ssa.SType],
  results : Array[@ssa.SType],
  locals : Array[@ssa.SType],
  values : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
  mutable_locals : Array[Int32],
  local_inits : Array[(Int32, @ssa.ValueId)],
) -> @ssa.Func {
  {
    params,
    results,
    locals,
    mutable_locals,
    local_inits,
    values,
    body: {
      label: None,
      params: empty_types(),
      param_values: empty_values(),
      results,
      value_param_count: 0,
      value_result_count: results.length(),
      ops,
      term,
    },
  }
}

///|
fn test_func(
  params : Array[@ssa.SType],
  results : Array[@ssa.SType],
  values : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Func {
  test_func_full(params, results, empty_types(), values, ops, term, [], [])
}

///|
fn test_add_mul_func() -> @ssa.Func {
  test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(2, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I32(5), test_v(3))),
      test_op(4, @ssa.Bin(@ssa.I32Mul, test_v(2), test_v(3), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
}

///|
/// テスト補助: lower して描画する。LowerError はテスト失敗として扱う。
fn lower_printed(f : @ssa.Func) -> String {
  @moon_ast.print_func(lower_func("f_0", [], f)) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
}

///|
/// テスト補助: doc 付きで lower して描画する。
fn lower_printed_doc(f : @ssa.Func, doc : Array[String]) -> String {
  @moon_ast.print_func(lower_func("f_0", doc, f)) catch {
    LowerError(msg) => abort("unexpected LowerError: " + msg)
  }
}

///|
/// テスト補助: LowerError のメッセージを取り出す。
fn lower_error(f : @ssa.Func) -> String {
  try {
    let _ = lower_func("f_0", [], f)
    abort("expected LowerError but lowering succeeded")
  } catch {
    LowerError(msg) => msg
  }
}

///|
test "lower: i32.add" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(2, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  return v_2\n}\n",
  )
}

///|
/// ルート統合テスト（root `ssa_wbtest.mbt`）と同一形状の golden。
test "lower: golden add/mul function (root integration contract)" {
  assert_eq(
    lower_printed(test_add_mul_func()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  let v_3 = 5\n  let v_4 = v_2 * v_3\n  return v_4\n}\n",
  )
}

///|
test "lower: i32/i64 constants" {
  let i32_neg = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.I32(-3), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(i32_neg),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = -3\n  return v_0\n}\n",
  )
  let i64_const = test_func(
    [],
    [@ssa.I64],
    [@ssa.I64],
    [test_op(0, @ssa.Const(@ssa.I64(7L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(i64_const),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n  let v_0 = 7L\n  return v_0\n}\n",
  )
}

///|
test "lower: i64 identity and unit function" {
  let i64_identity = test_func(
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64],
    [],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(i64_identity),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n  return p_0\n}\n",
  )
  let unit = test_func([], [], [], [], @ssa.Return([]))
  assert_eq(
    lower_printed(unit),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
}

///|
test "lower: unreachable lowers to the wasm trap abort" {
  let f = test_func([], [@ssa.I32], [], [], @ssa.Unreachable)
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
}

///|
/// Phase 6: f32/f64 は `Float`/`Double` へ lower できる。Phase 7-ref で
/// funcref/externref も Legacy と同じ Int（null=-1）へ lower する。
test "lower: Float/Double/ref typed values are lowerable" {
  let f32_param = test_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32],
    [],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f32_param),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Float) -> Float {\n  return p_0\n}\n",
  )
  let f64_result = test_func([], [@ssa.F64], [@ssa.F64], [], @ssa.Unreachable)
  assert_eq(
    lower_printed(f64_result),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Double {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
  let ref_param = test_func(
    [@ssa.FuncRef],
    [],
    [@ssa.FuncRef],
    [],
    @ssa.Unreachable,
  )
  assert_eq(
    lower_printed(ref_param),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
  let externref_result = test_func(
    [],
    [@ssa.ExternRef],
    [@ssa.ExternRef],
    [test_op(0, @ssa.Const(@ssa.NullRef(@ssa.ExternRef), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(externref_result),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = -1\n  return v_0\n}\n",
  )
}

///|
test "lower: deterministic output and doc passthrough" {
  let a = lower_printed(test_add_mul_func())
  let b = lower_printed(test_add_mul_func())
  assert_eq(a, b)
  let with_doc = lower_printed_doc(test_add_mul_func(), ["// wasm func #0: add"])
  assert_true(with_doc.has_prefix("// wasm func #0: add\n///|\n"))
}

///|
test "lower: drops unused pure lets (deterministic DCE)" {
  // v_0 はどこからも使われないので出力しない。v_1/v_2 は使われる。
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I32(2), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(1), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_1 = 2\n  let v_2 = v_1 + v_1\n  return v_2\n}\n",
  )
  // 未使用の演算からしか使われない値も連鎖的に落とす。
  let g = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(0), test_v(1))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(g),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 1\n  return v_0\n}\n",
  )
}

///|
test "lower: mutable local declares let mut and absorbs its zero-init const" {
  // local 1（非パラメータ）が可変。入口の合成ゼロ初期化 v_1 は
  // `let mut l_1 : Int = 0` に吸収し、`let v_1 = 0` は出さない。
  let f = test_func_full(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(1))),
      test_op(2, @ssa.LocalSet(1, test_v(0))),
      test_op(3, @ssa.LocalGet(1, test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
    [1],
    [(1, test_v(1))],
  )
  let out = lower_printed(f)
  assert_eq(
    out, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_1 : Int = 0\n  l_1 = p_0\n  let v_2 = l_1\n  return v_2\n}\n",
  )
  assert_false(out.contains("let v_1 = 0"))
}

///|
test "lower: mutable parameter is initialized from the function argument" {
  // パラメータ 0 が可変: `let mut l_0 : Int = p_0`（ゼロ初期化しない）。
  let f = test_func_full(
    [@ssa.I32],
    [@ssa.I32],
    empty_types(),
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(42), test_v(1))),
      test_op(1, @ssa.LocalSet(0, test_v(1))),
      test_op(2, @ssa.LocalGet(0, test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
    [0],
    [],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_0 : Int = p_0\n  let v_1 = 42\n  l_0 = v_1\n  let v_2 = l_0\n  return v_2\n}\n",
  )
}

///|
test "lower: multi-value function results become a tuple return" {
  // AST/printer は多値関数結果をタプルで表現できる。Phase 7-multi で root 適格性と
  // codegen の戻り型パーサ（括弧付きタプル）も対応した。
  let f = test_func(
    [],
    [@ssa.I32, @ssa.I64],
    [@ssa.I32, @ssa.I64],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I64(2L), test_v(1))),
    ],
    @ssa.Return([test_v(0), test_v(1)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> (Int, Int64) {\n  let v_0 = 1\n  let v_1 = 2L\n  return (v_0, v_1)\n}\n",
  )
}

///|
/// Phase 6: f32/f64 定数はビット保持リテラルへ lower する。NaN payload・
/// -0.0 もそのまま（`Float::reinterpret_from_int` /
/// `(<bits>L).reinterpret_as_double()`）。
test "lower: f32/f64 constants preserve bits" {
  let f32_const = test_func(
    [],
    [@ssa.F32],
    [@ssa.F32],
    [test_op(0, @ssa.Const(@ssa.F32Bits(1065353216), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f32_const),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Float {\n  let v_0 = Float::reinterpret_from_int(1065353216)\n  return v_0\n}\n",
  )
  // -0.0 の f32 ビット（0x80000000）。
  let f32_neg_zero = test_func(
    [],
    [@ssa.F32],
    [@ssa.F32],
    [test_op(0, @ssa.Const(@ssa.F32Bits(-2147483648), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f32_neg_zero),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Float {\n  let v_0 = Float::reinterpret_from_int(-2147483648)\n  return v_0\n}\n",
  )
  // qNaN（payload 0x1）の f64 ビット（0x7FF8000000000001）。
  let f64_const = test_func(
    [],
    [@ssa.F64],
    [@ssa.F64],
    [test_op(0, @ssa.Const(@ssa.F64Bits(9221120237041090561L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f64_const),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Double {\n  let v_0 = (9221120237041090561L).reinterpret_as_double()\n  return v_0\n}\n",
  )
}

///|
test "lower: yield is the function-body normal exit (fixtures A02/A03)" {
  // D02（i32.const 42 + end）。yield を return 相当に lower する。
  let const_f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.I32(42), test_v(0)))],
    @ssa.Yield([test_v(0)]),
  )
  assert_eq(
    lower_printed(const_f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 42\n  return v_0\n}\n",
  )
  // D03（i32.add + end）。yield でも Return と同じ出力になる。
  let add_f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(2, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(2)))],
    @ssa.Yield([test_v(2)]),
  )
  assert_eq(
    lower_printed(add_f),
    lower_printed(
      test_func(
        [@ssa.I32, @ssa.I32],
        [@ssa.I32],
        [@ssa.I32, @ssa.I32, @ssa.I32],
        [test_op(2, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([test_v(2)]),
      ),
    ),
  )
}

///|
test "lower: rejects invisible branch targets" {
  let br_f = test_func([], [], [], [], @ssa.Br({ index: 0, }, []))
  let br_msg = lower_error(br_f)
  assert_true(br_msg.contains("br: label L0 is not visible"))
  assert_true(br_msg.contains("f_0"))
  let br_table_f = test_func(
    [],
    [],
    [@ssa.I32],
    [],
    @ssa.BrTable(test_v(0), [@ssa.Label({ index: 0, })], []),
  )
  let br_table_msg = lower_error(br_table_f)
  assert_true(br_table_msg.contains("br_table: label L0 is not visible"))
}

///|
test "lower: rejects non-bare or mismatched function body region" {
  // ブロック引数を持つ本体領域（Phase 1 は関数本体のみ）。
  let with_params : @ssa.Func = {
    params: [],
    results: [@ssa.I32],
    locals: empty_types(),
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32],
    body: {
      label: None,
      params: [@ssa.I32],
      param_values: [test_v(0)],
      results: [@ssa.I32],
      value_param_count: 1,
      value_result_count: 1,
      ops: [],
      term: @ssa.Return([test_v(0)]),
    },
  }
  let msg = lower_error(with_params)
  assert_true(msg.contains("function-body region"))
  assert_true(msg.contains("param_values=1"))
  // 本体領域 results が関数 results と一致しない。
  let mismatched : @ssa.Func = {
    params: [],
    results: [@ssa.I32],
    locals: empty_types(),
    mutable_locals: [],
    local_inits: [],
    values: [@ssa.I32],
    body: {
      label: None,
      params: empty_types(),
      param_values: empty_values(),
      results: empty_types(),
      value_param_count: 0,
      value_result_count: 0,
      ops: [],
      term: @ssa.Return([test_v(0)]),
    },
  }
  let mismatch_msg = lower_error(mismatched)
  assert_true(mismatch_msg.contains("do not match function results"))
  assert_true(mismatch_msg.contains("results=[i32]"))
}

///|
test "lower: rejects return arity mismatch" {
  let f = test_func([], [@ssa.I32], [@ssa.I32, @ssa.I32], [], @ssa.Return([]))
  let msg = lower_error(f)
  assert_true(msg.contains("return: 0 argument(s), expected 1"))
  assert_true(msg.contains("f_0"))
}

///|
test "lower: rejects out-of-range, use-before-def and duplicate definitions" {
  let out_of_range = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.I32(1), test_v(9)))],
    @ssa.Unreachable,
  )
  let range_msg = lower_error(out_of_range)
  assert_true(range_msg.contains("out of range"))
  assert_true(range_msg.contains("v_9"))
  let use_before = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(1), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  let use_msg = lower_error(use_before)
  assert_true(use_msg.contains("before its definition"))
  let duplicate = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I32(2), test_v(0))),
    ],
    @ssa.Return([test_v(0)]),
  )
  let dup_msg = lower_error(duplicate)
  assert_true(dup_msg.contains("defined more than once"))
}

///|
test "lower: rejects param/value-table type mismatch" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I64],
    [],
    @ssa.Return([test_v(0)]),
  )
  let msg = lower_error(f)
  assert_true(msg.contains("param 0 type i64"))
  assert_true(msg.contains("signature type i32"))
}

///|
test "lower: local.get reads the mutable local through one let per value" {
  // LocalGet の out は現在の状態値の別名。同じ ValueId を 2 回定義しない。
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0))),
      test_op(0, @ssa.LocalGet(0, test_v(0))),
      test_op(1, @ssa.LocalGet(0, test_v(0))),
    ],
    @ssa.Return([test_v(0)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let mut l_0 : Int = 0\n  let v_0 = l_0\n  return v_0\n}\n",
  )
}

///|
test "lower: local.tee assigns the local and defines its result" {
  let f = test_func_full(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(1))),
      test_op(2, @ssa.LocalTee(1, test_v(0), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
    [1],
    [(1, test_v(1))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_1 : Int = 0\n  l_1 = p_0\n  let v_2 = p_0\n  return v_2\n}\n",
  )
  // tee の結果が使われない場合は let を出さない（代入だけ残る）。
  let unused = test_func_full(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(1))),
      test_op(2, @ssa.LocalTee(1, test_v(0), test_v(2))),
    ],
    @ssa.Return([test_v(0)]),
    [1],
    [(1, test_v(1))],
  )
  assert_eq(
    lower_printed(unused),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_1 : Int = 0\n  l_1 = p_0\n  return p_0\n}\n",
  )
}

///|
test "lower: select becomes a value-returning if expression" {
  let f = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(3, @ssa.Select(test_v(0), test_v(1), test_v(2), test_v(3)))],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : Int) -> Int {\n  let v_3 = if p_0 != 0 { p_1 } else { p_2 }\n  return v_3\n}\n",
  )
  // i64 の枝・i64 の結果。
  let i64_select = test_func(
    [@ssa.I32, @ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64, @ssa.I64, @ssa.I64],
    [test_op(3, @ssa.Select(test_v(0), test_v(1), test_v(2), test_v(3)))],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(i64_select),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int64, p_2 : Int64) -> Int64 {\n  let v_3 = if p_0 != 0 { p_1 } else { p_2 }\n  return v_3\n}\n",
  )
}

///|
test "lower: i32/i64 divisions call the legacy runtime helpers" {
  let div = fn(op : @ssa.BinOp, ty : @ssa.SType) -> String {
    let f = test_func(
      [ty, ty],
      [ty],
      [ty, ty, ty],
      [test_op(2, @ssa.Bin(op, test_v(0), test_v(1), test_v(2)))],
      @ssa.Return([test_v(2)]),
    )
    lower_printed(f)
  }
  let i32_ty : @ssa.SType = @ssa.I32
  let i64_ty : @ssa.SType = @ssa.I64
  assert_true(
    div(@ssa.I32DivS, i32_ty).contains("let v_2 = @rt.i32_div_s(p_0, p_1)"),
  )
  assert_true(
    div(@ssa.I32DivU, i32_ty).contains("let v_2 = @rt.i32_div_u(p_0, p_1)"),
  )
  assert_true(
    div(@ssa.I64DivS, i64_ty).contains("let v_2 = @rt.i64_div_s(p_0, p_1)"),
  )
  assert_true(
    div(@ssa.I64DivU, i64_ty).contains("let v_2 = @rt.i64_div_u(p_0, p_1)"),
  )
}

///|
test "lower: trapping division is kept even when its result is unused" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(2, @ssa.Bin(@ssa.I32DivS, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I32(7), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let _ = @rt.i32_div_s(p_0, p_1)\n  let v_3 = 7\n  return v_3\n}\n",
  )
}

///|
test "lower: drop emits no code and lets pure definitions be DCE'd" {
  let pure = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(5), test_v(0))),
      test_op(1, @ssa.Drop(test_v(0))),
      test_op(2, @ssa.Const(@ssa.I32(9), test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(pure),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_1 = 9\n  return v_1\n}\n",
  )
  // drop は効果を消さない: 除算の結果を drop しても除算自体は残る。
  let effectful = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(8), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I32(2), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32DivS, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Drop(test_v(2))),
      test_op(4, @ssa.Const(@ssa.I32(11), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(effectful),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 8\n  let v_1 = 2\n  let _ = @rt.i32_div_s(v_0, v_1)\n  let v_3 = 11\n  return v_3\n}\n",
  )
}

///|
test "lower: immutable local zero-init is a normal const, not let mut" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0)))],
    @ssa.Return([test_v(0)]),
    [],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 0\n  return v_0\n}\n",
  )
}

///|
test "lower: rejects local access to immutable locals" {
  // Phase 2a の IR 規約: LocalGet/Set/Tee は可変 local のみ。
  let get_immutable = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.LocalGet(0, test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  let msg = lower_error(get_immutable)
  assert_true(msg.contains("only lowers local.get of mutable locals"))
  assert_true(msg.contains("local 0"))
  let set_immutable = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.LocalSet(0, test_v(0)))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(set_immutable).contains(
      "only lowers local.set of mutable locals",
    ),
  )
}

///|
test "lower: rejects local index, local type and local_init shape errors" {
  let bad_index = test_func_full(
    [@ssa.I32],
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.LocalSet(3, test_v(0)))],
    @ssa.Return([]),
    [3],
    [(3, test_v(0))],
  )
  assert_true(lower_error(bad_index).contains("local index 3 is out of range"))
  // local.set の値型不一致（local は i32、値は i64）。
  let bad_type = test_func_full(
    [],
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0))),
      test_op(0, @ssa.Const(@ssa.I64(7L), test_v(1))),
      test_op(1, @ssa.LocalSet(0, test_v(1))),
    ],
    @ssa.Return([]),
    [0],
    [(0, test_v(0))],
  )
  let type_msg = lower_error(bad_type)
  assert_true(
    type_msg.contains("local.set value v_1 has type i64, expected i32"),
  )
  // 可変な非パラメータ local に合成ゼロ初期化が無い形状は拒否する。
  let missing_init = test_func_full(
    [],
    [],
    [@ssa.I32],
    [],
    [],
    @ssa.Return([]),
    [0],
    [],
  )
  assert_true(
    lower_error(missing_init).contains(
      "mutable local l_0 has no synthetic zero-init",
    ),
  )
  // local_inits は local idx 昇順。
  let bad_order = test_func_full(
    [],
    [],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0))),
      test_op(-2, @ssa.Const(@ssa.I32(0), test_v(1))),
    ],
    @ssa.Return([]),
    [],
    [(1, test_v(1)), (0, test_v(0))],
  )
  assert_true(
    lower_error(bad_order).contains("local_inits must be strictly ascending"),
  )
}

///|
test "lower: rejects select with mismatched branch types" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I32(2), test_v(1))),
      test_op(2, @ssa.Const(@ssa.I64(3L), test_v(2))),
      test_op(3, @ssa.Select(test_v(0), test_v(1), test_v(2), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  let msg = lower_error(f)
  assert_true(msg.contains("select else value v_2 has type i64, expected i32"))
}

///|
test "lower: phase 2a output is deterministic" {
  let f = test_func_full(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(2))),
      test_op(2, @ssa.LocalSet(2, test_v(0))),
      test_op(3, @ssa.LocalGet(2, test_v(3))),
      test_op(4, @ssa.Select(test_v(1), test_v(3), test_v(0), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
    [2],
    [(2, test_v(2))],
  )
  let a = lower_printed(f)
  let b = lower_printed(f)
  assert_eq(a, b)
  assert_true(a.contains("let mut l_2 : Int = 0"))
  assert_true(a.contains("l_2 = p_0"))
  assert_true(a.contains("let v_3 = l_2"))
  assert_true(a.contains("let v_4 = if p_1 != 0 { v_3 } else { p_0 }"))
}

///|
test "lower: i64 mutable local uses the Int64 zero value" {
  let f = test_func_full(
    [],
    [@ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64],
    [
      test_op(-1, @ssa.Const(@ssa.I64(0L), test_v(0))),
      test_op(0, @ssa.LocalGet(0, test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n  let mut l_0 : Int64 = 0L\n  let v_1 = l_0\n  return v_1\n}\n",
  )
}

///|
test "lower: local.get of a value just stored does not redefine it" {
  // local.set の値と local.get の out が同一 ValueId（状態値の別名）なら、
  // `let v_1 = l_0` を重複して出さない（1 回だけ定義）。
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0))),
      test_op(0, @ssa.Const(@ssa.I32(5), test_v(1))),
      test_op(1, @ssa.LocalSet(0, test_v(1))),
      test_op(2, @ssa.LocalGet(0, test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let mut l_0 : Int = 0\n  let v_1 = 5\n  l_0 = v_1\n  return v_1\n}\n",
  )
}

// ---------------------------------------------------------------------------
// Phase 3: 構造化制御（block / loop / if / br / br_if / br_table / 多値 / 状態 join）
// ---------------------------------------------------------------------------

///|
fn phase3_block_self_br() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.const_i32(7)
  b.br(0)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_block_yield() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.const_i32(7)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_if_result() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.if_([], [@ssa.I32])
  b.const_i32(10)
  b.else_()
  b.const_i32(20)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_if_label_break() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.if_([], [@ssa.I32])
  b.const_i32(5)
  b.br(0)
  b.else_()
  b.const_i32(7)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_if_no_else() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.const_i32(10)
  b.const_i32(1)
  b.if_([@ssa.I32], [@ssa.I32])
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
/// loop params（運搬）と continue の正常系。n を 2 で割りながら acc に加算する。
/// 例: n=10 で 10+5+2+1 = 18。
fn phase3_loop_sum() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new_with_mutable_locals([@ssa.I32], [@ssa.I32], [], [0])
  b.const_i32(0)
  b.loop_([@ssa.I32], [@ssa.I32])
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.local_get(0)
  b.const_i32(2)
  b.bin_div(@ssa.I32DivU)
  b.local_set(0)
  b.local_get(0)
  b.br_if(0)
  b.end_loop()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_loop_yield() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.const_i32(3)
  b.loop_([@ssa.I32], [@ssa.I32])
  b.end_loop()
  b.fallthrough()
  b.finish()
}

///|
/// br_table の分岐ディスパッチ。index 0 は外側 block、それ以外は内側 block。
/// 内側を経由した場合だけ +100 されるので、経路の違いが値に出る。
fn phase3_br_table_blocks() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.block([], [@ssa.I32])
  b.const_i32(11)
  b.local_get(0)
  b.br_table([0, 1])
  b.end_block()
  b.const_i32(100)
  b.bin(@ssa.I32Add)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_br_table_function() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.const_i32(5)
  b.block([], [@ssa.I32])
  b.local_get(0)
  b.local_get(0)
  b.br_table([1])
  b.end_block()
  b.finish()
}

///|
fn phase3_nested_blocks() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.block([], [@ssa.I32])
  b.const_i32(1)
  b.br(1)
  b.end_block()
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_state_join() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [1],
  )
  b.local_get(0)
  b.if_([], [])
  b.const_i32(5)
  b.local_set(1)
  b.else_()
  b.end_if()
  b.local_get(1)
  b.fallthrough()
  b.finish()
}

///|
/// 可変 local の状態 join + loop 運搬。n を 2 で割りながら acc に加算する。
fn phase3_state_loop() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new_with_mutable_locals(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [0, 1],
  )
  b.const_i32(0)
  b.local_set(1)
  b.loop_([], [])
  b.local_get(1)
  b.local_get(0)
  b.bin(@ssa.I32Add)
  b.local_set(1)
  b.local_get(0)
  b.const_i32(2)
  b.bin_div(@ssa.I32DivU)
  b.local_tee(0)
  b.br_if(0)
  b.end_loop()
  b.local_get(1)
  b.fallthrough()
  b.finish()
}

///|
/// if の両枝に trap し得る除算を置く（未選択枝が実行されないことの自己検証用）。
fn phase3_if_div() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.if_([], [@ssa.I32])
  b.local_get(1)
  b.local_get(2)
  b.bin_div(@ssa.I32DivS)
  b.else_()
  b.const_i32(7)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_multi_block() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32, @ssa.I64], [])
  b.block([], [@ssa.I32, @ssa.I64])
  b.const_i32(1)
  b.const_i64(2L)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_multi_if() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32, @ssa.I64], [])
  b.local_get(0)
  b.if_([], [@ssa.I32, @ssa.I64])
  b.const_i32(1)
  b.const_i64(2L)
  b.else_()
  b.const_i32(3)
  b.const_i64(4L)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_early_return() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.const_i32(0)
  b.br_if(0)
  b.const_i32(42)
  b.fallthrough()
  b.finish()
}

///|
fn phase3_unreachable_block() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32], [])
  b.block([], [])
  b.unreachable_()
  b.end_block()
  b.finish()
}

///|
fn phase3_block_params() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(1)
  b.block([@ssa.I32, @ssa.I32], [@ssa.I32])
  b.bin(@ssa.I32Add)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
fn phase3_cond_break_block() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.block([], [@ssa.I32])
  b.const_i32(5)
  b.local_get(0)
  b.br_if(0)
  b.const_i32(9)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
test "lower phase 3: block_self_br" {
  assert_eq(
    lower_printed(phase3_block_self_br()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut rs_0_0 : Int = 0\n  b0~: {\n    let v_1 = 7\n    rs_0_0 = v_1\n    break b0~\n  }\n  let v_2 = rs_0_0\n  return v_2\n}\n",
  )
}

///|
test "lower phase 3: block_yield" {
  assert_eq(
    lower_printed(phase3_block_yield()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let mut rs_0_0 : Int = 0\n  let v_0 = 7\n  rs_0_0 = v_0\n  let v_1 = rs_0_0\n  return v_1\n}\n",
  )
}

///|
test "lower phase 3: if_result" {
  assert_eq(
    lower_printed(phase3_if_result()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut rs_1_0 : Int = 0\n  if p_0 != 0 {\n    let v_1 = 10\n    rs_1_0 = v_1\n  } else {\n    let v_2 = 20\n    rs_1_0 = v_2\n  }\n  let v_3 = rs_1_0\n  return v_3\n}\n",
  )
}

///|
test "lower phase 3: if_label_break" {
  assert_eq(
    lower_printed(phase3_if_label_break()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut rs_1_0 : Int = 0\n  i0~: {\n    if p_0 != 0 {\n      let v_1 = 5\n      rs_1_0 = v_1\n      break i0~\n    } else {\n      let v_2 = 7\n      rs_1_0 = v_2\n    }\n  }\n  let v_3 = rs_1_0\n  return v_3\n}\n",
  )
}

///|
test "lower phase 3: if_no_else" {
  assert_eq(
    lower_printed(phase3_if_no_else()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 10\n  let v_1 = 1\n  let mut rs_2_0 : Int = 0\n  if v_1 != 0 {\n    let v_2 = v_0\n    rs_2_0 = v_2\n  } else {\n    let v_3 = v_0\n    rs_2_0 = v_3\n  }\n  let v_4 = rs_2_0\n  return v_4\n}\n",
  )
}

///|
test "lower phase 3: loop_yield" {
  assert_eq(
    lower_printed(phase3_loop_yield()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 3\n  let mut rs_1_0 : Int = 0\n  let v_1 = v_0\n  rs_1_0 = v_1\n  let v_2 = rs_1_0\n  return v_2\n}\n",
  )
}

///|
test "lower phase 3: br_table_function" {
  assert_eq(
    lower_printed(phase3_br_table_function()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  return p_0\n}\n",
  )
}

///|
test "lower phase 3: nested_blocks" {
  assert_eq(
    lower_printed(phase3_nested_blocks()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let mut rs_0_0 : Int = 0\n  b0~: {\n    let v_0 = 1\n    rs_0_0 = v_0\n    break b0~\n  }\n  let v_2 = rs_0_0\n  return v_2\n}\n",
  )
}

///|
/// Phase 12c: 分岐・出口の状態 slot コピーを除去したため、if 両腕の
/// `l_1 = ...` 末尾コピー（LocalSet 直後の重複と、変更の無い else 腕の
/// `l_1 = v_1`）は出ない。状態 slot は LocalSet が即時更新する。
test "lower phase 3: state_join" {
  assert_eq(
    lower_printed(phase3_state_join()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_1 : Int = 0\n  if p_0 != 0 {\n    let v_3 = 5\n    l_1 = v_3\n  } else {\n  }\n  let v_5 = l_1\n  return v_5\n}\n",
  )
}

///|
test "lower phase 3: multi_block" {
  assert_eq(
    lower_printed(phase3_multi_block()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> (Int, Int64) {\n  let mut rs_0_0 : Int = 0\n  let mut rs_0_1 : Int64 = 0L\n  let v_0 = 1\n  let v_1 = 2L\n  rs_0_0 = v_0\n  rs_0_1 = v_1\n  let v_2 = rs_0_0\n  let v_3 = rs_0_1\n  return (v_2, v_3)\n}\n",
  )
}

///|
test "lower phase 3: multi_if" {
  assert_eq(
    lower_printed(phase3_multi_if()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> (Int, Int64) {\n  let mut rs_1_0 : Int = 0\n  let mut rs_1_1 : Int64 = 0L\n  if p_0 != 0 {\n    let v_1 = 1\n    let v_2 = 2L\n    rs_1_0 = v_1\n    rs_1_1 = v_2\n  } else {\n    let v_3 = 3\n    let v_4 = 4L\n    rs_1_0 = v_3\n    rs_1_1 = v_4\n  }\n  let v_5 = rs_1_0\n  let v_6 = rs_1_1\n  return (v_5, v_6)\n}\n",
  )
}

///|
test "lower phase 3: early_return" {
  assert_eq(
    lower_printed(phase3_early_return()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 0\n  if v_1 != 0 {\n    return p_0\n  } else {\n  }\n  let v_2 = 42\n  return v_2\n}\n",
  )
}

///|
test "lower phase 3: unreachable_block" {
  assert_eq(
    lower_printed(phase3_unreachable_block()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
}

///|
test "lower phase 3: block_params" {
  assert_eq(
    lower_printed(phase3_block_params()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let mut rs_2_0 : Int = 0\n  let v_2 = p_0\n  let v_3 = p_1\n  let v_4 = v_2 + v_3\n  rs_2_0 = v_4\n  let v_5 = rs_2_0\n  return v_5\n}\n",
  )
}

///|
test "lower phase 3: cond_break_block" {
  assert_eq(
    lower_printed(phase3_cond_break_block()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut rs_0_0 : Int = 0\n  b0~: {\n    let v_1 = 5\n    if p_0 != 0 {\n      rs_0_0 = v_1\n      break b0~\n    } else {\n    }\n    let v_2 = 9\n    rs_0_0 = v_2\n  }\n  let v_3 = rs_0_0\n  return v_3\n}\n",
  )
}

// ---------------------------------------------------------------------------
// Phase 3: 負例（Verifier が本来拒否する形状を lower も LowerError にする）
// ---------------------------------------------------------------------------

///|
/// テスト補助: 手組みの構造化領域。
fn phase3_region(
  label : Int32?,
  params : Array[@ssa.SType],
  param_values : Array[@ssa.ValueId],
  results : Array[@ssa.SType],
  value_param_count : Int32,
  value_result_count : Int32,
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Region {
  {
    label: match label {
      Some(i) => Some({ index: i, })
      None => None
    },
    params,
    param_values,
    results,
    value_param_count,
    value_result_count,
    ops,
    term,
  }
}

///|
test "lower phase 3 rejects: block entry arity mismatch" {
  let child = phase3_region(
    Some(0),
    [@ssa.I32],
    [test_v(0)],
    [],
    1,
    0,
    [],
    @ssa.Yield([]),
  )
  let f = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Block([], child, []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("block entry: 0 argument(s), expected 1"))
}

///|
test "lower phase 3 rejects: block output arity mismatch" {
  let child = phase3_region(Some(0), [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Block([], child, [test_v(0)]))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("block: 1 output(s), expected 0"))
}

///|
test "lower phase 3 rejects: if arm results mismatch" {
  let then_r = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [],
    @ssa.Yield([test_v(1)]),
  )
  let else_r = phase3_region(
    Some(1),
    [],
    [],
    [@ssa.I64],
    0,
    1,
    [],
    @ssa.Yield([test_v(2)]),
  )
  let f = test_func(
    [],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [test_op(0, @ssa.If(test_v(0), [], then_r, else_r, []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("if arm results [i32] != [i64]"))
}

///|
test "lower phase 3 rejects: if arm params mismatch" {
  let then_r = phase3_region(
    Some(0),
    [@ssa.I32],
    [test_v(0)],
    [],
    1,
    0,
    [],
    @ssa.Yield([]),
  )
  let else_r = phase3_region(Some(1), [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.If(test_v(1), [], then_r, else_r, []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("if arm params [i32] != []"))
}

///|
test "lower phase 3 rejects: nested yield arity mismatch" {
  let child = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [],
    @ssa.Yield([]),
  )
  let f = test_func(
    [],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Block([], child, [test_v(1)]))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("yield: 0 argument(s), expected 1"))
}

///|
test "lower phase 3 rejects: br argument arity mismatch" {
  let inner = phase3_region(
    Some(1),
    [],
    [],
    [],
    0,
    0,
    [],
    @ssa.Br({ index: 0, }, []),
  )
  let outer = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [test_op(1, @ssa.Block([], inner, []))],
    @ssa.Unreachable,
  )
  let f = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Block([], outer, [test_v(0)]))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("br: 0 argument(s), expected 1"))
}

///|
test "lower phase 3 rejects: br argument type mismatch" {
  let inner = phase3_region(
    Some(1),
    [],
    [],
    [],
    0,
    0,
    [],
    @ssa.Br({ index: 0, }, [test_v(0)]),
  )
  let outer = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [test_op(1, @ssa.Block([], inner, []))],
    @ssa.Unreachable,
  )
  let f = test_func(
    [],
    [],
    [@ssa.I64, @ssa.I32],
    [test_op(0, @ssa.Block([], outer, [test_v(1)]))],
    @ssa.Unreachable,
  )
  assert_true(
    lower_error(f).contains("br argument v_0 has type i64, expected i32"),
  )
}

///|
test "lower phase 3 rejects: br_table target type mismatch" {
  let inner = phase3_region(
    Some(1),
    [],
    [],
    [],
    0,
    0,
    [],
    @ssa.BrTable(test_v(0), [@ssa.Label({ index: 0, }), @ssa.Function], [
      test_v(1),
    ]),
  )
  let outer = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.I32],
    0,
    1,
    [test_op(1, @ssa.Block([], inner, []))],
    @ssa.Unreachable,
  )
  let f = test_func(
    [],
    [@ssa.I64],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Block([], outer, [test_v(1)]))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("br_table target types"))
}

///|
test "lower phase 3 rejects: br_if condition must be i32" {
  let inner = phase3_region(
    Some(1),
    [],
    [],
    [],
    0,
    0,
    [test_op(1, @ssa.BrIf(test_v(0), @ssa.Label({ index: 0, }), []))],
    @ssa.Unreachable,
  )
  let outer = phase3_region(
    Some(0),
    [],
    [],
    [],
    0,
    0,
    [test_op(1, @ssa.Block([], inner, []))],
    @ssa.Unreachable,
  )
  let f = test_func(
    [],
    [],
    [@ssa.I64],
    [test_op(0, @ssa.Block([], outer, []))],
    @ssa.Unreachable,
  )
  assert_true(
    lower_error(f).contains("br_if cond v_0 has type i64, expected i32"),
  )
}

///|
test "lower phase 3 rejects: nested return arity mismatch" {
  let child = phase3_region(
    Some(0),
    [],
    [],
    [],
    0,
    0,
    [],
    @ssa.Return([test_v(0)]),
  )
  let f = test_func(
    [],
    [@ssa.I32, @ssa.I64],
    [@ssa.I32],
    [test_op(0, @ssa.Block([], child, []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("return: 1 argument(s), expected 2"))
}

///|
test "lower phase 3 rejects: state arity mismatch in a region" {
  let child = phase3_region(Some(0), [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func_full(
    [],
    [],
    [@ssa.I32],
    [@ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.I32(0), test_v(0))),
      test_op(0, @ssa.Block([], child, [])),
    ],
    @ssa.Unreachable,
    [0],
    [(0, test_v(0))],
  )
  assert_true(
    lower_error(f).contains(
      "region params arity 0 != value_param_count 0 + mutable_locals 1",
    ),
  )
}

///|
test "lower phase 3 rejects: duplicate label" {
  let child0 = phase3_region(Some(0), [], [], [], 0, 0, [], @ssa.Yield([]))
  let child1 = phase3_region(Some(0), [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [],
    [],
    [],
    [
      test_op(0, @ssa.Block([], child0, [])),
      test_op(1, @ssa.Block([], child1, [])),
    ],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("duplicate label L0"))
}

///|
test "lower phase 3 rejects: duplicate structural op pos" {
  let child0 = phase3_region(Some(0), [], [], [], 0, 0, [], @ssa.Yield([]))
  let child1 = phase3_region(Some(1), [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [],
    [],
    [],
    [
      test_op(0, @ssa.Block([], child0, [])),
      test_op(0, @ssa.Block([], child1, [])),
    ],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("duplicate structural op pos 0"))
}

///|
test "lower: funcref region result lowers as Int slot" {
  let child = phase3_region(
    Some(0),
    [],
    [],
    [@ssa.FuncRef],
    0,
    1,
    [test_op(0, @ssa.Const(@ssa.NullRef(@ssa.FuncRef), test_v(0)))],
    @ssa.Yield([test_v(0)]),
  )
  let f = test_func(
    [],
    [@ssa.FuncRef],
    [@ssa.FuncRef, @ssa.FuncRef],
    [test_op(0, @ssa.Block([], child, [test_v(1)]))],
    @ssa.Return([test_v(1)]),
  )
  let code = lower_printed(f)
  assert_eq(
    code, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let mut rs_0_0 : Int = -1\n  let v_0 = -1\n  rs_0_0 = v_0\n  let v_1 = rs_0_0\n  return v_1\n}\n",
  )
}

///|
test "lower phase 3 rejects: function-target br_if arity mismatch" {
  let f = test_func(
    [],
    [@ssa.I32, @ssa.I64],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.BrIf(test_v(1), @ssa.Function, [test_v(0)]))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(f).contains("br_if: 1 argument(s), expected 2"))
}

///|
/// Phase 12c: loop の `continue` / `break` で状態 slot (`l_0`) を書き戻さない
/// （`l_0 = v_6` は直前の LocalSet が同じ値を書いている）。値 param slot
/// (`lp_0_0`) と結果 slot (`rs_1_0`) のコピーは従来どおり。
test "lower phase 3: loop_sum" {
  assert_eq(
    lower_printed(phase3_loop_sum()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_0 : Int = p_0\n  let v_1 = 0\n  let mut lp_0_0 : Int = v_1\n  let mut rs_1_0 : Int = 0\n  l0~: while true {\n    let v_2 = lp_0_0\n    let v_3 = l_0\n    let v_4 = v_2 + v_3\n    let v_5 = 2\n    let v_6 = @rt.i32_div_u(v_3, v_5)\n    l_0 = v_6\n    if v_6 != 0 {\n      lp_0_0 = v_4\n      continue l0~\n    } else {\n    }\n    rs_1_0 = v_4\n    break l0~\n  }\n  let v_7 = rs_1_0\n  return v_7\n}\n",
  )
}

///|
/// Phase 12c: `continue` / `break` の状態 slot コピー除去。直前の LocalSet
/// (`l_1 = v_5`, `l_0 = v_7`) が既に状態 slot を更新している。
test "lower phase 3: state_loop" {
  assert_eq(
    lower_printed(phase3_state_loop()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_0 : Int = p_0\n  let mut l_1 : Int = 0\n  let v_2 = 0\n  l_1 = v_2\n  l0~: while true {\n    let v_3 = l_0\n    let v_4 = l_1\n    let v_5 = v_4 + v_3\n    l_1 = v_5\n    let v_6 = 2\n    let v_7 = @rt.i32_div_u(v_3, v_6)\n    l_0 = v_7\n    let v_8 = v_7\n    if v_8 != 0 {\n      continue l0~\n    } else {\n    }\n    break l0~\n  }\n  let v_10 = l_1\n  return v_10\n}\n",
  )
}

///|
test "lower phase 3: if_div" {
  assert_eq(
    lower_printed(phase3_if_div()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : Int) -> Int {\n  let mut rs_1_0 : Int = 0\n  if p_0 != 0 {\n    let v_3 = @rt.i32_div_s(p_1, p_2)\n    rs_1_0 = v_3\n  } else {\n    let v_4 = 7\n    rs_1_0 = v_4\n  }\n  let v_5 = rs_1_0\n  return v_5\n}\n",
  )
}

///|
/// if のブロック引数（params）を両枝で束縛し、結果 slot へ書く正常系。
fn phase3_if_params() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.const_i32(10)
  b.local_get(0)
  b.if_([@ssa.I32], [@ssa.I32])
  b.const_i32(1)
  b.bin(@ssa.I32Add)
  b.else_()
  b.const_i32(2)
  b.bin(@ssa.I32Add)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
/// if ラベルへの条件付き脱出（br_if）。非分岐側は then の残りを実行する。
fn phase3_if_cond_break() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.if_([], [@ssa.I32])
  b.const_i32(5)
  b.local_get(1)
  b.br_if(0)
  b.const_i32(9)
  b.bin(@ssa.I32Add)
  b.else_()
  b.const_i32(7)
  b.end_if()
  b.fallthrough()
  b.finish()
}

///|
test "lower phase 3: if_params" {
  assert_eq(
    lower_printed(phase3_if_params()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 10\n  let mut rs_2_0 : Int = 0\n  if p_0 != 0 {\n    let v_2 = v_1\n    let v_3 = 1\n    let v_4 = v_2 + v_3\n    rs_2_0 = v_4\n  } else {\n    let v_5 = v_1\n    let v_6 = 2\n    let v_7 = v_5 + v_6\n    rs_2_0 = v_7\n  }\n  let v_8 = rs_2_0\n  return v_8\n}\n",
  )
}

///|
test "lower phase 3: if_cond_break" {
  assert_eq(
    lower_printed(phase3_if_cond_break()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let mut rs_1_0 : Int = 0\n  i0~: {\n    if p_0 != 0 {\n      let v_2 = 5\n      if p_1 != 0 {\n        rs_1_0 = v_2\n        break i0~\n      } else {\n      }\n      let v_3 = 9\n      let v_4 = v_2 + v_3\n      rs_1_0 = v_4\n    } else {\n      let v_5 = 7\n      rs_1_0 = v_5\n    }\n  }\n  let v_6 = rs_1_0\n  return v_6\n}\n",
  )
}

///|
test "lower phase 3: br_table_blocks" {
  // IR の targets は先頭が default。index 0 はターゲット列の先頭（外側 block）、
  // それ以外は default（内側 block）へ分岐し、+100 の経路差が値に出る。
  assert_eq(
    lower_printed(phase3_br_table_blocks()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut rs_0_0 : Int = 0\n  b0~: {\n    let mut rs_1_0 : Int = 0\n    b1~: {\n      let v_1 = 11\n      match p_0 {\n        0 => {\n          rs_0_0 = v_1\n          break b0~\n        }\n        _ => {\n          rs_1_0 = v_1\n          break b1~\n        }\n      }\n    }\n    let v_2 = rs_1_0\n    let v_3 = 100\n    let v_4 = v_2 + v_3\n    rs_0_0 = v_4\n  }\n  let v_5 = rs_0_0\n  return v_5\n}\n",
  )
}

///|
/// if の枝内からの明示 return（状態は破棄して Func.results のみ返す）。
fn phase3_nested_return() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.if_([], [])
  b.const_i32(42)
  b.return_()
  b.else_()
  b.end_if()
  b.const_i32(7)
  b.fallthrough()
  b.finish()
}

///|
/// if の枝内からの多値 return（タプル）。
fn phase3_nested_multi_return() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([@ssa.I32], [@ssa.I32, @ssa.I64], [])
  b.local_get(0)
  b.if_([], [])
  b.const_i32(1)
  b.const_i64(2L)
  b.return_()
  b.else_()
  b.end_if()
  b.const_i32(3)
  b.const_i64(4L)
  b.fallthrough()
  b.finish()
}

///|
/// 多値 block の自己ラベル脱出（2 個の結果 slot へのコピー）。
fn phase3_block_multi_br() -> @ssa.Func raise @ssa.BuildError {
  let b = @ssa.Builder::new([], [@ssa.I32, @ssa.I64], [])
  b.block([], [@ssa.I32, @ssa.I64])
  b.const_i32(1)
  b.const_i64(2L)
  b.br(0)
  b.end_block()
  b.fallthrough()
  b.finish()
}

///|
test "lower phase 3: nested_return" {
  assert_eq(
    lower_printed(phase3_nested_return()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  if p_0 != 0 {\n    let v_1 = 42\n    return v_1\n  } else {\n  }\n  let v_2 = 7\n  return v_2\n}\n",
  )
}

///|
test "lower phase 3: nested_multi_return" {
  assert_eq(
    lower_printed(phase3_nested_multi_return()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> (Int, Int64) {\n  if p_0 != 0 {\n    let v_1 = 1\n    let v_2 = 2L\n    return (v_1, v_2)\n  } else {\n  }\n  let v_3 = 3\n  let v_4 = 4L\n  return (v_3, v_4)\n}\n",
  )
}

///|
test "lower phase 3: block_multi_br" {
  assert_eq(
    lower_printed(phase3_block_multi_br()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> (Int, Int64) {\n  let mut rs_0_0 : Int = 0\n  let mut rs_0_1 : Int64 = 0L\n  b0~: {\n    let v_0 = 1\n    let v_1 = 2L\n    rs_0_0 = v_0\n    rs_0_1 = v_1\n    break b0~\n  }\n  let v_2 = rs_0_0\n  let v_3 = rs_0_1\n  return (v_2, v_3)\n}\n",
  )
}

///|
test "lower: non-zero synthetic local init is rejected" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(-1, @ssa.Const(@ssa.I32(42), test_v(0)))],
    @ssa.Yield([test_v(0)]),
    [0],
    [(0, test_v(0))],
  )
  assert_true(lower_error(f).contains("zero literal"))
}

///|
// ---------------------------------------------------------------------------
// Phase 4: i32/i64 の全算術・比較・変換
// ---------------------------------------------------------------------------

///|
/// Phase 4 テスト補助: 2 引数 1 結果の二項演算関数（`v_2 = op(p_0, p_1)`）。
fn p4_bin_func(op : @ssa.BinOp, ty : @ssa.SType) -> @ssa.Func {
  test_func(
    [ty, ty],
    [ty],
    [ty, ty, ty],
    [test_op(2, @ssa.Bin(op, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
}

///|
/// Phase 4 テスト補助: 1 引数 1 結果の単項演算関数（`v_1 = op(p_0)`）。
fn p4_un_func(
  op : @ssa.UnOp,
  in_ty : @ssa.SType,
  out_ty : @ssa.SType,
) -> @ssa.Func {
  test_func(
    [in_ty],
    [out_ty],
    [in_ty, out_ty],
    [test_op(1, @ssa.Un(op, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
}

///|
/// Phase 4 テスト補助: 2 引数 1 結果の比較関数（`v_2 = cmp(p_0, p_1)` : i32）。
fn p4_cmp_func(op : @ssa.CmpOp, ty : @ssa.SType) -> @ssa.Func {
  test_func(
    [ty, ty],
    [@ssa.I32],
    [ty, ty, @ssa.I32],
    [test_op(2, @ssa.Cmp(op, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
}

///|
/// Phase 4 テスト補助: 完全な golden 文字列を組み立てる
/// （`params` は `"p_0 : Int"` 形式、`stmts` はインデントなし）。
fn p4_golden(
  params : Array[String],
  result : String,
  stmts : Array[String],
) -> String {
  let sb = StringBuilder()
  sb.write_string("///|\npub fn f_0(rt : @rt.Runtime")
  for p in params {
    sb.write_string(", " + p)
  }
  sb.write_string(") -> " + result + " {\n")
  for line in stmts {
    sb.write_string("  " + line + "\n")
  }
  sb.write_string("}\n")
  sb.to_string()
}

///|
test "lower phase 4: i32 binary ops golden" {
  let cases : Array[(@ssa.BinOp, String)] = [
    (@ssa.I32Add, "p_0 + p_1"),
    (@ssa.I32Sub, "p_0 - p_1"),
    (@ssa.I32Mul, "p_0 * p_1"),
    (@ssa.I32DivS, "@rt.i32_div_s(p_0, p_1)"),
    (@ssa.I32DivU, "@rt.i32_div_u(p_0, p_1)"),
    (@ssa.I32RemS, "@rt.i32_rem_s(p_0, p_1)"),
    (@ssa.I32RemU, "@rt.i32_rem_u(p_0, p_1)"),
    (@ssa.I32And, "p_0 & p_1"),
    (@ssa.I32Or, "p_0 | p_1"),
    (@ssa.I32Xor, "p_0 ^ p_1"),
    (@ssa.I32Shl, "@rt.i32_shl(p_0, p_1)"),
    (@ssa.I32ShrS, "@rt.i32_shr_s(p_0, p_1)"),
    (@ssa.I32ShrU, "@rt.i32_shr_u(p_0, p_1)"),
    (@ssa.I32Rotl, "@rt.i32_rotl(p_0, p_1)"),
    (@ssa.I32Rotr, "@rt.i32_rotr(p_0, p_1)"),
  ]
  let golden_params = ["p_0 : Int", "p_1 : Int"]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(golden_params, "Int", [
      "let v_2 = " + expr,
      "return v_2",
    ])
    assert_eq(lower_printed(p4_bin_func(op, @ssa.I32)), golden)
  }
}

///|
test "lower phase 4: i64 binary ops golden" {
  let cases : Array[(@ssa.BinOp, String)] = [
    (@ssa.I64Add, "p_0 + p_1"),
    (@ssa.I64Sub, "p_0 - p_1"),
    (@ssa.I64Mul, "p_0 * p_1"),
    (@ssa.I64DivS, "@rt.i64_div_s(p_0, p_1)"),
    (@ssa.I64DivU, "@rt.i64_div_u(p_0, p_1)"),
    (@ssa.I64RemS, "@rt.i64_rem_s(p_0, p_1)"),
    (@ssa.I64RemU, "@rt.i64_rem_u(p_0, p_1)"),
    (@ssa.I64And, "p_0 & p_1"),
    (@ssa.I64Or, "p_0 | p_1"),
    (@ssa.I64Xor, "p_0 ^ p_1"),
    (@ssa.I64Shl, "@rt.i64_shl(p_0, p_1)"),
    (@ssa.I64ShrS, "@rt.i64_shr_s(p_0, p_1)"),
    (@ssa.I64ShrU, "@rt.i64_shr_u(p_0, p_1)"),
    (@ssa.I64Rotl, "@rt.i64_rotl(p_0, p_1)"),
    (@ssa.I64Rotr, "@rt.i64_rotr(p_0, p_1)"),
  ]
  let golden_params = ["p_0 : Int64", "p_1 : Int64"]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(golden_params, "Int64", [
      "let v_2 = " + expr,
      "return v_2",
    ])
    assert_eq(lower_printed(p4_bin_func(op, @ssa.I64)), golden)
  }
}

///|
test "lower phase 4: i32 unary ops golden" {
  let cases : Array[(@ssa.UnOp, String)] = [
    (@ssa.I32Clz, "@rt.i32_clz(p_0)"),
    (@ssa.I32Ctz, "@rt.i32_ctz(p_0)"),
    (@ssa.I32Popcnt, "@rt.i32_popcnt(p_0)"),
    (@ssa.I32Eqz, "@rt.b2i(p_0 == 0)"),
    (@ssa.I32Extend8S, "@rt.i32_extend8_s(p_0)"),
    (@ssa.I32Extend16S, "@rt.i32_extend16_s(p_0)"),
  ]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(["p_0 : Int"], "Int", [
      "let v_1 = " + expr,
      "return v_1",
    ])
    assert_eq(lower_printed(p4_un_func(op, @ssa.I32, @ssa.I32)), golden)
  }
}

///|
test "lower phase 4: i64 unary ops golden" {
  let cases : Array[(@ssa.UnOp, String)] = [
    (@ssa.I64Clz, "@rt.i64_clz(p_0)"),
    (@ssa.I64Ctz, "@rt.i64_ctz(p_0)"),
    (@ssa.I64Popcnt, "@rt.i64_popcnt(p_0)"),
    (@ssa.I64Extend8S, "@rt.i64_extend8_s(p_0)"),
    (@ssa.I64Extend16S, "@rt.i64_extend16_s(p_0)"),
    (@ssa.I64Extend32S, "@rt.i64_extend32_s(p_0)"),
  ]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(["p_0 : Int64"], "Int64", [
      "let v_1 = " + expr,
      "return v_1",
    ])
    assert_eq(lower_printed(p4_un_func(op, @ssa.I64, @ssa.I64)), golden)
  }
  // i64.eqz は結果が i32（`@rt.b2i(...)` で 0/1 化）。
  let eqz = p4_un_func(@ssa.I64Eqz, @ssa.I64, @ssa.I32)
  assert_eq(
    lower_printed(eqz),
    p4_golden(["p_0 : Int64"], "Int", [
      "let v_1 = @rt.b2i(p_0 == 0L)", "return v_1",
    ]),
  )
}

///|
test "lower phase 4: i32/i64 wrap and extend conversions" {
  // i32.wrap_i64: Int64 -> Int は Legacy と同じ `to_int()`。
  assert_eq(
    lower_printed(p4_un_func(@ssa.I32WrapI64, @ssa.I64, @ssa.I32)),
    p4_golden(["p_0 : Int64"], "Int", ["let v_1 = p_0.to_int()", "return v_1"]),
  )
  // i64.extend_i32_s: Int -> Int64 は `to_int64()`。
  assert_eq(
    lower_printed(p4_un_func(@ssa.I64ExtendI32S, @ssa.I32, @ssa.I64)),
    p4_golden(["p_0 : Int"], "Int64", ["let v_1 = p_0.to_int64()", "return v_1"]),
  )
  // i64.extend_i32_u: 符号なし拡張は reinterpret 連鎖（Legacy と同じ）。
  assert_eq(
    lower_printed(p4_un_func(@ssa.I64ExtendI32U, @ssa.I32, @ssa.I64)),
    p4_golden(["p_0 : Int"], "Int64", [
      "let v_1 = p_0.reinterpret_as_uint().to_uint64().reinterpret_as_int64()", "return v_1",
    ]),
  )
}

///|
test "lower phase 4: i32 comparison ops golden" {
  let cases : Array[(@ssa.CmpOp, String)] = [
    (@ssa.I32Eq, "@rt.b2i(p_0 == p_1)"),
    (@ssa.I32Ne, "@rt.b2i(p_0 != p_1)"),
    (@ssa.I32LtS, "@rt.b2i(p_0 < p_1)"),
    (
      @ssa.I32LtU,
      "@rt.b2i(p_0.reinterpret_as_uint() < p_1.reinterpret_as_uint())",
    ),
    (@ssa.I32GtS, "@rt.b2i(p_0 > p_1)"),
    (
      @ssa.I32GtU,
      "@rt.b2i(p_0.reinterpret_as_uint() > p_1.reinterpret_as_uint())",
    ),
    (@ssa.I32LeS, "@rt.b2i(p_0 <= p_1)"),
    (
      @ssa.I32LeU,
      "@rt.b2i(p_0.reinterpret_as_uint() <= p_1.reinterpret_as_uint())",
    ),
    (@ssa.I32GeS, "@rt.b2i(p_0 >= p_1)"),
    (
      @ssa.I32GeU,
      "@rt.b2i(p_0.reinterpret_as_uint() >= p_1.reinterpret_as_uint())",
    ),
  ]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(["p_0 : Int", "p_1 : Int"], "Int", [
      "let v_2 = " + expr,
      "return v_2",
    ])
    assert_eq(lower_printed(p4_cmp_func(op, @ssa.I32)), golden)
  }
}

///|
test "lower phase 4: i64 comparison ops golden" {
  let cases : Array[(@ssa.CmpOp, String)] = [
    (@ssa.I64Eq, "@rt.b2i(p_0 == p_1)"),
    (@ssa.I64Ne, "@rt.b2i(p_0 != p_1)"),
    (@ssa.I64LtS, "@rt.b2i(p_0 < p_1)"),
    (
      @ssa.I64LtU,
      "@rt.b2i(p_0.reinterpret_as_uint64() < p_1.reinterpret_as_uint64())",
    ),
    (@ssa.I64GtS, "@rt.b2i(p_0 > p_1)"),
    (
      @ssa.I64GtU,
      "@rt.b2i(p_0.reinterpret_as_uint64() > p_1.reinterpret_as_uint64())",
    ),
    (@ssa.I64LeS, "@rt.b2i(p_0 <= p_1)"),
    (
      @ssa.I64LeU,
      "@rt.b2i(p_0.reinterpret_as_uint64() <= p_1.reinterpret_as_uint64())",
    ),
    (@ssa.I64GeS, "@rt.b2i(p_0 >= p_1)"),
    (
      @ssa.I64GeU,
      "@rt.b2i(p_0.reinterpret_as_uint64() >= p_1.reinterpret_as_uint64())",
    ),
  ]
  for entry in cases {
    let (op, expr) = entry
    let golden = p4_golden(["p_0 : Int64", "p_1 : Int64"], "Int", [
      "let v_2 = " + expr,
      "return v_2",
    ])
    assert_eq(lower_printed(p4_cmp_func(op, @ssa.I64)), golden)
  }
}

///|
test "lower phase 4: i64.const literal forms" {
  let neg = test_func(
    [],
    [@ssa.I64],
    [@ssa.I64],
    [test_op(0, @ssa.Const(@ssa.I64(-1L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(neg),
    p4_golden([], "Int64", ["let v_0 = -1L", "return v_0"]),
  )
  let max = test_func(
    [],
    [@ssa.I64],
    [@ssa.I64],
    [test_op(0, @ssa.Const(@ssa.I64(9223372036854775807L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(max),
    p4_golden([], "Int64", ["let v_0 = 9223372036854775807L", "return v_0"]),
  )
}

///|
test "lower phase 4: pure un/cmp results are DCE'd, rem is kept" {
  // 未使用の単項（純粋・非 trap）と比較は式ごと落ちる。
  let un_unused = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Un(@ssa.I32Clz, test_v(0), test_v(1))),
      test_op(2, @ssa.Const(@ssa.I32(7), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(un_unused),
    p4_golden(["p_0 : Int"], "Int", ["let v_2 = 7", "return v_2"]),
  )
  let cmp_unused = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(2, @ssa.Cmp(@ssa.I32LtS, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I32(9), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(cmp_unused),
    p4_golden(["p_0 : Int", "p_1 : Int"], "Int", ["let v_3 = 9", "return v_3"]),
  )
  // 未使用でも rem は trap し得るので `let _ = ...` で残す（div と同じ）。
  let rem_unused = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(2, @ssa.Bin(@ssa.I32RemS, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I32(11), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(rem_unused),
    p4_golden(["p_0 : Int", "p_1 : Int"], "Int", [
      "let _ = @rt.i32_rem_s(p_0, p_1)", "let v_3 = 11", "return v_3",
    ]),
  )
  let rem_u64_unused = test_func(
    [@ssa.I64, @ssa.I64],
    [@ssa.I64],
    [@ssa.I64, @ssa.I64, @ssa.I64, @ssa.I64],
    [
      test_op(2, @ssa.Bin(@ssa.I64RemU, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I64(13L), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(rem_u64_unused),
    p4_golden(["p_0 : Int64", "p_1 : Int64"], "Int64", [
      "let _ = @rt.i64_rem_u(p_0, p_1)", "let v_3 = 13L", "return v_3",
    ]),
  )
}

///|
test "lower phase 4: op values feed structured control" {
  // 比較結果を if 条件に使う形（比較は i32 値なので既存の `!= 0` 条件で分岐）。
  let b = @ssa.Builder::new([@ssa.I32, @ssa.I32], [@ssa.I32], [])
  b.local_get(0)
  b.local_get(1)
  b.cmp(@ssa.I32LtS)
  b.if_([], [@ssa.I32])
  b.const_i32(1)
  b.else_()
  b.const_i32(2)
  b.end_if()
  b.fallthrough()
  let f = b.finish()
  let printed = lower_printed(f)
  assert_true(printed.contains("let v_2 = @rt.b2i(p_0 < p_1)"))
  assert_true(printed.contains("if v_2 != 0 {"))
}

///|
test "lower phase 4 rejects: un operand type mismatch" {
  let f = p4_un_func(@ssa.I32Clz, @ssa.I64, @ssa.I32)
  assert_true(
    lower_error(f).contains("un input v_0 has type i64, expected i32"),
  )
}

///|
test "lower phase 4 rejects: un result type mismatch" {
  let f = p4_un_func(@ssa.I32WrapI64, @ssa.I64, @ssa.I64)
  assert_true(
    lower_error(f).contains("un result v_1 has type i64, expected i32"),
  )
}

///|
test "lower phase 4 rejects: cmp result must be i32" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [test_op(2, @ssa.Cmp(@ssa.I32Eq, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(f).contains("cmp result v_2 has type i64, expected i32"),
  )
}

///|
test "lower phase 4 rejects: cmp operand type mismatch" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(2, @ssa.Cmp(@ssa.I64LtS, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_true(lower_error(f).contains("cmp lhs v_0 has type i32, expected i64"))
}

///|
test "lower phase 4: un/cmp forms are deterministic" {
  let f = p4_cmp_func(@ssa.I32LtU, @ssa.I32)
  let a = lower_printed(f)
  let b = lower_printed(f)
  assert_eq(a, b)
  assert_true(a.has_suffix("}\n"))
  assert_false(a.has_suffix("\n\n"))
}

///|
/// SIMD S1: `v128.const` 2 個 → `v128.xor` → `i32x4.extract_lane 3` → return。
fn simd_s1_func() -> @ssa.Func {
  test_func(
    [],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(
        0,
        @ssa.Const(
          @ssa.V128(0x0123456789abcdefL, 0xfedcba9876543210L),
          test_v(0),
        ),
      ),
      test_op(
        1,
        @ssa.Const(
          @ssa.V128(0x0000000100000002L, 0x0000000300000004L),
          test_v(1),
        ),
      ),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.ExtractLane(@ssa.I32x4, 3, test_v(2), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
}

///|
/// SIMD S1: const 2 個（LE 2 ワード）→ xor → extract の生成 golden。
/// 定数は `@simd.i32x4_const(w0, w1, w2, w3)` の LE 32bit lane へ分解される。
test "lower simd s1: v128.const / v128.xor / i32x4.extract_lane golden" {
  assert_eq(
    lower_printed(simd_s1_func()),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = @simd.i32x4_const(0x89abcdef, 0x01234567, 0x76543210, 0xfedcba98)\n  let v_1 = @simd.i32x4_const(0x00000002, 0x00000001, 0x00000004, 0x00000003)\n  let v_2 = @simd.v128_xor(v_0, v_1)\n  let v_3 = @simd.i32x4_extract_lane(v_2, 3).reinterpret_as_int()\n  return v_3\n}\n",
  )
  // 決定性（同一 IR から常に同一文字列）。
  assert_eq(lower_printed(simd_s1_func()), lower_printed(simd_s1_func()))
}

///|
/// SIMD S1: 未使用の v128 値は純粋演算として DCE され、後続の i32 値だけが残る。
test "lower simd s1: unused v128 const/xor/extract are dropped" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.V128(1L, 2L), test_v(0))),
      test_op(1, @ssa.Const(@ssa.V128(3L, 4L), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(2), test_v(3))),
      test_op(4, @ssa.Const(@ssa.I32(7), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_4 = 7\n  return v_4\n}\n",
  )
}

///|
/// SIMD S1: lane は 0..3 の即値。範囲外は LowerError（黙って描画しない）。
test "lower simd s1: extract_lane rejects lane out of range" {
  let make = fn(lane : Int32) -> @ssa.Func {
    test_func(
      [],
      [@ssa.I32],
      [@ssa.V128, @ssa.I32],
      [
        test_op(0, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
        test_op(1, @ssa.ExtractLane(@ssa.I32x4, lane, test_v(0), test_v(1))),
      ],
      @ssa.Return([test_v(1)]),
    )
  }
  let msg4 = lower_error(make(4))
  assert_true(msg4.contains("i32x4.extract_lane lane 4 is out of range 0..3"))
  let msg_neg = lower_error(make(-1))
  assert_true(
    msg_neg.contains("i32x4.extract_lane lane -1 is out of range 0..3"),
  )
  // lane 0..3 は lower できる。
  for lane in [0, 1, 2, 3] {
    let printed = lower_printed(make(lane))
    assert_true(
      printed.contains(
        "let v_1 = @simd.i32x4_extract_lane(v_0, \{lane}).reinterpret_as_int()",
      ),
    )
  }
}

///|
/// SIMD S1: 入力・出力の型不一致は LowerError。
test "lower simd s1: extract_lane type errors are LowerError" {
  // 入力が v128 でない。
  let bad_input = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(0), test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_input).contains(
      "i32x4.extract_lane input v_0 has type i32, expected v128",
    ),
  )
  // 出力が i32 でない。
  let bad_output = test_func(
    [],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
      test_op(1, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(0), test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_output).contains(
      "i32x4.extract_lane output v_1 has type v128, expected i32",
    ),
  )
}

///|
/// SIMD S1: v128.xor は両辺 v128・出力 v128。不一致は LowerError。
test "lower simd s1: v128.xor type errors are LowerError" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.Const(@ssa.V128(0L, 0L), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(0), test_v(1), test_v(2))),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(f).contains("bin lhs v_0 has type i32, expected v128"),
  )
}

///|
/// SIMD S2: v128 は関数境界（引数・戻り値）で lower できる。
test "lower simd s2: v128 param and return" {
  let identity = test_func(
    [@ssa.V128],
    [@ssa.V128],
    [@ssa.V128],
    [],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(identity),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n  return p_0\n}\n",
  )
  // v128 と i32 の混在シグネチャ（param の順序・型名を固定）。
  let mixed = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32],
    [],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(mixed),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int {\n  return p_1\n}\n",
  )
}

///|
/// SIMD S2: 可変 v128 local は先頭で `let mut l_0 : V128 = @simd.i32x4_const(...)`
/// にゼロ初期化され、local.set / local.get が slot 経由で lower される。
test "lower simd s2: mutable v128 local zero-init / set / get" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
      test_op(
        0,
        @ssa.Const(
          @ssa.V128(0x0123456789abcdefL, 0xfedcba9876543210L),
          test_v(1),
        ),
      ),
      test_op(1, @ssa.LocalSet(0, test_v(1))),
      test_op(2, @ssa.LocalGet(0, test_v(2))),
      test_op(3, @ssa.ExtractLane(@ssa.I32x4, 2, test_v(2), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut l_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0x89abcdef, 0x01234567, 0x76543210, 0xfedcba98)\n" +
    "  l_0 = v_1\n" +
    "  let v_2 = l_0\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 2).reinterpret_as_int()\n" +
    "  return v_3\n}\n",
  )
}

///|
/// SIMD S2: 不変 v128 local（書き込みの無い local）はゼロ初期化 Const を
/// 通常の let として実体化する（`let mut` にはしない）。
test "lower simd s2: immutable v128 local zero-init is a plain let" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
      test_op(0, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(0), test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
    [],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_extract_lane(v_0, 0).reinterpret_as_int()\n" +
    "  return v_1\n}\n",
  )
}

///|
/// SIMD S2: v128 の local.tee は slot 更新 + 結果値の別名を出す。
test "lower simd s2: v128 local.tee updates the slot and yields the value" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
      test_op(0, @ssa.Const(@ssa.V128(-1L, 0L), test_v(1))),
      test_op(1, @ssa.LocalTee(0, test_v(1), test_v(2))),
      test_op(2, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(2), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut l_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0xffffffff, 0xffffffff, 0x00000000, 0x00000000)\n" +
    "  l_0 = v_1\n" +
    "  let v_2 = v_1\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  return v_3\n}\n",
  )
}

///|
/// SIMD S2: select の v128 オペランドは値返し if として型付きで lower される
/// （typed select の注釈は不要）。
test "lower simd s2: select on v128 operands" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Select(test_v(2), test_v(0), test_v(1), test_v(3)))],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n" +
    "  let v_3 = if p_2 != 0 { p_0 } else { p_1 }\n" +
    "  return v_3\n}\n",
  )
}

///|
/// SIMD S1: v128 定数の出力型が v128 でなければ LowerError。
test "lower simd s1: v128 const output type mismatch" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.V128(1L, 2L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_true(
    lower_error(f).contains("const output v_0 has type i32, expected v128"),
  )
}

///|
/// SIMD S2: extract 1 個だけの関数（形状・lane 指定）。
fn simd_extract_func(kind : @ssa.V128LaneKind, lane : Int32) -> @ssa.Func {
  let out_ty = kind.extract_result_type()
  test_func(
    [@ssa.V128],
    [out_ty],
    [@ssa.V128, out_ty],
    [test_op(0, @ssa.ExtractLane(kind, lane, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
}

///|
/// SIMD S2: replace 1 個だけの関数（v128 とスカラーを引数に取る）。
fn simd_replace_func(kind : @ssa.V128LaneKind, lane : Int32) -> @ssa.Func {
  let scalar_ty = kind.scalar_type()
  test_func(
    [@ssa.V128, scalar_ty],
    [@ssa.V128],
    [@ssa.V128, scalar_ty, @ssa.V128],
    [test_op(0, @ssa.ReplaceLane(kind, lane, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
}

///|
/// SIMD S2: splat 1 個だけの関数（スカラー引数）。
fn simd_splat_func(kind : @ssa.V128LaneKind) -> @ssa.Func {
  let scalar_ty = kind.scalar_type()
  test_func(
    [scalar_ty],
    [@ssa.V128],
    [scalar_ty, @ssa.V128],
    [test_op(0, @ssa.Splat(kind, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
}

///|
/// SIMD S2: v128 引数 1 個を取る単項 lane 演算の関数（bitmask/all_true/
/// any_true）。
fn simd_v128_unary_func(
  build : (@ssa.ValueId, @ssa.ValueId) -> @ssa.OpKind,
) -> @ssa.Func {
  test_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32],
    [test_op(0, build(test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
}

///|
/// SIMD S2: extract の 6 shape の生成 golden。API 名（_s/_u）・lane 順・
/// 戻り値の再解釈（i32/i64）を shape ごとに固定する。
test "lower simd s2: extract lane golden for all shapes" {
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I8x16S, 0)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i8x16_extract_lane_s(p_0, 0).reinterpret_as_int()\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I8x16U, 15)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i8x16_extract_lane_u(p_0, 15).reinterpret_as_int()\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I16x8S, 0)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i16x8_extract_lane_s(p_0, 0).reinterpret_as_int()\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I16x8U, 7)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i16x8_extract_lane_u(p_0, 7).reinterpret_as_int()\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I32x4, 2)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i32x4_extract_lane(p_0, 2).reinterpret_as_int()\n  return v_1\n}\n",
  )
  // i64x2 は Int64 戻り + reinterpret_as_int64。
  assert_eq(
    lower_printed(simd_extract_func(@ssa.I64x2, 1)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int64 {\n  let v_1 = @simd.i64x2_extract_lane(p_0, 1).reinterpret_as_int64()\n  return v_1\n}\n",
  )
}

///|
/// SIMD S2: replace の 4 幅の生成 golden。スカラー型（i32/i64）と
/// ビット再解釈（reinterpret_as_uint / reinterpret_as_uint64）を固定する。
test "lower simd s2: replace lane golden for all widths" {
  assert_eq(
    lower_printed(simd_replace_func(@ssa.I8x16U, 4)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  let v_2 = @simd.i8x16_replace_lane(p_0, p_1.reinterpret_as_uint(), 4)\n  return v_2\n}\n",
  )
  assert_eq(
    lower_printed(simd_replace_func(@ssa.I16x8U, 7)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  let v_2 = @simd.i16x8_replace_lane(p_0, p_1.reinterpret_as_uint(), 7)\n  return v_2\n}\n",
  )
  assert_eq(
    lower_printed(simd_replace_func(@ssa.I32x4, 3)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  let v_2 = @simd.i32x4_replace_lane(p_0, p_1.reinterpret_as_uint(), 3)\n  return v_2\n}\n",
  )
  assert_eq(
    lower_printed(simd_replace_func(@ssa.I64x2, 1)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int64) -> V128 {\n  let v_2 = @simd.i64x2_replace_lane(p_0, p_1.reinterpret_as_uint64(), 1)\n  return v_2\n}\n",
  )
}

///|
/// SIMD S2: splat の 4 幅の生成 golden。i8x16=Byte / i16x8=UInt16 /
/// i32x4=UInt32 / i64x2=UInt64 への引数適合を固定する。
test "lower simd s2: splat golden for all widths" {
  assert_eq(
    lower_printed(simd_splat_func(@ssa.I8x16U)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let v_1 = @simd.i8x16_splat(p_0.to_byte())\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_splat_func(@ssa.I16x8U)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let v_1 = @simd.i16x8_splat(p_0.to_uint16())\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_splat_func(@ssa.I32x4)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let v_1 = @simd.i32x4_splat(p_0.reinterpret_as_uint())\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_splat_func(@ssa.I64x2)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> V128 {\n  let v_1 = @simd.i64x2_splat(p_0.reinterpret_as_uint64())\n  return v_1\n}\n",
  )
}

///|
/// SIMD S2: bitmask の 4 幅と、all_true / any_true の Bool→b2i 経路の golden。
test "lower simd s2: bitmask and bool lane ops golden" {
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.Bitmask(@ssa.I8x16U, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i8x16_bitmask(p_0)\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.Bitmask(@ssa.I16x8U, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i16x8_bitmask(p_0)\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.Bitmask(@ssa.I32x4, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i32x4_bitmask(p_0)\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.Bitmask(@ssa.I64x2, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @simd.i64x2_bitmask(p_0)\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.AllTrue(@ssa.I8x16U, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @rt.b2i(@simd.i8x16_all_true(p_0))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.AllTrue(@ssa.I16x8U, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @rt.b2i(@simd.i16x8_all_true(p_0))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.AllTrue(@ssa.I32x4, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @rt.b2i(@simd.i32x4_all_true(p_0))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(
      simd_v128_unary_func(fn(a, b) { @ssa.AllTrue(@ssa.I64x2, a, b) }),
    ),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @rt.b2i(@simd.i64x2_all_true(p_0))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(simd_v128_unary_func(fn(a, b) { @ssa.AnyTrue(a, b) })),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = @rt.b2i(@simd.v128_any_true(p_0))\n  return v_1\n}\n",
  )
}

///|
/// SIMD S2: 未使用の lane 演算は純粋演算として DCE され、必要な値だけが残る。
test "lower simd s2: unused lane ops are dropped" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.V128(1L, 2L), test_v(0))),
      test_op(1, @ssa.Const(@ssa.I32(1), test_v(1))),
      test_op(
        2,
        @ssa.ReplaceLane(@ssa.I32x4, 0, test_v(0), test_v(1), test_v(2)),
      ),
      test_op(3, @ssa.Splat(@ssa.I32x4, test_v(1), test_v(3))),
      test_op(4, @ssa.Bitmask(@ssa.I32x4, test_v(0), test_v(4))),
      test_op(5, @ssa.AnyTrue(test_v(0), test_v(5))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = @simd.i32x4_const(0x00000001, 0x00000000, 0x00000002, 0x00000000)\n  let v_4 = @simd.i32x4_bitmask(v_0)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S2: lane 範囲外は LowerError。extract/replace の全 shape を検査する。
test "lower simd s2: lane range errors for every shape" {
  // (shape, 不正 lane, 最大 lane)
  let cases : Array[(@ssa.V128LaneKind, Int32, Int32)] = [
    (@ssa.I8x16S, 16, 15),
    (@ssa.I8x16U, -1, 15),
    (@ssa.I16x8S, 8, 7),
    (@ssa.I16x8U, -1, 7),
    (@ssa.I32x4, 4, 3),
    (@ssa.I32x4, -1, 3),
    (@ssa.I64x2, 2, 1),
    (@ssa.I64x2, -1, 1),
  ]
  for entry in cases {
    let (kind, bad, max_lane) = entry
    let mnemonic = kind.extract_mnemonic()
    let msg = lower_error(simd_extract_func(kind, bad))
    assert_true(
      msg.contains("\{mnemonic} lane \{bad} is out of range 0..\{max_lane}"),
    )
  }
  // replace も同じ範囲規則。
  let replace_msg = lower_error(simd_replace_func(@ssa.I8x16U, 16))
  assert_true(
    replace_msg.contains("i8x16.replace_lane lane 16 is out of range 0..15"),
  )
  let replace_i64_msg = lower_error(simd_replace_func(@ssa.I64x2, -1))
  assert_true(
    replace_i64_msg.contains("i64x2.replace_lane lane -1 is out of range 0..1"),
  )
}

///|
/// SIMD S2: lane 命令の型不一致は LowerError（黙って別型へ変換しない）。
test "lower simd s2: lane op type errors are LowerError" {
  // replace のスカラー型（i8x16 は i32 期待に i64 を渡す）。
  let bad_replace = test_func(
    [@ssa.V128, @ssa.I64],
    [@ssa.V128],
    [@ssa.V128, @ssa.I64, @ssa.V128],
    [
      test_op(
        0,
        @ssa.ReplaceLane(@ssa.I8x16U, 0, test_v(0), test_v(1), test_v(2)),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bad_replace).contains(
      "i8x16.replace_lane scalar v_1 has type i64, expected i32",
    ),
  )
  // splat のスカラー型（i64x2 は i64 期待に i32 を渡す）。
  let bad_splat = test_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Splat(@ssa.I64x2, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_splat).contains(
      "i64x2.splat scalar v_0 has type i32, expected i64",
    ),
  )
  // bitmask の出力は i32。
  let bad_bitmask = test_func(
    [@ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128],
    [test_op(0, @ssa.Bitmask(@ssa.I8x16U, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_bitmask).contains(
      "i8x16.bitmask output v_1 has type v128, expected i32",
    ),
  )
  // all_true の入力は v128。
  let bad_all_true = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.AllTrue(@ssa.I8x16U, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_all_true).contains(
      "i8x16.all_true input v_0 has type i32, expected v128",
    ),
  )
  // any_true の出力は i32。
  let bad_any_true = test_func(
    [@ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128],
    [test_op(0, @ssa.AnyTrue(test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_any_true).contains(
      "v128.any_true output v_1 has type v128, expected i32",
    ),
  )
}

///|
/// SIMD S2: 構造化制御の v128 値結果は、型付き結果 slot
/// （`let mut rs_0_0 : V128 = @simd.i32x4_const(0,0,0,0)`）で運搬される。
test "lower simd s2: if with v128 results uses a typed result slot" {
  let then_r = phase3_region(
    None,
    [],
    [],
    [@ssa.V128],
    0,
    1,
    [test_op(1, @ssa.Const(@ssa.V128(1L, 0L), test_v(2)))],
    @ssa.Yield([test_v(2)]),
  )
  let else_r = phase3_region(
    None,
    [],
    [],
    [@ssa.V128],
    0,
    1,
    [test_op(2, @ssa.Const(@ssa.V128(0L, 2L), test_v(3)))],
    @ssa.Yield([test_v(3)]),
  )
  let f = test_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128],
    [test_op(0, @ssa.If(test_v(0), [], then_r, else_r, [test_v(1)]))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n" +
    "  let mut rs_0_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  if p_0 != 0 {\n" +
    "    let v_2 = @simd.i32x4_const(0x00000001, 0x00000000, 0x00000000, 0x00000000)\n" +
    "    rs_0_0 = v_2\n" +
    "  } else {\n" +
    "    let v_3 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000002, 0x00000000)\n" +
    "    rs_0_0 = v_3\n" +
    "  }\n" +
    "  let v_1 = rs_0_0\n" +
    "  return v_1\n}\n",
  )
}

///|
/// SIMD S2: v128 可変 local の合成ゼロ初期化は 16 バイト全ゼロだけを許す。
/// 非ゼロの初期値は LowerError（黙って別の zero-init を出さない）。
test "lower simd s2: v128 mutable local init must be all-zero" {
  let f = test_func_full(
    [],
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(-1, @ssa.Const(@ssa.V128(1L, 0L), test_v(0))),
      test_op(0, @ssa.LocalGet(0, test_v(1))),
      test_op(1, @ssa.Const(@ssa.I32(0), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
    [0],
    [(0, test_v(0))],
  )
  assert_true(
    lower_error(f).contains(
      "synthetic init for local l_0 must be a zero literal",
    ),
  )
}

///|
/// SIMD S2: v128 の可変パラメータは `let mut l_0 : V128 = p_0` で slot 化され、
/// local.set / local.get が slot 経由で lower される（合成 zero-init は無い）。
test "lower simd s2: mutable v128 parameter becomes a slot" {
  let f = test_func_full(
    [@ssa.V128],
    [@ssa.I32],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(0, @ssa.LocalSet(0, test_v(0))),
      test_op(1, @ssa.LocalGet(0, test_v(1))),
      test_op(2, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(1), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
    [0],
    [],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n" +
    "  let mut l_0 : V128 = p_0\n" +
    "  l_0 = p_0\n" +
    "  let v_1 = l_0\n" +
    "  let v_2 = @simd.i32x4_extract_lane(v_1, 0).reinterpret_as_int()\n" +
    "  return v_2\n}\n",
  )
}

///|
/// Phase 6 テスト補助: 単項 op だけの関数を lower して golden 比較する。
/// 入力 v_0 は param、出力 v_1 は Return で使う。
fn phase6_assert_un(
  op : @ssa.UnOp,
  in_ty : @ssa.SType,
  out_ty : @ssa.SType,
  expected_expr : String,
) -> Unit raise {
  let f = test_func(
    [in_ty],
    [out_ty],
    [in_ty, out_ty],
    [test_op(1, @ssa.Un(op, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  let in_name = match in_ty {
    I32 => "Int"
    I64 => "Int64"
    F32 => "Float"
    F64 => "Double"
    _ => "?"
  }
  let out_name = match out_ty {
    I32 => "Int"
    I64 => "Int64"
    F32 => "Float"
    F64 => "Double"
    _ => "?"
  }
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : " +
    in_name +
    ") -> " +
    out_name +
    " {\n  let v_1 = " +
    expected_expr +
    "\n  return v_1\n}\n",
  )
}

///|
/// Phase 6 テスト補助: 二項 op だけの関数を lower して golden 比較する。
fn phase6_assert_bin(
  op : @ssa.BinOp,
  ty : @ssa.SType,
  expected_expr : String,
) -> Unit raise {
  let f = test_func(
    [ty, ty],
    [ty],
    [ty, ty, ty],
    [test_op(2, @ssa.Bin(op, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  let ty_name = match ty {
    F32 => "Float"
    F64 => "Double"
    _ => "?"
  }
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : " +
    ty_name +
    ", p_1 : " +
    ty_name +
    ") -> " +
    ty_name +
    " {\n  let v_2 = " +
    expected_expr +
    "\n  return v_2\n}\n",
  )
}

///|
/// Phase 6 テスト補助: 比較 op だけの関数を lower して golden 比較する。
fn phase6_assert_cmp(
  op : @ssa.CmpOp,
  ty : @ssa.SType,
  expected_expr : String,
) -> Unit raise {
  let f = test_func(
    [ty, ty],
    [@ssa.I32],
    [ty, ty, @ssa.I32],
    [test_op(2, @ssa.Cmp(op, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  let ty_name = match ty {
    F32 => "Float"
    F64 => "Double"
    _ => "?"
  }
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : " +
    ty_name +
    ", p_1 : " +
    ty_name +
    ") -> Int {\n  let v_2 = " +
    expected_expr +
    "\n  return v_2\n}\n",
  )
}

///|
/// Phase 6: f32/f64 の二項 14 命令の lower golden（Legacy と同じ式形）。
test "lower phase 6: float binary ops golden" {
  phase6_assert_bin(@ssa.F32Add, @ssa.F32, "(p_0 + p_1)")
  phase6_assert_bin(@ssa.F32Sub, @ssa.F32, "(p_0 - p_1)")
  phase6_assert_bin(@ssa.F32Mul, @ssa.F32, "(p_0 * p_1)")
  phase6_assert_bin(@ssa.F32Div, @ssa.F32, "(p_0 / p_1)")
  phase6_assert_bin(@ssa.F32Min, @ssa.F32, "@rt.f32_min(p_0, p_1)")
  phase6_assert_bin(@ssa.F32Max, @ssa.F32, "@rt.f32_max(p_0, p_1)")
  phase6_assert_bin(@ssa.F32Copysign, @ssa.F32, "@rt.f32_copysign(p_0, p_1)")
  phase6_assert_bin(@ssa.F64Add, @ssa.F64, "(p_0 + p_1)")
  phase6_assert_bin(@ssa.F64Sub, @ssa.F64, "(p_0 - p_1)")
  phase6_assert_bin(@ssa.F64Mul, @ssa.F64, "(p_0 * p_1)")
  phase6_assert_bin(@ssa.F64Div, @ssa.F64, "(p_0 / p_1)")
  phase6_assert_bin(@ssa.F64Min, @ssa.F64, "@rt.f64_min(p_0, p_1)")
  phase6_assert_bin(@ssa.F64Max, @ssa.F64, "@rt.f64_max(p_0, p_1)")
  phase6_assert_bin(@ssa.F64Copysign, @ssa.F64, "@rt.f64_copysign(p_0, p_1)")
}

///|
/// Phase 6: f32/f64 の単項算術 14 命令の lower golden。
test "lower phase 6: float unary ops golden" {
  phase6_assert_un(@ssa.F32Abs, @ssa.F32, @ssa.F32, "@rt.f32_abs(p_0)")
  phase6_assert_un(@ssa.F32Neg, @ssa.F32, @ssa.F32, "@rt.f32_neg(p_0)")
  phase6_assert_un(
    @ssa.F32Ceil,
    @ssa.F32,
    @ssa.F32,
    "Float::from_double(@rt.f64_ceil(p_0.to_double()))",
  )
  phase6_assert_un(
    @ssa.F32Floor,
    @ssa.F32,
    @ssa.F32,
    "Float::from_double(@rt.f64_floor(p_0.to_double()))",
  )
  phase6_assert_un(
    @ssa.F32Trunc,
    @ssa.F32,
    @ssa.F32,
    "Float::from_double(@rt.f64_trunc(p_0.to_double()))",
  )
  phase6_assert_un(@ssa.F32Nearest, @ssa.F32, @ssa.F32, "@rt.f32_nearest(p_0)")
  phase6_assert_un(@ssa.F32Sqrt, @ssa.F32, @ssa.F32, "p_0.sqrt()")
  phase6_assert_un(@ssa.F64Abs, @ssa.F64, @ssa.F64, "@rt.f64_abs(p_0)")
  phase6_assert_un(@ssa.F64Neg, @ssa.F64, @ssa.F64, "@rt.f64_neg(p_0)")
  phase6_assert_un(@ssa.F64Ceil, @ssa.F64, @ssa.F64, "@rt.f64_ceil(p_0)")
  phase6_assert_un(@ssa.F64Floor, @ssa.F64, @ssa.F64, "@rt.f64_floor(p_0)")
  phase6_assert_un(@ssa.F64Trunc, @ssa.F64, @ssa.F64, "@rt.f64_trunc(p_0)")
  phase6_assert_un(@ssa.F64Nearest, @ssa.F64, @ssa.F64, "@rt.f64_nearest(p_0)")
  phase6_assert_un(@ssa.F64Sqrt, @ssa.F64, @ssa.F64, "p_0.sqrt()")
}

///|
/// Phase 6: 変換 22 命令の lower golden（Legacy と同じヘルパ・メソッド）。
test "lower phase 6: float conversions golden" {
  phase6_assert_un(
    @ssa.F32ConvertI32S,
    @ssa.I32,
    @ssa.F32,
    "Float::from_int(p_0)",
  )
  phase6_assert_un(
    @ssa.F32ConvertI32U,
    @ssa.I32,
    @ssa.F32,
    "@rt.f32_convert_i32_u(p_0)",
  )
  phase6_assert_un(
    @ssa.F32ConvertI64S,
    @ssa.I64,
    @ssa.F32,
    "@rt.f32_convert_i64_s(p_0)",
  )
  phase6_assert_un(
    @ssa.F32ConvertI64U,
    @ssa.I64,
    @ssa.F32,
    "@rt.f32_convert_i64_u(p_0)",
  )
  phase6_assert_un(@ssa.F64ConvertI32S, @ssa.I32, @ssa.F64, "p_0.to_double()")
  phase6_assert_un(
    @ssa.F64ConvertI32U,
    @ssa.I32,
    @ssa.F64,
    "@rt.f64_convert_i32_u(p_0)",
  )
  phase6_assert_un(@ssa.F64ConvertI64S, @ssa.I64, @ssa.F64, "p_0.to_double()")
  phase6_assert_un(
    @ssa.F64ConvertI64U,
    @ssa.I64,
    @ssa.F64,
    "@rt.f64_convert_i64_u(p_0)",
  )
  phase6_assert_un(
    @ssa.I32TruncF32S,
    @ssa.F32,
    @ssa.I32,
    "@rt.i32_trunc_f64_s(p_0.to_double())",
  )
  phase6_assert_un(
    @ssa.I32TruncF32U,
    @ssa.F32,
    @ssa.I32,
    "@rt.i32_trunc_f64_u(p_0.to_double())",
  )
  phase6_assert_un(
    @ssa.I32TruncF64S,
    @ssa.F64,
    @ssa.I32,
    "@rt.i32_trunc_f64_s(p_0)",
  )
  phase6_assert_un(
    @ssa.I32TruncF64U,
    @ssa.F64,
    @ssa.I32,
    "@rt.i32_trunc_f64_u(p_0)",
  )
  phase6_assert_un(
    @ssa.I64TruncF32S,
    @ssa.F32,
    @ssa.I64,
    "@rt.i64_trunc_f64_s(p_0.to_double())",
  )
  phase6_assert_un(
    @ssa.I64TruncF32U,
    @ssa.F32,
    @ssa.I64,
    "@rt.i64_trunc_f64_u(p_0.to_double())",
  )
  phase6_assert_un(
    @ssa.I64TruncF64S,
    @ssa.F64,
    @ssa.I64,
    "@rt.i64_trunc_f64_s(p_0)",
  )
  phase6_assert_un(
    @ssa.I64TruncF64U,
    @ssa.F64,
    @ssa.I64,
    "@rt.i64_trunc_f64_u(p_0)",
  )
  phase6_assert_un(
    @ssa.F32DemoteF64,
    @ssa.F64,
    @ssa.F32,
    "Float::from_double(p_0)",
  )
  phase6_assert_un(@ssa.F64PromoteF32, @ssa.F32, @ssa.F64, "p_0.to_double()")
  phase6_assert_un(
    @ssa.I32ReinterpretF32,
    @ssa.F32,
    @ssa.I32,
    "p_0.reinterpret_as_int()",
  )
  phase6_assert_un(
    @ssa.I64ReinterpretF64,
    @ssa.F64,
    @ssa.I64,
    "p_0.reinterpret_as_int64()",
  )
  phase6_assert_un(
    @ssa.F32ReinterpretI32,
    @ssa.I32,
    @ssa.F32,
    "Float::reinterpret_from_int(p_0)",
  )
  phase6_assert_un(
    @ssa.F64ReinterpretI64,
    @ssa.I64,
    @ssa.F64,
    "p_0.reinterpret_as_double()",
  )
}

///|
/// Phase 6: float 比較 12 命令の lower golden。結果は `@rt.b2i(...)` の i32。
test "lower phase 6: float comparisons golden" {
  phase6_assert_cmp(@ssa.F32Eq, @ssa.F32, "@rt.b2i(p_0 == p_1)")
  phase6_assert_cmp(@ssa.F32Ne, @ssa.F32, "@rt.b2i(p_0 != p_1)")
  phase6_assert_cmp(@ssa.F32Lt, @ssa.F32, "@rt.b2i(p_0 < p_1)")
  phase6_assert_cmp(@ssa.F32Gt, @ssa.F32, "@rt.b2i(p_0 > p_1)")
  phase6_assert_cmp(@ssa.F32Le, @ssa.F32, "@rt.b2i(p_0 <= p_1)")
  phase6_assert_cmp(@ssa.F32Ge, @ssa.F32, "@rt.b2i(p_0 >= p_1)")
  phase6_assert_cmp(@ssa.F64Eq, @ssa.F64, "@rt.b2i(p_0 == p_1)")
  phase6_assert_cmp(@ssa.F64Ne, @ssa.F64, "@rt.b2i(p_0 != p_1)")
  phase6_assert_cmp(@ssa.F64Lt, @ssa.F64, "@rt.b2i(p_0 < p_1)")
  phase6_assert_cmp(@ssa.F64Gt, @ssa.F64, "@rt.b2i(p_0 > p_1)")
  phase6_assert_cmp(@ssa.F64Le, @ssa.F64, "@rt.b2i(p_0 <= p_1)")
  phase6_assert_cmp(@ssa.F64Ge, @ssa.F64, "@rt.b2i(p_0 >= p_1)")
}

///|
/// Phase 6: trunc 変換は may_trap。結果が未使用でも `let _ = ...` を残し、
/// 入力を実体化する（整数 div/rem と同じ DCE 規則）。
test "lower phase 6: trunc trap is kept when the result is unused" {
  let f = test_func(
    [@ssa.F64],
    [],
    [@ssa.F64, @ssa.I32],
    [test_op(1, @ssa.Un(@ssa.I32TruncF64S, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Double) -> Unit {\n  let _ = @rt.i32_trunc_f64_s(p_0)\n  return\n}\n",
  )
  // 8 種すべてが may_trap、他の単項は trap しない。
  let trunc_ops : Array[@ssa.UnOp] = [
    @ssa.I32TruncF32S,
    @ssa.I32TruncF32U,
    @ssa.I32TruncF64S,
    @ssa.I32TruncF64U,
    @ssa.I64TruncF32S,
    @ssa.I64TruncF32U,
    @ssa.I64TruncF64S,
    @ssa.I64TruncF64U,
  ]
  for op in trunc_ops {
    assert_true(op.may_trap())
  }
  for
    op in [
      @ssa.F32Abs,
      @ssa.F32Sqrt,
      @ssa.F64Neg,
      @ssa.F32ConvertI32S,
      @ssa.F64PromoteF32,
      @ssa.I32ReinterpretF32,
      @ssa.F64ReinterpretI64,
    ] {
    assert_true(!op.may_trap())
  }
}

///|
/// Phase 6: float の型エラーは LowerError（panic や誤変換にしない）。
test "lower phase 6: float type mismatches are LowerError" {
  // 二項 rhs の型不一致。
  let bin = test_func(
    [@ssa.F32, @ssa.F64],
    [@ssa.F32],
    [@ssa.F32, @ssa.F64, @ssa.F32],
    [test_op(2, @ssa.Bin(@ssa.F32Add, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bin).contains("bin rhs v_1 has type f64, expected f32"),
  )
  // 単項入力の型不一致。
  let un = test_func(
    [@ssa.F64],
    [@ssa.F32],
    [@ssa.F64, @ssa.F32],
    [test_op(1, @ssa.Un(@ssa.F32Sqrt, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(un).contains("un input v_0 has type f64, expected f32"),
  )
  // 変換の出力型不一致（F32ConvertI32S の結果は f32）。
  let convert = test_func(
    [@ssa.I32],
    [@ssa.F32],
    [@ssa.I32, @ssa.F64],
    [test_op(1, @ssa.Un(@ssa.F32ConvertI32S, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(convert).contains("un result v_1 has type f64, expected f32"),
  )
  // 比較の結果型不一致（結果は i32）。
  let cmp = test_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [test_op(2, @ssa.Cmp(@ssa.F32Lt, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(cmp).contains("cmp result v_2 has type f32, expected i32"),
  )
  // trunc の入力型不一致。
  let trunc = test_func(
    [@ssa.F64],
    [@ssa.I32],
    [@ssa.F64, @ssa.I32],
    [test_op(1, @ssa.Un(@ssa.I32TruncF32S, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(trunc).contains("un input v_0 has type f64, expected f32"),
  )
}

///|
/// Phase 6: f32/f64 の mutable local は +0.0 のゼロ初期化を持つ。wasm の
/// local 初期値は +0.0 なので、-0.0 を synthetic init に使うのは LowerError。
test "lower phase 6: float mutable locals use a +0.0 zero init" {
  let f = test_func_full(
    [],
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32],
    [
      test_op(-1, @ssa.Const(@ssa.F32Bits(0), test_v(0))),
      test_op(0, @ssa.LocalGet(0, test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
    [0],
    [(0, test_v(0))],
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Float {\n  let mut l_0 : Float = Float::reinterpret_from_int(0)\n  let v_1 = l_0\n  return v_1\n}\n",
  )
  // -0.0 のビットは synthetic zero-init として拒否する。
  let neg_zero = test_func_full(
    [],
    [@ssa.F64],
    [@ssa.F64],
    [@ssa.F64, @ssa.F64],
    [
      test_op(-1, @ssa.Const(@ssa.F64Bits(-9223372036854775808L), test_v(0))),
      test_op(0, @ssa.LocalGet(0, test_v(1))),
    ],
    @ssa.Return([test_v(1)]),
    [0],
    [(0, test_v(0))],
  )
  assert_true(lower_error(neg_zero).contains("must be a zero literal"))
}

///|
/// Phase 6: select は float でも値返し if へ lower する。
test "lower phase 6: float select lowers to a value-returning if" {
  let f = test_func(
    [@ssa.I32, @ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.I32, @ssa.F32, @ssa.F32, @ssa.F32],
    [test_op(3, @ssa.Select(test_v(0), test_v(1), test_v(2), test_v(3)))],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Float, p_2 : Float) -> Float {\n  let v_3 = if p_0 != 0 { p_1 } else { p_2 }\n  return v_3\n}\n",
  )
}

///|
/// Phase 6: block の float 結果 slot は `Float` で宣言され、+0.0 で初期化される。
test "lower phase 6: float block results use typed result slots" {
  let child = phase3_region(
    None,
    [],
    [],
    [@ssa.F32],
    0,
    1,
    [],
    @ssa.Yield([test_v(0)]),
  )
  let f = test_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32],
    [test_op(1, @ssa.Block([], child, [test_v(1)]))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Float) -> Float {\n  let mut rs_1_0 : Float = Float::reinterpret_from_int(0)\n  rs_1_0 = p_0\n  let v_1 = rs_1_0\n  return v_1\n}\n",
  )
}

///|
/// Phase 6: float 関数の lower は決定的（2 回で同一）。
test "lower phase 6: float output is deterministic" {
  let f = test_func(
    [@ssa.F32, @ssa.F32],
    [@ssa.F32],
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [test_op(2, @ssa.Bin(@ssa.F32Min, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(lower_printed(f), lower_printed(f))
}

///|
/// Phase 6: trap しない純粋な float 演算（二項・単項）は、結果が未使用なら
/// 既存 DCE と同じく文ごと落とす。trap する trunc だけは残る（上のテスト）。
test "lower phase 6: unused pure float ops are DCE'd" {
  let bin = test_func(
    [@ssa.F32, @ssa.F32],
    [],
    [@ssa.F32, @ssa.F32, @ssa.F32],
    [test_op(2, @ssa.Bin(@ssa.F32Mul, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(bin),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Float, p_1 : Float) -> Unit {\n  return\n}\n",
  )
  let un = test_func(
    [@ssa.F64],
    [],
    [@ssa.F64, @ssa.F64],
    [test_op(1, @ssa.Un(@ssa.F64Sqrt, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(un),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Double) -> Unit {\n  return\n}\n",
  )
}

// ---------------------------------------------------------------------------
// Phase 7-memory-1: 基本 load/store の lower
// ---------------------------------------------------------------------------

///|
/// テスト補助: メモリ即値。`offset` は u32 ビット保持、`align` は log2 指数。
fn memarg(align : Int32, offset : Int32) -> @ssa.MemArg {
  { align, offset, }
}

///|
/// テスト補助: 単一 load 関数（param = addr : i32）。
fn mem_load_func(kind : @ssa.LoadKind, ma : @ssa.MemArg) -> @ssa.Func {
  test_func(
    [@ssa.I32],
    [kind.result_type()],
    [@ssa.I32, kind.result_type()],
    [test_op(1, @ssa.Load(kind, ma, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
}

///|
/// テスト補助: 単一 store 関数（params = addr : i32, value : kind の値型）。
fn mem_store_func(kind : @ssa.StoreKind, ma : @ssa.MemArg) -> @ssa.Func {
  let val_ty = kind.value_type()
  test_func(
    [@ssa.I32, val_ty],
    [],
    [@ssa.I32, val_ty],
    [test_op(1, @ssa.Store(kind, ma, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
}

///|
/// Phase 7-memory-1: load 14 命令の lower golden。生成形は Legacy
/// `emit_mem_load` と同一の checked wrapper（`*_unchecked` は使わない）で、
/// `rt.mem.load_*(@rt.mem_addr(addr, offset))`。正規化点は Legacy の
/// `@rt.` 修飾と、offset 0 でも `mem_addr` を残すことの 2 つだけ。
test "lower phase7-memory-1: load 14 golden" {
  let cases : Array[(@ssa.LoadKind, String, String)] = [
    (@ssa.I32Load, "load_i32", "Int"),
    (@ssa.I64Load, "load_i64", "Int64"),
    (@ssa.F32Load, "load_f32", "Float"),
    (@ssa.F64Load, "load_f64", "Double"),
    (@ssa.I32Load8S, "load_i8_s", "Int"),
    (@ssa.I32Load8U, "load_i8_u", "Int"),
    (@ssa.I32Load16S, "load_i16_s", "Int"),
    (@ssa.I32Load16U, "load_i16_u", "Int"),
    (@ssa.I64Load8S, "load_i64_8_s", "Int64"),
    (@ssa.I64Load8U, "load_i64_8_u", "Int64"),
    (@ssa.I64Load16S, "load_i64_16_s", "Int64"),
    (@ssa.I64Load16U, "load_i64_16_u", "Int64"),
    (@ssa.I64Load32S, "load_i64_32_s", "Int64"),
    (@ssa.I64Load32U, "load_i64_32_u", "Int64"),
  ]
  for entry in cases {
    let (kind, rt_name, ty) = entry
    let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> " +
      ty +
      " {\n  let v_1 = rt.mem." +
      rt_name +
      "(@rt.mem_addr(p_0, 4))\n  return v_1\n}\n"
    assert_eq(lower_printed(mem_load_func(kind, memarg(2, 4))), expected)
  }
}

///|
/// Phase 7-memory-1: store 9 命令の lower golden。i64 の sub-width store は
/// Legacy `emit_mem_store` と同じ `.to_int()`（下位 32bit truncate）を付け、
/// フル幅は付けない。値は addr の後（Wasm スタック順）。
test "lower phase7-memory-1: store 9 golden with sub-width truncation" {
  let cases : Array[(@ssa.StoreKind, String, String, String)] = [
    (@ssa.I32Store, "store_i32", "Int", ""),
    (@ssa.I64Store, "store_i64", "Int64", ""),
    (@ssa.F32Store, "store_f32", "Float", ""),
    (@ssa.F64Store, "store_f64", "Double", ""),
    (@ssa.I32Store8, "store_8", "Int", ""),
    (@ssa.I32Store16, "store_16", "Int", ""),
    (@ssa.I64Store8, "store_8", "Int64", ".to_int()"),
    (@ssa.I64Store16, "store_16", "Int64", ".to_int()"),
    (@ssa.I64Store32, "store_i32", "Int64", ".to_int()"),
  ]
  for entry in cases {
    let (kind, rt_name, ty, suffix) = entry
    let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : " +
      ty +
      ") -> Unit {\n  rt.mem." +
      rt_name +
      "(@rt.mem_addr(p_0, 8), p_1" +
      suffix +
      ")\n  return\n}\n"
    assert_eq(lower_printed(mem_store_func(kind, memarg(2, 8))), expected)
  }
}

///|
/// Phase 7-memory-1: offset は u32 ビット保持の Int32 をそのまま描画する。
/// offset 0 でも `mem_addr` を残し、align は実行時効果が無いため描画しない。
test "lower phase7-memory-1: offset/align pass-through" {
  assert_eq(
    lower_printed(mem_load_func(@ssa.I32Load, memarg(0, 0))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = rt.mem.load_i32(@rt.mem_addr(p_0, 0))\n  return v_1\n}\n",
  )
  // 0xFFFFFFFF（u32）は Int32 -1 のビットとして渡す。
  assert_eq(
    lower_printed(mem_load_func(@ssa.I64Load32U, memarg(2, -1))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int64 {\n  let v_1 = rt.mem.load_i64_32_u(@rt.mem_addr(p_0, -1))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(mem_store_func(@ssa.I32Store16, memarg(1, 65535))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_16(@rt.mem_addr(p_0, 65535), p_1)\n  return\n}\n",
  )
  // align が違っても生成形は同一（decode 時の妥当性検査のみ）。
  assert_eq(
    lower_printed(mem_load_func(@ssa.F32Load, memarg(0, 12))),
    lower_printed(mem_load_func(@ssa.F32Load, memarg(2, 12))),
  )
}

///|
/// Phase 7-memory-1: load は may_trap のため、結果が未使用でも文を残す
/// （DCE 対象外）。addr は無条件に実体化される。
test "lower phase7-memory-1: unused load is kept for its trap" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Load(@ssa.I32Load, memarg(2, 0), test_v(0), test_v(1))),
      test_op(2, @ssa.Const(@ssa.I32(7), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let _ = rt.mem.load_i32(@rt.mem_addr(p_0, 0))\n  let v_2 = 7\n  return v_2\n}\n",
  )
  // drop で捨てても load 文は残る。
  let dropped = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(1, @ssa.Load(@ssa.I64Load, memarg(2, 16), test_v(0), test_v(1))),
      test_op(2, @ssa.Drop(test_v(1))),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(dropped),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n  let _ = rt.mem.load_i64(@rt.mem_addr(p_0, 16))\n  return\n}\n",
  )
}

///|
/// Phase 7-memory-1: store は may_trap のため、出力も利用者も無くても削除
/// しない（DCE 対象外）。addr と val は無条件に実体化される。
test "lower phase7-memory-1: unused store is kept for its trap" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(1, @ssa.Store(@ssa.I32Store, memarg(2, 8), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(@rt.mem_addr(p_0, 8), p_1)\n  return\n}\n",
  )
  // 値が複合式（div: may_trap ではないが未使用結果）でも addr が先。
  let const_val = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(1, @ssa.Store(@ssa.I32Store, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(const_val),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(@rt.mem_addr(p_0, 0), p_1)\n  return\n}\n",
  )
}

///|
/// Phase 7-memory-1: load/store の順序は ops 配列（= 構築順・pos 順）のまま。
/// store の生成式はアドレスが値より先に現れ、MoonBit は引数を左から評価する
/// ため、addr の trap が val より先に起きる（Wasm スタック順）。
test "lower phase7-memory-1: op order and address-before-value" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Load(@ssa.I32Load, memarg(2, 0), test_v(0), test_v(2))),
      test_op(2, @ssa.Store(@ssa.I32Store, memarg(2, 4), test_v(0), test_v(2))),
      test_op(3, @ssa.Load(@ssa.I32Load, memarg(2, 8), test_v(1), test_v(3))),
      test_op(4, @ssa.Store(@ssa.I32Store, memarg(2, 12), test_v(1), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = rt.mem.load_i32(@rt.mem_addr(p_0, 0))\n  rt.mem.store_i32(@rt.mem_addr(p_0, 4), v_2)\n  let v_3 = rt.mem.load_i32(@rt.mem_addr(p_1, 8))\n  rt.mem.store_i32(@rt.mem_addr(p_1, 12), v_3)\n  return v_3\n}\n",
  )
}

///|
/// Phase 7-memory-1: 入れ子領域（block）内の load/store も再帰的に lower
/// される。ラベル未使用の block はインライン展開され、store 文がそのまま出る。
test "lower phase7-memory-1: load/store inside a nested region" {
  let child = phase3_region(
    None,
    [],
    [],
    [],
    0,
    0,
    [test_op(1, @ssa.Store(@ssa.I32Store, memarg(2, 4), test_v(0), test_v(1)))],
    @ssa.Yield([]),
  )
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Block([], child, []))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(@rt.mem_addr(p_0, 4), p_1)\n  return\n}\n",
  )
}

///|
/// Phase 7-memory-1: 型エラー（LowerError）。addr は i32、load 出力は
/// kind の結果型、store の値は kind の値型（sub-width も元の i32/i64）。
test "lower phase7-memory-1 rejects: load address is not i32" {
  let f = test_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I32],
    [test_op(1, @ssa.Load(@ssa.I32Load, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(f),
    "i32.load address v_0 has type i64, expected i32 (in f_0)",
  )
}

///|
test "lower phase7-memory-1 rejects: load output type mismatch" {
  let f32_out = test_func(
    [@ssa.I32],
    [@ssa.F32],
    [@ssa.I32, @ssa.F32],
    [test_op(1, @ssa.Load(@ssa.I32Load, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(f32_out),
    "i32.load output v_1 has type f32, expected i32 (in f_0)",
  )
  let i64_out = test_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64],
    [test_op(1, @ssa.Load(@ssa.F32Load, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(i64_out),
    "f32.load output v_1 has type i64, expected f32 (in f_0)",
  )
}

///|
test "lower phase7-memory-1 rejects: store value type mismatch" {
  // i32.store に i64 値。
  let f = test_func(
    [@ssa.I32, @ssa.I64],
    [],
    [@ssa.I32, @ssa.I64],
    [test_op(1, @ssa.Store(@ssa.I32Store, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(f),
    "i32.store value v_1 has type i64, expected i32 (in f_0)",
  )
  // i64.store32 の値は sub-width でも元の i64（i32 は不正）。
  let sub = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        1,
        @ssa.Store(@ssa.I64Store32, memarg(2, 0), test_v(0), test_v(1)),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(sub),
    "i64.store32 value v_1 has type i32, expected i64 (in f_0)",
  )
}

///|
test "lower phase7-memory-1 rejects: store address type mismatch" {
  let f = test_func(
    [@ssa.F32, @ssa.I32],
    [],
    [@ssa.F32, @ssa.I32],
    [test_op(1, @ssa.Store(@ssa.I32Store, memarg(2, 0), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(f),
    "i32.store address v_0 has type f32, expected i32 (in f_0)",
  )
}

///|
test "lower phase7-memory-1 rejects: value id out of range" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(1, @ssa.Load(@ssa.I32Load, memarg(2, 0), test_v(0), test_v(5)))],
    @ssa.Return([test_v(5)]),
  )
  assert_eq(
    lower_error(f),
    "i32.load output in f_0: value v_5 is out of range (values=1)",
  )
}

// ---------------------------------------------------------------------------
// SIMD S3a: v128.load / v128.store の lower
// ---------------------------------------------------------------------------

///|
/// SIMD S3a: v128.load の lower golden。addr は i32、出力は V128。16B 幅の
/// 境界検査は rt の `Memory::check_v128` が行い、成功時は Int32 の実効
/// アドレスが `@simd.v128_load` の offset になる（offset 0 でも
/// `@rt.mem_addr` を残す）。
test "lower simd-s3a: v128.load golden" {
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load, memarg(4, 4))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 4)))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load, memarg(4, 0))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  return v_1\n}\n",
  )
  // 0xFFFFFFFF（u32）は Int32 -1 のビットとして渡す。align は描画しない。
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load, memarg(0, -1))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, -1)))\n  return v_1\n}\n",
  )
}

///|
/// SIMD S3a: v128.store の lower golden。値は V128 のまま渡す（i32/i64 の
/// sub-width store のような truncate を付けない）。生成式は
/// 「データ → 検査済みアドレス → 値」の順で、addr が値より先に現れる。
test "lower simd-s3a: v128.store golden" {
  assert_eq(
    lower_printed(mem_store_func(@ssa.V128Store, memarg(4, 8))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 8)), p_1)\n  return\n}\n",
  )
  // offset 0 でも check_v128 の呼び出しを残す（16B 幅の検査）。
  assert_eq(
    lower_printed(mem_store_func(@ssa.V128Store, memarg(4, 0))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)), p_1)\n  return\n}\n",
  )
}

///|
/// SIMD S3a: load/store の順序は ops 配列（= 構築順・pos 順）のまま。
/// store の生成式はアドレスが値より先に現れ、MoonBit は引数を左から評価する
/// ため、addr の trap が値の評価より先に起きる（Wasm スタック順）。
test "lower simd-s3a: op order and address-before-value" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      test_op(1, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(2))),
      test_op(
        2,
        @ssa.Store(@ssa.V128Store, memarg(4, 16), test_v(1), test_v(2)),
      ),
      test_op(3, @ssa.Load(@ssa.V128Load, memarg(4, 32), test_v(1), test_v(3))),
      test_op(
        4,
        @ssa.Store(@ssa.V128Store, memarg(4, 48), test_v(0), test_v(3)),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_1, 16)), v_2)\n  let v_3 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_1, 32)))\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 48)), v_3)\n  return v_3\n}\n",
  )
}

///|
/// SIMD S3a: v128.load は may_trap（実効アドレス計算と 16B 幅の境界検査）
/// のため、結果が未使用でも文を残す（`let _ = ...`）。
test "lower simd-s3a: unused v128.load is kept for its trap" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.I32],
    [
      test_op(1, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1))),
      test_op(2, @ssa.Const(@ssa.I32(7), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let _w2m_mem_data = rt.mem.data\n  let _ = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  let v_2 = 7\n  return v_2\n}\n",
  )
}

///|
/// SIMD S3a: v128.store は may_trap（16B 幅の境界検査）のため、削除しない。
/// アドレスと値は無条件に実体化される。
test "lower simd-s3a: unused v128.store is kept for its trap" {
  let f = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(1, @ssa.Store(@ssa.V128Store, memarg(4, 8), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 8)), p_1)\n  return\n}\n",
  )
}

///|
/// SIMD S3a: 型エラー（LowerError）。addr は i32、load 出力と store の値は
/// V128（幅 16 は `@ssa.LoadKind` / `@ssa.StoreKind` の width() が情報源）。
test "lower simd-s3a rejects: v128.load address is not i32" {
  let f = test_func(
    [@ssa.I64],
    [@ssa.V128],
    [@ssa.I64, @ssa.V128],
    [test_op(1, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(f),
    "v128.load address v_0 has type i64, expected i32 (in f_0)",
  )
}

///|
test "lower simd-s3a rejects: v128.load output type mismatch" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [test_op(1, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(f),
    "v128.load output v_1 has type i32, expected v128 (in f_0)",
  )
}

///|
test "lower simd-s3a rejects: v128.store value type mismatch" {
  let f = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(1, @ssa.Store(@ssa.V128Store, memarg(4, 0), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(f),
    "v128.store value v_1 has type i32, expected v128 (in f_0)",
  )
}

///|
test "lower simd-s3a rejects: v128.store address type mismatch" {
  let f = test_func(
    [@ssa.F32, @ssa.V128],
    [],
    [@ssa.F32, @ssa.V128],
    [test_op(1, @ssa.Store(@ssa.V128Store, memarg(4, 0), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(f),
    "v128.store address v_0 has type f32, expected i32 (in f_0)",
  )
}

// ---------------------------------------------------------------------------
// SIMD S3b: 拡張 load / splat / zero / lane load / lane store の lower
// ---------------------------------------------------------------------------

///|
/// テスト補助: 単一 lane load 関数（params = addr : i32, vec : v128）。
fn mem_load_lane_func(
  kind : @ssa.LoadLaneKind,
  ma : @ssa.MemArg,
  lane : Int32,
) -> @ssa.Func {
  test_func(
    [@ssa.I32, @ssa.V128],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [test_op(1, @ssa.LoadLane(kind, ma, lane, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
}

///|
/// テスト補助: 単一 lane store 関数（params = addr : i32, value : v128）。
fn mem_store_lane_func(
  kind : @ssa.StoreLaneKind,
  ma : @ssa.MemArg,
  lane : Int32,
) -> @ssa.Func {
  test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(1, @ssa.StoreLane(kind, ma, lane, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
}

///|
/// SIMD S3b: 拡張 load 6 / splat 4 / zero 2 の 12 命令 lower golden。
/// 生成形は
/// `@simd.<api>(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>))`。
/// 拡張 load 6 命令はすべて幅 8、splat は 1/2/4/8、zero は 4/8。
test "lower simd-s3b: load/splat/zero 12 golden" {
  let cases : Array[(@ssa.LoadKind, String, Int32)] = [
    (@ssa.V128Load8x8S, "v128_load8x8_s", 8),
    (@ssa.V128Load8x8U, "v128_load8x8_u", 8),
    (@ssa.V128Load16x4S, "v128_load16x4_s", 8),
    (@ssa.V128Load16x4U, "v128_load16x4_u", 8),
    (@ssa.V128Load32x2S, "v128_load32x2_s", 8),
    (@ssa.V128Load32x2U, "v128_load32x2_u", 8),
    (@ssa.V128Load8Splat, "v128_load8_splat", 1),
    (@ssa.V128Load16Splat, "v128_load16_splat", 2),
    (@ssa.V128Load32Splat, "v128_load32_splat", 4),
    (@ssa.V128Load64Splat, "v128_load64_splat", 8),
    (@ssa.V128Load32Zero, "v128_load32_zero", 4),
    (@ssa.V128Load64Zero, "v128_load64_zero", 8),
  ]
  for entry in cases {
    let (kind, api, width) = entry
    let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd." +
      api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 4), " +
      width.to_string() +
      "))\n  return v_1\n}\n"
    assert_eq(lower_printed(mem_load_func(kind, memarg(2, 4))), expected)
  }
}

///|
/// SIMD S3b: lane load 4 命令 lower golden。実 API の引数順は
/// bytes → offset → value → lane、生成式は addr → vec → lane の順。
/// 生成式の addr 側に `check_bytes` が付く。
test "lower simd-s3b: lane load 4 golden" {
  let cases : Array[(@ssa.LoadLaneKind, String, Int32, Int32)] = [
    (@ssa.V128Load8Lane, "v128_load8_lane", 1, 15),
    (@ssa.V128Load16Lane, "v128_load16_lane", 2, 7),
    (@ssa.V128Load32Lane, "v128_load32_lane", 4, 3),
    (@ssa.V128Load64Lane, "v128_load64_lane", 8, 1),
  ]
  for entry in cases {
    let (kind, api, width, lane) = entry
    let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd." +
      api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 4), " +
      width.to_string() +
      "), p_1, " +
      lane.to_string() +
      ")\n  return v_2\n}\n"
    assert_eq(
      lower_printed(mem_load_lane_func(kind, memarg(0, 4), lane)),
      expected,
    )
  }
  // lane 0 の生成形。
  assert_eq(
    lower_printed(mem_load_lane_func(@ssa.V128Load8Lane, memarg(0, 4), 0)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 4), 1), p_1, 0)\n  return v_2\n}\n",
  )
}

///|
/// SIMD S3b: lane store 4 命令 lower golden。値は V128 のまま渡し、
/// 生成式は式文として残る。
test "lower simd-s3b: lane store 4 golden" {
  let cases : Array[(@ssa.StoreLaneKind, String, Int32, Int32)] = [
    (@ssa.V128Store8Lane, "v128_store8_lane", 1, 15),
    (@ssa.V128Store16Lane, "v128_store16_lane", 2, 7),
    (@ssa.V128Store32Lane, "v128_store32_lane", 4, 3),
    (@ssa.V128Store64Lane, "v128_store64_lane", 8, 1),
  ]
  for entry in cases {
    let (kind, api, width, lane) = entry
    let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd." +
      api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 8), " +
      width.to_string() +
      "), p_1, " +
      lane.to_string() +
      ")\n  return\n}\n"
    assert_eq(
      lower_printed(mem_store_lane_func(kind, memarg(2, 8), lane)),
      expected,
    )
  }
}

///|
/// SIMD S3b: offset は u32 ビット保持の Int32 をそのまま描画し、offset 0 でも
/// `mem_addr` と `check_bytes` を残す。align は実行時効果が無いため描画せず、
/// 値が違っても生成形は同一。
test "lower simd-s3b: offset and align pass-through" {
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load8x8S, memarg(0, 0))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd.v128_load8x8_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 8))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load32Splat, memarg(2, -1))),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_1 = @simd.v128_load32_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, -1), 4))\n  return v_1\n}\n",
  )
  assert_eq(
    lower_printed(mem_load_lane_func(@ssa.V128Load16Lane, memarg(0, 0), 0)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 2), p_1, 0)\n  return v_2\n}\n",
  )
  assert_eq(
    lower_printed(mem_store_lane_func(@ssa.V128Store64Lane, memarg(3, -1), 1)),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, -1), 8), p_1, 1)\n  return\n}\n",
  )
  assert_eq(
    lower_printed(mem_load_func(@ssa.V128Load16x4U, memarg(0, 12))),
    lower_printed(mem_load_func(@ssa.V128Load16x4U, memarg(3, 12))),
  )
  assert_eq(
    lower_printed(mem_load_lane_func(@ssa.V128Load64Lane, memarg(0, 12), 0)),
    lower_printed(mem_load_lane_func(@ssa.V128Load64Lane, memarg(3, 12), 0)),
  )
}

///|
/// SIMD S3b: 未使用の拡張 load / lane load は may_trap のため文を残し、
/// 結果は `let _ = ...` で捨てる（`vec` の評価も落とさない）。未使用の
/// lane store は式文で残す。
test "lower simd-s3b: unused loads and lane store are kept for their traps" {
  let load_f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.I32],
    [
      test_op(
        1,
        @ssa.Load(@ssa.V128Load8x8S, memarg(3, 0), test_v(0), test_v(1)),
      ),
      test_op(2, @ssa.Const(@ssa.I32(7), test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(load_f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let _w2m_mem_data = rt.mem.data\n  let _ = @simd.v128_load8x8_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 8))\n  let v_2 = 7\n  return v_2\n}\n",
  )
  let lane_load_f = test_func(
    [@ssa.I32, @ssa.V128],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(
        1,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          memarg(0, 0),
          3,
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
      test_op(2, @ssa.Const(@ssa.I32(7), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(lane_load_f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Int {\n  let _w2m_mem_data = rt.mem.data\n  let _ = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 1), p_1, 3)\n  let v_3 = 7\n  return v_3\n}\n",
  )
  let lane_store_f = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128],
    [
      test_op(
        1,
        @ssa.StoreLane(
          @ssa.V128Store32Lane,
          memarg(2, 8),
          1,
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(lane_store_f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  @simd.v128_store32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 8), 4), p_1, 1)\n  return\n}\n",
  )
}

///|
/// SIMD S3b: 未使用 lane load / lane store でも、複合 addr / vec の評価を
/// 落とさない（needed 解析が両方を無条件に実体化する）。addr は先に let 束縛され、
/// 生成式では addr → vec → lane の順に現れる。
test "lower simd-s3b: unused lane ops keep compound addr and vec" {
  let unused_load = test_func(
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
    ],
    [
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(2), test_v(3), test_v(5))),
      test_op(
        3,
        @ssa.LoadLane(
          @ssa.V128Load32Lane,
          memarg(2, 4),
          2,
          test_v(4),
          test_v(5),
          test_v(6),
        ),
      ),
      test_op(4, @ssa.Const(@ssa.I32(9), test_v(7))),
    ],
    @ssa.Return([test_v(7)]),
  )
  assert_eq(
    lower_printed(unused_load),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : V128, p_3 : V128) -> Int {\n  let _w2m_mem_data = rt.mem.data\n  let v_4 = p_0 + p_1\n  let v_5 = @simd.v128_xor(p_2, p_3)\n  let _ = @simd.v128_load32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_4, 4), 4), v_5, 2)\n  let v_7 = 9\n  return v_7\n}\n",
  )
  let unused_store = test_func(
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128],
    [],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.I32, @ssa.V128],
    [
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(2), test_v(3), test_v(5))),
      test_op(
        3,
        @ssa.StoreLane(
          @ssa.V128Store16Lane,
          memarg(1, 2),
          3,
          test_v(4),
          test_v(5),
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(unused_store),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : V128, p_3 : V128) -> Unit {\n  let _w2m_mem_data = rt.mem.data\n  let v_4 = p_0 + p_1\n  let v_5 = @simd.v128_xor(p_2, p_3)\n  @simd.v128_store16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_4, 2), 2), v_5, 3)\n  return\n}\n",
  )
}

///|
/// SIMD S3b: 順序と評価順。ops 配列（pos 順）のまま文が並び、lane load の
/// 生成式は addr（`mem_addr` + `check_bytes`）→ vec → lane の順に現れる。
/// 複合 addr / 複合 vec は先に let 束縛され、その順で引数に埋め込まれる。
test "lower simd-s3b: op order and addr-before-vec" {
  let f = test_func(
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(2), test_v(3), test_v(5))),
      test_op(
        3,
        @ssa.LoadLane(
          @ssa.V128Load16Lane,
          memarg(1, 4),
          7,
          test_v(4),
          test_v(5),
          test_v(6),
        ),
      ),
    ],
    @ssa.Return([test_v(6)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : V128, p_3 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_4 = p_0 + p_1\n  let v_5 = @simd.v128_xor(p_2, p_3)\n  let v_6 = @simd.v128_load16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_4, 4), 2), v_5, 7)\n  return v_6\n}\n",
  )
  // 拡張 load → lane store → 拡張 load の順序を固定する。
  let ordered = test_func(
    [@ssa.I32, @ssa.V128],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(
        1,
        @ssa.Load(@ssa.V128Load16x4U, memarg(3, 0), test_v(0), test_v(2)),
      ),
      test_op(
        2,
        @ssa.StoreLane(
          @ssa.V128Store64Lane,
          memarg(3, 16),
          1,
          test_v(0),
          test_v(2),
        ),
      ),
      test_op(
        3,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          memarg(0, 32),
          15,
          test_v(0),
          test_v(2),
          test_v(3),
        ),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(ordered),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load16x4_u(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 8))\n  @simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 16), 8), v_2, 1)\n  let v_3 = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 32), 1), v_2, 15)\n  return v_3\n}\n",
  )
}

///|
/// SIMD S3b: 型エラー（LowerError）。拡張 load/splat/zero の出力は V128、
/// addr は i32。エラーメッセージの mnemonic は `@ssa.LoadKind` 側の
/// `mnemonic()` を使う。
test "lower simd-s3b rejects: extended load output/address types" {
  let bad_out = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        1,
        @ssa.Load(@ssa.V128Load32Zero, memarg(2, 0), test_v(0), test_v(1)),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(bad_out),
    "v128.load32_zero output v_1 has type i32, expected v128 (in f_0)",
  )
  let bad_addr = test_func(
    [@ssa.I64],
    [@ssa.V128],
    [@ssa.I64, @ssa.V128],
    [
      test_op(
        1,
        @ssa.Load(@ssa.V128Load64Splat, memarg(3, 0), test_v(0), test_v(1)),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_error(bad_addr),
    "v128.load64_splat address v_0 has type i64, expected i32 (in f_0)",
  )
}

///|
/// SIMD S3b: lane load の型エラー（addr=i32、vec=V128、out=V128）。
test "lower simd-s3b rejects: lane load types" {
  let bad_addr = test_func(
    [@ssa.I64, @ssa.V128],
    [@ssa.V128],
    [@ssa.I64, @ssa.V128, @ssa.V128],
    [
      test_op(
        1,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          memarg(0, 0),
          0,
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_error(bad_addr),
    "v128.load8_lane address v_0 has type i64, expected i32 (in f_0)",
  )
  let bad_vec = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.I32, @ssa.V128],
    [
      test_op(
        1,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          memarg(0, 0),
          0,
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_error(bad_vec),
    "v128.load8_lane vector v_1 has type i32, expected v128 (in f_0)",
  )
  let bad_out = test_func(
    [@ssa.I32, @ssa.V128],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.I32],
    [
      test_op(
        1,
        @ssa.LoadLane(
          @ssa.V128Load8Lane,
          memarg(0, 0),
          0,
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_error(bad_out),
    "v128.load8_lane output v_2 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S3b: lane store の型エラー（addr=i32、value=V128）。
test "lower simd-s3b rejects: lane store types" {
  let bad_addr = test_func(
    [@ssa.F32, @ssa.V128],
    [],
    [@ssa.F32, @ssa.V128],
    [
      test_op(
        1,
        @ssa.StoreLane(
          @ssa.V128Store8Lane,
          memarg(0, 0),
          0,
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_addr),
    "v128.store8_lane address v_0 has type f32, expected i32 (in f_0)",
  )
  let bad_val = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        1,
        @ssa.StoreLane(
          @ssa.V128Store8Lane,
          memarg(0, 0),
          0,
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_val),
    "v128.store8_lane value v_1 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S3b: lane 範囲エラー（LowerError）。範囲は幅ごとに 16/8/4/2。
/// 負の lane も範囲外として拒否する。
test "lower simd-s3b rejects: lane out of range" {
  assert_eq(
    lower_error(mem_load_lane_func(@ssa.V128Load8Lane, memarg(0, 0), 16)),
    "v128.load8_lane lane 16 is out of range 0..15 (in f_0)",
  )
  assert_eq(
    lower_error(mem_load_lane_func(@ssa.V128Load16Lane, memarg(0, 0), 8)),
    "v128.load16_lane lane 8 is out of range 0..7 (in f_0)",
  )
  assert_eq(
    lower_error(mem_load_lane_func(@ssa.V128Load32Lane, memarg(0, 0), 4)),
    "v128.load32_lane lane 4 is out of range 0..3 (in f_0)",
  )
  assert_eq(
    lower_error(mem_load_lane_func(@ssa.V128Load64Lane, memarg(0, 0), 2)),
    "v128.load64_lane lane 2 is out of range 0..1 (in f_0)",
  )
  assert_eq(
    lower_error(mem_load_lane_func(@ssa.V128Load8Lane, memarg(0, 0), -1)),
    "v128.load8_lane lane -1 is out of range 0..15 (in f_0)",
  )
  assert_eq(
    lower_error(mem_store_lane_func(@ssa.V128Store8Lane, memarg(0, 0), 16)),
    "v128.store8_lane lane 16 is out of range 0..15 (in f_0)",
  )
  assert_eq(
    lower_error(mem_store_lane_func(@ssa.V128Store16Lane, memarg(0, 0), 8)),
    "v128.store16_lane lane 8 is out of range 0..7 (in f_0)",
  )
  assert_eq(
    lower_error(mem_store_lane_func(@ssa.V128Store32Lane, memarg(0, 0), 4)),
    "v128.store32_lane lane 4 is out of range 0..3 (in f_0)",
  )
  assert_eq(
    lower_error(mem_store_lane_func(@ssa.V128Store64Lane, memarg(0, 0), 2)),
    "v128.store64_lane lane 2 is out of range 0..1 (in f_0)",
  )
  assert_eq(
    lower_error(mem_store_lane_func(@ssa.V128Store64Lane, memarg(0, 0), -1)),
    "v128.store64_lane lane -1 is out of range 0..1 (in f_0)",
  )
}

///|
/// SIMD S4a: 7 命令（v128.not / and / andnot / or / bitselect / shuffle /
/// swizzle）を含む関数。a=p_0, b=p_1, mask=p_2。
fn simd_s4a_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Un(@ssa.V128Not, test_v(0), test_v(3))),
      test_op(1, @ssa.Bin(@ssa.V128And, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.V128AndNot, test_v(0), test_v(1), test_v(5))),
      test_op(3, @ssa.Bin(@ssa.V128Or, test_v(4), test_v(5), test_v(6))),
      test_op(4, @ssa.Bin(@ssa.I8x16Swizzle, test_v(0), test_v(1), test_v(7))),
      test_op(5, @ssa.V128Bitselect(test_v(0), test_v(1), test_v(2), test_v(8))),
      test_op(
        6,
        @ssa.I8x16Shuffle(
          [0, 31, 15, 16, 1, 30, 14, 17, 2, 29, 13, 18, 3, 28, 12, 19],
          test_v(0),
          test_v(1),
          test_v(9),
        ),
      ),
      test_op(7, @ssa.Bin(@ssa.V128Or, test_v(8), test_v(9), test_v(10))),
    ],
    @ssa.Return([test_v(10)]),
  )
}

///|
/// SIMD S4a: 7 命令の lower golden。実 API 名（v128_and_ / v128_or_ の
/// 末尾アンダースコア）、bitselect の a, b, mask 順、shuffle の 16 lane が
/// そのまま出る。
test "lower simd-s4a: 7 vector ops golden" {
  assert_eq(
    lower_printed(simd_s4a_func()),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  let v_8 = @simd.v128_bitselect(p_0, p_1, p_2)\n  let v_9 = @simd.i8x16_shuffle(p_0, p_1, 0, 31, 15, 16, 1, 30, 14, 17, 2, 29, 13, 18, 3, 28, 12, 19)\n  let v_10 = @simd.v128_or_(v_8, v_9)\n  return v_10\n}\n",
  )
  // 決定性。
  assert_eq(lower_printed(simd_s4a_func()), lower_printed(simd_s4a_func()))
}

///|
/// SIMD S4a: bitselect は Wasm のスタック順 a→b→mask のまま生成される
/// （`(a & mask) | (b & ~mask)` を得るための引数順）。文字列上の出現順を
/// 複合式で固定する。
test "lower simd-s4a: bitselect argument order is a, b, mask" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Un(@ssa.V128Not, test_v(0), test_v(3))),
      test_op(1, @ssa.Bin(@ssa.V128And, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.V128Bitselect(test_v(4), test_v(3), test_v(2), test_v(5))),
    ],
    @ssa.Return([test_v(5)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  let v_3 = @simd.v128_not(p_0)\n  let v_4 = @simd.v128_and_(p_0, p_1)\n  let v_5 = @simd.v128_bitselect(v_4, v_3, p_2)\n  return v_5\n}\n",
  )
  let a_pos = s.find("@simd.v128_bitselect(v_4").unwrap()
  let b_pos = s.find("v_3,").unwrap()
  let mask_pos = s.find("p_2)").unwrap()
  assert_true(a_pos < b_pos)
  assert_true(b_pos < mask_pos)
}

///|
/// SIMD S4a: 7 命令は pure。未使用の値は入力も含めて DCE され、戻り値の
/// パラメータだけが残る。
test "lower simd-s4a: unused pure vector ops are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Un(@ssa.V128Not, test_v(0), test_v(3))),
      test_op(1, @ssa.Bin(@ssa.V128And, test_v(0), test_v(1), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.I8x16Swizzle, test_v(0), test_v(1), test_v(5))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  return p_0\n}\n",
  )
}

///|
/// SIMD S4a: not/and/andnot/or/swizzle の型エラー（すべて v128 入力・出力）。
test "lower simd-s4a: logical op type errors are LowerError" {
  // not の入力が v128 でない。
  let bad_not_input = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Un(@ssa.V128Not, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_not_input),
    "un input v_0 has type i32, expected v128 (in f_0)",
  )
  // not の出力が v128 でない。
  let bad_not_output = test_func(
    [@ssa.V128],
    [],
    [@ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Un(@ssa.V128Not, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_not_output),
    "un result v_1 has type i32, expected v128 (in f_0)",
  )
  // and の lhs が v128 でない。
  let bad_and_lhs = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.V128And, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_and_lhs),
    "bin lhs v_0 has type i32, expected v128 (in f_0)",
  )
  // swizzle の indices が v128 でない。
  let bad_swizzle_rhs = test_func(
    [@ssa.V128, @ssa.F64],
    [],
    [@ssa.V128, @ssa.F64, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I8x16Swizzle, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_swizzle_rhs),
    "bin rhs v_1 has type f64, expected v128 (in f_0)",
  )
  // or の出力が v128 でない。
  let bad_or_output = test_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Bin(@ssa.V128Or, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_or_output),
    "bin result v_2 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S4a: bitselect の型エラー（a/b/mask/出力の 4 箇所）。
test "lower simd-s4a: bitselect type errors are LowerError" {
  let make = fn(
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    mask_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [a_ty, b_ty, mask_ty],
      [],
      [a_ty, b_ty, mask_ty, out_ty],
      [
        test_op(
          0,
          @ssa.V128Bitselect(test_v(0), test_v(1), test_v(2), test_v(3)),
        ),
      ],
      @ssa.Return([]),
    )
  }
  assert_eq(
    lower_error(make(@ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128)),
    "v128.bitselect a v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(@ssa.V128, @ssa.I64, @ssa.V128, @ssa.V128)),
    "v128.bitselect b v_1 has type i64, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(@ssa.V128, @ssa.V128, @ssa.F32, @ssa.V128)),
    "v128.bitselect mask v_2 has type f32, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(@ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32)),
    "v128.bitselect output v_3 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S4a: shuffle の lane 数・範囲・型エラー。lane は 16 個の 0..31。
test "lower simd-s4a: shuffle lane validation and type errors" {
  let make = fn(
    lanes : Array[Int32],
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [a_ty, b_ty],
      [out_ty],
      [a_ty, b_ty, out_ty],
      [test_op(0, @ssa.I8x16Shuffle(lanes, test_v(0), test_v(1), test_v(2)))],
      @ssa.Return([test_v(2)]),
    )
  }
  let ok_lanes = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 31]
  assert_eq(
    lower_error(
      make(
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14],
        @ssa.V128,
        @ssa.V128,
        @ssa.V128,
      ),
    ),
    "i8x16.shuffle requires exactly 16 lanes, got 15 (in f_0)",
  )
  let too_many = ok_lanes.copy()
  too_many.push(0)
  assert_eq(
    lower_error(make(too_many, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i8x16.shuffle requires exactly 16 lanes, got 17 (in f_0)",
  )
  let lane32 = ok_lanes.copy()
  lane32[15] = 32
  assert_eq(
    lower_error(make(lane32, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i8x16.shuffle lane 32 is out of range 0..31 (in f_0)",
  )
  let lane_neg = ok_lanes.copy()
  lane_neg[0] = -1
  assert_eq(
    lower_error(make(lane_neg, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i8x16.shuffle lane -1 is out of range 0..31 (in f_0)",
  )
  assert_eq(
    lower_error(make(ok_lanes, @ssa.I32, @ssa.V128, @ssa.V128)),
    "i8x16.shuffle a v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(ok_lanes, @ssa.V128, @ssa.F64, @ssa.V128)),
    "i8x16.shuffle b v_1 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(ok_lanes, @ssa.V128, @ssa.V128, @ssa.I32)),
    "i8x16.shuffle output v_2 has type i32, expected v128 (in f_0)",
  )
  // lane 0/15/16/31 の境界は lower できる。
  let printed = lower_printed(
    make(
      [0, 15, 16, 31, 0, 15, 16, 31, 0, 15, 16, 31, 0, 15, 16, 31],
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ),
  )
  assert_true(
    printed.contains(
      "@simd.i8x16_shuffle(p_0, p_1, 0, 15, 16, 31, 0, 15, 16, 31, 0, 15, 16, 31, 0, 15, 16, 31)",
    ),
  )
}

///|
/// SIMD S4b: 17 命令（i8x16 の単項 3・shift 3・二項 11）を含む関数。
/// 各結果を次の入力へ連ねて、全 17 命令が実際に使われる形にする。
/// p_0 = v128, p_1 = v128, p_2 = i32（shift count）。
fn simd_s4b_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Un(@ssa.I8x16Abs, test_v(0), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I8x16Neg, test_v(3), test_v(4))),
      test_op(2, @ssa.Un(@ssa.I8x16Popcnt, test_v(4), test_v(5))),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, test_v(2), test_v(5), test_v(6)),
      ),
      test_op(
        4,
        @ssa.V128Shift(@ssa.I8x16, @ssa.ShrS, test_v(2), test_v(6), test_v(7)),
      ),
      test_op(
        5,
        @ssa.V128Shift(@ssa.I8x16, @ssa.ShrU, test_v(2), test_v(7), test_v(8)),
      ),
      test_op(6, @ssa.Bin(@ssa.I8x16Add, test_v(8), test_v(1), test_v(9))),
      test_op(7, @ssa.Bin(@ssa.I8x16AddSatS, test_v(9), test_v(1), test_v(10))),
      test_op(8, @ssa.Bin(@ssa.I8x16AddSatU, test_v(10), test_v(1), test_v(11))),
      test_op(9, @ssa.Bin(@ssa.I8x16Sub, test_v(11), test_v(1), test_v(12))),
      test_op(
        10,
        @ssa.Bin(@ssa.I8x16SubSatS, test_v(12), test_v(1), test_v(13)),
      ),
      test_op(
        11,
        @ssa.Bin(@ssa.I8x16SubSatU, test_v(13), test_v(1), test_v(14)),
      ),
      test_op(12, @ssa.Bin(@ssa.I8x16MinS, test_v(14), test_v(1), test_v(15))),
      test_op(13, @ssa.Bin(@ssa.I8x16MinU, test_v(15), test_v(1), test_v(16))),
      test_op(14, @ssa.Bin(@ssa.I8x16MaxS, test_v(16), test_v(1), test_v(17))),
      test_op(15, @ssa.Bin(@ssa.I8x16MaxU, test_v(17), test_v(1), test_v(18))),
      test_op(16, @ssa.Bin(@ssa.I8x16AvgrU, test_v(18), test_v(1), test_v(19))),
    ],
    @ssa.Return([test_v(19)]),
  )
}

///|
/// SIMD S4b: 17 命令の lower golden。単項は `@simd.i8x16_abs/neg/popcnt(v)`、
/// 二項は `@simd.i8x16_<op>(a, b)`、shift は `@simd.i8x16_shl/shr_s/shr_u(v, s)`。
/// シフト量はライブラリが `shift & 7` を行うため、呼び出し側のマスクなしで
/// i32 値 p_2 をそのまま渡す。
test "lower simd-s4b: 17 i8x16 ops golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i8x16_abs(p_0)\n  let v_4 = @simd.i8x16_neg(v_3)\n  let v_5 = @simd.i8x16_popcnt(v_4)\n  let v_6 = @simd.i8x16_shl(v_5, p_2)\n  let v_7 = @simd.i8x16_shr_s(v_6, p_2)\n  let v_8 = @simd.i8x16_shr_u(v_7, p_2)\n  let v_9 = @simd.i8x16_add(v_8, p_1)\n  let v_10 = @simd.i8x16_add_sat_s(v_9, p_1)\n  let v_11 = @simd.i8x16_add_sat_u(v_10, p_1)\n  let v_12 = @simd.i8x16_sub(v_11, p_1)\n  let v_13 = @simd.i8x16_sub_sat_s(v_12, p_1)\n  let v_14 = @simd.i8x16_sub_sat_u(v_13, p_1)\n  let v_15 = @simd.i8x16_min_s(v_14, p_1)\n  let v_16 = @simd.i8x16_min_u(v_15, p_1)\n  let v_17 = @simd.i8x16_max_s(v_16, p_1)\n  let v_18 = @simd.i8x16_max_u(v_17, p_1)\n  let v_19 = @simd.i8x16_avgr_u(v_18, p_1)\n  return v_19\n}\n"
  assert_eq(lower_printed(simd_s4b_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s4b_func()), lower_printed(simd_s4b_func()))
}

///|
/// SIMD S4b: shift は Wasm のスタック順 vec → shift のまま生成され、count には
/// i32 の計算結果がそのまま渡る（呼び出し側の `& 7` マスクは付けない）。
/// 生成式の出現順が vec → shift であることを固定する。
test "lower simd-s4b: shift keeps vec then i32 count without extra mask" {
  let f = test_func(
    [@ssa.V128, @ssa.I32, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(2), test_v(3))),
      test_op(
        1,
        @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, test_v(3), test_v(0), test_v(4)),
      ),
    ],
    @ssa.Return([test_v(4)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int, p_2 : Int) -> V128 {\n  let v_3 = p_1 + p_2\n  let v_4 = @simd.i8x16_shl(p_0, v_3)\n  return v_4\n}\n",
  )
  // 生成コードの shift 呼び出しは count をマスクしない（API 側が mod 8）。
  assert_true(s.contains("@simd.i8x16_shl(p_0, v_3)"))
  assert_false(s.contains("& 7"))
  let vec_pos = s.find("p_0, v_3").unwrap()
  let shift_pos = s.find("v_3)").unwrap()
  assert_true(vec_pos < shift_pos)
}

///|
/// SIMD S4b: 17 命令は pure。未使用の値は入力（i32 count の計算も含む）ごと
/// DCE され、戻り値のパラメータだけが残る。
test "lower simd-s4b: unused pure i8x16 ops are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(2), test_v(2), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I8x16Abs, test_v(0), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(5))),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, test_v(3), test_v(0), test_v(6)),
      ),
      test_op(4, @ssa.Un(@ssa.I8x16Popcnt, test_v(5), test_v(7))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  return p_0\n}\n",
  )
}

///|
/// SIMD S4b: 単項・二項の型エラー（v128 入力・出力）。
test "lower simd-s4b: unary and binary type errors are LowerError" {
  // abs の入力が v128 でない。
  let bad_un_input = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Un(@ssa.I8x16Abs, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_input),
    "un input v_0 has type i32, expected v128 (in f_0)",
  )
  // popcnt の出力が v128 でない。
  let bad_un_output = test_func(
    [@ssa.V128],
    [],
    [@ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Un(@ssa.I8x16Popcnt, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_output),
    "un result v_1 has type i32, expected v128 (in f_0)",
  )
  // add の lhs が v128 でない。
  let bad_bin_lhs = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_lhs),
    "bin lhs v_0 has type i32, expected v128 (in f_0)",
  )
  // avgr_u の rhs が v128 でない。
  let bad_bin_rhs = test_func(
    [@ssa.V128, @ssa.F64],
    [],
    [@ssa.V128, @ssa.F64, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I8x16AvgrU, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_rhs),
    "bin rhs v_1 has type f64, expected v128 (in f_0)",
  )
  // add_sat_s の出力が v128 でない。
  let bad_bin_output = test_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Bin(@ssa.I8x16AddSatS, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_output),
    "bin result v_2 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S4b: shift の型エラー。vec=V128・shift=I32・out=V128 の 3 箇所を
/// Shl / ShrS / ShrU でそれぞれ検査する。
test "lower simd-s4b: shift type errors are LowerError" {
  let make = fn(
    kind : @ssa.ShiftKind,
    vec_ty : @ssa.SType,
    shift_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [vec_ty, shift_ty],
      [],
      [vec_ty, shift_ty, out_ty],
      [
        test_op(
          0,
          @ssa.V128Shift(@ssa.I8x16, kind, test_v(1), test_v(0), test_v(2)),
        ),
      ],
      @ssa.Return([]),
    )
  }
  // shift が i32 でない。
  assert_eq(
    lower_error(make(@ssa.Shl, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i8x16.shl shift v_1 has type v128, expected i32 (in f_0)",
  )
  // vec が v128 でない。
  assert_eq(
    lower_error(make(@ssa.ShrS, @ssa.I32, @ssa.I32, @ssa.V128)),
    "i8x16.shr_s vector v_0 has type i32, expected v128 (in f_0)",
  )
  // out が v128 でない。
  assert_eq(
    lower_error(make(@ssa.ShrU, @ssa.V128, @ssa.I32, @ssa.I32)),
    "i8x16.shr_u output v_2 has type i32, expected v128 (in f_0)",
  )
  // 正常形（vec=V128, shift=I32, out=V128）は lower できる。
  let ok = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128],
    [
      test_op(
        0,
        @ssa.V128Shift(@ssa.I8x16, @ssa.ShrS, test_v(1), test_v(0), test_v(2)),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_printed(ok).contains(
      "  let v_2 = @simd.i8x16_shr_s(p_0, p_1)\n  return v_2",
    ),
  )
}

///|
/// SIMD S4c: 36 命令（i8x16 10・i16x8 10・i32x4 10・i64x2 6）を含む関数。
/// 各比較の結果（V128 の lane マスク）を次の比較の左オペランドへ連ね、
/// 全 36 命令が実際に使われる形にする。p_0 / p_1 は V128。
fn simd_s4c_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.V128Cmp(@ssa.I8x16Eq, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.V128Cmp(@ssa.I8x16Ne, test_v(2), test_v(1), test_v(3))),
      test_op(2, @ssa.V128Cmp(@ssa.I8x16LtS, test_v(3), test_v(1), test_v(4))),
      test_op(3, @ssa.V128Cmp(@ssa.I8x16LtU, test_v(4), test_v(1), test_v(5))),
      test_op(4, @ssa.V128Cmp(@ssa.I8x16GtS, test_v(5), test_v(1), test_v(6))),
      test_op(5, @ssa.V128Cmp(@ssa.I8x16GtU, test_v(6), test_v(1), test_v(7))),
      test_op(6, @ssa.V128Cmp(@ssa.I8x16LeS, test_v(7), test_v(1), test_v(8))),
      test_op(7, @ssa.V128Cmp(@ssa.I8x16LeU, test_v(8), test_v(1), test_v(9))),
      test_op(8, @ssa.V128Cmp(@ssa.I8x16GeS, test_v(9), test_v(1), test_v(10))),
      test_op(9, @ssa.V128Cmp(@ssa.I8x16GeU, test_v(10), test_v(1), test_v(11))),
      test_op(10, @ssa.V128Cmp(@ssa.I16x8Eq, test_v(11), test_v(1), test_v(12))),
      test_op(11, @ssa.V128Cmp(@ssa.I16x8Ne, test_v(12), test_v(1), test_v(13))),
      test_op(
        12,
        @ssa.V128Cmp(@ssa.I16x8LtS, test_v(13), test_v(1), test_v(14)),
      ),
      test_op(
        13,
        @ssa.V128Cmp(@ssa.I16x8LtU, test_v(14), test_v(1), test_v(15)),
      ),
      test_op(
        14,
        @ssa.V128Cmp(@ssa.I16x8GtS, test_v(15), test_v(1), test_v(16)),
      ),
      test_op(
        15,
        @ssa.V128Cmp(@ssa.I16x8GtU, test_v(16), test_v(1), test_v(17)),
      ),
      test_op(
        16,
        @ssa.V128Cmp(@ssa.I16x8LeS, test_v(17), test_v(1), test_v(18)),
      ),
      test_op(
        17,
        @ssa.V128Cmp(@ssa.I16x8LeU, test_v(18), test_v(1), test_v(19)),
      ),
      test_op(
        18,
        @ssa.V128Cmp(@ssa.I16x8GeS, test_v(19), test_v(1), test_v(20)),
      ),
      test_op(
        19,
        @ssa.V128Cmp(@ssa.I16x8GeU, test_v(20), test_v(1), test_v(21)),
      ),
      test_op(20, @ssa.V128Cmp(@ssa.I32x4Eq, test_v(21), test_v(1), test_v(22))),
      test_op(21, @ssa.V128Cmp(@ssa.I32x4Ne, test_v(22), test_v(1), test_v(23))),
      test_op(
        22,
        @ssa.V128Cmp(@ssa.I32x4LtS, test_v(23), test_v(1), test_v(24)),
      ),
      test_op(
        23,
        @ssa.V128Cmp(@ssa.I32x4LtU, test_v(24), test_v(1), test_v(25)),
      ),
      test_op(
        24,
        @ssa.V128Cmp(@ssa.I32x4GtS, test_v(25), test_v(1), test_v(26)),
      ),
      test_op(
        25,
        @ssa.V128Cmp(@ssa.I32x4GtU, test_v(26), test_v(1), test_v(27)),
      ),
      test_op(
        26,
        @ssa.V128Cmp(@ssa.I32x4LeS, test_v(27), test_v(1), test_v(28)),
      ),
      test_op(
        27,
        @ssa.V128Cmp(@ssa.I32x4LeU, test_v(28), test_v(1), test_v(29)),
      ),
      test_op(
        28,
        @ssa.V128Cmp(@ssa.I32x4GeS, test_v(29), test_v(1), test_v(30)),
      ),
      test_op(
        29,
        @ssa.V128Cmp(@ssa.I32x4GeU, test_v(30), test_v(1), test_v(31)),
      ),
      test_op(30, @ssa.V128Cmp(@ssa.I64x2Eq, test_v(31), test_v(1), test_v(32))),
      test_op(31, @ssa.V128Cmp(@ssa.I64x2Ne, test_v(32), test_v(1), test_v(33))),
      test_op(
        32,
        @ssa.V128Cmp(@ssa.I64x2LtS, test_v(33), test_v(1), test_v(34)),
      ),
      test_op(
        33,
        @ssa.V128Cmp(@ssa.I64x2GtS, test_v(34), test_v(1), test_v(35)),
      ),
      test_op(
        34,
        @ssa.V128Cmp(@ssa.I64x2LeS, test_v(35), test_v(1), test_v(36)),
      ),
      test_op(
        35,
        @ssa.V128Cmp(@ssa.I64x2GeS, test_v(36), test_v(1), test_v(37)),
      ),
    ],
    @ssa.Return([test_v(37)]),
  )
}

///|
/// SIMD S4c: 36 命令の lower golden。すべて `@simd.<shape>_<op>(a, b)` の
/// 2 引数呼び出しで、結果は V128 の lane マスクのまま（`@rt.b2i` 等で
/// int 化しない）。形状順（i8x16 → i16x8 → i32x4 → i64x2）に全 36 命令を固定。
test "lower simd-s4c: 36 v128 comparisons golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_eq(p_0, p_1)\n  let v_3 = @simd.i8x16_ne(v_2, p_1)\n  let v_4 = @simd.i8x16_lt_s(v_3, p_1)\n  let v_5 = @simd.i8x16_lt_u(v_4, p_1)\n  let v_6 = @simd.i8x16_gt_s(v_5, p_1)\n  let v_7 = @simd.i8x16_gt_u(v_6, p_1)\n  let v_8 = @simd.i8x16_le_s(v_7, p_1)\n  let v_9 = @simd.i8x16_le_u(v_8, p_1)\n  let v_10 = @simd.i8x16_ge_s(v_9, p_1)\n  let v_11 = @simd.i8x16_ge_u(v_10, p_1)\n  let v_12 = @simd.i16x8_eq(v_11, p_1)\n  let v_13 = @simd.i16x8_ne(v_12, p_1)\n  let v_14 = @simd.i16x8_lt_s(v_13, p_1)\n  let v_15 = @simd.i16x8_lt_u(v_14, p_1)\n  let v_16 = @simd.i16x8_gt_s(v_15, p_1)\n  let v_17 = @simd.i16x8_gt_u(v_16, p_1)\n  let v_18 = @simd.i16x8_le_s(v_17, p_1)\n  let v_19 = @simd.i16x8_le_u(v_18, p_1)\n  let v_20 = @simd.i16x8_ge_s(v_19, p_1)\n  let v_21 = @simd.i16x8_ge_u(v_20, p_1)\n  let v_22 = @simd.i32x4_eq(v_21, p_1)\n  let v_23 = @simd.i32x4_ne(v_22, p_1)\n  let v_24 = @simd.i32x4_lt_s(v_23, p_1)\n  let v_25 = @simd.i32x4_lt_u(v_24, p_1)\n  let v_26 = @simd.i32x4_gt_s(v_25, p_1)\n  let v_27 = @simd.i32x4_gt_u(v_26, p_1)\n  let v_28 = @simd.i32x4_le_s(v_27, p_1)\n  let v_29 = @simd.i32x4_le_u(v_28, p_1)\n  let v_30 = @simd.i32x4_ge_s(v_29, p_1)\n  let v_31 = @simd.i32x4_ge_u(v_30, p_1)\n  let v_32 = @simd.i64x2_eq(v_31, p_1)\n  let v_33 = @simd.i64x2_ne(v_32, p_1)\n  let v_34 = @simd.i64x2_lt_s(v_33, p_1)\n  let v_35 = @simd.i64x2_gt_s(v_34, p_1)\n  let v_36 = @simd.i64x2_le_s(v_35, p_1)\n  let v_37 = @simd.i64x2_ge_s(v_36, p_1)\n  return v_37\n}\n"
  assert_eq(lower_printed(simd_s4c_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s4c_func()), lower_printed(simd_s4c_func()))
  // 結果は V128 のまま。int 化・再解釈の経路を通らない。
  assert_false(expected.contains("@rt.b2i"))
  assert_false(expected.contains("reinterpret"))
}

///|
/// SIMD S4c: 比較の引数順は Wasm のスタック順 a → b。左オペランドが先に
/// 評価され、両方の式がそのまま引数位置に描画される。
test "lower simd-s4c: operands keep a then b order" {
  let f = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Un(@ssa.I8x16Abs, test_v(2), test_v(3))),
      test_op(2, @ssa.V128Cmp(@ssa.I16x8LtU, test_v(2), test_v(3), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_add(p_0, p_1)\n  let v_3 = @simd.i8x16_abs(v_2)\n  let v_4 = @simd.i16x8_lt_u(v_2, v_3)\n  return v_4\n}\n",
  )
  // 呼び出し内で a → b の順に並ぶ。
  let line = "  let v_4 = @simd.i16x8_lt_u(v_2, v_3)"
  assert_true(s.contains(line))
  let a_pos = s.find("@simd.i16x8_lt_u(v_2, v_3)").unwrap()
  let b_pos = s.find("v_3)").unwrap()
  assert_true(a_pos < b_pos)
}

///|
/// SIMD S4c: 比較の型エラー（a / b / out の 3 箇所）。比較はすべて
/// `(V128, V128) -> V128` で、結果は V128 のマスク。診断は wasm mnemonic を
/// 含む。
test "lower simd-s4c: comparison type errors are LowerError" {
  let make = fn(
    kind : @ssa.V128CmpKind,
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [a_ty, b_ty],
      [],
      [a_ty, b_ty, out_ty],
      [test_op(0, @ssa.V128Cmp(kind, test_v(0), test_v(1), test_v(2)))],
      @ssa.Return([]),
    )
  }
  // a が V128 でない。
  assert_eq(
    lower_error(make(@ssa.I8x16Eq, @ssa.I32, @ssa.V128, @ssa.V128)),
    "i8x16.eq a v_0 has type i32, expected v128 (in f_0)",
  )
  // b が V128 でない（i16x8.lt_u）。
  assert_eq(
    lower_error(make(@ssa.I16x8LtU, @ssa.V128, @ssa.I64, @ssa.V128)),
    "i16x8.lt_u b v_1 has type i64, expected v128 (in f_0)",
  )
  // out が V128 でない（i32x4.ge_s は i32 を返さない）。
  assert_eq(
    lower_error(make(@ssa.I32x4GeS, @ssa.V128, @ssa.V128, @ssa.I32)),
    "i32x4.ge_s output v_2 has type i32, expected v128 (in f_0)",
  )
  // i64x2 も同じ規則（結果は V128、i64 の真偽値ではない）。
  assert_eq(
    lower_error(make(@ssa.I64x2GeS, @ssa.V128, @ssa.F64, @ssa.V128)),
    "i64x2.ge_s b v_1 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(@ssa.I64x2Ne, @ssa.F32, @ssa.V128, @ssa.V128)),
    "i64x2.ne a v_0 has type f32, expected v128 (in f_0)",
  )
  assert_eq(
    lower_error(make(@ssa.I64x2LeS, @ssa.V128, @ssa.V128, @ssa.F64)),
    "i64x2.le_s output v_2 has type f64, expected v128 (in f_0)",
  )
  // 正常形は lower できる（a=V128, b=V128, out=V128）。
  let ok = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [test_op(0, @ssa.V128Cmp(@ssa.I64x2GeS, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_printed(ok).contains(
      "  let v_2 = @simd.i64x2_ge_s(p_0, p_1)\n  return v_2",
    ),
  )
}

///|
/// SIMD S4c: 36 命令は pure。未使用の比較は入力（純粋な計算）ごと DCE され、
/// 戻り値のパラメータだけが残る。使われている比較は残る。
test "lower simd-s4c: unused pure comparisons are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(3))),
      test_op(1, @ssa.V128Cmp(@ssa.I8x16LtU, test_v(3), test_v(0), test_v(4))),
      test_op(2, @ssa.V128Cmp(@ssa.I64x2GeS, test_v(0), test_v(1), test_v(5))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている比較は残り、未使用の入力計算は落ちる。
  let used = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Bin(@ssa.I8x16Sub, test_v(0), test_v(1), test_v(3))),
      test_op(2, @ssa.V128Cmp(@ssa.I32x4Eq, test_v(2), test_v(0), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_add(p_0, p_1)\n  let v_4 = @simd.i32x4_eq(v_2, p_0)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S4d: 18 命令（i16x8 の単項 2・shift 3・二項 13）を含む関数。
/// 各結果を次の入力へ連ねて、全 18 命令が実際に使われる形にする。
/// p_0 = v128, p_1 = v128, p_2 = i32（shift count）。
fn simd_s4d_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Un(@ssa.I16x8Abs, test_v(0), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I16x8Neg, test_v(3), test_v(4))),
      test_op(
        2,
        @ssa.Bin(@ssa.I16x8Q15MulrSatS, test_v(4), test_v(1), test_v(5)),
      ),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I16x8, @ssa.Shl, test_v(2), test_v(5), test_v(6)),
      ),
      test_op(
        4,
        @ssa.V128Shift(@ssa.I16x8, @ssa.ShrS, test_v(2), test_v(6), test_v(7)),
      ),
      test_op(
        5,
        @ssa.V128Shift(@ssa.I16x8, @ssa.ShrU, test_v(2), test_v(7), test_v(8)),
      ),
      test_op(6, @ssa.Bin(@ssa.I16x8Add, test_v(8), test_v(1), test_v(9))),
      test_op(7, @ssa.Bin(@ssa.I16x8AddSatS, test_v(9), test_v(1), test_v(10))),
      test_op(8, @ssa.Bin(@ssa.I16x8AddSatU, test_v(10), test_v(1), test_v(11))),
      test_op(9, @ssa.Bin(@ssa.I16x8Sub, test_v(11), test_v(1), test_v(12))),
      test_op(
        10,
        @ssa.Bin(@ssa.I16x8SubSatS, test_v(12), test_v(1), test_v(13)),
      ),
      test_op(
        11,
        @ssa.Bin(@ssa.I16x8SubSatU, test_v(13), test_v(1), test_v(14)),
      ),
      test_op(12, @ssa.Bin(@ssa.I16x8Mul, test_v(14), test_v(1), test_v(15))),
      test_op(13, @ssa.Bin(@ssa.I16x8MinS, test_v(15), test_v(1), test_v(16))),
      test_op(14, @ssa.Bin(@ssa.I16x8MinU, test_v(16), test_v(1), test_v(17))),
      test_op(15, @ssa.Bin(@ssa.I16x8MaxS, test_v(17), test_v(1), test_v(18))),
      test_op(16, @ssa.Bin(@ssa.I16x8MaxU, test_v(18), test_v(1), test_v(19))),
      test_op(17, @ssa.Bin(@ssa.I16x8AvgrU, test_v(19), test_v(1), test_v(20))),
    ],
    @ssa.Return([test_v(20)]),
  )
}

///|
/// SIMD S4d: 18 命令の lower golden。単項は `@simd.i16x8_abs/neg(v)`、
/// 二項は `@simd.i16x8_<op>(a, b)`、shift は `@simd.i16x8_shl/shr_s/shr_u(v, s)`。
/// シフト量はライブラリが `shift & 15` を行うため、呼び出し側のマスクなしで
/// i32 値 p_2 をそのまま渡す。
test "lower simd-s4d: 18 i16x8 ops golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i16x8_abs(p_0)\n  let v_4 = @simd.i16x8_neg(v_3)\n  let v_5 = @simd.i16x8_q15mulr_sat_s(v_4, p_1)\n  let v_6 = @simd.i16x8_shl(v_5, p_2)\n  let v_7 = @simd.i16x8_shr_s(v_6, p_2)\n  let v_8 = @simd.i16x8_shr_u(v_7, p_2)\n  let v_9 = @simd.i16x8_add(v_8, p_1)\n  let v_10 = @simd.i16x8_add_sat_s(v_9, p_1)\n  let v_11 = @simd.i16x8_add_sat_u(v_10, p_1)\n  let v_12 = @simd.i16x8_sub(v_11, p_1)\n  let v_13 = @simd.i16x8_sub_sat_s(v_12, p_1)\n  let v_14 = @simd.i16x8_sub_sat_u(v_13, p_1)\n  let v_15 = @simd.i16x8_mul(v_14, p_1)\n  let v_16 = @simd.i16x8_min_s(v_15, p_1)\n  let v_17 = @simd.i16x8_min_u(v_16, p_1)\n  let v_18 = @simd.i16x8_max_s(v_17, p_1)\n  let v_19 = @simd.i16x8_max_u(v_18, p_1)\n  let v_20 = @simd.i16x8_avgr_u(v_19, p_1)\n  return v_20\n}\n"
  assert_eq(lower_printed(simd_s4d_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s4d_func()), lower_printed(simd_s4d_func()))
}

///|
/// SIMD S4d: shift の形状は IR の `ShiftShape` が決める。同じ入力・同じ
/// `ShiftKind` でも i8x16 は `@simd.i8x16_shl`、i16x8 は `@simd.i16x8_shl`
/// へ分かれる。Wasm のスタック順 vec → shift のまま生成し、count は i32 の
/// 計算結果をそのまま渡す（呼び出し側の `& 7` / `& 15` マスクは付けない）。
test "lower simd-s4d: shift shape selects i16x8 API without extra mask" {
  let f = test_func(
    [@ssa.V128, @ssa.I32, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(2), test_v(3))),
      test_op(
        1,
        @ssa.V128Shift(@ssa.I8x16, @ssa.Shl, test_v(3), test_v(0), test_v(4)),
      ),
      test_op(
        2,
        @ssa.V128Shift(@ssa.I16x8, @ssa.Shl, test_v(3), test_v(0), test_v(5)),
      ),
      test_op(3, @ssa.Bin(@ssa.I16x8Add, test_v(4), test_v(5), test_v(6))),
    ],
    @ssa.Return([test_v(6)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int, p_2 : Int) -> V128 {\n  let v_3 = p_1 + p_2\n  let v_4 = @simd.i8x16_shl(p_0, v_3)\n  let v_5 = @simd.i16x8_shl(p_0, v_3)\n  let v_6 = @simd.i16x8_add(v_4, v_5)\n  return v_6\n}\n",
  )
  // 呼び出し側マスクを付けない（API 側が mod 16）。
  assert_true(s.contains("@simd.i16x8_shl(p_0, v_3)"))
  assert_true(s.contains("@simd.i8x16_shl(p_0, v_3)"))
  assert_false(s.contains("& 15"))
  assert_false(s.contains("& 7"))
  // i16x8 の 3 種すべてが i16x8 API へ写る。
  let g = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(
        0,
        @ssa.V128Shift(@ssa.I16x8, @ssa.Shl, test_v(1), test_v(0), test_v(2)),
      ),
      test_op(
        1,
        @ssa.V128Shift(@ssa.I16x8, @ssa.ShrS, test_v(1), test_v(2), test_v(3)),
      ),
      test_op(
        2,
        @ssa.V128Shift(@ssa.I16x8, @ssa.ShrU, test_v(1), test_v(3), test_v(4)),
      ),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(g),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  let v_2 = @simd.i16x8_shl(p_0, p_1)\n  let v_3 = @simd.i16x8_shr_s(v_2, p_1)\n  let v_4 = @simd.i16x8_shr_u(v_3, p_1)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S4d: 18 命令は pure。未使用の値は入力（i32 count の計算も含む）ごと
/// DCE され、戻り値のパラメータだけが残る。使われている命令は残り、使われて
/// いない兄弟の計算だけが落ちる。
test "lower simd-s4d: unused pure i16x8 ops are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(2), test_v(2), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I16x8Abs, test_v(0), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.I16x8Add, test_v(0), test_v(1), test_v(5))),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I16x8, @ssa.Shl, test_v(3), test_v(0), test_v(6)),
      ),
      test_op(4, @ssa.Un(@ssa.I16x8Neg, test_v(5), test_v(7))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている命令は残り、未使用の兄弟計算は落ちる。
  let used = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I16x8Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Bin(@ssa.I16x8Sub, test_v(0), test_v(1), test_v(3))),
      test_op(2, @ssa.Bin(@ssa.I16x8Mul, test_v(2), test_v(0), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i16x8_add(p_0, p_1)\n  let v_4 = @simd.i16x8_mul(v_2, p_0)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S4d: 単項・二項の型エラー（v128 入力・出力）。
test "lower simd-s4d: unary and binary type errors are LowerError" {
  // abs の入力が v128 でない。
  let bad_un_input = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Un(@ssa.I16x8Abs, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_input),
    "un input v_0 has type i32, expected v128 (in f_0)",
  )
  // neg の出力が v128 でない。
  let bad_un_output = test_func(
    [@ssa.V128],
    [],
    [@ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Un(@ssa.I16x8Neg, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_output),
    "un result v_1 has type i32, expected v128 (in f_0)",
  )
  // q15mulr_sat_s の lhs が v128 でない。
  let bad_bin_lhs = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [
      test_op(
        0,
        @ssa.Bin(@ssa.I16x8Q15MulrSatS, test_v(0), test_v(1), test_v(2)),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_lhs),
    "bin lhs v_0 has type i32, expected v128 (in f_0)",
  )
  // avgr_u の rhs が v128 でない。
  let bad_bin_rhs = test_func(
    [@ssa.V128, @ssa.F64],
    [],
    [@ssa.V128, @ssa.F64, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I16x8AvgrU, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_rhs),
    "bin rhs v_1 has type f64, expected v128 (in f_0)",
  )
  // mul の出力が v128 でない。
  let bad_bin_output = test_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Bin(@ssa.I16x8Mul, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_output),
    "bin result v_2 has type i32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S4d: i16x8 shift の型エラー。vec=V128・shift=I32・out=V128 の 3 箇所を
/// Shl / ShrS / ShrU でそれぞれ検査する。診断は i16x8 mnemonic を含む。
test "lower simd-s4d: i16x8 shift type errors are LowerError" {
  let make = fn(
    kind : @ssa.ShiftKind,
    vec_ty : @ssa.SType,
    shift_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [vec_ty, shift_ty],
      [],
      [vec_ty, shift_ty, out_ty],
      [
        test_op(
          0,
          @ssa.V128Shift(@ssa.I16x8, kind, test_v(1), test_v(0), test_v(2)),
        ),
      ],
      @ssa.Return([]),
    )
  }
  // shift が i32 でない。
  assert_eq(
    lower_error(make(@ssa.Shl, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i16x8.shl shift v_1 has type v128, expected i32 (in f_0)",
  )
  // vec が v128 でない。
  assert_eq(
    lower_error(make(@ssa.ShrS, @ssa.I32, @ssa.I32, @ssa.V128)),
    "i16x8.shr_s vector v_0 has type i32, expected v128 (in f_0)",
  )
  // out が v128 でない。
  assert_eq(
    lower_error(make(@ssa.ShrU, @ssa.V128, @ssa.I32, @ssa.I32)),
    "i16x8.shr_u output v_2 has type i32, expected v128 (in f_0)",
  )
  // 正常形（vec=V128, shift=I32, out=V128）は lower できる。
  let ok = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128],
    [
      test_op(
        0,
        @ssa.V128Shift(@ssa.I16x8, @ssa.ShrS, test_v(1), test_v(0), test_v(2)),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_printed(ok).contains(
      "  let v_2 = @simd.i16x8_shr_s(p_0, p_1)\n  return v_2",
    ),
  )
}

///|
/// SIMD S4e: 20 命令（i32x4 の単項 2・shift 3・二項 7、i64x2 の単項 2・
/// shift 3・二項 3）を含む関数。各結果を次の入力へ連ねて、全 20 命令が実際に
/// 使われる形にする。p_0 = v128, p_1 = v128, p_2 = i32（shift count）。
fn simd_s4e_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Un(@ssa.I32x4Abs, test_v(0), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I32x4Neg, test_v(3), test_v(4))),
      test_op(
        2,
        @ssa.V128Shift(@ssa.I32x4, @ssa.Shl, test_v(2), test_v(4), test_v(5)),
      ),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I32x4, @ssa.ShrS, test_v(2), test_v(5), test_v(6)),
      ),
      test_op(
        4,
        @ssa.V128Shift(@ssa.I32x4, @ssa.ShrU, test_v(2), test_v(6), test_v(7)),
      ),
      test_op(5, @ssa.Bin(@ssa.I32x4Add, test_v(7), test_v(1), test_v(8))),
      test_op(6, @ssa.Bin(@ssa.I32x4Sub, test_v(8), test_v(1), test_v(9))),
      test_op(7, @ssa.Bin(@ssa.I32x4Mul, test_v(9), test_v(1), test_v(10))),
      test_op(8, @ssa.Bin(@ssa.I32x4MinS, test_v(10), test_v(1), test_v(11))),
      test_op(9, @ssa.Bin(@ssa.I32x4MinU, test_v(11), test_v(1), test_v(12))),
      test_op(10, @ssa.Bin(@ssa.I32x4MaxS, test_v(12), test_v(1), test_v(13))),
      test_op(11, @ssa.Bin(@ssa.I32x4MaxU, test_v(13), test_v(1), test_v(14))),
      test_op(12, @ssa.Un(@ssa.I64x2Abs, test_v(14), test_v(15))),
      test_op(13, @ssa.Un(@ssa.I64x2Neg, test_v(15), test_v(16))),
      test_op(
        14,
        @ssa.V128Shift(@ssa.I64x2, @ssa.Shl, test_v(2), test_v(16), test_v(17)),
      ),
      test_op(
        15,
        @ssa.V128Shift(@ssa.I64x2, @ssa.ShrS, test_v(2), test_v(17), test_v(18)),
      ),
      test_op(
        16,
        @ssa.V128Shift(@ssa.I64x2, @ssa.ShrU, test_v(2), test_v(18), test_v(19)),
      ),
      test_op(17, @ssa.Bin(@ssa.I64x2Add, test_v(19), test_v(1), test_v(20))),
      test_op(18, @ssa.Bin(@ssa.I64x2Sub, test_v(20), test_v(1), test_v(21))),
      test_op(19, @ssa.Bin(@ssa.I64x2Mul, test_v(21), test_v(1), test_v(22))),
    ],
    @ssa.Return([test_v(22)]),
  )
}

///|
/// SIMD S4e: 20 命令の lower golden。単項は `@simd.i32x4_abs/neg(v)` /
/// `@simd.i64x2_abs/neg(v)`、二項は `@simd.i32x4_<op>(a, b)` /
/// `@simd.i64x2_<op>(a, b)`、shift は
/// `@simd.i32x4_shl/shr_s/shr_u(v, s)` / `@simd.i64x2_shl/shr_s/shr_u(v, s)`。
/// シフト量はライブラリが `shift & 31` / `shift & 63` を行うため、呼び出し側の
/// マスクなしで i32 値 p_2 をそのまま渡す。
test "lower simd-s4e: 20 i32x4/i64x2 ops golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i32x4_abs(p_0)\n  let v_4 = @simd.i32x4_neg(v_3)\n  let v_5 = @simd.i32x4_shl(v_4, p_2)\n  let v_6 = @simd.i32x4_shr_s(v_5, p_2)\n  let v_7 = @simd.i32x4_shr_u(v_6, p_2)\n  let v_8 = @simd.i32x4_add(v_7, p_1)\n  let v_9 = @simd.i32x4_sub(v_8, p_1)\n  let v_10 = @simd.i32x4_mul(v_9, p_1)\n  let v_11 = @simd.i32x4_min_s(v_10, p_1)\n  let v_12 = @simd.i32x4_min_u(v_11, p_1)\n  let v_13 = @simd.i32x4_max_s(v_12, p_1)\n  let v_14 = @simd.i32x4_max_u(v_13, p_1)\n  let v_15 = @simd.i64x2_abs(v_14)\n  let v_16 = @simd.i64x2_neg(v_15)\n  let v_17 = @simd.i64x2_shl(v_16, p_2)\n  let v_18 = @simd.i64x2_shr_s(v_17, p_2)\n  let v_19 = @simd.i64x2_shr_u(v_18, p_2)\n  let v_20 = @simd.i64x2_add(v_19, p_1)\n  let v_21 = @simd.i64x2_sub(v_20, p_1)\n  let v_22 = @simd.i64x2_mul(v_21, p_1)\n  return v_22\n}\n"
  assert_eq(lower_printed(simd_s4e_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s4e_func()), lower_printed(simd_s4e_func()))
}

///|
/// SIMD S4e: shift の形状は IR の `ShiftShape` が決める。同じ入力・同じ
/// `ShiftKind` でも i32x4 は `@simd.i32x4_*`、i64x2 は `@simd.i64x2_*` へ
/// 分かれる。Wasm のスタック順 vec → shift のまま生成し、count は i32 の
/// 計算結果をそのまま渡す（呼び出し側の `& 31` / `& 63` マスクは付けない）。
test "lower simd-s4e: shift shape selects i32x4/i64x2 API without extra mask" {
  let f = test_func(
    [@ssa.V128, @ssa.I32, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(2), test_v(3))),
      test_op(
        1,
        @ssa.V128Shift(@ssa.I32x4, @ssa.Shl, test_v(3), test_v(0), test_v(4)),
      ),
      test_op(
        2,
        @ssa.V128Shift(@ssa.I32x4, @ssa.ShrS, test_v(3), test_v(4), test_v(5)),
      ),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I32x4, @ssa.ShrU, test_v(3), test_v(5), test_v(6)),
      ),
      test_op(
        4,
        @ssa.V128Shift(@ssa.I64x2, @ssa.Shl, test_v(3), test_v(6), test_v(7)),
      ),
      test_op(
        5,
        @ssa.V128Shift(@ssa.I64x2, @ssa.ShrS, test_v(3), test_v(7), test_v(8)),
      ),
      test_op(
        6,
        @ssa.V128Shift(@ssa.I64x2, @ssa.ShrU, test_v(3), test_v(8), test_v(9)),
      ),
    ],
    @ssa.Return([test_v(9)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int, p_2 : Int) -> V128 {\n  let v_3 = p_1 + p_2\n  let v_4 = @simd.i32x4_shl(p_0, v_3)\n  let v_5 = @simd.i32x4_shr_s(v_4, v_3)\n  let v_6 = @simd.i32x4_shr_u(v_5, v_3)\n  let v_7 = @simd.i64x2_shl(v_6, v_3)\n  let v_8 = @simd.i64x2_shr_s(v_7, v_3)\n  let v_9 = @simd.i64x2_shr_u(v_8, v_3)\n  return v_9\n}\n",
  )
  // 呼び出し側マスクを付けない（API 側が mod 32 / mod 64）。
  assert_true(s.contains("@simd.i32x4_shl(p_0, v_3)"))
  assert_true(s.contains("@simd.i64x2_shr_u(v_8, v_3)"))
  assert_false(s.contains("& 31"))
  assert_false(s.contains("& 63"))
  assert_false(s.contains("& 7"))
  assert_false(s.contains("& 15"))
}

///|
/// SIMD S4e: 20 命令は pure。未使用の値は入力（i32 count の計算も含む）ごと
/// DCE され、戻り値のパラメータだけが残る。使われている命令は残り、使われて
/// いない兄弟の計算だけが落ちる。
test "lower simd-s4e: unused pure i32x4/i64x2 ops are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.I32,
      @ssa.I32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I32Add, test_v(2), test_v(2), test_v(3))),
      test_op(1, @ssa.Un(@ssa.I32x4Abs, test_v(0), test_v(4))),
      test_op(2, @ssa.Bin(@ssa.I32x4Add, test_v(0), test_v(1), test_v(5))),
      test_op(
        3,
        @ssa.V128Shift(@ssa.I32x4, @ssa.Shl, test_v(3), test_v(0), test_v(6)),
      ),
      test_op(4, @ssa.Un(@ssa.I64x2Neg, test_v(5), test_v(7))),
      test_op(5, @ssa.Bin(@ssa.I64x2Mul, test_v(0), test_v(1), test_v(8))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている命令は残り、未使用の兄弟計算は落ちる。
  let used = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I32x4Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Bin(@ssa.I32x4Sub, test_v(0), test_v(1), test_v(3))),
      test_op(2, @ssa.Bin(@ssa.I64x2Mul, test_v(2), test_v(0), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i32x4_add(p_0, p_1)\n  let v_4 = @simd.i64x2_mul(v_2, p_0)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S4e: 単項・二項の型エラー（v128 入力・出力）。i32x4 / i64x2 の全
/// variant が同じ規則（V128→V128 / V128,V128→V128）で検査される。
test "lower simd-s4e: unary and binary type errors are LowerError" {
  // abs の入力が v128 でない。
  let bad_un_input = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.V128],
    [test_op(0, @ssa.Un(@ssa.I32x4Abs, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_input),
    "un input v_0 has type i32, expected v128 (in f_0)",
  )
  // neg の出力が v128 でない。
  let bad_un_output = test_func(
    [@ssa.V128],
    [],
    [@ssa.V128, @ssa.I64],
    [test_op(0, @ssa.Un(@ssa.I64x2Neg, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_un_output),
    "un result v_1 has type i64, expected v128 (in f_0)",
  )
  // i32x4.add の lhs が v128 でない。
  let bad_bin_lhs = test_func(
    [@ssa.I32, @ssa.V128],
    [],
    [@ssa.I32, @ssa.V128, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I32x4Add, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_lhs),
    "bin lhs v_0 has type i32, expected v128 (in f_0)",
  )
  // i64x2.mul の rhs が v128 でない。
  let bad_bin_rhs = test_func(
    [@ssa.V128, @ssa.F64],
    [],
    [@ssa.V128, @ssa.F64, @ssa.V128],
    [test_op(0, @ssa.Bin(@ssa.I64x2Mul, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_rhs),
    "bin rhs v_1 has type f64, expected v128 (in f_0)",
  )
  // i32x4.max_u の出力が v128 でない。
  let bad_bin_output = test_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.I32],
    [test_op(0, @ssa.Bin(@ssa.I32x4MaxU, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_output),
    "bin result v_2 has type i32, expected v128 (in f_0)",
  )
  // i64x2.sub の出力が v128 でない。
  let bad_bin_output64 = test_func(
    [@ssa.V128, @ssa.V128],
    [],
    [@ssa.V128, @ssa.V128, @ssa.F32],
    [test_op(0, @ssa.Bin(@ssa.I64x2Sub, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_error(bad_bin_output64),
    "bin result v_2 has type f32, expected v128 (in f_0)",
  )
}

///|
/// SIMD S4e: i32x4 / i64x2 shift の型エラー。vec=V128・shift=I32・out=V128 の
/// 3 箇所を両形状・3 種で検査する。診断は shape + kind の wasm mnemonic
/// （`i32x4.shl` / `i64x2.shr_s` 等）を含む。
test "lower simd-s4e: i32x4/i64x2 shift type errors are LowerError" {
  let make = fn(
    shape : @ssa.ShiftShape,
    kind : @ssa.ShiftKind,
    vec_ty : @ssa.SType,
    shift_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> @ssa.Func {
    test_func(
      [vec_ty, shift_ty],
      [],
      [vec_ty, shift_ty, out_ty],
      [test_op(0, @ssa.V128Shift(shape, kind, test_v(1), test_v(0), test_v(2)))],
      @ssa.Return([]),
    )
  }
  // shift が i32 でない（i32x4.shl）。
  assert_eq(
    lower_error(make(@ssa.I32x4, @ssa.Shl, @ssa.V128, @ssa.V128, @ssa.V128)),
    "i32x4.shl shift v_1 has type v128, expected i32 (in f_0)",
  )
  // vec が v128 でない（i64x2.shr_s）。
  assert_eq(
    lower_error(make(@ssa.I64x2, @ssa.ShrS, @ssa.I32, @ssa.I32, @ssa.V128)),
    "i64x2.shr_s vector v_0 has type i32, expected v128 (in f_0)",
  )
  // out が v128 でない（i32x4.shr_u）。
  assert_eq(
    lower_error(make(@ssa.I32x4, @ssa.ShrU, @ssa.V128, @ssa.I32, @ssa.I32)),
    "i32x4.shr_u output v_2 has type i32, expected v128 (in f_0)",
  )
  // out が v128 でない（i64x2.shr_u）。
  assert_eq(
    lower_error(make(@ssa.I64x2, @ssa.ShrU, @ssa.V128, @ssa.I32, @ssa.F64)),
    "i64x2.shr_u output v_2 has type f64, expected v128 (in f_0)",
  )
  // 正常形（vec=V128, shift=I32, out=V128）は lower できる。
  let ok = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128],
    [
      test_op(
        0,
        @ssa.V128Shift(@ssa.I64x2, @ssa.ShrS, test_v(1), test_v(0), test_v(2)),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_printed(ok).contains(
      "  let v_2 = @simd.i64x2_shr_s(p_0, p_1)\n  return v_2",
    ),
  )
}

///|
/// SIMD S4f: 33 命令（extend 12・extmul 12・extadd_pairwise 4・narrow 4・
/// dot 1）を含む関数。各結果を次の入力へ連ねて全 33 命令が実際に使われる
/// 形にする（2 入力は直前の結果を a、固定引数 p_1 を b に渡す）。
/// p_0 = v128, p_1 = v128。
fn simd_s4f_func() -> @ssa.Func {
  test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.V128Extend(@ssa.I16x8LowI8x16S, test_v(0), test_v(2))),
      test_op(1, @ssa.V128Extend(@ssa.I16x8HighI8x16S, test_v(2), test_v(3))),
      test_op(2, @ssa.V128Extend(@ssa.I16x8LowI8x16U, test_v(3), test_v(4))),
      test_op(3, @ssa.V128Extend(@ssa.I16x8HighI8x16U, test_v(4), test_v(5))),
      test_op(4, @ssa.V128Extend(@ssa.I32x4LowI16x8S, test_v(5), test_v(6))),
      test_op(5, @ssa.V128Extend(@ssa.I32x4HighI16x8S, test_v(6), test_v(7))),
      test_op(6, @ssa.V128Extend(@ssa.I32x4LowI16x8U, test_v(7), test_v(8))),
      test_op(7, @ssa.V128Extend(@ssa.I32x4HighI16x8U, test_v(8), test_v(9))),
      test_op(8, @ssa.V128Extend(@ssa.I64x2LowI32x4S, test_v(9), test_v(10))),
      test_op(9, @ssa.V128Extend(@ssa.I64x2HighI32x4S, test_v(10), test_v(11))),
      test_op(10, @ssa.V128Extend(@ssa.I64x2LowI32x4U, test_v(11), test_v(12))),
      test_op(11, @ssa.V128Extend(@ssa.I64x2HighI32x4U, test_v(12), test_v(13))),
      test_op(
        12,
        @ssa.V128ExtMul(@ssa.I16x8LowI8x16S, test_v(13), test_v(1), test_v(14)),
      ),
      test_op(
        13,
        @ssa.V128ExtMul(@ssa.I16x8HighI8x16S, test_v(14), test_v(1), test_v(15)),
      ),
      test_op(
        14,
        @ssa.V128ExtMul(@ssa.I16x8LowI8x16U, test_v(15), test_v(1), test_v(16)),
      ),
      test_op(
        15,
        @ssa.V128ExtMul(@ssa.I16x8HighI8x16U, test_v(16), test_v(1), test_v(17)),
      ),
      test_op(
        16,
        @ssa.V128ExtMul(@ssa.I32x4LowI16x8S, test_v(17), test_v(1), test_v(18)),
      ),
      test_op(
        17,
        @ssa.V128ExtMul(@ssa.I32x4HighI16x8S, test_v(18), test_v(1), test_v(19)),
      ),
      test_op(
        18,
        @ssa.V128ExtMul(@ssa.I32x4LowI16x8U, test_v(19), test_v(1), test_v(20)),
      ),
      test_op(
        19,
        @ssa.V128ExtMul(@ssa.I32x4HighI16x8U, test_v(20), test_v(1), test_v(21)),
      ),
      test_op(
        20,
        @ssa.V128ExtMul(@ssa.I64x2LowI32x4S, test_v(21), test_v(1), test_v(22)),
      ),
      test_op(
        21,
        @ssa.V128ExtMul(@ssa.I64x2HighI32x4S, test_v(22), test_v(1), test_v(23)),
      ),
      test_op(
        22,
        @ssa.V128ExtMul(@ssa.I64x2LowI32x4U, test_v(23), test_v(1), test_v(24)),
      ),
      test_op(
        23,
        @ssa.V128ExtMul(@ssa.I64x2HighI32x4U, test_v(24), test_v(1), test_v(25)),
      ),
      test_op(
        24,
        @ssa.V128ExtAddPairwise(@ssa.I16x8I8x16S, test_v(25), test_v(26)),
      ),
      test_op(
        25,
        @ssa.V128ExtAddPairwise(@ssa.I16x8I8x16U, test_v(26), test_v(27)),
      ),
      test_op(
        26,
        @ssa.V128ExtAddPairwise(@ssa.I32x4I16x8S, test_v(27), test_v(28)),
      ),
      test_op(
        27,
        @ssa.V128ExtAddPairwise(@ssa.I32x4I16x8U, test_v(28), test_v(29)),
      ),
      test_op(
        28,
        @ssa.V128Narrow(@ssa.I8x16I16x8S, test_v(29), test_v(1), test_v(30)),
      ),
      test_op(
        29,
        @ssa.V128Narrow(@ssa.I8x16I16x8U, test_v(30), test_v(1), test_v(31)),
      ),
      test_op(
        30,
        @ssa.V128Narrow(@ssa.I16x8I32x4S, test_v(31), test_v(1), test_v(32)),
      ),
      test_op(
        31,
        @ssa.V128Narrow(@ssa.I16x8I32x4U, test_v(32), test_v(1), test_v(33)),
      ),
      test_op(32, @ssa.V128Dot(test_v(33), test_v(1), test_v(34))),
    ],
    @ssa.Return([test_v(34)]),
  )
}

///|
/// SIMD S4f: 33 命令の lower golden。すべて `@simd.<api>(a, b)`（2 入力:
/// narrow / extmul / dot）または `@simd.<api>(v)`（1 入力: extend /
/// extadd_pairwise）の実 API 呼び出しで、結果は V128 のまま（`@rt.b2i`・
/// reinterpret・ラッパを付けない）。extend 12 → extmul 12 → extadd_pairwise 4
/// → narrow 4 → dot 1 の順に全 33 命令を固定する。
test "lower simd-s4f: 33 narrow/extend/extmul/extadd/dot golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i16x8_extend_low_i8x16_s(p_0)\n  let v_3 = @simd.i16x8_extend_high_i8x16_s(v_2)\n  let v_4 = @simd.i16x8_extend_low_i8x16_u(v_3)\n  let v_5 = @simd.i16x8_extend_high_i8x16_u(v_4)\n  let v_6 = @simd.i32x4_extend_low_i16x8_s(v_5)\n  let v_7 = @simd.i32x4_extend_high_i16x8_s(v_6)\n  let v_8 = @simd.i32x4_extend_low_i16x8_u(v_7)\n  let v_9 = @simd.i32x4_extend_high_i16x8_u(v_8)\n  let v_10 = @simd.i64x2_extend_low_i32x4_s(v_9)\n  let v_11 = @simd.i64x2_extend_high_i32x4_s(v_10)\n  let v_12 = @simd.i64x2_extend_low_i32x4_u(v_11)\n  let v_13 = @simd.i64x2_extend_high_i32x4_u(v_12)\n  let v_14 = @simd.i16x8_extmul_low_i8x16_s(v_13, p_1)\n  let v_15 = @simd.i16x8_extmul_high_i8x16_s(v_14, p_1)\n  let v_16 = @simd.i16x8_extmul_low_i8x16_u(v_15, p_1)\n  let v_17 = @simd.i16x8_extmul_high_i8x16_u(v_16, p_1)\n  let v_18 = @simd.i32x4_extmul_low_i16x8_s(v_17, p_1)\n  let v_19 = @simd.i32x4_extmul_high_i16x8_s(v_18, p_1)\n  let v_20 = @simd.i32x4_extmul_low_i16x8_u(v_19, p_1)\n  let v_21 = @simd.i32x4_extmul_high_i16x8_u(v_20, p_1)\n  let v_22 = @simd.i64x2_extmul_low_i32x4_s(v_21, p_1)\n  let v_23 = @simd.i64x2_extmul_high_i32x4_s(v_22, p_1)\n  let v_24 = @simd.i64x2_extmul_low_i32x4_u(v_23, p_1)\n  let v_25 = @simd.i64x2_extmul_high_i32x4_u(v_24, p_1)\n  let v_26 = @simd.i16x8_extadd_pairwise_i8x16_s(v_25)\n  let v_27 = @simd.i16x8_extadd_pairwise_i8x16_u(v_26)\n  let v_28 = @simd.i32x4_extadd_pairwise_i16x8_s(v_27)\n  let v_29 = @simd.i32x4_extadd_pairwise_i16x8_u(v_28)\n  let v_30 = @simd.i8x16_narrow_i16x8_s(v_29, p_1)\n  let v_31 = @simd.i8x16_narrow_i16x8_u(v_30, p_1)\n  let v_32 = @simd.i16x8_narrow_i32x4_s(v_31, p_1)\n  let v_33 = @simd.i16x8_narrow_i32x4_u(v_32, p_1)\n  let v_34 = @simd.i32x4_dot_i16x8_s(v_33, p_1)\n  return v_34\n}\n"
  assert_eq(lower_printed(simd_s4f_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s4f_func()), lower_printed(simd_s4f_func()))
  // 結果は V128 のまま。int 化・再解釈の経路を通らない。
  assert_false(expected.contains("@rt.b2i"))
  assert_false(expected.contains("reinterpret"))
}

///|
/// SIMD S4f: 2 入力系（narrow / extmul / dot）は Wasm のスタック順 a → b を
/// そのまま引数に並べ、1 入力系（extend / extadd_pairwise）は v を 1 引数で
/// 渡す。左オペランドが先に評価され、両方の式がそのまま引数位置に描画される。
test "lower simd-s4f: operands keep a then b order" {
  let f = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Un(@ssa.I8x16Abs, test_v(2), test_v(3))),
      test_op(
        2,
        @ssa.V128Narrow(@ssa.I8x16I16x8S, test_v(2), test_v(3), test_v(4)),
      ),
      test_op(3, @ssa.V128Extend(@ssa.I16x8LowI8x16S, test_v(4), test_v(5))),
      test_op(
        4,
        @ssa.V128ExtMul(@ssa.I16x8LowI8x16S, test_v(4), test_v(5), test_v(6)),
      ),
      test_op(
        5,
        @ssa.V128ExtAddPairwise(@ssa.I16x8I8x16S, test_v(6), test_v(7)),
      ),
      test_op(6, @ssa.V128Dot(test_v(7), test_v(6), test_v(8))),
    ],
    @ssa.Return([test_v(8)]),
  )
  let s = lower_printed(f)
  assert_eq(
    s, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_add(p_0, p_1)\n  let v_3 = @simd.i8x16_abs(v_2)\n  let v_4 = @simd.i8x16_narrow_i16x8_s(v_2, v_3)\n  let v_5 = @simd.i16x8_extend_low_i8x16_s(v_4)\n  let v_6 = @simd.i16x8_extmul_low_i8x16_s(v_4, v_5)\n  let v_7 = @simd.i16x8_extadd_pairwise_i8x16_s(v_6)\n  let v_8 = @simd.i32x4_dot_i16x8_s(v_7, v_6)\n  return v_8\n}\n",
  )
  // 呼び出し内で a → b の順に並ぶ。
  let line = "  let v_4 = @simd.i8x16_narrow_i16x8_s(v_2, v_3)"
  assert_true(s.contains(line))
  let a_pos = s.find("i8x16_narrow_i16x8_s(v_2").unwrap()
  let b_pos = s.find("v_3)").unwrap()
  assert_true(a_pos < b_pos)
}

///|
/// SIMD S4f: 型エラー（narrow / extmul / dot は a・b・out の 3 箇所、extend /
/// extadd_pairwise は input・out の 2 箇所）が LowerError になり、診断には
/// wasm mnemonic が入る。正常形は lower できる。
test "lower simd-s4f: type errors are LowerError" {
  // 2 入力 narrow: a / b / out が V128。
  let narrow = fn(
    kind : @ssa.V128NarrowKind,
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [a_ty, b_ty],
        [],
        [a_ty, b_ty, out_ty],
        [test_op(0, @ssa.V128Narrow(kind, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    narrow(@ssa.I8x16I16x8S, @ssa.I32, @ssa.V128, @ssa.V128),
    "i8x16.narrow_i16x8_s a v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    narrow(@ssa.I16x8I32x4U, @ssa.V128, @ssa.I64, @ssa.V128),
    "i16x8.narrow_i32x4_u b v_1 has type i64, expected v128 (in f_0)",
  )
  assert_eq(
    narrow(@ssa.I8x16I16x8U, @ssa.V128, @ssa.V128, @ssa.I32),
    "i8x16.narrow_i16x8_u output v_2 has type i32, expected v128 (in f_0)",
  )
  // 1 入力 extend: input / out が V128。
  let extend_op = fn(
    kind : @ssa.V128ExtendKind,
    in_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.V128Extend(kind, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    extend_op(@ssa.I32x4LowI16x8S, @ssa.I32, @ssa.V128),
    "i32x4.extend_low_i16x8_s input v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    extend_op(@ssa.I64x2HighI32x4U, @ssa.V128, @ssa.F64),
    "i64x2.extend_high_i32x4_u output v_1 has type f64, expected v128 (in f_0)",
  )
  // 2 入力 extmul: a / b / out が V128。
  let extmul = fn(
    kind : @ssa.V128ExtMulKind,
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [a_ty, b_ty],
        [],
        [a_ty, b_ty, out_ty],
        [test_op(0, @ssa.V128ExtMul(kind, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    extmul(@ssa.I16x8HighI8x16U, @ssa.F32, @ssa.V128, @ssa.V128),
    "i16x8.extmul_high_i8x16_u a v_0 has type f32, expected v128 (in f_0)",
  )
  assert_eq(
    extmul(@ssa.I64x2LowI32x4S, @ssa.V128, @ssa.F64, @ssa.V128),
    "i64x2.extmul_low_i32x4_s b v_1 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    extmul(@ssa.I32x4HighI16x8U, @ssa.V128, @ssa.V128, @ssa.I32),
    "i32x4.extmul_high_i16x8_u output v_2 has type i32, expected v128 (in f_0)",
  )
  // 1 入力 extadd_pairwise: input / out が V128。
  let extadd = fn(
    kind : @ssa.V128ExtAddKind,
    in_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.V128ExtAddPairwise(kind, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    extadd(@ssa.I32x4I16x8U, @ssa.I64, @ssa.V128),
    "i32x4.extadd_pairwise_i16x8_u input v_0 has type i64, expected v128 (in f_0)",
  )
  assert_eq(
    extadd(@ssa.I16x8I8x16S, @ssa.V128, @ssa.I32),
    "i16x8.extadd_pairwise_i8x16_s output v_1 has type i32, expected v128 (in f_0)",
  )
  // dot: a / b / out が V128。
  let dot = fn(
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [a_ty, b_ty],
        [],
        [a_ty, b_ty, out_ty],
        [test_op(0, @ssa.V128Dot(test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    dot(@ssa.I32, @ssa.V128, @ssa.V128),
    "i32x4.dot_i16x8_s a v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    dot(@ssa.V128, @ssa.F64, @ssa.V128),
    "i32x4.dot_i16x8_s b v_1 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    dot(@ssa.V128, @ssa.V128, @ssa.I32),
    "i32x4.dot_i16x8_s output v_2 has type i32, expected v128 (in f_0)",
  )
  // 正常形は lower できる（全入出力 V128）。
  let ok = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(
        0,
        @ssa.V128Narrow(@ssa.I16x8I32x4S, test_v(0), test_v(1), test_v(2)),
      ),
      test_op(1, @ssa.V128Extend(@ssa.I16x8HighI8x16U, test_v(2), test_v(3))),
      test_op(2, @ssa.V128Dot(test_v(3), test_v(0), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_true(
    lower_printed(ok).contains(
      "  let v_2 = @simd.i16x8_narrow_i32x4_s(p_0, p_1)\n  let v_3 = @simd.i16x8_extend_high_i8x16_u(v_2)\n  let v_4 = @simd.i32x4_dot_i16x8_s(v_3, p_0)\n  return v_4",
    ),
  )
}

///|
/// SIMD S4f: 33 命令は pure。未使用の narrow / extend / extmul /
/// extadd_pairwise / dot は入力（純粋な計算）ごと DCE され、使われている
/// 演算とその入力だけが残る。
test "lower simd-s4f: unused pure ops are dropped" {
  let f = test_func(
    [@ssa.V128, @ssa.V128, @ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(3))),
      test_op(
        1,
        @ssa.V128Narrow(@ssa.I8x16I16x8S, test_v(3), test_v(0), test_v(4)),
      ),
      test_op(2, @ssa.V128Extend(@ssa.I64x2LowI32x4S, test_v(0), test_v(5))),
      test_op(
        3,
        @ssa.V128ExtMul(@ssa.I16x8LowI8x16S, test_v(0), test_v(1), test_v(6)),
      ),
      test_op(
        4,
        @ssa.V128ExtAddPairwise(@ssa.I16x8I8x16U, test_v(0), test_v(7)),
      ),
      test_op(5, @ssa.V128Dot(test_v(0), test_v(1), test_v(8))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている演算は残り、未使用の入力計算だけが落ちる。
  let used = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.Bin(@ssa.I8x16Add, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.Bin(@ssa.I8x16Sub, test_v(0), test_v(1), test_v(3))),
      test_op(2, @ssa.V128Extend(@ssa.I16x8LowI8x16S, test_v(2), test_v(4))),
      test_op(3, @ssa.V128Dot(test_v(4), test_v(0), test_v(5))),
    ],
    @ssa.Return([test_v(5)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_add(p_0, p_1)\n  let v_4 = @simd.i16x8_extend_low_i8x16_s(v_2)\n  let v_5 = @simd.i32x4_dot_i16x8_s(v_4, p_0)\n  return v_5\n}\n",
  )
}

///|
/// SIMD S5a: 36 命令の lower golden 用の手組み Func。params は p_0/p_1 が
/// V128、p_2 が F32（Float）、p_3 が F64（Double）。splat 2 → extract 2 →
/// replace 2 → f32x4 単項 7 → f64x2 単項 7 → f32x4 二項 8 → f64x2 二項 8 の
/// 順に 36 op を並べ、最後の結果 v_39 を返す。
fn simd_s5a_func() -> @ssa.Func {
  let values : Array[@ssa.SType] = [
    @ssa.V128,
    @ssa.V128,
    @ssa.F32,
    @ssa.F64,
    @ssa.V128,
    @ssa.V128,
    @ssa.F32,
    @ssa.F64,
    @ssa.V128,
    @ssa.V128,
  ]
  for _ in 0..<30 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Splat(test_v(2), test_v(4))),
    test_op(1, @ssa.F64x2Splat(test_v(3), test_v(5))),
    test_op(2, @ssa.F32x4ExtractLane(3, test_v(0), test_v(6))),
    test_op(3, @ssa.F64x2ExtractLane(1, test_v(1), test_v(7))),
    test_op(4, @ssa.F32x4ReplaceLane(2, test_v(4), test_v(6), test_v(8))),
    test_op(5, @ssa.F64x2ReplaceLane(0, test_v(5), test_v(7), test_v(9))),
    test_op(6, @ssa.F32x4Un(@ssa.Abs, test_v(8), test_v(10))),
    test_op(7, @ssa.F32x4Un(@ssa.Neg, test_v(10), test_v(11))),
    test_op(8, @ssa.F32x4Un(@ssa.Sqrt, test_v(11), test_v(12))),
    test_op(9, @ssa.F32x4Un(@ssa.Ceil, test_v(12), test_v(13))),
    test_op(10, @ssa.F32x4Un(@ssa.Floor, test_v(13), test_v(14))),
    test_op(11, @ssa.F32x4Un(@ssa.Trunc, test_v(14), test_v(15))),
    test_op(12, @ssa.F32x4Un(@ssa.Nearest, test_v(15), test_v(16))),
    test_op(13, @ssa.F64x2Un(@ssa.Abs, test_v(9), test_v(17))),
    test_op(14, @ssa.F64x2Un(@ssa.Neg, test_v(17), test_v(18))),
    test_op(15, @ssa.F64x2Un(@ssa.Sqrt, test_v(18), test_v(19))),
    test_op(16, @ssa.F64x2Un(@ssa.Ceil, test_v(19), test_v(20))),
    test_op(17, @ssa.F64x2Un(@ssa.Floor, test_v(20), test_v(21))),
    test_op(18, @ssa.F64x2Un(@ssa.Trunc, test_v(21), test_v(22))),
    test_op(19, @ssa.F64x2Un(@ssa.Nearest, test_v(22), test_v(23))),
    test_op(20, @ssa.F32x4Bin(@ssa.Add, test_v(16), test_v(0), test_v(24))),
    test_op(21, @ssa.F32x4Bin(@ssa.Sub, test_v(24), test_v(0), test_v(25))),
    test_op(22, @ssa.F32x4Bin(@ssa.Mul, test_v(25), test_v(0), test_v(26))),
    test_op(23, @ssa.F32x4Bin(@ssa.Div, test_v(26), test_v(0), test_v(27))),
    test_op(24, @ssa.F32x4Bin(@ssa.Min, test_v(27), test_v(0), test_v(28))),
    test_op(25, @ssa.F32x4Bin(@ssa.Max, test_v(28), test_v(0), test_v(29))),
    test_op(26, @ssa.F32x4Bin(@ssa.Pmin, test_v(29), test_v(0), test_v(30))),
    test_op(27, @ssa.F32x4Bin(@ssa.Pmax, test_v(30), test_v(0), test_v(31))),
    test_op(28, @ssa.F64x2Bin(@ssa.Add, test_v(31), test_v(23), test_v(32))),
    test_op(29, @ssa.F64x2Bin(@ssa.Sub, test_v(32), test_v(1), test_v(33))),
    test_op(30, @ssa.F64x2Bin(@ssa.Mul, test_v(33), test_v(1), test_v(34))),
    test_op(31, @ssa.F64x2Bin(@ssa.Div, test_v(34), test_v(1), test_v(35))),
    test_op(32, @ssa.F64x2Bin(@ssa.Min, test_v(35), test_v(1), test_v(36))),
    test_op(33, @ssa.F64x2Bin(@ssa.Max, test_v(36), test_v(1), test_v(37))),
    test_op(34, @ssa.F64x2Bin(@ssa.Pmin, test_v(37), test_v(1), test_v(38))),
    test_op(35, @ssa.F64x2Bin(@ssa.Pmax, test_v(38), test_v(1), test_v(39))),
  ]
  test_func(
    [@ssa.V128, @ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(39)]),
  )
}

///|
/// SIMD S5a: 36 命令の lower golden。すべて `@simd.<api>` の実 API 呼び出し
/// 1 個で、splat は scalar（F32/F64）、extract_lane は `(v, lane)` で戻り値
/// は Float/Double そのまま、replace_lane は `(v, x, lane)`（実 API の
/// `(value, replacement, lane)` 順）、un は 1 引数、bin は 2 引数 a → b。
/// 関数シグネチャの F32/F64 は `Float` / `Double` で描画される。
/// SIMD S6b: signaling NaN を quiet 化しない 12 演算（f32x4/f64x2 の
/// min/max/ceil/floor/trunc/nearest）は golden を
/// `_w2m_quiet_<shape>(@simd.<op>(...))` の包み形へ更新した。さらに
/// pmin/pmax 4 命令は core simd の pmin/pmax が JS target で sNaN を quiet 化
/// するため、`_w2m_pmin_<shape>(a, b)` / `_w2m_pmax_<shape>(a, b)`（比較 +
/// v128_bitselect）へ写像する形に更新した。abs/neg/sqrt、add/sub/mul/div は
/// 従来どおり包まない。
test "lower simd-s5a: 36 splat/extract/replace/rounding/arith golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Float, p_3 : Double) -> V128 {\n  let v_4 = @simd.f32x4_splat(p_2)\n  let v_5 = @simd.f64x2_splat(p_3)\n  let v_6 = @simd.f32x4_extract_lane(p_0, 3)\n  let v_7 = @simd.f64x2_extract_lane(p_1, 1)\n  let v_8 = @simd.f32x4_replace_lane(v_4, v_6, 2)\n  let v_9 = @simd.f64x2_replace_lane(v_5, v_7, 0)\n  let v_10 = @simd.f32x4_abs(v_8)\n  let v_11 = _w2m_neg_f32x4(v_10)\n  let v_12 = @simd.f32x4_sqrt(v_11)\n  let v_13 = _w2m_quiet_f32x4(@simd.f32x4_ceil(v_12))\n  let v_14 = _w2m_quiet_f32x4(@simd.f32x4_floor(v_13))\n  let v_15 = _w2m_quiet_f32x4(@simd.f32x4_trunc(v_14))\n  let v_16 = _w2m_quiet_f32x4(@simd.f32x4_nearest(v_15))\n  let v_17 = @simd.f64x2_abs(v_9)\n  let v_18 = _w2m_neg_f64x2(v_17)\n  let v_19 = @simd.f64x2_sqrt(v_18)\n  let v_20 = _w2m_quiet_f64x2(@simd.f64x2_ceil(v_19))\n  let v_21 = _w2m_quiet_f64x2(@simd.f64x2_floor(v_20))\n  let v_22 = _w2m_quiet_f64x2(@simd.f64x2_trunc(v_21))\n  let v_23 = _w2m_quiet_f64x2(@simd.f64x2_nearest(v_22))\n  let v_24 = @simd.f32x4_add(v_16, p_0)\n  let v_25 = @simd.f32x4_sub(v_24, p_0)\n  let v_26 = @simd.f32x4_mul(v_25, p_0)\n  let v_27 = @simd.f32x4_div(v_26, p_0)\n  let v_28 = _w2m_quiet_f32x4(@simd.f32x4_min(v_27, p_0))\n  let v_29 = _w2m_quiet_f32x4(@simd.f32x4_max(v_28, p_0))\n  let v_30 = _w2m_pmin_f32x4(v_29, p_0)\n  let v_31 = _w2m_pmax_f32x4(v_30, p_0)\n  let v_32 = @simd.f64x2_add(v_31, v_23)\n  let v_33 = @simd.f64x2_sub(v_32, p_1)\n  let v_34 = @simd.f64x2_mul(v_33, p_1)\n  let v_35 = @simd.f64x2_div(v_34, p_1)\n  let v_36 = _w2m_quiet_f64x2(@simd.f64x2_min(v_35, p_1))\n  let v_37 = _w2m_quiet_f64x2(@simd.f64x2_max(v_36, p_1))\n  let v_38 = _w2m_pmin_f64x2(v_37, p_1)\n  let v_39 = _w2m_pmax_f64x2(v_38, p_1)\n  return v_39\n}\n"
  assert_eq(lower_printed(simd_s5a_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s5a_func()), lower_printed(simd_s5a_func()))
  // 整数 lane の reinterpret / @rt.b2i は付かない（Float/Double そのまま）。
  assert_false(expected.contains("@rt.b2i"))
  assert_false(expected.contains("reinterpret_as_int"))
  assert_false(expected.contains("reinterpret_as_uint"))
}

///|
/// SIMD S5a: f32.const / f64.const を splat / replace_lane に通したとき、
/// Phase 6 のビット保持リテラル（`Float::reinterpret_from_int(<bits>)` /
/// `(<bits>L).reinterpret_as_double()`）がそのまま引数に描画される。
/// replace_lane の子は `(v, scalar, lane)` の順で、float スカラーは再解釈せず
/// 渡す。F32/F64 の関数引数・戻り値型も確認する。
/// SIMD S6b: 末尾の f64x2.pmax は `_w2m_pmax_f64x2(v_9, v_8)` へ写像される
/// ため golden を更新した（引数順 a → b はそのまま）。
test "lower simd-s5a: float literals and scalar arguments keep bits" {
  let f = test_func(
    [@ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.F32,
      @ssa.F64,
      @ssa.F32,
      @ssa.F64,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Const(@ssa.F32Bits(1065353216), test_v(3))),
      test_op(1, @ssa.Const(@ssa.F64Bits(-9223372036854775808L), test_v(4))),
      test_op(2, @ssa.F32x4Splat(test_v(3), test_v(5))),
      test_op(3, @ssa.F64x2Splat(test_v(4), test_v(6))),
      test_op(4, @ssa.F32x4ReplaceLane(1, test_v(5), test_v(3), test_v(7))),
      test_op(5, @ssa.F64x2ReplaceLane(0, test_v(6), test_v(2), test_v(8))),
      test_op(6, @ssa.F32x4Bin(@ssa.Add, test_v(7), test_v(8), test_v(9))),
      test_op(7, @ssa.F64x2Bin(@ssa.Pmax, test_v(9), test_v(8), test_v(10))),
    ],
    @ssa.Return([test_v(10)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Float, p_2 : Double) -> V128 {\n  let v_3 = Float::reinterpret_from_int(1065353216)\n  let v_4 = (-9223372036854775808L).reinterpret_as_double()\n  let v_5 = @simd.f32x4_splat(v_3)\n  let v_6 = @simd.f64x2_splat(v_4)\n  let v_7 = @simd.f32x4_replace_lane(v_5, v_3, 1)\n  let v_8 = @simd.f64x2_replace_lane(v_6, p_2, 0)\n  let v_9 = @simd.f32x4_add(v_7, v_8)\n  let v_10 = _w2m_pmax_f64x2(v_9, v_8)\n  return v_10\n}\n",
  )
}

///|
/// SIMD S5a: replace_lane の子と生成引数は実 API の `(value, replacement, lane)`
/// 順。Wasm のスタック順（value が下、replacement が上）をそのまま v → x →
/// lane に並べ、lane は末尾の即値 Int リテラルになる。
test "lower simd-s5a: replace_lane keeps value -> scalar -> lane order" {
  let f = test_func(
    [@ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    [@ssa.V128, @ssa.F32, @ssa.F64, @ssa.V128, @ssa.V128],
    [
      test_op(0, @ssa.F32x4ReplaceLane(3, test_v(0), test_v(1), test_v(3))),
      test_op(1, @ssa.F64x2ReplaceLane(1, test_v(3), test_v(2), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Float, p_2 : Double) -> V128 {\n  let v_3 = @simd.f32x4_replace_lane(p_0, p_1, 3)\n  let v_4 = @simd.f64x2_replace_lane(v_3, p_2, 1)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S5a: lane の境界（f32x4 は 0 と 3、f64x2 は 0 と 1）が lower できる
/// ことを固定する。extract_lane の戻り値は Float / Double で、そのまま
/// replace_lane のスカラーへ渡せる。
test "lower simd-s5a: extract/replace lane boundaries are accepted" {
  let f = test_func(
    [@ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.F32,
      @ssa.F32,
      @ssa.F64,
      @ssa.F64,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.F32x4ExtractLane(0, test_v(0), test_v(1))),
      test_op(1, @ssa.F32x4ExtractLane(3, test_v(0), test_v(2))),
      test_op(2, @ssa.F64x2ExtractLane(0, test_v(0), test_v(3))),
      test_op(3, @ssa.F64x2ExtractLane(1, test_v(0), test_v(4))),
      test_op(4, @ssa.F32x4ReplaceLane(0, test_v(0), test_v(1), test_v(5))),
      test_op(5, @ssa.F32x4ReplaceLane(3, test_v(5), test_v(2), test_v(6))),
      test_op(6, @ssa.F64x2ReplaceLane(0, test_v(6), test_v(3), test_v(7))),
      test_op(7, @ssa.F64x2ReplaceLane(1, test_v(7), test_v(4), test_v(8))),
    ],
    @ssa.Return([test_v(8)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n  let v_1 = @simd.f32x4_extract_lane(p_0, 0)\n  let v_2 = @simd.f32x4_extract_lane(p_0, 3)\n  let v_3 = @simd.f64x2_extract_lane(p_0, 0)\n  let v_4 = @simd.f64x2_extract_lane(p_0, 1)\n  let v_5 = @simd.f32x4_replace_lane(p_0, v_1, 0)\n  let v_6 = @simd.f32x4_replace_lane(v_5, v_2, 3)\n  let v_7 = @simd.f64x2_replace_lane(v_6, v_3, 0)\n  let v_8 = @simd.f64x2_replace_lane(v_7, v_4, 1)\n  return v_8\n}\n",
  )
}

///|
/// SIMD S5a: 型エラー（V128 / F32 / F64 の取り違え）が LowerError になり、
/// 診断には wasm mnemonic が入る。正常形は lower できる。
test "lower simd-s5a: type errors are LowerError" {
  // splat: scalar（F32/F64）-> out（V128）。
  let f32_splat = fn(scalar_ty : @ssa.SType, out_ty : @ssa.SType) -> String {
    lower_error(
      test_func(
        [scalar_ty],
        [],
        [scalar_ty, out_ty],
        [test_op(0, @ssa.F32x4Splat(test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_splat(@ssa.I32, @ssa.V128),
    "f32x4.splat scalar v_0 has type i32, expected f32 (in f_0)",
  )
  assert_eq(
    f32_splat(@ssa.F64, @ssa.V128),
    "f32x4.splat scalar v_0 has type f64, expected f32 (in f_0)",
  )
  assert_eq(
    f32_splat(@ssa.F32, @ssa.I32),
    "f32x4.splat output v_1 has type i32, expected v128 (in f_0)",
  )
  let f64_splat = fn(scalar_ty : @ssa.SType, out_ty : @ssa.SType) -> String {
    lower_error(
      test_func(
        [scalar_ty],
        [],
        [scalar_ty, out_ty],
        [test_op(0, @ssa.F64x2Splat(test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_splat(@ssa.I32, @ssa.V128),
    "f64x2.splat scalar v_0 has type i32, expected f64 (in f_0)",
  )
  assert_eq(
    f64_splat(@ssa.F32, @ssa.V128),
    "f64x2.splat scalar v_0 has type f32, expected f64 (in f_0)",
  )
  assert_eq(
    f64_splat(@ssa.F64, @ssa.I32),
    "f64x2.splat output v_1 has type i32, expected v128 (in f_0)",
  )
  // extract_lane: input（V128）-> out（F32/F64）。
  let f32_extract = fn(in_ty : @ssa.SType, out_ty : @ssa.SType) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.F32x4ExtractLane(0, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_extract(@ssa.I32, @ssa.F32),
    "f32x4.extract_lane input v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_extract(@ssa.V128, @ssa.F64),
    "f32x4.extract_lane output v_1 has type f64, expected f32 (in f_0)",
  )
  let f64_extract = fn(in_ty : @ssa.SType, out_ty : @ssa.SType) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.F64x2ExtractLane(0, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_extract(@ssa.F64, @ssa.F64),
    "f64x2.extract_lane input v_0 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    f64_extract(@ssa.V128, @ssa.F32),
    "f64x2.extract_lane output v_1 has type f32, expected f64 (in f_0)",
  )
  // replace_lane: vector（V128）・scalar（F32/F64）・out（V128）。
  let f32_replace = fn(
    vec_ty : @ssa.SType,
    scalar_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [vec_ty, scalar_ty],
        [],
        [vec_ty, scalar_ty, out_ty],
        [test_op(0, @ssa.F32x4ReplaceLane(0, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_replace(@ssa.I32, @ssa.F32, @ssa.V128),
    "f32x4.replace_lane vector v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_replace(@ssa.V128, @ssa.I32, @ssa.V128),
    "f32x4.replace_lane scalar v_1 has type i32, expected f32 (in f_0)",
  )
  assert_eq(
    f32_replace(@ssa.V128, @ssa.F32, @ssa.I32),
    "f32x4.replace_lane output v_2 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_replace(@ssa.V128, @ssa.F64, @ssa.V128),
    "f32x4.replace_lane scalar v_1 has type f64, expected f32 (in f_0)",
  )
  let f64_replace = fn(
    vec_ty : @ssa.SType,
    scalar_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [vec_ty, scalar_ty],
        [],
        [vec_ty, scalar_ty, out_ty],
        [test_op(0, @ssa.F64x2ReplaceLane(0, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_replace(@ssa.F64, @ssa.F64, @ssa.V128),
    "f64x2.replace_lane vector v_0 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    f64_replace(@ssa.V128, @ssa.F32, @ssa.V128),
    "f64x2.replace_lane scalar v_1 has type f32, expected f64 (in f_0)",
  )
  assert_eq(
    f64_replace(@ssa.V128, @ssa.F64, @ssa.F32),
    "f64x2.replace_lane output v_2 has type f32, expected v128 (in f_0)",
  )
  // 単項: input / out が V128。
  let f32_un = fn(
    op : @ssa.F32UnOp,
    in_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.F32x4Un(op, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_un(@ssa.Nearest, @ssa.I32, @ssa.V128),
    "f32x4.nearest input v_0 has type i32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_un(@ssa.Sqrt, @ssa.V128, @ssa.I32),
    "f32x4.sqrt output v_1 has type i32, expected v128 (in f_0)",
  )
  let f64_un = fn(
    op : @ssa.F64UnOp,
    in_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [in_ty],
        [],
        [in_ty, out_ty],
        [test_op(0, @ssa.F64x2Un(op, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_un(@ssa.Trunc, @ssa.F64, @ssa.V128),
    "f64x2.trunc input v_0 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    f64_un(@ssa.Abs, @ssa.V128, @ssa.I32),
    "f64x2.abs output v_1 has type i32, expected v128 (in f_0)",
  )
  // 二項: a / b / out が V128。
  let f32_bin = fn(
    op : @ssa.F32BinOp,
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [a_ty, b_ty],
        [],
        [a_ty, b_ty, out_ty],
        [test_op(0, @ssa.F32x4Bin(op, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_bin(@ssa.Pmin, @ssa.F32, @ssa.V128, @ssa.V128),
    "f32x4.pmin a v_0 has type f32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_bin(@ssa.Add, @ssa.V128, @ssa.F32, @ssa.V128),
    "f32x4.add b v_1 has type f32, expected v128 (in f_0)",
  )
  assert_eq(
    f32_bin(@ssa.Max, @ssa.V128, @ssa.V128, @ssa.F32),
    "f32x4.max output v_2 has type f32, expected v128 (in f_0)",
  )
  let f64_bin = fn(
    op : @ssa.F64BinOp,
    a_ty : @ssa.SType,
    b_ty : @ssa.SType,
    out_ty : @ssa.SType,
  ) -> String {
    lower_error(
      test_func(
        [a_ty, b_ty],
        [],
        [a_ty, b_ty, out_ty],
        [test_op(0, @ssa.F64x2Bin(op, test_v(0), test_v(1), test_v(2)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_bin(@ssa.Pmax, @ssa.F64, @ssa.V128, @ssa.V128),
    "f64x2.pmax a v_0 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    f64_bin(@ssa.Div, @ssa.V128, @ssa.F64, @ssa.V128),
    "f64x2.div b v_1 has type f64, expected v128 (in f_0)",
  )
  assert_eq(
    f64_bin(@ssa.Min, @ssa.V128, @ssa.V128, @ssa.F64),
    "f64x2.min output v_2 has type f64, expected v128 (in f_0)",
  )
  // 正常形は lower できる（splat → extract → replace → un → bin の連鎖）。
  let ok = test_func(
    [@ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    [@ssa.V128, @ssa.F32, @ssa.F64, @ssa.V128, @ssa.V128, @ssa.F32, @ssa.V128],
    [
      test_op(0, @ssa.F32x4Splat(test_v(1), test_v(3))),
      test_op(1, @ssa.F64x2Splat(test_v(2), test_v(4))),
      test_op(2, @ssa.F32x4ExtractLane(2, test_v(0), test_v(5))),
      test_op(3, @ssa.F32x4ReplaceLane(1, test_v(3), test_v(5), test_v(6))),
    ],
    @ssa.Return([test_v(6)]),
  )
  assert_eq(
    lower_printed(ok),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Float, p_2 : Double) -> V128 {\n  let v_3 = @simd.f32x4_splat(p_1)\n  let v_5 = @simd.f32x4_extract_lane(p_0, 2)\n  let v_6 = @simd.f32x4_replace_lane(v_3, v_5, 1)\n  return v_6\n}\n",
  )
}

///|
/// SIMD S5a: lane 範囲外（f32x4 は 0..3、f64x2 は 0..1）が LowerError に
/// なる。extract_lane / replace_lane の両方で境界外の正負を検査する。
test "lower simd-s5a: lane out of range is LowerError" {
  let f32_extract = fn(lane : Int32) -> String {
    lower_error(
      test_func(
        [@ssa.V128],
        [],
        [@ssa.V128, @ssa.F32],
        [test_op(0, @ssa.F32x4ExtractLane(lane, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_extract(4),
    "f32x4.extract_lane lane 4 is out of range 0..3 (in f_0)",
  )
  assert_eq(
    f32_extract(-1),
    "f32x4.extract_lane lane -1 is out of range 0..3 (in f_0)",
  )
  let f64_extract = fn(lane : Int32) -> String {
    lower_error(
      test_func(
        [@ssa.V128],
        [],
        [@ssa.V128, @ssa.F64],
        [test_op(0, @ssa.F64x2ExtractLane(lane, test_v(0), test_v(1)))],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_extract(2),
    "f64x2.extract_lane lane 2 is out of range 0..1 (in f_0)",
  )
  assert_eq(
    f64_extract(-1),
    "f64x2.extract_lane lane -1 is out of range 0..1 (in f_0)",
  )
  let f32_replace = fn(lane : Int32) -> String {
    lower_error(
      test_func(
        [@ssa.V128, @ssa.F32],
        [],
        [@ssa.V128, @ssa.F32, @ssa.V128],
        [
          test_op(
            0,
            @ssa.F32x4ReplaceLane(lane, test_v(0), test_v(1), test_v(2)),
          ),
        ],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f32_replace(4),
    "f32x4.replace_lane lane 4 is out of range 0..3 (in f_0)",
  )
  assert_eq(
    f32_replace(-1),
    "f32x4.replace_lane lane -1 is out of range 0..3 (in f_0)",
  )
  let f64_replace = fn(lane : Int32) -> String {
    lower_error(
      test_func(
        [@ssa.V128, @ssa.F64],
        [],
        [@ssa.V128, @ssa.F64, @ssa.V128],
        [
          test_op(
            0,
            @ssa.F64x2ReplaceLane(lane, test_v(0), test_v(1), test_v(2)),
          ),
        ],
        @ssa.Return([]),
      ),
    )
  }
  assert_eq(
    f64_replace(2),
    "f64x2.replace_lane lane 2 is out of range 0..1 (in f_0)",
  )
  assert_eq(
    f64_replace(-1),
    "f64x2.replace_lane lane -1 is out of range 0..1 (in f_0)",
  )
}

///|
/// SIMD S5a: 36 命令はすべて pure。未使用の splat / extract_lane /
/// replace_lane / un / bin は、入力の計算（f32.const 等）ごと DCE され、
/// 使われている演算とその入力だけが残る。
/// SIMD S6b: 使われている f32x4.nearest が `_w2m_quiet_f32x4(...)` で包まれ、
/// f32x4.pmin が `_w2m_pmin_f32x4(...)` へ写像されるため golden を更新した
/// （未使用の対象演算はラップ・ヘルパ呼び出しごと落ちる）。
test "lower simd-s5a: unused pure ops are dropped" {
  // すべての 36 命令を未使用のまま並べる（return は p_0）。
  let all_unused = test_func(
    [@ssa.V128, @ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
      @ssa.F64,
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
      @ssa.F64,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Const(@ssa.F32Bits(0), test_v(14))),
      test_op(1, @ssa.F32x4Splat(test_v(14), test_v(15))),
      test_op(2, @ssa.F32x4Splat(test_v(2), test_v(4))),
      test_op(3, @ssa.F64x2Splat(test_v(3), test_v(5))),
      test_op(4, @ssa.F32x4ExtractLane(0, test_v(0), test_v(6))),
      test_op(5, @ssa.F64x2ExtractLane(0, test_v(1), test_v(7))),
      test_op(6, @ssa.F32x4ReplaceLane(0, test_v(0), test_v(2), test_v(8))),
      test_op(7, @ssa.F64x2ReplaceLane(0, test_v(1), test_v(3), test_v(9))),
      test_op(8, @ssa.F32x4Un(@ssa.Abs, test_v(0), test_v(10))),
      test_op(9, @ssa.F64x2Un(@ssa.Nearest, test_v(1), test_v(11))),
      test_op(10, @ssa.F32x4Bin(@ssa.Pmin, test_v(0), test_v(1), test_v(12))),
      test_op(11, @ssa.F64x2Bin(@ssa.Pmax, test_v(0), test_v(1), test_v(13))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(all_unused),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Float, p_3 : Double) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている連鎖だけが残り、未使用の f64x2.splat とその入力の
  // f32.const 計算は落ちる。
  let used = test_func(
    [@ssa.V128, @ssa.V128, @ssa.F32, @ssa.F64],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
      @ssa.F64,
      @ssa.F32,
      @ssa.V128,
      @ssa.F32,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.F32,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Const(@ssa.F32Bits(1065353216), test_v(4))),
      test_op(1, @ssa.F32x4Splat(test_v(4), test_v(5))),
      test_op(2, @ssa.F32x4ExtractLane(3, test_v(0), test_v(6))),
      test_op(3, @ssa.F32x4Un(@ssa.Nearest, test_v(5), test_v(7))),
      test_op(4, @ssa.F32x4Bin(@ssa.Pmin, test_v(7), test_v(1), test_v(8))),
      test_op(5, @ssa.F32x4ReplaceLane(2, test_v(8), test_v(6), test_v(9))),
      // 未使用（入力の f32.const と splat も落ちる）。
      test_op(6, @ssa.Const(@ssa.F32Bits(0), test_v(11))),
      test_op(7, @ssa.F32x4Splat(test_v(11), test_v(12))),
      // 未使用の f64x2.splat。
      test_op(8, @ssa.F64x2Splat(test_v(3), test_v(10))),
    ],
    @ssa.Return([test_v(9)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Float, p_3 : Double) -> V128 {\n  let v_4 = Float::reinterpret_from_int(1065353216)\n  let v_5 = @simd.f32x4_splat(v_4)\n  let v_6 = @simd.f32x4_extract_lane(p_0, 3)\n  let v_7 = _w2m_quiet_f32x4(@simd.f32x4_nearest(v_5))\n  let v_8 = _w2m_pmin_f32x4(v_7, p_1)\n  let v_9 = @simd.f32x4_replace_lane(v_8, v_6, 2)\n  return v_9\n}\n",
  )
}

///|
/// SIMD S5b: 22 命令（比較 12・変換 10）の lower golden 用の手組み Func。
/// params は p_0 / p_1 が V128。f32x4 比較 6（eq/ne/lt/gt/le/ge）→ f64x2
/// 比較 6 → 変換 10（demote → promote → trunc_sat f32 s/u → trunc_sat f64
/// s/u_zero → convert f32 s/u → convert f64 low s/u）の順に v_2..v_23 を並べ、
/// 最後の結果 v_23 を返す。
fn simd_s5b_func() -> @ssa.Func {
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<22 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Cmp(@ssa.Eq, test_v(0), test_v(1), test_v(2))),
    test_op(1, @ssa.F32x4Cmp(@ssa.Ne, test_v(2), test_v(1), test_v(3))),
    test_op(2, @ssa.F32x4Cmp(@ssa.Lt, test_v(3), test_v(0), test_v(4))),
    test_op(3, @ssa.F32x4Cmp(@ssa.Gt, test_v(4), test_v(1), test_v(5))),
    test_op(4, @ssa.F32x4Cmp(@ssa.Le, test_v(5), test_v(0), test_v(6))),
    test_op(5, @ssa.F32x4Cmp(@ssa.Ge, test_v(6), test_v(1), test_v(7))),
    test_op(6, @ssa.F64x2Cmp(@ssa.Eq, test_v(7), test_v(0), test_v(8))),
    test_op(7, @ssa.F64x2Cmp(@ssa.Ne, test_v(8), test_v(1), test_v(9))),
    test_op(8, @ssa.F64x2Cmp(@ssa.Lt, test_v(9), test_v(0), test_v(10))),
    test_op(9, @ssa.F64x2Cmp(@ssa.Gt, test_v(10), test_v(1), test_v(11))),
    test_op(10, @ssa.F64x2Cmp(@ssa.Le, test_v(11), test_v(0), test_v(12))),
    test_op(11, @ssa.F64x2Cmp(@ssa.Ge, test_v(12), test_v(1), test_v(13))),
    test_op(
      12,
      @ssa.V128Convert(@ssa.F32x4DemoteF64x2Zero, test_v(13), test_v(14)),
    ),
    test_op(
      13,
      @ssa.V128Convert(@ssa.F64x2PromoteLowF32x4, test_v(14), test_v(15)),
    ),
    test_op(
      14,
      @ssa.V128Convert(@ssa.I32x4TruncSatF32x4S, test_v(15), test_v(16)),
    ),
    test_op(
      15,
      @ssa.V128Convert(@ssa.I32x4TruncSatF32x4U, test_v(16), test_v(17)),
    ),
    test_op(
      16,
      @ssa.V128Convert(@ssa.I32x4TruncSatF64x2SZero, test_v(17), test_v(18)),
    ),
    test_op(
      17,
      @ssa.V128Convert(@ssa.I32x4TruncSatF64x2UZero, test_v(18), test_v(19)),
    ),
    test_op(
      18,
      @ssa.V128Convert(@ssa.F32x4ConvertI32x4S, test_v(19), test_v(20)),
    ),
    test_op(
      19,
      @ssa.V128Convert(@ssa.F32x4ConvertI32x4U, test_v(20), test_v(21)),
    ),
    test_op(
      20,
      @ssa.V128Convert(@ssa.F64x2ConvertLowI32x4S, test_v(21), test_v(22)),
    ),
    test_op(
      21,
      @ssa.V128Convert(@ssa.F64x2ConvertLowI32x4U, test_v(22), test_v(23)),
    ),
  ]
  test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(23)]),
  )
}

///|
/// SIMD S5b: 22 命令の lower golden。すべて `@simd.<api>` の実 API 呼び出し
/// 1 個で、比較は 2 引数 a → b（結果は V128 のマスクのまま、`@rt.b2i` 等の
/// int 化は付かない）、変換は 1 引数 v（結果は V128 のまま）。関数シグネチャの
/// V128 はそのまま `V128` で描画される。
test "lower simd-s5b: 22 cmp/convert golden" {
  let expected = "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.f32x4_eq(p_0, p_1)\n  let v_3 = @simd.f32x4_ne(v_2, p_1)\n  let v_4 = @simd.f32x4_lt(v_3, p_0)\n  let v_5 = @simd.f32x4_gt(v_4, p_1)\n  let v_6 = @simd.f32x4_le(v_5, p_0)\n  let v_7 = @simd.f32x4_ge(v_6, p_1)\n  let v_8 = @simd.f64x2_eq(v_7, p_0)\n  let v_9 = @simd.f64x2_ne(v_8, p_1)\n  let v_10 = @simd.f64x2_lt(v_9, p_0)\n  let v_11 = @simd.f64x2_gt(v_10, p_1)\n  let v_12 = @simd.f64x2_le(v_11, p_0)\n  let v_13 = @simd.f64x2_ge(v_12, p_1)\n  let v_14 = @simd.f32x4_demote_f64x2_zero(v_13)\n  let v_15 = @simd.f64x2_promote_low_f32x4(v_14)\n  let v_16 = @simd.i32x4_trunc_sat_f32x4_s(v_15)\n  let v_17 = @simd.i32x4_trunc_sat_f32x4_u(v_16)\n  let v_18 = @simd.i32x4_trunc_sat_f64x2_s_zero(v_17)\n  let v_19 = @simd.i32x4_trunc_sat_f64x2_u_zero(v_18)\n  let v_20 = @simd.f32x4_convert_i32x4_s(v_19)\n  let v_21 = @simd.f32x4_convert_i32x4_u(v_20)\n  let v_22 = @simd.f64x2_convert_low_i32x4_s(v_21)\n  let v_23 = @simd.f64x2_convert_low_i32x4_u(v_22)\n  return v_23\n}\n"
  assert_eq(lower_printed(simd_s5b_func()), expected)
  // 決定性。
  assert_eq(lower_printed(simd_s5b_func()), lower_printed(simd_s5b_func()))
  // 比較結果・変換結果に int 化・再解釈・Scalar 演算への展開は入らない。
  let printed = lower_printed(simd_s5b_func())
  assert_false(printed.contains("b2i"))
  assert_false(printed.contains("reinterpret"))
  assert_false(printed.contains("f32x4_extract_lane"))
  assert_false(printed.contains("f32x4_replace_lane"))
}

///|
/// SIMD S5b: 型エラー（V128 以外の入出力）が LowerError になり、診断には
/// wasm mnemonic（`f32x4.eq` / `f64x2.ge` / `f32x4.convert_i32x4_s` 等）が
/// 入る。12 比較演算子・10 変換種別すべてで a / b / v / output の検査を固定
/// する。
test "lower simd-s5b: type errors are LowerError" {
  // 比較 6 演算子 × 形状 2。a / b / output の型違いを検査する。
  let f32_ops : Array[(@ssa.FloatCmpOp, String)] = [
    (@ssa.Eq, "f32x4.eq"),
    (@ssa.Ne, "f32x4.ne"),
    (@ssa.Lt, "f32x4.lt"),
    (@ssa.Gt, "f32x4.gt"),
    (@ssa.Le, "f32x4.le"),
    (@ssa.Ge, "f32x4.ge"),
  ]
  for entry in f32_ops {
    let (op, mnemonic) = entry
    assert_eq(
      lower_error(
        test_func(
          [@ssa.F32, @ssa.V128],
          [],
          [@ssa.F32, @ssa.V128, @ssa.V128],
          [test_op(0, @ssa.F32x4Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} a v_0 has type f32, expected v128 (in f_0)",
    )
    assert_eq(
      lower_error(
        test_func(
          [@ssa.V128, @ssa.F32],
          [],
          [@ssa.V128, @ssa.F32, @ssa.V128],
          [test_op(0, @ssa.F32x4Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} b v_1 has type f32, expected v128 (in f_0)",
    )
    assert_eq(
      lower_error(
        test_func(
          [@ssa.V128, @ssa.V128],
          [],
          [@ssa.V128, @ssa.V128, @ssa.F32],
          [test_op(0, @ssa.F32x4Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} output v_2 has type f32, expected v128 (in f_0)",
    )
  }
  let f64_ops : Array[(@ssa.FloatCmpOp, String)] = [
    (@ssa.Eq, "f64x2.eq"),
    (@ssa.Ne, "f64x2.ne"),
    (@ssa.Lt, "f64x2.lt"),
    (@ssa.Gt, "f64x2.gt"),
    (@ssa.Le, "f64x2.le"),
    (@ssa.Ge, "f64x2.ge"),
  ]
  for entry in f64_ops {
    let (op, mnemonic) = entry
    assert_eq(
      lower_error(
        test_func(
          [@ssa.F64, @ssa.V128],
          [],
          [@ssa.F64, @ssa.V128, @ssa.V128],
          [test_op(0, @ssa.F64x2Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} a v_0 has type f64, expected v128 (in f_0)",
    )
    assert_eq(
      lower_error(
        test_func(
          [@ssa.V128, @ssa.F64],
          [],
          [@ssa.V128, @ssa.F64, @ssa.V128],
          [test_op(0, @ssa.F64x2Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} b v_1 has type f64, expected v128 (in f_0)",
    )
    assert_eq(
      lower_error(
        test_func(
          [@ssa.V128, @ssa.V128],
          [],
          [@ssa.V128, @ssa.V128, @ssa.F64],
          [test_op(0, @ssa.F64x2Cmp(op, test_v(0), test_v(1), test_v(2)))],
          @ssa.Return([]),
        ),
      ),
      "\{mnemonic} output v_2 has type f64, expected v128 (in f_0)",
    )
  }
  // 変換 10 種。input（v） / output の型違いを検査する。
  let convert_kinds : Array[(@ssa.V128ConvertKind, String)] = [
    (@ssa.F32x4DemoteF64x2Zero, "f32x4.demote_f64x2_zero"),
    (@ssa.F64x2PromoteLowF32x4, "f64x2.promote_low_f32x4"),
    (@ssa.I32x4TruncSatF32x4S, "i32x4.trunc_sat_f32x4_s"),
    (@ssa.I32x4TruncSatF32x4U, "i32x4.trunc_sat_f32x4_u"),
    (@ssa.I32x4TruncSatF64x2SZero, "i32x4.trunc_sat_f64x2_s_zero"),
    (@ssa.I32x4TruncSatF64x2UZero, "i32x4.trunc_sat_f64x2_u_zero"),
    (@ssa.F32x4ConvertI32x4S, "f32x4.convert_i32x4_s"),
    (@ssa.F32x4ConvertI32x4U, "f32x4.convert_i32x4_u"),
    (@ssa.F64x2ConvertLowI32x4S, "f64x2.convert_low_i32x4_s"),
    (@ssa.F64x2ConvertLowI32x4U, "f64x2.convert_low_i32x4_u"),
  ]
  for entry in convert_kinds {
    let (kind, name) = entry
    assert_eq(
      lower_error(
        test_func(
          [@ssa.F32],
          [],
          [@ssa.F32, @ssa.V128],
          [test_op(0, @ssa.V128Convert(kind, test_v(0), test_v(1)))],
          @ssa.Return([]),
        ),
      ),
      "\{name} input v_0 has type f32, expected v128 (in f_0)",
    )
    assert_eq(
      lower_error(
        test_func(
          [@ssa.V128],
          [],
          [@ssa.V128, @ssa.F32],
          [test_op(0, @ssa.V128Convert(kind, test_v(0), test_v(1)))],
          @ssa.Return([]),
        ),
      ),
      "\{name} output v_1 has type f32, expected v128 (in f_0)",
    )
  }
}

///|
/// SIMD S5b: 22 命令はすべて pure。未使用の比較・変換は入力の計算ごと DCE
/// され、使われている演算とその入力だけが残る。v128.const も未使用の変換の
/// 入力なら落ちる。
test "lower simd-s5b: unused pure ops are dropped" {
  // 22 命令をすべて未使用のまま並べる（return は p_0）。
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<22 {
    values.push(@ssa.V128)
  }
  let all_unused = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    [
      test_op(0, @ssa.F32x4Cmp(@ssa.Eq, test_v(0), test_v(1), test_v(2))),
      test_op(1, @ssa.F32x4Cmp(@ssa.Ne, test_v(2), test_v(1), test_v(3))),
      test_op(2, @ssa.F32x4Cmp(@ssa.Lt, test_v(3), test_v(0), test_v(4))),
      test_op(3, @ssa.F32x4Cmp(@ssa.Gt, test_v(4), test_v(1), test_v(5))),
      test_op(4, @ssa.F32x4Cmp(@ssa.Le, test_v(5), test_v(0), test_v(6))),
      test_op(5, @ssa.F32x4Cmp(@ssa.Ge, test_v(6), test_v(1), test_v(7))),
      test_op(6, @ssa.F64x2Cmp(@ssa.Eq, test_v(7), test_v(0), test_v(8))),
      test_op(7, @ssa.F64x2Cmp(@ssa.Ne, test_v(8), test_v(1), test_v(9))),
      test_op(8, @ssa.F64x2Cmp(@ssa.Lt, test_v(9), test_v(0), test_v(10))),
      test_op(9, @ssa.F64x2Cmp(@ssa.Gt, test_v(10), test_v(1), test_v(11))),
      test_op(10, @ssa.F64x2Cmp(@ssa.Le, test_v(11), test_v(0), test_v(12))),
      test_op(11, @ssa.F64x2Cmp(@ssa.Ge, test_v(12), test_v(1), test_v(13))),
      test_op(
        12,
        @ssa.V128Convert(@ssa.F32x4DemoteF64x2Zero, test_v(13), test_v(14)),
      ),
      test_op(
        13,
        @ssa.V128Convert(@ssa.F64x2PromoteLowF32x4, test_v(14), test_v(15)),
      ),
      test_op(
        14,
        @ssa.V128Convert(@ssa.I32x4TruncSatF32x4S, test_v(15), test_v(16)),
      ),
      test_op(
        15,
        @ssa.V128Convert(@ssa.I32x4TruncSatF32x4U, test_v(16), test_v(17)),
      ),
      test_op(
        16,
        @ssa.V128Convert(@ssa.I32x4TruncSatF64x2SZero, test_v(17), test_v(18)),
      ),
      test_op(
        17,
        @ssa.V128Convert(@ssa.I32x4TruncSatF64x2UZero, test_v(18), test_v(19)),
      ),
      test_op(
        18,
        @ssa.V128Convert(@ssa.F32x4ConvertI32x4S, test_v(19), test_v(20)),
      ),
      test_op(
        19,
        @ssa.V128Convert(@ssa.F32x4ConvertI32x4U, test_v(20), test_v(21)),
      ),
      test_op(
        20,
        @ssa.V128Convert(@ssa.F64x2ConvertLowI32x4S, test_v(21), test_v(22)),
      ),
      test_op(
        21,
        @ssa.V128Convert(@ssa.F64x2ConvertLowI32x4U, test_v(22), test_v(23)),
      ),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(all_unused),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  return p_0\n}\n",
  )
  // 使われている連鎖（f32x4.lt → convert_i32x4_s → f64x2.ge）だけが残り、
  // 未使用の比較・変換・v128.const は入力ごと落ちる。
  let used_values : Array[@ssa.SType] = []
  for _ in 0..<10 {
    used_values.push(@ssa.V128)
  }
  let used = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    used_values,
    [
      test_op(0, @ssa.F32x4Cmp(@ssa.Lt, test_v(0), test_v(1), test_v(2))),
      test_op(
        1,
        @ssa.V128Convert(@ssa.F32x4ConvertI32x4S, test_v(2), test_v(3)),
      ),
      test_op(2, @ssa.F64x2Cmp(@ssa.Ge, test_v(3), test_v(0), test_v(4))),
      // 未使用の比較とその変換。
      test_op(3, @ssa.F32x4Cmp(@ssa.Ne, test_v(0), test_v(1), test_v(5))),
      test_op(
        4,
        @ssa.V128Convert(@ssa.I32x4TruncSatF64x2SZero, test_v(5), test_v(6)),
      ),
      // 未使用の v128.const とその変換（const も落ちる）。
      test_op(5, @ssa.Const(@ssa.V128(0L, 0L), test_v(7))),
      test_op(
        6,
        @ssa.V128Convert(@ssa.F32x4DemoteF64x2Zero, test_v(7), test_v(8)),
      ),
      // 未使用の変換（入力は p_1）。
      test_op(
        7,
        @ssa.V128Convert(@ssa.F64x2PromoteLowF32x4, test_v(1), test_v(9)),
      ),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(used),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.f32x4_lt(p_0, p_1)\n  let v_3 = @simd.f32x4_convert_i32x4_s(v_2)\n  let v_4 = @simd.f64x2_ge(v_3, p_0)\n  return v_4\n}\n",
  )
}

///|
/// SIMD S5b: R01-R05 非対象。lower は S5b 22 命令の簡約・定数畳み込み・
/// 代数書き換えを一切行わない。定数 v128 を入力にしても比較・変換はそのまま
/// `@simd.*` 呼び出しとして残り、呼び出し回数・引数順も変わらない。
test "lower simd-s5b: constant operands are not folded (R01-R05 non-target)" {
  let f = test_func(
    [@ssa.V128],
    [@ssa.V128],
    [
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
      @ssa.V128,
    ],
    [
      test_op(0, @ssa.Const(@ssa.V128(0L, 0L), test_v(1))),
      test_op(1, @ssa.Const(@ssa.V128(-1L, -1L), test_v(2))),
      test_op(2, @ssa.F32x4Cmp(@ssa.Eq, test_v(1), test_v(2), test_v(3))),
      test_op(
        3,
        @ssa.V128Convert(@ssa.F32x4ConvertI32x4S, test_v(3), test_v(4)),
      ),
      test_op(4, @ssa.F64x2Cmp(@ssa.Lt, test_v(2), test_v(4), test_v(5))),
      test_op(
        5,
        @ssa.V128Convert(@ssa.I32x4TruncSatF32x4S, test_v(5), test_v(6)),
      ),
    ],
    @ssa.Return([test_v(6)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n  let v_1 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n  let v_2 = @simd.i32x4_const(0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff)\n  let v_3 = @simd.f32x4_eq(v_1, v_2)\n  let v_4 = @simd.f32x4_convert_i32x4_s(v_3)\n  let v_5 = @simd.f64x2_lt(v_2, v_4)\n  let v_6 = @simd.i32x4_trunc_sat_f32x4_s(v_5)\n  return v_6\n}\n",
  )
  // 22 命令すべてを定数 v128 に適用しても、1 命令 1 呼び出しのまま残る。
  let all_const = simd_s5b_const_func()
  let printed = lower_printed(all_const)
  for
    api in [
      "f32x4_eq", "f32x4_ne", "f32x4_lt", "f32x4_gt", "f32x4_le", "f32x4_ge", "f64x2_eq",
      "f64x2_ne", "f64x2_lt", "f64x2_gt", "f64x2_le", "f64x2_ge", "f32x4_demote_f64x2_zero",
      "f64x2_promote_low_f32x4", "i32x4_trunc_sat_f32x4_s", "i32x4_trunc_sat_f32x4_u",
      "i32x4_trunc_sat_f64x2_s_zero", "i32x4_trunc_sat_f64x2_u_zero", "f32x4_convert_i32x4_s",
      "f32x4_convert_i32x4_u", "f64x2_convert_low_i32x4_s", "f64x2_convert_low_i32x4_u",
    ] {
    assert_true(printed.contains("@simd." + api + "("))
  }
  assert_eq(count_substr(printed, "@simd."), 24)
}

///|
/// SIMD S5b: R01-R05 非対象の検査用。2 個の定数 v128（v_0 = 0、v_1 = -1）を
/// 入力に、22 命令を 1 つずつ独立に適用し、22 個の結果を多値 return で返す。
/// 各演算の入力は定数なので、lower が畳み込むなら `@simd.*` 呼び出しが消える
/// （未使用の演算も DCE で消える）。定数 2 個 + 22 命令 = 24 個の `@simd.*`
/// 呼び出しが残ることを期待する。
fn simd_s5b_const_func() -> @ssa.Func {
  let f32_ops : Array[@ssa.FloatCmpOp] = [
    @ssa.Eq,
    @ssa.Ne,
    @ssa.Lt,
    @ssa.Gt,
    @ssa.Le,
    @ssa.Ge,
  ]
  let f64_ops : Array[@ssa.FloatCmpOp] = [
    @ssa.Eq,
    @ssa.Ne,
    @ssa.Lt,
    @ssa.Gt,
    @ssa.Le,
    @ssa.Ge,
  ]
  let kinds : Array[@ssa.V128ConvertKind] = [
    @ssa.F32x4DemoteF64x2Zero,
    @ssa.F64x2PromoteLowF32x4,
    @ssa.I32x4TruncSatF32x4S,
    @ssa.I32x4TruncSatF32x4U,
    @ssa.I32x4TruncSatF64x2SZero,
    @ssa.I32x4TruncSatF64x2UZero,
    @ssa.F32x4ConvertI32x4S,
    @ssa.F32x4ConvertI32x4U,
    @ssa.F64x2ConvertLowI32x4S,
    @ssa.F64x2ConvertLowI32x4U,
  ]
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.Const(@ssa.V128(0L, 0L), test_v(0))),
    test_op(1, @ssa.Const(@ssa.V128(-1L, -1L), test_v(1))),
  ]
  let mut out_idx = 2
  let results : Array[@ssa.SType] = []
  let ret_args : Array[@ssa.ValueId] = []
  for op in f32_ops {
    ops.push(
      test_op(
        ops.length(),
        @ssa.F32x4Cmp(op, test_v(0), test_v(1), test_v(out_idx)),
      ),
    )
    results.push(@ssa.V128)
    ret_args.push(test_v(out_idx))
    out_idx = out_idx + 1
  }
  for op in f64_ops {
    ops.push(
      test_op(
        ops.length(),
        @ssa.F64x2Cmp(op, test_v(0), test_v(1), test_v(out_idx)),
      ),
    )
    results.push(@ssa.V128)
    ret_args.push(test_v(out_idx))
    out_idx = out_idx + 1
  }
  for kind in kinds {
    ops.push(
      test_op(ops.length(), @ssa.V128Convert(kind, test_v(0), test_v(out_idx))),
    )
    results.push(@ssa.V128)
    ret_args.push(test_v(out_idx))
    out_idx = out_idx + 1
  }
  let all_values : Array[@ssa.SType] = []
  for _ in 0..<out_idx {
    all_values.push(@ssa.V128)
  }
  test_func([], results, all_values, ops, @ssa.Return(ret_args))
}

///|
/// 文字列中に部分文字列 `needle` が現れる回数（重なりは数えない）。
fn count_substr(haystack : String, needle : String) -> Int32 {
  let mut count = 0
  let mut pos = 0
  while pos + needle.length() <= haystack.length() {
    if haystack[pos:pos + needle.length()] == needle {
      count = count + 1
      pos = pos + needle.length()
    } else {
      pos = pos + 1
    }
  }
  count
}

// ---------------------------------------------------------------------------
// Phase 7-global: 定義 global の get / set（scalar + v128）。
// ---------------------------------------------------------------------------

///|
/// Phase 7-global: i32 global の get → 演算 → set → get の golden。
/// get は `let v_N = rt.g_<idx>`、set は `rt.g_<idx> = <value>` の代入文。
test "lower: global.get/global.set i32 golden" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.GlobalGet(0, @ssa.I32, test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(0), test_v(2))),
      test_op(3, @ssa.GlobalSet(0, @ssa.I32, test_v(2))),
      test_op(4, @ssa.GlobalGet(0, @ssa.I32, test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = rt.g_0\n  let v_2 = v_1 + p_0\n  rt.g_0 = v_2\n  let v_3 = rt.g_0\n  return v_3\n}\n",
  )
}

///|
/// Phase 7-global: i64 / f32 / f64 global の get/set は `Int64` / `Float` /
/// `Double` 型のまま `rt.g_N` 参照と代入文になる（型変換・再解釈を付けない）。
test "lower: global.get/global.set i64/f32/f64 golden" {
  let f = test_func(
    [@ssa.I64, @ssa.F32, @ssa.F64],
    [@ssa.I64, @ssa.F32, @ssa.F64],
    [@ssa.I64, @ssa.F32, @ssa.F64, @ssa.I64, @ssa.F32, @ssa.F64],
    [
      test_op(1, @ssa.GlobalGet(1, @ssa.I64, test_v(3))),
      test_op(2, @ssa.GlobalSet(1, @ssa.I64, test_v(3))),
      test_op(3, @ssa.GlobalGet(2, @ssa.F32, test_v(4))),
      test_op(4, @ssa.GlobalSet(2, @ssa.F32, test_v(4))),
      test_op(5, @ssa.GlobalGet(3, @ssa.F64, test_v(5))),
      test_op(6, @ssa.GlobalSet(3, @ssa.F64, test_v(5))),
    ],
    @ssa.Return([test_v(3), test_v(4), test_v(5)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64, p_1 : Float, p_2 : Double) -> (Int64, Float, Double) {\n  let v_3 = rt.g_1\n  rt.g_1 = v_3\n  let v_4 = rt.g_2\n  rt.g_2 = v_4\n  let v_5 = rt.g_3\n  rt.g_3 = v_5\n  return (v_3, v_4, v_5)\n}\n",
  )
}

///|
/// Phase 7-global: v128 global は `V128` 型の `rt.g_N` として読み書きし、
/// SIMD 演算の入力・出力にそのまま渡せる（`@simd.*` 呼び出しと同じ形）。
test "lower: global.get/global.set v128 golden" {
  let f = test_func(
    [@ssa.V128],
    [@ssa.I32],
    [@ssa.V128, @ssa.V128, @ssa.V128, @ssa.V128, @ssa.I32],
    [
      test_op(1, @ssa.GlobalGet(0, @ssa.V128, test_v(1))),
      test_op(2, @ssa.Bin(@ssa.V128Xor, test_v(1), test_v(0), test_v(2))),
      test_op(3, @ssa.GlobalSet(0, @ssa.V128, test_v(2))),
      test_op(4, @ssa.GlobalGet(0, @ssa.V128, test_v(3))),
      test_op(5, @ssa.ExtractLane(@ssa.I32x4, 0, test_v(3), test_v(4))),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n  let v_1 = rt.g_0\n  let v_2 = @simd.v128_xor(v_1, p_0)\n  rt.g_0 = v_2\n  let v_3 = rt.g_0\n  let v_4 = @simd.i32x4_extract_lane(v_3, 0).reinterpret_as_int()\n  return v_4\n}\n",
  )
}

///|
/// Phase 7-global: 複数 global への set / get は ops 配列の順序を保つ
/// （lower は並べ替えない）。同じ global への連続 set も順序どおりに出る。
test "lower: global.set order is preserved" {
  let f = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(1), test_v(0))),
      test_op(1, @ssa.GlobalSet(0, @ssa.I32, test_v(0))),
      test_op(2, @ssa.Const(@ssa.I32(2), test_v(1))),
      test_op(3, @ssa.GlobalSet(0, @ssa.I32, test_v(1))),
      test_op(4, @ssa.GlobalSet(1, @ssa.I32, test_v(0))),
      test_op(5, @ssa.GlobalGet(0, @ssa.I32, test_v(2))),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 1\n  rt.g_0 = v_0\n  let v_1 = 2\n  rt.g_0 = v_1\n  rt.g_1 = v_0\n  let v_2 = rt.g_0\n  return v_2\n}\n",
  )
}

///|
/// Phase 7-global: 未使用の global.get は DCE で落とす。ただし global.set の
/// 値として使われる get は残す（set は削除不可、値式も実体化する）。
test "lower: unused global.get is eliminated, global.set value is kept" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.GlobalGet(0, @ssa.I32, test_v(1))),
      test_op(2, @ssa.GlobalGet(1, @ssa.I32, test_v(2))),
      test_op(3, @ssa.GlobalSet(2, @ssa.I32, test_v(2))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_2 = rt.g_1\n  rt.g_2 = v_2\n  return p_0\n}\n",
  )
  assert_true(!lower_printed(f).contains("rt.g_0"))
}

///|
/// Phase 7-global: global.set の値式は未使用でも実体化する（値の計算を DCE
/// しない）。set 自体も文として残る。
test "lower: global.set materializes its value expression" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Const(@ssa.I32(3), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32Mul, test_v(0), test_v(1), test_v(2))),
      test_op(3, @ssa.GlobalSet(0, @ssa.I32, test_v(2))),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 3\n  let v_2 = p_0 * v_1\n  rt.g_0 = v_2\n  return p_0\n}\n",
  )
}

///|
/// Phase 7-global: global op の型検証。
/// - get の出力型 / set の値型が op の `ty` と一致しない → LowerError
/// - ref 型 global（lower 対象外）→ LowerError
/// - 負の global 添字 → LowerError
test "lower: global op type and index errors" {
  let get_mismatch = test_func(
    [],
    [],
    [@ssa.I64],
    [test_op(0, @ssa.GlobalGet(0, @ssa.I32, test_v(0)))],
    @ssa.Return([]),
  )
  let msg_get = lower_error(get_mismatch)
  assert_true(
    msg_get.contains("global.get result v_0 has type i64, expected i32"),
  )
  let set_mismatch = test_func(
    [@ssa.I64],
    [],
    [@ssa.I64],
    [test_op(1, @ssa.GlobalSet(0, @ssa.I32, test_v(0)))],
    @ssa.Return([]),
  )
  let msg_set = lower_error(set_mismatch)
  assert_true(
    msg_set.contains("global.set value v_0 has type i64, expected i32"),
  )
  let ref_global = test_func(
    [],
    [@ssa.FuncRef],
    [@ssa.FuncRef],
    [test_op(0, @ssa.GlobalGet(0, @ssa.FuncRef, test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(ref_global),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = rt.g_0\n  return v_0\n}\n",
  )
  let neg_get = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.GlobalGet(-1, @ssa.I32, test_v(0)))],
    @ssa.Return([]),
  )
  let msg_neg_get = lower_error(neg_get)
  assert_true(msg_neg_get.contains("global index -1 is out of range"))
  let neg_set = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32],
    [test_op(1, @ssa.GlobalSet(-2, @ssa.I32, test_v(0)))],
    @ssa.Return([]),
  )
  let msg_neg_set = lower_error(neg_set)
  assert_true(msg_neg_set.contains("global index -2 is out of range"))
}

///|
/// SIMD S6b: 対象 12 命令（f32x4 / f64x2 の min/max と
/// ceil/floor/trunc/nearest = 6 命令 × 2 形状）の lower golden 用 Func。
/// すべてを連鎖させて未使用 DCE を避け、最後の v_13 を返す。
fn simd_s6b_target_func() -> @ssa.Func {
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<12 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Un(@ssa.Ceil, test_v(0), test_v(2))),
    test_op(1, @ssa.F32x4Un(@ssa.Floor, test_v(2), test_v(3))),
    test_op(2, @ssa.F32x4Un(@ssa.Trunc, test_v(3), test_v(4))),
    test_op(3, @ssa.F32x4Un(@ssa.Nearest, test_v(4), test_v(5))),
    test_op(4, @ssa.F64x2Un(@ssa.Ceil, test_v(5), test_v(6))),
    test_op(5, @ssa.F64x2Un(@ssa.Floor, test_v(6), test_v(7))),
    test_op(6, @ssa.F64x2Un(@ssa.Trunc, test_v(7), test_v(8))),
    test_op(7, @ssa.F64x2Un(@ssa.Nearest, test_v(8), test_v(9))),
    test_op(8, @ssa.F32x4Bin(@ssa.Min, test_v(9), test_v(1), test_v(10))),
    test_op(9, @ssa.F32x4Bin(@ssa.Max, test_v(10), test_v(1), test_v(11))),
    test_op(10, @ssa.F64x2Bin(@ssa.Min, test_v(11), test_v(1), test_v(12))),
    test_op(11, @ssa.F64x2Bin(@ssa.Max, test_v(12), test_v(1), test_v(13))),
  ]
  test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(13)]),
  )
}

///|
/// SIMD S6b: 対象 12 命令は結果を `_w2m_quiet_f32x4(...)` /
/// `_w2m_quiet_f64x2(...)` で包む（1 命令 = 1 let 内の包み、中間 let 無し）。
/// f32x4 は 6 個（rounding 4 + min/max 2）、f64x2 も 6 個。
test "lower simd-s6b: 12 target ops wrap in quiet helper calls" {
  let expected = "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_ceil(p_0))\n" +
    "  let v_3 = _w2m_quiet_f32x4(@simd.f32x4_floor(v_2))\n" +
    "  let v_4 = _w2m_quiet_f32x4(@simd.f32x4_trunc(v_3))\n" +
    "  let v_5 = _w2m_quiet_f32x4(@simd.f32x4_nearest(v_4))\n" +
    "  let v_6 = _w2m_quiet_f64x2(@simd.f64x2_ceil(v_5))\n" +
    "  let v_7 = _w2m_quiet_f64x2(@simd.f64x2_floor(v_6))\n" +
    "  let v_8 = _w2m_quiet_f64x2(@simd.f64x2_trunc(v_7))\n" +
    "  let v_9 = _w2m_quiet_f64x2(@simd.f64x2_nearest(v_8))\n" +
    "  let v_10 = _w2m_quiet_f32x4(@simd.f32x4_min(v_9, p_1))\n" +
    "  let v_11 = _w2m_quiet_f32x4(@simd.f32x4_max(v_10, p_1))\n" +
    "  let v_12 = _w2m_quiet_f64x2(@simd.f64x2_min(v_11, p_1))\n" +
    "  let v_13 = _w2m_quiet_f64x2(@simd.f64x2_max(v_12, p_1))\n" +
    "  return v_13\n" +
    "}\n"
  let printed = lower_printed(simd_s6b_target_func())
  assert_eq(printed, expected)
  // 決定性。
  assert_eq(lower_printed(simd_s6b_target_func()), printed)
}

///|
/// SIMD S6b: 対象外 14 命令（f32x4 / f64x2 の abs/neg/sqrt、add/sub/mul/div =
/// 7 命令 × 2 形状）は quieting ヘルパで包まず、`@simd.<api>` の直接呼び出しの
/// まま。
test "lower simd-s6b: non-target ops keep core simd calls (only neg uses XOR helper)" {
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<14 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Un(@ssa.Abs, test_v(0), test_v(2))),
    test_op(1, @ssa.F32x4Un(@ssa.Neg, test_v(2), test_v(3))),
    test_op(2, @ssa.F32x4Un(@ssa.Sqrt, test_v(3), test_v(4))),
    test_op(3, @ssa.F32x4Bin(@ssa.Add, test_v(4), test_v(1), test_v(5))),
    test_op(4, @ssa.F32x4Bin(@ssa.Sub, test_v(5), test_v(1), test_v(6))),
    test_op(5, @ssa.F32x4Bin(@ssa.Mul, test_v(6), test_v(1), test_v(7))),
    test_op(6, @ssa.F32x4Bin(@ssa.Div, test_v(7), test_v(1), test_v(8))),
    test_op(7, @ssa.F64x2Un(@ssa.Abs, test_v(8), test_v(9))),
    test_op(8, @ssa.F64x2Un(@ssa.Neg, test_v(9), test_v(10))),
    test_op(9, @ssa.F64x2Un(@ssa.Sqrt, test_v(10), test_v(11))),
    test_op(10, @ssa.F64x2Bin(@ssa.Add, test_v(11), test_v(1), test_v(12))),
    test_op(11, @ssa.F64x2Bin(@ssa.Sub, test_v(12), test_v(1), test_v(13))),
    test_op(12, @ssa.F64x2Bin(@ssa.Mul, test_v(13), test_v(1), test_v(14))),
    test_op(13, @ssa.F64x2Bin(@ssa.Div, test_v(14), test_v(1), test_v(15))),
  ]
  let f = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(15)]),
  )
  let expected = "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = @simd.f32x4_abs(p_0)\n" +
    "  let v_3 = _w2m_neg_f32x4(v_2)\n" +
    "  let v_4 = @simd.f32x4_sqrt(v_3)\n" +
    "  let v_5 = @simd.f32x4_add(v_4, p_1)\n" +
    "  let v_6 = @simd.f32x4_sub(v_5, p_1)\n" +
    "  let v_7 = @simd.f32x4_mul(v_6, p_1)\n" +
    "  let v_8 = @simd.f32x4_div(v_7, p_1)\n" +
    "  let v_9 = @simd.f64x2_abs(v_8)\n" +
    "  let v_10 = _w2m_neg_f64x2(v_9)\n" +
    "  let v_11 = @simd.f64x2_sqrt(v_10)\n" +
    "  let v_12 = @simd.f64x2_add(v_11, p_1)\n" +
    "  let v_13 = @simd.f64x2_sub(v_12, p_1)\n" +
    "  let v_14 = @simd.f64x2_mul(v_13, p_1)\n" +
    "  let v_15 = @simd.f64x2_div(v_14, p_1)\n" +
    "  return v_15\n" +
    "}\n"
  let printed = lower_printed(f)
  assert_eq(printed, expected)
  assert_false(printed.contains("_w2m_quiet"))
  assert_false(printed.contains("_w2m_pmin"))
  assert_false(printed.contains("_w2m_pmax"))
}

///|
/// SIMD S6b: pmin/pmax 4 命令（f32x4/f64x2）は core simd の pmin/pmax ではなく
/// 比較 + bitselect のヘルパ `_w2m_pmin_<shape>(a, b)` / `_w2m_pmax_<shape>(a, b)`
/// へ直接写像する（`@simd.f32x4_pmin` 等は生成されない）。引数は a → b の順。
test "lower simd-s6b: pmin/pmax map to compare+bitselect helper calls" {
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<4 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Bin(@ssa.Pmin, test_v(0), test_v(1), test_v(2))),
    test_op(1, @ssa.F32x4Bin(@ssa.Pmax, test_v(2), test_v(1), test_v(3))),
    test_op(2, @ssa.F64x2Bin(@ssa.Pmin, test_v(3), test_v(1), test_v(4))),
    test_op(3, @ssa.F64x2Bin(@ssa.Pmax, test_v(4), test_v(1), test_v(5))),
  ]
  let f = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(5)]),
  )
  let expected = "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmin_f32x4(p_0, p_1)\n" +
    "  let v_3 = _w2m_pmax_f32x4(v_2, p_1)\n" +
    "  let v_4 = _w2m_pmin_f64x2(v_3, p_1)\n" +
    "  let v_5 = _w2m_pmax_f64x2(v_4, p_1)\n" +
    "  return v_5\n" +
    "}\n"
  let printed = lower_printed(f)
  assert_eq(printed, expected)
  assert_false(printed.contains("@simd."))
  assert_false(printed.contains("f32x4_pmin"))
  assert_false(printed.contains("f32x4_pmax"))
  assert_false(printed.contains("f64x2_pmin"))
  assert_false(printed.contains("f64x2_pmax"))
}

///|
/// SIMD S6b: quieting 対象 12 命令と pmin/pmax 4 命令はすべて pure。未使用なら
/// 入力の計算ごと落ち、ヘルパ呼び出しも生成されない（ヘルパ不要 chunk の
/// 判定用）。
test "lower simd-s6b: unused target ops are dropped without helper calls" {
  let values : Array[@ssa.SType] = [@ssa.V128, @ssa.V128]
  for _ in 0..<16 {
    values.push(@ssa.V128)
  }
  let ops : Array[@ssa.Op] = [
    test_op(0, @ssa.F32x4Un(@ssa.Ceil, test_v(0), test_v(2))),
    test_op(1, @ssa.F32x4Un(@ssa.Floor, test_v(0), test_v(3))),
    test_op(2, @ssa.F32x4Un(@ssa.Trunc, test_v(0), test_v(4))),
    test_op(3, @ssa.F32x4Un(@ssa.Nearest, test_v(0), test_v(5))),
    test_op(4, @ssa.F64x2Un(@ssa.Ceil, test_v(0), test_v(6))),
    test_op(5, @ssa.F64x2Un(@ssa.Floor, test_v(0), test_v(7))),
    test_op(6, @ssa.F64x2Un(@ssa.Trunc, test_v(0), test_v(8))),
    test_op(7, @ssa.F64x2Un(@ssa.Nearest, test_v(0), test_v(9))),
    test_op(8, @ssa.F32x4Bin(@ssa.Min, test_v(0), test_v(1), test_v(10))),
    test_op(9, @ssa.F32x4Bin(@ssa.Max, test_v(0), test_v(1), test_v(11))),
    test_op(10, @ssa.F64x2Bin(@ssa.Min, test_v(0), test_v(1), test_v(12))),
    test_op(11, @ssa.F64x2Bin(@ssa.Max, test_v(0), test_v(1), test_v(13))),
    test_op(12, @ssa.F32x4Bin(@ssa.Pmin, test_v(0), test_v(1), test_v(14))),
    test_op(13, @ssa.F32x4Bin(@ssa.Pmax, test_v(0), test_v(1), test_v(15))),
    test_op(14, @ssa.F64x2Bin(@ssa.Pmin, test_v(0), test_v(1), test_v(16))),
    test_op(15, @ssa.F64x2Bin(@ssa.Pmax, test_v(0), test_v(1), test_v(17))),
  ]
  let f = test_func(
    [@ssa.V128, @ssa.V128],
    [@ssa.V128],
    values,
    ops,
    @ssa.Return([test_v(0)]),
  )
  let printed = lower_printed(f)
  assert_eq(
    printed, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  return p_0\n}\n",
  )
  assert_false(printed.contains("_w2m_"))
  assert_false(printed.contains("@simd."))
}

///|
/// Phase 7-call: 定義関数への直接呼び出し golden（i32/i64/f32/f64 の引数・
/// 戻り値）。`(rt.fn_sig_<sig_id>[<slot>])(rt, args...)` を 1 結果の let 束縛
/// として出力する。引数は IR の args 順（左から右）のまま渡る。
test "lower: direct call i32/i64/f32/f64 golden" {
  let f = test_func(
    [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64],
    [@ssa.I32, @ssa.I64, @ssa.F32, @ssa.F64],
    [
      @ssa.I32,
      @ssa.I64,
      @ssa.F32,
      @ssa.F64,
      @ssa.I32,
      @ssa.I64,
      @ssa.F32,
      @ssa.F64,
    ],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(4)]),
      ),
      test_op(
        1,
        @ssa.Call(2, 1, 3, [@ssa.I64], [@ssa.I64], [test_v(1)], [test_v(5)]),
      ),
      test_op(
        2,
        @ssa.Call(3, 2, 1, [@ssa.F32], [@ssa.F32], [test_v(2)], [test_v(6)]),
      ),
      test_op(
        3,
        @ssa.Call(4, 3, 2, [@ssa.F64], [@ssa.F64], [test_v(3)], [test_v(7)]),
      ),
    ],
    @ssa.Return([test_v(4), test_v(5), test_v(6), test_v(7)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int64, p_2 : Float, p_3 : Double) -> (Int, Int64, Float, Double) {\n  let v_4 = (rt.fn_sig_0[0])(rt, p_0)\n  let v_5 = (rt.fn_sig_1[3])(rt, p_1)\n  let v_6 = (rt.fn_sig_2[1])(rt, p_2)\n  let v_7 = (rt.fn_sig_3[2])(rt, p_3)\n  return (v_4, v_5, v_6, v_7)\n}\n",
  )
}

///|
/// Phase 7-call: v128 を運ぶ直接呼び出しと 0 結果呼び出しの golden。
/// v128 は `V128` のまま渡し、0 結果は式文 `(rt.fn_sig_<sig_id>[<slot>])(rt, ...)`
/// として出力する（結果なしの Unit 呼び出し）。
test "lower: direct call v128 and zero-result golden" {
  let f = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128],
    [
      test_op(
        0,
        @ssa.Call(
          2,
          0,
          0,
          [@ssa.V128, @ssa.I32],
          [@ssa.V128],
          [test_v(0), test_v(1)],
          [test_v(2)],
        ),
      ),
      test_op(1, @ssa.Call(3, 1, 5, [@ssa.V128], [], [test_v(2)], [])),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  let v_2 = (rt.fn_sig_0[0])(rt, p_0, p_1)\n  (rt.fn_sig_1[5])(rt, v_2)\n  return v_2\n}\n",
  )
}

///|
/// Phase 7-call: ネスト（呼び出し結果を別の呼び出しの引数へ渡す）・自己再帰・
/// 相互呼び出しの golden。呼び出し先は `func_idx` ではなく `sig_id` / `slot`
/// で関数テーブルを引くため、自己呼び出しも同じ生成形になる。
test "lower: direct call nested, recursive and mutual golden" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.Call(0, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(1)]),
      ),
      test_op(
        1,
        @ssa.Call(1, 1, 2, [@ssa.I32], [@ssa.I32], [test_v(1)], [test_v(2)]),
      ),
      test_op(
        2,
        @ssa.Call(2, 2, 0, [@ssa.I32], [@ssa.I32], [test_v(2)], [test_v(3)]),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = (rt.fn_sig_0[0])(rt, p_0)\n  let v_2 = (rt.fn_sig_1[2])(rt, v_1)\n  let v_3 = (rt.fn_sig_2[0])(rt, v_2)\n  return v_3\n}\n",
  )
}

///|
/// Phase 7-call: call は calls / may_trap の効果を持つため DCE しない。
/// - 結果が未使用でも呼び出しを `let _ = ...` で残す。
/// - 引数を計算する op（const / bin）も、呼び出しにだけ使われるなら実体化する。
/// - 0 結果の呼び出しも式文として残し、ops 配列の順序を保つ。
test "lower: direct call is kept when unused and materializes arguments" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Const(@ssa.I32(7), test_v(1))),
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(1), test_v(2))),
      test_op(
        2,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(2)], [test_v(3)]),
      ),
      test_op(3, @ssa.Call(2, 1, 1, [], [], [], [])),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 7\n  let v_2 = p_0 + v_1\n  let _ = (rt.fn_sig_0[0])(rt, v_2)\n  (rt.fn_sig_1[1])(rt)\n  return p_0\n}\n",
  )
}

///|
/// Phase 7-call: 呼び出し結果を後続の計算・別の呼び出しへ使う場合の golden。
/// 呼び出しの順序と結果の利用が保たれる。
test "lower: direct call results feed later calls and arithmetic" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 2, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(1)]),
      ),
      test_op(
        1,
        @ssa.Call(2, 1, 0, [@ssa.I32], [@ssa.I32], [test_v(1)], [test_v(2)]),
      ),
      test_op(2, @ssa.Bin(@ssa.I32Add, test_v(1), test_v(2), test_v(3))),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = (rt.fn_sig_0[2])(rt, p_0)\n  let v_2 = (rt.fn_sig_1[0])(rt, v_1)\n  let v_3 = v_1 + v_2\n  return v_3\n}\n",
  )
}

///|
/// Phase 7-call: call の型・arity・値 ID・添字の検証（LowerError）。
test "lower: call type and index errors" {
  // 引数型が param_types と一致しない。
  let arg_mismatch = test_func(
    [@ssa.I64],
    [],
    [@ssa.I64],
    [test_op(0, @ssa.Call(1, 0, 0, [@ssa.I32], [], [test_v(0)], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(arg_mismatch).contains(
      "call argument 0 v_0 has type i64, expected i32",
    ),
  )
  // 結果型が result_types と一致しない。
  let result_mismatch = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(1)]),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(result_mismatch).contains(
      "call result 0 v_1 has type i64, expected i32",
    ),
  )
  // 引数個数が param_types と一致しない。
  let args_arity = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Call(1, 0, 0, [@ssa.I32, @ssa.I32], [], [test_v(0)], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(args_arity).contains("call: 1 argument(s), expected 2"),
  )
  // 結果個数が result_types と一致しない。
  let results_arity = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Call(1, 0, 0, [@ssa.I32], [], [test_v(0)], [test_v(1)]))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(results_arity).contains("call: 1 result(s), expected 0"),
  )
  // 多値結果（2 個）はタプル分解 let で束縛する（使用結果は名前、未使用は _）。
  let multi_results = test_func(
    [],
    [@ssa.I32, @ssa.I64],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [], [@ssa.I32, @ssa.I64], [], [test_v(0), test_v(1)]),
      ),
    ],
    @ssa.Return([test_v(0), test_v(1)]),
  )
  assert_eq(
    lower_printed(multi_results),
    "///|\npub fn f_0(rt : @rt.Runtime) -> (Int, Int64) {\n  let (v_0, v_1) = (rt.fn_sig_0[0])(rt)\n  return (v_0, v_1)\n}\n",
  )
  // 片方の結果だけ使う場合は未使用側を `_` にする。
  let multi_partial = test_func(
    [],
    [@ssa.I64],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [], [@ssa.I32, @ssa.I64], [], [test_v(0), test_v(1)]),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(multi_partial),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n  let (_, v_1) = (rt.fn_sig_0[0])(rt)\n  return v_1\n}\n",
  )
  // 全結果未使用でも副作用・trap を残すため `let _ =` を出す。
  let multi_unused = test_func(
    [],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [], [@ssa.I32, @ssa.I64], [], [test_v(0), test_v(1)]),
      ),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(multi_unused),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  let _ = (rt.fn_sig_0[0])(rt)\n  return\n}\n",
  )
  // 参照型の引数・結果も Int（funcref の sentinel/index 表現）で lower する。
  let ref_param = test_func(
    [@ssa.FuncRef],
    [],
    [@ssa.FuncRef],
    [test_op(0, @ssa.Call(1, 0, 0, [@ssa.FuncRef], [], [test_v(0)], []))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(ref_param),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n  (rt.fn_sig_0[0])(rt, p_0)\n  return\n}\n",
  )
  let ref_result = test_func(
    [],
    [],
    [@ssa.FuncRef],
    [test_op(0, @ssa.Call(1, 0, 0, [], [@ssa.FuncRef], [], [test_v(0)]))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(ref_result),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  let _ = (rt.fn_sig_0[0])(rt)\n  return\n}\n",
  )
  // 負の func_idx / sig_id / slot。
  let neg_func = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.Call(-1, 0, 0, [], [], [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(neg_func).contains("call function index -1 is out of range"),
  )
  let neg_sig = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.Call(1, -2, 0, [], [], [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(neg_sig).contains("call signature index -2 is out of range"),
  )
  let neg_slot = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.Call(1, 0, -3, [], [], [], []))],
    @ssa.Return([]),
  )
  assert_true(lower_error(neg_slot).contains("call slot -3 is out of range"))
  // 範囲外の値 ID。
  let bad_arg = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Call(1, 0, 0, [@ssa.I32], [], [test_v(9)], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(bad_arg).contains(
      "call argument in f_0: value v_9 is out of range (values=1)",
    ),
  )
  let bad_result = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.Call(1, 0, 0, [], [@ssa.I32], [], [test_v(9)]))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(bad_result).contains(
      "call result in f_0: value v_9 is out of range (values=1)",
    ),
  )
}

///|
/// Phase 7-indirect: `call_indirect` の golden（1 結果・0 結果・引数順・
/// trap 文）。Legacy `emitter_func.mbt` の CallIndirect と同じ意味論で、
/// OOB の明示 bounds check（符号なし比較）→ `rt.table_get` → 未初期化検査 →
/// `rt.func_packed` → 型不一致検査 → `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])`
/// の順に文を出す。`type_idx` は検証のみで、callee は `sig_id` の
/// `fn_sig_<sig_id>` を引く。引数は IR の args 順（`p_1`, `p_0`）のまま渡す。
test "lower phase7-indirect: call_indirect golden (1 result, 0 result, trap statements)" {
  let f = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Const(@ssa.I32(7), test_v(3))),
      test_op(
        2,
        @ssa.CallIndirect(
          0,
          1,
          2,
          [@ssa.I32, @ssa.I32],
          [@ssa.I32],
          test_v(3),
          [test_v(1), test_v(0)],
          [test_v(4)],
        ),
      ),
      test_op(
        3,
        @ssa.CallIndirect(1, 0, 0, [@ssa.I32], [], test_v(2), [test_v(4)], []),
      ),
      test_op(4, @ssa.Bin(@ssa.I32Add, test_v(4), test_v(1), test_v(5))),
    ],
    @ssa.Return([test_v(5)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int, p_2 : Int) -> Int {\n  let v_3 = 7\n  if v_3.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, v_3)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 2 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let v_4 = (rt.fn_sig_2[_ci_p & 1048575])(rt, p_1, p_0)\n  if p_2.reinterpret_as_uint() >= rt.tables[1].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(1, p_2)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  (rt.fn_sig_0[_ci_p & 1048575])(rt, v_4)\n  let v_5 = v_4 + p_1\n  return v_5\n}\n",
  )
}

///|
/// Phase 7-indirect: v128 を引数・結果に含む間接呼び出しと、未使用 1 結果の
/// `let _ =` golden。v128 は `V128` のまま渡し、`fn_sig_<sig_id>` の
/// 呼び出し結果を未使用でも落とさない（trap・副作用を残す）。
test "lower phase7-indirect: v128 signature and unused single result golden" {
  let f = test_func(
    [@ssa.V128, @ssa.I32],
    [@ssa.V128],
    [@ssa.V128, @ssa.I32, @ssa.V128, @ssa.V128],
    [
      test_op(
        1,
        @ssa.CallIndirect(
          0,
          0,
          3,
          [@ssa.V128, @ssa.I32],
          [@ssa.V128],
          test_v(1),
          [test_v(0), test_v(1)],
          [test_v(2)],
        ),
      ),
      test_op(
        2,
        @ssa.CallIndirect(
          0,
          2,
          1,
          [@ssa.V128],
          [@ssa.V128],
          test_v(1),
          [test_v(2)],
          [test_v(3)],
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> V128 {\n  if p_1.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, p_1)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 3 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let v_2 = (rt.fn_sig_3[_ci_p & 1048575])(rt, p_0, p_1)\n  if p_1.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, p_1)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 1 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt, v_2)\n  return v_2\n}\n",
  )
}

///|
/// Phase 7-indirect: index と args の実体化順は Wasm の評価順（args を左から
/// 右に評価した後、最後に index）。IR の args は左→右、index は別フィールドで、
/// lower は ops 配列順のまま出力する。呼び出し文は args の順（v_1, v_2）を
/// 入れ替えない。
test "lower phase7-indirect: index and args materialize in Wasm evaluation order" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(0), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32Mul, test_v(0), test_v(0), test_v(2))),
      test_op(3, @ssa.Bin(@ssa.I32Sub, test_v(0), test_v(0), test_v(3))),
      test_op(
        4,
        @ssa.CallIndirect(
          0,
          0,
          0,
          [@ssa.I32, @ssa.I32],
          [@ssa.I32],
          test_v(3),
          [test_v(1), test_v(2)],
          [test_v(4)],
        ),
      ),
    ],
    @ssa.Return([test_v(4)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = p_0 + p_0\n  let v_2 = p_0 * p_0\n  let v_3 = p_0 - p_0\n  if v_3.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, v_3)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let v_4 = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_1, v_2)\n  return v_4\n}\n",
  )
}

///|
/// Phase 7-indirect: call_indirect は calls / may_trap の効果を持つため DCE
/// しない。
/// - 結果が未使用でも `let _ = (rt.fn_sig_...)(rt, ...)` で残す。
/// - 0 結果は式文で残す。
/// - 呼び出しにだけ使う index / args は実体化し、無関係な純粋 op（v_1 / v_5）
///   だけを落とす。文の順序（ops 順）は保つ。
test "lower phase7-indirect: DCE keeps call_indirect and its operands" {
  let f = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(1, @ssa.Const(@ssa.I32(1), test_v(1))),
      test_op(2, @ssa.Bin(@ssa.I32Add, test_v(0), test_v(0), test_v(2))),
      test_op(3, @ssa.Const(@ssa.I32(2), test_v(3))),
      test_op(
        4,
        @ssa.CallIndirect(
          0,
          0,
          0,
          [@ssa.I32],
          [@ssa.I32],
          test_v(3),
          [test_v(2)],
          [test_v(4)],
        ),
      ),
      test_op(5, @ssa.Bin(@ssa.I32Mul, test_v(0), test_v(0), test_v(5))),
      test_op(6, @ssa.CallIndirect(1, 3, 1, [], [], test_v(3), [], [])),
    ],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n  let v_2 = p_0 + p_0\n  let v_3 = 2\n  if v_3.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, v_3)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let _ = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_2)\n  if v_3.reinterpret_as_uint() >= rt.tables[1].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(1, v_3)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 1 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  (rt.fn_sig_1[_ci_p & 1048575])(rt)\n  return\n}\n",
  )
}

///|
/// Phase 7-indirect: `call_indirect` の型・arity・値 ID・添字の検証
/// （LowerError）。Verifier 済みの IR でも lower は防御的に再検査する。
test "lower phase7-indirect: call_indirect type and index errors" {
  // index の型が I32 でない。
  let index_type = test_func(
    [@ssa.I64],
    [],
    [@ssa.I64],
    [test_op(0, @ssa.CallIndirect(0, 0, 0, [], [], test_v(0), [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(index_type).contains(
      "call_indirect index v_0 has type i64, expected i32 (in f_0)",
    ),
  )
  // index の値 ID が範囲外。
  let index_range = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.CallIndirect(0, 0, 0, [], [], test_v(9), [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(index_range).contains(
      "call_indirect index in f_0: value v_9 is out of range (values=1)",
    ),
  )
  // 引数型が param_types と一致しない。
  let arg_mismatch = test_func(
    [@ssa.I32, @ssa.I64],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [@ssa.I32], [], test_v(0), [test_v(1)], []),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(arg_mismatch).contains(
      "call_indirect argument 0 v_1 has type i64, expected i32 (in f_0)",
    ),
  )
  // 結果型が result_types と一致しない。
  let result_mismatch = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [], [@ssa.I32], test_v(0), [], [test_v(1)]),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(result_mismatch).contains(
      "call_indirect result 0 v_1 has type i64, expected i32 (in f_0)",
    ),
  )
  // 引数個数が param_types と一致しない。
  let args_arity = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32],
    [
      test_op(
        0,
        @ssa.CallIndirect(
          0,
          0,
          0,
          [@ssa.I32, @ssa.I32],
          [],
          test_v(0),
          [test_v(0)],
          [],
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(args_arity).contains("call_indirect: 1 argument(s), expected 2"),
  )
  // 結果個数が result_types と一致しない。
  let results_arity = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.CallIndirect(0, 0, 0, [], [], test_v(0), [], [test_v(1)]))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(results_arity).contains(
      "call_indirect: 1 result(s), expected 0",
    ),
  )
  // 多値結果（2 個）はタプル分解 let で束縛する。
  let multi_results = test_func(
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [], [@ssa.I32, @ssa.I32], test_v(0), [], [
          test_v(1),
          test_v(2),
        ]),
      ),
    ],
    @ssa.Return([test_v(1), test_v(2)]),
  )
  let multi_code = lower_printed(multi_results)
  assert_true(
    multi_code.contains("pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> (Int, Int)"),
  )
  assert_true(
    multi_code.contains("let (v_1, v_2) = (rt.fn_sig_0[_ci_p & 1048575])(rt)"),
  )
  assert_true(multi_code.contains("return (v_1, v_2)"))
  // 全結果未使用でも trap 検査と call_indirect を残す。
  let multi_unused = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [], [@ssa.I32, @ssa.I32], test_v(0), [], [
          test_v(1),
          test_v(2),
        ]),
      ),
    ],
    @ssa.Return([]),
  )
  let multi_unused_code = lower_printed(multi_unused)
  assert_true(
    multi_unused_code.contains("let _ = (rt.fn_sig_0[_ci_p & 1048575])(rt)"),
  )
  // 参照型の引数・結果も Int で lower する。
  let ref_param = test_func(
    [@ssa.I32, @ssa.FuncRef],
    [],
    [@ssa.I32, @ssa.FuncRef],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [@ssa.FuncRef], [], test_v(0), [test_v(1)], []),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_printed(ref_param).contains(
      "pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit",
    ),
  )
  let ref_result = test_func(
    [@ssa.I32],
    [@ssa.FuncRef],
    [@ssa.I32, @ssa.FuncRef],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [], [@ssa.FuncRef], test_v(0), [], [
          test_v(1),
        ]),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  let ref_result_code = lower_printed(ref_result)
  assert_true(
    ref_result_code.contains("pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int"),
  )
  assert_true(ref_result_code.contains("rt.table_get(0, p_0)"))
  // 負の table_idx / type_idx / sig_id。
  let neg_table = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.CallIndirect(-1, 0, 0, [], [], test_v(0), [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(neg_table).contains(
      "call_indirect table index -1 is out of range (in f_0)",
    ),
  )
  let neg_type = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.CallIndirect(0, -2, 0, [], [], test_v(0), [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(neg_type).contains(
      "call_indirect type index -2 is out of range (in f_0)",
    ),
  )
  let neg_sig = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.CallIndirect(0, 0, -3, [], [], test_v(0), [], []))],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(neg_sig).contains(
      "call_indirect signature index -3 is out of range (in f_0)",
    ),
  )
  // 範囲外の引数・結果の値 ID。
  let bad_arg = test_func(
    [],
    [],
    [@ssa.I32],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [@ssa.I32], [], test_v(0), [test_v(9)], []),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(bad_arg).contains(
      "call_indirect argument in f_0: value v_9 is out of range (values=1)",
    ),
  )
  let bad_result = test_func(
    [],
    [],
    [@ssa.I32],
    [
      test_op(
        0,
        @ssa.CallIndirect(0, 0, 0, [], [@ssa.I32], test_v(0), [], [test_v(9)]),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(bad_result).contains(
      "call_indirect result in f_0: value v_9 is out of range (values=1)",
    ),
  )
}

///|
/// SIMD S7b: v128 メモリ式を含み、Call / CallIndirect も含む関数は
/// `let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data` を関数先頭に束縛し、
/// 各 Call / CallIndirect の直後（結果の使用・未使用を問わず、その文の後）に
/// `_w2m_mem_data = rt.mem.data` を出してデータ配列を読み直す。callee や
/// memory.grow が `rt.mem.data` を差し替えても、後続の v128.load が新配列を
/// 読むための再読込。
test "lower simd-s7b: v128 memory with call/call_indirect binds mutable data and reloads after calls" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.V128],
    [@ssa.I32, @ssa.V128, @ssa.I32, @ssa.V128, @ssa.I32],
    [
      test_op(0, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1))),
      test_op(
        1,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(2)]),
      ),
      test_op(2, @ssa.Load(@ssa.V128Load, memarg(4, 16), test_v(0), test_v(3))),
      test_op(
        3,
        @ssa.CallIndirect(
          0,
          0,
          0,
          [@ssa.I32],
          [@ssa.I32],
          test_v(2),
          [test_v(0)],
          [test_v(4)],
        ),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n  let _ = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  let v_2 = (rt.fn_sig_0[0])(rt, p_0)\n  _w2m_mem_data = rt.mem.data\n  let v_3 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 16)))\n  if v_2.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, v_2)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  let _ = (rt.fn_sig_0[_ci_p & 1048575])(rt, p_0)\n  _w2m_mem_data = rt.mem.data\n  return v_3\n}\n",
  )
}

///|
/// SIMD S7b: v128 メモリ式を含まない関数は `_w2m_mem_data` の束縛も再読込も
/// 出さない（従来とバイト同一）。Call だけの関数、スカラー load + Call、
/// スカラー store のみの関数を確認する。スカラー load/store は
/// `rt.mem.load_*` / `rt.mem.store_*` のまま。
test "lower simd-s7b: functions without v128 memory emit no data binding or reload" {
  let call_only = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(0)], [test_v(1)]),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(call_only),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = (rt.fn_sig_0[0])(rt, p_0)\n  return v_1\n}\n",
  )
  let scalar_load_call = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(0, @ssa.Load(@ssa.I32Load, memarg(2, 4), test_v(0), test_v(1))),
      test_op(
        1,
        @ssa.Call(1, 0, 0, [@ssa.I32], [@ssa.I32], [test_v(1)], [test_v(2)]),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(scalar_load_call),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = rt.mem.load_i32(@rt.mem_addr(p_0, 4))\n  let v_2 = (rt.fn_sig_0[0])(rt, v_1)\n  return v_2\n}\n",
  )
  let scalar_store = test_func(
    [@ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.Store(@ssa.I32Store, memarg(2, 8), test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(scalar_store),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Unit {\n  rt.mem.store_i32(@rt.mem_addr(p_0, 8), p_1)\n  return\n}\n",
  )
}

///|
/// SIMD S7b: 制御構造（if の then 領域）内の Call でも、再読込はその Call の
/// 直後・同じ制御構造内に出る（関数末尾や外側へ移動しない）。v128 メモリ式を
/// 含む関数なので先頭束縛は mutable。
test "lower simd-s7b: call inside if reloads data in place" {
  let then_region = phase3_region(
    None,
    [],
    [],
    [],
    0,
    0,
    [test_op(2, @ssa.Call(1, 0, 0, [], [], [], []))],
    @ssa.Yield([]),
  )
  let else_region = phase3_region(None, [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128],
    [
      test_op(0, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1))),
      test_op(1, @ssa.If(test_v(0), [], then_region, else_region, [])),
    ],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n  let _ = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  if p_0 != 0 {\n    (rt.fn_sig_0[0])(rt)\n    _w2m_mem_data = rt.mem.data\n  } else {\n  }\n  return p_0\n}\n",
  )
}

///|
/// Phase 7-bulk: IR 契約は memory 0 固定。非ゼロ memidx を lower が黙って
/// memory 0 として扱わないこと（LowerError）。
test "lower: bulk memory rejects non-zero memory index" {
  let size = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.MemorySize(1, test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_true(lower_error(size).contains("memory.size memory index 1"))
  let grow = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryGrow(1, test_v(0), test_v(1)))],
    @ssa.Return([test_v(1)]),
  )
  assert_true(lower_error(grow).contains("memory.grow memory index 1"))
  let init = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryInit(0, 1, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_error(init).contains("memory.init memory index 1"))
  let copy = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryCopy(0, 1, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_error(copy).contains("memory.copy index dst=0 src=1"))
  let fill = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryFill(1, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_error(fill).contains("memory.fill memory index 1"))
  let data_drop = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.DataDrop(-1))],
    @ssa.Return([]),
  )
  assert_true(lower_error(data_drop).contains("data.drop data index -1"))
}

///|
/// Phase 7-bulk: memory.size/grow/bulk の codegen と DCE 規則。
test "lower: memory.size/grow/bulk codegen and DCE" {
  let size = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.MemorySize(0, test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  assert_eq(
    lower_printed(size),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = rt.mem.size()\n  return v_0\n}\n",
  )
  let size_unused = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(0, @ssa.MemorySize(0, test_v(0)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(size_unused),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
  let grow_unused = test_func(
    [@ssa.I32],
    [],
    [@ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryGrow(0, test_v(0), test_v(1)))],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(grow_unused),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n  let _ = rt.mem.grow(p_0)\n  return\n}\n",
  )
  let copy = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryCopy(0, 0, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_printed(copy).contains("rt.mem.copy(p_0, p_1, p_2)"))
  let fill = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryFill(0, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_printed(fill).contains("rt.mem.fill(p_0, p_1, p_2)"))
  let init = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [test_op(0, @ssa.MemoryInit(0, 0, test_v(0), test_v(1), test_v(2)))],
    @ssa.Return([]),
  )
  assert_true(lower_printed(init).contains("rt.memory_init(0, p_0, p_1, p_2)"))
  let drop = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.DataDrop(0))],
    @ssa.Return([]),
  )
  assert_true(lower_printed(drop).contains("rt.data_drop(0)"))
}

///|
/// Phase 7-bulk: if の then 領域内の memory.grow 直後にも `_w2m_mem_data`
/// 再読込が同じ制御構造内に出る。
test "lower: memory.grow inside if reloads memory data in place" {
  let then_region = phase3_region(
    None,
    [],
    [],
    [],
    0,
    0,
    [test_op(2, @ssa.MemoryGrow(0, test_v(0), test_v(2)))],
    @ssa.Yield([]),
  )
  let else_region = phase3_region(None, [], [], [], 0, 0, [], @ssa.Yield([]))
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.V128, @ssa.I32],
    [
      test_op(0, @ssa.Load(@ssa.V128Load, memarg(4, 0), test_v(0), test_v(1))),
      test_op(1, @ssa.If(test_v(0), [], then_region, else_region, [])),
    ],
    @ssa.Return([test_v(0)]),
  )
  let code = lower_printed(f)
  assert_true(
    code.contains("let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data"),
  )
  let grow_pos = code.find("rt.mem.grow(").unwrap()
  let reload_pos = code.find("    _w2m_mem_data = rt.mem.data\n").unwrap()
  assert_true(grow_pos < reload_pos)
}

// ---------------------------------------------------------------------------
// Phase 8: atomic 67 命令の lower（strict SSA）
// ---------------------------------------------------------------------------

///|
/// atomic shape の lower テスト用 memarg（自然アラインメント + offset）。
fn a8_lower_memarg(shape : @ssa.AtomicShape, offset : Int32) -> @ssa.MemArg {
  { align: shape.align_exp(), offset, }
}

///|
fn a8_lower_ty(ty : @ssa.SType) -> String {
  if ty == @ssa.I32 {
    "Int"
  } else {
    "Int64"
  }
}

///|
/// 全 7 形状の atomic load: 生成形は Legacy と同じ
/// `rt.mem.atomic_load_*(@rt.mem_addr(addr, offset))`。スカラー load なので
/// `_w2m_mem_data` 束縛は付けない。
test "lower phase8 atomic: all 7 loads golden" {
  for
    shape in [
      @ssa.AtomicI32,
      @ssa.AtomicI64,
      @ssa.AtomicI32_8U,
      @ssa.AtomicI32_16U,
      @ssa.AtomicI64_8U,
      @ssa.AtomicI64_16U,
      @ssa.AtomicI64_32U,
    ] {
    let ty = shape.result_type()
    let f = test_func(
      [@ssa.I32],
      [ty],
      [@ssa.I32, ty],
      [
        test_op(
          0,
          @ssa.AtomicLoad(
            shape,
            a8_lower_memarg(shape, 4),
            test_v(0),
            test_v(1),
          ),
        ),
      ],
      @ssa.Return([test_v(1)]),
    )
    assert_eq(
      lower_printed(f),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> " +
      a8_lower_ty(ty) +
      " {\n  let v_1 = rt.mem." +
      shape.load_method() +
      "(@rt.mem_addr(p_0, 4))\n  return v_1\n}\n",
    )
    // atomic-only 関数に v128 メモリ用の data 束縛を出さない。
    assert_true(!lower_printed(f).contains("_w2m_mem_data"))
  }
}

///|
/// 全 7 形状の atomic store: i64 sub-width store は `.to_int()`、それ以外は
/// そのまま渡す（Legacy `emit_atomic_store_opt` と同じ）。
test "lower phase8 atomic: all 7 stores golden" {
  for
    shape in [
      @ssa.AtomicI32,
      @ssa.AtomicI64,
      @ssa.AtomicI32_8U,
      @ssa.AtomicI32_16U,
      @ssa.AtomicI64_8U,
      @ssa.AtomicI64_16U,
      @ssa.AtomicI64_32U,
    ] {
    let ty = shape.result_type()
    let f = test_func(
      [@ssa.I32, ty],
      [],
      [@ssa.I32, ty],
      [
        test_op(
          0,
          @ssa.AtomicStore(
            shape,
            a8_lower_memarg(shape, 8),
            test_v(0),
            test_v(1),
          ),
        ),
      ],
      @ssa.Return([]),
    )
    let val = if shape.store_needs_to_int() { "p_1.to_int()" } else { "p_1" }
    assert_eq(
      lower_printed(f),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : " +
      a8_lower_ty(ty) +
      ") -> Unit {\n  rt.mem." +
      shape.store_method() +
      "(@rt.mem_addr(p_0, 8), " +
      val +
      ")\n  return\n}\n",
    )
  }
}

///|
/// 全 42 RMW（6 演算 × 7 形状）: i64 の 8/16 ビットのみ val を `.to_int()`、
/// 結果を `.to_int64()` する（i64.rmw32 は Int64 入出力のため変換なし）。
test "lower phase8 atomic: all 42 RMW golden" {
  let mut count = 0
  for
    op in [
      @ssa.RmwAdd,
      @ssa.RmwSub,
      @ssa.RmwAnd,
      @ssa.RmwOr,
      @ssa.RmwXor,
      @ssa.RmwXchg,
    ] {
    for
      shape in [
        @ssa.AtomicI32,
        @ssa.AtomicI64,
        @ssa.AtomicI32_8U,
        @ssa.AtomicI32_16U,
        @ssa.AtomicI64_8U,
        @ssa.AtomicI64_16U,
        @ssa.AtomicI64_32U,
      ] {
      count += 1
      let ty = shape.result_type()
      let f = test_func(
        [@ssa.I32, ty],
        [ty],
        [@ssa.I32, ty, ty],
        [
          test_op(
            0,
            @ssa.AtomicRmw(
              op,
              shape,
              a8_lower_memarg(shape, 6),
              test_v(0),
              test_v(1),
              test_v(2),
            ),
          ),
        ],
        @ssa.Return([test_v(2)]),
      )
      let val = if shape.is_i64_subword() { "p_1.to_int()" } else { "p_1" }
      let call = "rt.mem." +
        shape.rmw_method(op) +
        "(@rt.mem_addr(p_0, 6), " +
        val +
        ")"
      let expr = if shape.is_i64_subword() {
        call + ".to_int64()"
      } else {
        call
      }
      assert_eq(
        lower_printed(f),
        "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : " +
        a8_lower_ty(ty) +
        ") -> " +
        a8_lower_ty(ty) +
        " {\n  let v_2 = " +
        expr +
        "\n  return v_2\n}\n",
      )
    }
  }
  assert_eq(count, 42)
}

///|
/// 全 7 cmpxchg: i64 の 8/16 ビットは expected/replacement を `.to_int()`、
/// 結果を `.to_int64()`。i32/i64 フルワードと i64.rmw32 は変換なし。
test "lower phase8 atomic: all 7 cmpxchg golden" {
  for
    shape in [
      @ssa.AtomicI32,
      @ssa.AtomicI64,
      @ssa.AtomicI32_8U,
      @ssa.AtomicI32_16U,
      @ssa.AtomicI64_8U,
      @ssa.AtomicI64_16U,
      @ssa.AtomicI64_32U,
    ] {
    let ty = shape.result_type()
    let f = test_func(
      [@ssa.I32, ty, ty],
      [ty],
      [@ssa.I32, ty, ty, ty],
      [
        test_op(
          0,
          @ssa.AtomicCmpxchg(
            shape,
            a8_lower_memarg(shape, 10),
            test_v(0),
            test_v(1),
            test_v(2),
            test_v(3),
          ),
        ),
      ],
      @ssa.Return([test_v(3)]),
    )
    let exp = if shape.is_i64_subword() { "p_1.to_int()" } else { "p_1" }
    let rep = if shape.is_i64_subword() { "p_2.to_int()" } else { "p_2" }
    let call = "rt.mem." +
      shape.cmpxchg_method() +
      "(@rt.mem_addr(p_0, 10), " +
      exp +
      ", " +
      rep +
      ")"
    let expr = if shape.is_i64_subword() { call + ".to_int64()" } else { call }
    assert_eq(
      lower_printed(f),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : " +
      a8_lower_ty(ty) +
      ", p_2 : " +
      a8_lower_ty(ty) +
      ") -> " +
      a8_lower_ty(ty) +
      " {\n  let v_3 = " +
      expr +
      "\n  return v_3\n}\n",
    )
  }
}

///|
/// wait32 / wait64 / notify / fence の golden。fence はスタック効果なしで
/// 常に `rt.mem.atomic_fence()` を文として出す。
test "lower phase8 atomic: wait/notify/fence golden" {
  for kind in [@ssa.Wait32, @ssa.Wait64] {
    let exp_ty = kind.expected_type()
    let f = test_func(
      [@ssa.I32, exp_ty, @ssa.I64],
      [@ssa.I32],
      [@ssa.I32, exp_ty, @ssa.I64, @ssa.I32],
      [
        test_op(
          0,
          @ssa.AtomicWait(
            kind,
            { align: kind.align_exp(), offset: 0, },
            test_v(0),
            test_v(1),
            test_v(2),
            test_v(3),
          ),
        ),
      ],
      @ssa.Return([test_v(3)]),
    )
    assert_eq(
      lower_printed(f),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : " +
      a8_lower_ty(exp_ty) +
      ", p_2 : Int64) -> Int {\n  let v_3 = rt.mem." +
      kind.runtime_method() +
      "(@rt.mem_addr(p_0, 0), p_1, p_2)\n  return v_3\n}\n",
    )
  }
  let notify = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicNotify(
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_eq(
    lower_printed(notify),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = rt.mem.atomic_notify(@rt.mem_addr(p_0, 0), p_1)\n  return v_2\n}\n",
  )
  let fence = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.AtomicFence)],
    @ssa.Return([]),
  )
  assert_eq(
    lower_printed(fence),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  rt.mem.atomic_fence()\n  return\n}\n",
  )
}

///|
/// memarg offset は既存 load/store と同じく u32 ビット保持の Int32 を
/// 符号付き十進で `@rt.mem_addr(addr, offset)` に渡す（-1 は 0xFFFFFFFF）。
test "lower phase8 atomic: memarg offset uses mem_addr like existing load/store" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicLoad(
          @ssa.AtomicI32,
          { align: 2, offset: -1, },
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_eq(
    lower_printed(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = rt.mem.atomic_load_i32(@rt.mem_addr(p_0, -1))\n  return v_1\n}\n",
  )
}

///|
/// 未使用の atomic load/rmw/cmpxchg/wait/notify は `let _ =` で残し、
/// fence は式文で残す（DCE 不可・sync 効果保持）。順序も ops 配列順のまま。
test "lower phase8 atomic: unused results are kept for effects and order" {
  let f = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
      @ssa.I64,
      @ssa.I32,
      @ssa.I32,
      @ssa.I32,
    ],
    [
      test_op(0, @ssa.Const(@ssa.I32(5), test_v(1))),
      test_op(
        1,
        @ssa.AtomicLoad(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(2),
        ),
      ),
      test_op(
        2,
        @ssa.AtomicRmw(
          @ssa.RmwAdd,
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(3),
        ),
      ),
      test_op(
        3,
        @ssa.AtomicCmpxchg(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(1),
          test_v(4),
        ),
      ),
      test_op(4, @ssa.Const(@ssa.I64(100L), test_v(5))),
      test_op(
        5,
        @ssa.AtomicWait(
          @ssa.Wait32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(5),
          test_v(6),
        ),
      ),
      test_op(
        6,
        @ssa.AtomicNotify(
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(7),
        ),
      ),
      test_op(7, @ssa.AtomicFence),
      test_op(8, @ssa.Const(@ssa.I32(7), test_v(8))),
    ],
    @ssa.Return([test_v(8)]),
  )
  let code = lower_printed(f)
  assert_eq(
    code,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 5\n" +
    "  let _ = rt.mem.atomic_load_i32(@rt.mem_addr(p_0, 0))\n" +
    "  let _ = rt.mem.atomic_rmw_add_i32(@rt.mem_addr(p_0, 0), v_1)\n" +
    "  let _ = rt.mem.atomic_rmw_cmpxchg_i32(@rt.mem_addr(p_0, 0), v_1, v_1)\n" +
    "  let v_5 = 100L\n" +
    "  let _ = rt.mem.atomic_wait32(@rt.mem_addr(p_0, 0), v_1, v_5)\n" +
    "  let _ = rt.mem.atomic_notify(@rt.mem_addr(p_0, 0), v_1)\n" +
    "  rt.mem.atomic_fence()\n" +
    "  let v_8 = 7\n" +
    "  return v_8\n}\n",
  )
  assert_true(!code.contains("_w2m_mem_data"))
}

///|
/// 型・align の不正な atomic IR は LowerError（黙って別命令へ落とさない）。
test "lower phase8 atomic: rejects type and alignment errors" {
  // address が i64。
  let bad_addr = test_func(
    [@ssa.I64],
    [@ssa.I32],
    [@ssa.I64, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicLoad(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_addr).contains(
      "i32.atomic.load address v_0 has type i64, expected i32 (in f_0)",
    ),
  )
  // 出力型が i64。
  let bad_out = test_func(
    [@ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.AtomicLoad(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bad_out).contains(
      "i32.atomic.load output v_2 has type i64, expected i32 (in f_0)",
    ),
  )
  // store の値型が i64。
  let bad_store = test_func(
    [@ssa.I32, @ssa.I64],
    [],
    [@ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.AtomicStore(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([]),
  )
  assert_true(
    lower_error(bad_store).contains(
      "i32.atomic.store value v_1 has type i64, expected i32 (in f_0)",
    ),
  )
  // rmw の値型が i32（i64 shape）。
  let bad_rmw = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I64],
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [
      test_op(
        0,
        @ssa.AtomicRmw(
          @ssa.RmwSub,
          @ssa.AtomicI64,
          { align: 3, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bad_rmw).contains(
      "i64.atomic.rmw.sub value v_1 has type i32, expected i64 (in f_0)",
    ),
  )
  // cmpxchg の replacement 型。
  let bad_cmpxchg = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicCmpxchg(
          @ssa.AtomicI32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
          test_v(3),
        ),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_true(
    lower_error(bad_cmpxchg).contains(
      "i32.atomic.rmw.cmpxchg replacement v_2 has type i64, expected i32 (in f_0)",
    ),
  )
  // wait64 の expected 型（i32 を渡す）。
  let bad_wait = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I64, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicWait(
          @ssa.Wait64,
          { align: 3, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
          test_v(3),
        ),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_true(
    lower_error(bad_wait).contains(
      "memory.atomic.wait64 expected v_1 has type i32, expected i64 (in f_0)",
    ),
  )
  // wait の timeout 型（i32）。
  let bad_timeout = test_func(
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicWait(
          @ssa.Wait32,
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
          test_v(3),
        ),
      ),
    ],
    @ssa.Return([test_v(3)]),
  )
  assert_true(
    lower_error(bad_timeout).contains(
      "memory.atomic.wait32 timeout v_2 has type i32, expected i64 (in f_0)",
    ),
  )
  // notify の count 型。
  let bad_notify = test_func(
    [@ssa.I32, @ssa.I64],
    [@ssa.I32],
    [@ssa.I32, @ssa.I64, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicNotify(
          { align: 2, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bad_notify).contains(
      "memory.atomic.notify count v_1 has type i64, expected i32 (in f_0)",
    ),
  )
  // align 不一致（load / notify / wait）。
  let bad_align = test_func(
    [@ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicLoad(
          @ssa.AtomicI32,
          { align: 1, offset: 0, },
          test_v(0),
          test_v(1),
        ),
      ),
    ],
    @ssa.Return([test_v(1)]),
  )
  assert_true(
    lower_error(bad_align).contains(
      "i32.atomic.load alignment 1 must equal natural alignment 2 (in f_0)",
    ),
  )
  let bad_notify_align = test_func(
    [@ssa.I32, @ssa.I32],
    [@ssa.I32],
    [@ssa.I32, @ssa.I32, @ssa.I32],
    [
      test_op(
        0,
        @ssa.AtomicNotify(
          { align: 3, offset: 0, },
          test_v(0),
          test_v(1),
          test_v(2),
        ),
      ),
    ],
    @ssa.Return([test_v(2)]),
  )
  assert_true(
    lower_error(bad_notify_align).contains(
      "memory.atomic.notify alignment 3 must equal natural alignment 2 (in f_0)",
    ),
  )
}
