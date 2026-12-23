///|
/// Pretty Printer の whitebox テスト。
/// 決定性・優先順位・最小括弧・負数・i64・Unit・タプル型・エスケープ・
/// 1 行シグネチャ（生成フォーマット契約）・golden を固定する。
/// Phase 2a で `let mut` / 代入 / 値返し if / 呼び出し式 / 比較演算子を追加。
/// Phase 6 で f32/f64 のビット保持リテラル・二項・単項・比較・変換の golden を追加。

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
/// Phase 11: 式復元が `Bin(Ne, Bin(And, ...), 0)` を描画しても MoonBit の
/// 実際の優先順位（比較 > ビット演算）に合わせて括弧を付ける。
test "printer: bitwise operand of a comparison is parenthesized" {
  assert_eq(
    render_stmt(
      Let("v_0", Bin(Ne, Bin(And, Var("v_2"), Lit(MI32(1))), Lit(MI32(0)))),
    ),
    "  let v_0 = (v_2 & 1) != 0",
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
  // 数値リテラルのレシーバは `11.to_int64()` が Double リテラルとして
  // 字句解析されないよう常に括弧で包む（demand-i64 の inline 定数）。
  assert_eq(
    render_expr(MethodCall(Lit(MI32(11)), "to_int64", [])),
    "  (11).to_int64()",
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

///|
/// SIMD S1: `V128` 型は builtin の型名をそのまま描画する。
test "printer: V128 type name" {
  let f : MFunc = {
    doc: [],
    name: "f_0",
    params: [("p_0", V128)],
    result: V128,
    body: [Return(Some(Var("p_0")))],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n  return p_0\n}\n",
  )
  // `let mut` の型注釈でも `V128` を描画できる。
  assert_eq(
    render_stmt(
      LetMut([{ name: "l_0", ty: V128, expr: Lit(V128Bits(0L, 0L)), }]),
    ),
    "  let mut l_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)",
  )
}

///|
/// SIMD S1: `v128.const` の 16 バイトは `@simd.i32x4_const` の 4 個の
/// UInt32 lane へ LE 順（w0=bits[31:0], w1=bits[63:32], w2=bits[95:64],
/// w3=bits[127:96]）で分解し、小文字 16 進 8 桁で決定論的に描画する。
test "printer: v128.const renders four little-endian UInt32 lanes" {
  assert_eq(
    render_stmt(Let("v_0", Lit(V128Bits(0L, 0L)))),
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)",
  )
  assert_eq(
    render_stmt(
      Let("v_1", Lit(V128Bits(0x0123456789abcdefL, 0xfedcba9876543210L))),
    ),
    "  let v_1 = @simd.i32x4_const(0x89abcdef, 0x01234567, 0x76543210, 0xfedcba98)",
  )
  // 符号付き Int64 の全ビット 1 でも下位 32bit を符号に影響されず取り出す。
  assert_eq(
    render_stmt(Let("v_2", Lit(V128Bits(-1L, 0L)))),
    "  let v_2 = @simd.i32x4_const(0xffffffff, 0xffffffff, 0x00000000, 0x00000000)",
  )
  // 負の hi ワード（最上位ビットセット）とゼロの混在。
  assert_eq(
    render_stmt(Let("v_3", Lit(V128Bits(0L, -1L)))),
    "  let v_3 = @simd.i32x4_const(0x00000000, 0x00000000, 0xffffffff, 0xffffffff)",
  )
  // 上位桁のゼロ埋め。
  assert_eq(
    render_stmt(Let("v_4", Lit(V128Bits(0x0000000fL, 0x00000001L)))),
    "  let v_4 = @simd.i32x4_const(0x0000000f, 0x00000000, 0x00000001, 0x00000000)",
  )
  // Int64 の最上位ビットのみが立つ lo（算術シフトでも w1 が正しく取れる）。
  assert_eq(
    render_stmt(Let("v_5", Lit(V128Bits(-9223372036854775808L, 0L)))),
    "  let v_5 = @simd.i32x4_const(0x00000000, 0x80000000, 0x00000000, 0x00000000)",
  )
}

///|
/// SIMD S1: `v128.xor` は中置演算子ではなく `@simd.v128_xor` の呼び出しとして
/// 原子的に描画する。`i32x4.extract_lane` は lane 即値つき呼び出し + UInt32 →
/// Int のビット再解釈 `reinterpret_as_int()` で描画する。
test "printer: v128.xor and i32x4.extract_lane render as simd calls" {
  let v0 : MExpr = Var("v_0")
  let v1 : MExpr = Var("v_1")
  assert_eq(
    render_stmt(Let("v_2", Bin(V128Xor, v0, v1))),
    "  let v_2 = @simd.v128_xor(v_0, v_1)",
  )
  // extract の引数に xor を直接入れても括弧は不要（呼び出しは原子式）。
  assert_eq(
    render_expr(SimdExtract(I32x4, Bin(V128Xor, v0, v1), 3)),
    "  @simd.i32x4_extract_lane(@simd.v128_xor(v_0, v_1), 3).reinterpret_as_int()",
  )
  // extract の結果は原子式として算術のオペランドに置ける。
  assert_eq(
    render_expr(Bin(Add, SimdExtract(I32x4, v0, 0), Lit(MI32(1)))),
    "  @simd.i32x4_extract_lane(v_0, 0).reinterpret_as_int() + 1",
  )
  assert_eq(
    render_expr(Bin(Sub, Lit(MI32(1)), SimdExtract(I32x4, v0, 2))),
    "  1 - @simd.i32x4_extract_lane(v_0, 2).reinterpret_as_int()",
  )
  // xor のオペランドが複合式（値返し if）でも呼び出し引数内なら括弧は不要。
  assert_eq(
    render_expr(Bin(V128Xor, If(Bin(Ne, Var("p_0"), Lit(MI32(0))), v0, v1), v0)),
    "  @simd.v128_xor(if p_0 != 0 { v_0 } else { v_1 }, v_0)",
  )
  // 左結合の xor の入れ子は引数としてそのまま渡す。
  assert_eq(
    render_expr(Bin(V128Xor, Bin(V128Xor, v0, v1), v0)),
    "  @simd.v128_xor(@simd.v128_xor(v_0, v_1), v_0)",
  )
  // lane 0..3 を即値で描画する（範囲検査は lower の契約）。
  for lane in [0, 1, 2, 3] {
    assert_eq(
      render_expr(SimdExtract(I32x4, v0, lane)),
      "  @simd.i32x4_extract_lane(v_0, \{lane}).reinterpret_as_int()",
    )
  }
  // 同一 AST から常に同一文字列（決定性）。
  let expr : MExpr = SimdExtract(I32x4, Bin(V128Xor, v0, v1), 1)
  assert_eq(render_expr(expr), render_expr(expr))
}

///|
/// SIMD S2: extract の 6 形状（i8x16_s/u, i16x8_s/u, i32x4, i64x2）が、
/// 形状ごとの実 API 名と戻り値の再解釈（UInt32→Int / UInt64→Int64）で
/// 描画されることを固定する。
test "printer: extract_lane shapes render the signed/unsigned API and result type" {
  let v : MExpr = Var("v_0")
  assert_eq(
    render_expr(SimdExtract(I8x16S, v, 3)),
    "  @simd.i8x16_extract_lane_s(v_0, 3).reinterpret_as_int()",
  )
  assert_eq(
    render_expr(SimdExtract(I8x16U, v, 15)),
    "  @simd.i8x16_extract_lane_u(v_0, 15).reinterpret_as_int()",
  )
  assert_eq(
    render_expr(SimdExtract(I16x8S, v, 0)),
    "  @simd.i16x8_extract_lane_s(v_0, 0).reinterpret_as_int()",
  )
  assert_eq(
    render_expr(SimdExtract(I16x8U, v, 7)),
    "  @simd.i16x8_extract_lane_u(v_0, 7).reinterpret_as_int()",
  )
  assert_eq(
    render_expr(SimdExtract(I32x4, v, 2)),
    "  @simd.i32x4_extract_lane(v_0, 2).reinterpret_as_int()",
  )
  // i64x2 だけは UInt64 → Int64 の再解釈。
  assert_eq(
    render_expr(SimdExtract(I64x2, v, 1)),
    "  @simd.i64x2_extract_lane(v_0, 1).reinterpret_as_int64()",
  )
}

///|
/// SIMD S2: replace_lane は i32 系を `reinterpret_as_uint`、i64x2 を
/// `reinterpret_as_uint64` でビット再解釈して渡す（API の引数型に一致）。
test "printer: replace_lane reinterprets the replacement to UInt32/UInt64" {
  let v : MExpr = Var("v_0")
  let x : MExpr = Var("p_1")
  assert_eq(
    render_expr(SimdReplace(I8x16, v, x, 4)),
    "  @simd.i8x16_replace_lane(v_0, p_1.reinterpret_as_uint(), 4)",
  )
  assert_eq(
    render_expr(SimdReplace(I16x8, v, x, 7)),
    "  @simd.i16x8_replace_lane(v_0, p_1.reinterpret_as_uint(), 7)",
  )
  assert_eq(
    render_expr(SimdReplace(I32x4, v, x, 3)),
    "  @simd.i32x4_replace_lane(v_0, p_1.reinterpret_as_uint(), 3)",
  )
  let y : MExpr = Var("p_2")
  assert_eq(
    render_expr(SimdReplace(I64x2, v, y, 1)),
    "  @simd.i64x2_replace_lane(v_0, p_2.reinterpret_as_uint64(), 1)",
  )
  // 数値リテラルはメソッドレシーバとして括弧で包む（`5.reinterpret...` の
  // 解釈揺れを避ける）。
  assert_eq(
    render_expr(SimdReplace(I32x4, v, Lit(MI32(5)), 0)),
    "  @simd.i32x4_replace_lane(v_0, (5).reinterpret_as_uint(), 0)",
  )
}

///|
/// SIMD S2: splat は lane 幅の引数型（Byte / UInt16 / UInt32 / UInt64）へ
/// 切り詰め・ビット再解釈してから渡す。
test "printer: splat converts the scalar to the lane argument type" {
  let x : MExpr = Var("p_0")
  let y : MExpr = Var("p_1")
  assert_eq(
    render_expr(SimdSplat(I8x16, x)),
    "  @simd.i8x16_splat(p_0.to_byte())",
  )
  assert_eq(
    render_expr(SimdSplat(I16x8, x)),
    "  @simd.i16x8_splat(p_0.to_uint16())",
  )
  assert_eq(
    render_expr(SimdSplat(I32x4, x)),
    "  @simd.i32x4_splat(p_0.reinterpret_as_uint())",
  )
  assert_eq(
    render_expr(SimdSplat(I64x2, y)),
    "  @simd.i64x2_splat(p_1.reinterpret_as_uint64())",
  )
}

///|
/// SIMD S2: bitmask は Int32（= Int）をそのまま返し、all_true / any_true は
/// Bool 式として描画する。Bool→i32 は lower が `@rt.b2i` で行う。
test "printer: bitmask / all_true / any_true render as simd calls" {
  let v : MExpr = Var("v_0")
  assert_eq(render_expr(SimdBitmask(I8x16, v)), "  @simd.i8x16_bitmask(v_0)")
  assert_eq(render_expr(SimdBitmask(I16x8, v)), "  @simd.i16x8_bitmask(v_0)")
  assert_eq(render_expr(SimdBitmask(I32x4, v)), "  @simd.i32x4_bitmask(v_0)")
  assert_eq(render_expr(SimdBitmask(I64x2, v)), "  @simd.i64x2_bitmask(v_0)")
  assert_eq(render_expr(SimdAllTrue(I8x16, v)), "  @simd.i8x16_all_true(v_0)")
  assert_eq(render_expr(SimdAllTrue(I16x8, v)), "  @simd.i16x8_all_true(v_0)")
  assert_eq(render_expr(SimdAllTrue(I32x4, v)), "  @simd.i32x4_all_true(v_0)")
  assert_eq(render_expr(SimdAllTrue(I64x2, v)), "  @simd.i64x2_all_true(v_0)")
  assert_eq(render_expr(SimdAnyTrue(v)), "  @simd.v128_any_true(v_0)")
  // Bool 式は `@rt.b2i(...)` の引数としてそのまま置ける（lower の生成形）。
  assert_eq(
    render_expr(Call(Var("@rt.b2i"), [SimdAnyTrue(v)])),
    "  @rt.b2i(@simd.v128_any_true(v_0))",
  )
  assert_eq(
    render_expr(Call(Var("@rt.b2i"), [SimdAllTrue(I8x16, v)])),
    "  @rt.b2i(@simd.i8x16_all_true(v_0))",
  )
}

///|
/// SIMD S2: lane 演算の結果をオペランドに置く場合も、呼び出しは原子式として
/// 括弧なしで描画される（bitmask は Int として算術に参加できる）。
test "printer: lane results are atomic operands" {
  let v : MExpr = Var("v_0")
  assert_eq(
    render_expr(Bin(Add, SimdBitmask(I8x16, v), Lit(MI32(1)))),
    "  @simd.i8x16_bitmask(v_0) + 1",
  )
  assert_eq(
    render_expr(SimdSplat(I32x4, SimdBitmask(I16x8, v))),
    "  @simd.i32x4_splat(@simd.i16x8_bitmask(v_0).reinterpret_as_uint())",
  )
  // v128 の select（値返し if）を splat の入力にはできないが、
  // replace の v128 オペランドには置ける（lower の select 経路と同じ形）。
  assert_eq(
    render_expr(
      SimdReplace(
        I32x4,
        If(Bin(Ne, Var("p_0"), Lit(MI32(0))), v, Var("v_1")),
        Var("p_1"),
        2,
      ),
    ),
    "  @simd.i32x4_replace_lane(if p_0 != 0 { v_0 } else { v_1 }, p_1.reinterpret_as_uint(), 2)",
  )
}

///|
/// Phase 6: f32/f64 定数はビット復元で描画する。NaN payload・-0.0・非正規化数
/// を失わないよう、浮動小数点の十進リテラルへ変換しない（design §7.3）。
/// f32 は Legacy `F32Const` と同じ `Float::reinterpret_from_int(<bits>)`、
/// f64 は Legacy `F64Const` と同じ `(<bits>L).reinterpret_as_double()`。
test "printer: float literals restore bits (NaN payload and -0.0)" {
  // +0.0 / 1.0 / -0.0 / qNaN (payload 0x1) の f32 ビット。
  assert_eq(
    render_stmt(Let("v_0", Lit(MF32Bits(0)))),
    "  let v_0 = Float::reinterpret_from_int(0)",
  )
  assert_eq(
    render_stmt(Let("v_1", Lit(MF32Bits(1065353216)))),
    "  let v_1 = Float::reinterpret_from_int(1065353216)",
  )
  assert_eq(
    render_stmt(Let("v_2", Lit(MF32Bits(-2147483648)))),
    "  let v_2 = Float::reinterpret_from_int(-2147483648)",
  )
  assert_eq(
    render_stmt(Let("v_3", Lit(MF32Bits(2143289345)))),
    "  let v_3 = Float::reinterpret_from_int(2143289345)",
  )
  // +0.0 / -0.0 / qNaN (payload 0x1) の f64 ビット。
  assert_eq(
    render_stmt(Let("v_4", Lit(MF64Bits(0L)))),
    "  let v_4 = (0L).reinterpret_as_double()",
  )
  assert_eq(
    render_stmt(Let("v_5", Lit(MF64Bits(-9223372036854775808L)))),
    "  let v_5 = (-9223372036854775808L).reinterpret_as_double()",
  )
  assert_eq(
    render_stmt(Let("v_6", Lit(MF64Bits(9221120237041090561L)))),
    "  let v_6 = (9221120237041090561L).reinterpret_as_double()",
  )
  // 定数は 2 回描画しても同一（決定性）。
  let lit = Lit(MF64Bits(4607182418800017408L))
  assert_eq(render_expr(lit), render_expr(lit))
}

///|
/// Phase 6: f32/f64 の二項算術は Legacy と同じ中置式・rt ヘルパ呼び出しで描画する。
test "printer: float binary arithmetic and rt helpers" {
  let a : MExpr = Var("p_0")
  let b : MExpr = Var("p_1")
  assert_eq(render_expr(Bin(F32Add, a, b)), "  (p_0 + p_1)")
  assert_eq(render_expr(Bin(F32Sub, a, b)), "  (p_0 - p_1)")
  assert_eq(render_expr(Bin(F32Mul, a, b)), "  (p_0 * p_1)")
  assert_eq(render_expr(Bin(F32Div, a, b)), "  (p_0 / p_1)")
  assert_eq(render_expr(Bin(F64Add, a, b)), "  (p_0 + p_1)")
  assert_eq(render_expr(Bin(F64Sub, a, b)), "  (p_0 - p_1)")
  assert_eq(render_expr(Bin(F64Mul, a, b)), "  (p_0 * p_1)")
  assert_eq(render_expr(Bin(F64Div, a, b)), "  (p_0 / p_1)")
  // min/max/copysign は wasm の NaN・符号付きゼロ規則を持つ rt ヘルパ。
  assert_eq(render_expr(Bin(F32Min, a, b)), "  @rt.f32_min(p_0, p_1)")
  assert_eq(render_expr(Bin(F32Max, a, b)), "  @rt.f32_max(p_0, p_1)")
  assert_eq(render_expr(Bin(F32Copysign, a, b)), "  @rt.f32_copysign(p_0, p_1)")
  assert_eq(render_expr(Bin(F64Min, a, b)), "  @rt.f64_min(p_0, p_1)")
  assert_eq(render_expr(Bin(F64Max, a, b)), "  @rt.f64_max(p_0, p_1)")
  assert_eq(render_expr(Bin(F64Copysign, a, b)), "  @rt.f64_copysign(p_0, p_1)")
}

///|
/// Phase 6: float 二項式の優先順位・最小括弧は整数と同じ表に従う。
test "printer: float binary precedence and parentheses" {
  let a : MExpr = Var("p_0")
  let b : MExpr = Var("p_1")
  let c : MExpr = Var("p_2")
  assert_eq(
    render_expr(Bin(F32Mul, Bin(F32Add, a, b), c)),
    "  ((p_0 + p_1) * p_2)",
  )
  assert_eq(
    render_expr(Bin(F32Sub, a, Bin(F32Add, b, c))),
    "  (p_0 - (p_1 + p_2))",
  )
  assert_eq(
    render_expr(Bin(F64Add, a, Bin(F64Add, b, c))),
    "  (p_0 + (p_1 + p_2))",
  )
  // 定数は原子式としてそのままオペランドに置ける。
  assert_eq(
    render_expr(Bin(F32Mul, Lit(MF32Bits(1065353216)), a)),
    "  (Float::reinterpret_from_int(1065353216) * p_0)",
  )
  // rt ヘルパ呼び出しは原子式（外側の括弧を付けない）。
  assert_eq(
    render_expr(Bin(F32Mul, Bin(F32Min, a, b), c)),
    "  (@rt.f32_min(p_0, p_1) * p_2)",
  )
}

///|
/// Phase 6: f32/f64 の単項算術。ceil/floor/trunc は f32 だけ f64 経由
/// （Legacy と同じ）。sqrt は受容式を括弧で包んでメソッド連鎖にする。
test "printer: float unary arithmetic matches the legacy forms" {
  let a : MExpr = Var("p_0")
  assert_eq(render_expr(Un(F32Abs, a)), "  @rt.f32_abs(p_0)")
  assert_eq(render_expr(Un(F32Neg, a)), "  @rt.f32_neg(p_0)")
  assert_eq(render_expr(Un(F32Nearest, a)), "  @rt.f32_nearest(p_0)")
  assert_eq(
    render_expr(Un(F32Ceil, a)),
    "  Float::from_double(@rt.f64_ceil(p_0.to_double()))",
  )
  assert_eq(
    render_expr(Un(F32Floor, a)),
    "  Float::from_double(@rt.f64_floor(p_0.to_double()))",
  )
  assert_eq(
    render_expr(Un(F32Trunc, a)),
    "  Float::from_double(@rt.f64_trunc(p_0.to_double()))",
  )
  assert_eq(render_expr(Un(F32Sqrt, a)), "  p_0.sqrt()")
  assert_eq(render_expr(Un(F64Abs, a)), "  @rt.f64_abs(p_0)")
  assert_eq(render_expr(Un(F64Neg, a)), "  @rt.f64_neg(p_0)")
  assert_eq(render_expr(Un(F64Nearest, a)), "  @rt.f64_nearest(p_0)")
  assert_eq(render_expr(Un(F64Ceil, a)), "  @rt.f64_ceil(p_0)")
  assert_eq(render_expr(Un(F64Floor, a)), "  @rt.f64_floor(p_0)")
  assert_eq(render_expr(Un(F64Trunc, a)), "  @rt.f64_trunc(p_0)")
  assert_eq(render_expr(Un(F64Sqrt, a)), "  p_0.sqrt()")
  // 複合式のレシーバは括弧で包む（`(p_0 + p_1).sqrt()`）。
  assert_eq(
    render_expr(Un(F32Sqrt, Bin(F32Add, a, Var("p_1")))),
    "  (p_0 + p_1).sqrt()",
  )
  assert_eq(
    render_expr(Un(F64Ceil, Bin(F64Mul, a, Var("p_1")))),
    "  @rt.f64_ceil((p_0 * p_1))",
  )
}

///|
/// Phase 6: 整数→float 変換（ties-to-even）と float→整数 trunc（trap は rt）。
/// Legacy と同じヘルパ名・メソッド名を使う。
test "printer: float conversions and trunc" {
  let a : MExpr = Var("p_0")
  assert_eq(render_expr(Un(F32ConvertI32S, a)), "  Float::from_int(p_0)")
  assert_eq(render_expr(Un(F32ConvertI32U, a)), "  @rt.f32_convert_i32_u(p_0)")
  assert_eq(render_expr(Un(F32ConvertI64S, a)), "  @rt.f32_convert_i64_s(p_0)")
  assert_eq(render_expr(Un(F32ConvertI64U, a)), "  @rt.f32_convert_i64_u(p_0)")
  assert_eq(render_expr(Un(F64ConvertI32S, a)), "  p_0.to_double()")
  assert_eq(render_expr(Un(F64ConvertI32U, a)), "  @rt.f64_convert_i32_u(p_0)")
  assert_eq(render_expr(Un(F64ConvertI64S, a)), "  p_0.to_double()")
  assert_eq(render_expr(Un(F64ConvertI64U, a)), "  @rt.f64_convert_i64_u(p_0)")
  assert_eq(
    render_expr(Un(I32TruncF32S, a)),
    "  @rt.i32_trunc_f64_s(p_0.to_double())",
  )
  assert_eq(
    render_expr(Un(I32TruncF32U, a)),
    "  @rt.i32_trunc_f64_u(p_0.to_double())",
  )
  assert_eq(render_expr(Un(I32TruncF64S, a)), "  @rt.i32_trunc_f64_s(p_0)")
  assert_eq(render_expr(Un(I32TruncF64U, a)), "  @rt.i32_trunc_f64_u(p_0)")
  assert_eq(
    render_expr(Un(I64TruncF32S, a)),
    "  @rt.i64_trunc_f64_s(p_0.to_double())",
  )
  assert_eq(
    render_expr(Un(I64TruncF32U, a)),
    "  @rt.i64_trunc_f64_u(p_0.to_double())",
  )
  assert_eq(render_expr(Un(I64TruncF64S, a)), "  @rt.i64_trunc_f64_s(p_0)")
  assert_eq(render_expr(Un(I64TruncF64U, a)), "  @rt.i64_trunc_f64_u(p_0)")
  // promote/demote と reinterpret（幅不変のビット再解釈）。
  assert_eq(render_expr(Un(F32DemoteF64, a)), "  Float::from_double(p_0)")
  assert_eq(render_expr(Un(F64PromoteF32, a)), "  p_0.to_double()")
  assert_eq(render_expr(Un(I32ReinterpretF32, a)), "  p_0.reinterpret_as_int()")
  assert_eq(
    render_expr(Un(I64ReinterpretF64, a)),
    "  p_0.reinterpret_as_int64()",
  )
  assert_eq(
    render_expr(Un(F32ReinterpretI32, a)),
    "  Float::reinterpret_from_int(p_0)",
  )
  assert_eq(
    render_expr(Un(F64ReinterpretI64, a)),
    "  p_0.reinterpret_as_double()",
  )
  // 複合式のレシーバ。
  assert_eq(
    render_expr(Un(I32ReinterpretF32, Un(F64PromoteF32, a))),
    "  p_0.to_double().reinterpret_as_int()",
  )
}

///|
/// Phase 6: float 比較は IEEE 準拠の中置式（Bool）。i32 0/1 化は lower が
/// `@rt.b2i(...)` で行う（Legacy と同じ経路）。
test "printer: float comparisons and b2i wrapping" {
  let a : MExpr = Var("p_0")
  let b : MExpr = Var("p_1")
  assert_eq(render_expr(Cmp(F32Eq, a, b)), "  p_0 == p_1")
  assert_eq(render_expr(Cmp(F32Ne, a, b)), "  p_0 != p_1")
  assert_eq(render_expr(Cmp(F32Lt, a, b)), "  p_0 < p_1")
  assert_eq(render_expr(Cmp(F32Gt, a, b)), "  p_0 > p_1")
  assert_eq(render_expr(Cmp(F32Le, a, b)), "  p_0 <= p_1")
  assert_eq(render_expr(Cmp(F32Ge, a, b)), "  p_0 >= p_1")
  assert_eq(render_expr(Cmp(F64Eq, a, b)), "  p_0 == p_1")
  assert_eq(render_expr(Cmp(F64Ne, a, b)), "  p_0 != p_1")
  assert_eq(render_expr(Cmp(F64Lt, a, b)), "  p_0 < p_1")
  assert_eq(render_expr(Cmp(F64Gt, a, b)), "  p_0 > p_1")
  assert_eq(render_expr(Cmp(F64Le, a, b)), "  p_0 <= p_1")
  assert_eq(render_expr(Cmp(F64Ge, a, b)), "  p_0 >= p_1")
  assert_eq(
    render_expr(Call(Var("@rt.b2i"), [Cmp(F32Lt, a, b)])),
    "  @rt.b2i(p_0 < p_1)",
  )
  // 比較オペランドの二項式は保守的に括弧で包む（整数比較と同じ）。
  assert_eq(
    render_expr(Cmp(F64Lt, Bin(F64Add, a, b), Var("p_2"))),
    "  (p_0 + p_1) < p_2",
  )
}

///|
/// Phase 6: float 関数全体の golden。シグネチャは Legacy と同一の
/// `pub fn f_0(rt : @rt.Runtime, p_0 : Float, ...)` 形式を保つ。
test "printer: float function golden" {
  let add : MFunc = {
    doc: ["// wasm func #0: add"],
    name: "f_0",
    params: [("p_0", Float), ("p_1", Float)],
    result: Float,
    body: [
      Let("v_2", Bin(F32Add, Var("p_0"), Var("p_1"))),
      Return(Some(Var("v_2"))),
    ],
  }
  assert_eq(
    print_func(add),
    "// wasm func #0: add\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Float, p_1 : Float) -> Float {\n  let v_2 = (p_0 + p_1)\n  return v_2\n}\n",
  )
  let mixed : MFunc = {
    doc: [],
    name: "f_1",
    params: [("p_0", Double), ("p_1", Int)],
    result: Int,
    body: [
      Let(
        "v_2",
        Call(Var("@rt.b2i"), [
          Cmp(F64Lt, Var("p_0"), Un(F64ConvertI32S, Var("p_1"))),
        ]),
      ),
      Let("v_3", Un(I32TruncF32S, Un(F32DemoteF64, Var("p_0")))),
      Let("v_4", Bin(F32Mul, Var("v_3"), Lit(MF32Bits(0)))),
      Return(Some(Var("v_2"))),
    ],
  }
  assert_eq(
    print_func(mixed),
    "///|\npub fn f_1(rt : @rt.Runtime, p_0 : Double, p_1 : Int) -> Int {\n  let v_2 = @rt.b2i(p_0 < p_1.to_double())\n  let v_3 = @rt.i32_trunc_f64_s(Float::from_double(p_0).to_double())\n  let v_4 = (v_3 * Float::reinterpret_from_int(0))\n  return v_2\n}\n",
  )
}

///|
/// Phase 7-memory-1: メモリアクセスの即値テスト補助。`align` は log2 指数、
/// `offset` は u32 ビット保持。
fn memarg(align : Int32, offset : Int32) -> MMemArg {
  { align, offset, addr_mode: AddrMemAddr, check_mode: AccessChecked, }
}

///|
/// Phase 7-memory-1: 基本 load 14 命令の golden。メソッド名・括弧・
/// `@rt.mem_addr(addr, offset)` の形を Legacy `emit_mem_load` と一致させる。
test "printer: phase7-memory-1 load 14 forms" {
  let addr : MExpr = Var("v_0")
  let ma = memarg(2, 4)
  assert_eq(
    render_expr(MemLoad(I32, ma, addr)),
    "  rt.mem.load_i32(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64, ma, addr)),
    "  rt.mem.load_i64(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(F32, ma, addr)),
    "  rt.mem.load_f32(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(F64, ma, addr)),
    "  rt.mem.load_f64(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I32S8, ma, addr)),
    "  rt.mem.load_i8_s(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I32U8, ma, addr)),
    "  rt.mem.load_i8_u(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I32S16, ma, addr)),
    "  rt.mem.load_i16_s(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I32U16, ma, addr)),
    "  rt.mem.load_i16_u(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64S8, ma, addr)),
    "  rt.mem.load_i64_8_s(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64U8, ma, addr)),
    "  rt.mem.load_i64_8_u(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64S16, ma, addr)),
    "  rt.mem.load_i64_16_s(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64U16, ma, addr)),
    "  rt.mem.load_i64_16_u(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64S32, ma, addr)),
    "  rt.mem.load_i64_32_s(@rt.mem_addr(v_0, 4))",
  )
  assert_eq(
    render_expr(MemLoad(I64U32, ma, addr)),
    "  rt.mem.load_i64_32_u(@rt.mem_addr(v_0, 4))",
  )
}

///|
/// Phase 7-memory-1: 基本 store 9 命令の golden。i64 の sub-width store は
/// Legacy `emit_mem_store` と同じ `.to_int()`（下位 32bit truncate）を付ける。
/// アドレスは常に値より先に描画する（評価順は MoonBit の左→右）。
test "printer: phase7-memory-1 store 9 forms and sub-width truncation" {
  let addr : MExpr = Var("v_0")
  let value : MExpr = Var("v_1")
  let ma = memarg(2, 8)
  assert_eq(
    render_expr(MemStore(I32, ma, addr, value)),
    "  rt.mem.store_i32(@rt.mem_addr(v_0, 8), v_1)",
  )
  assert_eq(
    render_expr(MemStore(I64, ma, addr, value)),
    "  rt.mem.store_i64(@rt.mem_addr(v_0, 8), v_1)",
  )
  assert_eq(
    render_expr(MemStore(F32, ma, addr, value)),
    "  rt.mem.store_f32(@rt.mem_addr(v_0, 8), v_1)",
  )
  assert_eq(
    render_expr(MemStore(F64, ma, addr, value)),
    "  rt.mem.store_f64(@rt.mem_addr(v_0, 8), v_1)",
  )
  // i32.store8/16 は値が Int のため truncate を付けない。
  assert_eq(
    render_expr(MemStore(I32_8, ma, addr, value)),
    "  rt.mem.store_8(@rt.mem_addr(v_0, 8), v_1)",
  )
  assert_eq(
    render_expr(MemStore(I32_16, ma, addr, value)),
    "  rt.mem.store_16(@rt.mem_addr(v_0, 8), v_1)",
  )
  // i64.store8/16/32 は Int64 → Int の下位 32bit truncate。
  assert_eq(
    render_expr(MemStore(I64_8, ma, addr, value)),
    "  rt.mem.store_8(@rt.mem_addr(v_0, 8), v_1.to_int())",
  )
  assert_eq(
    render_expr(MemStore(I64_16, ma, addr, value)),
    "  rt.mem.store_16(@rt.mem_addr(v_0, 8), v_1.to_int())",
  )
  assert_eq(
    render_expr(MemStore(I64_32, ma, addr, value)),
    "  rt.mem.store_i32(@rt.mem_addr(v_0, 8), v_1.to_int())",
  )
  // 式復元で store 値に Bin/If が展開されても `.to_int()` のレシーバとして括弧で包む。
  assert_eq(
    render_expr(MemStore(I64_8, ma, addr, Bin(Add, Var("p_1"), Var("p_2")))),
    "  rt.mem.store_8(@rt.mem_addr(v_0, 8), (p_1 + p_2).to_int())",
  )
  assert_eq(
    render_expr(
      MemStore(
        I64_16,
        ma,
        addr,
        If(Bin(Ne, Var("p_0"), Lit(MI32(0))), Var("p_1"), Var("p_2")),
      ),
    ),
    "  rt.mem.store_16(@rt.mem_addr(v_0, 8), (if p_0 != 0 { p_1 } else { p_2 }).to_int())",
  )
}

///|
/// Phase 7-memory-1: offset の描画。offset は u32 ビットを保持した Int32 を
/// Legacy と同じ符号付き十進で出す（0xFFFFFFFF は -1）。offset 0 でも
/// `@rt.mem_addr` を残す（Legacy の `emit_addr_opt` は省略するが意味は同じ）。
test "printer: phase7-memory-1 offset rendering keeps mem_addr" {
  let addr : MExpr = Var("v_0")
  assert_eq(
    render_expr(MemLoad(I32, memarg(2, 0), addr)),
    "  rt.mem.load_i32(@rt.mem_addr(v_0, 0))",
  )
  assert_eq(
    render_expr(MemLoad(I32, memarg(2, 65535), addr)),
    "  rt.mem.load_i32(@rt.mem_addr(v_0, 65535))",
  )
  // 0x7FFFFFFF（Int の最大値）はそのまま。
  assert_eq(
    render_expr(MemLoad(I32, memarg(2, 2147483647), addr)),
    "  rt.mem.load_i32(@rt.mem_addr(v_0, 2147483647))",
  )
  // 0xFFFFFFFF は u32 ビット保持の Int32 -1 として描画する。
  assert_eq(
    render_expr(MemLoad(I32, memarg(2, -1), addr)),
    "  rt.mem.load_i32(@rt.mem_addr(v_0, -1))",
  )
  assert_eq(
    render_expr(MemStore(I32, memarg(2, -1), addr, Var("v_1"))),
    "  rt.mem.store_i32(@rt.mem_addr(v_0, -1), v_1)",
  )
  // offset 0x80000000 は u32 ビット保持の Int32 最小値。
  assert_eq(
    render_expr(MemLoad(I64U32, memarg(2, -2147483648), addr)),
    "  rt.mem.load_i64_32_u(@rt.mem_addr(v_0, -2147483648))",
  )
}

///|
/// Phase 7-memory-1: align は実行時効果を持たないため Printer は描画しない。
/// 同じ offset なら align が変わっても出力は同一。
test "printer: phase7-memory-1 align is not rendered" {
  let addr : MExpr = Var("v_0")
  let expected = "  rt.mem.load_i64(@rt.mem_addr(v_0, 12))"
  assert_eq(render_expr(MemLoad(I64, memarg(0, 12), addr)), expected)
  assert_eq(render_expr(MemLoad(I64, memarg(1, 12), addr)), expected)
  assert_eq(render_expr(MemLoad(I64, memarg(3, 12), addr)), expected)
  let se = "  rt.mem.store_16(@rt.mem_addr(v_0, 12), v_1)"
  assert_eq(render_expr(MemStore(I32_16, memarg(1, 12), addr, Var("v_1"))), se)
  assert_eq(render_expr(MemStore(I32_16, memarg(2, 12), addr, Var("v_1"))), se)
  // offset 0 でも mem_addr を残し、align を文字列に混ぜない。
  let s = render_expr(MemStore(I32, memarg(0, 0), addr, Var("v_1")))
  assert_eq(s, "  rt.mem.store_i32(@rt.mem_addr(v_0, 0), v_1)")
  assert_eq(s.contains("align"), false)
}

///|
/// Phase 7-memory-1: store の式はアドレスが値より先に現れる（Wasm の
/// スタック順。MoonBit の関数引数は左→右評価）。複合アドレス式も
/// `mem_addr` の第 1 引数として括弧なしで埋め込まれる。
test "printer: phase7-memory-1 store evaluates address before value" {
  let addr : MExpr = Bin(Add, Var("p_0"), Var("p_1"))
  assert_eq(
    render_expr(MemStore(I64_32, memarg(3, 16), addr, Var("p_2"))),
    "  rt.mem.store_i32(@rt.mem_addr(p_0 + p_1, 16), p_2.to_int())",
  )
  // 値が別 load でも、文字列上も評価上も addr が先。
  let nested_load : MExpr = MemLoad(I32, memarg(2, 4), Var("p_3"))
  assert_eq(
    render_expr(MemStore(I32, memarg(2, 8), addr, nested_load)),
    "  rt.mem.store_i32(@rt.mem_addr(p_0 + p_1, 8), rt.mem.load_i32(@rt.mem_addr(p_3, 4)))",
  )
  // load のアドレス式も mem_addr の第 1 引数として描画する。
  assert_eq(
    render_expr(MemLoad(F64, memarg(3, 24), Bin(Mul, Var("p_0"), Var("p_1")))),
    "  rt.mem.load_f64(@rt.mem_addr(p_0 * p_1, 24))",
  )
}

///|
/// Phase 7-memory-1: 未使用 load（`let _ = ...`）と式文 store の描画。
/// load は may_trap のため lower は結果未使用でも文を残す。
test "printer: phase7-memory-1 unused load and store statements" {
  assert_eq(
    render_stmt(Let("_", MemLoad(I32, memarg(2, 0), Var("p_0")))),
    "  let _ = rt.mem.load_i32(@rt.mem_addr(p_0, 0))",
  )
  assert_eq(
    render_stmt(Expr(MemStore(I32, memarg(2, 4), Var("p_0"), Lit(MI32(7))))),
    "  rt.mem.store_i32(@rt.mem_addr(p_0, 4), 7)",
  )
  // load の結果を算術で使う（原子的な式として最小括弧）。
  assert_eq(
    render_expr(Bin(Add, MemLoad(I32, memarg(2, 0), Var("p_0")), Lit(MI32(1)))),
    "  rt.mem.load_i32(@rt.mem_addr(p_0, 0)) + 1",
  )
}

///|
/// Phase 7-memory-1: load/store を含む関数全体の golden。store は文、
/// load は let 束縛として描画され、評価順と生成形が固定される。
test "printer: phase7-memory-1 function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: mem"],
    name: "f_0",
    params: [("p_0", Int), ("p_1", Int64)],
    result: Int,
    body: [
      Let("v_2", MemLoad(I32, memarg(2, 8), Var("p_0"))),
      Expr(MemStore(I64, memarg(3, 16), Var("p_0"), Var("p_1"))),
      Expr(MemStore(I32_8, memarg(0, 0), Var("p_0"), Var("v_2"))),
      Return(Some(Var("v_2"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: mem\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int64) -> Int {\n  let v_2 = rt.mem.load_i32(@rt.mem_addr(p_0, 8))\n  rt.mem.store_i64(@rt.mem_addr(p_0, 16), p_1)\n  rt.mem.store_8(@rt.mem_addr(p_0, 0), v_2)\n  return v_2\n}\n",
  )
}

///|
/// SIMD S3a: `v128.load` / `v128.store` の生成形（確定）。
/// - `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)))`
/// - `@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)), value)`
/// SIMD S7b で v128 メモリ式のデータ引数を関数先頭束縛
/// `_w2m_mem_data`（lower が `let [mut] _w2m_mem_data = rt.mem.data` を出す）
/// に変更した。`check_v128` / `@rt.mem_addr` は従来どおり残る。
/// 16B 幅の境界検査は `Memory::check_v128`（rt 側）が行い、Printer は
/// データ配列 → 検査済みアドレス → 値の順に引数を並べる。
test "printer: simd-s3a v128 load/store forms" {
  let addr : MExpr = Var("v_0")
  let value : MExpr = Var("v_1")
  let ma = memarg(4, 4)
  assert_eq(
    render_expr(MemLoad(V128, ma, addr)),
    "  @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 4)))",
  )
  assert_eq(
    render_expr(MemStore(V128, ma, addr, value)),
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 4)), v_1)",
  )
  // store の値は V128 のまま渡す（`.to_int()` 等の truncate を付けない）。
  assert_eq(
    render_expr(MemStore(V128, memarg(4, 0), addr, Var("v_2"))),
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 0)), v_2)",
  )
}

///|
/// SIMD S3a: offset は Index 7 と同じく u32 ビット保持の Int32 を符号付き
/// 十進で描画し、offset 0 でも `@rt.mem_addr` を残す。align は実行時効果を
/// 持たないため描画しない（16B の実際の境界は check_v128 が検査する）。
test "printer: simd-s3a v128 offset and align rendering" {
  let addr : MExpr = Var("v_0")
  assert_eq(
    render_expr(MemLoad(V128, memarg(4, 0), addr)),
    "  @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 0)))",
  )
  assert_eq(
    render_expr(MemLoad(V128, memarg(4, 65535), addr)),
    "  @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 65535)))",
  )
  // 0xFFFFFFFF は u32 ビット保持の Int32 -1 として描画する。
  assert_eq(
    render_expr(MemStore(V128, memarg(4, -1), addr, Var("v_1"))),
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, -1)), v_1)",
  )
  let s = render_expr(MemLoad(V128, memarg(0, 12), addr))
  assert_eq(s, render_expr(MemLoad(V128, memarg(4, 12), addr)))
  assert_eq(s.contains("align"), false)
}

///|
/// SIMD S3a: store はアドレスが値より先に現れる（Wasm のスタック順。
/// MoonBit の関数引数は左→右評価）。複合アドレス式・複合値式も括弧の
/// 付与規則どおりに埋め込まれる。
test "printer: simd-s3a store evaluates address before v128 value" {
  let addr : MExpr = Bin(Add, Var("p_0"), Var("p_1"))
  assert_eq(
    render_expr(
      MemStore(V128, memarg(4, 8), addr, SimdSplat(I32x4, Var("p_2"))),
    ),
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0 + p_1, 8)), @simd.i32x4_splat(p_2.reinterpret_as_uint()))",
  )
  // load は原子的な呼び出し式として、他の @simd 呼び出しの引数に置ける。
  let load_expr : MExpr = MemLoad(V128, memarg(4, 0), Var("p_0"))
  assert_eq(
    render_expr(Call(Var("@simd.v128_xor"), [load_expr, Var("v_1")])),
    "  @simd.v128_xor(@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0))), v_1)",
  )
}

///|
/// SIMD S3a: 未使用 load（`let _ = ...`）と式文 store の描画。load/store は
/// may_trap のため lower は結果未使用でも文を残す。
test "printer: simd-s3a unused load and store statements" {
  assert_eq(
    render_stmt(Let("_", MemLoad(V128, memarg(4, 0), Var("p_0")))),
    "  let _ = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))",
  )
  assert_eq(
    render_stmt(Expr(MemStore(V128, memarg(4, 16), Var("p_0"), Var("v_1")))),
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 16)), v_1)",
  )
}

///|
/// SIMD S3a: v128 load/store を含む関数全体の golden。v128 の引数・戻り値は
/// `V128` 型として描画され、store は文・load は let 束縛になる。SIMD S7b で
/// lower が関数先頭に出す `let _w2m_mem_data = rt.mem.data` の束縛を含む形を
/// 固定する（v128 メモリ式は `_w2m_mem_data` を参照する）。
test "printer: simd-s3a function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: v128mem"],
    name: "f_0",
    params: [("p_0", Int), ("p_1", V128)],
    result: V128,
    body: [
      Let("_w2m_mem_data", Field(Field(Var("rt"), "mem"), "data")),
      Let("v_2", MemLoad(V128, memarg(4, 0), Var("p_0"))),
      Expr(MemStore(V128, memarg(4, 16), Var("p_0"), Var("v_2"))),
      Return(Some(Var("v_2"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: v128mem\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 0)))\n  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(p_0, 16)), v_2)\n  return v_2\n}\n",
  )
}

///|
/// SIMD S3b: 拡張 load 6 / splat 4 / zero 2 の 12 命令の生成形（確定）。
/// 実 API 名と `check_bytes` に渡す幅は wasm 仕様どおり（拡張 load は 6 命令
/// すべて 8B、splat は 1/2/4/8B、zero は 4/8B）。align は実行時効果を持たず
/// 描画しない。
test "printer: simd-s3b load/splat/zero forms" {
  let addr : MExpr = Var("v_0")
  let ma = memarg(2, 4)
  let cases : Array[(MMemLoadKind, String, Int32)] = [
    (V128Load8x8S, "v128_load8x8_s", 8),
    (V128Load8x8U, "v128_load8x8_u", 8),
    (V128Load16x4S, "v128_load16x4_s", 8),
    (V128Load16x4U, "v128_load16x4_u", 8),
    (V128Load32x2S, "v128_load32x2_s", 8),
    (V128Load32x2U, "v128_load32x2_u", 8),
    (V128Load8Splat, "v128_load8_splat", 1),
    (V128Load16Splat, "v128_load16_splat", 2),
    (V128Load32Splat, "v128_load32_splat", 4),
    (V128Load64Splat, "v128_load64_splat", 8),
    (V128Load32Zero, "v128_load32_zero", 4),
    (V128Load64Zero, "v128_load64_zero", 8),
  ]
  for entry in cases {
    let (kind, api, width) = entry
    let expected = "  @simd." +
      api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 4), " +
      width.to_string() +
      "))"
    assert_eq(render_expr(MemLoad(kind, ma, addr)), expected)
  }
}

///|
/// SIMD S3b: 拡張 load / splat / zero の offset と align。offset は u32 ビット
/// 保持の Int32 を符号付き十進で描画し、offset 0 でも `mem_addr` を残す。
/// align が違っても出力は同一。
test "printer: simd-s3b load offset and align rendering" {
  let addr : MExpr = Var("v_0")
  assert_eq(
    render_expr(MemLoad(V128Load8x8S, memarg(0, 0), addr)),
    "  @simd.v128_load8x8_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 8))",
  )
  assert_eq(
    render_expr(MemLoad(V128Load64Zero, memarg(3, 65535), addr)),
    "  @simd.v128_load64_zero(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 65535), 8))",
  )
  // 0xFFFFFFFF は u32 ビット保持の Int32 -1 として描画する。
  assert_eq(
    render_expr(MemLoad(V128Load32Splat, memarg(2, -1), addr)),
    "  @simd.v128_load32_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, -1), 4))",
  )
  let s = render_expr(MemLoad(V128Load16x4U, memarg(0, 12), addr))
  assert_eq(s, render_expr(MemLoad(V128Load16x4U, memarg(3, 12), addr)))
  assert_eq(s.contains("align"), false)
}

///|
/// SIMD S3b: lane load 4 命令と lane store 4 命令の生成形（確定）。
/// 実 API の引数順は bytes → offset → value → lane。lane 範囲は幅ごとに
/// 16/8/4/2 で、境界（0 と最大 lane）も描画できる。
test "printer: simd-s3b lane load/store forms" {
  let addr : MExpr = Var("v_0")
  let vec : MExpr = Var("v_1")
  let cases : Array[(MMemLaneKind, String, String, Int32, Int32)] = [
    (Lane8, "v128_load8_lane", "v128_store8_lane", 1, 16),
    (Lane16, "v128_load16_lane", "v128_store16_lane", 2, 8),
    (Lane32, "v128_load32_lane", "v128_store32_lane", 4, 4),
    (Lane64, "v128_load64_lane", "v128_store64_lane", 8, 2),
  ]
  for entry in cases {
    let (kind, load_api, store_api, width, count) = entry
    let ma = memarg(3, 8)
    let lane = count - 1
    let expected_load = "  @simd." +
      load_api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 8), " +
      width.to_string() +
      "), v_1, " +
      lane.to_string() +
      ")"
    assert_eq(
      render_expr(MemLoadLane(kind, ma, lane, addr, vec)),
      expected_load,
    )
    let expected_store = "  @simd." +
      store_api +
      "(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 8), " +
      width.to_string() +
      "), v_1, " +
      lane.to_string() +
      ")"
    assert_eq(
      render_expr(MemStoreLane(kind, ma, lane, addr, vec)),
      expected_store,
    )
  }
  // lane 0 と offset 0 でも mem_addr / check_bytes を残す。
  assert_eq(
    render_expr(MemLoadLane(Lane8, memarg(0, 0), 0, addr, vec)),
    "  @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 1), v_1, 0)",
  )
  // offset は u32 ビット保持の Int32 -1 をそのまま描画する。
  assert_eq(
    render_expr(MemStoreLane(Lane64, memarg(3, -1), 1, addr, vec)),
    "  @simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, -1), 8), v_1, 1)",
  )
  // align が違っても生成形は同一。
  let s = render_expr(MemLoadLane(Lane32, memarg(0, 16), 2, addr, vec))
  assert_eq(s, render_expr(MemLoadLane(Lane32, memarg(2, 16), 2, addr, vec)))
  assert_eq(s.contains("align"), false)
}

///|
/// SIMD S3b: lane load / lane store の評価順。生成式は
/// `@simd.<api>(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>), vec, lane)`
/// で、addr が現れてから vec、最後に lane 即値が現れる。複合アドレス式・
/// 複合ベクタ式も括弧の付与規則どおりに埋め込まれる。
test "printer: simd-s3b lane evaluation order is addr then vec then lane" {
  let addr : MExpr = Bin(Add, Var("p_0"), Var("p_1"))
  let vec : MExpr = SimdSplat(I32x4, Var("p_2"))
  assert_eq(
    render_expr(MemLoadLane(Lane16, memarg(1, 4), 2, addr, vec)),
    "  @simd.v128_load16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0 + p_1, 4), 2), @simd.i32x4_splat(p_2.reinterpret_as_uint()), 2)",
  )
  assert_eq(
    render_expr(MemStoreLane(Lane32, memarg(2, 8), 3, addr, vec)),
    "  @simd.v128_store32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0 + p_1, 8), 4), @simd.i32x4_splat(p_2.reinterpret_as_uint()), 3)",
  )
  // 複合 addr の検査式が vec の式より先に現れる。
  let s = render_expr(MemLoadLane(Lane8, memarg(0, 0), 1, addr, vec))
  let addr_pos = s.find("@rt.mem_addr(p_0 + p_1, 0)").unwrap()
  let vec_pos = s.find("@simd.i32x4_splat(p_2.reinterpret_as_uint())").unwrap()
  let lane_pos = s.find("reinterpret_as_uint()), 1)").unwrap()
  assert_true(addr_pos < vec_pos)
  assert_true(vec_pos < lane_pos)
}

///|
/// SIMD S3b: 未使用 load は `let _ = ...`、lane store は式文で描画される
/// （lower は may_trap のため文を残す）。
test "printer: simd-s3b unused load and lane store statements" {
  assert_eq(
    render_stmt(Let("_", MemLoad(V128Load8x8U, memarg(3, 0), Var("p_0")))),
    "  let _ = @simd.v128_load8x8_u(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 8))",
  )
  assert_eq(
    render_stmt(
      Expr(MemStoreLane(Lane32, memarg(2, 16), 1, Var("p_0"), Var("v_2"))),
    ),
    "  @simd.v128_store32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 16), 4), v_2, 1)",
  )
}

///|
/// SIMD S3b: 20 命令を含む関数全体の golden。V128 の load は let 束縛、
/// lane store は式文、戻り値は `V128` 型として描画される。SIMD S7b の関数
/// 先頭束縛 `let _w2m_mem_data = rt.mem.data` を含む形を固定する。
test "printer: simd-s3b function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simdmem2"],
    name: "f_0",
    params: [("p_0", Int), ("p_1", V128)],
    result: V128,
    body: [
      Let("_w2m_mem_data", Field(Field(Var("rt"), "mem"), "data")),
      Let("v_2", MemLoad(V128Load16x4S, memarg(3, 4), Var("p_0"))),
      Let("v_3", MemLoadLane(Lane8, memarg(0, 0), 5, Var("p_0"), Var("p_1"))),
      Expr(MemStoreLane(Lane64, memarg(3, 8), 1, Var("p_0"), Var("v_3"))),
      Return(Some(Var("v_2"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdmem2\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : V128) -> V128 {\n  let _w2m_mem_data = rt.mem.data\n  let v_2 = @simd.v128_load16x4_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 4), 8))\n  let v_3 = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 0), 1), p_1, 5)\n  @simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(p_0, 8), 8), v_3, 1)\n  return v_2\n}\n",
  )
}

///|
/// SIMD S4a: v128 の論理 5 命令（not/and/andnot/or/swizzle）は、中置演算子を
/// 持たないため実 API 名そのままの `@simd.*` 呼び出しとして描画する。
/// and/or だけ末尾アンダースコア付き（`v128_and_` / `v128_or_`）。
test "printer: simd-s4a logical ops render real API names" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  assert_eq(render_expr(Un(V128Not, a)), "  @simd.v128_not(v_0)")
  assert_eq(render_expr(Bin(V128And, a, b)), "  @simd.v128_and_(v_0, v_1)")
  assert_eq(render_expr(Bin(V128AndNot, a, b)), "  @simd.v128_andnot(v_0, v_1)")
  assert_eq(render_expr(Bin(V128Or, a, b)), "  @simd.v128_or_(v_0, v_1)")
  assert_eq(
    render_expr(Bin(I8x16Swizzle, a, b)),
    "  @simd.i8x16_swizzle(v_0, v_1)",
  )
  // 呼び出しは原子式。入れ子でも外側括弧は付かない。
  assert_eq(
    render_expr(Un(V128Not, Bin(V128And, a, b))),
    "  @simd.v128_not(@simd.v128_and_(v_0, v_1))",
  )
  assert_eq(
    render_expr(Bin(V128Or, Bin(V128AndNot, a, b), Un(V128Not, a))),
    "  @simd.v128_or_(@simd.v128_andnot(v_0, v_1), @simd.v128_not(v_0))",
  )
  // 決定性。
  let e : MExpr = Bin(V128Or, Un(V128Not, a), Bin(V128And, a, b))
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4a: bitselect は 3 引数。Wasm のスタック順（a, b, c=mask）をそのまま
/// `@simd.v128_bitselect(a, b, mask)` へ描画し、評価順は a → b → mask。
/// 実 API の意味は `(a & mask) | (b & ~mask)`。
test "printer: simd-s4a bitselect keeps a, b, mask order" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let mask : MExpr = Var("v_2")
  assert_eq(
    render_expr(SimdBitselect(a, b, mask)),
    "  @simd.v128_bitselect(v_0, v_1, v_2)",
  )
  // 3 引数すべてが複合呼び出しでも、呼び出し引数内なので括弧は付かない。
  assert_eq(
    render_expr(
      SimdBitselect(
        Bin(V128And, a, b),
        Un(V128Not, b),
        Bin(I8x16Swizzle, a, mask),
      ),
    ),
    "  @simd.v128_bitselect(@simd.v128_and_(v_0, v_1), @simd.v128_not(v_1), @simd.i8x16_swizzle(v_0, v_2))",
  )
  // 文字列上の出現順が a → b → mask であることを固定する。
  let s = render_expr(
    SimdBitselect(Bin(V128And, a, b), Un(V128Not, b), Var("v_3")),
  )
  let a_pos = s.find("@simd.v128_and_(v_0, v_1)").unwrap()
  let b_pos = s.find("@simd.v128_not(v_1)").unwrap()
  let mask_pos = s.find("v_3").unwrap()
  assert_true(a_pos < b_pos)
  assert_true(b_pos < mask_pos)
}

///|
/// SIMD S4a: shuffle は 16 個の Int32 lane 即値をカンマ区切りで描画する。
/// 0..15 が a、16..31 が b を選び、境界 lane（0/15/16/31）もそのまま出る。
test "printer: simd-s4a shuffle renders 16 lane immediates" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  // 全 lane が a 側（0..15）。
  assert_eq(
    render_expr(
      SimdShuffle([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], a, b),
    ),
    "  @simd.i8x16_shuffle(v_0, v_1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)",
  )
  // 全 lane が b 側（16..31）。
  assert_eq(
    render_expr(
      SimdShuffle(
        [16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31],
        a,
        b,
      ),
    ),
    "  @simd.i8x16_shuffle(v_0, v_1, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31)",
  )
  // 境界 lane 0/15/16/31 を含む混在。
  assert_eq(
    render_expr(
      SimdShuffle(
        [0, 31, 15, 16, 17, 14, 1, 30, 2, 29, 3, 28, 4, 27, 5, 26],
        a,
        b,
      ),
    ),
    "  @simd.i8x16_shuffle(v_0, v_1, 0, 31, 15, 16, 17, 14, 1, 30, 2, 29, 3, 28, 4, 27, 5, 26)",
  )
  // lane 即値は Int32 の十進（`0L` ではない）。先頭 lane が 0 でも欠けない。
  let s = render_expr(
    SimdShuffle([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], a, b),
  )
  assert_true(s.has_prefix("  @simd.i8x16_shuffle(v_0, v_1, 0, 0, 0,"))
  assert_false(s.contains("0L"))
  // 呼び出しは原子式として extract の引数に置ける。
  assert_eq(
    render_expr(
      SimdExtract(
        I32x4,
        SimdShuffle(
          [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
          a,
          b,
        ),
        2,
      ),
    ),
    "  @simd.i32x4_extract_lane(@simd.i8x16_shuffle(v_0, v_1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15), 2).reinterpret_as_int()",
  )
}

///|
/// SIMD S4a: 7 命令を含む関数全体の golden。生成式は 1 命令 1 行の `let`。
test "printer: simd-s4a function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simdvec1"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128), ("p_2", V128)],
    result: V128,
    body: [
      Let("v_3", Un(V128Not, Var("p_0"))),
      Let("v_4", Bin(V128And, Var("p_0"), Var("p_1"))),
      Let("v_5", Bin(V128AndNot, Var("p_0"), Var("p_1"))),
      Let("v_6", Bin(V128Or, Var("v_4"), Var("v_5"))),
      Let("v_7", Bin(I8x16Swizzle, Var("p_0"), Var("p_1"))),
      Let("v_8", SimdBitselect(Var("p_0"), Var("p_1"), Var("p_2"))),
      Let(
        "v_9",
        SimdShuffle(
          [0, 31, 1, 30, 2, 29, 3, 28, 4, 27, 5, 26, 6, 25, 7, 24],
          Var("p_0"),
          Var("p_1"),
        ),
      ),
      Return(Some(Bin(V128Or, Var("v_8"), Var("v_9")))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdvec1\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : V128) -> V128 {\n  let v_3 = @simd.v128_not(p_0)\n  let v_4 = @simd.v128_and_(p_0, p_1)\n  let v_5 = @simd.v128_andnot(p_0, p_1)\n  let v_6 = @simd.v128_or_(v_4, v_5)\n  let v_7 = @simd.i8x16_swizzle(p_0, p_1)\n  let v_8 = @simd.v128_bitselect(p_0, p_1, p_2)\n  let v_9 = @simd.i8x16_shuffle(p_0, p_1, 0, 31, 1, 30, 2, 29, 3, 28, 4, 27, 5, 26, 6, 25, 7, 24)\n  return @simd.v128_or_(v_8, v_9)\n}\n",
  )
}

///|
/// SIMD S4b: i8x16 の単項 3 命令・二項 11 命令は、中置演算子を持たないため
/// 実 API 名そのままの `@simd.i8x16_*` 呼び出しとして描画する。
test "printer: simd-s4b i8x16 unary and binary forms" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let unary : Array[(MUnOp, String)] = [
    (I8x16Abs, "i8x16_abs"),
    (I8x16Neg, "i8x16_neg"),
    (I8x16Popcnt, "i8x16_popcnt"),
  ]
  for entry in unary {
    let (op, api) = entry
    assert_eq(render_expr(Un(op, a)), "  @simd." + api + "(v_0)")
  }
  let binary : Array[(MBinOp, String)] = [
    (I8x16Add, "i8x16_add"),
    (I8x16AddSatS, "i8x16_add_sat_s"),
    (I8x16AddSatU, "i8x16_add_sat_u"),
    (I8x16Sub, "i8x16_sub"),
    (I8x16SubSatS, "i8x16_sub_sat_s"),
    (I8x16SubSatU, "i8x16_sub_sat_u"),
    (I8x16MinS, "i8x16_min_s"),
    (I8x16MinU, "i8x16_min_u"),
    (I8x16MaxS, "i8x16_max_s"),
    (I8x16MaxU, "i8x16_max_u"),
    (I8x16AvgrU, "i8x16_avgr_u"),
  ]
  for entry in binary {
    let (op, api) = entry
    assert_eq(render_expr(Bin(op, a, b)), "  @simd." + api + "(v_0, v_1)")
  }
  // 呼び出しは原子式。入れ子でも外側括弧は付かず、引数順は lhs → rhs。
  assert_eq(
    render_expr(Un(I8x16Popcnt, Bin(I8x16Add, a, b))),
    "  @simd.i8x16_popcnt(@simd.i8x16_add(v_0, v_1))",
  )
  assert_eq(
    render_expr(Bin(I8x16AddSatS, Un(I8x16Neg, a), Bin(I8x16Sub, a, b))),
    "  @simd.i8x16_add_sat_s(@simd.i8x16_neg(v_0), @simd.i8x16_sub(v_0, v_1))",
  )
  // 決定性。
  let e : MExpr = Bin(I8x16AvgrU, Un(I8x16Abs, a), b)
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4b: i8x16 シフト 3 命令は `(v128, i32) -> v128`。生成形は実 API
/// `@simd.i8x16_shl(vec, shift)` / `i8x16_shr_s` / `i8x16_shr_u` で、シフト量の
/// mod 8 マスクはライブラリ実装（`shift & 7`）が行うため、呼び出し側の
/// マスクを付けず i32 値をそのまま第 2 引数に描画する。引数順は vec → shift。
test "printer: simd-s4b shift forms and count expression" {
  let v : MExpr = Var("v_0")
  let s : MExpr = Var("v_1")
  assert_eq(
    render_expr(SimdI8x16Shift(Shl, v, s)),
    "  @simd.i8x16_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI8x16Shift(ShrS, v, s)),
    "  @simd.i8x16_shr_s(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI8x16Shift(ShrU, v, s)),
    "  @simd.i8x16_shr_u(v_0, v_1)",
  )
  // shift 量は i32 の「式」として描画できる（ここでは `& 7` を明示した場合の
  // 記法確認。lower の通常形は変数 `v_1` をそのまま渡す）。
  assert_eq(
    render_expr(SimdI8x16Shift(Shl, v, Bin(And, s, Lit(MI32(7))))),
    "  @simd.i8x16_shl(v_0, v_1 & 7)",
  )
  assert_eq(
    render_expr(
      SimdI8x16Shift(ShrU, Bin(I8x16Add, v, v), Bin(Add, s, Lit(MI32(-1)))),
    ),
    "  @simd.i8x16_shr_u(@simd.i8x16_add(v_0, v_0), v_1 + (-1))",
  )
  // 呼び出しは原子式。入れ子でも外側括弧は付かない。
  assert_eq(
    render_expr(SimdI8x16Shift(ShrS, SimdI8x16Shift(Shl, v, s), s)),
    "  @simd.i8x16_shr_s(@simd.i8x16_shl(v_0, v_1), v_1)",
  )
  // 文字列上の出現順が vec → shift であることを固定する。
  let text = render_expr(
    SimdI8x16Shift(Shl, Bin(I8x16Add, v, v), Bin(And, s, Lit(MI32(7)))),
  )
  let vec_pos = text.find("@simd.i8x16_add(v_0, v_0)").unwrap()
  let shift_pos = text.find("v_1 & 7").unwrap()
  assert_true(vec_pos < shift_pos)
}

///|
/// SIMD S4b: 17 命令を含む関数全体の golden。1 命令 1 行の `let` 束縛で、
/// shift は count 変数 p_2 をそのまま第 2 引数に渡す。
test "printer: simd-s4b function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simdi8arith"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128), ("p_2", Int)],
    result: V128,
    body: [
      Let("v_3", Un(I8x16Abs, Var("p_0"))),
      Let("v_4", Un(I8x16Neg, Var("p_0"))),
      Let("v_5", Un(I8x16Popcnt, Var("p_0"))),
      Let("v_6", SimdI8x16Shift(Shl, Var("p_0"), Var("p_2"))),
      Let("v_7", SimdI8x16Shift(ShrS, Var("p_0"), Var("p_2"))),
      Let("v_8", SimdI8x16Shift(ShrU, Var("p_0"), Var("p_2"))),
      Let("v_9", Bin(I8x16Add, Var("p_0"), Var("p_1"))),
      Let("v_10", Bin(I8x16AddSatS, Var("p_0"), Var("p_1"))),
      Let("v_11", Bin(I8x16AddSatU, Var("p_0"), Var("p_1"))),
      Let("v_12", Bin(I8x16Sub, Var("p_0"), Var("p_1"))),
      Let("v_13", Bin(I8x16SubSatS, Var("p_0"), Var("p_1"))),
      Let("v_14", Bin(I8x16SubSatU, Var("p_0"), Var("p_1"))),
      Let("v_15", Bin(I8x16MinS, Var("p_0"), Var("p_1"))),
      Let("v_16", Bin(I8x16MinU, Var("p_0"), Var("p_1"))),
      Let("v_17", Bin(I8x16MaxS, Var("p_0"), Var("p_1"))),
      Let("v_18", Bin(I8x16MaxU, Var("p_0"), Var("p_1"))),
      Let("v_19", Bin(I8x16AvgrU, Var("p_0"), Var("p_1"))),
      Return(Some(Bin(I8x16Add, Var("v_9"), Var("v_19")))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdi8arith\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i8x16_abs(p_0)\n  let v_4 = @simd.i8x16_neg(p_0)\n  let v_5 = @simd.i8x16_popcnt(p_0)\n  let v_6 = @simd.i8x16_shl(p_0, p_2)\n  let v_7 = @simd.i8x16_shr_s(p_0, p_2)\n  let v_8 = @simd.i8x16_shr_u(p_0, p_2)\n  let v_9 = @simd.i8x16_add(p_0, p_1)\n  let v_10 = @simd.i8x16_add_sat_s(p_0, p_1)\n  let v_11 = @simd.i8x16_add_sat_u(p_0, p_1)\n  let v_12 = @simd.i8x16_sub(p_0, p_1)\n  let v_13 = @simd.i8x16_sub_sat_s(p_0, p_1)\n  let v_14 = @simd.i8x16_sub_sat_u(p_0, p_1)\n  let v_15 = @simd.i8x16_min_s(p_0, p_1)\n  let v_16 = @simd.i8x16_min_u(p_0, p_1)\n  let v_17 = @simd.i8x16_max_s(p_0, p_1)\n  let v_18 = @simd.i8x16_max_u(p_0, p_1)\n  let v_19 = @simd.i8x16_avgr_u(p_0, p_1)\n  return @simd.i8x16_add(v_9, v_19)\n}\n",
  )
}

///|
/// SIMD S4c: v128 整数比較 36 命令の実 API 名（`tools/simd_spec/moonbit_api.tsv`
/// の moonbit_api 列と一致）。形状・演算子・符号が variant 名で区別され、
/// 実 API 名は `@simd.<shape>_<op>`。
fn s4c_cmp_table() -> Array[(MV128CmpKind, String)] {
  [
    (I8x16Eq, "i8x16_eq"),
    (I8x16Ne, "i8x16_ne"),
    (I8x16LtS, "i8x16_lt_s"),
    (I8x16LtU, "i8x16_lt_u"),
    (I8x16GtS, "i8x16_gt_s"),
    (I8x16GtU, "i8x16_gt_u"),
    (I8x16LeS, "i8x16_le_s"),
    (I8x16LeU, "i8x16_le_u"),
    (I8x16GeS, "i8x16_ge_s"),
    (I8x16GeU, "i8x16_ge_u"),
    (I16x8Eq, "i16x8_eq"),
    (I16x8Ne, "i16x8_ne"),
    (I16x8LtS, "i16x8_lt_s"),
    (I16x8LtU, "i16x8_lt_u"),
    (I16x8GtS, "i16x8_gt_s"),
    (I16x8GtU, "i16x8_gt_u"),
    (I16x8LeS, "i16x8_le_s"),
    (I16x8LeU, "i16x8_le_u"),
    (I16x8GeS, "i16x8_ge_s"),
    (I16x8GeU, "i16x8_ge_u"),
    (I32x4Eq, "i32x4_eq"),
    (I32x4Ne, "i32x4_ne"),
    (I32x4LtS, "i32x4_lt_s"),
    (I32x4LtU, "i32x4_lt_u"),
    (I32x4GtS, "i32x4_gt_s"),
    (I32x4GtU, "i32x4_gt_u"),
    (I32x4LeS, "i32x4_le_s"),
    (I32x4LeU, "i32x4_le_u"),
    (I32x4GeS, "i32x4_ge_s"),
    (I32x4GeU, "i32x4_ge_u"),
    (I64x2Eq, "i64x2_eq"),
    (I64x2Ne, "i64x2_ne"),
    (I64x2LtS, "i64x2_lt_s"),
    (I64x2GtS, "i64x2_gt_s"),
    (I64x2LeS, "i64x2_le_s"),
    (I64x2GeS, "i64x2_ge_s"),
  ]
}

///|
/// SIMD S4c: v128 整数比較 36 命令はすべて `@simd.<api>(a, b)` の 2 引数
/// 呼び出しとして描画する。引数は a → b の順、結果は V128 のマスクのまま
/// （`@rt.b2i` / `reinterpret` 等の int 化は付けない）。36 件すべての
/// 形状・比較演算子・符号と API 名の対応を固定する。
test "printer: simd-s4c all 36 comparison forms" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let table = s4c_cmp_table()
  assert_eq(table.length(), 36)
  let seen : Map[String, Bool] = Map([])
  for entry in table {
    let (kind, api) = entry
    assert_eq(render_expr(SimdCmp(kind, a, b)), "  @simd." + api + "(v_0, v_1)")
    // 36 命令の API 名は重複しない。
    assert_true(!seen.contains(api))
    seen[api] = true
  }
  // どれも関数呼び出し 1 個で、int 化・再解釈・ラッパを持たない。
  for entry in table {
    let (kind, api) = entry
    let text = render_expr(SimdCmp(kind, a, b))
    assert_true(text == "  @simd." + api + "(v_0, v_1)")
    assert_false(text.contains("@rt.b2i"))
    assert_false(text.contains("reinterpret"))
    assert_false(text.contains("{ "))
  }
  // 引数順は a → b。複合式でも括弧は付かず、評価順が入れ替わらないことを
  // 文字列上の出現順で固定する。
  let text = render_expr(
    SimdCmp(
      I16x8LtU,
      Bin(I8x16Add, Var("p_0"), Var("p_1")),
      Un(I8x16Abs, Var("p_2")),
    ),
  )
  assert_eq(
    text, "  @simd.i16x8_lt_u(@simd.i8x16_add(p_0, p_1), @simd.i8x16_abs(p_2))",
  )
  let a_pos = text.find("@simd.i8x16_add(p_0, p_1)").unwrap()
  let b_pos = text.find("@simd.i8x16_abs(p_2)").unwrap()
  assert_true(a_pos < b_pos)
}

///|
/// SIMD S4c: 比較ノードの入れ子・v128 定数オペランド・決定性。
test "printer: simd-s4c comparison nesting and v128 const operands" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  // 比較結果（V128）をそのまま別の比較の入力にできる。呼び出しは原子式なので
  // 外側括弧は付かない。
  assert_eq(
    render_expr(SimdCmp(I32x4GeS, SimdCmp(I32x4LtS, a, b), a)),
    "  @simd.i32x4_ge_s(@simd.i32x4_lt_s(v_0, v_1), v_0)",
  )
  assert_eq(
    render_expr(Bin(V128And, SimdCmp(I8x16Eq, a, b), SimdCmp(I64x2Ne, a, b))),
    "  @simd.v128_and_(@simd.i8x16_eq(v_0, v_1), @simd.i64x2_ne(v_0, v_1))",
  )
  // v128.const は `@simd.i32x4_const(...)` として引数位置に描画される。
  assert_eq(
    render_expr(SimdCmp(I8x16Eq, Lit(V128Bits(0L, 0L)), a)),
    "  @simd.i8x16_eq(@simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000), v_0)",
  )
  // 決定性。
  let e : MExpr = SimdCmp(I64x2GeS, SimdCmp(I16x8LeU, a, b), b)
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4c: 36 命令を含む関数全体の golden。1 命令 1 行の `let` 束縛で、
/// 形状順（i8x16 → i16x8 → i32x4 → i64x2）に全 36 命令を並べる。
test "printer: simd-s4c function golden" {
  let p0 : MExpr = Var("p_0")
  let p1 : MExpr = Var("p_1")
  let f : MFunc = {
    doc: ["// wasm func #0: simdcmp"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128)],
    result: V128,
    body: [
      Let("v_2", SimdCmp(I8x16Eq, p0, p1)),
      Let("v_3", SimdCmp(I8x16Ne, p0, p1)),
      Let("v_4", SimdCmp(I8x16LtS, p0, p1)),
      Let("v_5", SimdCmp(I8x16LtU, p0, p1)),
      Let("v_6", SimdCmp(I8x16GtS, p0, p1)),
      Let("v_7", SimdCmp(I8x16GtU, p0, p1)),
      Let("v_8", SimdCmp(I8x16LeS, p0, p1)),
      Let("v_9", SimdCmp(I8x16LeU, p0, p1)),
      Let("v_10", SimdCmp(I8x16GeS, p0, p1)),
      Let("v_11", SimdCmp(I8x16GeU, p0, p1)),
      Let("v_12", SimdCmp(I16x8Eq, p0, p1)),
      Let("v_13", SimdCmp(I16x8Ne, p0, p1)),
      Let("v_14", SimdCmp(I16x8LtS, p0, p1)),
      Let("v_15", SimdCmp(I16x8LtU, p0, p1)),
      Let("v_16", SimdCmp(I16x8GtS, p0, p1)),
      Let("v_17", SimdCmp(I16x8GtU, p0, p1)),
      Let("v_18", SimdCmp(I16x8LeS, p0, p1)),
      Let("v_19", SimdCmp(I16x8LeU, p0, p1)),
      Let("v_20", SimdCmp(I16x8GeS, p0, p1)),
      Let("v_21", SimdCmp(I16x8GeU, p0, p1)),
      Let("v_22", SimdCmp(I32x4Eq, p0, p1)),
      Let("v_23", SimdCmp(I32x4Ne, p0, p1)),
      Let("v_24", SimdCmp(I32x4LtS, p0, p1)),
      Let("v_25", SimdCmp(I32x4LtU, p0, p1)),
      Let("v_26", SimdCmp(I32x4GtS, p0, p1)),
      Let("v_27", SimdCmp(I32x4GtU, p0, p1)),
      Let("v_28", SimdCmp(I32x4LeS, p0, p1)),
      Let("v_29", SimdCmp(I32x4LeU, p0, p1)),
      Let("v_30", SimdCmp(I32x4GeS, p0, p1)),
      Let("v_31", SimdCmp(I32x4GeU, p0, p1)),
      Let("v_32", SimdCmp(I64x2Eq, p0, p1)),
      Let("v_33", SimdCmp(I64x2Ne, p0, p1)),
      Let("v_34", SimdCmp(I64x2LtS, p0, p1)),
      Let("v_35", SimdCmp(I64x2GtS, p0, p1)),
      Let("v_36", SimdCmp(I64x2LeS, p0, p1)),
      Let("v_37", SimdCmp(I64x2GeS, p0, p1)),
      Return(Some(Var("v_37"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdcmp\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i8x16_eq(p_0, p_1)\n  let v_3 = @simd.i8x16_ne(p_0, p_1)\n  let v_4 = @simd.i8x16_lt_s(p_0, p_1)\n  let v_5 = @simd.i8x16_lt_u(p_0, p_1)\n  let v_6 = @simd.i8x16_gt_s(p_0, p_1)\n  let v_7 = @simd.i8x16_gt_u(p_0, p_1)\n  let v_8 = @simd.i8x16_le_s(p_0, p_1)\n  let v_9 = @simd.i8x16_le_u(p_0, p_1)\n  let v_10 = @simd.i8x16_ge_s(p_0, p_1)\n  let v_11 = @simd.i8x16_ge_u(p_0, p_1)\n  let v_12 = @simd.i16x8_eq(p_0, p_1)\n  let v_13 = @simd.i16x8_ne(p_0, p_1)\n  let v_14 = @simd.i16x8_lt_s(p_0, p_1)\n  let v_15 = @simd.i16x8_lt_u(p_0, p_1)\n  let v_16 = @simd.i16x8_gt_s(p_0, p_1)\n  let v_17 = @simd.i16x8_gt_u(p_0, p_1)\n  let v_18 = @simd.i16x8_le_s(p_0, p_1)\n  let v_19 = @simd.i16x8_le_u(p_0, p_1)\n  let v_20 = @simd.i16x8_ge_s(p_0, p_1)\n  let v_21 = @simd.i16x8_ge_u(p_0, p_1)\n  let v_22 = @simd.i32x4_eq(p_0, p_1)\n  let v_23 = @simd.i32x4_ne(p_0, p_1)\n  let v_24 = @simd.i32x4_lt_s(p_0, p_1)\n  let v_25 = @simd.i32x4_lt_u(p_0, p_1)\n  let v_26 = @simd.i32x4_gt_s(p_0, p_1)\n  let v_27 = @simd.i32x4_gt_u(p_0, p_1)\n  let v_28 = @simd.i32x4_le_s(p_0, p_1)\n  let v_29 = @simd.i32x4_le_u(p_0, p_1)\n  let v_30 = @simd.i32x4_ge_s(p_0, p_1)\n  let v_31 = @simd.i32x4_ge_u(p_0, p_1)\n  let v_32 = @simd.i64x2_eq(p_0, p_1)\n  let v_33 = @simd.i64x2_ne(p_0, p_1)\n  let v_34 = @simd.i64x2_lt_s(p_0, p_1)\n  let v_35 = @simd.i64x2_gt_s(p_0, p_1)\n  let v_36 = @simd.i64x2_le_s(p_0, p_1)\n  let v_37 = @simd.i64x2_ge_s(p_0, p_1)\n  return v_37\n}\n",
  )
}

///|
/// SIMD S4d: i16x8 の単項 2 命令・二項 13 命令は、中置演算子を持たないため
/// 実 API 名そのままの `@simd.i16x8_*` 呼び出しとして描画する。18 命令の
/// API 名は `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と一致する。
test "printer: simd-s4d i16x8 unary and binary forms" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let unary : Array[(MUnOp, String)] = [
    (I16x8Abs, "i16x8_abs"),
    (I16x8Neg, "i16x8_neg"),
  ]
  for entry in unary {
    let (op, api) = entry
    assert_eq(render_expr(Un(op, a)), "  @simd." + api + "(v_0)")
  }
  let binary : Array[(MBinOp, String)] = [
    (I16x8Q15MulrSatS, "i16x8_q15mulr_sat_s"),
    (I16x8Add, "i16x8_add"),
    (I16x8AddSatS, "i16x8_add_sat_s"),
    (I16x8AddSatU, "i16x8_add_sat_u"),
    (I16x8Sub, "i16x8_sub"),
    (I16x8SubSatS, "i16x8_sub_sat_s"),
    (I16x8SubSatU, "i16x8_sub_sat_u"),
    (I16x8Mul, "i16x8_mul"),
    (I16x8MinS, "i16x8_min_s"),
    (I16x8MinU, "i16x8_min_u"),
    (I16x8MaxS, "i16x8_max_s"),
    (I16x8MaxU, "i16x8_max_u"),
    (I16x8AvgrU, "i16x8_avgr_u"),
  ]
  for entry in binary {
    let (op, api) = entry
    assert_eq(render_expr(Bin(op, a, b)), "  @simd." + api + "(v_0, v_1)")
  }
  // 呼び出しは原子式。入れ子でも外側括弧は付かず、引数順は lhs → rhs。
  assert_eq(
    render_expr(Un(I16x8Abs, Bin(I16x8Add, a, b))),
    "  @simd.i16x8_abs(@simd.i16x8_add(v_0, v_1))",
  )
  assert_eq(
    render_expr(Bin(I16x8Q15MulrSatS, Un(I16x8Neg, a), Bin(I16x8Mul, a, b))),
    "  @simd.i16x8_q15mulr_sat_s(@simd.i16x8_neg(v_0), @simd.i16x8_mul(v_0, v_1))",
  )
  // 飽和・符号なし・wrap の区別は variant 名と API 名で保たれる。
  assert_eq(
    render_expr(Bin(I16x8AddSatU, a, b)),
    "  @simd.i16x8_add_sat_u(v_0, v_1)",
  )
  assert_eq(render_expr(Bin(I16x8Add, a, b)), "  @simd.i16x8_add(v_0, v_1)")
  // 決定性。
  let e : MExpr = Bin(I16x8AvgrU, Un(I16x8Neg, a), b)
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4d: i16x8 シフト 3 命令は `(v128, i32) -> v128`。生成形は実 API
/// `@simd.i16x8_shl(vec, shift)` / `i16x8_shr_s` / `i16x8_shr_u` で、シフト量の
/// mod 16 マスクはライブラリ実装（`shift & 15`）が行うため、呼び出し側の
/// マスクを付けず i32 値をそのまま第 2 引数に描画する。引数順は vec → shift。
test "printer: simd-s4d i16x8 shift forms and count expression" {
  let v : MExpr = Var("v_0")
  let s : MExpr = Var("v_1")
  assert_eq(
    render_expr(SimdI16x8Shift(Shl, v, s)),
    "  @simd.i16x8_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI16x8Shift(ShrS, v, s)),
    "  @simd.i16x8_shr_s(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI16x8Shift(ShrU, v, s)),
    "  @simd.i16x8_shr_u(v_0, v_1)",
  )
  // shift 量は i32 の「式」として描画できる（ここでは `& 15` を明示した場合の
  // 記法確認。lower の通常形は変数 `v_1` をそのまま渡す）。
  assert_eq(
    render_expr(SimdI16x8Shift(Shl, v, Bin(And, s, Lit(MI32(15))))),
    "  @simd.i16x8_shl(v_0, v_1 & 15)",
  )
  assert_eq(
    render_expr(
      SimdI16x8Shift(ShrU, Bin(I16x8Add, v, v), Bin(Add, s, Lit(MI32(-1)))),
    ),
    "  @simd.i16x8_shr_u(@simd.i16x8_add(v_0, v_0), v_1 + (-1))",
  )
  // 呼び出しは原子式。入れ子でも外側括弧は付かない。
  assert_eq(
    render_expr(SimdI16x8Shift(ShrS, SimdI16x8Shift(Shl, v, s), s)),
    "  @simd.i16x8_shr_s(@simd.i16x8_shl(v_0, v_1), v_1)",
  )
  // 文字列上の出現順が vec → shift であることを固定する。
  let text = render_expr(
    SimdI16x8Shift(Shl, Bin(I16x8Add, v, v), Bin(And, s, Lit(MI32(15)))),
  )
  let vec_pos = text.find("@simd.i16x8_add(v_0, v_0)").unwrap()
  let shift_pos = text.find("v_1 & 15").unwrap()
  assert_true(vec_pos < shift_pos)
  // i8x16 と i16x8 で同じ ShiftKind でも API 名はノードの形状で決まる。
  assert_eq(
    render_expr(SimdI8x16Shift(Shl, v, s)),
    "  @simd.i8x16_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI16x8Shift(Shl, v, s)),
    "  @simd.i16x8_shl(v_0, v_1)",
  )
}

///|
/// SIMD S4d: 18 命令（単項 2・shift 3・二項 13）を含む関数全体の golden。
/// 1 命令 1 行の `let` 束縛で、shift は count 変数 p_2 をそのまま第 2 引数に
/// 渡す（呼び出し側の `& 15` は付けない）。
test "printer: simd-s4d function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simdi16arith"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128), ("p_2", Int)],
    result: V128,
    body: [
      Let("v_3", Un(I16x8Abs, Var("p_0"))),
      Let("v_4", Un(I16x8Neg, Var("p_0"))),
      Let("v_5", Bin(I16x8Q15MulrSatS, Var("p_0"), Var("p_1"))),
      Let("v_6", SimdI16x8Shift(Shl, Var("p_0"), Var("p_2"))),
      Let("v_7", SimdI16x8Shift(ShrS, Var("p_0"), Var("p_2"))),
      Let("v_8", SimdI16x8Shift(ShrU, Var("p_0"), Var("p_2"))),
      Let("v_9", Bin(I16x8Add, Var("p_0"), Var("p_1"))),
      Let("v_10", Bin(I16x8AddSatS, Var("p_0"), Var("p_1"))),
      Let("v_11", Bin(I16x8AddSatU, Var("p_0"), Var("p_1"))),
      Let("v_12", Bin(I16x8Sub, Var("p_0"), Var("p_1"))),
      Let("v_13", Bin(I16x8SubSatS, Var("p_0"), Var("p_1"))),
      Let("v_14", Bin(I16x8SubSatU, Var("p_0"), Var("p_1"))),
      Let("v_15", Bin(I16x8Mul, Var("p_0"), Var("p_1"))),
      Let("v_16", Bin(I16x8MinS, Var("p_0"), Var("p_1"))),
      Let("v_17", Bin(I16x8MinU, Var("p_0"), Var("p_1"))),
      Let("v_18", Bin(I16x8MaxS, Var("p_0"), Var("p_1"))),
      Let("v_19", Bin(I16x8MaxU, Var("p_0"), Var("p_1"))),
      Let("v_20", Bin(I16x8AvgrU, Var("p_0"), Var("p_1"))),
      Return(Some(Bin(I16x8Add, Var("v_9"), Var("v_20")))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdi16arith\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i16x8_abs(p_0)\n  let v_4 = @simd.i16x8_neg(p_0)\n  let v_5 = @simd.i16x8_q15mulr_sat_s(p_0, p_1)\n  let v_6 = @simd.i16x8_shl(p_0, p_2)\n  let v_7 = @simd.i16x8_shr_s(p_0, p_2)\n  let v_8 = @simd.i16x8_shr_u(p_0, p_2)\n  let v_9 = @simd.i16x8_add(p_0, p_1)\n  let v_10 = @simd.i16x8_add_sat_s(p_0, p_1)\n  let v_11 = @simd.i16x8_add_sat_u(p_0, p_1)\n  let v_12 = @simd.i16x8_sub(p_0, p_1)\n  let v_13 = @simd.i16x8_sub_sat_s(p_0, p_1)\n  let v_14 = @simd.i16x8_sub_sat_u(p_0, p_1)\n  let v_15 = @simd.i16x8_mul(p_0, p_1)\n  let v_16 = @simd.i16x8_min_s(p_0, p_1)\n  let v_17 = @simd.i16x8_min_u(p_0, p_1)\n  let v_18 = @simd.i16x8_max_s(p_0, p_1)\n  let v_19 = @simd.i16x8_max_u(p_0, p_1)\n  let v_20 = @simd.i16x8_avgr_u(p_0, p_1)\n  return @simd.i16x8_add(v_9, v_20)\n}\n",
  )
}

///|
/// SIMD S4e: i32x4（単項 2・二項 7）と i64x2（単項 2・二項 3）の 14 命令は、
/// 中置演算子を持たないため実 API 名そのままの `@simd.<shape>_*` 呼び出しと
/// して描画する。API 名は `tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と
/// 一致する。
test "printer: simd-s4e i32x4 and i64x2 unary and binary forms" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let unary : Array[(MUnOp, String)] = [
    (I32x4Abs, "i32x4_abs"),
    (I32x4Neg, "i32x4_neg"),
    (I64x2Abs, "i64x2_abs"),
    (I64x2Neg, "i64x2_neg"),
  ]
  for entry in unary {
    let (op, api) = entry
    assert_eq(render_expr(Un(op, a)), "  @simd." + api + "(v_0)")
  }
  let binary : Array[(MBinOp, String)] = [
    (I32x4Add, "i32x4_add"),
    (I32x4Sub, "i32x4_sub"),
    (I32x4Mul, "i32x4_mul"),
    (I32x4MinS, "i32x4_min_s"),
    (I32x4MinU, "i32x4_min_u"),
    (I32x4MaxS, "i32x4_max_s"),
    (I32x4MaxU, "i32x4_max_u"),
    (I64x2Add, "i64x2_add"),
    (I64x2Sub, "i64x2_sub"),
    (I64x2Mul, "i64x2_mul"),
  ]
  for entry in binary {
    let (op, api) = entry
    assert_eq(render_expr(Bin(op, a, b)), "  @simd." + api + "(v_0, v_1)")
  }
  // 呼び出しは原子式。入れ子でも外側括弧は付かず、引数順は lhs → rhs。
  assert_eq(
    render_expr(Un(I32x4Abs, Bin(I32x4Add, a, b))),
    "  @simd.i32x4_abs(@simd.i32x4_add(v_0, v_1))",
  )
  assert_eq(
    render_expr(Bin(I64x2Mul, Un(I64x2Neg, a), Bin(I64x2Add, a, b))),
    "  @simd.i64x2_mul(@simd.i64x2_neg(v_0), @simd.i64x2_add(v_0, v_1))",
  )
  // 符号付き/符号なしの min/max は variant 名と API 名で区別される。
  assert_eq(render_expr(Bin(I32x4MinS, a, b)), "  @simd.i32x4_min_s(v_0, v_1)")
  assert_eq(render_expr(Bin(I32x4MinU, a, b)), "  @simd.i32x4_min_u(v_0, v_1)")
  assert_eq(render_expr(Bin(I32x4MaxS, a, b)), "  @simd.i32x4_max_s(v_0, v_1)")
  assert_eq(render_expr(Bin(I32x4MaxU, a, b)), "  @simd.i32x4_max_u(v_0, v_1)")
  // 決定性。
  let e : MExpr = Bin(I64x2Sub, Un(I32x4Neg, a), b)
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4e: i32x4 / i64x2 シフト 3 命令は `(v128, i32) -> v128`。生成形は実 API
/// `@simd.i32x4_shl(vec, shift)` / `i32x4_shr_s` / `i32x4_shr_u` と
/// `@simd.i64x2_shl(vec, shift)` / `i64x2_shr_s` / `i64x2_shr_u` で、シフト量の
/// mod 32 / mod 64 マスクはライブラリ実装（`shift & 31` / `shift & 63`）が
/// 行うため、呼び出し側のマスクを付けず i32 値をそのまま第 2 引数に描画する。
/// 引数順は vec → shift。
test "printer: simd-s4e i32x4 and i64x2 shift forms and count expression" {
  let v : MExpr = Var("v_0")
  let s : MExpr = Var("v_1")
  assert_eq(
    render_expr(SimdI32x4Shift(Shl, v, s)),
    "  @simd.i32x4_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI32x4Shift(ShrS, v, s)),
    "  @simd.i32x4_shr_s(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI32x4Shift(ShrU, v, s)),
    "  @simd.i32x4_shr_u(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI64x2Shift(Shl, v, s)),
    "  @simd.i64x2_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI64x2Shift(ShrS, v, s)),
    "  @simd.i64x2_shr_s(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI64x2Shift(ShrU, v, s)),
    "  @simd.i64x2_shr_u(v_0, v_1)",
  )
  // shift 量は i32 の「式」として描画できる（ここでは `& 31` / `& 63` を
  // 明示した場合の記法確認。lower の通常形は変数 `v_1` をそのまま渡す）。
  assert_eq(
    render_expr(SimdI32x4Shift(Shl, v, Bin(And, s, Lit(MI32(31))))),
    "  @simd.i32x4_shl(v_0, v_1 & 31)",
  )
  assert_eq(
    render_expr(SimdI64x2Shift(ShrU, v, Bin(And, s, Lit(MI32(63))))),
    "  @simd.i64x2_shr_u(v_0, v_1 & 63)",
  )
  assert_eq(
    render_expr(
      SimdI32x4Shift(ShrU, Bin(I32x4Mul, v, v), Bin(Add, s, Lit(MI32(-1)))),
    ),
    "  @simd.i32x4_shr_u(@simd.i32x4_mul(v_0, v_0), v_1 + (-1))",
  )
  // 呼び出しは原子式。入れ子でも外側括弧は付かない。
  assert_eq(
    render_expr(SimdI64x2Shift(ShrS, SimdI64x2Shift(Shl, v, s), s)),
    "  @simd.i64x2_shr_s(@simd.i64x2_shl(v_0, v_1), v_1)",
  )
  // 文字列上の出現順が vec → shift であることを固定する。
  let text = render_expr(
    SimdI64x2Shift(Shl, Bin(I64x2Sub, v, v), Bin(And, s, Lit(MI32(63)))),
  )
  let vec_pos = text.find("@simd.i64x2_sub(v_0, v_0)").unwrap()
  let shift_pos = text.find("v_1 & 63").unwrap()
  assert_true(vec_pos < shift_pos)
  // 同じ ShiftKind でも形状ノードごとに API 名が決まる。
  assert_eq(
    render_expr(SimdI8x16Shift(Shl, v, s)),
    "  @simd.i8x16_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI16x8Shift(Shl, v, s)),
    "  @simd.i16x8_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI32x4Shift(Shl, v, s)),
    "  @simd.i32x4_shl(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdI64x2Shift(Shl, v, s)),
    "  @simd.i64x2_shl(v_0, v_1)",
  )
}

///|
/// SIMD S4e: 20 命令（i32x4 単項 2・shift 3・二項 7、i64x2 単項 2・shift 3・
/// 二項 3）を含む関数全体の golden。1 命令 1 行の `let` 束縛で、shift は
/// count 変数 p_2 をそのまま第 2 引数に渡す（呼び出し側の `& 31` / `& 63` は
/// 付けない）。
test "printer: simd-s4e function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simdi32arith"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128), ("p_2", Int)],
    result: V128,
    body: [
      Let("v_3", Un(I32x4Abs, Var("p_0"))),
      Let("v_4", Un(I32x4Neg, Var("v_3"))),
      Let("v_5", SimdI32x4Shift(Shl, Var("v_4"), Var("p_2"))),
      Let("v_6", SimdI32x4Shift(ShrS, Var("v_5"), Var("p_2"))),
      Let("v_7", SimdI32x4Shift(ShrU, Var("v_6"), Var("p_2"))),
      Let("v_8", Bin(I32x4Add, Var("v_7"), Var("p_1"))),
      Let("v_9", Bin(I32x4Sub, Var("v_8"), Var("p_1"))),
      Let("v_10", Bin(I32x4Mul, Var("v_9"), Var("p_1"))),
      Let("v_11", Bin(I32x4MinS, Var("v_10"), Var("p_1"))),
      Let("v_12", Bin(I32x4MinU, Var("v_11"), Var("p_1"))),
      Let("v_13", Bin(I32x4MaxS, Var("v_12"), Var("p_1"))),
      Let("v_14", Bin(I32x4MaxU, Var("v_13"), Var("p_1"))),
      Let("v_15", Un(I64x2Abs, Var("v_14"))),
      Let("v_16", Un(I64x2Neg, Var("v_15"))),
      Let("v_17", SimdI64x2Shift(Shl, Var("v_16"), Var("p_2"))),
      Let("v_18", SimdI64x2Shift(ShrS, Var("v_17"), Var("p_2"))),
      Let("v_19", SimdI64x2Shift(ShrU, Var("v_18"), Var("p_2"))),
      Let("v_20", Bin(I64x2Add, Var("v_19"), Var("p_1"))),
      Let("v_21", Bin(I64x2Sub, Var("v_20"), Var("p_1"))),
      Let("v_22", Bin(I64x2Mul, Var("v_21"), Var("p_1"))),
      Return(Some(Var("v_22"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simdi32arith\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Int) -> V128 {\n  let v_3 = @simd.i32x4_abs(p_0)\n  let v_4 = @simd.i32x4_neg(v_3)\n  let v_5 = @simd.i32x4_shl(v_4, p_2)\n  let v_6 = @simd.i32x4_shr_s(v_5, p_2)\n  let v_7 = @simd.i32x4_shr_u(v_6, p_2)\n  let v_8 = @simd.i32x4_add(v_7, p_1)\n  let v_9 = @simd.i32x4_sub(v_8, p_1)\n  let v_10 = @simd.i32x4_mul(v_9, p_1)\n  let v_11 = @simd.i32x4_min_s(v_10, p_1)\n  let v_12 = @simd.i32x4_min_u(v_11, p_1)\n  let v_13 = @simd.i32x4_max_s(v_12, p_1)\n  let v_14 = @simd.i32x4_max_u(v_13, p_1)\n  let v_15 = @simd.i64x2_abs(v_14)\n  let v_16 = @simd.i64x2_neg(v_15)\n  let v_17 = @simd.i64x2_shl(v_16, p_2)\n  let v_18 = @simd.i64x2_shr_s(v_17, p_2)\n  let v_19 = @simd.i64x2_shr_u(v_18, p_2)\n  let v_20 = @simd.i64x2_add(v_19, p_1)\n  let v_21 = @simd.i64x2_sub(v_20, p_1)\n  let v_22 = @simd.i64x2_mul(v_21, p_1)\n  return v_22\n}\n",
  )
}

///|
/// SIMD S4f: narrow 4 命令の実 API 名（`tools/simd_spec/moonbit_api.tsv` の
/// moonbit_api 列と一致）。形状（入力幅 → 出力幅）と飽和の符号解釈が
/// variant 名で区別される。
fn s4f_narrow_table() -> Array[(MV128NarrowKind, String)] {
  [
    (I8x16I16x8S, "i8x16_narrow_i16x8_s"),
    (I8x16I16x8U, "i8x16_narrow_i16x8_u"),
    (I16x8I32x4S, "i16x8_narrow_i32x4_s"),
    (I16x8I32x4U, "i16x8_narrow_i32x4_u"),
  ]
}

///|
/// SIMD S4f: extend 12 命令の実 API 名（TSV の moonbit_api 列と一致）。
fn s4f_extend_table() -> Array[(MV128ExtendKind, String)] {
  [
    (I16x8LowI8x16S, "i16x8_extend_low_i8x16_s"),
    (I16x8HighI8x16S, "i16x8_extend_high_i8x16_s"),
    (I16x8LowI8x16U, "i16x8_extend_low_i8x16_u"),
    (I16x8HighI8x16U, "i16x8_extend_high_i8x16_u"),
    (I32x4LowI16x8S, "i32x4_extend_low_i16x8_s"),
    (I32x4HighI16x8S, "i32x4_extend_high_i16x8_s"),
    (I32x4LowI16x8U, "i32x4_extend_low_i16x8_u"),
    (I32x4HighI16x8U, "i32x4_extend_high_i16x8_u"),
    (I64x2LowI32x4S, "i64x2_extend_low_i32x4_s"),
    (I64x2HighI32x4S, "i64x2_extend_high_i32x4_s"),
    (I64x2LowI32x4U, "i64x2_extend_low_i32x4_u"),
    (I64x2HighI32x4U, "i64x2_extend_high_i32x4_u"),
  ]
}

///|
/// SIMD S4f: extmul 12 命令の実 API 名（TSV の moonbit_api 列と一致）。
fn s4f_extmul_table() -> Array[(MV128ExtMulKind, String)] {
  [
    (I16x8LowI8x16S, "i16x8_extmul_low_i8x16_s"),
    (I16x8HighI8x16S, "i16x8_extmul_high_i8x16_s"),
    (I16x8LowI8x16U, "i16x8_extmul_low_i8x16_u"),
    (I16x8HighI8x16U, "i16x8_extmul_high_i8x16_u"),
    (I32x4LowI16x8S, "i32x4_extmul_low_i16x8_s"),
    (I32x4HighI16x8S, "i32x4_extmul_high_i16x8_s"),
    (I32x4LowI16x8U, "i32x4_extmul_low_i16x8_u"),
    (I32x4HighI16x8U, "i32x4_extmul_high_i16x8_u"),
    (I64x2LowI32x4S, "i64x2_extmul_low_i32x4_s"),
    (I64x2HighI32x4S, "i64x2_extmul_high_i32x4_s"),
    (I64x2LowI32x4U, "i64x2_extmul_low_i32x4_u"),
    (I64x2HighI32x4U, "i64x2_extmul_high_i32x4_u"),
  ]
}

///|
/// SIMD S4f: extadd_pairwise 4 命令の実 API 名（TSV の moonbit_api 列と一致）。
fn s4f_extadd_table() -> Array[(MV128ExtAddKind, String)] {
  [
    (I16x8I8x16S, "i16x8_extadd_pairwise_i8x16_s"),
    (I16x8I8x16U, "i16x8_extadd_pairwise_i8x16_u"),
    (I32x4I16x8S, "i32x4_extadd_pairwise_i16x8_s"),
    (I32x4I16x8U, "i32x4_extadd_pairwise_i16x8_u"),
  ]
}

///|
/// SIMD S4f: 33 命令（narrow 4・extend 12・extmul 12・extadd_pairwise 4・
/// dot 1）はすべて `@simd.<api>` の呼び出しとして描画する。2 入力系
/// （narrow / extmul / dot）は `(a, b)` の 2 引数、1 入力系
/// （extend / extadd_pairwise）は `(v)` の 1 引数。33 件すべての API 名・
/// 引数数・引数順を固定する（`tools/simd_spec/moonbit_api.tsv` が正）。
test "printer: simd-s4f all 33 narrow/extend/extmul/extadd/dot forms" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let seen : Map[String, Bool] = Map([])
  let mut count = 0
  let narrow_entries = s4f_narrow_table()
  assert_eq(narrow_entries.length(), 4)
  for entry in narrow_entries {
    let (kind, api) = entry
    let text = render_expr(SimdNarrow(kind, a, b))
    assert_eq(text, "  @simd." + api + "(v_0, v_1)")
    // 2 入力系は引数がちょうど 2 個（a → b）。
    assert_true(text.contains("(v_0, v_1)"))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  let extend_entries = s4f_extend_table()
  assert_eq(extend_entries.length(), 12)
  for entry in extend_entries {
    let (kind, api) = entry
    let text = render_expr(SimdExtend(kind, a))
    assert_eq(text, "  @simd." + api + "(v_0)")
    // 1 入力系は引数がちょうど 1 個（v）。カンマ無し。
    assert_false(text.contains(", "))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  let extmul_entries = s4f_extmul_table()
  assert_eq(extmul_entries.length(), 12)
  for entry in extmul_entries {
    let (kind, api) = entry
    let text = render_expr(SimdExtMul(kind, a, b))
    assert_eq(text, "  @simd." + api + "(v_0, v_1)")
    assert_true(text.contains("(v_0, v_1)"))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  let extadd_entries = s4f_extadd_table()
  assert_eq(extadd_entries.length(), 4)
  for entry in extadd_entries {
    let (kind, api) = entry
    let text = render_expr(SimdExtAddPairwise(kind, a))
    assert_eq(text, "  @simd." + api + "(v_0)")
    assert_false(text.contains(", "))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // dot は固定 1 命令（2 引数、a → b）。
  assert_eq(render_expr(SimdDot(a, b)), "  @simd.i32x4_dot_i16x8_s(v_0, v_1)")
  assert_false(seen.contains("i32x4_dot_i16x8_s"))
  seen["i32x4_dot_i16x8_s"] = true
  count = count + 1
  // 合計 33 命令、API 名は重複しない。
  assert_eq(count, 33)
  assert_eq(seen.length(), 33)
  // どれも実 API 呼び出し 1 個で、int 化・再解釈・ラッパを持たない。
  for
    api in [
      "i8x16_narrow_i16x8_s", "i16x8_extend_low_i8x16_s", "i16x8_extmul_high_i8x16_u",
      "i32x4_extadd_pairwise_i16x8_u", "i32x4_dot_i16x8_s",
    ] {
    assert_true(seen.contains(api))
  }
}

///|
/// SIMD S4f: 呼び出しは原子式（入れ子でも外側括弧を付けない）。2 入力系は
/// a → b の順、1 入力系は v の順に出現する。v128.const は引数位置で
/// `@simd.i32x4_const(...)` へ描画される。
test "printer: simd-s4f nesting, argument order and v128 const operands" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  // 入れ子でも括弧は付かない（呼び出しは原子式）。
  assert_eq(
    render_expr(
      SimdDot(SimdExtend(I16x8LowI8x16S, a), SimdNarrow(I8x16I16x8S, a, b)),
    ),
    "  @simd.i32x4_dot_i16x8_s(@simd.i16x8_extend_low_i8x16_s(v_0), @simd.i8x16_narrow_i16x8_s(v_0, v_1))",
  )
  assert_eq(
    render_expr(
      SimdExtAddPairwise(I32x4I16x8U, SimdExtMul(I64x2HighI32x4U, a, b)),
    ),
    "  @simd.i32x4_extadd_pairwise_i16x8_u(@simd.i64x2_extmul_high_i32x4_u(v_0, v_1))",
  )
  // 2 入力系の引数順 a → b を文字列上の出現順で固定する。
  let text = render_expr(
    SimdExtMul(I16x8LowI8x16S, Bin(I8x16Add, a, b), Un(I8x16Abs, Var("v_2"))),
  )
  assert_eq(
    text, "  @simd.i16x8_extmul_low_i8x16_s(@simd.i8x16_add(v_0, v_1), @simd.i8x16_abs(v_2))",
  )
  let a_pos = text.find("@simd.i8x16_add(v_0, v_1)").unwrap()
  let b_pos = text.find("@simd.i8x16_abs(v_2)").unwrap()
  assert_true(a_pos < b_pos)
  // v128.const は引数位置に i32x4_const として描画される。
  assert_eq(
    render_expr(SimdNarrow(I8x16I16x8S, Lit(V128Bits(0L, 0L)), a)),
    "  @simd.i8x16_narrow_i16x8_s(@simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000), v_0)",
  )
  assert_eq(
    render_expr(SimdExtend(I64x2HighI32x4S, Lit(V128Bits(0L, 0L)))),
    "  @simd.i64x2_extend_high_i32x4_s(@simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000))",
  )
  // 決定性。
  let e : MExpr = SimdDot(
    SimdExtend(I32x4HighI16x8U, a),
    SimdNarrow(I16x8I32x4S, a, b),
  )
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S4f: 33 命令を含む関数全体の golden。1 命令 1 行の `let` 束縛で、
/// extend 12 → extmul 12 → extadd_pairwise 4 → narrow 4 → dot 1 の順に並べる。
/// 入力 1 本の extend / extadd_pairwise は直前の結果、2 入力の extmul /
/// narrow / dot は直前の結果を a、固定引数 p_1 を b に渡す。
test "printer: simd-s4f function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simds4f"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128)],
    result: V128,
    body: [
      Let("v_2", SimdExtend(I16x8LowI8x16S, Var("p_0"))),
      Let("v_3", SimdExtend(I16x8HighI8x16S, Var("v_2"))),
      Let("v_4", SimdExtend(I16x8LowI8x16U, Var("v_3"))),
      Let("v_5", SimdExtend(I16x8HighI8x16U, Var("v_4"))),
      Let("v_6", SimdExtend(I32x4LowI16x8S, Var("v_5"))),
      Let("v_7", SimdExtend(I32x4HighI16x8S, Var("v_6"))),
      Let("v_8", SimdExtend(I32x4LowI16x8U, Var("v_7"))),
      Let("v_9", SimdExtend(I32x4HighI16x8U, Var("v_8"))),
      Let("v_10", SimdExtend(I64x2LowI32x4S, Var("v_9"))),
      Let("v_11", SimdExtend(I64x2HighI32x4S, Var("v_10"))),
      Let("v_12", SimdExtend(I64x2LowI32x4U, Var("v_11"))),
      Let("v_13", SimdExtend(I64x2HighI32x4U, Var("v_12"))),
      Let("v_14", SimdExtMul(I16x8LowI8x16S, Var("v_13"), Var("p_1"))),
      Let("v_15", SimdExtMul(I16x8HighI8x16S, Var("v_14"), Var("p_1"))),
      Let("v_16", SimdExtMul(I16x8LowI8x16U, Var("v_15"), Var("p_1"))),
      Let("v_17", SimdExtMul(I16x8HighI8x16U, Var("v_16"), Var("p_1"))),
      Let("v_18", SimdExtMul(I32x4LowI16x8S, Var("v_17"), Var("p_1"))),
      Let("v_19", SimdExtMul(I32x4HighI16x8S, Var("v_18"), Var("p_1"))),
      Let("v_20", SimdExtMul(I32x4LowI16x8U, Var("v_19"), Var("p_1"))),
      Let("v_21", SimdExtMul(I32x4HighI16x8U, Var("v_20"), Var("p_1"))),
      Let("v_22", SimdExtMul(I64x2LowI32x4S, Var("v_21"), Var("p_1"))),
      Let("v_23", SimdExtMul(I64x2HighI32x4S, Var("v_22"), Var("p_1"))),
      Let("v_24", SimdExtMul(I64x2LowI32x4U, Var("v_23"), Var("p_1"))),
      Let("v_25", SimdExtMul(I64x2HighI32x4U, Var("v_24"), Var("p_1"))),
      Let("v_26", SimdExtAddPairwise(I16x8I8x16S, Var("v_25"))),
      Let("v_27", SimdExtAddPairwise(I16x8I8x16U, Var("v_26"))),
      Let("v_28", SimdExtAddPairwise(I32x4I16x8S, Var("v_27"))),
      Let("v_29", SimdExtAddPairwise(I32x4I16x8U, Var("v_28"))),
      Let("v_30", SimdNarrow(I8x16I16x8S, Var("v_29"), Var("p_1"))),
      Let("v_31", SimdNarrow(I8x16I16x8U, Var("v_30"), Var("p_1"))),
      Let("v_32", SimdNarrow(I16x8I32x4S, Var("v_31"), Var("p_1"))),
      Let("v_33", SimdNarrow(I16x8I32x4U, Var("v_32"), Var("p_1"))),
      Let("v_34", SimdDot(Var("v_33"), Var("p_1"))),
      Return(Some(Var("v_34"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simds4f\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.i16x8_extend_low_i8x16_s(p_0)\n  let v_3 = @simd.i16x8_extend_high_i8x16_s(v_2)\n  let v_4 = @simd.i16x8_extend_low_i8x16_u(v_3)\n  let v_5 = @simd.i16x8_extend_high_i8x16_u(v_4)\n  let v_6 = @simd.i32x4_extend_low_i16x8_s(v_5)\n  let v_7 = @simd.i32x4_extend_high_i16x8_s(v_6)\n  let v_8 = @simd.i32x4_extend_low_i16x8_u(v_7)\n  let v_9 = @simd.i32x4_extend_high_i16x8_u(v_8)\n  let v_10 = @simd.i64x2_extend_low_i32x4_s(v_9)\n  let v_11 = @simd.i64x2_extend_high_i32x4_s(v_10)\n  let v_12 = @simd.i64x2_extend_low_i32x4_u(v_11)\n  let v_13 = @simd.i64x2_extend_high_i32x4_u(v_12)\n  let v_14 = @simd.i16x8_extmul_low_i8x16_s(v_13, p_1)\n  let v_15 = @simd.i16x8_extmul_high_i8x16_s(v_14, p_1)\n  let v_16 = @simd.i16x8_extmul_low_i8x16_u(v_15, p_1)\n  let v_17 = @simd.i16x8_extmul_high_i8x16_u(v_16, p_1)\n  let v_18 = @simd.i32x4_extmul_low_i16x8_s(v_17, p_1)\n  let v_19 = @simd.i32x4_extmul_high_i16x8_s(v_18, p_1)\n  let v_20 = @simd.i32x4_extmul_low_i16x8_u(v_19, p_1)\n  let v_21 = @simd.i32x4_extmul_high_i16x8_u(v_20, p_1)\n  let v_22 = @simd.i64x2_extmul_low_i32x4_s(v_21, p_1)\n  let v_23 = @simd.i64x2_extmul_high_i32x4_s(v_22, p_1)\n  let v_24 = @simd.i64x2_extmul_low_i32x4_u(v_23, p_1)\n  let v_25 = @simd.i64x2_extmul_high_i32x4_u(v_24, p_1)\n  let v_26 = @simd.i16x8_extadd_pairwise_i8x16_s(v_25)\n  let v_27 = @simd.i16x8_extadd_pairwise_i8x16_u(v_26)\n  let v_28 = @simd.i32x4_extadd_pairwise_i16x8_s(v_27)\n  let v_29 = @simd.i32x4_extadd_pairwise_i16x8_u(v_28)\n  let v_30 = @simd.i8x16_narrow_i16x8_s(v_29, p_1)\n  let v_31 = @simd.i8x16_narrow_i16x8_u(v_30, p_1)\n  let v_32 = @simd.i16x8_narrow_i32x4_s(v_31, p_1)\n  let v_33 = @simd.i16x8_narrow_i32x4_u(v_32, p_1)\n  let v_34 = @simd.i32x4_dot_i16x8_s(v_33, p_1)\n  return v_34\n}\n",
  )
}

///|
/// SIMD S5a: 浮動小数点 SIMD の単項演算 14 命令の実 API 名
/// （`tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と一致）。形状と演算が
/// variant 名で区別される。
fn s5a_float_un_table() -> Array[(MV128FloatUnKind, String)] {
  [
    (F32x4Abs, "f32x4_abs"),
    (F32x4Neg, "f32x4_neg"),
    (F32x4Sqrt, "f32x4_sqrt"),
    (F32x4Ceil, "f32x4_ceil"),
    (F32x4Floor, "f32x4_floor"),
    (F32x4Trunc, "f32x4_trunc"),
    (F32x4Nearest, "f32x4_nearest"),
    (F64x2Abs, "f64x2_abs"),
    (F64x2Neg, "f64x2_neg"),
    (F64x2Sqrt, "f64x2_sqrt"),
    (F64x2Ceil, "f64x2_ceil"),
    (F64x2Floor, "f64x2_floor"),
    (F64x2Trunc, "f64x2_trunc"),
    (F64x2Nearest, "f64x2_nearest"),
  ]
}

///|
/// SIMD S5a: 浮動小数点 SIMD の二項演算 16 命令の実 API 名
/// （`tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と一致）。add/sub/
/// mul/div/min/max/pmin/pmax × f32x4/f64x2。
fn s5a_float_bin_table() -> Array[(MV128FloatBinKind, String)] {
  [
    (F32x4Add, "f32x4_add"),
    (F32x4Sub, "f32x4_sub"),
    (F32x4Mul, "f32x4_mul"),
    (F32x4Div, "f32x4_div"),
    (F32x4Min, "f32x4_min"),
    (F32x4Max, "f32x4_max"),
    (F32x4Pmin, "f32x4_pmin"),
    (F32x4Pmax, "f32x4_pmax"),
    (F64x2Add, "f64x2_add"),
    (F64x2Sub, "f64x2_sub"),
    (F64x2Mul, "f64x2_mul"),
    (F64x2Div, "f64x2_div"),
    (F64x2Min, "f64x2_min"),
    (F64x2Max, "f64x2_max"),
    (F64x2Pmin, "f64x2_pmin"),
    (F64x2Pmax, "f64x2_pmax"),
  ]
}

///|
/// SIMD S5a: 36 命令（splat 2・extract_lane 2・replace_lane 2・単項 14・
/// 二項 16）はすべて `@simd.<api>` 呼び出しとして描画する。36 件すべての
/// API 名・引数数・引数順を固定する。extract/replace は全 lane（f32x4 は
/// 0..3、f64x2 は 0..1）を、splat は 1 引数、un は 1 引数、bin は 2 引数
/// （a → b）である。
test "printer: simd-s5a all 36 float forms" {
  let a : MExpr = Var("a")
  let b : MExpr = Var("b")
  let x : MExpr = Var("x")
  let seen : Map[String, Bool] = Map([])
  let mut count = 0
  // splat 2 命令（f32x4_splat / f64x2_splat）。
  let splat_entries : Array[(MV128FloatShape, String)] = [
    (F32x4, "f32x4_splat"),
    (F64x2, "f64x2_splat"),
  ]
  for entry in splat_entries {
    let (shape, api) = entry
    let text = render_expr(SimdFloatSplat(shape, x))
    assert_eq(text, "  @simd." + api + "(x)")
    // 1 引数（カンマ無し）。
    assert_false(text.contains(", "))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // extract_lane 2 命令。全 lane について `(v, lane)` の順と lane 即値を固定。
  let extract_entries : Array[(MV128FloatShape, String, Int32)] = [
    (F32x4, "f32x4_extract_lane", 4),
    (F64x2, "f64x2_extract_lane", 2),
  ]
  for entry in extract_entries {
    let (shape, api, lane_count) = entry
    for lane in 0..<lane_count {
      let text = render_expr(SimdFloatExtractLane(shape, a, lane))
      assert_eq(text, "  @simd." + api + "(a, " + lane.to_string() + ")")
      // 戻り値は Float / Double そのまま。整数 extract の再解釈は付けない。
      assert_false(text.contains("reinterpret"))
    }
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // replace_lane 2 命令。全 lane について実 API の `(value, replacement, lane)`
  // 順、すなわち `(v, x, lane)` を固定する。
  let replace_entries : Array[(MV128FloatShape, String, Int32)] = [
    (F32x4, "f32x4_replace_lane", 4),
    (F64x2, "f64x2_replace_lane", 2),
  ]
  for entry in replace_entries {
    let (shape, api, lane_count) = entry
    for lane in 0..<lane_count {
      let text = render_expr(SimdFloatReplaceLane(shape, a, x, lane))
      assert_eq(text, "  @simd." + api + "(a, x, " + lane.to_string() + ")")
      // 引数順: value → replacement → lane。lane は末尾の即値。
      let v_pos = text.find("(a,").unwrap()
      let x_pos = text.find(" x,").unwrap()
      let lane_pos = text.find(", " + lane.to_string() + ")").unwrap()
      assert_true(v_pos < x_pos)
      assert_true(x_pos < lane_pos)
      // 浮動小数点なので `.reinterpret_as_uint()` 等の再解釈は付けない。
      assert_false(text.contains("reinterpret"))
    }
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // 単項 14 命令（abs/neg/sqrt/ceil/floor/trunc/nearest × 2 形状）。
  let un_entries = s5a_float_un_table()
  assert_eq(un_entries.length(), 14)
  for entry in un_entries {
    let (kind, api) = entry
    let text = render_expr(SimdFloatUn(kind, a))
    assert_eq(text, "  @simd." + api + "(a)")
    assert_false(text.contains(", "))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // 二項 16 命令（add/sub/mul/div/min/max/pmin/pmax × 2 形状）。
  let bin_entries = s5a_float_bin_table()
  assert_eq(bin_entries.length(), 16)
  for entry in bin_entries {
    let (kind, api) = entry
    let text = render_expr(SimdFloatBin(kind, a, b))
    assert_eq(text, "  @simd." + api + "(a, b)")
    let a_pos = text.find("(a, b)").unwrap()
    assert_true(a_pos > 0)
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // 合計 36 命令、API 名は重複しない。
  assert_eq(count, 36)
  assert_eq(seen.length(), 36)
  // 実 API 名の代表をピンポイントで固定する（取り違え防止）。
  for
    api in [
      "f32x4_splat", "f64x2_splat", "f32x4_extract_lane", "f64x2_extract_lane", "f32x4_replace_lane",
      "f64x2_replace_lane", "f32x4_ceil", "f64x2_nearest", "f32x4_abs", "f64x2_sqrt",
      "f32x4_pmin", "f64x2_pmax", "f32x4_div",
    ] {
    assert_true(seen.contains(api))
  }
}

///|
/// SIMD S5a: replace_lane の引数順（value → replacement → lane）、float
/// リテラルのビット保持描画（Phase 6 の規則）、Float / Double の式の描画、
/// 入れ子の呼び出し（括弧無し）を固定する。
test "printer: simd-s5a argument order and float operands" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  // replace_lane は実 API の `(value, replacement, lane)` 順。
  let repl = render_expr(SimdFloatReplaceLane(F32x4, a, b, 2))
  assert_eq(repl, "  @simd.f32x4_replace_lane(v_0, v_1, 2)")
  assert_true(repl.find("(v_0, v_1, 2)") is Some(_))
  assert_eq(
    render_expr(SimdFloatReplaceLane(F64x2, a, b, 1)),
    "  @simd.f64x2_replace_lane(v_0, v_1, 1)",
  )
  // f32x4.splat は F32 リテラルを `Float::reinterpret_from_int(<bits>)` で渡す。
  assert_eq(
    render_expr(SimdFloatSplat(F32x4, Lit(MF32Bits(1065353216)))),
    "  @simd.f32x4_splat(Float::reinterpret_from_int(1065353216))",
  )
  assert_eq(
    render_expr(SimdFloatSplat(F32x4, Lit(MF32Bits(-2147483648)))),
    "  @simd.f32x4_splat(Float::reinterpret_from_int(-2147483648))",
  )
  // f64x2.splat は F64 リテラルを `(<bits>L).reinterpret_as_double()` で渡す。
  assert_eq(
    render_expr(SimdFloatSplat(F64x2, Lit(MF64Bits(0L)))),
    "  @simd.f64x2_splat((0L).reinterpret_as_double())",
  )
  assert_eq(
    render_expr(SimdFloatSplat(F64x2, Lit(MF64Bits(-9223372036854775808L)))),
    "  @simd.f64x2_splat((-9223372036854775808L).reinterpret_as_double())",
  )
  // replace_lane の replacement も float リテラルをそのまま描画する。
  assert_eq(
    render_expr(SimdFloatReplaceLane(F32x4, a, Lit(MF32Bits(2143289345)), 3)),
    "  @simd.f32x4_replace_lane(v_0, Float::reinterpret_from_int(2143289345), 3)",
  )
  assert_eq(
    render_expr(SimdFloatReplaceLane(F64x2, a, Lit(MF64Bits(0L)), 1)),
    "  @simd.f64x2_replace_lane(v_0, (0L).reinterpret_as_double(), 1)",
  )
  // F32 の二項式（外側括弧付きの中置式）を splat の引数に渡す。
  assert_eq(
    render_expr(
      SimdFloatSplat(F32x4, Bin(F32Add, Lit(MF32Bits(1065353216)), Var("p_0"))),
    ),
    "  @simd.f32x4_splat((Float::reinterpret_from_int(1065353216) + p_0))",
  )
  // 入れ子の呼び出しは原子的な式として括弧を付けない。
  assert_eq(
    render_expr(
      SimdFloatReplaceLane(F64x2, a, SimdFloatExtractLane(F64x2, b, 0), 1),
    ),
    "  @simd.f64x2_replace_lane(v_0, @simd.f64x2_extract_lane(v_1, 0), 1)",
  )
  assert_eq(
    render_expr(
      SimdFloatBin(
        F32x4Pmin,
        SimdFloatBin(F32x4Add, a, b),
        SimdFloatUn(F32x4Abs, a),
      ),
    ),
    "  @simd.f32x4_pmin(@simd.f32x4_add(v_0, v_1), @simd.f32x4_abs(v_0))",
  )
  assert_eq(
    render_expr(SimdFloatUn(F64x2Nearest, SimdFloatBin(F64x2Div, a, b))),
    "  @simd.f64x2_nearest(@simd.f64x2_div(v_0, v_1))",
  )
  // f64x2.pmin / f64x2.pmax は 2 引数 a → b の順。
  assert_eq(
    render_expr(SimdFloatBin(F64x2Pmin, a, b)),
    "  @simd.f64x2_pmin(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdFloatBin(F64x2Pmax, b, a)),
    "  @simd.f64x2_pmax(v_1, v_0)",
  )
  // 決定性。
  let e : MExpr = SimdFloatBin(
    F32x4Max,
    SimdFloatSplat(F32x4, Lit(MF32Bits(0))),
    SimdFloatUn(F32x4Neg, a),
  )
  assert_eq(render_expr(e), render_expr(e))
}

///|
/// SIMD S5a: 36 命令を含む関数全体の golden。シグネチャの F32/F64 は
/// `Float` / `Double` で描画される。splat 2 → extract 2 → replace 2 →
/// f32x4 単項 7 → f64x2 単項 7 → f32x4 二項 8 → f64x2 二項 8 の順に並べる。
test "printer: simd-s5a function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simds5a"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128), ("p_2", Float), ("p_3", Double)],
    result: V128,
    body: [
      Let("v_4", SimdFloatSplat(F32x4, Var("p_2"))),
      Let("v_5", SimdFloatSplat(F64x2, Var("p_3"))),
      Let("v_6", SimdFloatExtractLane(F32x4, Var("p_0"), 3)),
      Let("v_7", SimdFloatExtractLane(F64x2, Var("p_1"), 1)),
      Let("v_8", SimdFloatReplaceLane(F32x4, Var("v_4"), Var("v_6"), 2)),
      Let("v_9", SimdFloatReplaceLane(F64x2, Var("v_5"), Var("v_7"), 0)),
      Let("v_10", SimdFloatUn(F32x4Abs, Var("v_8"))),
      Let("v_11", SimdFloatUn(F32x4Neg, Var("v_10"))),
      Let("v_12", SimdFloatUn(F32x4Sqrt, Var("v_11"))),
      Let("v_13", SimdFloatUn(F32x4Ceil, Var("v_12"))),
      Let("v_14", SimdFloatUn(F32x4Floor, Var("v_13"))),
      Let("v_15", SimdFloatUn(F32x4Trunc, Var("v_14"))),
      Let("v_16", SimdFloatUn(F32x4Nearest, Var("v_15"))),
      Let("v_17", SimdFloatUn(F64x2Abs, Var("v_9"))),
      Let("v_18", SimdFloatUn(F64x2Neg, Var("v_17"))),
      Let("v_19", SimdFloatUn(F64x2Sqrt, Var("v_18"))),
      Let("v_20", SimdFloatUn(F64x2Ceil, Var("v_19"))),
      Let("v_21", SimdFloatUn(F64x2Floor, Var("v_20"))),
      Let("v_22", SimdFloatUn(F64x2Trunc, Var("v_21"))),
      Let("v_23", SimdFloatUn(F64x2Nearest, Var("v_22"))),
      Let("v_24", SimdFloatBin(F32x4Add, Var("v_16"), Var("p_0"))),
      Let("v_25", SimdFloatBin(F32x4Sub, Var("v_24"), Var("p_0"))),
      Let("v_26", SimdFloatBin(F32x4Mul, Var("v_25"), Var("p_0"))),
      Let("v_27", SimdFloatBin(F32x4Div, Var("v_26"), Var("p_0"))),
      Let("v_28", SimdFloatBin(F32x4Min, Var("v_27"), Var("p_0"))),
      Let("v_29", SimdFloatBin(F32x4Max, Var("v_28"), Var("p_0"))),
      Let("v_30", SimdFloatBin(F32x4Pmin, Var("v_29"), Var("p_0"))),
      Let("v_31", SimdFloatBin(F32x4Pmax, Var("v_30"), Var("p_0"))),
      Let("v_32", SimdFloatBin(F64x2Add, Var("v_23"), Var("p_1"))),
      Let("v_33", SimdFloatBin(F64x2Sub, Var("v_32"), Var("p_1"))),
      Let("v_34", SimdFloatBin(F64x2Mul, Var("v_33"), Var("p_1"))),
      Let("v_35", SimdFloatBin(F64x2Div, Var("v_34"), Var("p_1"))),
      Let("v_36", SimdFloatBin(F64x2Min, Var("v_35"), Var("p_1"))),
      Let("v_37", SimdFloatBin(F64x2Max, Var("v_36"), Var("p_1"))),
      Let("v_38", SimdFloatBin(F64x2Pmin, Var("v_37"), Var("p_1"))),
      Let("v_39", SimdFloatBin(F64x2Pmax, Var("v_38"), Var("p_1"))),
      Return(Some(Var("v_39"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simds5a\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128, p_2 : Float, p_3 : Double) -> V128 {\n  let v_4 = @simd.f32x4_splat(p_2)\n  let v_5 = @simd.f64x2_splat(p_3)\n  let v_6 = @simd.f32x4_extract_lane(p_0, 3)\n  let v_7 = @simd.f64x2_extract_lane(p_1, 1)\n  let v_8 = @simd.f32x4_replace_lane(v_4, v_6, 2)\n  let v_9 = @simd.f64x2_replace_lane(v_5, v_7, 0)\n  let v_10 = @simd.f32x4_abs(v_8)\n  let v_11 = @simd.f32x4_neg(v_10)\n  let v_12 = @simd.f32x4_sqrt(v_11)\n  let v_13 = @simd.f32x4_ceil(v_12)\n  let v_14 = @simd.f32x4_floor(v_13)\n  let v_15 = @simd.f32x4_trunc(v_14)\n  let v_16 = @simd.f32x4_nearest(v_15)\n  let v_17 = @simd.f64x2_abs(v_9)\n  let v_18 = @simd.f64x2_neg(v_17)\n  let v_19 = @simd.f64x2_sqrt(v_18)\n  let v_20 = @simd.f64x2_ceil(v_19)\n  let v_21 = @simd.f64x2_floor(v_20)\n  let v_22 = @simd.f64x2_trunc(v_21)\n  let v_23 = @simd.f64x2_nearest(v_22)\n  let v_24 = @simd.f32x4_add(v_16, p_0)\n  let v_25 = @simd.f32x4_sub(v_24, p_0)\n  let v_26 = @simd.f32x4_mul(v_25, p_0)\n  let v_27 = @simd.f32x4_div(v_26, p_0)\n  let v_28 = @simd.f32x4_min(v_27, p_0)\n  let v_29 = @simd.f32x4_max(v_28, p_0)\n  let v_30 = @simd.f32x4_pmin(v_29, p_0)\n  let v_31 = @simd.f32x4_pmax(v_30, p_0)\n  let v_32 = @simd.f64x2_add(v_23, p_1)\n  let v_33 = @simd.f64x2_sub(v_32, p_1)\n  let v_34 = @simd.f64x2_mul(v_33, p_1)\n  let v_35 = @simd.f64x2_div(v_34, p_1)\n  let v_36 = @simd.f64x2_min(v_35, p_1)\n  let v_37 = @simd.f64x2_max(v_36, p_1)\n  let v_38 = @simd.f64x2_pmin(v_37, p_1)\n  let v_39 = @simd.f64x2_pmax(v_38, p_1)\n  return v_39\n}\n",
  )
}

///|
/// SIMD S5b: 浮動小数点 SIMD の比較 12 命令の実 API 名
/// （`tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と一致）。形状と演算子が
/// variant 名で区別される。
fn s5b_float_cmp_table() -> Array[(MV128FloatCmpKind, String)] {
  [
    (F32x4Eq, "f32x4_eq"),
    (F32x4Ne, "f32x4_ne"),
    (F32x4Lt, "f32x4_lt"),
    (F32x4Gt, "f32x4_gt"),
    (F32x4Le, "f32x4_le"),
    (F32x4Ge, "f32x4_ge"),
    (F64x2Eq, "f64x2_eq"),
    (F64x2Ne, "f64x2_ne"),
    (F64x2Lt, "f64x2_lt"),
    (F64x2Gt, "f64x2_gt"),
    (F64x2Le, "f64x2_le"),
    (F64x2Ge, "f64x2_ge"),
  ]
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換 10 命令の実 API 名
/// （`tools/simd_spec/moonbit_api.tsv` の moonbit_api 列と一致）。demote /
/// promote / trunc_sat ×4 / convert ×4。
fn s5b_float_convert_table() -> Array[(MV128FloatConvertKind, String)] {
  [
    (F32x4DemoteF64x2Zero, "f32x4_demote_f64x2_zero"),
    (F64x2PromoteLowF32x4, "f64x2_promote_low_f32x4"),
    (I32x4TruncSatF32x4S, "i32x4_trunc_sat_f32x4_s"),
    (I32x4TruncSatF32x4U, "i32x4_trunc_sat_f32x4_u"),
    (I32x4TruncSatF64x2SZero, "i32x4_trunc_sat_f64x2_s_zero"),
    (I32x4TruncSatF64x2UZero, "i32x4_trunc_sat_f64x2_u_zero"),
    (F32x4ConvertI32x4S, "f32x4_convert_i32x4_s"),
    (F32x4ConvertI32x4U, "f32x4_convert_i32x4_u"),
    (F64x2ConvertLowI32x4S, "f64x2_convert_low_i32x4_s"),
    (F64x2ConvertLowI32x4U, "f64x2_convert_low_i32x4_u"),
  ]
}

///|
/// SIMD S5b: 22 命令（比較 12・変換 10）はすべて `@simd.<api>` 呼び出しとして
/// 描画する。22 件すべての API 名・引数数・引数順を固定する。比較は 2 引数
/// `(a, b)`、変換は 1 引数 `(v)` で、結果はどちらも V128 のまま（`@rt.b2i` 等の
/// int 化・再解釈は付けない）。
test "printer: simd-s5b all 22 float cmp/convert forms" {
  let a : MExpr = Var("a")
  let b : MExpr = Var("b")
  let seen : Map[String, Bool] = Map([])
  let mut count = 0
  // 比較 12 命令（eq/ne/lt/gt/le/ge × f32x4/f64x2）。
  let cmp_entries = s5b_float_cmp_table()
  assert_eq(cmp_entries.length(), 12)
  for entry in cmp_entries {
    let (kind, api) = entry
    let text = render_expr(SimdFloatCmp(kind, a, b))
    assert_eq(text, "  @simd." + api + "(a, b)")
    // 2 引数（a → b の順）で、結果は V128 マスクのまま。
    assert_true(text.find("(a, b)") is Some(_))
    assert_false(text.contains("reinterpret"))
    assert_false(text.contains("b2i"))
    assert_false(text.contains("=="))
    assert_false(text.contains("<"))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // 変換 10 命令（demote/promote/trunc_sat/convert）。
  let convert_entries = s5b_float_convert_table()
  assert_eq(convert_entries.length(), 10)
  for entry in convert_entries {
    let (kind, api) = entry
    let text = render_expr(SimdFloatConvert(kind, a))
    assert_eq(text, "  @simd." + api + "(a)")
    // 1 引数（カンマ無し）で、結果は V128 のまま。
    assert_false(text.contains(", "))
    assert_false(text.contains("reinterpret"))
    assert_false(text.contains("b2i"))
    assert_false(seen.contains(api))
    seen[api] = true
    count = count + 1
  }
  // 合計 22 命令、API 名は重複しない。
  assert_eq(count, 22)
  assert_eq(seen.length(), 22)
  // 実 API 名の代表をピンポイントで固定する（取り違え防止）。
  for
    api in [
      "f32x4_eq", "f32x4_ne", "f32x4_lt", "f32x4_gt", "f32x4_le", "f32x4_ge", "f64x2_eq",
      "f64x2_ne", "f64x2_lt", "f64x2_gt", "f64x2_le", "f64x2_ge", "f32x4_demote_f64x2_zero",
      "f64x2_promote_low_f32x4", "i32x4_trunc_sat_f32x4_s", "i32x4_trunc_sat_f32x4_u",
      "i32x4_trunc_sat_f64x2_s_zero", "i32x4_trunc_sat_f64x2_u_zero", "f32x4_convert_i32x4_s",
      "f32x4_convert_i32x4_u", "f64x2_convert_low_i32x4_s", "f64x2_convert_low_i32x4_u",
    ] {
    assert_true(seen.contains(api))
  }
}

///|
/// SIMD S5b: 比較の引数順は Wasm のスタック順 a → b、変換は 1 引数 v。
/// 入れ子の呼び出しは原子的な式として括弧を付けず、型変換・ラッパを挟まない
/// （結果は V128 のまま）。x の位置で引数の取り違えが起きないことも固定する。
test "printer: simd-s5b argument order and nesting" {
  let a : MExpr = Var("v_0")
  let b : MExpr = Var("v_1")
  let x : MExpr = Var("v_2")
  assert_eq(
    render_expr(SimdFloatCmp(F32x4Lt, a, b)),
    "  @simd.f32x4_lt(v_0, v_1)",
  )
  assert_eq(
    render_expr(SimdFloatCmp(F64x2Ge, b, a)),
    "  @simd.f64x2_ge(v_1, v_0)",
  )
  assert_eq(
    render_expr(SimdFloatCmp(F64x2Ne, x, a)),
    "  @simd.f64x2_ne(v_2, v_0)",
  )
  // 変換は (v) の 1 引数。
  assert_eq(
    render_expr(SimdFloatConvert(F32x4DemoteF64x2Zero, b)),
    "  @simd.f32x4_demote_f64x2_zero(v_1)",
  )
  assert_eq(
    render_expr(SimdFloatConvert(F64x2PromoteLowF32x4, a)),
    "  @simd.f64x2_promote_low_f32x4(v_0)",
  )
  assert_eq(
    render_expr(SimdFloatConvert(I32x4TruncSatF32x4U, x)),
    "  @simd.i32x4_trunc_sat_f32x4_u(v_2)",
  )
  assert_eq(
    render_expr(SimdFloatConvert(F64x2ConvertLowI32x4S, x)),
    "  @simd.f64x2_convert_low_i32x4_s(v_2)",
  )
  // 入れ子: 比較の結果を変換へ、変換の結果を比較へ、そのまま括弧無しで渡す。
  assert_eq(
    render_expr(
      SimdFloatConvert(I32x4TruncSatF32x4S, SimdFloatCmp(F32x4Lt, a, b)),
    ),
    "  @simd.i32x4_trunc_sat_f32x4_s(@simd.f32x4_lt(v_0, v_1))",
  )
  assert_eq(
    render_expr(
      SimdFloatCmp(
        F64x2Eq,
        SimdFloatConvert(F64x2PromoteLowF32x4, a),
        SimdFloatUn(F64x2Abs, b),
      ),
    ),
    "  @simd.f64x2_eq(@simd.f64x2_promote_low_f32x4(v_0), @simd.f64x2_abs(v_1))",
  )
  assert_eq(
    render_expr(
      SimdFloatConvert(
        F32x4ConvertI32x4S,
        SimdFloatConvert(I32x4TruncSatF64x2SZero, a),
      ),
    ),
    "  @simd.f32x4_convert_i32x4_s(@simd.i32x4_trunc_sat_f64x2_s_zero(v_0))",
  )
  // 決定性。
  let e : MExpr = SimdFloatCmp(
    F32x4Ge,
    SimdFloatConvert(F32x4ConvertI32x4U, a),
    SimdFloatBin(F32x4Add, b, x),
  )
  assert_eq(render_expr(e), render_expr(e))
  assert_eq(
    render_expr(e),
    "  @simd.f32x4_ge(@simd.f32x4_convert_i32x4_u(v_0), @simd.f32x4_add(v_1, v_2))",
  )
}

///|
/// SIMD S5b: 22 命令を含む関数全体の golden。f32x4 比較 6 → f64x2 比較 6 →
/// 変換 10（demote → promote → trunc_sat f32 s/u → trunc_sat f64 s/u_zero →
/// convert f32 s/u → convert f64 low s/u）の順に並べ、各結果を V128 のまま
/// 次の式へ渡す。比較結果に int 化が入らないこと、型注釈が V128 のままである
/// ことを固定する。
test "printer: simd-s5b function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: simds5b"],
    name: "f_0",
    params: [("p_0", V128), ("p_1", V128)],
    result: V128,
    body: [
      Let("v_2", SimdFloatCmp(F32x4Eq, Var("p_0"), Var("p_1"))),
      Let("v_3", SimdFloatCmp(F32x4Ne, Var("v_2"), Var("p_1"))),
      Let("v_4", SimdFloatCmp(F32x4Lt, Var("v_3"), Var("p_0"))),
      Let("v_5", SimdFloatCmp(F32x4Gt, Var("v_4"), Var("p_1"))),
      Let("v_6", SimdFloatCmp(F32x4Le, Var("v_5"), Var("p_0"))),
      Let("v_7", SimdFloatCmp(F32x4Ge, Var("v_6"), Var("p_1"))),
      Let("v_8", SimdFloatCmp(F64x2Eq, Var("v_7"), Var("p_0"))),
      Let("v_9", SimdFloatCmp(F64x2Ne, Var("v_8"), Var("p_1"))),
      Let("v_10", SimdFloatCmp(F64x2Lt, Var("v_9"), Var("p_0"))),
      Let("v_11", SimdFloatCmp(F64x2Gt, Var("v_10"), Var("p_1"))),
      Let("v_12", SimdFloatCmp(F64x2Le, Var("v_11"), Var("p_0"))),
      Let("v_13", SimdFloatCmp(F64x2Ge, Var("v_12"), Var("p_1"))),
      Let("v_14", SimdFloatConvert(F32x4DemoteF64x2Zero, Var("v_13"))),
      Let("v_15", SimdFloatConvert(F64x2PromoteLowF32x4, Var("v_14"))),
      Let("v_16", SimdFloatConvert(I32x4TruncSatF32x4S, Var("v_15"))),
      Let("v_17", SimdFloatConvert(I32x4TruncSatF32x4U, Var("v_16"))),
      Let("v_18", SimdFloatConvert(I32x4TruncSatF64x2SZero, Var("v_17"))),
      Let("v_19", SimdFloatConvert(I32x4TruncSatF64x2UZero, Var("v_18"))),
      Let("v_20", SimdFloatConvert(F32x4ConvertI32x4S, Var("v_19"))),
      Let("v_21", SimdFloatConvert(F32x4ConvertI32x4U, Var("v_20"))),
      Let("v_22", SimdFloatConvert(F64x2ConvertLowI32x4S, Var("v_21"))),
      Let("v_23", SimdFloatConvert(F64x2ConvertLowI32x4U, Var("v_22"))),
      Return(Some(Var("v_23"))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: simds5b\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  let v_2 = @simd.f32x4_eq(p_0, p_1)\n  let v_3 = @simd.f32x4_ne(v_2, p_1)\n  let v_4 = @simd.f32x4_lt(v_3, p_0)\n  let v_5 = @simd.f32x4_gt(v_4, p_1)\n  let v_6 = @simd.f32x4_le(v_5, p_0)\n  let v_7 = @simd.f32x4_ge(v_6, p_1)\n  let v_8 = @simd.f64x2_eq(v_7, p_0)\n  let v_9 = @simd.f64x2_ne(v_8, p_1)\n  let v_10 = @simd.f64x2_lt(v_9, p_0)\n  let v_11 = @simd.f64x2_gt(v_10, p_1)\n  let v_12 = @simd.f64x2_le(v_11, p_0)\n  let v_13 = @simd.f64x2_ge(v_12, p_1)\n  let v_14 = @simd.f32x4_demote_f64x2_zero(v_13)\n  let v_15 = @simd.f64x2_promote_low_f32x4(v_14)\n  let v_16 = @simd.i32x4_trunc_sat_f32x4_s(v_15)\n  let v_17 = @simd.i32x4_trunc_sat_f32x4_u(v_16)\n  let v_18 = @simd.i32x4_trunc_sat_f64x2_s_zero(v_17)\n  let v_19 = @simd.i32x4_trunc_sat_f64x2_u_zero(v_18)\n  let v_20 = @simd.f32x4_convert_i32x4_s(v_19)\n  let v_21 = @simd.f32x4_convert_i32x4_u(v_20)\n  let v_22 = @simd.f64x2_convert_low_i32x4_s(v_21)\n  let v_23 = @simd.f64x2_convert_low_i32x4_u(v_22)\n  return v_23\n}\n",
  )
}

///|
/// Phase 7-global: `global.get` は `rt.g_<idx>` のフィールド参照として
/// 描画する。型（i32/i64/f32/f64/v128）を保持するが、描画文字列は型に
/// 依存しない（生成コードの `Runtime` フィールド型が型を決める）。
test "printer: global.get renders rt.g_N for every global type" {
  assert_eq(render_expr(GlobalGet(0, Int)), "  rt.g_0")
  assert_eq(render_expr(GlobalGet(1, Int64)), "  rt.g_1")
  assert_eq(render_expr(GlobalGet(2, Float)), "  rt.g_2")
  assert_eq(render_expr(GlobalGet(3, Double)), "  rt.g_3")
  assert_eq(render_expr(GlobalGet(4, V128)), "  rt.g_4")
  // 2 桁以上の添字もそのまま 10 進で付く。
  assert_eq(render_expr(GlobalGet(12, Int)), "  rt.g_12")
  assert_eq(render_stmt(Let("v_0", GlobalGet(7, Int64))), "  let v_0 = rt.g_7")
  assert_eq(render_stmt(Return(Some(GlobalGet(0, Int)))), "  return rt.g_0")
}

///|
/// Phase 7-global: `global.get` は原子的な式（フィールド参照）。二項演算子の
/// オペランドや呼び出し引数に置いても残余の括弧を付けず、優先順位規則は
/// 既存のまま（`Var` と同じ扱い）。
test "printer: global.get composes as an atomic expression" {
  assert_eq(
    render_expr(Bin(Add, GlobalGet(0, Int), Lit(MI32(1)))),
    "  rt.g_0 + 1",
  )
  assert_eq(
    render_expr(Bin(Mul, GlobalGet(0, Int), GlobalGet(1, Int))),
    "  rt.g_0 * rt.g_1",
  )
  assert_eq(
    render_expr(
      Call(Var("@rt.b2i"), [Cmp(I32Eq, GlobalGet(2, Int), Lit(MI32(0)))]),
    ),
    "  @rt.b2i(rt.g_2 == 0)",
  )
  assert_eq(
    render_expr(
      SimdExtract(I32x4, Bin(V128Xor, GlobalGet(3, V128), Var("p_0")), 1),
    ),
    "  @simd.i32x4_extract_lane(@simd.v128_xor(rt.g_3, p_0), 1).reinterpret_as_int()",
  )
}

///|
/// Phase 7-global: `global.set` は `rt.g_<idx> = <value>` の代入文として
/// 描画する。右辺は文脈なしの式（括弧規則は既存の代入文と同じ）。
test "printer: global.set renders assignment statements" {
  assert_eq(render_stmt(GlobalSet(0, Int, Var("v_0"))), "  rt.g_0 = v_0")
  assert_eq(
    render_stmt(GlobalSet(11, Int64, Lit(MI64(42L)))),
    "  rt.g_11 = 42L",
  )
  assert_eq(
    render_stmt(GlobalSet(2, Float, Bin(F32Add, Var("v_0"), Var("v_1")))),
    "  rt.g_2 = (v_0 + v_1)",
  )
  assert_eq(render_stmt(GlobalSet(3, Double, Var("v_2"))), "  rt.g_3 = v_2")
  assert_eq(
    render_stmt(GlobalSet(4, V128, SimdSplat(I32x4, Var("p_0")))),
    "  rt.g_4 = @simd.i32x4_splat(p_0.reinterpret_as_uint())",
  )
  // 負のリテラルは文頭では括弧を付けない（Let / Return と同じ規則）。
  assert_eq(render_stmt(GlobalSet(5, Int, Lit(MI32(-1)))), "  rt.g_5 = -1")
}

///|
/// Phase 7-global: get/set が混在する関数全体の golden。文の並び（get →
/// set → get → set）を Printer が並べ替えないこと、v128 global の
/// `rt.g_N` 参照とスカラー global の代入が同じ形で出ることを固定する。
test "printer: global get/set function golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: globals"],
    name: "f_0",
    params: [("p_0", Int)],
    result: V128,
    body: [
      Let("v_0", GlobalGet(0, Int)),
      GlobalSet(1, Int, Bin(Add, Var("v_0"), Var("p_0"))),
      Let("v_1", GlobalGet(2, V128)),
      GlobalSet(
        3,
        V128,
        SimdBitselect(Var("v_1"), GlobalGet(2, V128), Var("v_1")),
      ),
      GlobalSet(0, Int, Lit(MI32(7))),
      Return(Some(GlobalGet(4, V128))),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: globals\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> V128 {\n  let v_0 = rt.g_0\n  rt.g_1 = v_0 + p_0\n  let v_1 = rt.g_2\n  rt.g_3 = @simd.v128_bitselect(v_1, rt.g_2, v_1)\n  rt.g_0 = 7\n  return rt.g_4\n}\n",
  )
}

///|
/// Phase 7-call / Phase 7-indirect: Runtime の関数テーブル要素を callee にする
/// 呼び出し（直接呼び出しの `rt.fn_sig_<sig_id>[<slot>]` と間接呼び出しの
/// `rt.fn_sig_<sig_id>[_ci_p & mask]`）は `(rt.fn_sig_<sig_id>[...])(rt, args...)`
/// と描画する（callee が `Var` 以外なので括弧で包む）。通常の識別子 callee
/// （`@rt.*` / 同一パッケージ関数）は従来どおり括弧なし。
test "printer: runtime function table call is parenthesized" {
  let callee : MExpr = Index(Field(Var("rt"), "fn_sig_2"), Lit(MI32(1)))
  assert_eq(
    render_expr(Call(callee, [Var("rt"), Var("p_0"), Var("p_1")])),
    "  (rt.fn_sig_2[1])(rt, p_0, p_1)",
  )
  assert_eq(
    render_stmt(Expr(Call(callee, [Var("rt")]))),
    "  (rt.fn_sig_2[1])(rt)",
  )
  assert_eq(render_expr(Call(Var("f"), [Var("p_0")])), "  f(p_0)")
  // 1 結果の let 束縛と 0 結果の式文の golden。
  assert_eq(
    render_stmt(Let("v_3", Call(callee, [Var("rt"), Var("p_0")]))),
    "  let v_3 = (rt.fn_sig_2[1])(rt, p_0)",
  )
  assert_eq(
    render_stmt(Let("_", Call(callee, [Var("rt"), Var("p_0")]))),
    "  let _ = (rt.fn_sig_2[1])(rt, p_0)",
  )
  assert_eq(render_expr(Call(callee, [Var("rt")])), "  (rt.fn_sig_2[1])(rt)")
  // call_indirect の callee は `_ci_p & 0xFFFFF`（十進で 1048575）で引く。
  let ci_callee : MExpr = Index(
    Field(Var("rt"), "fn_sig_0"),
    Bin(And, Var("_ci_p"), Lit(MI32(0xFFFFF))),
  )
  assert_eq(
    render_expr(Call(ci_callee, [Var("rt"), Var("p_0")])),
    "  (rt.fn_sig_0[_ci_p & 1048575])(rt, p_0)",
  )
}

///|
/// Phase 7-indirect: call_indirect の trap 文と OOB bounds check の描画 golden。
/// 既存 MStmt の `If` / `Expr` / `Abort` と `Cmp` / `MethodCall` だけで
/// 表現し、AST variant は追加しない。
test "printer: call_indirect trap statements golden" {
  let f : MFunc = {
    doc: ["// wasm func #0: indirect"],
    name: "f_0",
    params: [("p_0", Int)],
    result: Int,
    body: [
      If(
        Cmp(
          I32GeU,
          Var("p_0"),
          MethodCall(
            Index(Field(Var("rt"), "tables"), Lit(MI32(0))),
            "length",
            [],
          ),
        ),
        [Expr(Abort(Lit(MStr("wasm trap: out of bounds table access"))))],
        [],
      ),
      Let("_ci_fidx", Call(Var("rt.table_get"), [Lit(MI32(0)), Var("p_0")])),
      If(
        Cmp(I32LtS, Var("_ci_fidx"), Lit(MI32(0))),
        [Expr(Abort(Lit(MStr("wasm trap: uninitialized table element"))))],
        [],
      ),
      Let("_ci_p", Index(Field(Var("rt"), "func_packed"), Var("_ci_fidx"))),
      If(
        Cmp(I32Ne, Bin(ShrS, Var("_ci_p"), Lit(MI32(20))), Lit(MI32(2))),
        [Expr(Abort(Lit(MStr("wasm trap: indirect call type mismatch"))))],
        [],
      ),
      Return(
        Some(
          Call(
            Index(
              Field(Var("rt"), "fn_sig_2"),
              Bin(And, Var("_ci_p"), Lit(MI32(0xFFFFF))),
            ),
            [Var("rt"), Var("p_0")],
          ),
        ),
      ),
    ],
  }
  assert_eq(
    print_func(f),
    "// wasm func #0: indirect\n///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  if p_0.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n    abort(\"wasm trap: out of bounds table access\")\n  } else {\n  }\n  let _ci_fidx = rt.table_get(0, p_0)\n  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n  let _ci_p = rt.func_packed[_ci_fidx]\n  if (_ci_p >> 20) != 2 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n  return (rt.fn_sig_2[_ci_p & 1048575])(rt, p_0)\n}\n",
  )
}

///|
fn memarg_unchecked_zero() -> MMemArg {
  { align: 0, offset: 0, addr_mode: AddrMemAddr, check_mode: AccessUnchecked, }
}

///|
/// Phase 10: メモリアクセスの addr_mode / check_mode 別描画（addr 省略・
/// 定数オフセット即値化・unchecked・check_v128/check_bytes 省略）。
test "printer: phase10 memory access modes render direct/unchecked forms" {
  let addr : MExpr = Var("v_0")
  let value : MExpr = Var("v_1")
  let direct_checked : MMemArg = {
    align: 2,
    offset: 0,
    addr_mode: AddrDirect,
    check_mode: AccessChecked,
  }
  let direct_checked_off : MMemArg = {
    align: 2,
    offset: 4,
    addr_mode: AddrDirect,
    check_mode: AccessChecked,
  }
  let direct_unchecked_off : MMemArg = {
    align: 2,
    offset: 4,
    addr_mode: AddrDirect,
    check_mode: AccessUnchecked,
  }
  let memaddr_unchecked : MMemArg = {
    align: 2,
    offset: 0,
    addr_mode: AddrMemAddr,
    check_mode: AccessUnchecked,
  }
  assert_eq(
    render_expr(MemLoad(I32, direct_checked, addr)),
    "  rt.mem.load_i32(v_0)",
  )
  assert_eq(
    render_expr(MemLoad(I32, direct_checked_off, addr)),
    "  rt.mem.load_i32(v_0 + 4)",
  )
  assert_eq(
    render_expr(MemLoad(I64, direct_unchecked_off, addr)),
    "  rt.mem.load_i64_unchecked(v_0 + 4)",
  )
  assert_eq(
    render_expr(MemLoad(I32S8, memarg_unchecked_zero(), addr)),
    "  rt.mem.load_i8_s_unchecked(@rt.mem_addr(v_0, 0))",
  )
  assert_eq(
    render_expr(MemStore(I32, direct_checked, addr, value)),
    "  rt.mem.store_i32(v_0, v_1)",
  )
  assert_eq(
    render_expr(MemStore(I64_32, direct_unchecked_off, addr, value)),
    "  rt.mem.store_i32_unchecked(v_0 + 4, v_1.to_int())",
  )
  // v128: check_v128 は checked のみ。unchecked は実効アドレスを直接渡す。
  assert_eq(
    render_expr(MemLoad(V128, direct_checked, addr)),
    "  @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(v_0))",
  )
  assert_eq(
    render_expr(MemLoad(V128, direct_unchecked_off, addr)),
    "  @simd.v128_load(_w2m_mem_data, v_0 + 4)",
  )
  assert_eq(
    render_expr(MemStore(V128, direct_unchecked_off, addr, value)),
    "  @simd.v128_store(_w2m_mem_data, v_0 + 4, v_1)",
  )
  // SIMD 拡張/splat load: check_bytes は checked のみ。
  assert_eq(
    render_expr(MemLoad(V128Load8Splat, direct_unchecked_off, addr)),
    "  @simd.v128_load8_splat(_w2m_mem_data, v_0 + 4)",
  )
  // lane load: checked は check_bytes、unchecked は直接。
  assert_eq(
    render_expr(MemLoadLane(Lane8, memarg(0, 0), 0, addr, value)),
    "  @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 1), v_1, 0)",
  )
  assert_eq(
    render_expr(MemLoadLane(Lane8, direct_checked, 0, addr, value)),
    "  @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(v_0, 1), v_1, 0)",
  )
  assert_eq(
    render_expr(MemLoadLane(Lane8, direct_unchecked_off, 0, addr, value)),
    "  @simd.v128_load8_lane(_w2m_mem_data, v_0 + 4, v_1, 0)",
  )
  // memaddr_unchecked は mem_addr を残したまま unchecked メソッドを使う。
  assert_eq(
    render_expr(MemLoad(F32, memaddr_unchecked, addr)),
    "  rt.mem.load_f32_unchecked(@rt.mem_addr(v_0, 0))",
  )
}

///|
test "printer: match statement renders grouped arms and default" {
  let f : MFunc = {
    doc: [],
    name: "dispatch",
    params: [("p_0", Int)],
    result: Int,
    body: [
      Match(
        Var("p_0"),
        [
          ([0, 2], [Return(Some(Lit(MI32(10))))]),
          ([1], [Return(Some(Lit(MI32(20))))]),
        ],
        [Return(Some(Lit(MI32(-1))))],
      ),
    ],
  }
  assert_eq(
    print_func(f),
    "///|\npub fn dispatch(rt : @rt.Runtime, p_0 : Int) -> Int {\n  match p_0 {\n    0 | 2 => {\n      return 10\n    }\n    1 => {\n      return 20\n    }\n    _ => {\n      return -1\n    }\n  }\n}\n",
  )
}

///|
test "printer: IfOnly renders without else branch" {
  let cond : MExpr = Cmp(I32LtS, Var("p_0"), Lit(MI32(10)))
  let stmt : MStmt = IfOnly(cond, [
    Expr(Abort(Lit(MStr("wasm trap: out of bounds memory access")))),
  ])
  let src = print_func({
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [stmt],
  })
  assert_true(
    src.contains(
      "  if p_0 < 10 {\n    abort(\"wasm trap: out of bounds memory access\")\n  }\n",
    ),
  )
  assert_false(src.contains("else"))
}

///|
test "printer: TryThrown elides try/catch when try body cannot raise wasm" {
  let pure_try : MStmt = TryThrown(
    [Let("v_0", Lit(MI32(7)))],
    "tag",
    "args",
    "skip",
    [Expr(Abort(Lit(MStr("unreachable"))))],
  )
  let pure_src = print_func({
    doc: [],
    name: "f_0",
    params: [],
    result: Unit,
    body: [pure_try],
  })
  assert_false(pure_src.contains("try {"))
  assert_false(pure_src.contains("@rt.Thrown"))
  assert_true(pure_src.contains("  let v_0 = 7\n"))

  let raising_try : MStmt = TryThrown(
    [Expr(Call(Var("host_fn"), []))],
    "tag",
    "args",
    "skip",
    [Expr(Abort(Lit(MStr("unreachable"))))],
  )
  let raising_src = print_func({
    doc: [],
    name: "f_1",
    params: [],
    result: Unit,
    body: [raising_try],
  })
  assert_true(raising_src.contains("try {"))
  assert_true(raising_src.contains("@rt.Thrown(tag, args, skip) => {"))
  assert_true(raising_src.contains("_ => abort(\"unreachable exception\")"))
}
