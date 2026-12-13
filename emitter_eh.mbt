///|
fn can_raise_wasm(instrs : Array[Instr]) -> Bool {
  for instr in instrs {
    match instr {
      Throw(_) | Rethrow(_) | Call(_) | CallIndirect(_, _) => return true
      Block(_, body) | Loop(_, body) => if can_raise_wasm(body) { return true }
      If(_, lhs, rhs) =>
        if can_raise_wasm(lhs) || can_raise_wasm(rhs) {
          return true
        }
      LegacyTry(_, body, catches, _) => {
        if can_raise_wasm(body) {
          return true
        }
        for c in catches {
          if can_raise_wasm(c.body) {
            return true
          }
        }
      }
      _ => ()
    }
  }
  false
}

///|
fn has_legacy_eh(instrs : Array[Instr]) -> Bool {
  for instr in instrs {
    match instr {
      LegacyTry(_, _, _, _) | Throw(_) | Rethrow(_) => return true
      Block(_, body) | Loop(_, body) => if has_legacy_eh(body) { return true }
      If(_, lhs, rhs) =>
        if has_legacy_eh(lhs) || has_legacy_eh(rhs) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn FuncEmitter::tag_params(
  self : FuncEmitter,
  tag : Int32,
) -> Array[ValType] raise TranspileError {
  if tag < 0 || tag >= self.m.tags.length() {
    raise TranspileError("unknown legacy exception tag \{tag}")
  }
  self.m.types[self.m.tags[tag]].params
}

///|
fn payload_ctor(vt : ValType) -> String raise TranspileError {
  match vt {
    I32 => "PayloadI32"
    I64 => "PayloadI64"
    F32 => "PayloadF32"
    F64 => "PayloadF64"
    _ => raise TranspileError("unsupported nonnumeric legacy exception payload")
  }
}

///|
fn FuncEmitter::emit_wasm_throw(
  self : FuncEmitter,
  tag : Int32,
) -> Unit raise TranspileError {
  let params = self.tag_params(tag)
  let args : Array[String] = Array::make(params.length(), "")
  for i = params.length() - 1; i >= 0; i = i - 1 {
    let (arg, _) = self.pop_slot()
    let ctor = payload_ctor(params[i])
    args[i] = "@rt.\{ctor}(\{arg})"
  }
  self.flush_stack()
  let values = args.join(", ")
  self.line("raise @rt.Thrown(rt.eh_tags[\{tag}], [\{values}], 0)")
  self.is_unreachable = true
}

///|
fn FuncEmitter::eh_finish_arm(
  self : FuncEmitter,
  base : Int32,
  results : Array[ValType],
) -> Unit {
  if self.is_unreachable {
    return
  }
  self.flush_stack()
  let src_base = self.stack.length() - results.length()
  if src_base == base {
    return
  }
  for i = 0; i < results.length(); i = i + 1 {
    let src = self.slot_name(src_base + i, results[i])
    self.line("let _eh_out_\{i} = \{src}")
  }
  for i = 0; i < results.length(); i = i + 1 {
    let dest = self.slot_name(base + i, results[i])
    self.line("\{dest} = _eh_out_\{i}")
  }
}

///|
fn FuncEmitter::emit_legacy_try(
  self : FuncEmitter,
  bt : BlockType,
  body : Array[Instr],
  catches : Array[LegacyCatch],
  delegate : Int32?,
) -> Unit raise TranspileError {
  // A catch-less, non-delegating try has exactly the semantics of a block.
  if (catches.is_empty() && delegate is None) || !can_raise_wasm(body) {
    self.emit_instr(Block(bt, body))
    return
  }
  self.flush_stack()
  let (params, results) = self.block_sig(bt)
  let base = self.stack.length() - params.length()
  let label = self.next_label("eh")
  let tag_name = label + "_tag"
  let args_name = label + "_args"
  let skip_name = label + "_skip"
  let caught = label + "_caught"
  let saved_stack = self.stack.copy()
  let saved_facts = self.stack_facts.copy()
  let pre_locals = self.local_facts.copy()
  let modified : Map[Int32, Bool] = Map([])
  collect_modified_locals(body, modified)
  for clause in catches {
    collect_modified_locals(clause.body, modified)
  }
  let skip = match delegate {
    None => 0
    Some(depth) => {
      // Depth counts labels outside this try. Skips travel with the exception
      // only through active lexical handlers; no count crosses a function.
      if depth < 0 || depth > self.frames.length() {
        raise TranspileError("invalid legacy delegate depth \{depth}")
      }
      let mut n = 0
      for j = 0; j < depth; j = j + 1 {
        if self.frames[self.frames.length() - 1 - j].eh_handler {
          n += 1
        }
      }
      n
    }
  }
  self.frames.push({
    label,
    is_loop: false,
    base_height: base,
    params,
    results,
    has_br_target: false,
    eh_handler: true,
    caught_label: None,
  })
  self.line("\{label}~: {")
  self.line("try {")
  self.emit_instrs(body)
  self.eh_finish_arm(base, results)
  self.line("} catch {")
  self.line("@rt.Thrown(\{tag_name}, \{args_name}, \{skip_name}) => {")
  self.line(
    "if \{skip_name} > 0 { raise @rt.Thrown(\{tag_name}, \{args_name}, \{skip_name} - 1) }",
  )
  match delegate {
    Some(_) => self.line("raise @rt.Thrown(\{tag_name}, \{args_name}, \{skip})")
    None => {
      let frame = self.frames[self.frames.length() - 1]
      frame.eh_handler = false
      frame.caught_label = Some(caught)
      self.line("let \{caught} = @rt.Thrown(\{tag_name}, \{args_name}, 0)")
      let index = label + "_tag_index"
      self.line(
        "let \{index} = if \{tag_name}.index >= 0 && \{tag_name}.index < rt.eh_tags.length() && physical_equal(\{tag_name}.identity, rt.eh_tags[\{tag_name}.index].identity) { \{tag_name}.index } else { -1 }",
      )
      self.line("match \{index} {")
      let mut has_all = false
      for clause in catches {
        self.stack.clear()
        self.stack_facts.clear()
        for i = 0; i < base; i = i + 1 {
          self.stack.push(saved_stack[i])
          self.stack_facts.push(saved_facts[i])
        }
        self.local_facts = pre_locals.copy()
        invalidate_locals(self.local_facts, modified)
        self.is_unreachable = false
        match clause.tag {
          None => {
            has_all = true
            self.line("_ => {")
          }
          Some(tag) => {
            let tag_types = self.tag_params(tag)
            self.line("\{tag} => {")
            for i = 0; i < tag_types.length(); i = i + 1 {
              let vt = tag_types[i]
              let ctor = payload_ctor(vt)
              self.push_mat(
                vt,
                "match \{args_name}[\{i}] { @rt.\{ctor}(v) => v; _ => abort(\"exception payload mismatch\") }",
              )
            }
          }
        }
        self.emit_instrs(clause.body)
        self.eh_finish_arm(base, results)
        self.line("}")
      }
      if !has_all {
        self.line("_ => raise \{caught}")
      }
      self.line("}")
    }
  }
  self.line("}")
  self.line("}")
  self.line("}")
  let _ = self.frames.pop()
  self.is_unreachable = false
  self.local_facts = pre_locals
  invalidate_locals(self.local_facts, modified)
  self.stack.clear()
  self.stack_facts.clear()
  for i = 0; i < base; i = i + 1 {
    self.stack.push(saved_stack[i])
    self.stack_facts.push(saved_facts[i])
  }
  for vt in results {
    let _ = self.slot_name(self.stack.length(), vt)
    self.stack.push((vt, None))
    self.stack_facts.push((Top, None, None, None, None))
  }
}
