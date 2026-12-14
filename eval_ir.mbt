///|
priv struct ValueId {
  index : Int32
  ty : ValType
}

///|
fn ValueId::name(self : ValueId) -> String {
  "value_" + self.index.to_string()
}

///|
// Emit is opaque: no code motion through a statement or region boundary.
priv enum EvalStmt {
  Bind(ValueId, String)
  Snapshot(ValueId, RuntimeRead)
  Choose(ValueId, EvalOperand, EvalOperand, EvalCondition)
  ParallelCopy(Int32, Int32, Array[ValType])
  Emit(String)
  Region(Array[EvalStmt])
}

///|
fn FuncEmitter::bind_value(
  self : FuncEmitter,
  ty : ValType,
  expr : String,
) -> ValueId {
  let id : ValueId = { index: self.label_counter, ty, }
  self.label_counter += 1
  self.region.push(Bind(id, expr))
  id
}

///|
fn render_region(out : StringBuilder, region : Array[EvalStmt]) -> Unit {
  for stmt in region {
    match stmt {
      ParallelCopy(src, dst, types) => {
        // Capture the entire tuple before writing any overlapping destination.
        for i, ty in types {
          out.write_string(
            "let _br_\{i} = " + physical_slot(src + i, ty) + "\n",
          )
        }
        for i, ty in types {
          out.write_string(physical_slot(dst + i, ty) + " = _br_\{i}\n")
        }
      }
      Region(body) => render_region(out, body)
      Emit(line) => {
        out.write_string(line)
        out.write_char('\n')
      }
      Choose(id, lhs, rhs, cond) => {
        let condition = match cond {
          Predicate(code) => code
          Nonzero(v) => v.code() + " != 0"
        }
        out.write_string(
          "let " +
          id.name() +
          " = if " +
          condition +
          " { " +
          lhs.code() +
          " } else { " +
          rhs.code() +
          " }\n",
        )
      }
      Snapshot(id, read) => {
        let expr = match read {
          Global(index) => "rt.g_\{index}"
          Load(load_method, addr) => "rt.mem.\{load_method}(\{addr})"
          Table(index, addr) => "rt.table_get(\{index}, \{addr})"
          TableLength(index) => "rt.table_size(\{index})"
          Pages => "rt.mem.size()"
        }
        out.write_string("let " + id.name() + " = " + expr + "\n")
      }
      Bind(id, expr) => {
        out.write_string("let " + id.name() + " = " + expr)
        out.write_char('\n')
      }
    }
  }
}

///|
fn physical_slot(depth : Int32, ty : ValType) -> String {
  let prefix = match ty {
    I32 | FuncRef | ExternRef | V128 => "s_i32_"
    I64 => "s_i64_"
    F32 => "s_f32_"
    F64 => "s_f64_"
  }
  prefix + depth.to_string()
}

///|
priv enum EvalOperand {
  Atom(String)
  Bound(ValueId)
}

///|
priv enum EvalCondition {
  Predicate(String)
  Nonzero(EvalOperand)
}

///|
fn EvalOperand::code(self : EvalOperand) -> String {
  match self {
    Atom(text) => text
    Bound(id) => id.name()
  }
}

///|
// Never put a non-atomic computation inside a lazy MoonBit branch.
fn FuncEmitter::select_operand(
  self : FuncEmitter,
  ty : ValType,
  text : String,
  meta : StackMeta,
) -> EvalOperand {
  if !meta.may_trap && is_trivially_pure_atom(text) {
    return Atom(text)
  }
  let id = self.bind_value(ty, text)
  self.commit_pending_check(meta.pending_check)
  Bound(id)
}

///|
priv enum RuntimeRead {
  Global(Int32)
  Load(String, String)
  Table(Int32, String)
  TableLength(Int32)
  Pages
}

///|
// Bounds-check elimination does not make a memory read referentially transparent.
fn FuncEmitter::snapshot_read(
  self : FuncEmitter,
  ty : ValType,
  read : RuntimeRead,
  fact : ValFact,
) -> Unit {
  let id : ValueId = { index: self.label_counter, ty, }
  self.label_counter += 1
  self.region.push(Snapshot(id, read))
  self.push_ref(id.ty, Some(Reference(id)), { ..StackMeta::top(), fact, })
}

///|
fn FuncEmitter::read_local(
  self : FuncEmitter,
  idx : Int32,
  ty : ValType,
) -> PureExpr {
  let name = "l_\{idx}"
  if self.mutated_locals.contains(idx) {
    Reference(self.bind_value(ty, name))
  } else {
    Parameter(idx)
  }
}

///|
priv enum CountOp {
  Leading
  Trailing
  Population
}

///|
priv enum PureExpr {
  Complement(ExprId)
  Count64(CountOp, ExprId)
  Reference(ValueId)
  Parameter(Int32)
  Slot(Int32)
  Inline(String)
}

///|
priv struct ExprId {
  index : Int32
  ty : ValType
}

///|
fn FuncEmitter::record_expr(
  self : FuncEmitter,
  ty : ValType,
  text : PureExpr,
) -> ExprId {
  let index = self.expressions.length()
  self.expressions.push(text)
  { index, ty, }
}

///|
fn FuncEmitter::expr_text(
  self : FuncEmitter,
  id : ExprId,
  expected : ValType,
) -> String {
  guard id.ty == expected else {
    abort("internal error: expression type mismatch")
  }
  match self.expressions[id.index] {
    Reference(value) => value.name()
    Parameter(idx) => "l_\{idx}"
    Slot(depth) => physical_slot(depth, expected)
    Complement(source) => {
      let arg = self.expr_text(source, expected)
      "(\{arg}).lnot()"
    }
    Count64(op, source) => {
      let arg = self.expr_text(source, I64)
      match op {
        Leading => "(\{arg}).clz()"
        Trailing => "(\{arg}).ctz()"
        Population => "(\{arg}).popcnt()"
      }
    }
    Inline(text) => text
  }
}

///|
fn FuncEmitter::pop_operand(
  self : FuncEmitter,
  expected : ValType,
) -> (String, ExprId, StackMeta) raise TranspileError {
  let pending = self.stack.last().map(fn(v) { v.pending })
  let (text, ty, meta) = self.pop_slot_meta()
  if ty != expected {
    raise TranspileError("invalid operand type")
  }
  let id = match pending {
    Some(Some(id)) => id
    _ => self.record_expr(ty, Slot(self.stack.length()))
  }
  (text, id, meta)
}
