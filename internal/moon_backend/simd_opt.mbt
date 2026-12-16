///|
/// SIMD 性能改善のための MFunc 後段最適化パス。
///
/// 1. `opts.enable_bce` 有効時、静的 BCE で除去できなかった checked な SIMD メモリ
///    アクセス（`v128.load*` / `v128.store` / `v128.load*_lane` / `v128.store*_lane`）
///    に対して、`rt.mem.byte_len` と `byte_len - (offset + width)` を関数先頭へ
///    ホイストし、`rt.mem.check_v128` / `check_bytes` / `@rt.mem_addr` の跨ぎ呼び出しを
///    単一符号なし比較のインライン境界検査へ置換する。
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
fn rewrite_b2i_expr(expr : @moon_ast.MExpr) -> @moon_ast.MExpr {
  match expr {
    @moon_ast.If(cond, then_e, else_e) =>
      @moon_ast.If(
        unwrap_b2i_cond(rewrite_b2i_expr(cond)),
        rewrite_b2i_expr(then_e),
        rewrite_b2i_expr(else_e),
      )
    @moon_ast.Bin(op, l, r) =>
      @moon_ast.Bin(op, rewrite_b2i_expr(l), rewrite_b2i_expr(r))
    @moon_ast.Un(op, x) => @moon_ast.Un(op, rewrite_b2i_expr(x))
    @moon_ast.Cmp(op, l, r) =>
      @moon_ast.Cmp(op, rewrite_b2i_expr(l), rewrite_b2i_expr(r))
    @moon_ast.Call(callee, args) => {
      let new_args : Array[@moon_ast.MExpr] = []
      for a in args {
        new_args.push(rewrite_b2i_expr(a))
      }
      @moon_ast.Call(callee, new_args)
    }
    @moon_ast.Tuple(xs) => {
      let new_xs : Array[@moon_ast.MExpr] = []
      for x in xs {
        new_xs.push(rewrite_b2i_expr(x))
      }
      @moon_ast.Tuple(new_xs)
    }
    _ => expr
  }
}

///|
priv struct SimdOptCtx {
  inline_bounds : Bool
  unwrap_b2i : Bool
  mem_min_bytes : Int64
  hoisted_limits : Map[Int32, String]
  mut next_id : Int32
}

///|
fn emit_inline_bounds_stmts(
  ctx : SimdOptCtx,
  arg : @moon_ast.MMemArg,
  span : Int32,
  addr : @moon_ast.MExpr,
  out : Array[@moon_ast.MStmt],
) -> (@moon_ast.MExpr, @moon_ast.MMemArg) {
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
    emit_trap_if(
      out,
      @moon_ast.Cmp(
        @moon_ast.I32LtS,
        lim_expr,
        @moon_ast.Lit(@moon_ast.MI32(0)),
      ),
      "wasm trap: out of bounds memory access",
    )
  }
  emit_trap_if(
    out,
    @moon_ast.Cmp(@moon_ast.I32GtU, a_expr, lim_expr),
    "wasm trap: out of bounds memory access",
  )
  let checked_arg : @moon_ast.MMemArg = {
    align: arg.align,
    offset: arg.offset,
    addr_mode: @moon_ast.AddrDirect,
    check_mode: @moon_ast.AccessUnchecked,
  }
  (a_expr, checked_arg)
}

///|
fn rewrite_simd_mem_expr(
  ctx : SimdOptCtx,
  expr : @moon_ast.MExpr,
  out : Array[@moon_ast.MStmt],
) -> @moon_ast.MExpr {
  let e = if ctx.unwrap_b2i { rewrite_b2i_expr(expr) } else { expr }
  if !ctx.inline_bounds {
    return e
  }
  match e {
    @moon_ast.MemLoad(kind, arg, addr) =>
      match simd_load_width(kind) {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => {
              let (new_addr, new_arg) = emit_inline_bounds_stmts(
                ctx, arg, span, addr, out,
              )
              @moon_ast.MemLoad(kind, new_arg, new_addr)
            }
            None => e
          }
        None => e
      }
    @moon_ast.MemStore(kind, arg, addr, val) =>
      match simd_store_width(kind) {
        Some(w) =>
          match simd_checked_span(arg, w) {
            Some(span) => {
              let (new_addr, new_arg) = emit_inline_bounds_stmts(
                ctx, arg, span, addr, out,
              )
              @moon_ast.MemStore(kind, new_arg, new_addr, val)
            }
            None => e
          }
        None => e
      }
    @moon_ast.MemLoadLane(kind, arg, lane, addr, vec) =>
      match simd_checked_span(arg, simd_lane_width(kind)) {
        Some(span) => {
          let (new_addr, new_arg) = emit_inline_bounds_stmts(
            ctx, arg, span, addr, out,
          )
          @moon_ast.MemLoadLane(kind, new_arg, lane, new_addr, vec)
        }
        None => e
      }
    @moon_ast.MemStoreLane(kind, arg, lane, addr, vec) =>
      match simd_checked_span(arg, simd_lane_width(kind)) {
        Some(span) => {
          let (new_addr, new_arg) = emit_inline_bounds_stmts(
            ctx, arg, span, addr, out,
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
fn rewrite_stmts(
  ctx : SimdOptCtx,
  stmts : Array[@moon_ast.MStmt],
) -> Array[@moon_ast.MStmt] {
  let out : Array[@moon_ast.MStmt] = []
  let mem_len_expr : @moon_ast.MExpr = @moon_ast.Field(
    @moon_ast.Field(@moon_ast.Var("rt"), "mem"),
    "byte_len",
  )
  for stmt in stmts {
    match stmt {
      @moon_ast.Let(name, e) => {
        let new_e = rewrite_simd_mem_expr(ctx, e, out)
        out.push(@moon_ast.Let(name, new_e))
      }
      @moon_ast.LetMut(binds) =>
        if ctx.unwrap_b2i {
          let new_binds : Array[@moon_ast.MBind] = []
          for b in binds {
            new_binds.push({
              name: b.name,
              ty: b.ty,
              expr: rewrite_b2i_expr(b.expr),
            })
          }
          out.push(@moon_ast.LetMut(new_binds))
        } else {
          out.push(stmt)
        }
      @moon_ast.Assign(lhs, rhs) => {
        let new_rhs = if ctx.unwrap_b2i { rewrite_b2i_expr(rhs) } else { rhs }
        out.push(@moon_ast.Assign(lhs, new_rhs))
        if ctx.inline_bounds && is_mem_data_reload(stmt) {
          out.push(
            @moon_ast.Assign(@moon_ast.Var("_w2m_mem_len"), mem_len_expr),
          )
        }
      }
      @moon_ast.Expr(e) => {
        let new_e = rewrite_simd_mem_expr(ctx, e, out)
        out.push(@moon_ast.Expr(new_e))
      }
      @moon_ast.If(cond, then_s, else_s) => {
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(cond))
        } else {
          cond
        }
        out.push(
          @moon_ast.If(
            new_cond,
            rewrite_stmts(ctx, then_s),
            rewrite_stmts(ctx, else_s),
          ),
        )
      }
      @moon_ast.While(cond, body) => {
        let new_cond = if ctx.unwrap_b2i {
          unwrap_b2i_cond(rewrite_b2i_expr(cond))
        } else {
          cond
        }
        out.push(@moon_ast.While(new_cond, rewrite_stmts(ctx, body)))
      }
      @moon_ast.LabeledWhile(lbl, body) =>
        out.push(@moon_ast.LabeledWhile(lbl, rewrite_stmts(ctx, body)))
      @moon_ast.LabeledBlock(lbl, body) =>
        out.push(@moon_ast.LabeledBlock(lbl, rewrite_stmts(ctx, body)))
      @moon_ast.TryThrown(body, tv, av, sv, handler) =>
        out.push(
          @moon_ast.TryThrown(
            rewrite_stmts(ctx, body),
            tv,
            av,
            sv,
            rewrite_stmts(ctx, handler),
          ),
        )
      @moon_ast.Return(Some(e)) =>
        if ctx.unwrap_b2i {
          out.push(@moon_ast.Return(Some(rewrite_b2i_expr(e))))
        } else {
          out.push(stmt)
        }
      @moon_ast.Return(None) | @moon_ast.Raise(_) => out.push(stmt)
      @moon_ast.GlobalSet(idx, ty, e) =>
        if ctx.unwrap_b2i {
          out.push(@moon_ast.GlobalSet(idx, ty, rewrite_b2i_expr(e)))
        } else {
          out.push(stmt)
        }
    }
  }
  out
}

///|
/// `lower_func_with_opts` の出力 `MFunc` に対し、SIMD インライン境界検査と
/// `@rt.b2i(b) != 0` の展開を行う。どちらも該当する最適化フラグが OFF のときは
/// 無変更で返す。
fn optimize_simd_mfunc(
  mf : @moon_ast.MFunc,
  opts : LowerMemOpts,
) -> @moon_ast.MFunc {
  let mut mem_data_idx : Int32 = -1
  let mut mem_data_mode : Int32 = 0
  if opts.enable_bce {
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
  let spans : Map[Int32, Bool] = Map([])
  if mem_data_mode > 0 {
    collect_simd_spans(mf.body, spans)
  }
  let inline_bounds = spans.length() > 0
  if !inline_bounds && !opts.enable_expr {
    return mf
  }
  let hoisted_limits : Map[Int32, String] = Map([])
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
  if inline_bounds {
    for i = 0; i < mf.body.length(); i = i + 1 {
      if i == mem_data_idx {
        if mem_data_mode == 1 {
          body_with_hoist.push(mf.body[i])
          body_with_hoist.push(@moon_ast.Let("_w2m_mem_len", mem_len_expr))
          let span_list : Array[Int32] = []
          spans.each(fn(c, _) { span_list.push(c) })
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
    for s in mf.body {
      body_with_hoist.push(s)
    }
  }
  let ctx : SimdOptCtx = {
    inline_bounds,
    unwrap_b2i: opts.enable_expr,
    mem_min_bytes,
    hoisted_limits,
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
