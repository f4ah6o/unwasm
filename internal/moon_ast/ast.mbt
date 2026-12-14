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
  // 参照型（table 要素・将来の参照 lower 用。Phase 2a の lower は生成しない）。
  // 描画は MoonBit の `Ref[T]` 表記に合わせる。
  Ref(MType)
}

///|
/// リテラル。演算を文字列で持たないため、定数は必ずこの型付きノードで表す。
/// - `MI32` / `MI64` は 10 進表記（i64 は `L` 接尾辞）で描画する。
/// - `MStr` は診断文字列（`abort` のメッセージ等）専用。演算コードを文字列で
///   合成する用途には使わない。
/// - `MUnit` は `()`。
/// 浮動小数点のビット保持リテラル（`F32Bits`/`F64Bits`）は Phase 2 で追加する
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
/// Phase 1 で Pretty Printer が描画するのは `Lit` / `Var` / `Bin` / `Abort` だけ。
/// Phase 2a で `Call`（除算 Runtime ヘルパ）と `If`（値返し if。Select）を実装した。
/// `MethodCall` 以降は Phase 2b 以降の予約で、Printer は到達したら明示的に
/// abort する（黙って別表現にしない）。
pub(all) enum MExpr {
  Lit(MLit)
  Var(String)
  Bin(MBinOp, MExpr, MExpr)
  Abort(MExpr)
  Call(MExpr, Array[MExpr]) // 自由関数呼び出し: callee, args（@rt.* / 同一パッケージ関数）
  If(MExpr, MExpr, MExpr) // 値返し if: 条件, then, else
  // 以下は Phase 2b 以降の予約（型のみ先行定義。Printer 未実装）。
  MethodCall(MExpr, String, Array[MExpr]) // レシーバ, メソッド名, 引数
  Tuple(Array[MExpr])
  Field(MExpr, String)
  Index(MExpr, MExpr)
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
/// 追加した。文 `If` / `While` / `LabeledWhile` / `LabeledBlock` は Phase 2b 以降。
pub(all) enum MStmt {
  Let(String, MExpr)
  LetMut(Array[MBind])
  Assign(MExpr, MExpr) // 代入先（変数・Index）, 値
  Expr(MExpr)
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
/// Phase 1 の診断文字列は ASCII の wasm trap メッセージのみなので、これで足りる。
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
/// 子式の描画。必要最小限の括弧だけを付ける（契約 §7.3）。
///
/// 規則:
/// - `parent_prec` より弱い結合の子には括弧を付ける。
/// - 右子が同じ優先順位のときは結合方向の曖昧さを避けるため常に括弧を付ける
///   （左結合演算子でも `a - (b - c)` / `a + (b + c)` は括弧を残す保守側）。
/// - 負の数値リテラルは演算子のオペランド位置では括弧で包む。
/// - `Var` / `Abort` は原子式（呼び出し相当）として括弧を付けない。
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
    // Phase 2b 以降の予約 variant。Printer 未実装のまま出力すると誤った
    // 文字列を生成してしまうため、明示的に失敗させる（契約 §1.5/§1.6）。
    MethodCall(_, _, _) =>
      abort("moon_ast: MethodCall is not supported by the phase 2a printer")
    Tuple(_) =>
      abort("moon_ast: Tuple is not supported by the phase 2a printer")
    Field(_, _) =>
      abort("moon_ast: Field is not supported by the phase 2a printer")
    Index(_, _) =>
      abort("moon_ast: Index is not supported by the phase 2a printer")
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
