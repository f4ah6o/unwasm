///|
// A single-entry do-while with just one exit. Both arithmetic operations
// wrap; the distinct countdown local reaches zero even if initially zero.
// The local receiving the forwarded load is live and unchanged at exit.
fn sink_countdown_store(
  loop_body : Array[Instr],
  mem : Limits,
) -> Array[Instr]? {
  if mem.shared || mem.is_memory64 || mem.min < 1 {
    return None
  }
  match loop_body {
    [
      I32Const(dst),
      LocalGet(a),
      LocalGet(b),
      I32Add
      | I32Sub
      | I32Mul
      | I32And
      | I32Or
      | I32Xor as op,
      I32Store(s),
      I32Const(src),
      I32Load(l),
      LocalSet(acc),
      LocalGet(counter),
      I32Const(1),
      I32Sub,
      LocalTee(next),
      BrIf(0),
    ] => {
      // Stay within the first guaranteed page, avoiding signed address overflow.
      if dst != src ||
        dst < 0 ||
        dst > 65532 ||
        s.offset < 0 ||
        s.offset > 65532 - dst ||
        s.offset != l.offset ||
        s.align < 0 ||
        s.align > 2 ||
        l.align < 0 ||
        l.align > 2 ||
        counter != next ||
        counter == acc {
        return None
      }
      Some([
        Loop(Empty, [
          LocalGet(a),
          LocalGet(b),
          op,
          LocalSet(acc),
          LocalGet(counter),
          I32Const(1),
          I32Sub,
          LocalTee(next),
          BrIf(0),
        ]),
        I32Const(dst),
        LocalGet(acc),
        I32Store(s),
      ])
    }
    _ => None
  }
}

///|
fn sink_loop_stores(m : WasmModule, instrs : Array[Instr]) -> Array[Instr] {
  if m.memories.length() != 1 {
    return instrs
  }
  for imp in m.imports {
    if imp.desc is Memory(_) {
      return instrs
    }
  }
  let result = []
  for i in instrs {
    if i is Loop(Empty, body) {
      if sink_countdown_store(body, m.memories[0]) is Some(replacement) {
        result.append(replacement)
        continue
      }
    }
    result.push(i)
  }
  result
}
