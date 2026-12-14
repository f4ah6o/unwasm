///|
pub(all) suberror LowerError {
  LowerError(String)
}

///|
/// SSI 型 → MoonBit 型。Phase 1 の対象は `i32` / `i64` のみ（design §5.9 の関数適格性）。
/// f32/f64/v128/funcref/externref は、対応する MType の lower 規則（浮動小数点の
/// ビット保持・参照表現）が決まるまで LowerError にする（黙って Int 等へ変換しない）。
fn lower_type(
  fname : String,
  what : String,
  ty : @ssa.SType,
) -> @moon_ast.MType raise LowerError {
  match ty {
    I32 => Int
    I64 => Int64
    other =>
      raise LowerError(
        "phase 1 does not lower \{ssa_type_name(other)} typed \{what} (in \{fname})",
      )
  }
}

///|
/// 診断用の SSI 型名（dump と同じ小文字表記）。
fn ssa_type_name(ty : @ssa.SType) -> String {
  match ty {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
  }
}

///|
/// 診断用の型列表記（例: `[i32, i32]`）。
fn ssa_types_str(types : Array[@ssa.SType]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, ty in types {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(ssa_type_name(ty))
  }
  sb.write_char(']')
  sb.to_string()
}

///|
/// 診断用の関数形状。LowerError に含めて「どの Func が未対応だったか」を特定できる
/// ようにする（冪等・決定的な文字列）。
fn func_shape(name : String, f : @ssa.Func) -> String {
  let sb = StringBuilder()
  sb.write_string("func ")
  sb.write_string(name)
  sb.write_string(" params=")
  sb.write_string(ssa_types_str(f.params))
  sb.write_string(" results=")
  sb.write_string(ssa_types_str(f.results))
  sb.write_string(" mutable_locals=")
  sb.write_string(f.mutable_locals.length().to_string())
  sb.to_string()
}

///|
/// 診断用の領域形状。
fn region_shape(r : @ssa.Region) -> String {
  let sb = StringBuilder()
  sb.write_string("region label=")
  match r.label {
    Some(label) => {
      sb.write_string("L")
      sb.write_string(label.index.to_string())
    }
    None => sb.write_string("none")
  }
  sb.write_string(" params=")
  sb.write_string(ssa_types_str(r.params))
  sb.write_string(" param_values=")
  sb.write_string(r.param_values.length().to_string())
  sb.write_string(" results=")
  sb.write_string(ssa_types_str(r.results))
  sb.write_string(" value_params=")
  sb.write_string(r.value_param_count.to_string())
  sb.write_string(" value_results=")
  sb.write_string(r.value_result_count.to_string())
  sb.to_string()
}

///|
/// 診断用の SSI OpKind 名。
fn op_kind_name(kind : @ssa.OpKind) -> String {
  match kind {
    @ssa.Const(_, _) => "Const"
    @ssa.Bin(_, _, _, _) => "Bin"
    @ssa.Drop(_) => "Drop"
    @ssa.Block(_, _, _) => "Block"
    @ssa.Loop(_, _, _) => "Loop"
    @ssa.If(_, _, _, _, _) => "If"
    @ssa.BrIf(_, _, _) => "BrIf"
  }
}

///|
/// Phase 1 で lower する二項演算。`BinOp` に演算が増えたらここへ追加する
/// （追加漏れはコンパイラの網羅性検査で検出される）。
fn lower_bin(op : @ssa.BinOp) -> @moon_ast.MBinOp {
  match op {
    I32Add => Add
    I32Mul => Mul
  }
}

///|
/// Phase 1 で lower する定数。
/// f32/f64 はビットを保持するリテラル（`MLit::F32Bits` 等）を Phase 2 で追加してから
/// 対応する。十進小数へ変換してビットを失う経路は作らない（契約 §7.3）。
fn lower_const(
  fname : String,
  lit : @ssa.ConstLit,
) -> @moon_ast.MLit raise LowerError {
  match lit {
    I32(v) => MI32(v)
    I64(v) => MI64(v)
    F32Bits(bits) =>
      raise LowerError(
        "phase 1 does not lower f32 constants (F32Bits(\{bits}) in \{fname})",
      )
    F64Bits(bits) =>
      raise LowerError(
        "phase 1 does not lower f64 constants (F64Bits(\{bits}) in \{fname})",
      )
  }
}

///|
/// SSA 値の決定的な変数名。関数引数は `p_<id>`、演算結果は `v_<id>`（契約 §8.2）。
/// Builder は引数を value 0..params-1 に割り当てる（契約 §4）。
fn value_name(id : @ssa.ValueId, param_count : Int32) -> String {
  if id.index >= 0 && id.index < param_count {
    "p_" + id.index.to_string()
  } else {
    "v_" + id.index.to_string()
  }
}

///|
/// 値 ID の範囲検査。範囲外は LowerError（panic や誤変換を避ける）。
fn check_value_id(
  id : @ssa.ValueId,
  count : Int32,
  what : String,
) -> Unit raise LowerError {
  if id.index < 0 || id.index >= count {
    raise LowerError(
      "\{what}: value v_\{id.index} is out of range (values=\{count})",
    )
  }
}

///|
/// 終端が持つ値の一覧を返す。関数本体の通常出口は `yield`（design §4.2/§6.1-7。
/// 領域 results = Func.results）と `return` の両方を許し、どちらも return 文へ lower する。
/// 分岐終端は LowerError（黙って return に読み替えない）。
///
/// Phase 2 以降: `Br`/`BrTable` はラベル付き block / while true と結果 slot へ、
/// ネスト領域の `Yield` は領域結果 slot への書き込みになる。
fn terminator_values(
  fname : String,
  term : @ssa.Terminator,
) -> Array[@ssa.ValueId] raise LowerError {
  match term {
    @ssa.Return(args) => args
    @ssa.Yield(args) => args
    @ssa.Unreachable => []
    @ssa.Br(label, args) =>
      raise LowerError(
        "phase 1 does not lower the br terminator (L\{label.index}, args=\{args.length()} in \{fname})",
      )
    @ssa.BrTable(index, labels, args) =>
      raise LowerError(
        "phase 1 does not lower the br_table terminator (v_\{index.index}, \{labels.length()} labels, args=\{args.length()} in \{fname})",
      )
  }
}

///|
/// SSI Func → 型付き MoonBit AST。
///
/// # Phase 1 の範囲
/// - 単一領域（関数本体のみ）・平坦な let 列。状態運搬・ローカル・分岐・多値は未対応。
/// - 対応型: `i32` / `i64` のみ。`f32`/`f64`/`v128`/`funcref`/`externref` の
///   パラメータ・結果は LowerError（Root の適格性判定でも `type:<name>` で除外される）。
/// - 対応演算: `i32.const` / `i64.const`、`i32.add`、`i32.mul`。
/// - 対応終端: `return` / `yield`（関数本体の通常出口。0/1 値）と
///   `unreachable`（`abort("wasm trap: unreachable")`）。
/// - 未対応形状は必ず `LowerError`。黙って別の式・別の型へ変換しない（契約 §1.6）。
///
/// # 将来の拡張点（設計メモ。Phase 2 以降に実装する）
/// - 可変 local / 状態: `mutable_locals` を `let mut l_<n> : T` として宣言し、領域 params の
///   状態引数を入口で受け、`Yield`/`Br`/`Return` の全出口で並列コピーする。
///   コピーは全ソースを一時変数へ退避してから書く（契約 §8.3–8.4）。
/// - 分岐: `Br` はラベル付き block + 結果 slot、`BrTable` は `while true` + ラベル配列と
///   `break`/`continue`、`If` は文 `if` + 両枝から結果 slot へ書く。
/// - 複数値: `f.results.length() > 1` は `MType::Tuple` とタプル式（`MExpr::Tuple`）で
///   lower する。Pretty Printer は Tuple 型を描画できる（`(Int, Int64)`）。
///   ただし `tools/common/codegen.mbt` の `parse_chunk_funcs` は戻り型を空白区切りで
///   読むため、多値結果を生成物に出す Phase では codegen 側の追随が必要（既知の制約）。
/// - f32/f64: `MLit` にビット保持リテラルを追加し、Printer で
///   `@rt.f32_from_bits(...)` / `@rt.f64_from_bits(...)` へ描画する（契約 §7.3）。
/// - 式復元・CSE は Phase 11 の独立パス。lower は「1 演算 = 1 let」を原則とし、
///   ここでは純粋値の未使用 let を落とす決定論的 DCE だけを行う（契約 §8.5）。
pub fn lower_func(
  name : String,
  doc : Array[String],
  f : @ssa.Func,
) -> @moon_ast.MFunc raise LowerError {
  let p_count = f.params.length()
  let n_values = f.values.length()
  let shape = func_shape(name, f)
  // Phase 1 が前提とする形か（Verifier と同じ検査）。崩れていたら変換しない。
  if n_values < p_count {
    raise LowerError(
      "invalid func shape: param count \{p_count} exceeds the value table \{n_values} (\{shape})",
    )
  }
  if f.mutable_locals.length() != 0 {
    raise LowerError(
      "phase 1 does not lower mutable locals (state threading is phase 2): \{shape}",
    )
  }
  if f.body.label is Some(_) ||
    f.body.params.length() != 0 ||
    f.body.param_values.length() != 0 ||
    f.body.value_param_count != 0 {
    raise LowerError(
      "phase 1 only lowers an unlabeled function-body region with no block params: \{region_shape(f.body)} (\{shape})",
    )
  }
  if f.body.results.length() != f.results.length() ||
    f.body.value_result_count != f.results.length() {
    raise LowerError(
      "function-body region results \{ssa_types_str(f.body.results)} (value_results=\{f.body.value_result_count}) do not match function results \{ssa_types_str(f.results)}: \{shape}",
    )
  }
  for i, ty in f.body.results {
    if ty != f.results[i] {
      raise LowerError(
        "function-body region result \{i} type \{ssa_type_name(ty)} does not match function result type \{ssa_type_name(f.results[i])}: \{shape}",
      )
    }
  }
  for i = 0; i < p_count; i = i + 1 {
    if f.values[i] != f.params[i] {
      raise LowerError(
        "param \{i} type \{ssa_type_name(f.values[i])} in the value table does not match the signature type \{ssa_type_name(f.params[i])} (\{shape})",
      )
    }
  }
  let params : Array[(String, @moon_ast.MType)] = []
  for i, ty in f.params {
    params.push(
      (value_name({ index: i, }, p_count), lower_type(name, "param \{i}", ty)),
    )
  }
  let result = match f.results.length() {
    0 => @moon_ast.Unit
    1 => lower_type(name, "result", f.results[0])
    _ =>
      raise LowerError(
        "phase 1 does not lower multi-value results \{ssa_types_str(f.results)}: \{shape}",
      )
  }
  // 終端を先に検査し、return に使われる値を DCE の生存集合へ入れる。
  let term_args = terminator_values(name, f.body.term)
  // `unreachable` 終端は戻り値を要求しない（型は top）。
  // `return` / `yield` は関数 results と同じ arity を要求する。
  match f.body.term {
    @ssa.Return(_) | @ssa.Yield(_) =>
      if term_args.length() != f.results.length() {
        raise LowerError(
          "invalid return arity \{term_args.length()} for function results \{ssa_types_str(f.results)}: \{shape}",
        )
      }
    _ => ()
  }
  let used = FixedArray::make(n_values, false)
  for id in term_args {
    check_value_id(id, n_values, "return value in \{name}")
    used[id.index] = true
  }
  // 全オペランドの値 ID を先に範囲検査する（DCE の配列アクセスを安全にする）。
  let ops = f.body.ops
  for op in ops {
    match op.kind {
      @ssa.Const(_, out) =>
        check_value_id(out, n_values, "const result in \{name}")
      @ssa.Bin(_, lhs, rhs, out) => {
        check_value_id(lhs, n_values, "bin lhs in \{name}")
        check_value_id(rhs, n_values, "bin rhs in \{name}")
        check_value_id(out, n_values, "bin result in \{name}")
      }
      structural =>
        raise LowerError(
          "phase 1 does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
        )
    }
  }
  // 決定論的 DCE（契約 §8.5）: const / bin は純粋かつ非 trap なので、終端から
  // 到達できない値の let は出力しない。逆順に走査して生存 op を確定する。
  let keep = FixedArray::make(ops.length(), false)
  for i = ops.length() - 1; i >= 0; i = i - 1 {
    match ops[i].kind {
      @ssa.Const(_, out) => if used[out.index] { keep[i] = true }
      @ssa.Bin(_, lhs, rhs, out) =>
        if used[out.index] {
          keep[i] = true
          used[lhs.index] = true
          used[rhs.index] = true
        }
      structural =>
        raise LowerError(
          "phase 1 does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
        )
    }
  }
  let body : Array[@moon_ast.MStmt] = []
  let defined = FixedArray::make(n_values, false)
  for i = 0; i < p_count; i = i + 1 {
    defined[i] = true
  }
  for i, op in ops {
    if !keep[i] {
      continue
    }
    match op.kind {
      @ssa.Const(lit, out) => {
        if defined[out.index] {
          raise LowerError(
            "invalid SSA: value v_\{out.index} is defined more than once in \{name}",
          )
        }
        defined[out.index] = true
        body.push(
          @moon_ast.Let(
            value_name(out, p_count),
            @moon_ast.Lit(lower_const(name, lit)),
          ),
        )
      }
      @ssa.Bin(binop, lhs, rhs, out) => {
        if !defined[lhs.index] || !defined[rhs.index] {
          raise LowerError(
            "invalid SSA: bin \{lower_bin_name(binop)} uses a value before its definition in \{name} (lhs=v_\{lhs.index}, rhs=v_\{rhs.index}, out=v_\{out.index})",
          )
        }
        if defined[out.index] {
          raise LowerError(
            "invalid SSA: value v_\{out.index} is defined more than once in \{name}",
          )
        }
        defined[out.index] = true
        body.push(
          @moon_ast.Let(
            value_name(out, p_count),
            @moon_ast.Bin(
              lower_bin(binop),
              @moon_ast.Var(value_name(lhs, p_count)),
              @moon_ast.Var(value_name(rhs, p_count)),
            ),
          ),
        )
      }
      structural =>
        raise LowerError(
          "phase 1 does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
        )
    }
  }
  match f.body.term {
    @ssa.Unreachable =>
      body.push(
        @moon_ast.Expr(
          @moon_ast.Abort(
            @moon_ast.Lit(@moon_ast.MStr("wasm trap: unreachable")),
          ),
        ),
      )
    @ssa.Return(_) | @ssa.Yield(_) => {
      for i, id in term_args {
        if !defined[id.index] {
          raise LowerError(
            "invalid SSA: return uses v_\{id.index} before its definition in \{name}",
          )
        }
        if f.values[id.index] != f.results[i] {
          raise LowerError(
            "invalid SSA: return value v_\{id.index} type \{ssa_type_name(f.values[id.index])} does not match function result type \{ssa_type_name(f.results[i])} in \{name}",
          )
        }
      }
      match term_args.length() {
        0 => body.push(@moon_ast.Return(None))
        1 =>
          body.push(
            @moon_ast.Return(
              Some(@moon_ast.Var(value_name(term_args[0], p_count))),
            ),
          )
        _ =>
          raise LowerError(
            "phase 1 does not lower multi-value returns (\{term_args.length()} values in \{shape})",
          )
      }
    }
    // terminator_values が Br / BrTable を拒否済み。
    _ => raise LowerError("phase 1 does not lower this terminator in \{name}")
  }
  { doc, name, params, result, body, }
}

///|
/// 診断用の SSI BinOp 名。
fn lower_bin_name(op : @ssa.BinOp) -> String {
  match op {
    I32Add => "i32.add"
    I32Mul => "i32.mul"
  }
}

///|
pub impl Show for LowerError with fn output(self, logger) {
  match self {
    LowerError(msg) => logger.write_string(msg)
  }
}
