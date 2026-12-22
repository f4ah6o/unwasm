///|
/// Pre-SSA Wasm AST small function inliner.
///
/// Inlines small leaf defined functions (`<= MAX_INLINE_CALLEE_INSTRS`) at direct
/// `Call(fidx)` sites before SSA construction so that cross-chunk and intra-chunk
/// micro-helpers (field accessors, bit-fiddling, tiny arithmetic wrappers) are
/// exposed to all downstream SSA passes (constprop, CSE, BCE, expr inlining).
const MAX_INLINE_CALLEE_INSTRS : Int32 = 20

///|
const MAX_INLINE_CALLER_INSTRS : Int32 = 512

///|
const MAX_INLINE_GROWTH_INSTRS : Int32 = 256

///|
fn inline_count_instrs(instrs : Array[Instr]) -> Int32 {
  let mut n = 0
  for instr in instrs {
    n += 1
    match instr {
      Block(_, body) | Loop(_, body) => n += inline_count_instrs(body)
      If(_, then_b, else_b) =>
        n += inline_count_instrs(then_b) + inline_count_instrs(else_b)
      LegacyTry(_, body, catches, _) => {
        n += inline_count_instrs(body)
        for c in catches {
          n += inline_count_instrs(c.body)
        }
      }
      _ => ()
    }
  }
  n
}

///|
/// A callee body is eligible for leaf inlining if it contains no calls
/// (preventing recursion and transitive blowup), no `Return` (which would need
/// label-depth rewriting across polymorphic stacks), and no EH constructs.
fn inline_callee_body_ok(instrs : Array[Instr]) -> Bool {
  for instr in instrs {
    match instr {
      Call(_)
      | CallIndirect(_, _)
      | Return
      | LegacyTry(_, _, _, _)
      | Throw(_)
      | Rethrow(_) => return false
      Block(_, body) | Loop(_, body) =>
        if !inline_callee_body_ok(body) {
          return false
        }
      If(_, then_b, else_b) =>
        if !inline_callee_body_ok(then_b) || !inline_callee_body_ok(else_b) {
          return false
        }
      _ => ()
    }
  }
  true
}

///|
fn inline_zero_const(vt : ValType) -> Instr {
  match vt {
    I32 => I32Const(0)
    I64 => I64Const(0L)
    F32 => F32Const(0.0F)
    F64 => F64Const(0.0)
    V128 => V128Const(0L, 0L)
    FuncRef => RefNull(FuncRef)
    ExternRef => RefNull(ExternRef)
  }
}

///|
fn inline_remap_locals(instrs : Array[Instr], offset : Int32) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  for instr in instrs {
    let mapped = match instr {
      LocalGet(idx) => LocalGet(idx + offset)
      LocalSet(idx) => LocalSet(idx + offset)
      LocalTee(idx) => LocalTee(idx + offset)
      Block(bt, body) => Block(bt, inline_remap_locals(body, offset))
      Loop(bt, body) => Loop(bt, inline_remap_locals(body, offset))
      If(bt, then_b, else_b) =>
        If(
          bt,
          inline_remap_locals(then_b, offset),
          inline_remap_locals(else_b, offset),
        )
      _ => instr
    }
    out.push(mapped)
  }
  out
}

///|
fn inline_check_callee(
  m : WasmModule,
  plan : ModulePlan,
  caller_def_idx : Int32,
  callee_fidx : Int32,
) -> (FuncType, FuncBody, Int32)? {
  if callee_fidx < plan.num_imported_funcs || callee_fidx >= plan.funcs.length() {
    return None
  }
  let callee_def_idx = callee_fidx - plan.num_imported_funcs
  if callee_def_idx == caller_def_idx ||
    callee_def_idx < 0 ||
    callee_def_idx >= m.codes.length() {
    return None
  }
  let cfp = plan.funcs[callee_fidx]
  if cfp.override_field is Some(_) || cfp.chunk_id < 0 {
    return None
  }
  let cft = plan.canonical_sigs[cfp.sig_id]
  if cft.results.length() > 1 {
    return None
  }
  let cfb = m.codes[callee_def_idx]
  let count = inline_count_instrs(cfb.body)
  if count > MAX_INLINE_CALLEE_INSTRS {
    return None
  }
  if !inline_callee_body_ok(cfb.body) {
    return None
  }
  Some((cft, cfb, count))
}

///|
priv struct InlineState {
  caller_params_len : Int32
  new_locals : Array[ValType]
  mut budget : Int32
  mut inlined_count : Int32
}

///|
fn inline_rewrite_instrs(
  m : WasmModule,
  plan : ModulePlan,
  caller_def_idx : Int32,
  instrs : Array[Instr],
  st : InlineState,
) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  for instr in instrs {
    match instr {
      Call(callee_fidx) =>
        match inline_check_callee(m, plan, caller_def_idx, callee_fidx) {
          Some((cft, cfb, count)) if count <= st.budget => {
            let base_local = st.caller_params_len + st.new_locals.length()
            for p in cft.params {
              st.new_locals.push(p)
            }
            for l in cfb.locals {
              st.new_locals.push(l)
            }
            // Pop call arguments from the operand stack into callee param locals
            // in reverse order (top of stack is the last parameter).
            for p = cft.params.length() - 1; p >= 0; p = p - 1 {
              out.push(LocalSet(base_local + p))
            }
            // Zero-initialize callee locals so repeated executions inside loops
            // never observe stale values from a prior iteration.
            let local_base = base_local + cft.params.length()
            for l = 0; l < cfb.locals.length(); l = l + 1 {
              out.push(inline_zero_const(cfb.locals[l]))
              out.push(LocalSet(local_base + l))
            }
            let bt : BlockType = if cft.results.length() == 0 {
              Empty
            } else {
              Val(cft.results[0])
            }
            let remapped = inline_remap_locals(cfb.body, base_local)
            out.push(Block(bt, remapped))
            st.budget -= count
            st.inlined_count += 1
          }
          _ => out.push(instr)
        }
      Block(bt, body) =>
        out.push(
          Block(bt, inline_rewrite_instrs(m, plan, caller_def_idx, body, st)),
        )
      Loop(bt, body) =>
        out.push(
          Loop(bt, inline_rewrite_instrs(m, plan, caller_def_idx, body, st)),
        )
      If(bt, then_b, else_b) =>
        out.push(
          If(
            bt,
            inline_rewrite_instrs(m, plan, caller_def_idx, then_b, st),
            inline_rewrite_instrs(m, plan, caller_def_idx, else_b, st),
          ),
        )
      LegacyTry(bt, body, catches, delegate) => {
        let new_body = inline_rewrite_instrs(m, plan, caller_def_idx, body, st)
        let new_catches : Array[LegacyCatch] = Array(capacity=catches.length())
        for c in catches {
          new_catches.push({
            tag: c.tag,
            body: inline_rewrite_instrs(m, plan, caller_def_idx, c.body, st),
          })
        }
        out.push(LegacyTry(bt, new_body, new_catches, delegate))
      }
      _ => out.push(instr)
    }
  }
  out
}

///|
/// Inline eligible small leaf `Call` targets into `fb` before SSA construction.
/// Returns `fb` unchanged if caller is too large or no call sites qualify.
fn inline_small_calls(
  m : WasmModule,
  plan : ModulePlan,
  caller_def_idx : Int32,
  caller_ft : FuncType,
  fb : FuncBody,
) -> FuncBody {
  if inline_count_instrs(fb.body) > MAX_INLINE_CALLER_INSTRS {
    return fb
  }
  let st : InlineState = {
    caller_params_len: caller_ft.params.length(),
    new_locals: fb.locals.copy(),
    budget: MAX_INLINE_GROWTH_INSTRS,
    inlined_count: 0,
  }
  let new_body = inline_rewrite_instrs(m, plan, caller_def_idx, fb.body, st)
  if st.inlined_count == 0 {
    fb
  } else {
    { locals: st.new_locals, body: new_body, }
  }
}
