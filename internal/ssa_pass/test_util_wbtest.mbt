///|
/// `internal/ssa_pass` whitebox テストの共通ビルダ。
/// 手組み SSI はすべてこのファイルのヘルパで作り、型・pos・values を明示する。

///|
fn t_v(index : Int32) -> @ssa.ValueId {
  { index, }
}

///|
fn t_l(index : Int32) -> @ssa.LabelId {
  { index, }
}

///|
fn t_op(pos : Int32, kind : @ssa.OpKind) -> @ssa.Op {
  { pos, kind, }
}

///|
fn t_region(
  label : @ssa.LabelId?,
  params : Array[@ssa.SType],
  param_values : Array[@ssa.ValueId],
  results : Array[@ssa.SType],
  value_param_count : Int32,
  value_result_count : Int32,
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Region {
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
/// 関数本体領域（params = []、results = Func.results、param_values = []）。
fn t_body(
  results : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Region {
  t_region(None, [], [], results, 0, results.length(), ops, term)
}

///|
fn t_func(
  params : Array[@ssa.SType],
  results : Array[@ssa.SType],
  values : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Func {
  {
    params,
    results,
    locals: [],
    mutable_locals: [],
    local_inits: [],
    values,
    body: t_body(results, ops, term),
  }
}

///|
/// 可変 local・局所 state を持つ手組み IR 用（body の結果は Func.results）。
fn t_func_mut(
  params : Array[@ssa.SType],
  results : Array[@ssa.SType],
  locals : Array[@ssa.SType],
  mutable_locals : Array[Int32],
  local_inits : Array[(Int32, @ssa.ValueId)],
  values : Array[@ssa.SType],
  ops : Array[@ssa.Op],
  term : @ssa.Terminator,
) -> @ssa.Func {
  {
    params,
    results,
    locals,
    mutable_locals,
    local_inits,
    values,
    body: t_body(results, ops, term),
  }
}

///|
fn t_dump(f : @ssa.Func) -> String {
  @ssa.dump(f)
}

///|
/// Verifier 違反のコード名を決定的な文字列にする（テストの期待値用）。
fn t_error_codes(f : @ssa.Func) -> String {
  let sb = StringBuilder()
  let mut first = true
  for e in @ssa.verify(f) {
    if !first {
      sb.write_string(",")
    }
    first = false
    sb.write_string("\{e}")
  }
  sb.to_string()
}

///|
fn t_applied(result : SimplifyResult, key : String) -> Int32 {
  for pair in result.applied {
    if pair.0 == key {
      return pair.1
    }
  }
  -1
}

///|
fn t_rejected(result : SimplifyResult, key : String) -> Int32 {
  for pair in result.rejected {
    if pair.0 == key {
      return pair.1
    }
  }
  0
}

///|
fn t_rejected_total(result : SimplifyResult) -> Int32 {
  let mut total : Int32 = 0
  for pair in result.rejected {
    total = total + pair.1
  }
  total
}

///|
fn t_applied_total(result : SimplifyResult) -> Int32 {
  let mut total : Int32 = 0
  for pair in result.applied {
    total = total + pair.1
  }
  total
}

///|
/// 適用回数 5 要素（r01..r05）のキー順を固定する。
fn t_applied_keys(result : SimplifyResult) -> String {
  let sb = StringBuilder()
  for i, pair in result.applied {
    if i > 0 {
      sb.write_string(",")
    }
    sb.write_string(pair.0)
  }
  sb.to_string()
}

///|
/// 規則 1 個だけを有効にした PassConfig。
fn t_only(rule : String) -> PassConfig {
  // whitebox テストでは各パス後の Verifier を維持する（既定 false の経路は
  // 通常ビルド用で、集約検証との同値性は専用テストで確認する）。
  let mut cfg = PassConfig::default()
  cfg = { ..cfg, verify_each_pass: true, }
  match rule {
    "r01" => cfg = { ..cfg, enable_r01: true, }
    "r02" => cfg = { ..cfg, enable_r02: true, }
    "r03" => cfg = { ..cfg, enable_r03: true, }
    "r04" => cfg = { ..cfg, enable_r04: true, }
    "r05" => cfg = { ..cfg, enable_r05: true, }
    "constprop" => cfg = { ..cfg, enable_constprop: true, }
    "cse" => cfg = { ..cfg, enable_cse: true, }
    "dce" => cfg = { ..cfg, enable_dce: true, }
    "range" => cfg = { ..cfg, enable_range: true, }
    "load-fwd" => cfg = { ..cfg, enable_load_fwd: true, }
    "store-elim" => cfg = { ..cfg, enable_store_elim: true, }
    "licm" => cfg = { ..cfg, enable_licm: true, }
    "addr" => cfg = { ..cfg, enable_addr: true, }
    "bce" => cfg = { ..cfg, enable_bce: true, }
    "expr" => cfg = { ..cfg, enable_expr: true, }
    "demand-i64" => cfg = { ..cfg, enable_demand_i64: true, }
    "sroa" => cfg = { ..cfg, enable_sroa: true, }
    _ => abort("unknown rule \{rule}")
  }
  cfg
}

///|
/// 値の型列（テストで型保存を比較する）。
fn t_value_types(f : @ssa.Func) -> Array[@ssa.SType] {
  f.values.copy()
}

///|
/// 領域 ops の pos 列（再採番されていないことの検査用）。
fn t_positions(f : @ssa.Func) -> Array[Int32] {
  let out : Array[Int32] = []
  for op in f.body.ops {
    out.push(op.pos)
  }
  out
}
