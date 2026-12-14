///|
/// internal/ssa の wbtest 共通ヘルパ。手組み IR（fixtures.md §1.2）を
/// pub 型から直接構築する。
fn t_v(i : Int32) -> ValueId {
  { index: i, }
}

///|
fn t_l(i : Int32) -> LabelId {
  { index: i, }
}

///|
fn t_op(pos : Int32, kind : OpKind) -> Op {
  { pos, kind, }
}

///|
fn t_region(
  label : LabelId?,
  params : Array[SType],
  param_values : Array[ValueId],
  results : Array[SType],
  value_param_count : Int32,
  value_result_count : Int32,
  ops : Array[Op],
  term : Terminator,
) -> Region {
  {
    label,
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
/// 関数本体領域（params=[] / results=Func.results / param_values=[]）。
fn t_body(results : Array[SType], ops : Array[Op], term : Terminator) -> Region {
  t_region(None, [], [], results, 0, results.length(), ops, term)
}

///|
fn t_func(
  params : Array[SType],
  results : Array[SType],
  values : Array[SType],
  body : Region,
) -> Func {
  {
    params,
    results,
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values,
    body,
  }
}

///|
fn t_func_mut(
  params : Array[SType],
  results : Array[SType],
  mutable_locals : Array[Int32],
  values : Array[SType],
  body : Region,
) -> Func {
  {
    params,
    results,
    locals: [],
    mutable_locals,
    local_inits: [],
    values,
    body,
  }
}

///|
/// 宣言ローカル・状態初期化を持つ Func（Phase 2a の手組み IR 用）。
fn t_func_full(
  params : Array[SType],
  results : Array[SType],
  locals : Array[SType],
  mutable_locals : Array[Int32],
  local_inits : Array[(Int32, ValueId)],
  values : Array[SType],
  body : Region,
) -> Func {
  { params, results, locals, mutable_locals, local_inits, values, body, }
}

///|
fn t_init(idx : Int32, v : ValueId) -> (Int32, ValueId) {
  (idx, v)
}

///|
fn show_errors(errors : Array[VerifyError]) -> String {
  let sb = StringBuilder()
  for e in errors {
    sb.write_string("  \{e}\n")
  }
  sb.to_string()
}

///|
fn expect_verify_ok(f : Func, label : String) -> Unit {
  let errors = verify(f)
  if errors.length() > 0 {
    abort(
      "fixture \{label}: expected no verifier error, actual:\n" +
      show_errors(errors),
    )
  }
}

///|
/// 最初の違反コードが期待どおりであること（位置情報の安定性の検査用）。
fn expect_verify_first_code(
  f : Func,
  expected : VerifyErrorCode,
  label : String,
) -> Unit {
  let errors = verify(f)
  if errors.length() == 0 {
    abort("fixture \{label}: expected \{expected.name()}, but no error")
  }
  if errors[0].code != expected {
    abort(
      "fixture \{label}: expected first code \{expected.name()}, actual:\n" +
      show_errors(errors),
    )
  }
}

///|
fn expect_build_error(
  expected : BuildErrorKind,
  label : String,
  action : () -> Unit raise BuildError,
) -> Unit {
  try {
    action()
    abort("builder \{label}: expected BuildError \{expected.name()}")
  } catch {
    BuildError(kind, msg) => {
      if kind != expected {
        abort(
          "builder \{label}: expected \{expected.name()}, actual \{kind.name()} (\{msg})",
        )
      }
      if !msg.contains(expected.name()) {
        abort("builder \{label}: message does not contain code name: \{msg}")
      }
    }
  }
}
