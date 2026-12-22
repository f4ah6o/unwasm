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
fn scalar_expr_span(expr : @moon_ast.MExpr) -> Int32? {
  match expr {
    @moon_ast.MemLoad(kind, arg, _) =>
      match scalar_load_width(kind) {
        Some(w) => simd_checked_span(arg, w)
        None => None
      }
    @moon_ast.MemStore(kind, arg, _, _) =>
      match scalar_store_width(kind) {
        Some(w) => simd_checked_span(arg, w)
        None => None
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
        match scalar_expr_span(e) {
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
      @moon_ast.Match(s, arms, d) => {
        if expr_may_grow_memory(s) || stmts_may_grow_memory(d) {
          return true
        }
        for arm in arms {
          if stmts_may_grow_memory(arm.1) {
            return true
          }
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
      @moon_ast.Match(_, arms, d) => {
        for arm in arms {
          collect_immutable_consts(arm.1, i32_map, i64_map, mutated)
        }
        collect_immutable_consts(d, i32_map, i64_map, mutated)
      }
      @moon_ast.While(_, b)
      | @moon_ast.LabeledWhile(_, b)
      | @moon_ast.LabeledBlock(_, b) =>
        collect_immutable_consts(b, i32_map, i64_map, mutated)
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
fn invert_int_cond(cond : @moon_ast.MExpr) -> @moon_ast.MExpr? {
  match cond {
    @moon_ast.Cmp(op, l, r) =>
      match op {
        @moon_ast.I32Eq => Some(@moon_ast.Cmp(@moon_ast.I32Ne, l, r))
        @moon_ast.I32Ne => Some(@moon_ast.Cmp(@moon_ast.I32Eq, l, r))
        @moon_ast.I32LtS => Some(@moon_ast.Cmp(@moon_ast.I32GeS, l, r))
        @moon_ast.I32LtU => Some(@moon_ast.Cmp(@moon_ast.I32GeU, l, r))
        @moon_ast.I32GtS => Some(@moon_ast.Cmp(@moon_ast.I32LeS, l, r))
        @moon_ast.I32GtU => Some(@moon_ast.Cmp(@moon_ast.I32LeU, l, r))
        @moon_ast.I32LeS => Some(@moon_ast.Cmp(@moon_ast.I32GtS, l, r))
        @moon_ast.I32LeU => Some(@moon_ast.Cmp(@moon_ast.I32GtU, l, r))
        @moon_ast.I32GeS => Some(@moon_ast.Cmp(@moon_ast.I32LtS, l, r))
        @moon_ast.I32GeU => Some(@moon_ast.Cmp(@moon_ast.I32LtU, l, r))
        @moon_ast.I64Eq => Some(@moon_ast.Cmp(@moon_ast.I64Ne, l, r))
        @moon_ast.I64Ne => Some(@moon_ast.Cmp(@moon_ast.I64Eq, l, r))
        @moon_ast.I64LtS => Some(@moon_ast.Cmp(@moon_ast.I64GeS, l, r))
        @moon_ast.I64LtU => Some(@moon_ast.Cmp(@moon_ast.I64GeU, l, r))
        @moon_ast.I64GtS => Some(@moon_ast.Cmp(@moon_ast.I64LeS, l, r))
        @moon_ast.I64GtU => Some(@moon_ast.Cmp(@moon_ast.I64LeU, l, r))
        @moon_ast.I64LeS => Some(@moon_ast.Cmp(@moon_ast.I64GtS, l, r))
        @moon_ast.I64LeU => Some(@moon_ast.Cmp(@moon_ast.I64GtU, l, r))
        @moon_ast.I64GeS => Some(@moon_ast.Cmp(@moon_ast.I64LtS, l, r))
        @moon_ast.I64GeU => Some(@moon_ast.Cmp(@moon_ast.I64LtU, l, r))
        _ => None
      }
    @moon_ast.Bin(@moon_ast.Ne, x, @moon_ast.Lit(@moon_ast.MI32(0))) =>
      Some(@moon_ast.Cmp(@moon_ast.I32Eq, x, @moon_ast.Lit(@moon_ast.MI32(0))))
    @moon_ast.Un(@moon_ast.I32Eqz, x) =>
      Some(@moon_ast.Cmp(@moon_ast.I32Ne, x, @moon_ast.Lit(@moon_ast.MI32(0))))
    @moon_ast.Un(@moon_ast.I64Eqz, x) =>
      Some(@moon_ast.Cmp(@moon_ast.I64Ne, x, @moon_ast.Lit(@moon_ast.MI64(0L))))
    _ => None
  }
}

///|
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
fn emit_inline_bounds_stmts(
  ctx : SimdOptCtx,
  arg : @moon_ast.MMemArg,
  span : Int32,
  addr : @moon_ast.MExpr,
  checked_base : Map[String, Int32],
  out : Array[@moon_ast.MStmt],
) -> (@moon_ast.MExpr, @moon_ast.MMemArg) {
  let checked_arg : @moon_ast.MMemArg = {
    align: arg.align,
    offset: arg.offset,
    addr_mode: @moon_ast.AddrDirect,
    check_mode: @moon_ast.AccessUnchecked,
  }
  match addr {
    @moon_ast.Var(v) =>
      match checked_base.get(v) {
        Some(prev) => if span <= prev { return (addr, checked_arg) }
        None => ()
      }
    _ => ()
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
  let lim_expr : @moon_ast.MExpr = match ctx.hoisted_limits.get(span) {
    Some(name) => @moon_ast.Var(name)
    None => {
      let tmp = "_w2m_lim_\{id}"
      out.push(
        @moon_ast.Let(
          tmp,
          @moon_ast.Bin(
            @moon_ast.Sub,
            @moon_ast.Var("_w2m_mem_len"),
            @moon_ast.Lit(@moon_ast.MI32(span)),
          ),
        ),
      )
      @moon_ast.Var(tmp)
    }
  }
  if span.to_int64() > ctx.mem_min_bytes {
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
    @moon_ast.Var(v) => checked_base[v] = span
    _ => ()
  }
  (a_expr, checked_arg)
}

///|
fn load_base_var_span(
  ctx : SimdOptCtx,
  stmt : @moon_ast.MStmt,
) -> (String, Int32)? {
  match stmt {
    @moon_ast.Let(_, @moon_ast.MemLoad(kind, arg, @moon_ast.Var(v))) => {
      let width_opt = if ctx.inline_bounds {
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
      match width_opt {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => Some((v, span))
            None => None
          }
        None => None
      }
    }
    _ => None
  }
}

///|
fn rewrite_simd_mem_expr(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
  checked_base : Map[String, Int32],
  out : Array[@moon_ast.MStmt],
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
      match width_opt {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => {
              let (new_addr, new_arg) = emit_inline_bounds_stmts(
                ctx, arg, span, addr, checked_base, out,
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
      } else if ctx.scalar_loop_bounds {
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
                  ctx, arg, span, addr, checked_base, out,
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
                  ctx, arg, span, a_expr, checked_base, out,
                )
                @moon_ast.MemStore(kind, new_arg, checked_addr, v_expr)
              }
            None => e
          }
        None => e
      }
    }
    @moon_ast.MemLoadLane(kind, arg, lane, addr, vec) =>
      match simd_checked_span(arg, simd_lane_width(kind)) {
        Some(span) => {
          let (new_addr, new_arg) = emit_inline_bounds_stmts(
            ctx, arg, span, addr, checked_base, out,
          )
          @moon_ast.MemLoadLane(kind, new_arg, lane, new_addr, vec)
        }
        None => e
      }
    @moon_ast.MemStoreLane(kind, arg, lane, addr, vec) =>
      match simd_checked_span(arg, simd_lane_width(kind)) {
        Some(span) => {
          let (new_addr, new_arg) = emit_inline_bounds_stmts(
            ctx, arg, span, addr, checked_base, out,
          )
          @moon_ast.MemStoreLane(kind, new_arg, lane, new_addr, vec)
        }
        None => e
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
fn rewrite_stmts(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
) -> Array[@moon_ast.MStmt] {
  let out : Array[@moon_ast.MStmt] = []
  let checked_base : Map[String, Int32] = Map([])
  let mem_len_expr : @moon_ast.MExpr = @moon_ast.Field(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    "byte_len",
  )
  for i = 0; i < stmts.length(); i = i + 1 {
    let stmt = stmts[i]
    // Basic-block span coalescing: when consecutive pure MemLoads share the same
    // base variable, pre-check the maximum span once so subsequent loads skip checks.
    if ctx.inline_bounds || ctx.scalar_loop_bounds {
      match load_base_var_span(ctx, stmt) {
        Some((base_v, first_span)) => {
          let mut max_span = first_span
          let mut j = i + 1
          while j < stmts.length() {
            match load_base_var_span(ctx, stmts[j]) {
              Some((v2, sp2)) =>
                if v2 == base_v {
                  if sp2 > max_span {
                    max_span = sp2
                  }
                  j = j + 1
                } else {
                  break
                }
              None => break
            }
          }
          if max_span > first_span {
            let dummy_arg : @moon_ast.MMemArg = {
              align: 0,
              offset: 0,
              addr_mode: @moon_ast.AddrMemAddr,
              check_mode: @moon_ast.AccessChecked,
            }
            let _ = emit_inline_bounds_stmts(
              ctx,
              dummy_arg,
              max_span,
              @moon_ast.Var(base_v),
              checked_base,
              out,
            )
          }
        }
        None => ()
      }
    }
    match stmt {
      @moon_ast.Let(name, e) => {
        let new_e = rewrite_simd_mem_expr(ctx, e, checked_base, out)
        out.push(@moon_ast.Let(name, new_e))
        checked_base.remove(name)
        if ctx.reload_len_on_call && expr_may_grow_memory(new_e) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
        }
      }
      @moon_ast.LetMut(binds) => {
        for b in binds {
          checked_base.remove(b.name)
        }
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
      }
      @moon_ast.Assign(lhs, rhs) => {
        let new_rhs = if ctx.unwrap_b2i {
          rewrite_b2i_expr(ctx, rhs)
        } else {
          rhs
        }
        out.push(@moon_ast.Assign(lhs, new_rhs))
        match lhs {
          @moon_ast.Var(v) => checked_base.remove(v)
          _ => ()
        }
        if (ctx.inline_bounds || ctx.scalar_loop_bounds) &&
          is_mem_data_reload(stmt) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
        } else if ctx.reload_len_on_call && expr_may_grow_memory(new_rhs) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
        }
      }
      @moon_ast.Expr(e) => {
        let new_e = rewrite_simd_mem_expr(ctx, e, checked_base, out)
        out.push(@moon_ast.Expr(new_e))
        if ctx.reload_len_on_call && expr_may_grow_memory(new_e) {
          emit_mem_len_reload(ctx, mem_len_expr, out)
        }
      }
      @moon_ast.If(cond, then_s, else_s) => {
        checked_base.clear()
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        let new_then = rewrite_stmts(ctx, then_s)
        let new_else = rewrite_stmts(ctx, else_s)
        if ctx.simplify_cfg && new_else.length() == 0 {
          out.push(@moon_ast.IfOnly(new_cond, new_then))
        } else {
          out.push(@moon_ast.If(new_cond, new_then, new_else))
        }
      }
      @moon_ast.IfOnly(cond, then_s) => {
        checked_base.clear()
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        out.push(@moon_ast.IfOnly(new_cond, rewrite_stmts(ctx, then_s)))
      }
      @moon_ast.Match(scrutinee, arms, default_s) => {
        checked_base.clear()
        let new_scrutinee = if ctx.unwrap_b2i {
          rewrite_b2i_expr(ctx, scrutinee)
        } else {
          scrutinee
        }
        let new_arms : Array[(Array[Int32], Array[@moon_ast.MStmt])] = []
        for arm in arms {
          new_arms.push((arm.0, rewrite_stmts(ctx, arm.1)))
        }
        out.push(
          @moon_ast.Match(
            new_scrutinee,
            new_arms,
            rewrite_stmts(ctx, default_s),
          ),
        )
      }
      @moon_ast.While(cond, body) => {
        checked_base.clear()
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(ctx, cond))
        } else {
          cond
        }
        out.push(@moon_ast.While(new_cond, rewrite_stmts(ctx, body)))
      }
      @moon_ast.LabeledWhile(lbl, body) => {
        checked_base.clear()
        let new_body = rewrite_stmts(ctx, body)
        if ctx.simplify_cfg && new_body.length() >= 2 {
          let n = new_body.length()
          let tail_is_break = match new_body[n - 1] {
            @moon_ast.Expr(@moon_ast.Break(b_lbl, None)) => b_lbl == lbl
            _ => false
          }
          if tail_is_break {
            let cont_cond : @moon_ast.MExpr? = match new_body[n - 2] {
              @moon_ast.IfOnly(c, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))]) =>
                if c_lbl == lbl {
                  Some(c)
                } else {
                  None
                }
              @moon_ast.If(c, [@moon_ast.Expr(@moon_ast.Continue(c_lbl))], []) =>
                if c_lbl == lbl {
                  Some(c)
                } else {
                  None
                }
              _ => None
            }
            match cont_cond {
              Some(c) =>
                match invert_int_cond(c) {
                  Some(inv) => {
                    let _ = new_body.pop()
                    let _ = new_body.pop()
                    new_body.push(
                      @moon_ast.IfOnly(inv, [
                        @moon_ast.Expr(@moon_ast.Break(lbl, None)),
                      ]),
                    )
                  }
                  None => ()
                }
              None => ()
            }
          }
        }
        out.push(@moon_ast.LabeledWhile(lbl, new_body))
      }
      @moon_ast.LabeledBlock(lbl, body) => {
        checked_base.clear()
        out.push(@moon_ast.LabeledBlock(lbl, rewrite_stmts(ctx, body)))
      }
      @moon_ast.TryThrown(body, tv, av, sv, handler) => {
        checked_base.clear()
        let new_body = rewrite_stmts(ctx, body)
        let rewritten_handler = rewrite_stmts(ctx, handler)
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
  let scalar_count = Ref::new(0)
  let scalar_in_loop = Ref::new(false)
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
  if opts.enable_expr {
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
  let new_body = rewrite_stmts(ctx, body_with_hoist)
  {
    doc: mf.doc,
    name: mf.name,
    params: mf.params,
    result: mf.result,
    body: new_body,
  }
}
