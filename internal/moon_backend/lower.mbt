///|
pub(all) suberror LowerError {
  LowerError(String)
}

///|
/// SSI 型 → MoonBit 型。Phase 2a の対象は `i32` / `i64` のみ（design §5.9 の関数適格性）。
/// f32/f64/v128/funcref/externref は、対応する MType の lower 規則（浮動小数点の
/// ビット保持・参照表現）が決まるまで LowerError にする（黙って Int 等へ変換しない）。
fn lower_type(
  fname : String,
  what : String,
  ty : @ssa.SType,
) -> @moon_ast.MType raise LowerError {
  match ty {
    I32 => @moon_ast.Int
    I64 => @moon_ast.Int64
    other =>
      raise LowerError(
        "phase 2a does not lower \{ssa_type_name(other)} typed \{what} (in \{fname})",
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
  sb.write_string(" locals=")
  sb.write_string(f.locals.length().to_string())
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
    @ssa.LocalGet(_, _) => "LocalGet"
    @ssa.LocalSet(_, _) => "LocalSet"
    @ssa.LocalTee(_, _, _) => "LocalTee"
    @ssa.Select(_, _, _, _) => "Select"
    @ssa.Block(_, _, _) => "Block"
    @ssa.Loop(_, _, _) => "Loop"
    @ssa.If(_, _, _, _, _) => "If"
    @ssa.BrIf(_, _, _) => "BrIf"
  }
}

///|
/// 除算（trap し得る）か。lower は Call を出し、DCE は未使用でも残す。
fn bin_is_div(op : @ssa.BinOp) -> Bool {
  match op {
    I32DivS | I32DivU | I64DivS | I64DivU => true
    _ => false
  }
}

///|
/// 二項演算のオペランド型と結果型（lower/検証の唯一の情報源）。
fn bin_operand_types(op : @ssa.BinOp) -> (@ssa.SType, @ssa.SType, @ssa.SType) {
  match op {
    I32Add | I32Mul | I32DivS | I32DivU => (I32, I32, I32)
    I64DivS | I64DivU => (I64, I64, I64)
  }
}

///|
/// 二項演算を構造化 AST へ lower する。除算は Legacy と同じ Runtime ヘルパを
/// `Call` として呼ぶ（trap 文言・評価順序は Legacy の `emitter_rt.mbt` と同一）。
/// 演算を文字列で組み立てる経路は作らない。
fn lower_bin_expr(
  op : @ssa.BinOp,
  lhs : @moon_ast.MExpr,
  rhs : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match op {
    I32Add => @moon_ast.Bin(@moon_ast.Add, lhs, rhs)
    I32Mul => @moon_ast.Bin(@moon_ast.Mul, lhs, rhs)
    I32DivS => @moon_ast.Call(@moon_ast.Var("@rt.i32_div_s"), [lhs, rhs])
    I32DivU => @moon_ast.Call(@moon_ast.Var("@rt.i32_div_u"), [lhs, rhs])
    I64DivS => @moon_ast.Call(@moon_ast.Var("@rt.i64_div_s"), [lhs, rhs])
    I64DivU => @moon_ast.Call(@moon_ast.Var("@rt.i64_div_u"), [lhs, rhs])
  }
}

///|
/// lower する定数。f32/f64 はビットを保持するリテラル（`MLit::F32Bits` 等）を
/// 追加してから対応する。十進小数へ変換してビットを失う経路は作らない（契約 §7.3）。
fn lower_const(
  fname : String,
  lit : @ssa.ConstLit,
) -> @moon_ast.MLit raise LowerError {
  match lit {
    I32(v) => @moon_ast.MI32(v)
    I64(v) => @moon_ast.MI64(v)
    F32Bits(bits) =>
      raise LowerError(
        "phase 2a does not lower f32 constants (F32Bits(\{bits}) in \{fname})",
      )
    F64Bits(bits) =>
      raise LowerError(
        "phase 2a does not lower f64 constants (F64Bits(\{bits}) in \{fname})",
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
/// 可変 local の決定的な変数名。Wasm の local index をそのまま使う
/// （Legacy の `let mut l_<idx>` と同じ綴り。contract §8.4）。
fn local_name(idx : Int32) -> String {
  "l_" + idx.to_string()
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
/// 値の型検査（範囲検査済みの ID に対して使う）。
fn check_value_type(
  fname : String,
  f : @ssa.Func,
  id : @ssa.ValueId,
  expected : @ssa.SType,
  what : String,
) -> Unit raise LowerError {
  let actual = f.values[id.index]
  if actual != expected {
    raise LowerError(
      "\{what} v_\{id.index} has type \{ssa_type_name(actual)}, expected \{ssa_type_name(expected)} (in \{fname})",
    )
  }
}

///|
/// local index の範囲検査。
fn check_local_index(
  fname : String,
  idx : Int32,
  n_locals : Int32,
) -> Unit raise LowerError {
  if idx < 0 || idx >= n_locals {
    raise LowerError(
      "local index \{idx} is out of range (locals = \{n_locals}) in \{fname}",
    )
  }
}

///|
/// local idx が `mutable_locals` に含まれることの検査。
/// Phase 2a の IR 規約（design §4.4 改訂）では、LocalGet/Set/Tee の対象は
/// 可変 local のみで、不変 local は Builder がゼロ値 Const に置換する。
fn require_mutable_local(
  fname : String,
  what : String,
  idx : Int32,
  f : @ssa.Func,
) -> Unit raise LowerError {
  if !f.is_mutable_local(idx) {
    raise LowerError(
      "phase 2a only lowers \{what} of mutable locals: local \{idx} is not in mutable_locals (in \{fname})",
    )
  }
}

///|
/// local index の型（パラメータ領域は `params`、それ以降は `locals`）。
fn local_type_at(f : @ssa.Func, param_count : Int32, idx : Int32) -> @ssa.SType {
  if idx < param_count {
    f.params[idx]
  } else {
    f.locals[idx - param_count]
  }
}

///|
/// 可変 local のゼロ初期化リテラル（design §4.4）。i32/i64 のみ Phase 2a の対象。
fn mutable_local_zero(
  fname : String,
  idx : Int32,
  ty : @ssa.SType,
) -> @moon_ast.MLit raise LowerError {
  match ty {
    I32 => @moon_ast.MI32(0)
    I64 => @moon_ast.MI64(0L)
    other =>
      raise LowerError(
        "phase 2a does not lower mutable local l_\{idx} of type \{ssa_type_name(other)} (in \{fname})",
      )
  }
}

///|
/// 終端が持つ値の一覧を返す。関数本体の通常出口は `yield`（design §4.2/§6.1-7。
/// 領域 results = Func.results）と `return` の両方を許し、どちらも return 文へ lower する。
/// 分岐終端は LowerError（黙って return に読み替えない）。
///
/// Phase 2b 以降: `Br`/`BrTable` はラベル付き block / while true と結果 slot へ、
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
        "phase 2b does not lower the br terminator (L\{label.index}, args=\{args.length()} in \{fname})",
      )
    @ssa.BrTable(index, labels, args) =>
      raise LowerError(
        "phase 2b does not lower the br_table terminator (v_\{index.index}, \{labels.length()} labels, args=\{args.length()} in \{fname})",
      )
  }
}

///|
/// SSI Func → 型付き MoonBit AST。
///
/// # Phase 2a の範囲
/// - 単一領域（関数本体のみ）・平坦な let 列。
/// - 可変 local は関数先頭の `let mut l_<idx> : <T> = <ゼロ値>` として宣言し、
///   `LocalGet`/`LocalSet`/`LocalTee` を参照・代入へ lower する。
/// - `Select` は値返し if 式（`if <cond> != 0 { a } else { b }`）へ、
///   `i32/i64.div_s`/`div_u` は `@rt.i32_div_s(...)` 等の `Call` へ lower する。
///   `Drop` は no-op（効果のある定義演算は DCE しない）。
/// - 対応型: `i32` / `i64` のみ。`f32`/`f64`/`v128`/`funcref`/`externref` の
///   パラメータ・結果は LowerError（Root の適格性判定でも `type:<name>` で除外される）。
/// - 対応終端: `return` / `yield`（関数本体の通常出口。0/1 値）と
///   `unreachable`（`abort("wasm trap: unreachable")`）。
/// - 未対応形状は必ず `LowerError`。黙って別の式・別の型へ変換しない（契約 §1.6）。
///
/// # 状態モデル（Phase 2a）
/// - Builder が関数入口に置く合成ゼロ初期化 `Const`（`pos < 0`）は
///   `let mut l_<idx>` の初期化式に吸収し、通常の `let v_N = 0` を出さない。
///   ただし同じ ValueId を `LocalGet` が出力として定義している場合は、その
///   `let v_N = l_<idx>` が定義を持つ。どちらも無い純粋なゼロ値（不変 local の
///   ゼロ値が直接使われる場合等）は通常の `let` として lower する。
/// - 状態写像そのものは IR に持たない（design §4.4）ため、lower は ops の順序と
///   `LocalGet`/`LocalSet`/`LocalTee` の出力だけでコードを組み立てる。
///
/// # 将来の拡張点（設計メモ。Phase 2b 以降に実装する）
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
  let n_locals = p_count + f.locals.length()
  let shape = func_shape(name, f)
  // Phase 1 が前提とする形か（Verifier と同じ検査）。崩れていたら変換しない。
  if n_values < p_count {
    raise LowerError(
      "invalid func shape: param count \{p_count} exceeds the value table \{n_values} (\{shape})",
    )
  }
  if f.body.label is Some(_) ||
    f.body.params.length() != 0 ||
    f.body.param_values.length() != 0 ||
    f.body.value_param_count != 0 {
    raise LowerError(
      "phase 2a only lowers an unlabeled function-body region with no block params: \{region_shape(f.body)} (\{shape})",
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
  // mutable_locals の範囲・昇順・一意を検査する（宣言順を決定論にする）。
  for i, idx in f.mutable_locals {
    check_local_index(name, idx, n_locals)
    if i > 0 && f.mutable_locals[i - 1] >= idx {
      raise LowerError(
        "mutable_locals must be strictly ascending and unique (got \{idx} after \{f.mutable_locals[i - 1]}) in \{name}",
      )
    }
  }
  // local_inits: 合成ゼロ初期化 Const と local idx の対応（design §4.4 改訂）。
  // 可変な非パラメータ local には必ず 1 つ存在する。lower はこの対応で init Const を
  // `let mut l_<idx>` に吸収する（暗黙の並び順に依存しない）。
  let init_local = FixedArray::make(n_values, -1)
  let mut prev_init_idx : Int32 = -1
  for entry in f.local_inits {
    let (idx, vid) = entry
    check_local_index(name, idx, n_locals)
    check_value_id(vid, n_values, "local init value in \{name}")
    if idx <= prev_init_idx {
      raise LowerError(
        "local_inits must be strictly ascending by local index (got \{idx} after \{prev_init_idx}) in \{name}",
      )
    }
    prev_init_idx = idx
    let init_ty = local_type_at(f, p_count, idx)
    check_value_type(name, f, vid, init_ty, "local init value")
    if vid.index < p_count {
      raise LowerError(
        "local init value v\{vid.index} must not be a function argument in \{name}",
      )
    }
    // 防御: 対応する合成 init Const がゼロ値であること（Verifier と二重検査）。
    let mut zero_ok = false
    for op in f.body.ops {
      match op.kind {
        @ssa.Const(lit, out) =>
          if out.index == vid.index {
            zero_ok = lower_zero_lit_ok(lit)
          }
        _ => ()
      }
    }
    if !zero_ok {
      raise LowerError(
        "local init value v\{vid.index} must be a zero literal Const in \{name}",
      )
    }
    if f.is_mutable_local(idx) {
      init_local[vid.index] = idx
    }
  }
  for idx in f.mutable_locals {
    if idx >= p_count {
      let mut found = false
      for entry in f.local_inits {
        let (init_idx, _) = entry
        if init_idx == idx {
          found = true
        }
      }
      if !found {
        raise LowerError(
          "invalid func shape: mutable local l_\{idx} has no synthetic zero-init in local_inits (\{shape})",
        )
      }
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
        "phase 2a does not lower multi-value results \{ssa_types_str(f.results)}: \{shape}",
      )
  }
  // 可変 local の宣言（関数先頭）。可変パラメータは関数引数値から、
  // 非パラメータは型別ゼロ値を初期化式にする（design §4.4）。
  let mut_binds : Array[@moon_ast.MBind] = []
  for idx in f.mutable_locals {
    let ty = local_type_at(f, p_count, idx)
    let mty = lower_type(name, "mutable local l_\{idx}", ty)
    let init = if idx < p_count {
      @moon_ast.Var(value_name({ index: idx, }, p_count))
    } else {
      @moon_ast.Lit(mutable_local_zero(name, idx, ty))
    }
    mut_binds.push({ name: local_name(idx), ty: mty, expr: init, })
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
  // 全オペランドの値 ID を先に範囲・型検査する（DCE の配列アクセスを安全にする）。
  let ops = f.body.ops
  for op in ops {
    match op.kind {
      @ssa.Const(_, out) =>
        check_value_id(out, n_values, "const result in \{name}")
      @ssa.Bin(binop, lhs, rhs, out) => {
        check_value_id(lhs, n_values, "bin lhs in \{name}")
        check_value_id(rhs, n_values, "bin rhs in \{name}")
        check_value_id(out, n_values, "bin result in \{name}")
        let (lhs_ty, rhs_ty, out_ty) = bin_operand_types(binop)
        check_value_type(name, f, lhs, lhs_ty, "bin lhs")
        check_value_type(name, f, rhs, rhs_ty, "bin rhs")
        check_value_type(name, f, out, out_ty, "bin result")
      }
      @ssa.LocalGet(idx, out) => {
        check_local_index(name, idx, n_locals)
        require_mutable_local(name, "local.get", idx, f)
        check_value_id(out, n_values, "local.get result in \{name}")
        let local_ty = local_type_at(f, p_count, idx)
        check_value_type(name, f, out, local_ty, "local.get result")
      }
      @ssa.LocalSet(idx, value) => {
        check_local_index(name, idx, n_locals)
        require_mutable_local(name, "local.set", idx, f)
        check_value_id(value, n_values, "local.set value in \{name}")
        let local_ty = local_type_at(f, p_count, idx)
        check_value_type(name, f, value, local_ty, "local.set value")
      }
      @ssa.LocalTee(idx, value, out) => {
        check_local_index(name, idx, n_locals)
        require_mutable_local(name, "local.tee", idx, f)
        check_value_id(value, n_values, "local.tee value in \{name}")
        check_value_id(out, n_values, "local.tee result in \{name}")
        let local_ty = local_type_at(f, p_count, idx)
        check_value_type(name, f, value, local_ty, "local.tee value")
        check_value_type(name, f, out, local_ty, "local.tee result")
      }
      @ssa.Select(cond, then_v, else_v, out) => {
        check_value_id(cond, n_values, "select condition in \{name}")
        check_value_id(then_v, n_values, "select then value in \{name}")
        check_value_id(else_v, n_values, "select else value in \{name}")
        check_value_id(out, n_values, "select result in \{name}")
        check_value_type(name, f, cond, I32, "select condition")
        let branch_ty = f.values[then_v.index]
        check_value_type(name, f, else_v, branch_ty, "select else value")
        check_value_type(name, f, out, branch_ty, "select result")
        // 枝の型が lower 可能（i32/i64）であることを先に確かめる。
        let _ = lower_type(name, "select branch", branch_ty)
      }
      @ssa.Drop(value) =>
        check_value_id(value, n_values, "drop value in \{name}")
      structural =>
        raise LowerError(
          "phase 2b does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
        )
    }
  }
  // `LocalGet` の出力として使われる値（= 現在の状態値の別名）。合成ゼロ初期化
  // Const がこの別名になっている場合、その let は LocalGet 側が定義する。
  let get_alias = FixedArray::make(n_values, false)
  for op in ops {
    match op.kind {
      @ssa.LocalGet(_, out) => get_alias[out.index] = true
      _ => ()
    }
  }
  // 決定論的 DCE（契約 §8.5）。純粋な const/add/mul/local.get/select は終端から
  // 到達できない値を落とす。除算（may_trap）と local.set/tee（状態更新）は
  // 未使用でも残す。`drop` 自体はコードを出さないが、そのオペランドの定義演算は
  // 効果がある限り残る（Drop は効果を消さない。design §4.3/§4.4）。
  let keep = FixedArray::make(ops.length(), false)
  for i = ops.length() - 1; i >= 0; i = i - 1 {
    match ops[i].kind {
      @ssa.Const(_, out) =>
        if used[out.index] {
          // 可変 local の合成ゼロ初期化は LocalGet の let（後続の状態値の別名）か
          // `let mut` 宣言に吸収する。別名が無く値として使われる場合
          // （不変 local のゼロ値等）だけ通常の let を出す。
          if init_local[out.index] >= 0 && get_alias[out.index] {
            ()
          } else {
            keep[i] = true
          }
        }
      @ssa.Bin(binop, lhs, rhs, out) =>
        if bin_is_div(binop) {
          keep[i] = true
          used[lhs.index] = true
          used[rhs.index] = true
        } else if used[out.index] {
          keep[i] = true
          used[lhs.index] = true
          used[rhs.index] = true
        }
      @ssa.LocalGet(_, out) => if used[out.index] { keep[i] = true }
      @ssa.LocalSet(_, value) => {
        keep[i] = true
        used[value.index] = true
      }
      @ssa.LocalTee(_, value, _) => {
        keep[i] = true
        used[value.index] = true
      }
      @ssa.Select(cond, then_v, else_v, out) =>
        if used[out.index] {
          keep[i] = true
          used[cond.index] = true
          used[then_v.index] = true
          used[else_v.index] = true
        }
      @ssa.Drop(_) => ()
      structural =>
        raise LowerError(
          "phase 2b does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
        )
    }
  }
  let body : Array[@moon_ast.MStmt] = []
  if mut_binds.length() > 0 {
    body.push(@moon_ast.LetMut(mut_binds))
  }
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
        // 可変 local の合成ゼロ初期化は LocalGet の let / `let mut l_<idx>` に
        // 吸収済み（keep が立つのは直接値として使われる場合のみ）。
        if init_local[out.index] >= 0 && get_alias[out.index] {
          continue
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
            lower_bin_expr(
              binop,
              @moon_ast.Var(value_name(lhs, p_count)),
              @moon_ast.Var(value_name(rhs, p_count)),
            ),
          ),
        )
      }
      @ssa.LocalGet(idx, out) =>
        // 同一 ValueId の別名（複数の local.get が同じ状態値を指す場合・
        // ゼロ初期化 Const やパラメータ値との別名）は 1 回だけ定義する。
        if !defined[out.index] {
          defined[out.index] = true
          body.push(
            @moon_ast.Let(
              value_name(out, p_count),
              @moon_ast.Var(local_name(idx)),
            ),
          )
        }
      @ssa.LocalSet(idx, value) => {
        if !defined[value.index] {
          raise LowerError(
            "invalid SSA: local.set uses v_\{value.index} before its definition in \{name}",
          )
        }
        body.push(
          @moon_ast.Assign(
            @moon_ast.Var(local_name(idx)),
            @moon_ast.Var(value_name(value, p_count)),
          ),
        )
      }
      @ssa.LocalTee(idx, value, out) => {
        if !defined[value.index] {
          raise LowerError(
            "invalid SSA: local.tee uses v_\{value.index} before its definition in \{name}",
          )
        }
        body.push(
          @moon_ast.Assign(
            @moon_ast.Var(local_name(idx)),
            @moon_ast.Var(value_name(value, p_count)),
          ),
        )
        // tee の出力が後続で使われる場合だけ `let v = <value>` を出す
        // （未使用 let を増やさない）。value と同一 ValueId の別名なら出さない。
        if used[out.index] && !defined[out.index] {
          defined[out.index] = true
          body.push(
            @moon_ast.Let(
              value_name(out, p_count),
              @moon_ast.Var(value_name(value, p_count)),
            ),
          )
        }
      }
      @ssa.Select(cond, then_v, else_v, out) => {
        if !defined[cond.index] ||
          !defined[then_v.index] ||
          !defined[else_v.index] {
          raise LowerError(
            "invalid SSA: select uses a value before its definition in \{name} (cond=v_\{cond.index}, then=v_\{then_v.index}, else=v_\{else_v.index}, out=v_\{out.index})",
          )
        }
        if defined[out.index] {
          raise LowerError(
            "invalid SSA: value v_\{out.index} is defined more than once in \{name}",
          )
        }
        defined[out.index] = true
        // Wasm の select 条件は i32。MoonBit の if は Bool なので `!= 0` を挟む
        // （Legacy の Nonzero と同じ）。
        body.push(
          @moon_ast.Let(
            value_name(out, p_count),
            @moon_ast.If(
              @moon_ast.Bin(
                @moon_ast.Ne,
                @moon_ast.Var(value_name(cond, p_count)),
                @moon_ast.Lit(@moon_ast.MI32(0)),
              ),
              @moon_ast.Var(value_name(then_v, p_count)),
              @moon_ast.Var(value_name(else_v, p_count)),
            ),
          ),
        )
      }
      @ssa.Drop(_) => ()
      structural =>
        raise LowerError(
          "phase 2b does not lower structural ops (OpKind::\{op_kind_name(structural)} in \{name})",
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
            "phase 2a does not lower multi-value returns (\{term_args.length()} values in \{shape})",
          )
      }
    }
    // terminator_values が Br / BrTable を拒否済み。
    _ => raise LowerError("phase 2b does not lower this terminator in \{name}")
  }
  { doc, name, params, result, body, }
}

///|
/// 診断用の SSI BinOp 名。
fn lower_bin_name(op : @ssa.BinOp) -> String {
  match op {
    I32Add => "i32.add"
    I32Mul => "i32.mul"
    I32DivS => "i32.div_s"
    I32DivU => "i32.div_u"
    I64DivS => "i64.div_s"
    I64DivU => "i64.div_u"
  }
}

///|
pub impl Show for LowerError with fn output(self, logger) {
  match self {
    LowerError(msg) => logger.write_string(msg)
  }
}

///|
/// 合成ゼロ初期化のリテラルがゼロか（design §4.4）。
fn lower_zero_lit_ok(lit : @ssa.ConstLit) -> Bool {
  match lit {
    I32(0) | I64(0L) | F32Bits(0) | F64Bits(0) => true
    _ => false
  }
}
