///|
/// SIMD およびループ内スカラーメモリアクセス性能改善のための MFunc 後段最適化パス。
///
/// 1. `opts.enable_bce` 有効時、静的 BCE で除去できなかった checked な SIMD メモリ
///    アクセス（`v128.load*` / `v128.store` / `v128.load*_lane` / `v128.store*_lane`）
///    およびループ内の checked なスカラーメモリアクセスに対して、
///    `rt.mem.byte_len` と `byte_len - (offset + width)` を関数先頭へホイストし、
///    `rt.mem.check_v128` / `check_bytes` / checked `load_*`・`store_*` 呼び出しを
///    単一符号なし比較のインライン境界検査＋`*_unchecked` へ置換する。
/// 2. `opts.enable_expr` 有効時、`if @rt.b2i(b) != 0` の不要な `Bool -> Int -> Bool`
///    往復を省き `b` を直接使う。

///|
fn simd_load_width(kind : @moon_ast.MMemLoadKind) -> Int32? {
  match kind {
    @moon_ast.MMemLoadKind::V128 => Some(16)
    @moon_ast.V128Load8x8S
    | @moon_ast.V128Load8x8U
    | @moon_ast.V128Load16x4S
    | @moon_ast.V128Load16x4U
    | @moon_ast.V128Load32x2S
    | @moon_ast.V128Load32x2U
    | @moon_ast.V128Load64Splat
    | @moon_ast.V128Load64Zero => Some(8)
    @moon_ast.V128Load32Splat | @moon_ast.V128Load32Zero => Some(4)
    @moon_ast.V128Load16Splat => Some(2)
    @moon_ast.V128Load8Splat => Some(1)
    _ => None
  }
}

///|
fn simd_store_width(kind : @moon_ast.MMemStoreKind) -> Int32? {
  match kind {
    @moon_ast.MMemStoreKind::V128 => Some(16)
    _ => None
  }
}

///|
fn simd_lane_width(kind : @moon_ast.MMemLaneKind) -> Int32 {
  match kind {
    @moon_ast.Lane8 => 1
    @moon_ast.Lane16 => 2
    @moon_ast.Lane32 => 4
    @moon_ast.Lane64 => 8
  }
}

///|
fn simd_checked_span(arg : @moon_ast.MMemArg, width : Int32) -> Int32? {
  match arg.check_mode {
    @moon_ast.AccessUnchecked => None
    @moon_ast.AccessChecked =>
      if arg.offset < 0 || arg.offset > 0x7FFF0000 - width {
        None
      } else {
        Some(arg.offset + width)
      }
  }
}

///|
fn simd_expr_span(expr : @moon_ast.MExpr) -> Int32? {
  match expr {
    @moon_ast.MemLoad(kind, arg, _) =>
      match simd_load_width(kind) {
        Some(w) => simd_checked_span(arg, w)
        None => None
      }
    @moon_ast.MemStore(kind, arg, _, _) =>
      match simd_store_width(kind) {
        Some(w) => simd_checked_span(arg, w)
        None => None
      }
    @moon_ast.MemLoadLane(kind, arg, _, _, _)
    | @moon_ast.MemStoreLane(kind, arg, _, _, _) =>
      simd_checked_span(arg, simd_lane_width(kind))
    _ => None
  }
}

///|
fn scalar_load_width(kind : @moon_ast.MMemLoadKind) -> Int32? {
  match kind {
    @moon_ast.I32S8 | @moon_ast.I32U8 | @moon_ast.I64S8 | @moon_ast.I64U8 =>
      Some(1)
    @moon_ast.I32S16 | @moon_ast.I32U16 | @moon_ast.I64S16 | @moon_ast.I64U16 =>
      Some(2)
    @moon_ast.MMemLoadKind::I32
    | @moon_ast.MMemLoadKind::F32
    | @moon_ast.I64S32
    | @moon_ast.I64U32 => Some(4)
    @moon_ast.MMemLoadKind::I64 | @moon_ast.MMemLoadKind::F64 => Some(8)
    _ => None
  }
}

///|
fn scalar_store_width(kind : @moon_ast.MMemStoreKind) -> Int32? {
  match kind {
    @moon_ast.I32_8 | @moon_ast.I64_8 => Some(1)
    @moon_ast.I32_16 | @moon_ast.I64_16 => Some(2)
    @moon_ast.MMemStoreKind::I32
    | @moon_ast.MMemStoreKind::F32
    | @moon_ast.I64_32 => Some(4)
    @moon_ast.MMemStoreKind::I64 | @moon_ast.MMemStoreKind::F64 => Some(8)
    _ => None
  }
}

///|
fn is_eligible_scalar_arg(arg : @moon_ast.MMemArg, in_loop : Bool) -> Bool {
  in_loop || arg.offset > 0
}

///|
fn scalar_expr_span(expr : @moon_ast.MExpr, in_loop : Bool) -> Int32? {
  match expr {
    @moon_ast.MemLoad(kind, arg, _) =>
      if is_eligible_scalar_arg(arg, in_loop) {
        match scalar_load_width(kind) {
          Some(w) => simd_checked_span(arg, w)
          None => None
        }
      } else {
        None
      }
    @moon_ast.MemStore(kind, arg, _, _) =>
      if is_eligible_scalar_arg(arg, in_loop) {
        match scalar_store_width(kind) {
          Some(w) => simd_checked_span(arg, w)
          None => None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
fn collect_scalar_spans(
  stmts : Array[@moon_ast.MStmt],
  spans : Map[Int32, Bool],
  in_loop : Bool,
  total_count : Ref[Int32],
  has_loop_access : Ref[Bool],
) -> Unit {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(_, e) | @moon_ast.Expr(e) =>
        match scalar_expr_span(e, in_loop) {
          Some(c) => {
            spans[c] = true
            total_count.val = total_count.val + 1
            if in_loop {
              has_loop_access.val = true
            }
          }
          None => ()
        }
      @moon_ast.If(_, then_s, else_s) => {
        collect_scalar_spans(
          then_s, spans, in_loop, total_count, has_loop_access,
        )
        collect_scalar_spans(
          else_s, spans, in_loop, total_count, has_loop_access,
        )
      }
      @moon_ast.IfOnly(_, then_s) =>
        collect_scalar_spans(
          then_s, spans, in_loop, total_count, has_loop_access,
        )
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          collect_scalar_spans(
            arm.1,
            spans,
            in_loop,
            total_count,
            has_loop_access,
          )
        }
        collect_scalar_spans(
          default_s, spans, in_loop, total_count, has_loop_access,
        )
      }
      @moon_ast.While(_, body) | @moon_ast.LabeledWhile(_, body) =>
        collect_scalar_spans(body, spans, true, total_count, has_loop_access)
      @moon_ast.LabeledBlock(_, body) =>
        collect_scalar_spans(body, spans, in_loop, total_count, has_loop_access)
      @moon_ast.TryThrown(body, _, _, _, handler) => {
        collect_scalar_spans(body, spans, in_loop, total_count, has_loop_access)
        collect_scalar_spans(
          handler, spans, in_loop, total_count, has_loop_access,
        )
      }
      _ => ()
    }
  }
}

///|
fn expr_may_grow_memory(expr : @moon_ast.MExpr) -> Bool {
  match expr {
    @moon_ast.Call(@moon_ast.Var(name), args) => {
      if !(name.has_prefix("@rt.") || name.has_prefix("@simd.")) {
        return true
      }
      for a in args {
        if expr_may_grow_memory(a) {
          return true
        }
      }
      false
    }
    @moon_ast.Call(_, _) => true
    @moon_ast.MethodCall(recv, name, args) => {
      let safe = match name {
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
      if !safe {
        return true
      }
      if expr_may_grow_memory(recv) {
        return true
      }
      for a in args {
        if expr_may_grow_memory(a) {
          return true
        }
      }
      false
    }
    @moon_ast.Bin(_, l, r) | @moon_ast.Cmp(_, l, r) =>
      expr_may_grow_memory(l) || expr_may_grow_memory(r)
    @moon_ast.Un(_, x) | @moon_ast.Field(x, _) => expr_may_grow_memory(x)
    @moon_ast.If(c, t, e) =>
      expr_may_grow_memory(c) ||
      expr_may_grow_memory(t) ||
      expr_may_grow_memory(e)
    @moon_ast.Tuple(xs) => {
      for x in xs {
        if expr_may_grow_memory(x) {
          return true
        }
      }
      false
    }
    @moon_ast.MemLoad(_, _, a) => expr_may_grow_memory(a)
    @moon_ast.MemStore(_, _, a, v) =>
      expr_may_grow_memory(a) || expr_may_grow_memory(v)
    @moon_ast.MemLoadLane(_, _, _, a, v)
    | @moon_ast.MemStoreLane(_, _, _, a, v) =>
      expr_may_grow_memory(a) || expr_may_grow_memory(v)
    _ => false
  }
}

///|
fn stmts_may_grow_memory(stmts : Array[@moon_ast.MStmt]) -> Bool {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(_, e) | @moon_ast.Expr(e) | @moon_ast.GlobalSet(_, _, e) =>
        if expr_may_grow_memory(e) {
          return true
        }
      @moon_ast.LetMut(binds) =>
        for b in binds {
          if expr_may_grow_memory(b.expr) {
            return true
          }
        }
      @moon_ast.Assign(_, rhs) => if expr_may_grow_memory(rhs) { return true }
      @moon_ast.If(c, t, e) =>
        if expr_may_grow_memory(c) ||
          stmts_may_grow_memory(t) ||
          stmts_may_grow_memory(e) {
          return true
        }
      @moon_ast.IfOnly(c, t) =>
        if expr_may_grow_memory(c) || stmts_may_grow_memory(t) {
          return true
        }
      @moon_ast.Match(scrut, arms, default_s) => {
        if expr_may_grow_memory(scrut) {
          return true
        }
        for arm in arms {
          if stmts_may_grow_memory(arm.1) {
            return true
          }
        }
        if stmts_may_grow_memory(default_s) {
          return true
        }
      }
      @moon_ast.While(c, b) =>
        if expr_may_grow_memory(c) || stmts_may_grow_memory(b) {
          return true
        }
      @moon_ast.LabeledWhile(_, b) | @moon_ast.LabeledBlock(_, b) =>
        if stmts_may_grow_memory(b) {
          return true
        }
      @moon_ast.TryThrown(body, _, _, _, handler) =>
        if stmts_may_grow_memory(body) || stmts_may_grow_memory(handler) {
          return true
        }
      @moon_ast.Return(Some(e)) => if expr_may_grow_memory(e) { return true }
      @moon_ast.Return(None) | @moon_ast.Raise(_) => ()
    }
  }
  false
}

///|
fn collect_simd_spans(
  stmts : Array[@moon_ast.MStmt],
  spans : Map[Int32, Bool],
) -> Unit {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(_, e) | @moon_ast.Expr(e) =>
        match simd_expr_span(e) {
          Some(c) => spans[c] = true
          None => ()
        }
      @moon_ast.If(_, then_s, else_s) => {
        collect_simd_spans(then_s, spans)
        collect_simd_spans(else_s, spans)
      }
      @moon_ast.IfOnly(_, then_s) => collect_simd_spans(then_s, spans)
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          collect_simd_spans(arm.1, spans)
        }
        collect_simd_spans(default_s, spans)
      }
      @moon_ast.While(_, body)
      | @moon_ast.LabeledWhile(_, body)
      | @moon_ast.LabeledBlock(_, body) => collect_simd_spans(body, spans)
      @moon_ast.TryThrown(body, _, _, _, handler) => {
        collect_simd_spans(body, spans)
        collect_simd_spans(handler, spans)
      }
      _ => ()
    }
  }
}

///|
fn unwrap_b2i_cond(cond : @moon_ast.MExpr) -> @moon_ast.MExpr {
  match cond {
    @moon_ast.Bin(
      @moon_ast.Ne,
      @moon_ast.Call(@moon_ast.Var("@rt.b2i"), [inner]),
      @moon_ast.Lit(@moon_ast.MI32(0)),
    ) => inner
    _ => cond
  }
}

///|
fn collect_immutable_consts(
  stmts : Array[@moon_ast.MStmt],
  i32_map : Map[String, Int32],
  i64_map : Map[String, Int64],
  mutated : Map[String, Bool],
) -> Unit {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(name, @moon_ast.Lit(@moon_ast.MI32(k))) => i32_map[name] = k
      @moon_ast.Let(name, @moon_ast.Lit(@moon_ast.MI64(k))) => i64_map[name] = k
      @moon_ast.LetMut(binds) =>
        for b in binds {
          mutated[b.name] = true
        }
      @moon_ast.Assign(@moon_ast.Var(name), _) => mutated[name] = true
      @moon_ast.If(_, t, e) => {
        collect_immutable_consts(t, i32_map, i64_map, mutated)
        collect_immutable_consts(e, i32_map, i64_map, mutated)
      }
      @moon_ast.IfOnly(_, t) =>
        collect_immutable_consts(t, i32_map, i64_map, mutated)
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          collect_immutable_consts(arm.1, i32_map, i64_map, mutated)
        }
        collect_immutable_consts(default_s, i32_map, i64_map, mutated)
      }
      @moon_ast.While(_, b)
      | @moon_ast.LabeledWhile(_, b)
      | @moon_ast.LabeledBlock(_, b) =>
        collect_immutable_consts(b, i32_map, i64_map, mutated)
      @moon_ast.TryThrown(body, _, _, _, handler) => {
        collect_immutable_consts(body, i32_map, i64_map, mutated)
        collect_immutable_consts(handler, i32_map, i64_map, mutated)
      }
      _ => ()
    }
  }
}

///|
fn const_i32_arg(ctx : SimdOptCtx, expr : @moon_ast.MExpr) -> Int32? {
  match expr {
    @moon_ast.Lit(@moon_ast.MI32(k)) => Some(k)
    @moon_ast.Var(name) =>
      if ctx.mutated_vars.contains(name) {
        None
      } else {
        ctx.const_i32.get(name)
      }
    _ => None
  }
}

///|
fn const_i64_arg(ctx : SimdOptCtx, expr : @moon_ast.MExpr) -> Int64? {
  match expr {
    @moon_ast.Lit(@moon_ast.MI64(k)) => Some(k)
    @moon_ast.Var(name) =>
      if ctx.mutated_vars.contains(name) {
        None
      } else {
        ctx.const_i64.get(name)
      }
    _ => None
  }
}

///|
fn rewrite_b2i_expr(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match expr {
    @moon_ast.If(cond, then_e, else_e) =>
      @moon_ast.If(
        unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond)),
        rewrite_b2i_expr(ctx, then_e),
        rewrite_b2i_expr(ctx, else_e),
      )
    @moon_ast.Bin(op, l, r) =>
      @moon_ast.Bin(op, rewrite_b2i_expr(ctx, l), rewrite_b2i_expr(ctx, r))
    @moon_ast.Un(op, x) => @moon_ast.Un(op, rewrite_b2i_expr(ctx, x))
    @moon_ast.Cmp(op, l, r) =>
      @moon_ast.Cmp(op, rewrite_b2i_expr(ctx, l), rewrite_b2i_expr(ctx, r))
    @moon_ast.Call(callee, args) => {
      let new_args : Array[@moon_ast.MExpr] = []
      for a in args {
        new_args.push(rewrite_b2i_expr(ctx, a))
      }
      if new_args.length() == 2 {
        match callee {
          @moon_ast.Var("@rt.i32_shl") =>
            match const_i32_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = k & 31
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.Shl,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI32(amt)),
                  )
                }
              }
              None => ()
            }
          @moon_ast.Var("@rt.i32_shr_s") =>
            match const_i32_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = k & 31
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.ShrS,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI32(amt)),
                  )
                }
              }
              None => ()
            }
          @moon_ast.Var("@rt.i32_shr_u") =>
            match const_i32_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = k & 31
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.ShrU32,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI32(amt)),
                  )
                }
              }
              None => ()
            }
          @moon_ast.Var("@rt.i64_shl") =>
            match const_i64_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = (k & 63L).to_int()
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.Shl,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI32(amt)),
                  )
                }
              }
              None => ()
            }
          @moon_ast.Var("@rt.i64_shr_s") =>
            match const_i64_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = (k & 63L).to_int()
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.ShrS,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI32(amt)),
                  )
                }
              }
              None => ()
            }
          @moon_ast.Var("@rt.i64_shr_u") =>
            match const_i64_arg(ctx, new_args[1]) {
              Some(k) => {
                let amt = (k & 63L).to_int()
                return if amt == 0 {
                  new_args[0]
                } else {
                  @moon_ast.Bin(
                    @moon_ast.ShrU64,
                    new_args[0],
                    @moon_ast.Lit(@moon_ast.MI64(amt.to_int64())),
                  )
                }
              }
              None => ()
            }
          _ => ()
        }
      }
      @moon_ast.Call(callee, new_args)
    }
    @moon_ast.Tuple(xs) => {
      let new_xs : Array[@moon_ast.MExpr] = []
      for x in xs {
        new_xs.push(rewrite_b2i_expr(ctx, x))
      }
      @moon_ast.Tuple(new_xs)
    }
    @moon_ast.MemLoad(kind, arg, addr) =>
      @moon_ast.MemLoad(kind, arg, rewrite_b2i_expr(ctx, addr))
    @moon_ast.MemStore(kind, arg, addr, val) =>
      @moon_ast.MemStore(
        kind,
        arg,
        rewrite_b2i_expr(ctx, addr),
        rewrite_b2i_expr(ctx, val),
      )
    @moon_ast.MemLoadLane(kind, arg, lane, addr, vec) =>
      @moon_ast.MemLoadLane(
        kind,
        arg,
        lane,
        rewrite_b2i_expr(ctx, addr),
        rewrite_b2i_expr(ctx, vec),
      )
    @moon_ast.MemStoreLane(kind, arg, lane, addr, vec) =>
      @moon_ast.MemStoreLane(
        kind,
        arg,
        lane,
        rewrite_b2i_expr(ctx, addr),
        rewrite_b2i_expr(ctx, vec),
      )
    _ => expr
  }
}

///|
priv struct SimdOptCtx {
  inline_bounds : Bool
  scalar_loop_bounds : Bool
  reload_len_on_call : Bool
  unwrap_b2i : Bool
  simplify_cfg : Bool
  mem_min_bytes : Int64
  hoisted_limits : Map[Int32, String]
  mutable_limit_spans : Array[Int32]
  const_i32 : Map[String, Int32]
  const_i64 : Map[String, Int64]
  mutated_vars : Map[String, Bool]
  mut next_id : Int32
}

///|
/// 境界チェックの trap 文。式復元が有効なら else なしの `IfOnly` で出す。
fn emit_opt_trap_if(
  ctx : SimdOptCtx,
  out : Array[@moon_ast.MStmt],
  cond : @moon_ast.MExpr,
  msg : String,
) -> Unit {
  if ctx.unwrap_b2i {
    out.push(
      @moon_ast.IfOnly(cond, [
        @moon_ast.Expr(@moon_ast.Abort(@moon_ast.Lit(@moon_ast.MStr(msg)))),
      ]),
    )
  } else {
    emit_trap_if(out, cond, msg)
  }
}

///|
fn expr_is_pure_no_trap_for_coalesce(expr : @moon_ast.MExpr) -> Bool {
  match expr {
    @moon_ast.Lit(_) | @moon_ast.Var(_) | @moon_ast.GlobalGet(_, _) => true
    @moon_ast.Bin(op, l, r) =>
      match op {
        @moon_ast.Div | @moon_ast.Rem => false
        _ =>
          expr_is_pure_no_trap_for_coalesce(l) &&
          expr_is_pure_no_trap_for_coalesce(r)
      }
    @moon_ast.Un(op, x) =>
      match op {
        @moon_ast.I32TruncF32S
        | @moon_ast.I32TruncF32U
        | @moon_ast.I32TruncF64S
        | @moon_ast.I32TruncF64U
        | @moon_ast.I64TruncF32S
        | @moon_ast.I64TruncF32U
        | @moon_ast.I64TruncF64S
        | @moon_ast.I64TruncF64U => false
        _ => expr_is_pure_no_trap_for_coalesce(x)
      }
    @moon_ast.Cmp(_, l, r) =>
      expr_is_pure_no_trap_for_coalesce(l) &&
      expr_is_pure_no_trap_for_coalesce(r)
    @moon_ast.If(c, t, e) =>
      expr_is_pure_no_trap_for_coalesce(c) &&
      expr_is_pure_no_trap_for_coalesce(t) &&
      expr_is_pure_no_trap_for_coalesce(e)
    @moon_ast.Tuple(xs) => {
      for x in xs {
        if !expr_is_pure_no_trap_for_coalesce(x) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn eligible_load_base_and_span(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
  in_loop : Bool,
) -> (String, Int32)? {
  match expr {
    @moon_ast.MemLoad(kind, arg, @moon_ast.Var(name)) => {
      if ctx.mutated_vars.contains(name) {
        return None
      }
      let width_opt = if ctx.inline_bounds {
        match simd_load_width(kind) {
          Some(w) => Some(w)
          None =>
            if ctx.scalar_loop_bounds && is_eligible_scalar_arg(arg, in_loop) {
              scalar_load_width(kind)
            } else {
              None
            }
        }
      } else if ctx.scalar_loop_bounds && is_eligible_scalar_arg(arg, in_loop) {
        scalar_load_width(kind)
      } else {
        None
      }
      match width_opt {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => Some((name, span))
            None => None
          }
        None => None
      }
    }
    _ => None
  }
}

///|
/// 同一基本ブロック内で不変ベース `base` に対する後続の純粋な `MemLoad` 群を
/// 先読みし、副作用や別トラップを跨がない範囲での最大 `span` を返す。
fn lookahead_max_load_span(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
  start_idx : Int32,
  base : String,
  initial_span : Int32,
  in_loop : Bool,
) -> Int32 {
  let mut max_span = initial_span
  for j = start_idx + 1; j < stmts.length(); j = j + 1 {
    match stmts[j] {
      @moon_ast.Let(_, e) =>
        match eligible_load_base_and_span(ctx, e, in_loop) {
          Some((b, s)) =>
            if b == base {
              if s > max_span {
                max_span = s
              }
            } else {
              break
            }
          None => if !expr_is_pure_no_trap_for_coalesce(e) { break }
        }
      _ => break
    }
  }
  max_span
}

///|
fn emit_inline_bounds_stmts(
  ctx : SimdOptCtx,
  arg : @moon_ast.MMemArg,
  span : Int32,
  addr : @moon_ast.MExpr,
  out : Array[@moon_ast.MStmt],
  checked_spans : Map[String, Int32],
  coalesced_span : Int32?,
) -> (@moon_ast.MExpr, @moon_ast.MMemArg) {
  let checked_arg : @moon_ast.MMemArg = {
    align: arg.align,
    offset: arg.offset,
    addr_mode: @moon_ast.AddrDirect,
    check_mode: @moon_ast.AccessUnchecked,
  }
  match addr {
    @moon_ast.Var(name) =>
      if !ctx.mutated_vars.contains(name) {
        match checked_spans.get(name) {
          Some(prev) => if prev >= span { return (addr, checked_arg) }
          None => ()
        }
      }
    _ => ()
  }
  let check_span = match coalesced_span {
    Some(cs) => if cs > span { cs } else { span }
    None => span
  }
  let id = ctx.next_id
  ctx.next_id = id + 1
  let a_expr : @moon_ast.MExpr = match addr {
    @moon_ast.Var(_) | @moon_ast.Lit(_) => addr
    _ => {
      let tmp = "_w2m_a_\{id}"
      out.push(@moon_ast.Let(tmp, addr))
      @moon_ast.Var(tmp)
    }
  }
  let lim_expr : @moon_ast.MExpr = match ctx.hoisted_limits.get(check_span) {
    Some(name) => @moon_ast.Var(name)
    None => {
      let tmp = "_w2m_lim_\{id}"
      out.push(
        @moon_ast.Let(
          tmp,
          @moon_ast.Bin(
            @moon_ast.Sub,
            @moon_ast.Var("_w2m_mem_len"),
            @moon_ast.Lit(@moon_ast.MI32(check_span)),
          ),
        ),
      )
      @moon_ast.Var(tmp)
    }
  }
  if check_span.to_int64() > ctx.mem_min_bytes {
    emit_opt_trap_if(
      ctx,
      out,
      @moon_ast.Cmp(
        @moon_ast.I32LtS,
        lim_expr,
        @moon_ast.Lit(@moon_ast.MI32(0)),
      ),
      "wasm trap: out of bounds memory access",
    )
  }
  emit_opt_trap_if(
    ctx,
    out,
    @moon_ast.Cmp(@moon_ast.I32GtU, a_expr, lim_expr),
    "wasm trap: out of bounds memory access",
  )
  match a_expr {
    @moon_ast.Var(name) =>
      if !ctx.mutated_vars.contains(name) {
        checked_spans[name] = check_span
      }
    _ => ()
  }
  (a_expr, checked_arg)
}

///|
fn rewrite_simd_mem_expr(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
  in_loop : Bool,
  out : Array[@moon_ast.MStmt],
  checked_spans : Map[String, Int32],
  coalesced_span : Int32?,
) -> @moon_ast.MExpr {
  let e = if ctx.unwrap_b2i { rewrite_b2i_expr(ctx, expr) } else { expr }
  if !ctx.inline_bounds && !ctx.scalar_loop_bounds {
    return e
  }
  match e {
    @moon_ast.MemLoad(kind, arg, addr) => {
      let width_opt = if ctx.inline_bounds {
        match simd_load_width(kind) {
          Some(w) => Some(w)
          None =>
            if ctx.scalar_loop_bounds && is_eligible_scalar_arg(arg, in_loop) {
              scalar_load_width(kind)
            } else {
              None
            }
        }
      } else if ctx.scalar_loop_bounds && is_eligible_scalar_arg(arg, in_loop) {
        scalar_load_width(kind)
      } else {
        None
      }
      match width_opt {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => {
              let (new_addr, new_arg) = emit_inline_bounds_stmts(
                ctx, arg, span, addr, out, checked_spans, coalesced_span,
              )
              @moon_ast.MemLoad(kind, new_arg, new_addr)
            }
            None => e
          }
        None => e
      }
    }
    @moon_ast.MemStore(kind, arg, addr, val) => {
      let is_simd = ctx.inline_bounds && simd_store_width(kind) is Some(_)
      let width_opt = if is_simd {
        simd_store_width(kind)
      } else if ctx.scalar_loop_bounds && is_eligible_scalar_arg(arg, in_loop) {
        scalar_store_width(kind)
      } else {
        None
      }
      match width_opt {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) =>
              if is_simd {
                let (new_addr, new_arg) = emit_inline_bounds_stmts(
                  ctx,
                  arg,
                  span,
                  addr,
                  out,
                  checked_spans,
                  None,
                )
                @moon_ast.MemStore(kind, new_arg, new_addr, val)
              } else {
                // Evaluate addr, then val (preserving Wasm trap eval order), then bounds check.
                let id = ctx.next_id
                ctx.next_id = id + 1
                let a_expr : @moon_ast.MExpr = match addr {
                  @moon_ast.Var(_) | @moon_ast.Lit(_) => addr
                  _ => {
                    let tmp = "_w2m_a_\{id}"
                    out.push(@moon_ast.Let(tmp, addr))
                    @moon_ast.Var(tmp)
                  }
                }
                let v_expr : @moon_ast.MExpr = match val {
                  @moon_ast.Var(_) | @moon_ast.Lit(_) => val
                  _ => {
                    let tmp = "_w2m_v_\{id}"
                    out.push(@moon_ast.Let(tmp, val))
                    @moon_ast.Var(tmp)
                  }
                }
                let (checked_addr, new_arg) = emit_inline_bounds_stmts(
                  ctx,
                  arg,
                  span,
                  a_expr,
                  out,
                  checked_spans,
                  None,
                )
                @moon_ast.MemStore(kind, new_arg, checked_addr, v_expr)
              }
            None => e
          }
        None => e
      }
    }
    @moon_ast.MemLoadLane(kind, arg, lane, addr, vec) =>
      if ctx.inline_bounds {
        match simd_checked_span(arg, simd_lane_width(kind)) {
          Some(span) => {
            let (new_addr, new_arg) = emit_inline_bounds_stmts(
              ctx,
              arg,
              span,
              addr,
              out,
              checked_spans,
              None,
            )
            @moon_ast.MemLoadLane(kind, new_arg, lane, new_addr, vec)
          }
          None => e
        }
      } else {
        e
      }
    @moon_ast.MemStoreLane(kind, arg, lane, addr, vec) =>
      if ctx.inline_bounds {
        match simd_checked_span(arg, simd_lane_width(kind)) {
          Some(span) => {
            let (new_addr, new_arg) = emit_inline_bounds_stmts(
              ctx,
              arg,
              span,
              addr,
              out,
              checked_spans,
              None,
            )
            @moon_ast.MemStoreLane(kind, new_arg, lane, new_addr, vec)
          }
          None => e
        }
      } else {
        e
      }
    _ => e
  }
}

///|
fn is_mem_data_reload(stmt : @moon_ast.MStmt) -> Bool {
  match stmt {
    @moon_ast.Assign(
      @moon_ast.Var("_w2m_mem_data"),
      @moon_ast.Field(@moon_ast.Field(@moon_ast.Var("rt"), "mem"), "data"),
    ) => true
    _ => false
  }
}

///|
fn emit_mem_len_reload(
  ctx : SimdOptCtx,
  mem_len_expr : @moon_ast.MExpr,
  out : Array[@moon_ast.MStmt],
) -> Unit {
  out.push(@moon_ast.Assign(@moon_ast.Var("_w2m_mem_len"), mem_len_expr))
  for c in ctx.mutable_limit_spans {
    match ctx.hoisted_limits.get(c) {
      Some(lim_name) =>
        out.push(
          @moon_ast.Assign(
            @moon_ast.Var(lim_name),
            @moon_ast.Bin(
              @moon_ast.Sub,
              @moon_ast.Var("_w2m_mem_len"),
              @moon_ast.Lit(@moon_ast.MI32(c)),
            ),
          ),
        )
      None => ()
    }
  }
}

///|
fn invert_int_cond(cond : @moon_ast.MExpr) -> @moon_ast.MExpr? {
  match cond {
    @moon_ast.Cmp(op, l, r) =>
      match op {
        @moon_ast.I32Eq => Some(@moon_ast.Cmp(@moon_ast.I32Ne, l, r))
        @moon_ast.I32Ne => Some(@moon_ast.Cmp(@moon_ast.I32Eq, l, r))
        @moon_ast.I32LtS => Some(@moon_ast.Cmp(@moon_ast.I32GeS, l, r))
        @moon_ast.I32GeS => Some(@moon_ast.Cmp(@moon_ast.I32LtS, l, r))
        @moon_ast.I32GtS => Some(@moon_ast.Cmp(@moon_ast.I32LeS, l, r))
        @moon_ast.I32LeS => Some(@moon_ast.Cmp(@moon_ast.I32GtS, l, r))
        @moon_ast.I32LtU => Some(@moon_ast.Cmp(@moon_ast.I32GeU, l, r))
        @moon_ast.I32GeU => Some(@moon_ast.Cmp(@moon_ast.I32LtU, l, r))
        @moon_ast.I32GtU => Some(@moon_ast.Cmp(@moon_ast.I32LeU, l, r))
        @moon_ast.I32LeU => Some(@moon_ast.Cmp(@moon_ast.I32GtU, l, r))
        @moon_ast.I64Eq => Some(@moon_ast.Cmp(@moon_ast.I64Ne, l, r))
        @moon_ast.I64Ne => Some(@moon_ast.Cmp(@moon_ast.I64Eq, l, r))
        @moon_ast.I64LtS => Some(@moon_ast.Cmp(@moon_ast.I64GeS, l, r))
        @moon_ast.I64GeS => Some(@moon_ast.Cmp(@moon_ast.I64LtS, l, r))
        @moon_ast.I64GtS => Some(@moon_ast.Cmp(@moon_ast.I64LeS, l, r))
        @moon_ast.I64LeS => Some(@moon_ast.Cmp(@moon_ast.I64GtS, l, r))
        @moon_ast.I64LtU => Some(@moon_ast.Cmp(@moon_ast.I64GeU, l, r))
        @moon_ast.I64GeU => Some(@moon_ast.Cmp(@moon_ast.I64LtU, l, r))
        @moon_ast.I64GtU => Some(@moon_ast.Cmp(@moon_ast.I64LeU, l, r))
        @moon_ast.I64LeU => Some(@moon_ast.Cmp(@moon_ast.I64GtU, l, r))
        _ => None
      }
    @moon_ast.Un(@moon_ast.I32Eqz, x) =>
      Some(@moon_ast.Cmp(@moon_ast.I32Ne, x, @moon_ast.Lit(@moon_ast.MI32(0))))
    @moon_ast.Un(@moon_ast.I64Eqz, x) =>
      Some(@moon_ast.Cmp(@moon_ast.I64Ne, x, @moon_ast.Lit(@moon_ast.MI64(0L))))
    @moon_ast.Bin(@moon_ast.Ne, x, @moon_ast.Lit(@moon_ast.MI32(0))) =>
      Some(@moon_ast.Un(@moon_ast.I32Eqz, x))
    _ => None
  }
}

///|
fn invert_loop_tail_br_if(
  simplify_cfg : Bool,
  lbl : String,
  body : Array[@moon_ast.MStmt],
) -> Array[@moon_ast.MStmt] {
  let n = body.length()
  if n < 2 {
    return body
  }
  match (body[n - 2], body[n - 1]) {
    (
      @moon_ast.If(cond, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))], []),
      @moon_ast.Expr(@moon_ast.Break(b_lbl, None)),
    )
    | (
      @moon_ast.IfOnly(cond, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))]),
      @moon_ast.Expr(@moon_ast.Break(b_lbl, None)),
    ) =>
      if c_lbl == lbl && b_lbl == lbl {
        match invert_int_cond(cond) {
          Some(inv) => {
            let out : Array[@moon_ast.MStmt] = []
            for i = 0; i < n - 2; i = i + 1 {
              out.push(body[i])
            }
            if simplify_cfg {
              out.push(
                @moon_ast.IfOnly(inv, [
                  @moon_ast.Expr(@moon_ast.Break(lbl, None)),
                ]),
              )
            } else {
              out.push(
                @moon_ast.If(
                  inv,
                  [@moon_ast.Expr(@moon_ast.Break(lbl, None))],
                  [],
                ),
              )
            }
            return out
          }
          None => ()
        }
      }
    _ => ()
  }
  body
}

///|
priv struct CountedLoopInfo {
  iv_slot : String
  iv_val : String
  limit_var : String
  max_span : Int32
}

///|
fn stmts_count_var_assigns(
  stmts : Array[@moon_ast.MStmt],
  target : String,
) -> Int32 {
  let mut count : Int32 = 0
  for stmt in stmts {
    match stmt {
      @moon_ast.Assign(@moon_ast.Var(name), _) =>
        if name == target {
          count = count + 1
        }
      @moon_ast.If(_, t, e) => {
        count = count + stmts_count_var_assigns(t, target)
        count = count + stmts_count_var_assigns(e, target)
      }
      @moon_ast.IfOnly(_, t) =>
        count = count + stmts_count_var_assigns(t, target)
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          count = count + stmts_count_var_assigns(arm.1, target)
        }
        count = count + stmts_count_var_assigns(default_s, target)
      }
      @moon_ast.While(_, b)
      | @moon_ast.LabeledWhile(_, b)
      | @moon_ast.LabeledBlock(_, b) =>
        count = count + stmts_count_var_assigns(b, target)
      @moon_ast.TryThrown(b, _, _, _, h) => {
        count = count + stmts_count_var_assigns(b, target)
        count = count + stmts_count_var_assigns(h, target)
      }
      _ => ()
    }
  }
  count
}

///|
fn stmts_defines_var(stmts : Array[@moon_ast.MStmt], target : String) -> Bool {
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(name, _) => if name == target { return true }
      @moon_ast.LetMut(binds) =>
        for b in binds {
          if b.name == target {
            return true
          }
        }
      @moon_ast.If(_, t, e) =>
        if stmts_defines_var(t, target) || stmts_defines_var(e, target) {
          return true
        }
      @moon_ast.IfOnly(_, t) => if stmts_defines_var(t, target) { return true }
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          if stmts_defines_var(arm.1, target) {
            return true
          }
        }
        if stmts_defines_var(default_s, target) {
          return true
        }
      }
      @moon_ast.While(_, b)
      | @moon_ast.LabeledWhile(_, b)
      | @moon_ast.LabeledBlock(_, b) =>
        if stmts_defines_var(b, target) {
          return true
        }
      @moon_ast.TryThrown(b, _, _, _, h) =>
        if stmts_defines_var(b, target) || stmts_defines_var(h, target) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn stmts_has_continue_for(stmts : Array[@moon_ast.MStmt], lbl : String) -> Bool {
  for stmt in stmts {
    match stmt {
      @moon_ast.Expr(@moon_ast.Continue(c)) => if c == lbl { return true }
      @moon_ast.If(_, t, e) =>
        if stmts_has_continue_for(t, lbl) || stmts_has_continue_for(e, lbl) {
          return true
        }
      @moon_ast.IfOnly(_, t) =>
        if stmts_has_continue_for(t, lbl) {
          return true
        }
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          if stmts_has_continue_for(arm.1, lbl) {
            return true
          }
        }
        if stmts_has_continue_for(default_s, lbl) {
          return true
        }
      }
      @moon_ast.While(_, b)
      | @moon_ast.LabeledWhile(_, b)
      | @moon_ast.LabeledBlock(_, b) =>
        if stmts_has_continue_for(b, lbl) {
          return true
        }
      @moon_ast.TryThrown(b, _, _, _, h) =>
        if stmts_has_continue_for(b, lbl) || stmts_has_continue_for(h, lbl) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn expr_checked_span_for_var(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
  iv_val : String,
) -> Int32? {
  match expr {
    @moon_ast.MemLoad(kind, arg, @moon_ast.Var(name)) =>
      if name == iv_val {
        let w_opt = if ctx.inline_bounds {
          match simd_load_width(kind) {
            Some(w) => Some(w)
            None =>
              if ctx.scalar_loop_bounds {
                scalar_load_width(kind)
              } else {
                None
              }
          }
        } else if ctx.scalar_loop_bounds {
          scalar_load_width(kind)
        } else {
          None
        }
        match w_opt {
          Some(w) => simd_checked_span(arg, w)
          None => None
        }
      } else {
        None
      }
    @moon_ast.MemStore(kind, arg, @moon_ast.Var(name), _) =>
      if name == iv_val {
        let w_opt = if ctx.inline_bounds {
          match simd_store_width(kind) {
            Some(w) => Some(w)
            None =>
              if ctx.scalar_loop_bounds {
                scalar_store_width(kind)
              } else {
                None
              }
          }
        } else if ctx.scalar_loop_bounds {
          scalar_store_width(kind)
        } else {
          None
        }
        match w_opt {
          Some(w) => simd_checked_span(arg, w)
          None => None
        }
      } else {
        None
      }
    @moon_ast.MemLoadLane(kind, arg, _, @moon_ast.Var(name), _)
    | @moon_ast.MemStoreLane(kind, arg, _, @moon_ast.Var(name), _) =>
      if ctx.inline_bounds && name == iv_val {
        simd_checked_span(arg, simd_lane_width(kind))
      } else {
        None
      }
    _ => None
  }
}

///|
fn collect_iv_max_span(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
  iv_val : String,
) -> Int32 {
  let mut max_span : Int32 = 0
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(_, e) | @moon_ast.Expr(e) =>
        match expr_checked_span_for_var(ctx, e, iv_val) {
          Some(s) => if s > max_span { max_span = s }
          None => ()
        }
      @moon_ast.If(_, t, e) => {
        let mt = collect_iv_max_span(ctx, t, iv_val)
        let me = collect_iv_max_span(ctx, e, iv_val)
        if mt > max_span {
          max_span = mt
        }
        if me > max_span {
          max_span = me
        }
      }
      @moon_ast.IfOnly(_, t) => {
        let mt = collect_iv_max_span(ctx, t, iv_val)
        if mt > max_span {
          max_span = mt
        }
      }
      @moon_ast.Match(_, arms, default_s) => {
        for arm in arms {
          let ma = collect_iv_max_span(ctx, arm.1, iv_val)
          if ma > max_span {
            max_span = ma
          }
        }
        let md = collect_iv_max_span(ctx, default_s, iv_val)
        if md > max_span {
          max_span = md
        }
      }
      @moon_ast.LabeledBlock(_, b) => {
        let mb = collect_iv_max_span(ctx, b, iv_val)
        if mb > max_span {
          max_span = mb
        }
      }
      _ => ()
    }
  }
  max_span
}

///|
fn match_iv_add_step(expr : @moon_ast.MExpr, iv_val : String) -> Int32? {
  match expr {
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Var(v),
      @moon_ast.Lit(@moon_ast.MI32(step)),
    ) =>
      if v == iv_val && step >= 1 && step <= 4096 {
        Some(step)
      } else {
        None
      }
    @moon_ast.Bin(
      @moon_ast.Add,
      @moon_ast.Lit(@moon_ast.MI32(step)),
      @moon_ast.Var(v),
    ) =>
      if v == iv_val && step >= 1 && step <= 4096 {
        Some(step)
      } else {
        None
      }
    _ => None
  }
}

///|
fn detect_counted_loop(
  ctx : SimdOptCtx,
  lbl : String,
  body : Array[@moon_ast.MStmt],
) -> CountedLoopInfo? {
  let n = body.length()
  if n < 3 || stmts_may_grow_memory(body) {
    return None
  }
  let (iv_val, iv_slot) = match body[0] {
    @moon_ast.Let(v, @moon_ast.Var(slot)) =>
      if ctx.mutated_vars.contains(slot) && !ctx.mutated_vars.contains(v) {
        (v, slot)
      } else {
        return None
      }
    _ => return None
  }
  if stmts_count_var_assigns(body, iv_slot) != 1 {
    return None
  }
  // Tail must be `if cond { continue lbl~ } else {} ; break lbl~` with no other continue.
  let cond_expr = match (body[n - 2], body[n - 1]) {
    (
      @moon_ast.If(cond, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))], []),
      @moon_ast.Expr(@moon_ast.Break(b_lbl, None)),
    )
    | (
      @moon_ast.IfOnly(cond, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))]),
      @moon_ast.Expr(@moon_ast.Break(b_lbl, None)),
    ) =>
      if c_lbl == lbl && b_lbl == lbl {
        unwrap_b2i_cond(cond)
      } else {
        return None
      }
    _ => return None
  }
  let prefix : Array[@moon_ast.MStmt] = []
  for i = 0; i < n - 2; i = i + 1 {
    prefix.push(body[i])
  }
  if stmts_has_continue_for(prefix, lbl) {
    return None
  }
  // Find `let iv_next = iv_val + step` (optional) and top-level `iv_slot = iv_next` or `iv_val + step`.
  let add_vars : Map[String, Int32] = Map([])
  let mut iv_next_var : String? = None
  let mut step_found : Int32 = 0
  for i = 1; i < n - 2; i = i + 1 {
    match body[i] {
      @moon_ast.Let(v, e) =>
        match match_iv_add_step(e, iv_val) {
          Some(st) => add_vars[v] = st
          None => ()
        }
      @moon_ast.Assign(@moon_ast.Var(slot), rhs) =>
        if slot == iv_slot {
          match match_iv_add_step(rhs, iv_val) {
            Some(st) => step_found = st
            None =>
              match rhs {
                @moon_ast.Var(nv) =>
                  match add_vars.get(nv) {
                    Some(st) => {
                      step_found = st
                      iv_next_var = Some(nv)
                    }
                    None => return None
                  }
                _ => return None
              }
          }
        }
      _ => ()
    }
  }
  if step_found <= 0 {
    return None
  }
  let limit_var = match cond_expr {
    @moon_ast.Cmp(@moon_ast.I32LtS | @moon_ast.I32LtU, lhs, @moon_ast.Var(lim)) => {
      let lhs_ok = match lhs {
        @moon_ast.Var(v) =>
          v == iv_slot ||
          (match iv_next_var {
            Some(nv) => v == nv
            None => false
          })
        _ =>
          match match_iv_add_step(lhs, iv_val) {
            Some(st) => st == step_found
            None => false
          }
      }
      if !lhs_ok ||
        lim == iv_val ||
        lim == iv_slot ||
        ctx.mutated_vars.contains(lim) ||
        stmts_defines_var(body, lim) {
        return None
      }
      lim
    }
    _ => return None
  }
  let max_span = collect_iv_max_span(ctx, body, iv_val)
  if max_span <= 0 {
    return None
  }
  Some({ iv_slot, iv_val, limit_var, max_span, })
}

///|
fn rewrite_stmts(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
  in_loop : Bool,
) -> Array[@moon_ast.MStmt] {
  rewrite_stmts_inner(ctx, stmts, in_loop, None)
}

///|
fn rewrite_stmts_inner(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
  in_loop : Bool,
  prechecked : (String, Int32)?,
) -> Array[@moon_ast.MStmt] {
  let out : Array[@moon_ast.MStmt] = []
  let checked_spans : Map[String, Int32] = Map([])
  match prechecked {
    Some((var_name, span)) => checked_spans[var_name] = span
    None => ()
  }
  let mem_len_expr : @moon_ast.MExpr = @moon_ast.Field(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    "byte_len",
  )
  for idx = 0; idx < stmts.length(); idx = idx + 1 {
    let stmt = stmts[idx]
    match stmt {
      @moon_ast.Let(name, e) => {
        let coalesced_span : Int32? = match
          eligible_load_base_and_span(ctx, e, in_loop) {
          Some((base, span)) => {
            let already_covered = match checked_spans.get(base) {
              Some(prev) => prev >= span
              None => false
            }
            if already_covered {
              None
            } else {
              let max_s = lookahead_max_load_span(
                ctx, stmts, idx, base, span, in_loop,
              )
              if max_s > span {
                Some(max_s)
              } else {
                None
              }
            }
          }
          None => None
        }
        let new_e = rewrite_simd_mem_expr(
          ctx, e, in_loop, out, checked_spans, coalesced_span,
        )
        out.push(@moon_ast.Let(name, new_e))
        if ctx.reload_len_on_call && expr_may_grow_memory(new_e) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
          checked_spans.clear()
        }
      }
      @moon_ast.LetMut(binds) =>
        if ctx.unwrap_b2i {
          let new_binds : Array[@moon_ast.MBind] = []
          for b in binds {
            new_binds.push({
              name: b.name,
              ty: b.ty,
              expr: rewrite_b2i_expr(ctx, b.expr),
            })
          }
          out.push(@moon_ast.LetMut(new_binds))
        } else {
          out.push(stmt)
        }
      @moon_ast.Assign(lhs, rhs) => {
        let new_rhs = if ctx.unwrap_b2i {
          rewrite_b2i_expr(ctx, rhs)
        } else {
          rhs
        }
        out.push(@moon_ast.Assign(lhs, new_rhs))
        if (ctx.inline_bounds || ctx.scalar_loop_bounds) &&
          is_mem_data_reload(stmt) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
          checked_spans.clear()
        } else if ctx.reload_len_on_call && expr_may_grow_memory(new_rhs) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
          checked_spans.clear()
        }
      }
      @moon_ast.Expr(e) => {
        let new_e = rewrite_simd_mem_expr(
          ctx,
          e,
          in_loop,
          out,
          checked_spans,
          None,
        )
        out.push(@moon_ast.Expr(new_e))
        if ctx.reload_len_on_call && expr_may_grow_memory(new_e) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
          checked_spans.clear()
        }
      }
      @moon_ast.If(cond, then_s, else_s) => {
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        let new_then = rewrite_stmts_inner(ctx, then_s, in_loop, prechecked)
        let new_else = rewrite_stmts_inner(ctx, else_s, in_loop, prechecked)
        if ctx.simplify_cfg && new_else.length() == 0 {
          out.push(@moon_ast.IfOnly(new_cond, new_then))
        } else {
          out.push(@moon_ast.If(new_cond, new_then, new_else))
        }
      }
      @moon_ast.IfOnly(cond, then_s) => {
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        out.push(
          @moon_ast.IfOnly(
            new_cond,
            rewrite_stmts_inner(ctx, then_s, in_loop, prechecked),
          ),
        )
      }
      @moon_ast.Match(scrut, arms, default_s) => {
        let new_scrut = if ctx.unwrap_b2i {
          rewrite_b2i_expr(ctx, scrut)
        } else {
          scrut
        }
        let new_arms : Array[(Array[Int32], Array[@moon_ast.MStmt])] = []
        for arm in arms {
          new_arms.push(
            (arm.0, rewrite_stmts_inner(ctx, arm.1, in_loop, prechecked)),
          )
        }
        out.push(
          @moon_ast.Match(
            new_scrut,
            new_arms,
            rewrite_stmts_inner(ctx, default_s, in_loop, prechecked),
          ),
        )
      }
      @moon_ast.While(cond, body) => {
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        out.push(
          @moon_ast.While(new_cond, rewrite_stmts_inner(ctx, body, true, None)),
        )
      }
      @moon_ast.LabeledWhile(lbl, body) => {
        let mut versioned = false
        if ctx.inline_bounds || ctx.scalar_loop_bounds {
          match detect_counted_loop(ctx, lbl, body) {
            Some(info) => {
              let id = ctx.next_id
              ctx.next_id = id + 1
              let lim_expr : @moon_ast.MExpr = match
                ctx.hoisted_limits.get(info.max_span) {
                Some(name) => @moon_ast.Var(name)
                None => {
                  let tmp = "_w2m_lim_\{id}"
                  out.push(
                    @moon_ast.Let(
                      tmp,
                      @moon_ast.Bin(
                        @moon_ast.Sub,
                        @moon_ast.Var("_w2m_mem_len"),
                        @moon_ast.Lit(@moon_ast.MI32(info.max_span)),
                      ),
                    ),
                  )
                  @moon_ast.Var(tmp)
                }
              }
              let guard_c1 = @moon_ast.Cmp(
                @moon_ast.I32LeU,
                lim_expr,
                @moon_ast.Lit(@moon_ast.MI32(0x7FFF0000)),
              )
              let guard_c2 = @moon_ast.Cmp(
                @moon_ast.I32LeU,
                @moon_ast.Var(info.iv_slot),
                lim_expr,
              )
              let guard_c3 = @moon_ast.Cmp(
                @moon_ast.I32LeU,
                @moon_ast.Var(info.limit_var),
                lim_expr,
              )
              let guard_cond = @moon_ast.Cmp(
                @moon_ast.I32Ne,
                @moon_ast.If(
                  guard_c1,
                  @moon_ast.If(
                    guard_c2,
                    @moon_ast.If(
                      guard_c3,
                      @moon_ast.Lit(@moon_ast.MI32(1)),
                      @moon_ast.Lit(@moon_ast.MI32(0)),
                    ),
                    @moon_ast.Lit(@moon_ast.MI32(0)),
                  ),
                  @moon_ast.Lit(@moon_ast.MI32(0)),
                ),
                @moon_ast.Lit(@moon_ast.MI32(0)),
              )
              let raw_fast = rewrite_stmts_inner(
                ctx,
                body,
                true,
                Some((info.iv_val, info.max_span)),
              )
              let raw_slow = rewrite_stmts_inner(ctx, body, true, None)
              let fast_body = if ctx.unwrap_b2i {
                invert_loop_tail_br_if(ctx.simplify_cfg, lbl, raw_fast)
              } else {
                raw_fast
              }
              let slow_body = if ctx.unwrap_b2i {
                invert_loop_tail_br_if(ctx.simplify_cfg, lbl, raw_slow)
              } else {
                raw_slow
              }
              out.push(
                @moon_ast.If(
                  guard_cond,
                  [@moon_ast.LabeledWhile(lbl, fast_body)],
                  [@moon_ast.LabeledWhile(lbl, slow_body)],
                ),
              )
              versioned = true
            }
            None => ()
          }
        }
        if !versioned {
          let raw_body = rewrite_stmts_inner(ctx, body, true, None)
          let final_body = if ctx.unwrap_b2i {
            invert_loop_tail_br_if(ctx.simplify_cfg, lbl, raw_body)
          } else {
            raw_body
          }
          out.push(@moon_ast.LabeledWhile(lbl, final_body))
        }
      }
      @moon_ast.LabeledBlock(lbl, body) =>
        out.push(
          @moon_ast.LabeledBlock(
            lbl,
            rewrite_stmts_inner(ctx, body, in_loop, prechecked),
          ),
        )
      @moon_ast.TryThrown(body, tv, av, sv, handler) => {
        let new_body = rewrite_stmts_inner(ctx, body, in_loop, prechecked)
        let rewritten_handler = rewrite_stmts_inner(ctx, handler, in_loop, None)
        let new_handler = if ctx.reload_len_on_call {
          let h : Array[@moon_ast.MStmt] = []
          emit_mem_len_reload(ctx, mem_len_expr, h)
          for s in rewritten_handler {
            h.push(s)
          }
          h
        } else {
          rewritten_handler
        }
        out.push(@moon_ast.TryThrown(new_body, tv, av, sv, new_handler))
      }
      @moon_ast.Return(Some(e)) =>
        if ctx.unwrap_b2i {
          out.push(@moon_ast.Return(Some(rewrite_b2i_expr(ctx, e))))
        } else {
          out.push(stmt)
        }
      @moon_ast.Return(None) | @moon_ast.Raise(_) => out.push(stmt)
      @moon_ast.GlobalSet(idx, ty, e) => {
        let new_e = if ctx.unwrap_b2i { rewrite_b2i_expr(ctx, e) } else { e }
        out.push(@moon_ast.GlobalSet(idx, ty, new_e))
        if ctx.reload_len_on_call && expr_may_grow_memory(new_e) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
        }
      }
    }
  }
  out
}

///|
/// `lower_func_with_opts` の出力 `MFunc` に対し、SIMD・ループ内スカラーインライン境界検査と
/// `@rt.b2i(b) != 0` の展開を行う。どちらも該当する最適化フラグが OFF のときは
/// 無変更で返す。
fn optimize_simd_mfunc(
  mf : @moon_ast.MFunc,
  opts : LowerMemOpts,
) -> @moon_ast.MFunc {
  let mut mem_data_idx : Int32 = -1
  let mut mem_data_mode : Int32 = 0
  if opts.enable_bce && !opts.mem_shared {
    for i = 0; i < mf.body.length(); i = i + 1 {
      match mf.body[i] {
        @moon_ast.Let("_w2m_mem_data", _) => {
          mem_data_idx = i
          mem_data_mode = 1
          break
        }
        @moon_ast.LetMut(binds) =>
          if binds.length() == 1 && binds[0].name == "_w2m_mem_data" {
            mem_data_idx = i
            mem_data_mode = 2
            break
          }
        _ => ()
      }
    }
  }
  let simd_spans : Map[Int32, Bool] = Map([])
  if mem_data_mode > 0 {
    collect_simd_spans(mf.body, simd_spans)
  }
  let scalar_spans : Map[Int32, Bool] = Map([])
  let scalar_count = Ref(0)
  let scalar_in_loop = Ref(false)
  if opts.enable_bce && opts.has_memory && !opts.mem_shared {
    collect_scalar_spans(
      mf.body,
      scalar_spans,
      false,
      scalar_count,
      scalar_in_loop,
    )
  }
  let inline_bounds = simd_spans.length() > 0
  let scalar_loop_bounds = scalar_spans.length() > 0 &&
    (scalar_in_loop.val || scalar_count.val >= 2)
  let simplify_cfg = opts.enable_expr || opts.enable_licm
  if !inline_bounds && !scalar_loop_bounds && !simplify_cfg {
    return mf
  }
  let all_spans : Map[Int32, Bool] = Map([])
  simd_spans.each(fn(c, _) { all_spans[c] = true })
  scalar_spans.each(fn(c, _) { all_spans[c] = true })
  let hoisted_limits : Map[Int32, String] = Map([])
  let mutable_limit_spans : Array[Int32] = []
  let mem_min_bytes : Int64 = if opts.has_memory &&
    opts.mem_min_pages > 0 &&
    opts.mem_min_pages <= 32767 {
    opts.mem_min_pages.to_int64() * 65536L
  } else {
    0L
  }
  let mem_len_expr : @moon_ast.MExpr = @moon_ast.Field(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    "byte_len",
  )
  let body_with_hoist : Array[@moon_ast.MStmt] = []
  let mut reload_len_on_call = false
  if inline_bounds || scalar_loop_bounds {
    if mem_data_mode > 0 {
      for i = 0; i < mf.body.length(); i = i + 1 {
        if i == mem_data_idx {
          if mem_data_mode == 1 {
            body_with_hoist.push(mf.body[i])
            body_with_hoist.push(@moon_ast.Let("_w2m_mem_len", mem_len_expr))
            let span_list : Array[Int32] = []
            all_spans.each(fn(c, _) { span_list.push(c) })
            span_list.sort()
            for c in span_list {
              let lim_name = "_w2m_mem_lim_\{c}"
              body_with_hoist.push(
                @moon_ast.Let(
                  lim_name,
                  @moon_ast.Bin(
                    @moon_ast.Sub,
                    @moon_ast.Var("_w2m_mem_len"),
                    @moon_ast.Lit(@moon_ast.MI32(c)),
                  ),
                ),
              )
              hoisted_limits[c] = lim_name
            }
          } else {
            match mf.body[i] {
              @moon_ast.LetMut(binds) => {
                let new_binds : Array[@moon_ast.MBind] = []
                for b in binds {
                  new_binds.push(b)
                }
                new_binds.push({
                  name: "_w2m_mem_len",
                  ty: @moon_ast.Int,
                  expr: mem_len_expr,
                })
                body_with_hoist.push(@moon_ast.LetMut(new_binds))
              }
              other => body_with_hoist.push(other)
            }
          }
        } else {
          body_with_hoist.push(mf.body[i])
        }
      }
    } else {
      // Pure scalar function with loop-nested checked memory accesses.
      let may_grow = stmts_may_grow_memory(mf.body)
      let span_list : Array[Int32] = []
      all_spans.each(fn(c, _) { span_list.push(c) })
      span_list.sort()
      if !may_grow {
        body_with_hoist.push(@moon_ast.Let("_w2m_mem_len", mem_len_expr))
        for c in span_list {
          let lim_name = "_w2m_mem_lim_\{c}"
          body_with_hoist.push(
            @moon_ast.Let(
              lim_name,
              @moon_ast.Bin(
                @moon_ast.Sub,
                @moon_ast.Var("_w2m_mem_len"),
                @moon_ast.Lit(@moon_ast.MI32(c)),
              ),
            ),
          )
          hoisted_limits[c] = lim_name
        }
      } else {
        reload_len_on_call = true
        let binds : Array[@moon_ast.MBind] = [
          { name: "_w2m_mem_len", ty: @moon_ast.Int, expr: mem_len_expr, },
        ]
        for c in span_list {
          let lim_name = "_w2m_mem_lim_\{c}"
          binds.push({
            name: lim_name,
            ty: @moon_ast.Int,
            expr: @moon_ast.Bin(
              @moon_ast.Sub,
              @moon_ast.Var("_w2m_mem_len"),
              @moon_ast.Lit(@moon_ast.MI32(c)),
            ),
          })
          hoisted_limits[c] = lim_name
          mutable_limit_spans.push(c)
        }
        body_with_hoist.push(@moon_ast.LetMut(binds))
      }
      for s in mf.body {
        body_with_hoist.push(s)
      }
    }
  } else {
    for s in mf.body {
      body_with_hoist.push(s)
    }
  }
  let const_i32 : Map[String, Int32] = Map([])
  let const_i64 : Map[String, Int64] = Map([])
  let mutated_vars : Map[String, Bool] = Map([])
  if opts.enable_expr || inline_bounds || scalar_loop_bounds {
    collect_immutable_consts(
      body_with_hoist, const_i32, const_i64, mutated_vars,
    )
  }
  let ctx : SimdOptCtx = {
    inline_bounds,
    scalar_loop_bounds,
    reload_len_on_call,
    unwrap_b2i: opts.enable_expr,
    simplify_cfg,
    mem_min_bytes,
    hoisted_limits,
    mutable_limit_spans,
    const_i32,
    const_i64,
    mutated_vars,
    next_id: 0,
  }
  let new_body = rewrite_stmts(ctx, body_with_hoist, false)
  // Step 2: 検査付きカウントループのガード付きバージョニング＋アンロール（loop_unroll.mbt）。
  let final_body = if !opts.mem_shared {
    unroll_counted_loops(new_body)
  } else {
    new_body
  }
  {
    doc: mf.doc,
    name: mf.name,
    params: mf.params,
    result: mf.result,
    body: final_body,
  }
}
