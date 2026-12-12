///|
/// Symbolic AST-to-formal-spec emitter for Tier 2 functional equivalence
/// verification (Lean 4 `BitVec` / `bv_decide` and SMT-LIB2 `QF_BV`).
priv enum FormalTarget {
  Lean4
  Smt2
}

///|
pub(all) struct FormalResult {
  code : String
  fully_modeled : Bool
  unsupported : Array[String]
}

///|
fn vt_to_lean(vt : @w2m.ValType) -> String {
  match vt {
    I32 => "BitVec 32"
    I64 => "BitVec 64"
    F32 => "BitVec 32"
    F64 => "BitVec 64"
    _ => "BitVec 32"
  }
}

///|
fn vt_to_smt2(vt : @w2m.ValType) -> String {
  match vt {
    I32 => "(_ BitVec 32)"
    I64 => "(_ BitVec 64)"
    F32 => "(_ BitVec 32)"
    F64 => "(_ BitVec 64)"
    _ => "(_ BitVec 32)"
  }
}

///|
fn lean_i32_const(v : Int32) -> String {
  let u = v.reinterpret_as_uint()
  "(\{u} : BitVec 32)"
}

///|
fn lean_i64_const(v : Int64) -> String {
  let u = v.reinterpret_as_uint64()
  "(\{u} : BitVec 64)"
}

///|
fn smt2_i32_const(v : Int32) -> String {
  let u = v.reinterpret_as_uint()
  "(_ bv\{u} 32)"
}

///|
fn smt2_i64_const(v : Int64) -> String {
  let u = v.reinterpret_as_uint64()
  "(_ bv\{u} 64)"
}

///|
priv struct SymEnv {
  target : FormalTarget
  locals : Array[String]
  local_types : Array[@w2m.ValType]
  stack : Array[String]
  unsupported : Array[String]
  mut returned : String?
}

///|
fn SymEnv::pop(self : SymEnv) -> String {
  match self.stack.pop() {
    Some(s) => s
    None =>
      match self.target {
        Lean4 => "(0 : BitVec 32)"
        Smt2 => "(_ bv0 32)"
      }
  }
}

///|
fn SymEnv::mark_unsupported(self : SymEnv, name : String) -> Unit {
  if !self.unsupported.contains(name) {
    self.unsupported.push(name)
  }
}

///|
fn SymEnv::emit_bool_to_i32(self : SymEnv, cond : String) -> String {
  match self.target {
    Lean4 => "(if \{cond} then (1 : BitVec 32) else (0 : BitVec 32))"
    Smt2 => "(ite \{cond} (_ bv1 32) (_ bv0 32))"
  }
}

///|
fn SymEnv::step_instrs(self : SymEnv, instrs : Array[@w2m.Instr]) -> Unit {
  for instr in instrs {
    if self.returned is Some(_) {
      return
    }
    self.step(instr)
  }
}

///|
fn SymEnv::step(self : SymEnv, instr : @w2m.Instr) -> Unit {
  match instr {
    Nop => ()
    I32Const(v) =>
      self.stack.push(
        match self.target {
          Lean4 => lean_i32_const(v)
          Smt2 => smt2_i32_const(v)
        },
      )
    I64Const(v) =>
      self.stack.push(
        match self.target {
          Lean4 => lean_i64_const(v)
          Smt2 => smt2_i64_const(v)
        },
      )
    LocalGet(idx) =>
      if idx >= 0 && idx < self.locals.length() {
        self.stack.push(self.locals[idx])
      } else {
        self.mark_unsupported("local.get(\{idx})")
        self.stack.push(
          match self.target {
            Lean4 => "(0 : BitVec 32)"
            Smt2 => "(_ bv0 32)"
          },
        )
      }
    LocalSet(idx) => {
      let v = self.pop()
      if idx >= 0 && idx < self.locals.length() {
        self.locals[idx] = v
      }
    }
    LocalTee(idx) => {
      let v = self.pop()
      if idx >= 0 && idx < self.locals.length() {
        self.locals[idx] = v
      }
      self.stack.push(v)
    }
    Drop => ignore(self.pop())
    Select(_) => {
      let c = self.pop()
      let v2 = self.pop()
      let v1 = self.pop()
      match self.target {
        Lean4 =>
          self.stack.push("(if \{c} != (0 : BitVec 32) then \{v1} else \{v2})")
        Smt2 => self.stack.push("(ite (not (= \{c} (_ bv0 32))) \{v1} \{v2})")
      }
    }
    I32Eqz => {
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(\{a} == (0 : BitVec 32))"
        Smt2 => "(= \{a} (_ bv0 32))"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I64Eqz => {
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(\{a} == (0 : BitVec 64))"
        Smt2 => "(= \{a} (_ bv0 64))"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32Eq | I64Eq => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(\{a} == \{b})"
        Smt2 => "(= \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32Ne | I64Ne => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(\{a} != \{b})"
        Smt2 => "(not (= \{a} \{b}))"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32LtU | I64LtU => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.ult \{a} \{b})"
        Smt2 => "(bvult \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32LeU | I64LeU => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.ule \{a} \{b})"
        Smt2 => "(bvule \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32GtU | I64GtU => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.ult \{b} \{a})"
        Smt2 => "(bvugt \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32GeU | I64GeU => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.ule \{b} \{a})"
        Smt2 => "(bvuge \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32LtS | I64LtS => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.slt \{a} \{b})"
        Smt2 => "(bvslt \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32LeS | I64LeS => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.sle \{a} \{b})"
        Smt2 => "(bvsle \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32GtS | I64GtS => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.slt \{b} \{a})"
        Smt2 => "(bvsgt \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32GeS | I64GeS => {
      let b = self.pop()
      let a = self.pop()
      let cond = match self.target {
        Lean4 => "(BitVec.sle \{b} \{a})"
        Smt2 => "(bvsge \{a} \{b})"
      }
      self.stack.push(self.emit_bool_to_i32(cond))
    }
    I32Add | I64Add => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} + \{b})"
          Smt2 => "(bvadd \{a} \{b})"
        },
      )
    }
    I32Sub | I64Sub => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} - \{b})"
          Smt2 => "(bvsub \{a} \{b})"
        },
      )
    }
    I32Mul | I64Mul => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} * \{b})"
          Smt2 => "(bvmul \{a} \{b})"
        },
      )
    }
    I32And | I64And => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} &&& \{b})"
          Smt2 => "(bvand \{a} \{b})"
        },
      )
    }
    I32Or | I64Or => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} ||| \{b})"
          Smt2 => "(bvor \{a} \{b})"
        },
      )
    }
    I32Xor | I64Xor => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} ^^^ \{b})"
          Smt2 => "(bvxor \{a} \{b})"
        },
      )
    }
    I32Shl => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} <<< (\{b} &&& (31 : BitVec 32)))"
          Smt2 => "(bvshl \{a} (bvand \{b} (_ bv31 32)))"
        },
      )
    }
    I64Shl => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} <<< (\{b} &&& (63 : BitVec 64)))"
          Smt2 => "(bvshl \{a} (bvand \{b} (_ bv63 64)))"
        },
      )
    }
    I32ShrU => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} >>> (\{b} &&& (31 : BitVec 32)))"
          Smt2 => "(bvlshr \{a} (bvand \{b} (_ bv31 32)))"
        },
      )
    }
    I64ShrU => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} >>> (\{b} &&& (63 : BitVec 64)))"
          Smt2 => "(bvlshr \{a} (bvand \{b} (_ bv63 64)))"
        },
      )
    }
    I32ShrS => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.sshiftRight' \{a} (\{b} &&& (31 : BitVec 32)))"
          Smt2 => "(bvashr \{a} (bvand \{b} (_ bv31 32)))"
        },
      )
    }
    I64ShrS => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.sshiftRight' \{a} (\{b} &&& (63 : BitVec 64)))"
          Smt2 => "(bvashr \{a} (bvand \{b} (_ bv63 64)))"
        },
      )
    }
    I32DivU | I64DivU => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} / \{b})"
          Smt2 => "(bvudiv \{a} \{b})"
        },
      )
    }
    I32RemU | I64RemU => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(\{a} % \{b})"
          Smt2 => "(bvurem \{a} \{b})"
        },
      )
    }
    I32DivS | I64DivS => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.sdiv \{a} \{b})"
          Smt2 => "(bvsdiv \{a} \{b})"
        },
      )
    }
    I32RemS | I64RemS => {
      let b = self.pop()
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.srem \{a} \{b})"
          Smt2 => "(bvsrem \{a} \{b})"
        },
      )
    }
    I32WrapI64 => {
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.truncate 32 \{a})"
          Smt2 => "((_ extract 31 0) \{a})"
        },
      )
    }
    I64ExtendI32U => {
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.zeroExtend 64 \{a})"
          Smt2 => "((_ zero_extend 32) \{a})"
        },
      )
    }
    I64ExtendI32S => {
      let a = self.pop()
      self.stack.push(
        match self.target {
          Lean4 => "(BitVec.signExtend 64 \{a})"
          Smt2 => "((_ sign_extend 32) \{a})"
        },
      )
    }
    If(_, then_b, else_b) => {
      let cond = self.pop()
      let then_env : SymEnv = {
        target: self.target,
        locals: self.locals.copy(),
        local_types: self.local_types,
        stack: self.stack.copy(),
        unsupported: self.unsupported,
        returned: None,
      }
      then_env.step_instrs(then_b)
      let else_env : SymEnv = {
        target: self.target,
        locals: self.locals.copy(),
        local_types: self.local_types,
        stack: self.stack.copy(),
        unsupported: self.unsupported,
        returned: None,
      }
      else_env.step_instrs(else_b)
      // Merge locals
      for i = 0; i < self.locals.length(); i = i + 1 {
        if then_env.locals[i] != else_env.locals[i] {
          self.locals[i] = match self.target {
            Lean4 =>
              "(if \{cond} != (0 : BitVec 32) then \{then_env.locals[i]} else \{else_env.locals[i]})"
            Smt2 =>
              "(ite (not (= \{cond} (_ bv0 32))) \{then_env.locals[i]} \{else_env.locals[i]})"
          }
        }
      }
      if then_env.stack.length() > self.stack.length() &&
        else_env.stack.length() > self.stack.length() {
        let tv = then_env.stack[then_env.stack.length() - 1]
        let ev = else_env.stack[else_env.stack.length() - 1]
        self.stack.push(
          match self.target {
            Lean4 => "(if \{cond} != (0 : BitVec 32) then \{tv} else \{ev})"
            Smt2 => "(ite (not (= \{cond} (_ bv0 32))) \{tv} \{ev})"
          },
        )
      }
    }
    Return =>
      if self.stack.length() > 0 {
        self.returned = Some(self.stack[self.stack.length() - 1])
      }
    _ => {
      self.mark_unsupported("stateful/control-flow instruction")
      match self.target {
        Lean4 => self.stack.push("(0 : BitVec 32)")
        Smt2 => self.stack.push("(_ bv0 32)")
      }
    }
  }
}

///|
fn build_sym_expr(
  m : @w2m.WasmModule,
  def_idx : Int32,
  target : FormalTarget,
) -> (String, @w2m.FuncType, Bool, Array[String]) {
  let ft = m.types[m.func_type_indices[def_idx]]
  let body = m.codes[def_idx]
  let locals : Array[String] = []
  let local_types : Array[@w2m.ValType] = []
  for i = 0; i < ft.params.length(); i = i + 1 {
    locals.push("p_\{i}")
    local_types.push(ft.params[i])
  }
  for l in body.locals {
    local_types.push(l)
    locals.push(
      match (target, l) {
        (Lean4, I64) => "(0 : BitVec 64)"
        (Lean4, _) => "(0 : BitVec 32)"
        (Smt2, I64) => "(_ bv0 64)"
        (Smt2, _) => "(_ bv0 32)"
      },
    )
  }
  let env : SymEnv = {
    target,
    locals,
    local_types,
    stack: [],
    unsupported: [],
    returned: None,
  }
  env.step_instrs(body.body)
  let expr = match env.returned {
    Some(r) => r
    None =>
      if env.stack.length() > 0 {
        env.stack[env.stack.length() - 1]
      } else {
        match target {
          Lean4 => "(0 : BitVec 32)"
          Smt2 => "(_ bv0 32)"
        }
      }
  }
  (expr, ft, env.unsupported.length() == 0, env.unsupported)
}

///|
pub fn emit_lean4_spec(
  m : @w2m.WasmModule,
  def_idx : Int32,
  func_name : String,
) -> FormalResult {
  let (expr, ft, ok, unsupported) = build_sym_expr(m, def_idx, Lean4)
  let sb = StringBuilder(capacity=1024)
  sb.write_string(
    "-- Auto-generated by wasm2moon verify_override (Tier 2 Formal Spec)\n",
  )
  sb.write_string("-- Target Wasm function: \{func_name}\n")
  if !ok {
    sb.write_string(
      "-- NOTE: Function contains stateful/loop instructions not modeled in pure QF_BV;\n",
    )
    sb.write_string(
      "--       use Tier 1 differential testing for full memory/state equivalence.\n",
    )
  }
  sb.write_string("import Std.Tactic.BVDecide\n\n")
  let ret_ty = if ft.results.length() > 0 {
    vt_to_lean(ft.results[0])
  } else {
    "Unit"
  }
  // Signature params
  let sig = StringBuilder(capacity=128)
  let call_args = StringBuilder(capacity=64)
  for i = 0; i < ft.params.length(); i = i + 1 {
    sig.write_string(" (p_\{i} : \{vt_to_lean(ft.params[i])})")
    call_args.write_string(" p_\{i}")
  }
  sb.write_string("def \{func_name}_spec\{sig.to_string()} : \{ret_ty} :=\n")
  sb.write_string("  \{expr}\n\n")
  sb.write_string(
    "-- Replace the body below with the Lean 4 model of your AI-optimized override:\n",
  )
  sb.write_string(
    "def \{func_name}_override\{sig.to_string()} : \{ret_ty} :=\n",
  )
  sb.write_string("  \{expr}\n\n")
  sb.write_string("theorem \{func_name}_override_equiv\{sig.to_string()} :\n")
  sb.write_string(
    "    \{func_name}_spec\{call_args.to_string()} = \{func_name}_override\{call_args.to_string()} := by\n",
  )
  sb.write_string("  bv_decide\n")
  { code: sb.to_string(), fully_modeled: ok, unsupported, }
}

///|
pub fn emit_smt2_spec(
  m : @w2m.WasmModule,
  def_idx : Int32,
  func_name : String,
) -> FormalResult {
  let (expr, ft, ok, unsupported) = build_sym_expr(m, def_idx, Smt2)
  let sb = StringBuilder(capacity=1024)
  sb.write_string(
    "; Auto-generated by wasm2moon verify_override (Tier 2 SMT-LIB2 QF_BV)\n",
  )
  sb.write_string("; Target Wasm function: \{func_name}\n")
  if !ok {
    sb.write_string(
      "; NOTE: Function contains stateful/loop instructions not modeled in pure QF_BV.\n",
    )
  }
  sb.write_string("(set-logic QF_BV)\n\n")
  for i = 0; i < ft.params.length(); i = i + 1 {
    sb.write_string("(declare-const p_\{i} \{vt_to_smt2(ft.params[i])})\n")
  }
  sb.write_string("\n")
  let ret_ty = if ft.results.length() > 0 {
    vt_to_smt2(ft.results[0])
  } else {
    "(_ BitVec 32)"
  }
  sb.write_string("(define-fun \{func_name}_spec () \{ret_ty}\n  \{expr})\n\n")
  sb.write_string(
    "; Replace the body below with the SMT-LIB2 model of your override:\n",
  )
  sb.write_string(
    "(define-fun \{func_name}_override () \{ret_ty}\n  \{expr})\n\n",
  )
  sb.write_string(
    "(assert (distinct \{func_name}_spec \{func_name}_override))\n",
  )
  sb.write_string("(check-sat) ; unsat => proven equivalent for all inputs\n")
  { code: sb.to_string(), fully_modeled: ok, unsupported, }
}
