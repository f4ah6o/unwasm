///|
/// Step 2: Adaptive Loop Unrolling（カウントループのガード付きバージョニング＋4x アンロール）。
///
/// `simd_opt.mbt` の `rewrite_stmts` が生成した（インライン境界検査付きの）MFunc に対して
/// 後段で動作する。対象は「IV（可変ローカル）を step ずつ進め、`iv < limit` の間だけ回る」
/// ストレートラインのカウントループで、すべてのメモリアクセスの実効アドレスが
/// `base + (iv << shift)`（または `base + iv`）のアフィン形で表せるもの。
///
/// 変換は次の 2 段:
/// 1. ループ入口で 1 回だけ安全ガードを評価する。ガードは全アクセスについて
///    - `iv >= 0`, `limit >= 0`, `iv < limit`
///    - `limit << shift + span <= 0x7FFFFFFF`（32bit 符号付きでラップしない）
///    - `byte_len <= 0x7FFFFFFF`（符号なし/符号付き比較の一致）
///    - `(limit << shift) + span <= byte_len` かつ `base <= byte_len - ((limit << shift) + span)`
///    を符号なし比較で確認する。満たせば fast-path、満たさなければ元の checked ループへ。
/// 2. fast-path では、境界検査ガード（`if _w2m_a > _w2m_mem_lim_S { abort(...) }` と
///    対応する `if _w2m_mem_lim_S < 0 { abort(...) }`）だけを厳密に取り除き、
///    本体が小さいループは 4 コピー＋残余 1x ループへ、大きい本体は 1x ループのまま
///    検査だけを外す。slow-path は元の checked ループを一切変更せずに残す。
///
/// 安全性の要点:
/// - 取り除くガードは「`_w2m_mem_lim_<S>` と `_w2m_a` の符号なし比較」という既知の形だけ。
///   条件の左辺がアフィンでない、あるいはガードで `S` をカバーできない場合はループごと
///   対象外にして元のループをそのまま残す（検査を失わない）。
/// - 呼び出し・`memory.grow`・atomic/bulk 命令・グローバル更新・return/raise・
///   入れ子ループ・入れ子分岐（ループ出口と既知の境界検査以外）を含む本体は対象外。
/// - アンロールの各コピーは IV ローカルの更新（`iv_slot = iv + step`）をそのまま含むため、
///   コピー順に iv, iv+step, iv+2*step, iv+3*step が使われ、リダクション等の
///   ループ運搬状態も元の評価順で更新される。SSA の `let` 名衝突はコピーごとの
///   ラベル付きブロックで回避する。

///|
/// アンロール係数（4 = 4 コピー＋残余 1x）。コピー/単純整数ループ向け。
let lu_unroll_factor : Int32 = 4

///|
/// V128 のループ運搬状態（リダクション）を持つループ向けの係数。
/// K1-K3 のネイティブ計測で 4x より 2x が速かった（レジスタ圧）ため 2x とする。
let lu_unroll_reduction_factor : Int32 = 2

///|
/// 本体がこの文数以下のときだけアンロールする（それ以上は 1x バージョニング）。
let lu_unroll_max_stmts : Int32 = 16

///|
/// 本体の式ノード数がこの値以下のときだけ 4x アンロールする。
let lu_unroll_max_expr_nodes : Int32 = 96

///|
/// 1x バージョニングも行う本体サイズの上限。これを超える大きなループは完全に据え置く。
let lu_version_max_stmts : Int32 = 48

///|
/// ループ本体の複製倍率。`One` は複製なし、`Two`/`Four` は明示倍率、
/// `Adaptive` は現行の適応選択（SIMD リダクションは 2x、それ以外は本体が
/// 小さいとき 4x、大きいとき 1x）を表す。
pub(all) enum LoopFactor {
  One
  Two
  Four
  Adaptive
}

///|
/// ループ変換の計画。ガード付きバージョニング（fast/slow 分岐）の有無と
/// 複製倍率を独立に指定する。
/// - `guard = true`: 入口ガードが成り立てば境界検査を除いた fast ループを実行し、
///   成り立たなければ元の checked ループ（slow）をそのまま実行する。
/// - `guard = false`: fast/slow 分岐を作らず、元の checked ループを複製するだけ。
///   各コピーは元の検査・制御フローを保持する（`One` なら無変換）。
pub(all) struct LoopOptPlan {
  guarded : Bool
  factor : LoopFactor
}

///|
pub fn LoopOptPlan::new(guarded : Bool, factor : LoopFactor) -> LoopOptPlan {
  { guarded, factor, }
}

///|
/// 現行の既定動作: ガード付きバージョニング＋適応アンロール。
pub fn LoopOptPlan::current() -> LoopOptPlan {
  { guarded: true, factor: LoopFactor::Adaptive, }
}

///|
/// 完全に無効（元ループを一切変更しない）。
pub fn LoopOptPlan::off() -> LoopOptPlan {
  { guarded: false, factor: LoopFactor::One, }
}

///|
/// ガード付きバージョニングのみ（1x の fast/slow、複製なし）。
pub fn LoopOptPlan::guard_only() -> LoopOptPlan {
  { guarded: true, factor: LoopFactor::One, }
}

///|
/// ガードなし・指定倍率の checked アンロール。
pub fn LoopOptPlan::checked_unroll(factor : LoopFactor) -> LoopOptPlan {
  { guarded: false, factor, }
}

///|
/// Counted-loop pass が実際に適用した件数（lower 統計へ渡す）。
priv struct LoopTransformStats {
  mut guard_applied : Int32
  mut unroll_applied : Int32
  mut copies : Int32
}

///|
fn loop_transform_stats_empty() -> LoopTransformStats {
  { guard_applied: 0, unroll_applied: 0, copies: 0, }
}

///|
/// 明示倍率を数値から引く（1/2/4 以外は None）。`Adaptive` は別途指定する。
pub fn LoopFactor::from_copies(copies : Int32) -> LoopFactor? {
  match copies {
    1 => Some(LoopFactor::One)
    2 => Some(LoopFactor::Two)
    4 => Some(LoopFactor::Four)
    _ => None
  }
}

///|
/// 明示倍率のコピー数。`Adaptive` は None。
pub fn LoopFactor::fixed_copies(self : LoopFactor) -> Int32? {
  match self {
    LoopFactor::One => Some(1)
    LoopFactor::Two => Some(2)
    LoopFactor::Four => Some(4)
    LoopFactor::Adaptive => None
  }
}

///|
priv struct LuCtx {
  letmut_names : Map[String, Bool]
  v128_mut_names : Map[String, Bool]
  defined_names : Map[String, Bool]
  labels : Map[String, Bool]
  mut next_id : Int32
}

///|
priv struct LuReq {
  base : @moon_ast.MExpr
  shift : Int32
  span : Int32
}

///|
priv struct LuAccess {
  addr : @moon_ast.MExpr
  span : Int32
  unchecked : Bool
  v128 : Bool
}

///|
priv struct LuPlan {
  iv_slot : String
  limit_expr : @moon_ast.MExpr
  step : Int32
  fast_core : Array[@moon_ast.MStmt]
  exit_target : String
  wrapper_label : String?
  reqs : Array[LuReq]
  simd_pressure : Bool
  /// 0 = Shape A（入口/先頭 exit + 末尾 continue）、1 = Shape B（末尾 continue-if + break）、
  /// 2 = Shape C（末尾 break-if）。
  shape : Int32
  /// Shape B の末尾 continue 条件（元の向きのまま）。
  bottom_cond : @moon_ast.MExpr?
  /// Shape B の末尾 break 先。
  bottom_exit : String
}

///|
/// Step 0 統合で `If` の空 else が `IfOnly(cond, then)` に変わる可能性があるため、
/// If 系文の分解はここに集約する。rebase 時は `IfOnly` の 1 行を足すだけでよい。
fn lu_if_parts(
  stmt : @moon_ast.MStmt,
) -> (@moon_ast.MExpr, Array[@moon_ast.MStmt], Array[@moon_ast.MStmt])? {
  match stmt {
    @moon_ast.If(cond, then_s, else_s) => Some((cond, then_s, else_s))
    @moon_ast.IfOnly(cond, then_s) => Some((cond, then_s, []))
    _ => None
  }
}

///|
fn lu_parse_span(name : String) -> Int32? {
  let prefix = "_w2m_mem_lim_"
  let plen = prefix.length()
  if name.length() <= plen || !name.has_prefix(prefix) {
    return None
  }
  let mut v : Int64 = 0L
  for i = plen; i < name.length(); i = i + 1 {
    let c = name.code_unit_at(i).to_int()
    if c < 48 || c > 57 {
      return None
    }
    v = v * 10L + (c - 48).to_int64()
    if v > 0x7FFFFFFFL {
      return None
    }
  }
  Some(v.to_int())
}

///|
fn lu_is_oob_abort(stmt : @moon_ast.MStmt) -> Bool {
  match stmt {
    @moon_ast.Expr(@moon_ast.Abort(@moon_ast.Lit(@moon_ast.MStr(msg)))) =>
      msg == "wasm trap: out of bounds memory access"
    _ => false
  }
}

///|
fn lu_is_continue(stmt : @moon_ast.MStmt, lbl : String) -> Bool {
  match stmt {
    @moon_ast.Expr(@moon_ast.Continue(c)) => c == lbl
    _ => false
  }
}

///|
fn lu_is_break(stmt : @moon_ast.MStmt) -> String? {
  match stmt {
    @moon_ast.Expr(@moon_ast.Break(t, None)) => Some(t)
    _ => None
  }
}

///|
fn lu_collect_names(
  stmts : Array[@moon_ast.MStmt],
  letmut_names : Map[String, Bool],
  v128_mut_names : Map[String, Bool],
  defined : Map[String, Bool],
  labels : Map[String, Bool],
) -> Unit {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(name, _) => defined[name] = true
      @moon_ast.LetMut(binds) =>
        for b in binds {
          letmut_names[b.name] = true
          defined[b.name] = true
          if b.ty is @moon_ast.V128 {
            v128_mut_names[b.name] = true
          }
        }
      @moon_ast.While(_, b) =>
        lu_collect_names(b, letmut_names, v128_mut_names, defined, labels)
      @moon_ast.LabeledWhile(lbl, b) => {
        labels[lbl] = true
        lu_collect_names(b, letmut_names, v128_mut_names, defined, labels)
      }
      @moon_ast.LabeledBlock(lbl, b) => {
        labels[lbl] = true
        lu_collect_names(b, letmut_names, v128_mut_names, defined, labels)
      }
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          lu_collect_names(arm.1, letmut_names, v128_mut_names, defined, labels)
        }
        lu_collect_names(
          default_s, letmut_names, v128_mut_names, defined, labels,
        )
      }
      @moon_ast.TryThrown(b, _, _, _, h) => {
        lu_collect_names(b, letmut_names, v128_mut_names, defined, labels)
        lu_collect_names(h, letmut_names, v128_mut_names, defined, labels)
      }
      _ =>
        match lu_if_parts(stmt) {
          Some((_, t, e)) => {
            lu_collect_names(t, letmut_names, v128_mut_names, defined, labels)
            lu_collect_names(e, letmut_names, v128_mut_names, defined, labels)
          }
          None => ()
        }
    }
  }
}

///|
fn lu_fresh_name(ctx : LuCtx, base : String) -> String {
  while true {
    let id = ctx.next_id
    ctx.next_id = id + 1
    let name = "_lu_" + base + id.to_string()
    if !ctx.defined_names.contains(name) && !ctx.labels.contains(name) {
      ctx.defined_names[name] = true
      return name
    }
  }
  "_lu_unreachable"
}

///|
fn lu_fresh_label(ctx : LuCtx, base : String) -> String {
  while true {
    let id = ctx.next_id
    ctx.next_id = id + 1
    let name = "_lu" + base + id.to_string()
    if !ctx.defined_names.contains(name) && !ctx.labels.contains(name) {
      ctx.labels[name] = true
      return name
    }
  }
  "_lu_unreachable"
}

///|
fn lu_is_pure_method(name : String) -> Bool {
  match name {
    "reinterpret_as_uint"
    | "reinterpret_as_int"
    | "reinterpret_as_int64"
    | "reinterpret_as_uint64"
    | "reinterpret_as_float"
    | "reinterpret_as_double"
    | "to_int"
    | "to_int64"
    | "to_uint"
    | "to_uint64"
    | "to_byte"
    | "to_double"
    | "to_float"
    | "size"
    | "length" => true
    _ => false
  }
}

///|
fn lu_expr_is_pure_invariant(
  expr : @moon_ast.MExpr,
  assigned : Map[String, Bool],
  env_keys : Map[String, Bool],
) -> Bool {
  match expr {
    @moon_ast.Lit(_) => true
    @moon_ast.Var(name) => !assigned.contains(name) && !env_keys.contains(name)
    @moon_ast.GlobalGet(_, _) => true
    @moon_ast.Bin(op, l, r) =>
      match op {
        @moon_ast.Div | @moon_ast.Rem => false
        _ =>
          lu_expr_is_pure_invariant(l, assigned, env_keys) &&
          lu_expr_is_pure_invariant(r, assigned, env_keys)
      }
    @moon_ast.Un(_, x) => lu_expr_is_pure_invariant(x, assigned, env_keys)
    @moon_ast.Cmp(_, l, r) =>
      lu_expr_is_pure_invariant(l, assigned, env_keys) &&
      lu_expr_is_pure_invariant(r, assigned, env_keys)
    @moon_ast.If(c, t, e) =>
      lu_expr_is_pure_invariant(c, assigned, env_keys) &&
      lu_expr_is_pure_invariant(t, assigned, env_keys) &&
      lu_expr_is_pure_invariant(e, assigned, env_keys)
    @moon_ast.MethodCall(recv, name, args) => {
      if !lu_is_pure_method(name) ||
        !lu_expr_is_pure_invariant(recv, assigned, env_keys) {
        return false
      }
      for a in args {
        if !lu_expr_is_pure_invariant(a, assigned, env_keys) {
          return false
        }
      }
      true
    }
    @moon_ast.SimdExtract(_, x, _) =>
      lu_expr_is_pure_invariant(x, assigned, env_keys)
    @moon_ast.SimdSplat(_, x) =>
      lu_expr_is_pure_invariant(x, assigned, env_keys)
    _ => false
  }
}

///|
/// メモリ読み書き・呼び出し・trap を起こさず、評価順を動かしても観測できない式。
/// Shape A で exit 検査より前に現れる `let` 束縛（例: `let v = l_iv`）を、
/// fast ループの先頭検査へ安全に持ち上げられるか判定するために使う。
fn lu_expr_is_pure_readonly(expr : @moon_ast.MExpr) -> Bool {
  match expr {
    @moon_ast.Lit(_) | @moon_ast.Var(_) | @moon_ast.GlobalGet(_, _) => true
    @moon_ast.Bin(op, l, r) =>
      match op {
        @moon_ast.Div | @moon_ast.Rem => false
        _ => lu_expr_is_pure_readonly(l) && lu_expr_is_pure_readonly(r)
      }
    @moon_ast.Un(_, x) => lu_expr_is_pure_readonly(x)
    @moon_ast.Cmp(_, l, r) =>
      lu_expr_is_pure_readonly(l) && lu_expr_is_pure_readonly(r)
    @moon_ast.If(c, t, e) =>
      lu_expr_is_pure_readonly(c) &&
      lu_expr_is_pure_readonly(t) &&
      lu_expr_is_pure_readonly(e)
    @moon_ast.MethodCall(recv, name, args) => {
      if !lu_is_pure_method(name) || !lu_expr_is_pure_readonly(recv) {
        return false
      }
      for a in args {
        if !lu_expr_is_pure_readonly(a) {
          return false
        }
      }
      true
    }
    @moon_ast.SimdExtract(_, x, _) | @moon_ast.SimdSplat(_, x) =>
      lu_expr_is_pure_readonly(x)
    @moon_ast.Tuple(xs) => {
      for x in xs {
        if !lu_expr_is_pure_readonly(x) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn lu_resolve_expr(
  expr : @moon_ast.MExpr,
  env : Map[String, @moon_ast.MExpr],
  depth : Int32,
) -> @moon_ast.MExpr {
  if depth > 32 {
    return expr
  }
  match expr {
    @moon_ast.Var(name) =>
      match env.get(name) {
        Some(e) => lu_resolve_expr(e, env, depth + 1)
        None => expr
      }
    @moon_ast.Bin(op, l, r) =>
      @moon_ast.Bin(
        op,
        lu_resolve_expr(l, env, depth + 1),
        lu_resolve_expr(r, env, depth + 1),
      )
    @moon_ast.Un(op, x) => @moon_ast.Un(op, lu_resolve_expr(x, env, depth + 1))
    @moon_ast.Cmp(op, l, r) =>
      @moon_ast.Cmp(
        op,
        lu_resolve_expr(l, env, depth + 1),
        lu_resolve_expr(r, env, depth + 1),
      )
    @moon_ast.If(c, t, e) =>
      @moon_ast.If(
        lu_resolve_expr(c, env, depth + 1),
        lu_resolve_expr(t, env, depth + 1),
        lu_resolve_expr(e, env, depth + 1),
      )
    @moon_ast.MethodCall(recv, name, args) => {
      let new_args : Array[@moon_ast.MExpr] = []
      for a in args {
        new_args.push(lu_resolve_expr(a, env, depth + 1))
      }
      @moon_ast.MethodCall(
        lu_resolve_expr(recv, env, depth + 1),
        name,
        new_args,
      )
    }
    @moon_ast.Call(callee, args) => {
      let new_args : Array[@moon_ast.MExpr] = []
      for a in args {
        new_args.push(lu_resolve_expr(a, env, depth + 1))
      }
      @moon_ast.Call(lu_resolve_expr(callee, env, depth + 1), new_args)
    }
    _ => expr
  }
}

///|
fn lu_flatten_add(
  expr : @moon_ast.MExpr,
  terms : Array[@moon_ast.MExpr],
) -> Unit {
  match expr {
    @moon_ast.Bin(@moon_ast.Add, l, r) => {
      lu_flatten_add(l, terms)
      lu_flatten_add(r, terms)
    }
    _ => terms.push(expr)
  }
}

///|
/// 実効アドレス式を `base + (iv << shift)`（または `base + iv`）に正規化する。
/// `parallels` はプライマリ IV と同じ step で並行更新されるポインタローカルで、
/// `q = iv + (q - iv)`（ループ不変）として base 側に差分を繰り込む。
/// iv に依存しない項だけを base にまとめ、それ以外（iv の非線形項や複数の iv 項、
/// 可変変数を含む項）は None を返す。
fn lu_match_affine(
  expr : @moon_ast.MExpr,
  iv : String,
  assigned : Map[String, Bool],
  env_keys : Map[String, Bool],
  parallels : Map[String, Bool],
) -> (@moon_ast.MExpr, Int32)? {
  let terms : Array[@moon_ast.MExpr] = []
  lu_flatten_add(expr, terms)
  let mut shift : Int32? = None
  let base_terms : Array[@moon_ast.MExpr] = []
  for t in terms {
    let mut scaled : Int32? = None
    match t {
      @moon_ast.Var(name) =>
        if name == iv {
          scaled = Some(0)
        } else if parallels.contains(name) {
          scaled = Some(0)
          base_terms.push(
            @moon_ast.Bin(@moon_ast.Sub, @moon_ast.Var(name), @moon_ast.Var(iv)),
          )
        }
      @moon_ast.Bin(
        @moon_ast.Shl,
        @moon_ast.Var(name),
        @moon_ast.Lit(@moon_ast.MI32(sh)),
      ) =>
        if sh >= 0 && sh <= 30 {
          if name == iv {
            scaled = Some(sh)
          } else if parallels.contains(name) {
            scaled = Some(sh)
            let delta : @moon_ast.MExpr = @moon_ast.Bin(
              @moon_ast.Sub,
              @moon_ast.Var(name),
              @moon_ast.Var(iv),
            )
            base_terms.push(
              @moon_ast.Bin(
                @moon_ast.Shl,
                delta,
                @moon_ast.Lit(@moon_ast.MI32(sh)),
              ),
            )
          }
        }
      _ => ()
    }
    match scaled {
      Some(sh) =>
        match shift {
          Some(_) => return None
          None => shift = Some(sh)
        }
      None =>
        if !lu_expr_is_pure_invariant(t, assigned, env_keys) {
          return None
        } else {
          base_terms.push(t)
        }
    }
  }
  match shift {
    None => None
    Some(sh) => {
      let base : @moon_ast.MExpr = if base_terms.length() == 0 {
        @moon_ast.Lit(@moon_ast.MI32(0))
      } else if base_terms.length() == 1 {
        base_terms[0]
      } else {
        let mut acc = base_terms[0]
        for i = 1; i < base_terms.length(); i = i + 1 {
          acc = @moon_ast.Bin(@moon_ast.Add, acc, base_terms[i])
        }
        acc
      }
      Some((base, sh))
    }
  }
}

///|
fn lu_load_width(kind : @moon_ast.MMemLoadKind) -> Int32? {
  match simd_load_width(kind) {
    Some(w) => Some(w)
    None => scalar_load_width(kind)
  }
}

///|
fn lu_store_width(kind : @moon_ast.MMemStoreKind) -> Int32? {
  match simd_store_width(kind) {
    Some(w) => Some(w)
    None => scalar_store_width(kind)
  }
}

///|
fn lu_mem_span(offset : Int32, width : Int32) -> Int32? {
  if offset < 0 || width <= 0 || offset > 0x7FFFFFFF - width {
    None
  } else {
    Some(offset + width)
  }
}

///|
/// 式を走査してメモリアクセスを収集し、ループ本体として安全でない式（未知の呼び出し、
/// atomic/bulk メソッド、例外操作など）が含まれていれば false を返す。
fn lu_collect_accesses_expr(
  expr : @moon_ast.MExpr,
  accesses : Array[LuAccess],
) -> Bool {
  match expr {
    @moon_ast.Lit(_) | @moon_ast.Var(_) | @moon_ast.GlobalGet(_, _) => true
    @moon_ast.Bin(_, l, r) =>
      lu_collect_accesses_expr(l, accesses) &&
      lu_collect_accesses_expr(r, accesses)
    @moon_ast.Un(_, x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.Cmp(_, l, r) =>
      lu_collect_accesses_expr(l, accesses) &&
      lu_collect_accesses_expr(r, accesses)
    @moon_ast.Abort(msg) => lu_collect_accesses_expr(msg, accesses)
    @moon_ast.Call(@moon_ast.Var("@rt.b2i"), args) => {
      for a in args {
        if !lu_collect_accesses_expr(a, accesses) {
          return false
        }
      }
      true
    }
    @moon_ast.Call(_, _) => false
    @moon_ast.MethodCall(recv, name, args) => {
      if !lu_is_pure_method(name) || !lu_collect_accesses_expr(recv, accesses) {
        return false
      }
      for a in args {
        if !lu_collect_accesses_expr(a, accesses) {
          return false
        }
      }
      true
    }
    @moon_ast.If(c, t, e) =>
      lu_collect_accesses_expr(c, accesses) &&
      lu_collect_accesses_expr(t, accesses) &&
      lu_collect_accesses_expr(e, accesses)
    @moon_ast.Tuple(xs) => {
      for x in xs {
        if !lu_collect_accesses_expr(x, accesses) {
          return false
        }
      }
      true
    }
    @moon_ast.Field(x, _) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.Index(x, i) =>
      lu_collect_accesses_expr(x, accesses) &&
      lu_collect_accesses_expr(i, accesses)
    @moon_ast.SimdExtract(_, x, _) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdReplace(_, x, y, _) =>
      lu_collect_accesses_expr(x, accesses) &&
      lu_collect_accesses_expr(y, accesses)
    @moon_ast.SimdSplat(_, x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdBitmask(_, x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdAllTrue(_, x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdAnyTrue(x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdBitselect(a, b, c) =>
      lu_collect_accesses_expr(a, accesses) &&
      lu_collect_accesses_expr(b, accesses) &&
      lu_collect_accesses_expr(c, accesses)
    @moon_ast.SimdShuffle(_, a, b) =>
      lu_collect_accesses_expr(a, accesses) &&
      lu_collect_accesses_expr(b, accesses)
    @moon_ast.SimdI8x16Shift(_, a, b)
    | @moon_ast.SimdI16x8Shift(_, a, b)
    | @moon_ast.SimdI32x4Shift(_, a, b)
    | @moon_ast.SimdI64x2Shift(_, a, b)
    | @moon_ast.SimdCmp(_, a, b)
    | @moon_ast.SimdNarrow(_, a, b)
    | @moon_ast.SimdExtMul(_, a, b)
    | @moon_ast.SimdDot(a, b)
    | @moon_ast.SimdFloatBin(_, a, b)
    | @moon_ast.SimdFloatCmp(_, a, b) =>
      lu_collect_accesses_expr(a, accesses) &&
      lu_collect_accesses_expr(b, accesses)
    @moon_ast.SimdExtend(_, x)
    | @moon_ast.SimdExtAddPairwise(_, x)
    | @moon_ast.SimdFloatSplat(_, x)
    | @moon_ast.SimdFloatUn(_, x)
    | @moon_ast.SimdFloatConvert(_, x) => lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdFloatExtractLane(_, x, _) =>
      lu_collect_accesses_expr(x, accesses)
    @moon_ast.SimdFloatReplaceLane(_, x, y, _) =>
      lu_collect_accesses_expr(x, accesses) &&
      lu_collect_accesses_expr(y, accesses)
    @moon_ast.MemLoad(kind, arg, addr) => {
      let span_opt = match lu_load_width(kind) {
        Some(w) => lu_mem_span(arg.offset, w)
        None => None
      }
      match span_opt {
        Some(span) => {
          accesses.push({
            addr,
            span,
            unchecked: arg.check_mode is @moon_ast.AccessUnchecked,
            v128: simd_load_width(kind) is Some(_),
          })
          lu_collect_accesses_expr(addr, accesses)
        }
        None => false
      }
    }
    @moon_ast.MemStore(kind, arg, addr, val) => {
      let span_opt = match lu_store_width(kind) {
        Some(w) => lu_mem_span(arg.offset, w)
        None => None
      }
      match span_opt {
        Some(span) => {
          accesses.push({
            addr,
            span,
            unchecked: arg.check_mode is @moon_ast.AccessUnchecked,
            v128: simd_store_width(kind) is Some(_),
          })
          lu_collect_accesses_expr(addr, accesses) &&
          lu_collect_accesses_expr(val, accesses)
        }
        None => false
      }
    }
    @moon_ast.MemLoadLane(kind, arg, _, addr, vec)
    | @moon_ast.MemStoreLane(kind, arg, _, addr, vec) =>
      match lu_mem_span(arg.offset, simd_lane_width(kind)) {
        Some(span) => {
          accesses.push({
            addr,
            span,
            unchecked: arg.check_mode is @moon_ast.AccessUnchecked,
            v128: true,
          })
          lu_collect_accesses_expr(addr, accesses) &&
          lu_collect_accesses_expr(vec, accesses)
        }
        None => false
      }
    _ => false
  }
}

///|
fn lu_bin_is_simd(op : @moon_ast.MBinOp) -> Bool {
  match op {
    @moon_ast.Add
    | @moon_ast.Mul
    | @moon_ast.Sub
    | @moon_ast.Ne
    | @moon_ast.Div
    | @moon_ast.Rem
    | @moon_ast.And
    | @moon_ast.Or
    | @moon_ast.Xor
    | @moon_ast.Shl
    | @moon_ast.ShrS
    | @moon_ast.ShrU32
    | @moon_ast.ShrU64
    | @moon_ast.F32Add
    | @moon_ast.F32Sub
    | @moon_ast.F32Mul
    | @moon_ast.F32Div
    | @moon_ast.F32Min
    | @moon_ast.F32Max
    | @moon_ast.F32Copysign
    | @moon_ast.F64Add
    | @moon_ast.F64Sub
    | @moon_ast.F64Mul
    | @moon_ast.F64Div
    | @moon_ast.F64Min
    | @moon_ast.F64Max
    | @moon_ast.F64Copysign => false
    _ => true
  }
}

///|
fn lu_expr_has_simd_arith(expr : @moon_ast.MExpr) -> Bool {
  match expr {
    @moon_ast.Bin(op, l, r) =>
      lu_bin_is_simd(op) ||
      lu_expr_has_simd_arith(l) ||
      lu_expr_has_simd_arith(r)
    @moon_ast.Un(_, x) | @moon_ast.Field(x, _) | @moon_ast.Abort(x) =>
      lu_expr_has_simd_arith(x)
    @moon_ast.Cmp(_, l, r) | @moon_ast.Index(l, r) =>
      lu_expr_has_simd_arith(l) || lu_expr_has_simd_arith(r)
    @moon_ast.Call(callee, args) => {
      if lu_expr_has_simd_arith(callee) {
        return true
      }
      for a in args {
        if lu_expr_has_simd_arith(a) {
          return true
        }
      }
      false
    }
    @moon_ast.MethodCall(recv, _, args) => {
      if lu_expr_has_simd_arith(recv) {
        return true
      }
      for a in args {
        if lu_expr_has_simd_arith(a) {
          return true
        }
      }
      false
    }
    @moon_ast.If(c, t, e) =>
      lu_expr_has_simd_arith(c) ||
      lu_expr_has_simd_arith(t) ||
      lu_expr_has_simd_arith(e)
    @moon_ast.Tuple(xs) => {
      for x in xs {
        if lu_expr_has_simd_arith(x) {
          return true
        }
      }
      false
    }
    @moon_ast.MemLoad(_, _, addr) | @moon_ast.MemStore(_, _, addr, _) =>
      lu_expr_has_simd_arith(addr)
    @moon_ast.SimdExtract(_, _, _)
    | @moon_ast.SimdReplace(_, _, _, _)
    | @moon_ast.SimdSplat(_, _)
    | @moon_ast.SimdBitmask(_, _)
    | @moon_ast.SimdAllTrue(_, _)
    | @moon_ast.SimdAnyTrue(_)
    | @moon_ast.SimdShuffle(_, _, _)
    | @moon_ast.SimdI8x16Shift(_, _, _)
    | @moon_ast.SimdI16x8Shift(_, _, _)
    | @moon_ast.SimdI32x4Shift(_, _, _)
    | @moon_ast.SimdI64x2Shift(_, _, _)
    | @moon_ast.SimdCmp(_, _, _)
    | @moon_ast.SimdNarrow(_, _, _)
    | @moon_ast.SimdExtend(_, _)
    | @moon_ast.SimdExtMul(_, _, _)
    | @moon_ast.SimdExtAddPairwise(_, _)
    | @moon_ast.SimdDot(_, _)
    | @moon_ast.SimdFloatSplat(_, _)
    | @moon_ast.SimdFloatExtractLane(_, _, _)
    | @moon_ast.SimdFloatReplaceLane(_, _, _, _)
    | @moon_ast.SimdFloatUn(_, _)
    | @moon_ast.SimdFloatBin(_, _, _)
    | @moon_ast.SimdFloatCmp(_, _, _)
    | @moon_ast.SimdFloatConvert(_, _)
    | @moon_ast.SimdBitselect(_, _, _) => true
    _ => false
  }
}

///|
fn lu_stmt_has_simd_arith(stmt : @moon_ast.MStmt) -> Bool {
  match stmt {
    @moon_ast.Let(_, e) | @moon_ast.Expr(e) | @moon_ast.GlobalSet(_, _, e) =>
      lu_expr_has_simd_arith(e)
    @moon_ast.Assign(_, rhs) => lu_expr_has_simd_arith(rhs)
    _ => false
  }
}

///|
/// ループ条件の IV 側（`iv` または `iv + k`）を (iv, k) に正規化する。
fn lu_match_iv_side(expr : @moon_ast.MExpr) -> (String, Int32)? {
  match expr {
    @moon_ast.Var(a) => Some((a, 0))
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Var(a),
      @moon_ast.Lit(@moon_ast.MI32(k)),
    ) => if k >= 0 && k <= 4096 { Some((a, k)) } else { None }
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Lit(@moon_ast.MI32(k)),
      @moon_ast.Var(a),
    ) => if k >= 0 && k <= 4096 { Some((a, k)) } else { None }
    _ => None
  }
}

///|

///|
/// カウントループを解析し、安全ガードと fast-path 本体を生成できるなら計画を返す。
fn lu_plan_loop(
  ctx : LuCtx,
  lbl : String,
  body : Array[@moon_ast.MStmt],
) -> LuPlan? {
  let n = body.length()
  if n < 3 {
    return None
  }
  // ---- 1. ループ制御形の判定 ----
  let mut exit_cond_opt : @moon_ast.MExpr? = None
  let mut exit_target = ""
  let mut wrapper_label : String? = None
  let mut core_end = n
  let mut exit_idx : Int32 = -1
  let mut do_while = false
  let mut cond_is_continue = false
  let mut shape : Int32 = -1
  let mut bottom_cond : @moon_ast.MExpr? = None
  let mut bottom_exit = ""
  // Shape B: 末尾が `if cond { continue lbl~ } else {} ; break T`（do-while）。
  match lu_if_parts(body[n - 2]) {
    Some((cond, then_s, else_s)) =>
      if else_s.length() == 0 &&
        then_s.length() == 1 &&
        lu_is_continue(then_s[0], lbl) {
        match lu_is_break(body[n - 1]) {
          Some(t) => {
            exit_cond_opt = Some(unwrap_b2i_cond(cond))
            do_while = true
            cond_is_continue = true
            exit_target = t
            shape = 1
            bottom_cond = Some(cond)
            bottom_exit = t
            core_end = n - 2
            if t == lbl {
              wrapper_label = Some(lbl)
            }
          }
          None => ()
        }
      }
    None => ()
  }
  // Shape C: 末尾が `if cond { break T } else {}`（do-while の bottom exit）。
  if exit_cond_opt is None {
    match lu_if_parts(body[n - 1]) {
      Some((cond, then_s, else_s)) =>
        if else_s.length() == 0 && then_s.length() == 1 {
          match lu_is_break(then_s[0]) {
            Some(t) => {
              exit_cond_opt = Some(unwrap_b2i_cond(cond))
              do_while = true
              exit_target = t
              shape = 2
              core_end = n - 1
              if t == lbl {
                wrapper_label = Some(lbl)
              }
            }
            None => ()
          }
        }
      None => ()
    }
  }
  // Shape A: 末尾が `continue lbl~`、本体中に `if cond { break T } else {}` が 1 つ。
  if exit_cond_opt is None && lu_is_continue(body[n - 1], lbl) {
    let mut found : Int32 = -1
    for i = 0; i < n - 1; i = i + 1 {
      match lu_if_parts(body[i]) {
        Some((cond, then_s, else_s)) =>
          if else_s.length() == 0 && then_s.length() == 1 {
            match lu_is_break(then_s[0]) {
              Some(t) =>
                if found >= 0 {
                  return None
                } else {
                  found = i
                  exit_cond_opt = Some(unwrap_b2i_cond(cond))
                  exit_target = t
                }
              None => ()
            }
          }
        None => ()
      }
    }
    if found < 0 {
      return None
    }
    // fast ループは exit 検査を本体先頭へ移すため、それより前の文が純粋な
    // 読み取り専用 `let` だけであることを要求する（load/store/call/代入を
    // 飛ばしたり先に trap させたりしない）。通常の lower 出力は
    // `let v = l_iv; let v2 = l_limit; if ... break` の形をしている。
    for i = 0; i < found; i = i + 1 {
      match body[i] {
        @moon_ast.Let(_, e) => if !lu_expr_is_pure_readonly(e) { return None }
        _ => return None
      }
    }
    exit_idx = found
    core_end = n - 1
    shape = 0
    if exit_target == lbl {
      wrapper_label = Some(lbl)
    }
  }
  let exit_cond = match exit_cond_opt {
    Some(c) => c
    None => return None
  }
  // core = body[0..core_end] から exit_idx を除いたもの。
  let core : Array[@moon_ast.MStmt] = []
  for i = 0; i < core_end; i = i + 1 {
    if i != exit_idx {
      core.push(body[i])
    }
  }
  if core.length() == 0 {
    return None
  }
  // ---- 2. 本体の走査: let 環境・代入変数・アクセス収集・境界検査ガードの候補 ----
  let env : Map[String, @moon_ast.MExpr] = Map([])
  let env_keys : Map[String, Bool] = Map([])
  let assigned : Map[String, Bool] = Map([])
  let accesses : Array[LuAccess] = []
  let guard_idx : Array[Int32] = []
  let guard_cond : Array[@moon_ast.MExpr] = []
  let mut last_mem_idx : Int32 = -1
  for i = 0; i < core.length(); i = i + 1 {
    let stmt = core[i]
    let before_acc = accesses.length()
    match lu_if_parts(stmt) {
      Some((cond, then_s, else_s)) =>
        // ループ内の If は既知の OOB abort ガードだけを許す。
        if else_s.length() == 0 &&
          then_s.length() == 1 &&
          lu_is_oob_abort(then_s[0]) {
          guard_idx.push(i)
          guard_cond.push(cond)
        } else {
          return None
        }
      None =>
        match stmt {
          @moon_ast.Let(name, e) => {
            if env.contains(name) || ctx.letmut_names.contains(name) {
              return None
            }
            if !lu_collect_accesses_expr(e, accesses) {
              return None
            }
            env[name] = e
            env_keys[name] = true
            if accesses.length() > before_acc {
              last_mem_idx = i
            }
          }
          @moon_ast.Assign(lhs, rhs) =>
            match lhs {
              @moon_ast.Var(name) => {
                if name.has_prefix("_w2m_") ||
                  name == "rt" ||
                  name == "_lu" ||
                  name.contains(".") {
                  return None
                }
                assigned[name] = true
                if !lu_collect_accesses_expr(rhs, accesses) {
                  return None
                }
                if accesses.length() > before_acc {
                  last_mem_idx = i
                }
              }
              _ => return None
            }
          @moon_ast.Expr(e) => {
            if !lu_collect_accesses_expr(e, accesses) {
              return None
            }
            if accesses.length() > before_acc {
              last_mem_idx = i
            }
          }
          _ => return None
        }
    }
  }
  // ---- 3. IV / limit / step の同定 ----
  // Shape A はループ入口の exit 条件、Shape B は末尾の continue 条件を保持している。
  // どちらも「iv 側 >= limit」の形（Shape B は反転後）に正規化して IV と limit を取り出す。
  let resolved_exit = lu_resolve_expr(exit_cond, env, 0)
  let cond_for_match = if cond_is_continue {
    match invert_int_cond(resolved_exit) {
      Some(c) => c
      None => return None
    }
  } else {
    resolved_exit
  }
  let (iv_side, limit_expr) = match cond_for_match {
    @moon_ast.Cmp(@moon_ast.I32GeS | @moon_ast.I32GeU, lhs, rhs) => (lhs, rhs)
    @moon_ast.Cmp(@moon_ast.I32LeS | @moon_ast.I32LeU, lhs, rhs) => (rhs, lhs)
    _ => return None
  }
  let (iv, iv_offset) = match lu_match_iv_side(iv_side) {
    Some(p) => p
    None => return None
  }
  if !ctx.letmut_names.contains(iv) {
    return None
  }
  // limit はループ不変でなければならない。
  match limit_expr {
    @moon_ast.Var(name) =>
      if assigned.contains(name) || name == iv || name == "_w2m_mem_data" {
        return None
      }
    _ =>
      if !lu_expr_is_pure_invariant(limit_expr, assigned, env_keys) {
        return None
      }
  }
  // IV の更新はちょうど 1 回で、`iv + step` の形。
  let mut iv_rhs_opt : @moon_ast.MExpr? = None
  let mut iv_assigns : Int32 = 0
  let mut iv_assign_idx : Int32 = -1
  for i = 0; i < core.length(); i = i + 1 {
    match lu_if_parts(core[i]) {
      Some(_) => ()
      None =>
        match core[i] {
          @moon_ast.Assign(@moon_ast.Var(name), rhs) =>
            if name == iv {
              iv_assigns = iv_assigns + 1
              iv_assign_idx = i
              iv_rhs_opt = Some(rhs)
            }
          _ => ()
        }
    }
  }
  if iv_assigns != 1 {
    return None
  }
  // IV の更新がメモリアクセスより前に来る形は、アドレスが `base + ((iv+step)<<shift)`
  // になり得てガードの上界（limit 基準）と一致しないため対象外にする。
  if iv_assign_idx <= last_mem_idx {
    return None
  }
  let iv_rhs = match iv_rhs_opt {
    Some(r) => lu_resolve_expr(r, env, 0)
    None => return None
  }
  let step = match iv_rhs {
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Var(v),
      @moon_ast.Lit(@moon_ast.MI32(k)),
    ) => if v == iv && k >= 1 && k <= 4096 { k } else { return None }
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Lit(@moon_ast.MI32(k)),
      @moon_ast.Var(v),
    ) => if v == iv && k >= 1 && k <= 4096 { k } else { return None }
    _ => return None
  }
  // 同じ step で並行更新されるポインタローカル（q = q + step）を集める。
  // これらは q = iv + (q - iv)（差分はループ不変）としてアフィン扱いできる。
  let parallels : Map[String, Bool] = Map([])
  for name, _ in assigned {
    if name == iv || !ctx.letmut_names.contains(name) {
      continue
    }
    let mut count : Int32 = 0
    let mut rhs_opt : @moon_ast.MExpr? = None
    let mut assign_idx : Int32 = -1
    for i = 0; i < core.length(); i = i + 1 {
      match lu_if_parts(core[i]) {
        Some(_) => ()
        None =>
          match core[i] {
            @moon_ast.Assign(@moon_ast.Var(n), rhs) =>
              if n == name {
                count = count + 1
                assign_idx = i
                rhs_opt = Some(rhs)
              }
            _ => ()
          }
      }
    }
    // 並行ポインタは IV と同じく全メモリアクセスより後で更新される場合だけ
    // `q - iv` が全アクセス時点で不変になる。
    if count == 1 && assign_idx > last_mem_idx && iv_assign_idx > last_mem_idx {
      match rhs_opt {
        Some(rhs) => {
          let r = lu_resolve_expr(rhs, env, 0)
          let ok = match r {
            @moon_ast.Bin(
              @moon_ast.Add,
              @moon_ast.Var(v),
              @moon_ast.Lit(@moon_ast.MI32(k)),
            ) => v == name && k == step
            @moon_ast.Bin(
              @moon_ast.Add,
              @moon_ast.Lit(@moon_ast.MI32(k)),
              @moon_ast.Var(v),
            ) => v == name && k == step
            _ => false
          }
          if ok {
            parallels[name] = true
          }
        }
        None => ()
      }
    }
  }
  // Shape A は現在の IV に対する exit 条件（offset 0）、Shape B は更新後の IV に
  // 対する continue 条件（offset == step）でなければならない。
  if do_while {
    if iv_offset != step {
      return None
    }
  } else if iv_offset != 0 {
    return None
  }
  // ---- 4. アクセスと境界検査の検証 ----
  let reqs : Array[LuReq] = []
  let stripped : Map[Int32, Bool] = Map([])
  let stripped_spans : Map[Int32, Bool] = Map([])
  // 4a. 実アクセス: すべて unchecked かつアフィンで、span をガードでカバーする。
  for acc in accesses {
    if !acc.unchecked {
      return None
    }
    let resolved = lu_resolve_expr(acc.addr, env, 0)
    match lu_match_affine(resolved, iv, assigned, env_keys, parallels) {
      Some((base, shift)) => reqs.push({ base, shift, span: acc.span, })
      None => return None
    }
  }
  if reqs.length() == 0 {
    return None
  }
  // 4b. 境界検査ガード: 既知の形のものだけを除去対象にする。
  let neg_checks : Array[(Int32, Int32)] = []
  for gi = 0; gi < guard_idx.length(); gi = gi + 1 {
    let idx = guard_idx[gi]
    let cond = guard_cond[gi]
    match cond {
      @moon_ast.Cmp(@moon_ast.I32GtU, @moon_ast.Var(a), @moon_ast.Var(lim_name))
      | @moon_ast.Cmp(
        @moon_ast.I32LtU,
        @moon_ast.Var(lim_name),
        @moon_ast.Var(a),
      ) =>
        match lu_parse_span(lim_name) {
          Some(span) => {
            let resolved_a = lu_resolve_expr(@moon_ast.Var(a), env, 0)
            match
              lu_match_affine(resolved_a, iv, assigned, env_keys, parallels) {
              Some((base, shift)) => {
                stripped[idx] = true
                stripped_spans[span] = true
                reqs.push({ base, shift, span, })
              }
              None => ()
            }
          }
          None => ()
        }
      @moon_ast.Cmp(
        @moon_ast.I32LtS,
        @moon_ast.Var(lim_name),
        @moon_ast.Lit(@moon_ast.MI32(0)),
      ) =>
        match lu_parse_span(lim_name) {
          Some(span) => neg_checks.push((idx, span))
          None => ()
        }
      _ => ()
    }
  }
  // lim < 0 ガードは、同じ span のアドレス検査を除去する場合だけ一緒に除去する。
  for nc in neg_checks {
    if stripped_spans.contains(nc.1) {
      stripped[nc.0] = true
    }
  }
  // 未除去のガードが 1 つでも残るなら、fast-path に検査が残るので対象外。
  for idx in guard_idx {
    if !stripped.contains(idx) {
      return None
    }
  }
  let fast_core : Array[@moon_ast.MStmt] = []
  for i = 0; i < core.length(); i = i + 1 {
    if !stripped.contains(i) {
      fast_core.push(core[i])
    }
  }
  if core.length() > lu_version_max_stmts {
    return None
  }
  let mut v128_carried = false
  for name, _ in assigned {
    if ctx.v128_mut_names.contains(name) {
      v128_carried = true
    }
  }
  // V128 のループ運搬状態がある、または V128 アクセスを複数含む SIMD 演算ループは
  // 4x でレジスタ圧が上がるため 2x を選ぶ。コピー（load/store のみ）は 4x のまま。
  let mut v128_acc_count : Int32 = 0
  for acc in accesses {
    if acc.v128 {
      v128_acc_count = v128_acc_count + 1
    }
  }
  let mut simd_pressure = v128_carried
  if !simd_pressure && v128_acc_count >= 2 {
    for stmt in fast_core {
      if lu_stmt_has_simd_arith(stmt) {
        simd_pressure = true
      }
    }
  }
  Some({
    iv_slot: iv,
    limit_expr,
    step,
    fast_core,
    exit_target,
    wrapper_label,
    reqs,
    simd_pressure,
    shape,
    bottom_cond,
    bottom_exit,
  })
}

///|
fn lu_count_expr_nodes(expr : @moon_ast.MExpr) -> Int32 {
  match expr {
    @moon_ast.Lit(_) | @moon_ast.Var(_) | @moon_ast.GlobalGet(_, _) => 1
    @moon_ast.Bin(_, l, r) | @moon_ast.Cmp(_, l, r) =>
      1 + lu_count_expr_nodes(l) + lu_count_expr_nodes(r)
    @moon_ast.Un(_, x)
    | @moon_ast.Field(x, _)
    | @moon_ast.SimdExtract(_, x, _)
    | @moon_ast.SimdSplat(_, x)
    | @moon_ast.SimdBitmask(_, x)
    | @moon_ast.SimdAllTrue(_, x)
    | @moon_ast.SimdAnyTrue(x)
    | @moon_ast.SimdExtend(_, x)
    | @moon_ast.SimdExtAddPairwise(_, x)
    | @moon_ast.SimdFloatSplat(_, x)
    | @moon_ast.SimdFloatUn(_, x)
    | @moon_ast.SimdFloatConvert(_, x)
    | @moon_ast.SimdFloatExtractLane(_, x, _) => 1 + lu_count_expr_nodes(x)
    @moon_ast.Call(callee, args) => {
      let mut total = 1 + lu_count_expr_nodes(callee)
      for a in args {
        total = total + lu_count_expr_nodes(a)
      }
      total
    }
    @moon_ast.MethodCall(recv, _, args) => {
      let mut total = 1 + lu_count_expr_nodes(recv)
      for a in args {
        total = total + lu_count_expr_nodes(a)
      }
      total
    }
    @moon_ast.If(c, t, e) =>
      1 +
      lu_count_expr_nodes(c) +
      lu_count_expr_nodes(t) +
      lu_count_expr_nodes(e)
    @moon_ast.Tuple(xs) => {
      let mut total = 1
      for x in xs {
        total = total + lu_count_expr_nodes(x)
      }
      total
    }
    @moon_ast.Index(x, i) => 1 + lu_count_expr_nodes(x) + lu_count_expr_nodes(i)
    @moon_ast.MemLoad(_, _, addr) => 1 + lu_count_expr_nodes(addr)
    @moon_ast.MemStore(_, _, addr, val) =>
      1 + lu_count_expr_nodes(addr) + lu_count_expr_nodes(val)
    @moon_ast.MemLoadLane(_, _, _, addr, vec) =>
      1 + lu_count_expr_nodes(addr) + lu_count_expr_nodes(vec)
    @moon_ast.MemStoreLane(_, _, _, addr, vec) =>
      1 + lu_count_expr_nodes(addr) + lu_count_expr_nodes(vec)
    @moon_ast.SimdShuffle(_, a, b)
    | @moon_ast.SimdI8x16Shift(_, a, b)
    | @moon_ast.SimdI16x8Shift(_, a, b)
    | @moon_ast.SimdI32x4Shift(_, a, b)
    | @moon_ast.SimdI64x2Shift(_, a, b)
    | @moon_ast.SimdCmp(_, a, b)
    | @moon_ast.SimdNarrow(_, a, b)
    | @moon_ast.SimdExtMul(_, a, b)
    | @moon_ast.SimdDot(a, b)
    | @moon_ast.SimdFloatBin(_, a, b)
    | @moon_ast.SimdFloatCmp(_, a, b)
    | @moon_ast.SimdBitselect(a, b, _) =>
      1 + lu_count_expr_nodes(a) + lu_count_expr_nodes(b)
    @moon_ast.SimdReplace(_, a, b, _)
    | @moon_ast.SimdFloatReplaceLane(_, a, b, _) =>
      1 + lu_count_expr_nodes(a) + lu_count_expr_nodes(b)
    @moon_ast.Abort(x) => 1 + lu_count_expr_nodes(x)
    _ => 1
  }
}

///|
fn lu_count_core_nodes(core : Array[@moon_ast.MStmt]) -> Int32 {
  let mut total : Int32 = 0
  for stmt in core {
    total = total + 1
    match stmt {
      @moon_ast.Let(_, e) | @moon_ast.Expr(e) | @moon_ast.GlobalSet(_, _, e) =>
        total = total + lu_count_expr_nodes(e)
      @moon_ast.Assign(lhs, rhs) =>
        total = total + lu_count_expr_nodes(lhs) + lu_count_expr_nodes(rhs)
      @moon_ast.Return(Some(e)) => total = total + lu_count_expr_nodes(e)
      _ => ()
    }
  }
  total
}

///|
/// ガード条件の重複除去に使う構造的等価判定。未知の演算は false（重複とみなさない）を返し、
/// 誤って必要な条件を落とさないようにする。
fn lu_bin_tag(op : @moon_ast.MBinOp) -> Int32 {
  match op {
    @moon_ast.Add => 1
    @moon_ast.Sub => 2
    @moon_ast.Mul => 3
    @moon_ast.Shl => 4
    @moon_ast.ShrS => 5
    @moon_ast.And => 6
    @moon_ast.Or => 7
    @moon_ast.Xor => 8
    @moon_ast.Div => 9
    @moon_ast.Rem => 10
    _ => -1
  }
}

///|
fn lu_cmp_tag(op : @moon_ast.MCmpOp) -> Int32 {
  match op {
    @moon_ast.I32Eq => 1
    @moon_ast.I32Ne => 2
    @moon_ast.I32LtS => 3
    @moon_ast.I32LtU => 4
    @moon_ast.I32GtS => 5
    @moon_ast.I32GtU => 6
    @moon_ast.I32LeS => 7
    @moon_ast.I32LeU => 8
    @moon_ast.I32GeS => 9
    @moon_ast.I32GeU => 10
    _ => -1
  }
}

///|
fn lu_expr_same(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> Bool {
  match (a, b) {
    (@moon_ast.Lit(@moon_ast.MI32(x)), @moon_ast.Lit(@moon_ast.MI32(y))) =>
      x == y
    (@moon_ast.Lit(@moon_ast.MI64(x)), @moon_ast.Lit(@moon_ast.MI64(y))) =>
      x == y
    (@moon_ast.Lit(@moon_ast.MStr(x)), @moon_ast.Lit(@moon_ast.MStr(y))) =>
      x == y
    (@moon_ast.Var(x), @moon_ast.Var(y)) => x == y
    (@moon_ast.Bin(op1, l1, r1), @moon_ast.Bin(op2, l2, r2)) => {
      let t1 = lu_bin_tag(op1)
      t1 >= 0 &&
      t1 == lu_bin_tag(op2) &&
      lu_expr_same(l1, l2) &&
      lu_expr_same(r1, r2)
    }
    (@moon_ast.Cmp(op1, l1, r1), @moon_ast.Cmp(op2, l2, r2)) => {
      let t1 = lu_cmp_tag(op1)
      t1 >= 0 &&
      t1 == lu_cmp_tag(op2) &&
      lu_expr_same(l1, l2) &&
      lu_expr_same(r1, r2)
    }
    (@moon_ast.If(c1, t1, e1), @moon_ast.If(c2, t2, e2)) =>
      lu_expr_same(c1, c2) && lu_expr_same(t1, t2) && lu_expr_same(e1, e2)
    (@moon_ast.MethodCall(r1, n1, a1), @moon_ast.MethodCall(r2, n2, a2)) => {
      if n1 != n2 || a1.length() != a2.length() || !lu_expr_same(r1, r2) {
        return false
      }
      for i = 0; i < a1.length(); i = i + 1 {
        if !lu_expr_same(a1[i], a2[i]) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn lu_push_cond(conds : Array[@moon_ast.MExpr], cond : @moon_ast.MExpr) -> Unit {
  for c in conds {
    if lu_expr_same(c, cond) {
      return
    }
  }
  conds.push(cond)
}

///|

///|
fn lu_and_chain(conds : Array[@moon_ast.MExpr], i : Int32) -> @moon_ast.MExpr {
  if i >= conds.length() {
    @moon_ast.Lit(@moon_ast.MI32(1))
  } else {
    @moon_ast.If(
      conds[i],
      lu_and_chain(conds, i + 1),
      @moon_ast.Lit(@moon_ast.MI32(0)),
    )
  }
}

///|
fn lu_make_copy(ctx : LuCtx, core : Array[@moon_ast.MStmt]) -> @moon_ast.MStmt {
  let copy : Array[@moon_ast.MStmt] = []
  for s in core {
    copy.push(s)
  }
  let lbl = lu_fresh_label(ctx, "c")
  @moon_ast.LabeledBlock(lbl, copy)
}

///|
/// ガードなしアンロール用: 元の checked ループ本体を `copies` 回複製する。
/// 合成の exit 検査は作らず、元の制御フロー（continue/break）をそのまま保持する。
/// - Shape A: 末尾 `continue lbl` を除いた本体を `copies` 回並べる。
/// - Shape B: 末尾の `if cond { continue }` を「cond が真なら次のコピーへ、
///   偽なら元の break 先へ抜ける」ネストに変える。最後のコピーは原文のまま。
/// - Shape C: 末尾 `if cond { break T }` を含む本体を `copies` 回並べる。
/// 各コピーは `let` 名衝突を避けるため新鮮なラベル付きブロックで包む。
fn lu_replicate_checked_loop(
  ctx : LuCtx,
  lbl : String,
  body : Array[@moon_ast.MStmt],
  plan : LuPlan,
  copies : Int32,
) -> Array[@moon_ast.MStmt] {
  let out : Array[@moon_ast.MStmt] = []
  let n = body.length()
  match plan.shape {
    0 =>
      for k = 0; k < copies; k = k + 1 {
        let one : Array[@moon_ast.MStmt] = []
        for i = 0; i < n - 1; i = i + 1 {
          one.push(body[i])
        }
        out.push(lu_make_copy(ctx, one))
      }
    1 => {
      let cond = match plan.bottom_cond {
        Some(c) => c
        None => return body
      }
      let last : Array[@moon_ast.MStmt] = []
      for i = 0; i < n; i = i + 1 {
        last.push(body[i])
      }
      let mut rest : Array[@moon_ast.MStmt] = [lu_make_copy(ctx, last)]
      for k = 1; k < copies; k = k + 1 {
        let core_copy : Array[@moon_ast.MStmt] = []
        for i = 0; i < n - 2; i = i + 1 {
          core_copy.push(body[i])
        }
        // The bottom condition may reference `let` bindings defined in the
        // copied core. Keep both the copy and the condition inside the same
        // fresh labeled block so those bindings stay in scope.
        let block : Array[@moon_ast.MStmt] = []
        for s in core_copy {
          block.push(s)
        }
        block.push(
          @moon_ast.If(cond, rest, [
            @moon_ast.Expr(@moon_ast.Break(plan.bottom_exit, None)),
          ]),
        )
        rest = [@moon_ast.LabeledBlock(lu_fresh_label(ctx, "c"), block)]
      }
      for stmt in rest {
        out.push(stmt)
      }
    }
    2 =>
      for k = 0; k < copies; k = k + 1 {
        let one : Array[@moon_ast.MStmt] = []
        for i = 0; i < n; i = i + 1 {
          one.push(body[i])
        }
        out.push(lu_make_copy(ctx, one))
      }
    _ => {
      let one : Array[@moon_ast.MStmt] = []
      for i = 0; i < n; i = i + 1 {
        one.push(body[i])
      }
      out.push(lu_make_copy(ctx, one))
    }
  }
  let _ = lbl
  out
}

///|
/// 計画から実際のコピー数を決める。明示倍率（Two/Four）は本体サイズに関わらず
/// その倍率を使う。Adaptive は現行と同じく SIMD リダクションは 2x、それ以外は
/// 本体が小さいとき 4x、大きいとき 1x。
fn lu_plan_copies(plan : LoopOptPlan, p : LuPlan) -> Int32 {
  match plan.factor {
    LoopFactor::One => 1
    LoopFactor::Two => 2
    LoopFactor::Four => 4
    LoopFactor::Adaptive =>
      if p.fast_core.length() <= lu_unroll_max_stmts &&
        lu_count_core_nodes(p.fast_core) <= lu_unroll_max_expr_nodes {
        if p.simd_pressure {
          lu_unroll_reduction_factor
        } else {
          lu_unroll_factor
        }
      } else {
        1
      }
  }
}

///|
/// ガード条件と fast-path を生成し、ループ文を `if guard { fast } else { slow }` に置換する。
/// `plan.guarded = false` のときはガードを作らず checked ループを複製するだけ。
fn lu_try_rewrite_loop(
  ctx : LuCtx,
  lbl : String,
  body : Array[@moon_ast.MStmt],
  plan_opt : LoopOptPlan,
  stats : LoopTransformStats,
) -> Array[@moon_ast.MStmt]? {
  let plan = match lu_plan_loop(ctx, lbl, body) {
    Some(p) => p
    None => return None
  }
  if !plan_opt.guarded {
    if plan_opt.factor is LoopFactor::One {
      return None
    }
    let copies = lu_plan_copies(plan_opt, plan)
    if copies <= 1 {
      return None
    }
    stats.unroll_applied = stats.unroll_applied + 1
    stats.copies = stats.copies + copies
    let replicated = lu_replicate_checked_loop(ctx, lbl, body, plan, copies)
    return Some([@moon_ast.LabeledWhile(lbl, replicated)])
  }
  let pre : Array[@moon_ast.MStmt] = []
  // limit が単純な変数でなければ、ガード前に 1 回だけ評価して let に束縛する。
  let lim_var : @moon_ast.MExpr = match plan.limit_expr {
    @moon_ast.Var(_) => plan.limit_expr
    e => {
      let name = lu_fresh_name(ctx, "lim")
      pre.push(@moon_ast.Let(name, e))
      @moon_ast.Var(name)
    }
  }
  let iv = plan.iv_slot
  let mem_len = @moon_ast.Var("_w2m_mem_len")
  // 同じ (base, shift, span) の要件は 1 つにまとめる。
  let reqs : Array[LuReq] = []
  for req in plan.reqs {
    let mut dup = false
    for prev in reqs {
      if prev.shift == req.shift &&
        prev.span == req.span &&
        lu_expr_same(prev.base, req.base) {
        dup = true
      }
    }
    if !dup {
      reqs.push(req)
    }
  }
  // ---- ガード条件の構築 ----
  let conds : Array[@moon_ast.MExpr] = []
  lu_push_cond(
    conds,
    @moon_ast.Cmp(
      @moon_ast.I32GeS,
      @moon_ast.Var(iv),
      @moon_ast.Lit(@moon_ast.MI32(0)),
    ),
  )
  lu_push_cond(
    conds,
    @moon_ast.Cmp(@moon_ast.I32GeS, lim_var, @moon_ast.Lit(@moon_ast.MI32(0))),
  )
  lu_push_cond(
    conds,
    @moon_ast.Cmp(@moon_ast.I32LtS, @moon_ast.Var(iv), lim_var),
  )
  lu_push_cond(
    conds,
    @moon_ast.Cmp(
      @moon_ast.I32LeU,
      mem_len,
      @moon_ast.Lit(@moon_ast.MI32(0x7FFFFFFF)),
    ),
  )
  for req in reqs {
    let span = req.span
    let shift = req.shift
    if shift < 0 || shift > 30 || span < 0 || span > 0x7FFFFFFF {
      return None
    }
    let max_shifted : Int64 = (0x7FFFFFFFL - span.to_int64()) >> shift
    let l2 : Int64 = if max_shifted < 0x7FFF0000L {
      max_shifted
    } else {
      0x7FFF0000L
    }
    if l2 < 0L {
      return None
    }
    lu_push_cond(
      conds,
      @moon_ast.Cmp(
        @moon_ast.I32LeS,
        lim_var,
        @moon_ast.Lit(@moon_ast.MI32(l2.to_int())),
      ),
    )
    let shifted : @moon_ast.MExpr = if shift == 0 {
      lim_var
    } else {
      @moon_ast.Bin(
        @moon_ast.Shl,
        lim_var,
        @moon_ast.Lit(@moon_ast.MI32(shift)),
      )
    }
    let need : @moon_ast.MExpr = @moon_ast.Bin(
      @moon_ast.Add,
      shifted,
      @moon_ast.Lit(@moon_ast.MI32(span)),
    )
    lu_push_cond(conds, @moon_ast.Cmp(@moon_ast.I32GeU, mem_len, need))
    // base <= byte_len - need（符号なし）。base が 0 のときは自明なので省く。
    let skip_base = match req.base {
      @moon_ast.Lit(@moon_ast.MI32(0)) => true
      _ => false
    }
    if !skip_base {
      let base_expr : @moon_ast.MExpr = match req.base {
        @moon_ast.Var(_) => req.base
        e => {
          let name = lu_fresh_name(ctx, "b")
          pre.push(@moon_ast.Let(name, e))
          @moon_ast.Var(name)
        }
      }
      let bound : @moon_ast.MExpr = @moon_ast.Bin(@moon_ast.Sub, mem_len, need)
      lu_push_cond(conds, @moon_ast.Cmp(@moon_ast.I32LeU, base_expr, bound))
    }
  }
  let guard_cond : @moon_ast.MExpr = @moon_ast.Cmp(
    @moon_ast.I32Ne,
    lu_and_chain(conds, 0),
    @moon_ast.Lit(@moon_ast.MI32(0)),
  )
  // ---- fast-path の構築 ----
  let iv_expr : @moon_ast.MExpr = @moon_ast.Var(iv)
  let exit_cond_fast : @moon_ast.MExpr = @moon_ast.Cmp(
    @moon_ast.I32GeS,
    iv_expr,
    lim_var,
  )
  let copies = lu_plan_copies(plan_opt, plan)
  stats.guard_applied = stats.guard_applied + 1
  if copies > 1 {
    stats.unroll_applied = stats.unroll_applied + 1
    stats.copies = stats.copies + copies
  }
  let fast_body : Array[@moon_ast.MStmt] = []
  if copies > 1 {
    // F コピーを実行できるのは iv + (F-1)*step < limit のとき。
    // ガードが iv >= 0 かつ limit <= 0x7FFF0000 を保証するので i32 加算は wrap しない。
    let u_lbl = lu_fresh_label(ctx, "u")
    let unrolled_body : Array[@moon_ast.MStmt] = []
    let group_cond : @moon_ast.MExpr = @moon_ast.Cmp(
      @moon_ast.I32GeS,
      @moon_ast.Bin(
        @moon_ast.Add,
        iv_expr,
        @moon_ast.Lit(@moon_ast.MI32(plan.step * (copies - 1))),
      ),
      lim_var,
    )
    unrolled_body.push(
      @moon_ast.If(group_cond, [@moon_ast.Expr(@moon_ast.Break(u_lbl, None))], []),
    )
    for k = 0; k < copies; k = k + 1 {
      unrolled_body.push(lu_make_copy(ctx, plan.fast_core))
    }
    fast_body.push(@moon_ast.LabeledWhile(u_lbl, unrolled_body))
  }
  // 残余 1x ループ（copies == 1 のときはこれが fast 本体全体）。
  let r_lbl = lu_fresh_label(ctx, "u")
  let rem_body : Array[@moon_ast.MStmt] = []
  rem_body.push(
    @moon_ast.If(
      exit_cond_fast,
      [@moon_ast.Expr(@moon_ast.Break(plan.exit_target, None))],
      [],
    ),
  )
  rem_body.push(lu_make_copy(ctx, plan.fast_core))
  fast_body.push(@moon_ast.LabeledWhile(r_lbl, rem_body))
  let fast_stmts : Array[@moon_ast.MStmt] = match plan.wrapper_label {
    Some(w) => {
      // 元の break が while 自身のラベルを指していた場合は、fast-path 全体を
      // 同じラベルのブロックで包み、残余ループの break でそこを抜ける。
      let wrapped : Array[@moon_ast.MStmt] = []
      for s in fast_body {
        wrapped.push(s)
      }
      [@moon_ast.LabeledBlock(w, wrapped)]
    }
    None => fast_body
  }
  let slow : Array[@moon_ast.MStmt] = [@moon_ast.LabeledWhile(lbl, body)]
  let result : Array[@moon_ast.MStmt] = []
  for s in pre {
    result.push(s)
  }
  result.push(@moon_ast.If(guard_cond, fast_stmts, slow))
  Some(result)
}

///|
priv enum LuFrameKind {
  LuRoot
  LuLabeledWhile(String)
  LuIfOnly(@moon_ast.MExpr)
  LuWhile(@moon_ast.MExpr)
  LuLabeledBlock(String)
  LuIfThen(@moon_ast.MExpr, Array[@moon_ast.MStmt])
  LuIfElse(@moon_ast.MExpr, Array[@moon_ast.MStmt])
  LuTryBody(String, String, String, Array[@moon_ast.MStmt])
  LuTryHandler(Array[@moon_ast.MStmt], String, String, String)
  LuMatchArm(
    @moon_ast.MExpr,
    Array[(Array[Int32], Array[@moon_ast.MStmt])],
    Array[(Array[Int32], Array[@moon_ast.MStmt])],
    Int32,
    Array[@moon_ast.MStmt],
  )
  LuMatchDefault(@moon_ast.MExpr, Array[(Array[Int32], Array[@moon_ast.MStmt])])
}

///|
priv struct LuFrame {
  src : Array[@moon_ast.MStmt]
  mut idx : Int32
  out : Array[@moon_ast.MStmt]
  kind : LuFrameKind
}

///|
fn lu_transform_stmts(
  ctx : LuCtx,
  root_stmts : Array[@moon_ast.MStmt],
  plan : LoopOptPlan,
  stats : LoopTransformStats,
) -> Array[@moon_ast.MStmt] {
  let frames : Array[LuFrame] = [
    { src: root_stmts, idx: 0, out: [], kind: LuRoot, },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if frame.idx >= frame.src.length() {
      let done = frames.pop().unwrap()
      match done.kind {
        LuRoot => return done.out
        LuLabeledWhile(lbl) =>
          frames[frames.length() - 1].out.push(
            @moon_ast.LabeledWhile(lbl, done.out),
          )
        LuIfOnly(cond) =>
          frames[frames.length() - 1].out.push(@moon_ast.IfOnly(cond, done.out))
        LuWhile(cond) =>
          frames[frames.length() - 1].out.push(@moon_ast.While(cond, done.out))
        LuLabeledBlock(lbl) =>
          frames[frames.length() - 1].out.push(
            @moon_ast.LabeledBlock(lbl, done.out),
          )
        LuIfThen(cond, else_s) =>
          frames.push({
            src: else_s,
            idx: 0,
            out: [],
            kind: LuIfElse(cond, done.out),
          })
        LuIfElse(cond, then_out) =>
          frames[frames.length() - 1].out.push(
            @moon_ast.If(cond, then_out, done.out),
          )
        LuTryBody(tv, av, sv, handler) =>
          frames.push({
            src: handler,
            idx: 0,
            out: [],
            kind: LuTryHandler(done.out, tv, av, sv),
          })
        LuTryHandler(body_out, tv, av, sv) =>
          frames[frames.length() - 1].out.push(
            @moon_ast.TryThrown(body_out, tv, av, sv, done.out),
          )
        LuMatchArm(scrut, arms, new_arms, ai, default_s) => {
          new_arms.push((arms[ai].0, done.out))
          let next_ai = ai + 1
          if next_ai < arms.length() {
            frames.push({
              src: arms[next_ai].1,
              idx: 0,
              out: [],
              kind: LuMatchArm(scrut, arms, new_arms, next_ai, default_s),
            })
          } else {
            frames.push({
              src: default_s,
              idx: 0,
              out: [],
              kind: LuMatchDefault(scrut, new_arms),
            })
          }
        }
        LuMatchDefault(scrut, new_arms) =>
          frames[frames.length() - 1].out.push(
            @moon_ast.Match(scrut, new_arms, done.out),
          )
      }
      continue
    }
    let stmt = frame.src[frame.idx]
    frame.idx += 1
    match stmt {
      @moon_ast.LabeledWhile(lbl, body) =>
        match lu_try_rewrite_loop(ctx, lbl, body, plan, stats) {
          Some(repl) =>
            for s in repl {
              frame.out.push(s)
            }
          None =>
            frames.push({
              src: body,
              idx: 0,
              out: [],
              kind: LuLabeledWhile(lbl),
            })
        }
      @moon_ast.IfOnly(cond, then_s) =>
        frames.push({ src: then_s, idx: 0, out: [], kind: LuIfOnly(cond), })
      @moon_ast.While(cond, body) =>
        frames.push({ src: body, idx: 0, out: [], kind: LuWhile(cond), })
      @moon_ast.LabeledBlock(lbl, body) =>
        frames.push({ src: body, idx: 0, out: [], kind: LuLabeledBlock(lbl), })
      @moon_ast.Match(scrut, arms, default_s) =>
        if arms.is_empty() {
          frames.push({
            src: default_s,
            idx: 0,
            out: [],
            kind: LuMatchDefault(scrut, []),
          })
        } else {
          frames.push({
            src: arms[0].1,
            idx: 0,
            out: [],
            kind: LuMatchArm(scrut, arms, [], 0, default_s),
          })
        }
      @moon_ast.TryThrown(body, tv, av, sv, handler) =>
        frames.push({
          src: body,
          idx: 0,
          out: [],
          kind: LuTryBody(tv, av, sv, handler),
        })
      _ =>
        match lu_if_parts(stmt) {
          Some((cond, then_s, else_s)) =>
            frames.push({
              src: then_s,
              idx: 0,
              out: [],
              kind: LuIfThen(cond, else_s),
            })
          None => frame.out.push(stmt)
        }
    }
  }
  []
}

///|
/// 単一のループ変換入口。`optimize_simd_mfunc_with_plan` の `rewrite_stmts` 直後に
/// 1 回だけ呼ばれる。simd_opt 側はループのバージョニングを行わないので、
/// 同じループが二重にガード／複製されることはない。
/// `_w2m_mem_len` が存在しない関数（メモリなし・BCE 無効）は無変更で返す。
/// `transform_counted_loops` の統計付き入口。
fn transform_counted_loops_with_stats(
  body : Array[@moon_ast.MStmt],
  plan : LoopOptPlan,
) -> (Array[@moon_ast.MStmt], LoopTransformStats) {
  let stats = loop_transform_stats_empty()
  if !plan.guarded && plan.factor is LoopFactor::One {
    return (body, stats)
  }
  let letmut_names : Map[String, Bool] = Map([])
  let v128_mut_names : Map[String, Bool] = Map([])
  let defined : Map[String, Bool] = Map([])
  let labels : Map[String, Bool] = Map([])
  lu_collect_names(body, letmut_names, v128_mut_names, defined, labels)
  if !defined.contains("_w2m_mem_len") {
    return (body, stats)
  }
  let ctx : LuCtx = {
    letmut_names,
    v128_mut_names,
    defined_names: defined,
    labels,
    next_id: 0,
  }
  let out = lu_transform_stmts(ctx, body, plan, stats)
  (out, stats)
}
