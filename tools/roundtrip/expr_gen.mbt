///|
/// Deterministic typed expression tree generator, deduplicator, and AST
/// shrinker for the `moonc` roundtrip corpus (Phase 3).
///
/// Generates structurally diverse typed expressions over `(x : Int64, y : Int)`
/// covering constants, variables, unary ops (clz, ctz, popcnt, lnot, wrap,
/// extend), binary ops (+, -, *, &, |, ^, <<, >>, shr_u), comparisons, and
/// value-returning `if`, deduplicated by canonical normalized form.

///|
priv enum ExprI32 {
  I32VarY
  I32Lit(Int32)
  I32Wrap(ExprI64)
  I32Clz64(ExprI64)
  I32Ctz64(ExprI64)
  I32Popcnt64(ExprI64)
  I32Lnot(ExprI32)
  I32Bin(String, ExprI32, ExprI32) // "+", "-", "&", "|", "^"
  I32If(ExprBool, ExprI32, ExprI32)
}

///|
priv enum ExprBool {
  BoolI32Cmp(String, ExprI32, ExprI32) // "==", "!=", "<", ">"
  BoolI64Cmp(String, ExprI64, ExprI64) // "==", "!=", "<", ">"
}

///|
priv enum ExprI64 {
  I64VarX
  I64Lit(Int64)
  I64ExtS(ExprI32)
  I64ExtU(ExprI32)
  I64Lnot(ExprI64)
  I64Bin(String, ExprI64, ExprI64) // "+", "-", "*", "&", "|", "^"
  I64Shift(String, ExprI64, ExprI32) // "shl", "shr_s", "shr_u"
  I64If(ExprBool, ExprI64, ExprI64)
}

///|
struct GeneratedExpr {
  name : String
  expr : ExprI64
  mbt_body : String
  canonical : String
  op_shape : String
  nodes : Int32
}

///|
fn ExprI32::nodes(self : ExprI32) -> Int32 {
  match self {
    I32VarY | I32Lit(_) => 1
    I32Wrap(e) | I32Clz64(e) | I32Ctz64(e) | I32Popcnt64(e) => 1 + e.nodes()
    I32Lnot(e) => 1 + e.nodes()
    I32Bin(_, a, b) => 1 + a.nodes() + b.nodes()
    I32If(c, t, e) => 1 + c.nodes() + t.nodes() + e.nodes()
  }
}

///|
fn ExprBool::nodes(self : ExprBool) -> Int32 {
  match self {
    BoolI32Cmp(_, a, b) => 1 + a.nodes() + b.nodes()
    BoolI64Cmp(_, a, b) => 1 + a.nodes() + b.nodes()
  }
}

///|
fn ExprI64::nodes(self : ExprI64) -> Int32 {
  match self {
    I64VarX | I64Lit(_) => 1
    I64ExtS(e) | I64ExtU(e) => 1 + e.nodes()
    I64Lnot(e) => 1 + e.nodes()
    I64Bin(_, a, b) => 1 + a.nodes() + b.nodes()
    I64Shift(_, a, b) => 1 + a.nodes() + b.nodes()
    I64If(c, t, e) => 1 + c.nodes() + t.nodes() + e.nodes()
  }
}

///|
fn ExprI32::render(self : ExprI32) -> String {
  match self {
    I32VarY => "y"
    I32Lit(v) => "(\{v})"
    I32Wrap(e) => "(\{e.render()}).to_int()"
    I32Clz64(e) => "(\{e.render()}).clz()"
    I32Ctz64(e) => "(\{e.render()}).ctz()"
    I32Popcnt64(e) => "(\{e.render()}).popcnt()"
    I32Lnot(e) => "(\{e.render()}).lnot()"
    I32Bin(op, a, b) => "(\{a.render()} \{op} \{b.render()})"
    I32If(c, t, e) =>
      "(if \{c.render()} { \{t.render()} } else { \{e.render()} })"
  }
}

///|
fn ExprBool::render(self : ExprBool) -> String {
  match self {
    BoolI32Cmp(op, a, b) => "(\{a.render()} \{op} \{b.render()})"
    BoolI64Cmp(op, a, b) => "(\{a.render()} \{op} \{b.render()})"
  }
}

///|
fn ExprI64::render(self : ExprI64) -> String {
  match self {
    I64VarX => "x"
    I64Lit(v) => "(\{v}L)"
    I64ExtS(e) => "(\{e.render()}).to_int64()"
    I64ExtU(e) =>
      "(\{e.render()}).reinterpret_as_uint().to_uint64().reinterpret_as_int64()"
    I64Lnot(e) => "(\{e.render()}).lnot()"
    I64Bin(op, a, b) => "(\{a.render()} \{op} \{b.render()})"
    I64Shift(op, a, s) =>
      match op {
        "shl" => "(\{a.render()} << (\{s.render()} & 63))"
        "shr_s" => "(\{a.render()} >> (\{s.render()} & 63))"
        _ =>
          "((\{a.render()}).reinterpret_as_uint64() >> (\{s.render()} & 63)).reinterpret_as_int64()"
      }
    I64If(c, t, e) =>
      "(if \{c.render()} { \{t.render()} } else { \{e.render()} })"
  }
}

///|
/// Operator-shape skeleton with literals replaced by `#` to measure structural
/// diversity independently of constant values.
fn ExprI32::shape(self : ExprI32) -> String {
  match self {
    I32VarY => "y"
    I32Lit(_) => "#i32"
    I32Wrap(e) => "wrap(\{e.shape()})"
    I32Clz64(e) => "clz(\{e.shape()})"
    I32Ctz64(e) => "ctz(\{e.shape()})"
    I32Popcnt64(e) => "popcnt(\{e.shape()})"
    I32Lnot(e) => "lnot32(\{e.shape()})"
    I32Bin(op, a, b) => "(\{a.shape()}\{op}\{b.shape()})"
    I32If(c, t, e) => "if32(\{c.shape()},\{t.shape()},\{e.shape()})"
  }
}

///|
fn ExprBool::shape(self : ExprBool) -> String {
  match self {
    BoolI32Cmp(op, a, b) => "cmp32(\{op},\{a.shape()},\{b.shape()})"
    BoolI64Cmp(op, a, b) => "cmp64(\{op},\{a.shape()},\{b.shape()})"
  }
}

///|
fn ExprI64::shape(self : ExprI64) -> String {
  match self {
    I64VarX => "x"
    I64Lit(_) => "#i64"
    I64ExtS(e) => "exts(\{e.shape()})"
    I64ExtU(e) => "extu(\{e.shape()})"
    I64Lnot(e) => "lnot64(\{e.shape()})"
    I64Bin(op, a, b) => "(\{a.shape()}\{op}\{b.shape()})"
    I64Shift(op, a, s) => "\{op}(\{a.shape()},\{s.shape()})"
    I64If(c, t, e) => "if64(\{c.shape()},\{t.shape()},\{e.shape()})"
  }
}

///|
/// Returns true if the expression contains a structural fault trigger pattern
/// (used ONLY by test-only fault injection to verify shrinking reduces AST
/// size while preserving a non-trivial failure predicate).
fn ExprI64::contains_lnot(self : ExprI64) -> Bool {
  match self {
    I64Lnot(_) => true
    I64ExtS(e) | I64ExtU(e) => e.contains_lnot()
    I64Bin(_, a, b) => a.contains_lnot() || b.contains_lnot()
    I64Shift(_, a, s) => a.contains_lnot() || s.contains_lnot()
    I64If(c, t, e) =>
      c.contains_lnot() || t.contains_lnot() || e.contains_lnot()
    _ => false
  }
}

///|
fn ExprI32::contains_lnot(self : ExprI32) -> Bool {
  match self {
    I32Lnot(_) => true
    I32Wrap(e) | I32Clz64(e) | I32Ctz64(e) | I32Popcnt64(e) => e.contains_lnot()
    I32Bin(_, a, b) => a.contains_lnot() || b.contains_lnot()
    I32If(c, t, e) =>
      c.contains_lnot() || t.contains_lnot() || e.contains_lnot()
    _ => false
  }
}

///|
fn ExprBool::contains_lnot(self : ExprBool) -> Bool {
  match self {
    BoolI32Cmp(_, a, b) => a.contains_lnot() || b.contains_lnot()
    BoolI64Cmp(_, a, b) => a.contains_lnot() || b.contains_lnot()
  }
}

///|
/// Deterministic ordered shrinking candidates for `ExprI64`, each strictly
/// smaller in AST node count than `self`.
fn ExprI64::shrink_candidates(self : ExprI64) -> Array[ExprI64] {
  let out : Array[ExprI64] = []
  let seen : Map[String, Bool] = Map([])
  let add = fn(e : ExprI64) {
    if e.nodes() < self.nodes() {
      let key = e.render()
      if !seen.contains(key) {
        seen[key] = true
        out.push(e)
      }
    }
  }
  // 1. Direct type-compatible children first (fastest structural reduction)
  match self {
    I64Lnot(a) => add(a)
    I64Bin(_, a, b) => {
      add(a)
      add(b)
    }
    I64Shift(_, a, _) => add(a)
    I64If(_, t, e) => {
      add(t)
      add(e)
    }
    _ => ()
  }
  // 2. Replace with variable or simple constants
  add(I64VarX)
  add(I64Lit(0L))
  add(I64Lit(1L))
  // 3. Recursively shrink one sub-expression while keeping the outer op
  match self {
    I64Lnot(a) =>
      for sa in a.shrink_candidates() {
        add(I64Lnot(sa))
      }
    I64ExtS(a) =>
      for sa in a.shrink_candidates() {
        add(I64ExtS(sa))
      }
    I64ExtU(a) =>
      for sa in a.shrink_candidates() {
        add(I64ExtU(sa))
      }
    I64Bin(op, a, b) => {
      for sa in a.shrink_candidates() {
        add(I64Bin(op, sa, b))
      }
      for sb in b.shrink_candidates() {
        add(I64Bin(op, a, sb))
      }
    }
    I64Shift(op, a, s) => {
      for sa in a.shrink_candidates() {
        add(I64Shift(op, sa, s))
      }
      for ss in s.shrink_candidates() {
        add(I64Shift(op, a, ss))
      }
    }
    I64If(c, t, e) => {
      for st in t.shrink_candidates() {
        add(I64If(c, st, e))
      }
      for se in e.shrink_candidates() {
        add(I64If(c, t, se))
      }
    }
    _ => ()
  }
  out
}

///|
fn ExprI32::shrink_candidates(self : ExprI32) -> Array[ExprI32] {
  let out : Array[ExprI32] = []
  let seen : Map[String, Bool] = Map([])
  let add = fn(e : ExprI32) {
    if e.nodes() < self.nodes() {
      let key = e.render()
      if !seen.contains(key) {
        seen[key] = true
        out.push(e)
      }
    }
  }
  match self {
    I32Lnot(a) => add(a)
    I32Bin(_, a, b) => {
      add(a)
      add(b)
    }
    I32If(_, t, e) => {
      add(t)
      add(e)
    }
    _ => ()
  }
  add(I32VarY)
  add(I32Lit(0))
  add(I32Lit(1))
  match self {
    I32Wrap(a) =>
      for sa in a.shrink_candidates() {
        add(I32Wrap(sa))
      }
    I32Clz64(a) =>
      for sa in a.shrink_candidates() {
        add(I32Clz64(sa))
      }
    I32Ctz64(a) =>
      for sa in a.shrink_candidates() {
        add(I32Ctz64(sa))
      }
    I32Popcnt64(a) =>
      for sa in a.shrink_candidates() {
        add(I32Popcnt64(sa))
      }
    I32Lnot(a) =>
      for sa in a.shrink_candidates() {
        add(I32Lnot(sa))
      }
    I32Bin(op, a, b) => {
      for sa in a.shrink_candidates() {
        add(I32Bin(op, sa, b))
      }
      for sb in b.shrink_candidates() {
        add(I32Bin(op, a, sb))
      }
    }
    I32If(c, t, e) => {
      for st in t.shrink_candidates() {
        add(I32If(c, st, e))
      }
      for se in e.shrink_candidates() {
        add(I32If(c, t, se))
      }
    }
    _ => ()
  }
  out
}

///|
priv struct Rng64 {
  mut state : UInt64
}

///|
fn Rng64::next(self : Rng64) -> UInt64 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 7)
  x = x ^ (x << 17)
  self.state = x
  x
}

///|
fn Rng64::next_int(self : Rng64, bound : Int32) -> Int32 {
  (self.next() % bound.to_uint64()).to_int()
}

///|
fn gen_i32(rng : Rng64, depth : Int32) -> ExprI32 {
  let consts : Array[Int32] = [0, 1, -1, 3, 7, 15, 31, 63, 255]
  if depth <= 0 {
    let pick = rng.next_int(3)
    if pick == 0 {
      return I32Lit(consts[rng.next_int(consts.length())])
    }
    return I32VarY
  }
  let kind = rng.next_int(8)
  match kind {
    0 => I32Wrap(gen_i64(rng, depth - 1))
    1 => I32Clz64(gen_i64(rng, depth - 1))
    2 => I32Ctz64(gen_i64(rng, depth - 1))
    3 => I32Popcnt64(gen_i64(rng, depth - 1))
    4 => I32Lnot(gen_i32(rng, depth - 1))
    5 | 6 => {
      let ops : Array[String] = ["+", "-", "&", "|", "^"]
      let op = ops[rng.next_int(ops.length())]
      I32Bin(op, gen_i32(rng, depth - 1), gen_i32(rng, depth - 1))
    }
    _ =>
      I32If(
        gen_bool(rng, depth - 1),
        gen_i32(rng, depth - 1),
        gen_i32(rng, depth - 1),
      )
  }
}

///|
fn gen_bool(rng : Rng64, depth : Int32) -> ExprBool {
  let ops : Array[String] = ["==", "!=", "<", ">"]
  let op = ops[rng.next_int(ops.length())]
  if rng.next_int(2) == 0 {
    BoolI32Cmp(op, gen_i32(rng, depth), gen_i32(rng, depth))
  } else {
    BoolI64Cmp(op, gen_i64(rng, depth), gen_i64(rng, depth))
  }
}

///|
fn gen_i64(rng : Rng64, depth : Int32) -> ExprI64 {
  let consts : Array[Int64] = [
    0L, 1L, -1L, 7L, 31L, 63L, 255L, 0xffffffffL, 0x100000000L,
  ]
  if depth <= 0 {
    let pick = rng.next_int(3)
    if pick == 0 {
      return I64Lit(consts[rng.next_int(consts.length())])
    }
    return I64VarX
  }
  let kind = rng.next_int(9)
  match kind {
    0 => I64ExtS(gen_i32(rng, depth - 1))
    1 => I64ExtU(gen_i32(rng, depth - 1))
    2 => I64Lnot(gen_i64(rng, depth - 1))
    3 | 4 | 5 => {
      let ops : Array[String] = ["+", "-", "*", "&", "|", "^"]
      let op = ops[rng.next_int(ops.length())]
      I64Bin(op, gen_i64(rng, depth - 1), gen_i64(rng, depth - 1))
    }
    6 | 7 => {
      let ops : Array[String] = ["shl", "shr_s", "shr_u"]
      let op = ops[rng.next_int(ops.length())]
      I64Shift(op, gen_i64(rng, depth - 1), gen_i32(rng, depth - 1))
    }
    _ =>
      I64If(
        gen_bool(rng, depth - 1),
        gen_i64(rng, depth - 1),
        gen_i64(rng, depth - 1),
      )
  }
}

///|
/// Generates `target_count` distinct typed expression trees (deduplicated by
/// normalized canonical form and requiring non-trivial operator-shape diversity
/// so we never pad with constant-only variations).
fn generate_typed_corpus(target_count : Int32) -> Array[GeneratedExpr] {
  let rng : Rng64 = { state: 0x5741534d324d4f4eUL, } // "WASM2MON"
  let out : Array[GeneratedExpr] = []
  let seen_canon : Map[String, Bool] = Map([])
  let seen_shape : Map[String, Int32] = Map([])
  // Seed index 0 with a rich compound expression containing `lnot` so
  // test-only fault injection shrinking always has a deep multi-node tree.
  let seed0 : ExprI64 = I64Bin(
    "^",
    I64Lnot(I64Bin("+", I64VarX, I64ExtS(I32Bin("&", I32VarY, I32Lit(255))))),
    I64Shift(
      "shl",
      I64ExtU(I32Popcnt64(I64VarX)),
      I32Bin("+", I32VarY, I32Lit(3)),
    ),
  )
  let s0_body = seed0.render()
  let s0_shape = seed0.shape()
  seen_canon[s0_body] = true
  seen_shape[s0_shape] = 1
  out.push({
    name: "expr_0",
    expr: seed0,
    mbt_body: s0_body,
    canonical: s0_body,
    op_shape: s0_shape,
    nodes: seed0.nodes(),
  })

  let mut attempts = 0
  while out.length() < target_count && attempts < target_count * 40 {
    attempts += 1
    let depth = 2 + attempts % 2 // depth 2 or 3
    let e = gen_i64(rng, depth)
    if e.nodes() < 3 {
      continue
    }
    let body = e.render()
    if seen_canon.contains(body) {
      continue
    }
    let sh = e.shape()
    // Cap duplicate operator shapes to 1 so all generated expressions have
    // genuinely distinct operator trees (not constant-only variants).
    if seen_shape.contains(sh) {
      continue
    }
    seen_canon[body] = true
    seen_shape[sh] = 1
    let idx = out.length()
    out.push({
      name: "expr_\{idx}",
      expr: e,
      mbt_body: body,
      canonical: body,
      op_shape: sh,
      nodes: e.nodes(),
    })
  }
  out
}

///|
/// Re-computes the number of unique bodies produced by the legacy #17
/// `gen_moonc_fixture_src` loop (`k = 0..127`), separate from the 12 base funcs.
fn count_legacy_v17_unique_bodies() -> Int32 {
  let seen : Map[String, Bool] = Map([])
  for k = 0; k < 128; k = k + 1 {
    let op = k % 8
    let c = (k * 17 + 3) & 63
    let body = match op {
      0 => "((x ^ \{c}L).clz() + (x.lnot()).ctz()).to_int64()"
      1 => "((x << (y + \{c})) ^ (x >> (y & 31)))"
      2 => "(x.reinterpret_as_uint64() >> (y + \{c})).reinterpret_as_int64()"
      3 => "((x.to_int() ^ y).to_int64().to_int() + \{c}).to_int64()"
      4 => "if (y & 1) != 0 { x + \{c}L } else { x.lnot() ^ \{c}L }"
      5 =>
        "((x & 0xffL).to_int().reinterpret_as_uint().to_uint64().reinterpret_as_int64() + x.popcnt().to_int64())"
      6 => "((y.lnot() ^ \{c}).to_int64() + (x >> \{c}))"
      _ => "((x + y.to_int64()).lnot() ^ ((x << \{c}) & 0xffffffffL))"
    }
    seen[body] = true
  }
  seen.length()
}
