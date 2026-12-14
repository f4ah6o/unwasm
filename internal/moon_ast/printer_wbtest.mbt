///|
/// Pretty Printer の whitebox テスト。
/// 決定性・優先順位・最小括弧・負数・i64・Unit・タプル型・エスケープ・
/// 1 行シグネチャ（生成フォーマット契約）・golden を固定する。
/// Phase 2a で `let mut` / 代入 / 値返し if / 呼び出し式 / 比較演算子を追加。

///|
/// テスト補助: 出力の `target` 行目（0 始まり）を返す。
fn test_line_at(s : String, target : Int32) -> String {
  let sb = StringBuilder()
  let mut line = 0
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    if c == '\n' {
      if line == target {
        return sb.to_string()
      }
      line = line + 1
    } else if line == target {
      sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// テスト補助: 1 文だけの関数を描画し、本体 1 行目（インデント 2）を返す。
fn render_stmt(stmt : MStmt) -> String {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [stmt],
  }
  test_line_at(print_func(f), 2)
}

///|
/// テスト補助: 式を `Expr` 文として描画する。
fn render_expr(expr : MExpr) -> String {
  render_stmt(Expr(expr))
}

///|
test "printer: minimal parentheses follow operator precedence" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  let p2 : MExpr = Var("p_2")
  // 乗算は加減より強く結合する。
  assert_eq(render_expr(Bin(Mul, Bin(Add, p0, p1), p2)), "  (p_0 + p_1) * p_2")
  assert_eq(render_expr(Bin(Add, p0, Bin(Mul, p1, p2))), "  p_0 + p_1 * p_2")
  assert_eq(render_expr(Bin(Mul, p0, Bin(Add, p1, p2))), "  p_0 * (p_1 + p_2)")
  assert_eq(render_expr(Bin(Sub, p0, Bin(Add, p1, p2))), "  p_0 - (p_1 + p_2)")
  assert_eq(render_expr(Bin(Mul, p0, Bin(Sub, p1, p2))), "  p_0 * (p_1 - p_2)")
  // 右子が同一優先順位なら結合方向の曖昧さを避けて保守的に括弧を付ける。
  assert_eq(render_expr(Bin(Add, p0, Bin(Add, p1, p2))), "  p_0 + (p_1 + p_2)")
  assert_eq(render_expr(Bin(Sub, p0, Bin(Sub, p1, p2))), "  p_0 - (p_1 - p_2)")
  // 左子が同一優先順位なら左結合のまま括弧を付けない。
  assert_eq(render_expr(Bin(Add, Bin(Add, p0, p1), p2)), "  p_0 + p_1 + p_2")
  assert_eq(render_expr(Bin(Sub, Bin(Sub, p0, p1), p2)), "  p_0 - p_1 - p_2")
  assert_eq(render_expr(Bin(Mul, Bin(Mul, p0, p1), p2)), "  p_0 * p_1 * p_2")
  assert_eq(render_expr(Bin(Add, Bin(Mul, p0, p1), p2)), "  p_0 * p_1 + p_2")
  assert_eq(render_expr(Bin(Sub, Bin(Mul, p0, p1), p2)), "  p_0 * p_1 - p_2")
  // 入れ子の混在。
  assert_eq(
    render_expr(Bin(Add, p0, Bin(Mul, Bin(Add, p1, p2), p2))),
    "  p_0 + (p_1 + p_2) * p_2",
  )
}

///|
test "printer: negative numeric literals are parenthesized as operands" {
  // 文頭・return 直下では括弧を付けない。
  assert_eq(render_stmt(Let("v_0", Lit(MI32(-1)))), "  let v_0 = -1")
  assert_eq(render_stmt(Return(Some(Lit(MI32(-7))))), "  return -7")
  // 二項演算のオペランド位置では括弧で包む。
  assert_eq(render_expr(Bin(Add, Var("p_0"), Lit(MI32(-1)))), "  p_0 + (-1)")
  assert_eq(render_expr(Bin(Add, Lit(MI32(-1)), Var("p_0"))), "  (-1) + p_0")
  assert_eq(render_expr(Bin(Mul, Var("p_0"), Lit(MI64(-2L)))), "  p_0 * (-2L)")
  assert_eq(
    render_expr(Bin(Sub, Var("p_0"), Bin(Mul, Lit(MI32(-1)), Var("p_1")))),
    "  p_0 - (-1) * p_1",
  )
}

///|
test "printer: i32 and i64 literals" {
  assert_eq(render_stmt(Let("v_0", Lit(MI32(0)))), "  let v_0 = 0")
  assert_eq(render_stmt(Let("v_1", Lit(MI32(42)))), "  let v_1 = 42")
  assert_eq(render_stmt(Let("v_2", Lit(MI64(42L)))), "  let v_2 = 42L")
  assert_eq(render_stmt(Let("v_3", Lit(MI64(0L)))), "  let v_3 = 0L")
  assert_eq(
    render_stmt(Let("v_4", Lit(MI64(9223372036854775807L)))),
    "  let v_4 = 9223372036854775807L",
  )
  // unit リテラル（Phase 1 の lower では未使用だが型として描画できること）。
  assert_eq(render_stmt(Let("v_5", Lit(MUnit))), "  let v_5 = ()")
}

///|
test "printer: one-line signature, unit return, empty body" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [Return(None)],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
  // シグネチャは 1 行で `pub fn f_<digits>(...) -> <ret> {` 形式を保つ
  // （tools/common/codegen.mbt の parse_chunk_funcs が再パースする）。
  let sig = test_line_at(print_func(f), 1)
  assert_eq(sig, "pub fn f_0(rt : @rt.Runtime) -> Unit {")
  // 空の本体も決定的に描画する。
  let g : MFunc = { doc: [], name: "f_1", params: [], result: Unit, body: [], }
  assert_eq(print_func(g), "///|\npub fn f_1(rt : @rt.Runtime) -> Unit {\n}\n")
}

///|
test "printer: multi-value tuple type and Float/Double types" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int64)],
    result: Tuple([Int, Int64]),
    body: [Return(None)],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int64) -> (Int, Int64) {\n  return\n}\n",
  )
  let g : MFunc = {
    doc: [],
    name: "f_1",
    params: [("p_0", Float)],
    result: Double,
    body: [Return(Some(Var("p_0")))],
  }
  assert_eq(
    print_func(g),
    "///|\npub fn f_1(rt : @rt.Runtime, p_0 : Float) -> Double {\n  return p_0\n}\n",
  )
}

///|
test "printer: doc comments precede the block marker" {
  let f : MFunc = {
    doc: ["// wasm func #0: add", "// from module test"],
    name: "f_0",
    params: [],
    result: Unit,
    body: [Return(None)],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: add\n// from module test\n///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
}

///|
test "printer: abort message and string literal escaping" {
  assert_eq(
    render_expr(Abort(Lit(MStr("wasm trap: unreachable")))),
    "  abort(\"wasm trap: unreachable\")",
  )
  // `"` `\` LF TAB CR をエスケープする。
  assert_eq(
    render_expr(Abort(Lit(MStr("a\"b\\c\nd\te\rf")))),
    "  abort(\"a\\\"b\\\\c\\nd\\te\\rf\")",
  )
  assert_eq(
    render_stmt(Let("v_0", Lit(MStr("x\"y")))),
    "  let v_0 = \"x\\\"y\"",
  )
}

///|
/// ルート統合テスト（root `ssa_wbtest.mbt`）の golden と同一の関数。
/// プリンタ出力の形式をここで凍結する。
test "printer: golden add/mul function (root integration contract)" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int)],
    result: Int,
    body: [
      Let("v_2", Bin(Add, Var("p_0"), Var("p_1"))),
      Let("v_3", Lit(MI32(5))),
      Let("v_4", Bin(Mul, Var("v_2"), Var("v_3"))),
      Return(Some(Var("v_4"))),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  let v_3 = 5\n  let v_4 = v_2 * v_3\n  return v_4\n}\n",
  )
}

///|
fn build_deterministic_func() -> MFunc {
  {
    doc: ["// wasm func #0: f"],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int)],
    result: Int,
    body: [
      Let("v_2", Bin(Add, Var("p_0"), Var("p_1"))),
      Let("v_3", Lit(MI32(5))),
      Let("v_4", Bin(Mul, Var("v_2"), Var("v_3"))),
      Return(Some(Var("v_4"))),
    ],
  }
}

///|
test "printer: deterministic output" {
  let a = print_func(build_deterministic_func())
  let b = print_func(build_deterministic_func())
  assert_eq(a, b)
  // 末尾は改行 1 個だけ（余分な空行を出さない）。
  assert_true(a.has_suffix("}\n"))
  assert_false(a.has_suffix("\n\n"))
}

///|
test "printer: let mut declarations" {
  // 1 文に複数 bind を持てる。1 bind = 1 行で宣言順に描画する。
  assert_eq(
    render_stmt(LetMut([{ name: "l_1", ty: Int, expr: Lit(MI32(0)), }])),
    "  let mut l_1 : Int = 0",
  )
  assert_eq(
    render_stmt(
      LetMut([
        { name: "l_2", ty: Int64, expr: Lit(MI64(0L)), },
        { name: "l_3", ty: Int, expr: Lit(MI32(0)), },
      ]),
    ),
    "  let mut l_2 : Int64 = 0L",
  )
  // 空の LetMut は行を出さない（決定論的）。
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [LetMut([]), Return(None)],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
  // 宣言 + 代入 + return の並び。
  let g : MFunc = {
    doc: [],
    name: "f_1",
    params: [("p_0", Int)],
    result: Int,
    body: [
      LetMut([
        { name: "l_0", ty: Int, expr: Var("p_0"), },
        { name: "l_1", ty: Int, expr: Lit(MI32(0)), },
      ]),
      Assign(Var("l_0"), Bin(Add, Var("l_0"), Var("p_0"))),
      Return(Some(Var("l_0"))),
    ],
  }
  assert_eq(
    print_func(g),
    "///|\npub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let mut l_0 : Int = p_0\n  let mut l_1 : Int = 0\n  l_0 = l_0 + p_0\n  return l_0\n}\n",
  )
}

///|
test "printer: assignment statements" {
  assert_eq(render_stmt(Assign(Var("l_1"), Var("v_2"))), "  l_1 = v_2")
  assert_eq(render_stmt(Assign(Var("l_1"), Lit(MI32(0)))), "  l_1 = 0")
  assert_eq(
    render_stmt(
      Assign(Var("l_0"), Call(Var("@rt.i32_div_s"), [Var("v_1"), Var("v_2")])),
    ),
    "  l_0 = @rt.i32_div_s(v_1, v_2)",
  )
  // 代入は 2 スペースインデントを保つ。
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [
      LetMut([{ name: "l_1", ty: Int, expr: Lit(MI32(0)), }]),
      Assign(Var("l_1"), Lit(MI32(7))),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  let mut l_1 : Int = 0\n  l_1 = 7\n}\n",
  )
}

///|
test "printer: value-returning if expression" {
  // Select の lower: `let v = if <cond> { <a> } else { <b> }`。
  assert_eq(
    render_stmt(
      Let("v_0", If(Bin(Ne, Var("v_1"), Lit(MI32(0))), Var("v_2"), Var("v_3"))),
    ),
    "  let v_0 = if v_1 != 0 { v_2 } else { v_3 }",
  )
  // return 直下では括弧を付けない。
  assert_eq(
    render_stmt(Return(Some(If(Var("p_0"), Lit(MI32(1)), Lit(MI32(2)))))),
    "  return if p_0 { 1 } else { 2 }",
  )
  // 二項演算のオペランド位置では保守的に括弧で包む。
  assert_eq(
    render_expr(
      Bin(
        Add,
        If(Bin(Ne, Var("v_0"), Lit(MI32(0))), Var("v_1"), Var("v_2")),
        Var("p_0"),
      ),
    ),
    "  (if v_0 != 0 { v_1 } else { v_2 }) + p_0",
  )
}

///|
test "printer: free function call expressions" {
  // 除算 Runtime ヘルパ。callee は識別子パスを `Var` で渡す。
  assert_eq(
    render_stmt(
      Let("v_2", Call(Var("@rt.i32_div_s"), [Var("v_0"), Var("v_1")])),
    ),
    "  let v_2 = @rt.i32_div_s(v_0, v_1)",
  )
  assert_eq(
    render_expr(Call(Var("@rt.i64_div_u"), [Var("p_0"), Lit(MI64(2L))])),
    "  @rt.i64_div_u(p_0, 2L)",
  )
  // 0 引数・入れ子呼び出し・引数位置の負数。
  assert_eq(render_expr(Call(Var("f"), [])), "  f()")
  assert_eq(
    render_expr(Call(Var("@rt.i32_div_s"), [Call(Var("g"), []), Lit(MI32(-1))])),
    "  @rt.i32_div_s(g(), -1)",
  )
}

///|
test "printer: comparison operator precedence" {
  // 比較は加減より弱い。比較を算術のオペランドに置くときは括弧を付ける。
  assert_eq(
    render_expr(Bin(Ne, Bin(Add, Var("p_0"), Var("p_1")), Lit(MI32(0)))),
    "  p_0 + p_1 != 0",
  )
  assert_eq(
    render_expr(Bin(Add, Bin(Ne, Var("p_0"), Lit(MI32(0))), Var("p_2"))),
    "  (p_0 != 0) + p_2",
  )
}

///|
test "printer: Ref type is rendered as MoonBit Ref[T]" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Ref(Int))],
    result: Unit,
    body: [Return(None)],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Ref[Int]) -> Unit {\n  return\n}\n",
  )
}

///|
test "printer: phase 2a statements are deterministic" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int)],
    result: Int,
    body: [
      LetMut([{ name: "l_0", ty: Int, expr: Var("p_0"), }]),
      Let(
        "v_1",
        If(Bin(Ne, Var("p_0"), Lit(MI32(0))), Lit(MI32(1)), Lit(MI32(2))),
      ),
      Assign(Var("l_0"), Call(Var("@rt.i32_div_s"), [Var("v_1"), Var("p_0")])),
      Return(Some(Var("l_0"))),
    ],
  }
  let a = print_func(f)
  let b = print_func(f)
  assert_eq(a, b)
  assert_true(a.has_suffix("}\n"))
  assert_false(a.has_suffix("\n\n"))
}

///|
/// Phase 3: ラベル付きブロック / ラベル付き while / break / continue。
/// ラベルは AST では基底名で保持し、Printer が `~` を付けて描画する。
test "printer: labeled block and labeled while" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int)],
    result: Int,
    body: [
      LabeledBlock("b0", [
        If(Bin(Ne, Var("p_0"), Lit(MI32(0))), [Expr(Break("b0", None))], []),
        Let("v_0", Lit(MI32(7))),
      ]),
      LabeledWhile("l1", [
        If(Bin(Ne, Var("p_0"), Lit(MI32(0))), [Expr(Continue("l1"))], []),
        Expr(Break("l1", None)),
      ]),
      Return(Some(Lit(MI32(0)))),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  b0~: {\n    if p_0 != 0 {\n      break b0~\n    } else {\n    }\n    let v_0 = 7\n  }\n  l1~: while true {\n    if p_0 != 0 {\n      continue l1~\n    } else {\n    }\n    break l1~\n  }\n  return 0\n}\n",
  )
  let a = print_func(f)
  let b = print_func(f)
  assert_eq(a, b)
}

///|
/// Phase 3: 多値ブロックの値返し break（`break lbl~ (<expr>)`）。
test "printer: value-carrying break" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int)],
    result: Int,
    body: [
      Let("v_0", Tuple([Var("p_0"), Lit(MI32(1))])),
      LabeledBlock("b0", [
        If(
          Bin(Ne, Var("p_0"), Lit(MI32(0))),
          [Expr(Break("b0", Some(Tuple([Var("p_0"), Lit(MI32(2))]))))],
          [Expr(Break("b0", None))],
        ),
      ]),
      Return(Some(Lit(MI32(0)))),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_0 = (p_0, 1)\n  b0~: {\n    if p_0 != 0 {\n      break b0~ (p_0, 2)\n    } else {\n      break b0~\n    }\n  }\n  return 0\n}\n",
  )
}

///|
/// Phase 3: 文 if / while / タプル式 / Field / Index / MethodCall。
test "printer: statement if, while, tuple, field, index and method call" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int64)],
    result: Tuple([Int, Int64]),
    body: [
      If(
        Bin(Ne, Var("p_0"), Lit(MI32(0))),
        [Return(Some(Tuple([Var("p_0"), Var("p_1")])))],
        [
          While(Bin(Ne, Var("p_0"), Lit(MI32(0))), [Expr(Call(Var("step"), []))]),
        ],
      ),
      Return(Some(Tuple([Lit(MI32(0)), Lit(MI64(1L))]))),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int64) -> (Int, Int64) {\n  if p_0 != 0 {\n    return (p_0, p_1)\n  } else {\n    while p_0 != 0 {\n      step()\n    }\n  }\n  return (0, 1L)\n}\n",
  )
  // Field / Index / MethodCall の原子性と最小括弧。
  assert_eq(render_expr(Field(Var("p_0"), "x")), "  p_0.x")
  assert_eq(
    render_expr(Field(Bin(Add, Var("p_0"), Var("p_1")), "x")),
    "  (p_0 + p_1).x",
  )
  assert_eq(
    render_expr(Bin(Add, Field(Var("p_0"), "x"), Var("p_1"))),
    "  p_0.x + p_1",
  )
  assert_eq(
    render_expr(Index(Var("a"), Bin(Add, Var("i"), Lit(MI32(1))))),
    "  a[i + 1]",
  )
  assert_eq(
    render_expr(Index(Field(Var("p_0"), "buf"), Var("i"))),
    "  p_0.buf[i]",
  )
  assert_eq(
    render_expr(MethodCall(Var("rt"), "mem_read", [Var("a"), Lit(MI32(4))])),
    "  rt.mem_read(a, 4)",
  )
  assert_eq(
    render_expr(MethodCall(Bin(Add, Var("p_0"), Var("p_1")), "f", [])),
    "  (p_0 + p_1).f()",
  )
  // タプルは式文としても原子的に描画できる。
  assert_eq(
    render_stmt(Let("v_0", Tuple([Var("p_0"), Var("p_1")]))),
    "  let v_0 = (p_0, p_1)",
  )
  // 0 要素タプルは Unit リテラル相当として `()`。
  assert_eq(render_expr(Tuple([])), "  ()")
}

///|
/// Phase 3: break/continue は文位置でのみ描画可能（式の子では明示 abort）。
test "printer: break and continue render in statement position" {
  assert_eq(render_expr(Break("b0", None)), "  break b0~")
  assert_eq(render_expr(Continue("l0")), "  continue l0~")
  assert_eq(render_stmt(Expr(Break("b0", Some(Lit(MI32(3)))))), "  break b0~ 3")
}

///|
/// Phase 4: 論理演算子の優先順位（`&` > `^` > `|`）。
test "printer phase 4: bitwise operator precedence" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  let p2 : MExpr = Var("p_2")
  // 左子が強い結合なら括弧なし。右子が弱い結合なら括弧を付ける。
  assert_eq(render_expr(Bin(And, p0, Bin(Or, p1, p2))), "  p_0 & (p_1 | p_2)")
  assert_eq(render_expr(Bin(Or, Bin(And, p0, p1), p2)), "  p_0 & p_1 | p_2")
  assert_eq(
    render_expr(Bin(Xor, Bin(And, p0, p1), Bin(Or, p1, p2))),
    "  p_0 & p_1 ^ (p_1 | p_2)",
  )
  assert_eq(render_expr(Bin(And, Bin(Xor, p0, p1), p2)), "  (p_0 ^ p_1) & p_2")
  // 右子が同一優先順位なら保守的に括弧を付ける。
  assert_eq(render_expr(Bin(And, p0, Bin(And, p1, p2))), "  p_0 & (p_1 & p_2)")
  assert_eq(render_expr(Bin(Xor, p0, Bin(Xor, p1, p2))), "  p_0 ^ (p_1 ^ p_2)")
  assert_eq(render_expr(Bin(Or, p0, Bin(Or, p1, p2))), "  p_0 | (p_1 | p_2)")
}

///|
/// Phase 4: 除算・剰余・シフトの優先順位（乗除 > 加減 > シフト）。
test "printer phase 4: div/rem/shift precedence" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  let p2 : MExpr = Var("p_2")
  assert_eq(render_expr(Bin(Div, Bin(Mul, p0, p1), p2)), "  p_0 * p_1 / p_2")
  assert_eq(render_expr(Bin(Div, p0, Bin(Add, p1, p2))), "  p_0 / (p_1 + p_2)")
  assert_eq(render_expr(Bin(Rem, Bin(Add, p0, p1), p2)), "  (p_0 + p_1) % p_2")
  assert_eq(render_expr(Bin(Rem, p0, Bin(Rem, p1, p2))), "  p_0 % (p_1 % p_2)")
  // シフトは加減より弱い。
  assert_eq(render_expr(Bin(Shl, Bin(Add, p0, p1), p2)), "  p_0 + p_1 << p_2")
  // 加減はシフトより強いので、右子の加算は括弧なしで正しく結合する
  // （MoonBit は演算子族の混在に警告を出すが、lower は混在式を生成しない）。
  assert_eq(render_expr(Bin(ShrS, p0, Bin(Add, p1, p2))), "  p_0 >> p_1 + p_2")
  assert_eq(
    render_expr(Bin(Shl, p0, Bin(Shl, p1, p2))),
    "  p_0 << (p_1 << p_2)",
  )
  // シフトはビット論理より強い。
  assert_eq(render_expr(Bin(And, Bin(Shl, p0, p1), p2)), "  p_0 << p_1 & p_2")
  assert_eq(render_expr(Bin(Shl, p0, Bin(And, p1, p2))), "  p_0 << (p_1 & p_2)")
}

///|
/// Phase 4: 論理右シフトは「符号なし再解釈 + マスク + 再解釈」の 1 命令として
/// 描画する（wasm の下位 5/6 ビットマスク込み。Legacy のインライン式と同形）。
test "printer phase 4: logical right shift rendering" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  assert_eq(
    render_expr(Bin(ShrU32, p0, p1)),
    "  (p_0.reinterpret_as_uint() >> (p_1 & 31)).reinterpret_as_int()",
  )
  assert_eq(
    render_expr(Bin(ShrU64, p0, p1)),
    "  (p_0.reinterpret_as_uint64() >> (p_1.to_int() & 63)).reinterpret_as_int64()",
  )
  // 原子式として扱うため、二項演算のオペランドでも外側の括弧は増えない。
  assert_eq(
    render_expr(Bin(Add, Bin(ShrU32, p0, p1), Var("p_2"))),
    "  (p_0.reinterpret_as_uint() >> (p_1 & 31)).reinterpret_as_int() + p_2",
  )
}

///|
/// Phase 4: 単項演算の描画（計数・eqz・符号拡張・幅変換）。
test "printer phase 4: unary op rendering" {
  let p0 : MExpr = Var("p_0")
  assert_eq(
    render_stmt(Let("v_0", Un(I32Clz, p0))),
    "  let v_0 = @rt.i32_clz(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I32Ctz, p0))),
    "  let v_0 = @rt.i32_ctz(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I32Popcnt, p0))),
    "  let v_0 = @rt.i32_popcnt(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Clz, p0))),
    "  let v_0 = @rt.i64_clz(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Ctz, p0))),
    "  let v_0 = @rt.i64_ctz(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Popcnt, p0))),
    "  let v_0 = @rt.i64_popcnt(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I32Extend8S, p0))),
    "  let v_0 = @rt.i32_extend8_s(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I32Extend16S, p0))),
    "  let v_0 = @rt.i32_extend16_s(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Extend8S, p0))),
    "  let v_0 = @rt.i64_extend8_s(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Extend16S, p0))),
    "  let v_0 = @rt.i64_extend16_s(p_0)",
  )
  assert_eq(
    render_stmt(Let("v_0", Un(I64Extend32S, p0))),
    "  let v_0 = @rt.i64_extend32_s(p_0)",
  )
  // eqz は Bool 式（比較と同じ優先順位）。
  assert_eq(render_expr(Un(I32Eqz, p0)), "  p_0 == 0")
  assert_eq(render_expr(Un(I64Eqz, p0)), "  p_0 == 0L")
  assert_eq(
    render_expr(Bin(Add, Un(I32Eqz, p0), Var("p_1"))),
    "  (p_0 == 0) + p_1",
  )
  // 幅変換はメソッド連鎖。
  assert_eq(render_expr(Un(I32WrapI64, p0)), "  p_0.to_int()")
  assert_eq(render_expr(Un(I64ExtendI32S, p0)), "  p_0.to_int64()")
  assert_eq(
    render_expr(Un(I64ExtendI32U, p0)),
    "  p_0.reinterpret_as_uint().to_uint64().reinterpret_as_int64()",
  )
  // レシーバが複合式なら括弧で包む。
  assert_eq(
    render_expr(Un(I32WrapI64, Bin(Add, Var("p_0"), Var("p_1")))),
    "  (p_0 + p_1).to_int()",
  )
  // 負のリテラルをレシーバにする場合は二重括弧にならない。
  assert_eq(render_expr(Un(I32WrapI64, Lit(MI32(-1)))), "  (-1).to_int()")
}

///|
/// Phase 4: 比較の描画（signed / unsigned、Bool 結果、`@rt.b2i` 連携）。
test "printer phase 4: comparison rendering" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  let p2 : MExpr = Var("p_2")
  assert_eq(render_expr(Cmp(I32Eq, p0, p1)), "  p_0 == p_1")
  assert_eq(render_expr(Cmp(I32Ne, p0, p1)), "  p_0 != p_1")
  assert_eq(render_expr(Cmp(I32LtS, p0, p1)), "  p_0 < p_1")
  assert_eq(render_expr(Cmp(I32GtS, p0, p1)), "  p_0 > p_1")
  assert_eq(render_expr(Cmp(I32LeS, p0, p1)), "  p_0 <= p_1")
  assert_eq(render_expr(Cmp(I32GeS, p0, p1)), "  p_0 >= p_1")
  assert_eq(
    render_expr(Cmp(I32LtU, p0, p1)),
    "  p_0.reinterpret_as_uint() < p_1.reinterpret_as_uint()",
  )
  assert_eq(
    render_expr(Cmp(I32GtU, p0, p1)),
    "  p_0.reinterpret_as_uint() > p_1.reinterpret_as_uint()",
  )
  assert_eq(
    render_expr(Cmp(I32LeU, p0, p1)),
    "  p_0.reinterpret_as_uint() <= p_1.reinterpret_as_uint()",
  )
  assert_eq(
    render_expr(Cmp(I32GeU, p0, p1)),
    "  p_0.reinterpret_as_uint() >= p_1.reinterpret_as_uint()",
  )
  assert_eq(render_expr(Cmp(I64Eq, p0, p1)), "  p_0 == p_1")
  assert_eq(render_expr(Cmp(I64LtS, p0, p1)), "  p_0 < p_1")
  assert_eq(
    render_expr(Cmp(I64LtU, p0, p1)),
    "  p_0.reinterpret_as_uint64() < p_1.reinterpret_as_uint64()",
  )
  assert_eq(
    render_expr(Cmp(I64GeU, p0, p1)),
    "  p_0.reinterpret_as_uint64() >= p_1.reinterpret_as_uint64()",
  )
  // i32 値化: `@rt.b2i(<cmp>)`。
  assert_eq(
    render_stmt(Let("v_2", Call(Var("@rt.b2i"), [Cmp(I32LtS, p0, p1)]))),
    "  let v_2 = @rt.b2i(p_0 < p_1)",
  )
  // 比較を二項演算のオペランドに置く場合は括弧で包む。
  assert_eq(
    render_expr(Bin(Add, Cmp(I32Eq, p0, p1), p2)),
    "  (p_0 == p_1) + p_2",
  )
  // 比較のオペランドが比較（非結合）なら括弧で包む。
  assert_eq(
    render_expr(Cmp(I32Eq, p0, Cmp(I32LtS, p1, p2))),
    "  p_0 == (p_1 < p_2)",
  )
  // 比較のオペランドが二項演算なら保守的に括弧で包む
  // （MoonBit の ambiguous_precedence 警告を避ける）。
  assert_eq(
    render_expr(Cmp(I32LtS, Bin(Add, p0, p1), p2)),
    "  (p_0 + p_1) < p_2",
  )
}

///|
/// Phase 4: Bool 型の描画と、比較結果を Bool 型の可変束縛として持つ形。
test "printer phase 4: Bool type" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Bool)],
    result: Bool,
    body: [Return(Some(Var("p_0")))],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Bool) -> Bool {\n  return p_0\n}\n",
  )
  assert_eq(
    render_stmt(
      LetMut([
        { name: "b_0", ty: Bool, expr: Cmp(I32LtS, Var("p_0"), Var("p_1")), },
      ]),
    ),
    "  let mut b_0 : Bool = p_0 < p_1",
  )
}

///|
/// Phase 4: 新しいノードを含む AST の描画が決定的であること。
test "printer phase 4: deterministic rendering" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int), ("p_2", Int64)],
    result: Int,
    body: [
      Let("v_3", Bin(And, Bin(Shl, Var("p_0"), Var("p_1")), Var("p_0"))),
      Let("v_4", Cmp(I32LtU, Var("v_3"), Var("p_1"))),
      Let("v_5", Call(Var("@rt.b2i"), [Var("v_4")])),
      Let("v_6", Un(I32Popcnt, Var("v_5"))),
      Let("v_7", Bin(ShrU64, Var("p_2"), Var("p_2"))),
      Return(Some(Bin(Add, Var("v_6"), Var("p_0")))),
    ],
  }
  let a = print_func(f)
  let b = print_func(f)
  assert_eq(a, b)
  assert_true(a.has_suffix("}\n"))
  assert_false(a.has_suffix("\n\n"))
}
