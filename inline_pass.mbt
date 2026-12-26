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
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      count += 1
      match instr {
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(else_b)
          stack.push(then_b)
        }
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push(c.body)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
  count
}

///|
fn inline_has_direct_call(instrs : Array[Instr]) -> Bool {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        Call(_) => return true
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(else_b)
          stack.push(then_b)
        }
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push(c.body)
          }
          stack.push(body)
        }
        _ => ()
      }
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
priv enum RemapFrameKind {
  RmRoot
  RmBlock(BlockType)
  RmLoop(BlockType)
  RmIfThen(BlockType, Array[Instr])
  RmIfElse(BlockType, Array[Instr])
}

///|
priv struct RemapFrame {
  src : Array[Instr]
  mut idx : Int32
  out : Array[Instr]
  depth : Int32
  kind : RemapFrameKind
}

///|
fn inline_remap_body(
  instrs : Array[Instr],
  local_base : Int32,
  depth : Int32,
) -> Array[Instr] {
  let frames : Array[RemapFrame] = [
    {
      src: instrs,
      idx: 0,
      out: Array(capacity=instrs.length()),
      depth,
      kind: RmRoot,
    },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.src.length() {
      let done = frames.pop().unwrap()
      match done.kind {
        RmRoot => return done.out
        RmBlock(bt) => frames[frames.length() - 1].out.push(Block(bt, done.out))
        RmLoop(bt) => frames[frames.length() - 1].out.push(Loop(bt, done.out))
        RmIfThen(bt, else_b) =>
          frames.push({
            src: else_b,
            idx: 0,
            out: Array(capacity=else_b.length()),
            depth: done.depth,
            kind: RmIfElse(bt, done.out),
          })
        RmIfElse(bt, then_out) =>
          frames[frames.length() - 1].out.push(If(bt, then_out, done.out))
      }
      continue
    }
    let instr = frame.src[frame.idx]
    frame.idx += 1
    match instr {
      LocalGet(i) => frame.out.push(LocalGet(local_base + i))
      LocalSet(i) => frame.out.push(LocalSet(local_base + i))
      LocalTee(i) => frame.out.push(LocalTee(local_base + i))
      Return => frame.out.push(Br(frame.depth))
      Block(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          depth: frame.depth + 1,
          kind: RmBlock(bt),
        })
      Loop(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          depth: frame.depth + 1,
          kind: RmLoop(bt),
        })
      If(bt, then_b, else_b) =>
        frames.push({
          src: then_b,
          idx: 0,
          out: Array(capacity=then_b.length()),
          depth: frame.depth + 1,
          kind: RmIfThen(bt, else_b),
        })
      _ => frame.out.push(instr)
    }
  }
  []
}

///|
fn inline_targets_depth(instrs : Array[Instr], depth : Int32) -> Bool {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, depth)]
  while stack.length() > 0 {
    let (cur, d_target) = stack.pop().unwrap()
    for instr in cur {
      match instr {
        Br(d) | BrIf(d) => if d == d_target { return true }
        BrTable(targets, default) => {
          if default == d_target {
            return true
          }
          for t in targets {
            if t == d_target {
              return true
            }
          }
        }
        Block(_, body) | Loop(_, body) => stack.push((body, d_target + 1))
        If(_, then_b, else_b) => {
          stack.push((else_b, d_target + 1))
          stack.push((then_b, d_target + 1))
        }
        _ => ()
      }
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
priv enum InlFrameKind {
  InlRoot
  InlBlock(BlockType)
  InlLoop(BlockType)
  InlIfThen(BlockType, Array[Instr])
  InlIfElse(BlockType, Array[Instr])
  InlTryBody(BlockType, Array[LegacyCatch], Int32?)
  InlTryCatch(
    BlockType,
    Array[Instr],
    Array[LegacyCatch],
    Array[LegacyCatch],
    Int32,
    Int32?,
  )
  InlCall(Bool, BlockType)
}

///|
priv struct InlFrame {
  src : Array[Instr]
  mut idx : Int32
  out : Array[Instr]
  depth : Int32
  kind : InlFrameKind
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
  let frames : Array[InlFrame] = [
    {
      src: instrs,
      idx: 0,
      out: Array(capacity=instrs.length()),
      depth,
      kind: InlRoot,
    },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.src.length() {
      let done = frames.pop().unwrap()
      match done.kind {
        InlRoot => return done.out
        InlBlock(bt) =>
          frames[frames.length() - 1].out.push(Block(bt, done.out))
        InlLoop(bt) => frames[frames.length() - 1].out.push(Loop(bt, done.out))
        InlIfThen(bt, else_b) =>
          frames.push({
            src: else_b,
            idx: 0,
            out: Array(capacity=else_b.length()),
            depth: done.depth,
            kind: InlIfElse(bt, done.out),
          })
        InlIfElse(bt, then_out) =>
          frames[frames.length() - 1].out.push(If(bt, then_out, done.out))
        InlTryBody(bt, catches, delegate) =>
          if catches.is_empty() {
            frames[frames.length() - 1].out.push(
              LegacyTry(bt, done.out, [], delegate),
            )
          } else {
            frames.push({
              src: catches[0].body,
              idx: 0,
              out: Array(capacity=catches[0].body.length()),
              depth: done.depth,
              kind: InlTryCatch(bt, done.out, catches, [], 0, delegate),
            })
          }
        InlTryCatch(bt, new_body, catches, new_catches, ci, delegate) => {
          new_catches.push({ tag: catches[ci].tag, body: done.out, })
          let next_ci = ci + 1
          if next_ci < catches.length() {
            frames.push({
              src: catches[next_ci].body,
              idx: 0,
              out: Array(capacity=catches[next_ci].body.length()),
              depth: done.depth,
              kind: InlTryCatch(
                bt, new_body, catches, new_catches, next_ci, delegate,
              ),
            })
          } else {
            frames[frames.length() - 1].out.push(
              LegacyTry(bt, new_body, new_catches, delegate),
            )
          }
        }
        InlCall(need_block, bt) => {
          let _ = stack.pop()
          let parent_out = frames[frames.length() - 1].out
          if need_block {
            parent_out.push(Block(bt, done.out))
          } else {
            for e in done.out {
              parent_out.push(e)
            }
          }
        }
      }
      continue
    }
    let instr = frame.src[frame.idx]
    frame.idx += 1
    match instr {
      Call(callee_fidx) =>
        if frame.depth < INLINE_MAX_DEPTH {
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
                frame.out.push(LocalSet(base + p))
              }
              for k = 0; k < callee_fb.locals.length(); k = k + 1 {
                frame.out.push(inline_zero_instr(callee_fb.locals[k]))
                frame.out.push(LocalSet(base + n_params + k))
              }
              let remapped = inline_remap_body(callee_fb.body, base, 0)
              let need_block = inline_targets_depth(remapped, 0)
              let bt : BlockType = if callee_ft.results.length() == 0 {
                Empty
              } else {
                Val(callee_ft.results[0])
              }
              stack.push(callee_fidx)
              frames.push({
                src: remapped,
                idx: 0,
                out: Array(capacity=remapped.length()),
                depth: frame.depth + 1,
                kind: InlCall(need_block, bt),
              })
            }
            None => frame.out.push(instr)
          }
        } else {
          frame.out.push(instr)
        }
      Block(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          depth: frame.depth,
          kind: InlBlock(bt),
        })
      Loop(bt, body) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          depth: frame.depth,
          kind: InlLoop(bt),
        })
      If(bt, then_b, else_b) =>
        frames.push({
          src: then_b,
          idx: 0,
          out: Array(capacity=then_b.length()),
          depth: frame.depth,
          kind: InlIfThen(bt, else_b),
        })
      LegacyTry(bt, body, catches, delegate) =>
        frames.push({
          src: body,
          idx: 0,
          out: Array(capacity=body.length()),
          depth: frame.depth,
          kind: InlTryBody(bt, catches, delegate),
        })
      _ => frame.out.push(instr)
    }
  }
  []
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
