///|
/// SSI → Moon AST lower の whitebox テスト。
/// Phase 1 の対応形状（add/mul/const/identity/unit/unreachable）、決定性、
/// 生成フォーマット golden、LowerError の形状検査を固定する。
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
test "lower: rejects Float/Double/ref/v128 typed values" {
  let f32_param = test_func(
    [@ssa.F32],
    [@ssa.F32],
    [@ssa.F32],
    [],
    @ssa.Return([test_v(0)]),
  )
  let msg32 = lower_error(f32_param)
  assert_true(msg32.contains("f32 typed param 0"))
  assert_true(msg32.contains("f_0"))
  let f64_result = test_func([], [@ssa.F64], [@ssa.F64], [], @ssa.Return([]))
  let msg64 = lower_error(f64_result)
  assert_true(msg64.contains("f64 typed result"))
  let ref_param = test_func(
    [@ssa.FuncRef],
    [],
    [@ssa.FuncRef],
    [],
    @ssa.Unreachable,
  )
  let ref_msg = lower_error(ref_param)
  assert_true(ref_msg.contains("funcref typed param 0"))
  let v128_param = test_func([@ssa.V128], [], [@ssa.V128], [], @ssa.Unreachable)
  assert_true(lower_error(v128_param).contains("v128 typed param 0"))
  let externref_result = test_func(
    [],
    [@ssa.ExternRef],
    [@ssa.ExternRef],
    [],
    @ssa.Return([]),
  )
  assert_true(lower_error(externref_result).contains("externref typed result"))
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
test "lower: rejects multi-value results" {
  let f = test_func(
    [],
    [@ssa.I32, @ssa.I64],
    [@ssa.I32, @ssa.I64],
    [],
    @ssa.Return([test_v(0), test_v(1)]),
  )
  let msg = lower_error(f)
  assert_true(msg.contains("multi-value results [i32, i64]"))
  assert_true(msg.contains("f_0"))
}

///|
test "lower: rejects f32/f64 constants with type and value" {
  // 注: f32/f64 のパラメータ・結果は lower_type が先に拒否するため、
  // 定数 lower 自体の拒否メッセージは i32 署名の手組み IR で検査する。
  let f32_const = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.F32Bits(1065353216), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  let msg32 = lower_error(f32_const)
  assert_true(msg32.contains("f32 constants"))
  assert_true(msg32.contains("F32Bits(1065353216)"))
  let f64_const = test_func(
    [],
    [@ssa.I32],
    [@ssa.I32],
    [test_op(0, @ssa.Const(@ssa.F64Bits(0L), test_v(0)))],
    @ssa.Return([test_v(0)]),
  )
  let msg64 = lower_error(f64_const)
  assert_true(msg64.contains("f64 constants"))
  assert_true(msg64.contains("F64Bits(0)"))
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
test "lower: rejects br/br_table terminators with shapes" {
  let br_f = test_func([], [], [], [], @ssa.Br({ index: 0, }, []))
  let br_msg = lower_error(br_f)
  assert_true(br_msg.contains("br terminator"))
  assert_true(br_msg.contains("L0"))
  let br_table_f = test_func(
    [],
    [],
    [@ssa.I32],
    [],
    @ssa.BrTable(test_v(0), [@ssa.Label({ index: 0, })], []),
  )
  let br_table_msg = lower_error(br_table_f)
  assert_true(br_table_msg.contains("br_table terminator"))
  assert_true(br_table_msg.contains("v_0"))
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
  assert_true(msg.contains("return arity 0"))
  assert_true(msg.contains("results=[i32]"))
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
/// テスト補助: 空の領域（構造 op の LowerError 検査用）。
fn test_empty_region(results : Array[@ssa.SType]) -> @ssa.Region {
  {
    label: Some({ index: 0, }),
    params: empty_types(),
    param_values: empty_values(),
    results,
    value_param_count: 0,
    value_result_count: results.length(),
    ops: [],
    term: @ssa.Yield([]),
  }
}

///|
test "lower: rejects phase 2b structural ops with the op name" {
  // Drop は Phase 2a で lower するため、Block/Loop/If/BrIf が LowerError の対象。
  let block = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.Block([], test_empty_region(empty_types()), []))],
    @ssa.Unreachable,
  )
  let block_msg = lower_error(block)
  assert_true(block_msg.contains("phase 2b does not lower structural ops"))
  assert_true(block_msg.contains("OpKind::Block"))
  let loop_f = test_func(
    [],
    [],
    [],
    [test_op(0, @ssa.Loop([], test_empty_region(empty_types()), []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(loop_f).contains("OpKind::Loop"))
  let if_f = test_func(
    [],
    [],
    [@ssa.I32],
    [
      test_op(
        0,
        @ssa.If(
          test_v(0),
          [],
          test_empty_region(empty_types()),
          test_empty_region(empty_types()),
          [],
        ),
      ),
    ],
    @ssa.Unreachable,
  )
  assert_true(lower_error(if_f).contains("OpKind::If"))
  let br_if = test_func(
    [],
    [],
    [@ssa.I32],
    [test_op(1, @ssa.BrIf(test_v(0), @ssa.Label({ index: 0, }), []))],
    @ssa.Unreachable,
  )
  assert_true(lower_error(br_if).contains("OpKind::BrIf"))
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
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = @rt.i32_div_s(p_0, p_1)\n  let v_3 = 7\n  return v_3\n}\n",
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
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 8\n  let v_1 = 2\n  let v_2 = @rt.i32_div_s(v_0, v_1)\n  let v_3 = 11\n  return v_3\n}\n",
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

///|
test "lower: non-zero synthetic local init is rejected" {
  // Verifier を通さず lower を直接呼んでも、非ゼロ init は拒否する（二重防御）。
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
