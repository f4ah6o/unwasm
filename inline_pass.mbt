///|
/// Pillar 4: Small-function Wasm AST pre-SSA inliner.
///
/// Inlines small, non-recursive, non-imported, non-overridden defined callees
/// directly at the Wasm AST level before SSA construction so that cross-chunk
/// calls (`rt.fn_sig_N[slot](rt, ...)`) and small leaf helper calls are
/// eliminated and exposed to intra-procedural SSA passes (`constprop`, `cse`,
/// `dce`, `range`, `bce`, `expr`).

///|
const INLINE_MAX_CALLEE_INSTRS : Int32 = 40

///|
const INLINE_MAX_DEPTH : Int32 = 2

///|
const INLINE_MAX_ADDED_INSTRS : Int32 = 512

///|
fn inline_count_instrs(instrs : Array[Instr]) -> Int32 {
  let mut count = 0
  for instr in instrs {
    count += 1
    match instr {
      Block(_, body) | Loop(_, body) => count += inline_count_instrs(body)
      If(_, then_b, else_b) =>
        count += inline_count_instrs(then_b) + inline_count_instrs(else_b)
      LegacyTry(_, body, catches, _) => {
        count += inline_count_instrs(body)
        for c in catches {
          count += inline_count_instrs(c.body)
        }
      }
      _ => ()
    }
  }
  count
}

///|
fn inline_has_direct_call(instrs : Array[Instr]) -> Bool {
  for instr in instrs {
    match instr {
      Call(_) => return true
      Block(_, body) | Loop(_, body) =>
        if inline_has_direct_call(body) {
          return true
        }
      If(_, then_b, else_b) =>
        if inline_has_direct_call(then_b) || inline_has_direct_call(else_b) {
          return true
        }
      LegacyTry(_, body, catches, _) => {
        if inline_has_direct_call(body) {
          return true
        }
        for c in catches {
          if inline_has_direct_call(c.body) {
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
fn inline_zero_instr(vt : ValType) -> Instr {
  match vt {
    I32 => I32Const(0)
    I64 => I64Const(0L)
    F32 => F32Const(Float::reinterpret_from_int(0))
    F64 => F64Const(0.0)
    V128 => V128Const(0L, 0L)
    FuncRef => RefNull(FuncRef)
    ExternRef => RefNull(ExternRef)
  }
}

///|
fn inline_remap_body(
  instrs : Array[Instr],
  local_base : Int32,
  depth : Int32,
) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  for instr in instrs {
    match instr {
      LocalGet(i) => out.push(LocalGet(local_base + i))
      LocalSet(i) => out.push(LocalSet(local_base + i))
      LocalTee(i) => out.push(LocalTee(local_base + i))
      Return => out.push(Br(depth))
      Block(bt, body) =>
        out.push(Block(bt, inline_remap_body(body, local_base, depth + 1)))
      Loop(bt, body) =>
        out.push(Loop(bt, inline_remap_body(body, local_base, depth + 1)))
      If(bt, then_b, else_b) =>
        out.push(
          If(
            bt,
            inline_remap_body(then_b, local_base, depth + 1),
            inline_remap_body(else_b, local_base, depth + 1),
          ),
        )
      _ => out.push(instr)
    }
  }
  out
}

///|
fn inline_targets_depth(instrs : Array[Instr], depth : Int32) -> Bool {
  for instr in instrs {
    match instr {
      Br(d) | BrIf(d) => if d == depth { return true }
      BrTable(targets, default) => {
        if default == depth {
          return true
        }
        for t in targets {
          if t == depth {
            return true
          }
        }
      }
      Block(_, body) | Loop(_, body) =>
        if inline_targets_depth(body, depth + 1) {
          return true
        }
      If(_, then_b, else_b) =>
        if inline_targets_depth(then_b, depth + 1) ||
          inline_targets_depth(else_b, depth + 1) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn inline_stack_contains(stack : Array[Int32], fidx : Int32) -> Bool {
  for x in stack {
    if x == fidx {
      return true
    }
  }
  false
}

///|
fn inline_can_inline(
  m : WasmModule,
  plan : ModulePlan,
  callee_fidx : Int32,
  stack : Array[Int32],
  budget : Int32,
) -> (FuncType, FuncBody, Int32)? {
  if callee_fidx < plan.num_imported_funcs || callee_fidx >= plan.funcs.length() {
    return None
  }
  let fp = plan.funcs[callee_fidx]
  if fp.chunk_id < 0 || fp.override_field is Some(_) {
    return None
  }
  if inline_stack_contains(stack, callee_fidx) {
    return None
  }
  let def_idx = callee_fidx - plan.num_imported_funcs
  if def_idx < 0 || def_idx >= m.codes.length() {
    return None
  }
  let ft = plan.canonical_sigs[fp.sig_id]
  if ft.results.length() > 1 {
    return None
  }
  let fb = m.codes[def_idx]
  if has_legacy_eh_instrs(fb.body) {
    return None
  }
  let sz = inline_count_instrs(fb.body)
  if sz > INLINE_MAX_CALLEE_INSTRS || sz > budget {
    return None
  }
  Some((ft, fb, sz))
}

///|
fn inline_rewrite_instrs(
  m : WasmModule,
  plan : ModulePlan,
  instrs : Array[Instr],
  caller_param_count : Int32,
  caller_locals : Array[ValType],
  stack : Array[Int32],
  depth : Int32,
  budget : Ref[Int32],
  inlined_counts : Map[Int32, Int32],
) -> Array[Instr] {
  let out : Array[Instr] = Array(capacity=instrs.length())
  for instr in instrs {
    match instr {
      Call(callee_fidx) =>
        if depth < INLINE_MAX_DEPTH {
          match inline_can_inline(m, plan, callee_fidx, stack, budget.val) {
            Some((callee_ft, callee_fb, sz)) => {
              budget.val = budget.val - sz
              let prev = inlined_counts.get(callee_fidx).unwrap_or(0)
              inlined_counts[callee_fidx] = prev + 1
              let base = caller_param_count + caller_locals.length()
              let n_params = callee_ft.params.length()
              for p in callee_ft.params {
                caller_locals.push(p)
              }
              for l in callee_fb.locals {
                caller_locals.push(l)
              }
              for p = n_params - 1; p >= 0; p = p - 1 {
                out.push(LocalSet(base + p))
              }
              for k = 0; k < callee_fb.locals.length(); k = k + 1 {
                out.push(inline_zero_instr(callee_fb.locals[k]))
                out.push(LocalSet(base + n_params + k))
              }
              let remapped = inline_remap_body(callee_fb.body, base, 0)
              let need_block = inline_targets_depth(remapped, 0)
              stack.push(callee_fidx)
              let expanded = inline_rewrite_instrs(
                m,
                plan,
                remapped,
                caller_param_count,
                caller_locals,
                stack,
                depth + 1,
                budget,
                inlined_counts,
              )
              let _ = stack.pop()
              if need_block {
                let bt : BlockType = if callee_ft.results.length() == 0 {
                  Empty
                } else {
                  Val(callee_ft.results[0])
                }
                out.push(Block(bt, expanded))
              } else {
                for e in expanded {
                  out.push(e)
                }
              }
            }
            None => out.push(instr)
          }
        } else {
          out.push(instr)
        }
      Block(bt, body) =>
        out.push(
          Block(
            bt,
            inline_rewrite_instrs(
              m, plan, body, caller_param_count, caller_locals, stack, depth, budget,
              inlined_counts,
            ),
          ),
        )
      Loop(bt, body) =>
        out.push(
          Loop(
            bt,
            inline_rewrite_instrs(
              m, plan, body, caller_param_count, caller_locals, stack, depth, budget,
              inlined_counts,
            ),
          ),
        )
      If(bt, then_b, else_b) =>
        out.push(
          If(
            bt,
            inline_rewrite_instrs(
              m, plan, then_b, caller_param_count, caller_locals, stack, depth, budget,
              inlined_counts,
            ),
            inline_rewrite_instrs(
              m, plan, else_b, caller_param_count, caller_locals, stack, depth, budget,
              inlined_counts,
            ),
          ),
        )
      LegacyTry(bt, body, catches, delegate) => {
        let new_body = inline_rewrite_instrs(
          m, plan, body, caller_param_count, caller_locals, stack, depth, budget,
          inlined_counts,
        )
        let new_catches : Array[LegacyCatch] = []
        for c in catches {
          new_catches.push({
            tag: c.tag,
            body: inline_rewrite_instrs(
              m,
              plan,
              c.body,
              caller_param_count,
              caller_locals,
              stack,
              depth,
              budget,
              inlined_counts,
            ),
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
/// Inline eligible small direct calls inside `caller_fb` before SSA building.
fn inline_small_calls(
  m : WasmModule,
  plan : ModulePlan,
  caller_fidx : Int32,
  caller_ft : FuncType,
  caller_fb : FuncBody,
  inlined_counts~ : Map[Int32, Int32] = Map([]),
) -> FuncBody {
  if !inline_has_direct_call(caller_fb.body) {
    return caller_fb
  }
  let caller_locals = caller_fb.locals.copy()
  let stack : Array[Int32] = [caller_fidx]
  let budget : Ref[Int32] = { val: INLINE_MAX_ADDED_INSTRS, }
  let body = inline_rewrite_instrs(
    m,
    plan,
    caller_fb.body,
    caller_ft.params.length(),
    caller_locals,
    stack,
    0,
    budget,
    inlined_counts,
  )
  { locals: caller_locals, body, }
}
