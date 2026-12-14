///|
/// Builder の構築エラー（fixtures.md §1.3 の E_SSA_BUILD_* / E_SSA_BUILD_TERM_MISSING）。
/// 内部エラーを握り潰さず、Root が TranspileError として表面化できるようにする。
#derive(Eq, Debug)
pub(all) enum BuildErrorKind {
  StackUnderflow // E_SSA_BUILD_STACK_UNDERFLOW
  TypeMismatch // E_SSA_BUILD_TYPE_MISMATCH
  BadBranch // E_SSA_BUILD_BAD_BRANCH（Phase 2 の分岐 Builder 用）
  BadLocal // E_SSA_BUILD_BAD_LOCAL
  ReturnArity // E_SSA_BUILD_RET_ARITY
  AfterTerminator // E_SSA_BUILD_AFTER_TERMINATOR
  MissingTerminator // E_SSA_BUILD_TERM_MISSING
}

///|
pub(all) suberror BuildError {
  BuildError(BuildErrorKind, String)
}

///|
pub fn BuildErrorKind::name(self : BuildErrorKind) -> String {
  match self {
    StackUnderflow => "E_SSA_BUILD_STACK_UNDERFLOW"
    TypeMismatch => "E_SSA_BUILD_TYPE_MISMATCH"
    BadBranch => "E_SSA_BUILD_BAD_BRANCH"
    BadLocal => "E_SSA_BUILD_BAD_LOCAL"
    ReturnArity => "E_SSA_BUILD_RET_ARITY"
    AfterTerminator => "E_SSA_BUILD_AFTER_TERMINATOR"
    MissingTerminator => "E_SSA_BUILD_TERM_MISSING"
  }
}

///|
fn build_err(kind : BuildErrorKind, msg : String) -> BuildError {
  BuildError(kind, kind.name() + ": " + msg)
}

///|
/// Phase 1 の単純 Builder: 単一領域（関数本体）・状態運搬なし。
/// 構造（Block/Loop/If）の構築 API は Phase 2/3（design §15-1）。
///
/// `pos` は命令列の通し位置に相当する。Phase 1 の Root は `Nop` を Builder に
/// 通知しないため、`Nop` を含む関数では命令位置がずれ得る（平坦 Phase 1 の
/// IR では pos は dump に出ず、効果演算も無いため観測差はない）。
pub(all) struct Builder {
  params : Array[SType]
  results : Array[SType]
  locals : Array[SType]
  values : Array[SType]
  mut stack : Array[ValueId]
  mut ops : Array[Op]
  mut term : Terminator?
  mut next_pos : Int32
}

///|
pub fn Builder::new(
  params : Array[SType],
  results : Array[SType],
  locals : Array[SType],
) -> Builder {
  let values : Array[SType] = []
  for p in params {
    values.push(p)
  }
  {
    params,
    results,
    locals,
    values,
    stack: [],
    ops: [],
    term: None,
    next_pos: 0,
  }
}

///|
fn Builder::fresh(self : Builder, ty : SType) -> ValueId {
  let id : ValueId = { index: self.values.length(), }
  self.values.push(ty)
  id
}

///|
/// 次の命令位置を払い出す。演算を生成しない命令（local.get 等）も位置を消費する。
fn Builder::advance(self : Builder) -> Int32 {
  let pos = self.next_pos
  self.next_pos += 1
  pos
}

///|
fn Builder::push_op(self : Builder, pos : Int32, kind : OpKind) -> Unit {
  self.ops.push({ pos, kind, })
}

///|
fn Builder::check_open(self : Builder) -> Unit raise BuildError {
  if self.term is Some(_) {
    raise build_err(AfterTerminator, "instruction after terminator")
  }
}

///|
fn Builder::pop_typed(
  self : Builder,
  expected : SType,
) -> ValueId raise BuildError {
  match self.stack.pop() {
    Some(id) =>
      if self.values[id.index] != expected {
        raise build_err(TypeMismatch, "operand type mismatch")
      } else {
        id
      }
    None => raise build_err(StackUnderflow, "operand stack underflow")
  }
}

///|
pub fn Builder::const_i32(self : Builder, v : Int32) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(I32)
  self.push_op(self.advance(), Const(I32(v), out))
  self.stack.push(out)
}

///|
pub fn Builder::const_i64(self : Builder, v : Int64) -> Unit raise BuildError {
  self.check_open()
  let out = self.fresh(I64)
  self.push_op(self.advance(), Const(I64(v), out))
  self.stack.push(out)
}

///|
/// パラメータの `local.get` は関数引数の ValueId をそのまま使う（演算を生成しない）。
/// Phase 1 は不変パラメータのみ。非パラメータ・範囲外は E_SSA_BUILD_BAD_LOCAL。
pub fn Builder::local_get(self : Builder, idx : Int32) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  let num_params = self.params.length()
  let num_locals = num_params + self.locals.length()
  if idx < 0 || idx >= num_locals {
    raise build_err(
      BadLocal,
      "local.get index \{idx} out of range (locals = \{num_locals})",
    )
  }
  if idx >= num_params {
    raise build_err(
      BadLocal,
      "local.get of a non-parameter local is not supported in phase 1 (index \{idx})",
    )
  }
  self.stack.push({ index: idx, })
}

///|
pub fn Builder::bin(self : Builder, op : BinOp) -> Unit raise BuildError {
  self.check_open()
  let (lhs_ty, rhs_ty, out_ty) = match op {
    I32Add => (SType::I32, SType::I32, SType::I32)
    I32Mul => (SType::I32, SType::I32, SType::I32)
  }
  let rhs = self.pop_typed(rhs_ty)
  let lhs = self.pop_typed(lhs_ty)
  let out = self.fresh(out_ty)
  self.push_op(self.advance(), Bin(op, lhs, rhs, out))
  self.stack.push(out)
}

///|
/// 領域出口の結果値をスタック上から取り、残余は捨てる（Wasm の分岐規則どおり）。
fn Builder::pop_results(self : Builder) -> Array[ValueId] raise BuildError {
  let n = self.results.length()
  if self.stack.length() < n {
    raise build_err(
      ReturnArity,
      "operand stack underflow: expected \{n} result value(s), found \{self.stack.length()}",
    )
  }
  let popped : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let expected = self.results[n - 1 - i]
    popped.push(self.pop_typed(expected))
  }
  let args : Array[ValueId] = Array(capacity=n)
  for i = n - 1; i >= 0; i = i - 1 {
    args.push(popped[i])
  }
  args
}

///|
/// return: 結果値をスタック上から取り、残余は捨てる（Wasm の分岐規則どおり）。
/// スタックが結果数に満たない場合は E_SSA_BUILD_RET_ARITY。
pub fn Builder::return_(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Return(self.pop_results()))
}

///|
/// 関数本体の fallthrough（Wasm `end`）。通常出口は `Terminator::Yield`
/// （design §4.1/§7.4）。スタック不足・型不一致は return_ と同じ規則。
pub fn Builder::fallthrough(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Yield(self.pop_results()))
}

///|
pub fn Builder::unreachable_(self : Builder) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  self.term = Some(Unreachable)
}

///|
pub fn Builder::is_terminated(self : Builder) -> Bool {
  self.term is Some(_)
}

///|
/// 単一領域（関数本体）の Func を確定する。
/// 本体領域は params=[] / results=Func.results（状態を含めない。design 改訂 P1-03）。
pub fn Builder::finish(self : Builder) -> Func raise BuildError {
  match self.term {
    Some(term) =>
      {
        params: self.params,
        results: self.results,
        locals: self.locals,
        mutable_locals: [],
        values: self.values,
        body: {
          label: None,
          params: [],
          param_values: [],
          results: self.results,
          value_param_count: 0,
          value_result_count: self.results.length(),
          ops: self.ops,
          term,
        },
      }
    None => raise build_err(MissingTerminator, "missing terminator")
  }
}

///|
pub impl Show for BuildError with fn output(self, logger) {
  match self {
    BuildError(_, msg) => logger.write_string(msg)
  }
}
