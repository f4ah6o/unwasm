///|
/// 生成 MoonBit コードの型（契約 §7.1）。
///
/// Phase 1 で実際に lower されるのは `Int` / `Int64` / `Unit`。
/// `Float` / `Double` は Phase 2 以降の演算・リテラル整備に備えて型のみ定義する。
/// `Tuple` は複数値結果（契約 §8.1）の描画用。`Ref` 等は未定義（必要になった
/// Phase で追加する。文字列型・生テキスト型は追加しない）。
pub(all) enum MType {
  Unit
  Int
  Int64
  Float
  Double
  Tuple(Array[MType])
  // 参照型（table 要素・将来の参照 lower 用。Phase 3 の lower は生成しない）。
  // 描画は MoonBit の `Ref[T]` 表記に合わせる。
  Ref(MType)
}

///|
/// リテラル。演算を文字列で持たないため、定数は必ずこの型付きノードで表す。
/// - `MI32` / `MI64` は 10 進表記（i64 は `L` 接尾辞）で描画する。
/// - `MStr` は診断文字列（`abort` のメッセージ等）専用。演算コードを文字列で
///   合成する用途には使わない。
/// - `MUnit` は `()`。
/// 浮動小数点のビット保持リテラル（`F32Bits`/`F64Bits`）は Phase 4 で追加する
/// （design §7.3。十進小数へ変換してビットを失わないこと）。
pub(all) enum MLit {
  MI32(Int32)
  MI64(Int64)
  MStr(String)
  MUnit
}

///|
/// 二項演算子。優先順位は `bin_prec` を唯一の情報源とする。
/// `Ne` は Select の条件（i32 を Bool へ変換する `x != 0`）のために追加した
/// （設計 §7.2 の `MBinOp` は演算子を列挙しない。比較演算はプリミティブな
/// MoonBit 演算子として 1 段低い優先順位で描画する）。
pub(all) enum MBinOp {
  Add
  Mul
  Sub
  Ne
}

///|
/// 式。演算は構造化ノードのみで表現する（`Raw(String)` 等の文字列式は禁止）。
///
/// - Phase 1: `Lit` / `Var` / `Bin` / `Abort`。
/// - Phase 2a: `Call`（除算 Runtime ヘルパ）と `If`（値返し if。Select）。
/// - Phase 3: `Tuple`（多値 return）/`Field`/`Index`/`Break`/`Continue`。
///   `Break`/`Continue` のラベル名は `~` を付けない基底名で保持し、Printer が
///   MoonBit のラベル参照 `break <lbl>~` / `continue <lbl>~` へ描画する。
///   これらは文位置専用（式の子としては描画できない）。
///   `MethodCall` は将来のメソッド呼び出し用（Printer は実装済み。lower は未使用）。
pub(all) enum MExpr {
  Lit(MLit)
  Var(String)
  Bin(MBinOp, MExpr, MExpr)
  Abort(MExpr)
  Call(MExpr, Array[MExpr]) // 自由関数呼び出し: callee, args（@rt.* / 同一パッケージ関数）
  If(MExpr, MExpr, MExpr) // 値返し if: 条件, then, else
  MethodCall(MExpr, String, Array[MExpr]) // レシーバ, メソッド名, 引数
  Tuple(Array[MExpr]) // 多値（2 個以上）。0 個は `()`、1 個は描画不可
  Field(MExpr, String) // フィールド参照
  Index(MExpr, MExpr) // 配列・メモリアクセス
  Break(String, MExpr?) // ラベル付き break。値返しは Wasm の多値ブロック結果用
  Continue(String) // ラベル付き continue
}

///|
/// `let mut` 用の束縛（契約 §7.2）。1 つの文に複数の束縛を持てる。
/// `ty` は生成コードの型注釈、`expr` は初期化式（リテラル・変数・呼び出し等）。
pub(all) struct MBind {
  name : String
  ty : MType
  expr : MExpr
}

///|
/// 文。Phase 1 は平坦な let 列 + 終端のみ。
/// Phase 2a で `LetMut`（可変 local の宣言）と `Assign`（local.set / local.tee）を
/// 追加した。Phase 3 で構造化制御（`If` / `While` / `LabeledWhile` /
/// `LabeledBlock`）を追加した。
///
/// `LabeledWhile` / `LabeledBlock` のラベル名は `~` を付けない基底名で保持し、
/// Printer が `<lbl>~: while true {` / `<lbl>~: {` へ描画する。
pub(all) enum MStmt {
  Let(String, MExpr)
  LetMut(Array[MBind])
  Assign(MExpr, MExpr) // 代入先（変数・Index）, 値
  Expr(MExpr) // 式文（Unit 型の式のみ: abort / break / continue 等）
  If(MExpr, Array[MStmt], Array[MStmt]) // 文 if（cond, then, else）
  While(MExpr, Array[MStmt]) // 通常 while（ラベルなし）
  LabeledWhile(String, Array[MStmt]) // <lbl>~: while true { ... }
  LabeledBlock(String, Array[MStmt]) // <lbl>~: { ... }
  Return(MExpr?)
}

///|
/// 1 関数分の生成 AST。
/// `doc` は `"// wasm func #N: name"` 等の行コメント（改行は含めない）。
/// `result` の `Unit` は戻り値なし、`Tuple` は複数値結果を表す。
pub(all) struct MFunc {
  doc : Array[String]
  name : String
  params : Array[(String, MType)]
  result : MType
  body : Array[MStmt]
}

///|
/// 型の描画。複数値タプルは既存生成コードと同じ `(Int, Int64)` 形式
/// （`emitter_rt.mbt` の `results_to_mbt` と同じ区切り）。
fn mtype_str(ty : MType) -> String {
  match ty {
    Unit => "Unit"
    Int => "Int"
    Int64 => "Int64"
    Float => "Float"
    Double => "Double"
    Ref(inner) => "Ref[" + mtype_str(inner) + "]"
    Tuple(items) => {
      let sb = StringBuilder()
      sb.write_char('(')
      for i, item in items {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(mtype_str(item))
      }
      sb.write_char(')')
      sb.to_string()
    }
  }
}

///|
/// 文字列リテラルのエスケープ。`\n` / `\t` / `\r` / `\\` / `"` のみ扱う。
/// 診断文字列は ASCII の wasm trap メッセージのみなので、これで足りる。
fn escape_str(s : String) -> String {
  let sb = StringBuilder()
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    match c {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\t' => sb.write_string("\\t")
      '\r' => sb.write_string("\\r")
      _ => sb.write_char(c)
    }
  }
  sb.to_string()
}

///|
/// リテラルの描画。i64 は `L` 接尾辞を付ける（例: `42L`, `-2L`）。
fn lit_str(lit : MLit) -> String {
  match lit {
    MI32(v) => v.to_string()
    MI64(v) => v.to_string() + "L"
    MStr(s) => "\"" + escape_str(s) + "\""
    MUnit => "()"
  }
}

///|
/// 二項演算の優先順位（大きいほど強く結合）。
/// 不等号（Ne）= 1、加減（Add/Sub）= 2、乗算（Mul）= 3。
/// 比較・除算等を追加するときはこの表だけを更新する。
fn bin_prec(op : MBinOp) -> Int32 {
  match op {
    Mul => 3
    Add | Sub => 2
    Ne => 1
  }
}

///|
fn bin_str(op : MBinOp) -> String {
  match op {
    Add => "+"
    Mul => "*"
    Sub => "-"
    Ne => "!="
  }
}

///|
/// ラベル宣言・参照の MoonBit 表記。AST は基底名 `lbl` を保持し、
/// Printer が必ず `~` を付ける（部分適用で不整合を作らない）。
fn label_str(lbl : String) -> String {
  lbl + "~"
}

///|
/// 子式の描画。必要最小限の括弧だけを付ける（契約 §7.3）。
///
/// 規則:
/// - `parent_prec` より弱い結合の子には括弧を付ける。
/// - 右子が同じ優先順位のときは結合方向の曖昧さを避けるため常に括弧を付ける
///   （左結合演算子でも `a - (b - c)` / `a + (b + c)` は括弧を残す保守側）。
/// - 負の数値リテラルは演算子のオペランド位置では括弧で包む。
/// - `Var` / `Abort` / 呼び出し / フィールド / インデックス / タプルは原子式
///   （呼び出し相当）として扱い、外側の括弧を付けない。
/// - タプルは 2 個以上のみ描画可能。0 個は `()`、1 個は MoonBit に対応表記が
///   無いため明示的に abort する（黙って括弧だけにしない）。
fn expr_str(e : MExpr, parent_prec : Int32, is_right : Bool) -> String {
  match e {
    Lit(lit) => {
      let s = lit_str(lit)
      let need = match lit {
        MI32(v) => v < 0 && parent_prec > 0
        MI64(v) => v < 0L && parent_prec > 0
        _ => false
      }
      if need {
        "(" + s + ")"
      } else {
        s
      }
    }
    Var(name) => name
    Abort(msg) => "abort(" + expr_str(msg, 0, false) + ")"
    Bin(op, lhs, rhs) => {
      let prec = bin_prec(op)
      let l = expr_str(lhs, prec, false)
      let r = expr_str(rhs, prec, true)
      let body = l + " " + bin_str(op) + " " + r
      let need = prec < parent_prec || (is_right && prec == parent_prec)
      if need {
        "(" + body + ")"
      } else {
        body
      }
    }
    // 自由関数呼び出し（`@rt.i32_div_s(a, b)` 等）。callee は識別子パス
    // （`Var("@rt.i32_div_s")`）を渡す。演算文字列の組み立ては行わない。
    // 呼び出しは原子的な式として描画し、外側の括弧は付けない。
    Call(callee, args) => {
      let sb = StringBuilder()
      sb.write_string(expr_str(callee, 4, false))
      sb.write_char('(')
      for i, arg in args {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(expr_str(arg, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    // メソッド呼び出し（`recv.name(args)`）。レシーバは原子的な式だけを
    // そのまま置き、複合式は括弧で包む。
    MethodCall(recv, name, args) => {
      let sb = StringBuilder()
      sb.write_string(expr_str(recv, 4, false))
      sb.write_char('.')
      sb.write_string(name)
      sb.write_char('(')
      for i, arg in args {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(expr_str(arg, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    // 値返し if。文脈（二項演算のオペランド等）では保守的に括弧で包む。
    If(cond, then_expr, else_expr) => {
      let body = "if " +
        expr_str(cond, 0, false) +
        " { " +
        expr_str(then_expr, 0, false) +
        " } else { " +
        expr_str(else_expr, 0, false) +
        " }"
      if parent_prec > 0 {
        "(" + body + ")"
      } else {
        body
      }
    }
    Tuple(items) =>
      match items.length() {
        0 => "()"
        1 =>
          abort(
            "moon_ast: a 1-element Tuple is not representable in MoonBit (use the element directly)",
          )
        _ => {
          let sb = StringBuilder()
          sb.write_char('(')
          for i, item in items {
            if i > 0 {
              sb.write_string(", ")
            }
            sb.write_string(expr_str(item, 0, false))
          }
          sb.write_char(')')
          sb.to_string()
        }
      }
    Field(base, name) => expr_str(base, 4, false) + "." + name
    Index(base, index) =>
      expr_str(base, 4, false) + "[" + expr_str(index, 0, false) + "]"
    // break / continue は文位置専用。式の子（parent_prec > 0）としては
    // MoonBit に対応表記が無いため明示的に失敗させる。
    Break(lbl, value) => {
      if parent_prec > 0 {
        abort("moon_ast: break is only representable in statement position")
      }
      match value {
        None => "break " + label_str(lbl)
        Some(expr) => "break " + label_str(lbl) + " " + expr_str(expr, 0, false)
      }
    }
    Continue(lbl) => {
      if parent_prec > 0 {
        abort("moon_ast: continue is only representable in statement position")
      }
      "continue " + label_str(lbl)
    }
  }
}

///|
fn indent_str(n : Int32) -> String {
  let sb = StringBuilder()
  for i = 0; i < n; i = i + 1 {
    sb.write_char(' ')
  }
  sb.to_string()
}

///|
/// 文の並びを 1 段深いインデントで描画する。
fn stmt_lines_block(
  sb : StringBuilder,
  stmts : Array[MStmt],
  indent : Int32,
) -> Unit {
  for stmt in stmts {
    stmt_lines(sb, stmt, indent)
  }
}

///|
/// 文の描画。インデントは 2 スペース固定。
fn stmt_lines(sb : StringBuilder, stmt : MStmt, indent : Int32) -> Unit {
  let pad = indent_str(indent)
  match stmt {
    Let(name, expr) =>
      sb.write_string(
        pad + "let " + name + " = " + expr_str(expr, 0, false) + "\n",
      )
    // 可変 bind: 1 bind = 1 行（`let mut <name> : <T> = <expr>`）。
    // 空配列は何も出さない（決定論的）。
    LetMut(binds) =>
      for b in binds {
        sb.write_string(
          pad +
          "let mut " +
          b.name +
          " : " +
          mtype_str(b.ty) +
          " = " +
          expr_str(b.expr, 0, false) +
          "\n",
        )
      }
    Assign(lhs, rhs) =>
      sb.write_string(
        pad + expr_str(lhs, 0, false) + " = " + expr_str(rhs, 0, false) + "\n",
      )
    Expr(expr) => sb.write_string(pad + expr_str(expr, 0, false) + "\n")
    If(cond, then_stmts, else_stmts) => {
      sb.write_string(pad + "if " + expr_str(cond, 0, false) + " {\n")
      stmt_lines_block(sb, then_stmts, indent + 2)
      sb.write_string(pad + "} else {\n")
      stmt_lines_block(sb, else_stmts, indent + 2)
      sb.write_string(pad + "}\n")
    }
    While(cond, body) => {
      sb.write_string(pad + "while " + expr_str(cond, 0, false) + " {\n")
      stmt_lines_block(sb, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    LabeledWhile(lbl, body) => {
      sb.write_string(pad + label_str(lbl) + ": while true {\n")
      stmt_lines_block(sb, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    LabeledBlock(lbl, body) => {
      sb.write_string(pad + label_str(lbl) + ": {\n")
      stmt_lines_block(sb, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    Return(None) => sb.write_string(pad + "return\n")
    Return(Some(expr)) =>
      sb.write_string(pad + "return " + expr_str(expr, 0, false) + "\n")
  }
}

///|
/// Pretty Printer。AST から決定的にソース文字列を生成する唯一の場所。
///
/// 出力形式（生成フォーマット契約）:
/// - `doc` の各行 → `///|` → 1 行シグネチャ
///   `pub fn <name>(rt : @rt.Runtime, p_0 : T, ...) -> R {`
/// - 本体は 2 スペース、末尾 `}` + 改行 1 個。
/// - 関数間の空行は出さない（呼び出し側の連結規則に合わせる）。
pub fn print_func(f : MFunc) -> String {
  let sb = StringBuilder()
  for line in f.doc {
    sb.write_string(line + "\n")
  }
  sb.write_string("///|\n")
  sb.write_string("pub fn " + f.name + "(rt : @rt.Runtime")
  for pair in f.params {
    let (name, ty) = pair
    sb.write_string(", " + name + " : " + mtype_str(ty))
  }
  sb.write_string(") -> " + mtype_str(f.result) + " {\n")
  for stmt in f.body {
    stmt_lines(sb, stmt, 2)
  }
  sb.write_string("}\n")
  sb.to_string()
}
