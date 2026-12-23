///|
/// Scalarized SIMD pretty-printer for JS and wasm-gc targets.
///
/// Decomposes V128 SSA variables into 4 unboxed `Int` lanes (`<name>__0` ..
/// `<name>__3`) for hot SIMD operations while packing/unpacking cleanly at
/// function ABI boundaries and for uncommon SIMD instructions, preserving
/// 100% WebAssembly SIMD specification conformance.

///|
priv struct ScalarCtx {
  v128_vars : Map[String, Bool]
  mut next_tmp : Int32
}

///|
fn ScalarCtx::new() -> ScalarCtx {
  { v128_vars: Map([]), next_tmp: 0, }
}

///|
fn ScalarCtx::fresh(self : ScalarCtx) -> String {
  let id = self.next_tmp
  self.next_tmp = id + 1
  "_s_" + id.to_string()
}

///|
fn bin_is_v128(op : MBinOp) -> Bool {
  match op {
    V128Xor
    | V128And
    | V128AndNot
    | V128Or
    | I8x16Swizzle
    | I8x16Add
    | I8x16AddSatS
    | I8x16AddSatU
    | I8x16Sub
    | I8x16SubSatS
    | I8x16SubSatU
    | I8x16MinS
    | I8x16MinU
    | I8x16MaxS
    | I8x16MaxU
    | I8x16AvgrU
    | I16x8Q15MulrSatS
    | I16x8Add
    | I16x8AddSatS
    | I16x8AddSatU
    | I16x8Sub
    | I16x8SubSatS
    | I16x8SubSatU
    | I16x8Mul
    | I16x8MinS
    | I16x8MinU
    | I16x8MaxS
    | I16x8MaxU
    | I16x8AvgrU
    | I32x4Add
    | I32x4Sub
    | I32x4Mul
    | I32x4MinS
    | I32x4MinU
    | I32x4MaxS
    | I32x4MaxU
    | I64x2Add
    | I64x2Sub
    | I64x2Mul => true
    _ => false
  }
}

///|
fn un_is_v128(op : MUnOp) -> Bool {
  match op {
    V128Not
    | I8x16Abs
    | I8x16Neg
    | I8x16Popcnt
    | I16x8Abs
    | I16x8Neg
    | I32x4Abs
    | I32x4Neg
    | I64x2Abs
    | I64x2Neg => true
    _ => false
  }
}

///|
fn mem_load_is_v128(kind : MMemLoadKind) -> Bool {
  match kind {
    V128
    | V128Load8x8S
    | V128Load8x8U
    | V128Load16x4S
    | V128Load16x4U
    | V128Load32x2S
    | V128Load32x2U
    | V128Load8Splat
    | V128Load16Splat
    | V128Load32Splat
    | V128Load64Splat
    | V128Load32Zero
    | V128Load64Zero => true
    _ => false
  }
}

///|
fn is_w2m_simd_helper(name : String) -> Bool {
  name == "_w2m_quiet_f32x4" ||
  name == "_w2m_quiet_f64x2" ||
  name == "_w2m_neg_f32x4" ||
  name == "_w2m_neg_f64x2" ||
  name == "_w2m_pmin_f32x4" ||
  name == "_w2m_pmax_f32x4" ||
  name == "_w2m_pmin_f64x2" ||
  name == "_w2m_pmax_f64x2"
}

///|
fn expr_uses_simd(e : MExpr) -> Bool {
  match e {
    Lit(V128Bits(_, _)) => true
    Lit(_) | Var(_) | Continue(_) | EhTagRef(_) | EhTagMatchIndex(_) => false
    EhUnpackPayload(_, _, _) => false
    Bin(op, a, b) => bin_is_v128(op) || expr_uses_simd(a) || expr_uses_simd(b)
    Un(op, a) => un_is_v128(op) || expr_uses_simd(a)
    Cmp(_, a, b) => expr_uses_simd(a) || expr_uses_simd(b)
    Abort(a) | Field(a, _) => expr_uses_simd(a)
    Index(a, b) => expr_uses_simd(a) || expr_uses_simd(b)
    If(c, t, f) => expr_uses_simd(c) || expr_uses_simd(t) || expr_uses_simd(f)
    Break(_, Some(v)) => expr_uses_simd(v)
    Break(_, None) => false
    Call(callee, args) => {
      match callee {
        Var(name) => if is_w2m_simd_helper(name) { return true }
        _ => if expr_uses_simd(callee) { return true }
      }
      for a in args {
        if expr_uses_simd(a) {
          return true
        }
      }
      false
    }
    MethodCall(recv, _, args) => {
      if expr_uses_simd(recv) {
        return true
      }
      for a in args {
        if expr_uses_simd(a) {
          return true
        }
      }
      false
    }
    Tuple(items) => {
      for it in items {
        if expr_uses_simd(it) {
          return true
        }
      }
      false
    }
    SimdExtract(_, _, _)
    | SimdReplace(_, _, _, _)
    | SimdSplat(_, _)
    | SimdBitmask(_, _)
    | SimdAllTrue(_, _)
    | SimdAnyTrue(_)
    | SimdBitselect(_, _, _)
    | SimdShuffle(_, _, _)
    | SimdI8x16Shift(_, _, _)
    | SimdI16x8Shift(_, _, _)
    | SimdI32x4Shift(_, _, _)
    | SimdI64x2Shift(_, _, _)
    | SimdCmp(_, _, _)
    | SimdNarrow(_, _, _)
    | SimdExtend(_, _)
    | SimdExtMul(_, _, _)
    | SimdExtAddPairwise(_, _)
    | SimdDot(_, _)
    | SimdFloatSplat(_, _)
    | SimdFloatExtractLane(_, _, _)
    | SimdFloatReplaceLane(_, _, _, _)
    | SimdFloatUn(_, _)
    | SimdFloatBin(_, _, _)
    | SimdFloatCmp(_, _, _)
    | SimdFloatConvert(_, _)
    | MemLoadLane(_, _, _, _, _)
    | MemStoreLane(_, _, _, _, _) => true
    MemLoad(kind, _, a) => mem_load_is_v128(kind) || expr_uses_simd(a)
    MemStore(kind, _, a, v) =>
      match kind {
        V128 => true
        _ => expr_uses_simd(a) || expr_uses_simd(v)
      }
    GlobalGet(_, ty) =>
      match ty {
        V128 => true
        _ => false
      }
    EhThrown(t, payloads, s) => {
      if expr_uses_simd(t) || expr_uses_simd(s) {
        return true
      }
      for p in payloads {
        if expr_uses_simd(p.1) {
          return true
        }
      }
      false
    }
    EhThrownForward(_, _, s) => expr_uses_simd(s)
  }
}

///|
fn stmts_use_simd(stmts : Array[MStmt]) -> Bool {
  for st in stmts {
    match st {
      Let(_, e) | Expr(e) | Raise(e) => if expr_uses_simd(e) { return true }
      Return(Some(e)) => if expr_uses_simd(e) { return true }
      Return(None) => ()
      LetMut(binds) =>
        for b in binds {
          match b.ty {
            V128 => return true
            _ => if expr_uses_simd(b.expr) { return true }
          }
        }
      Assign(l, r) => if expr_uses_simd(l) || expr_uses_simd(r) { return true }
      If(c, t, f) =>
        if expr_uses_simd(c) || stmts_use_simd(t) || stmts_use_simd(f) {
          return true
        }
      IfOnly(c, t) => if expr_uses_simd(c) || stmts_use_simd(t) { return true }
      Match(s, arms, def_s) => {
        if expr_uses_simd(s) || stmts_use_simd(def_s) {
          return true
        }
        for arm in arms {
          if stmts_use_simd(arm.1) {
            return true
          }
        }
      }
      While(c, b) => if expr_uses_simd(c) || stmts_use_simd(b) { return true }
      LabeledWhile(_, b) | LabeledBlock(_, b) =>
        if stmts_use_simd(b) {
          return true
        }
      GlobalSet(_, ty, v) =>
        match ty {
          V128 => return true
          _ => if expr_uses_simd(v) { return true }
        }
      TryThrown(t, _, _, _, h) =>
        if stmts_use_simd(t) || stmts_use_simd(h) {
          return true
        }
    }
  }
  false
}

///|
pub fn func_uses_simd(f : MFunc) -> Bool {
  stmts_use_simd(f.body)
}

///|
fn expr_is_v128(e : MExpr, v128_vars : Map[String, Bool]) -> Bool {
  match e {
    Var(name) => v128_vars.contains(name)
    Lit(V128Bits(_, _)) => true
    Bin(op, _, _) => bin_is_v128(op)
    Un(op, _) => un_is_v128(op)
    SimdReplace(_, _, _, _)
    | SimdSplat(_, _)
    | SimdBitselect(_, _, _)
    | SimdShuffle(_, _, _)
    | SimdI8x16Shift(_, _, _)
    | SimdI16x8Shift(_, _, _)
    | SimdI32x4Shift(_, _, _)
    | SimdI64x2Shift(_, _, _)
    | SimdCmp(_, _, _)
    | SimdNarrow(_, _, _)
    | SimdExtend(_, _)
    | SimdExtMul(_, _, _)
    | SimdExtAddPairwise(_, _)
    | SimdDot(_, _)
    | SimdFloatSplat(_, _)
    | SimdFloatReplaceLane(_, _, _, _)
    | SimdFloatUn(_, _)
    | SimdFloatBin(_, _, _)
    | SimdFloatCmp(_, _, _)
    | SimdFloatConvert(_, _)
    | MemLoadLane(_, _, _, _, _) => true
    MemLoad(kind, _, _) => mem_load_is_v128(kind)
    GlobalGet(_, ty) =>
      match ty {
        V128 => true
        _ => false
      }
    If(_, t, _) => expr_is_v128(t, v128_vars)
    Call(Var(name), _) => is_w2m_simd_helper(name)
    _ => false
  }
}

///|
fn pack_v128_var(name : String) -> String {
  "@simd.i32x4_const(" +
  name +
  "__0.reinterpret_as_uint(), " +
  name +
  "__1.reinterpret_as_uint(), " +
  name +
  "__2.reinterpret_as_uint(), " +
  name +
  "__3.reinterpret_as_uint())"
}

///|
fn var_lane(name : String, lane : Int32) -> String {
  name + "__" + lane.to_string()
}

///|
fn scalar_expr_str(
  ctx : ScalarCtx,
  e : MExpr,
  parent_prec : Int32,
  is_right : Bool,
) -> String {
  match e {
    Var(name) =>
      if ctx.v128_vars.contains(name) {
        pack_v128_var(name)
      } else {
        name
      }
    SimdExtract(kind, Var(name), lane) =>
      if ctx.v128_vars.contains(name) {
        match kind {
          I32x4 => var_lane(name, lane)
          I64x2 =>
            "@rt.simd_pack_i64(" +
            var_lane(name, lane * 2) +
            ", " +
            var_lane(name, lane * 2 + 1) +
            ")"
          I8x16U => {
            let w = var_lane(name, lane / 4)
            let sh = lane % 4 * 8
            if sh == 0 {
              "(" + w + " & 255)"
            } else {
              "((" + w + " >> " + sh.to_string() + ") & 255)"
            }
          }
          I8x16S => {
            let w = var_lane(name, lane / 4)
            let sh = lane % 4 * 8
            if sh == 0 {
              "@rt.i32_extend8_s(" + w + ")"
            } else {
              "@rt.i32_extend8_s(" + w + " >> " + sh.to_string() + ")"
            }
          }
          I16x8U => {
            let w = var_lane(name, lane / 2)
            let sh = lane % 2 * 16
            if sh == 0 {
              "(" + w + " & 65535)"
            } else {
              "((" + w + " >> " + sh.to_string() + ") & 65535)"
            }
          }
          I16x8S => {
            let w = var_lane(name, lane / 2)
            let sh = lane % 2 * 16
            if sh == 0 {
              "@rt.i32_extend16_s(" + w + ")"
            } else {
              "@rt.i32_extend16_s(" + w + " >> " + sh.to_string() + ")"
            }
          }
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdFloatExtractLane(shape, Var(name), lane) =>
      if ctx.v128_vars.contains(name) {
        match shape {
          F32x4 => "Float::reinterpret_from_int(" + var_lane(name, lane) + ")"
          F64x2 =>
            "@rt.simd_pack_i64(" +
            var_lane(name, lane * 2) +
            ", " +
            var_lane(name, lane * 2 + 1) +
            ").reinterpret_as_double()"
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdAnyTrue(Var(name)) =>
      if ctx.v128_vars.contains(name) {
        let body = "(" +
          var_lane(name, 0) +
          " | " +
          var_lane(name, 1) +
          " | " +
          var_lane(name, 2) +
          " | " +
          var_lane(name, 3) +
          ") != 0"
        if parent_prec > 0 {
          "(" + body + ")"
        } else {
          body
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdAllTrue(kind, Var(name)) =>
      if ctx.v128_vars.contains(name) {
        match kind {
          I32x4 => {
            let body = var_lane(name, 0) +
              " != 0 && " +
              var_lane(name, 1) +
              " != 0 && " +
              var_lane(name, 2) +
              " != 0 && " +
              var_lane(name, 3) +
              " != 0"
            if parent_prec > 0 {
              "(" + body + ")"
            } else {
              body
            }
          }
          I64x2 => {
            let body = "(" +
              var_lane(name, 0) +
              " | " +
              var_lane(name, 1) +
              ") != 0 && (" +
              var_lane(name, 2) +
              " | " +
              var_lane(name, 3) +
              ") != 0"
            if parent_prec > 0 {
              "(" + body + ")"
            } else {
              body
            }
          }
          _ =>
            "@simd." +
            lane_kind_str(kind) +
            "_all_true(" +
            pack_v128_var(name) +
            ")"
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdBitmask(kind, Var(name)) =>
      if ctx.v128_vars.contains(name) {
        match kind {
          I8x16 =>
            "@rt.simd_i8x16_bitmask(" +
            var_lane(name, 0) +
            ", " +
            var_lane(name, 1) +
            ", " +
            var_lane(name, 2) +
            ", " +
            var_lane(name, 3) +
            ")"
          I32x4 =>
            "@rt.simd_i32x4_bitmask(" +
            var_lane(name, 0) +
            ", " +
            var_lane(name, 1) +
            ", " +
            var_lane(name, 2) +
            ", " +
            var_lane(name, 3) +
            ")"
          _ =>
            "@simd." +
            lane_kind_str(kind) +
            "_bitmask(" +
            pack_v128_var(name) +
            ")"
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    Call(callee, args) => {
      let sb = StringBuilder()
      match callee {
        Var(_) =>
          sb.write_string(scalar_expr_str(ctx, callee, PREC_ATOM, false))
        _ => {
          sb.write_char('(')
          sb.write_string(scalar_expr_str(ctx, callee, 0, false))
          sb.write_char(')')
        }
      }
      sb.write_char('(')
      for i, arg in args {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(scalar_expr_str(ctx, arg, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    If(cond, then_e, else_e) => {
      let body = "if " +
        scalar_expr_str(ctx, cond, 0, false) +
        " { " +
        scalar_expr_str(ctx, then_e, 0, false) +
        " } else { " +
        scalar_expr_str(ctx, else_e, 0, false) +
        " }"
      if parent_prec > 0 {
        "(" + body + ")"
      } else {
        body
      }
    }
    Tuple(items) => {
      let sb = StringBuilder()
      sb.write_char('(')
      for i, it in items {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(scalar_expr_str(ctx, it, 0, false))
      }
      sb.write_char(')')
      sb.to_string()
    }
    Break(lbl, Some(v)) =>
      "break " + label_str(lbl) + " " + scalar_expr_str(ctx, v, 0, false)
    _ => scalar_expr_rewrite_fallback(ctx, e, parent_prec, is_right)
  }
}

///|
/// Rewrites any nested `Var(n)` in `ctx.v128_vars` into a packed `@simd.i32x4_const`
/// call before falling back to the standard `expr_str`.
fn rewrite_v128_vars_to_pack(ctx : ScalarCtx, e : MExpr) -> MExpr {
  match e {
    Var(name) =>
      if ctx.v128_vars.contains(name) {
        Var(pack_v128_var(name))
      } else {
        e
      }
    Lit(_) | Continue(_) | EhTagRef(_) | EhTagMatchIndex(_) => e
    EhUnpackPayload(_, _, _) => e
    Bin(op, a, b) =>
      Bin(
        op,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    Un(op, a) => Un(op, rewrite_v128_vars_to_pack(ctx, a))
    Cmp(op, a, b) =>
      Cmp(
        op,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    Abort(a) => Abort(rewrite_v128_vars_to_pack(ctx, a))
    Call(c, args) => {
      let out : Array[MExpr] = []
      for a in args {
        out.push(rewrite_v128_vars_to_pack(ctx, a))
      }
      Call(rewrite_v128_vars_to_pack(ctx, c), out)
    }
    MethodCall(r, m, args) => {
      let out : Array[MExpr] = []
      for a in args {
        out.push(rewrite_v128_vars_to_pack(ctx, a))
      }
      MethodCall(rewrite_v128_vars_to_pack(ctx, r), m, out)
    }
    If(c, t, f) =>
      If(
        rewrite_v128_vars_to_pack(ctx, c),
        rewrite_v128_vars_to_pack(ctx, t),
        rewrite_v128_vars_to_pack(ctx, f),
      )
    Tuple(items) => {
      let out : Array[MExpr] = []
      for it in items {
        out.push(rewrite_v128_vars_to_pack(ctx, it))
      }
      Tuple(out)
    }
    Field(b, n) => Field(rewrite_v128_vars_to_pack(ctx, b), n)
    Index(b, i) =>
      Index(
        rewrite_v128_vars_to_pack(ctx, b),
        rewrite_v128_vars_to_pack(ctx, i),
      )
    Break(lbl, Some(v)) => Break(lbl, Some(rewrite_v128_vars_to_pack(ctx, v)))
    Break(_, None) => e
    SimdExtract(k, v, l) => SimdExtract(k, rewrite_v128_vars_to_pack(ctx, v), l)
    SimdReplace(k, v, r, l) =>
      SimdReplace(
        k,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, r),
        l,
      )
    SimdSplat(k, v) => SimdSplat(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdBitmask(k, v) => SimdBitmask(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdAllTrue(k, v) => SimdAllTrue(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdAnyTrue(v) => SimdAnyTrue(rewrite_v128_vars_to_pack(ctx, v))
    SimdBitselect(a, b, m) =>
      SimdBitselect(
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
        rewrite_v128_vars_to_pack(ctx, m),
      )
    SimdShuffle(lanes, a, b) =>
      SimdShuffle(
        lanes,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdI8x16Shift(k, v, s) =>
      SimdI8x16Shift(
        k,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, s),
      )
    SimdI16x8Shift(k, v, s) =>
      SimdI16x8Shift(
        k,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, s),
      )
    SimdI32x4Shift(k, v, s) =>
      SimdI32x4Shift(
        k,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, s),
      )
    SimdI64x2Shift(k, v, s) =>
      SimdI64x2Shift(
        k,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, s),
      )
    SimdCmp(k, a, b) =>
      SimdCmp(
        k,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdNarrow(k, a, b) =>
      SimdNarrow(
        k,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdExtend(k, v) => SimdExtend(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdExtMul(k, a, b) =>
      SimdExtMul(
        k,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdExtAddPairwise(k, v) =>
      SimdExtAddPairwise(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdDot(a, b) =>
      SimdDot(
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdFloatSplat(s, v) => SimdFloatSplat(s, rewrite_v128_vars_to_pack(ctx, v))
    SimdFloatExtractLane(s, v, l) =>
      SimdFloatExtractLane(s, rewrite_v128_vars_to_pack(ctx, v), l)
    SimdFloatReplaceLane(s, v, r, l) =>
      SimdFloatReplaceLane(
        s,
        rewrite_v128_vars_to_pack(ctx, v),
        rewrite_v128_vars_to_pack(ctx, r),
        l,
      )
    SimdFloatUn(k, v) => SimdFloatUn(k, rewrite_v128_vars_to_pack(ctx, v))
    SimdFloatBin(k, a, b) =>
      SimdFloatBin(
        k,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdFloatCmp(k, a, b) =>
      SimdFloatCmp(
        k,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, b),
      )
    SimdFloatConvert(k, v) =>
      SimdFloatConvert(k, rewrite_v128_vars_to_pack(ctx, v))
    MemLoad(k, ma, a) => MemLoad(k, ma, rewrite_v128_vars_to_pack(ctx, a))
    MemStore(k, ma, a, v) =>
      MemStore(
        k,
        ma,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, v),
      )
    MemLoadLane(k, ma, l, a, v) =>
      MemLoadLane(
        k,
        ma,
        l,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, v),
      )
    MemStoreLane(k, ma, l, a, v) =>
      MemStoreLane(
        k,
        ma,
        l,
        rewrite_v128_vars_to_pack(ctx, a),
        rewrite_v128_vars_to_pack(ctx, v),
      )
    GlobalGet(_, _) => e
    EhThrown(t, payloads, s) => {
      let out : Array[(MType, MExpr)] = []
      for p in payloads {
        out.push((p.0, rewrite_v128_vars_to_pack(ctx, p.1)))
      }
      EhThrown(
        rewrite_v128_vars_to_pack(ctx, t),
        out,
        rewrite_v128_vars_to_pack(ctx, s),
      )
    }
    EhThrownForward(t, a, s) =>
      EhThrownForward(t, a, rewrite_v128_vars_to_pack(ctx, s))
  }
}

///|
fn scalar_expr_rewrite_fallback(
  ctx : ScalarCtx,
  e : MExpr,
  parent_prec : Int32,
  is_right : Bool,
) -> String {
  expr_str(rewrite_v128_vars_to_pack(ctx, e), parent_prec, is_right)
}

///|
fn scalar_mem_eff(ctx : ScalarCtx, memarg : MMemArg, addr : MExpr) -> String {
  let a = rewrite_v128_vars_to_pack(ctx, addr)
  mem_effective_addr_str(memarg, a)
}

///|
fn eval_v128_lanes(
  sb : StringBuilder,
  ctx : ScalarCtx,
  e : MExpr,
  pad : String,
) -> (String, String, String, String) {
  match e {
    Var(name) =>
      if ctx.v128_vars.contains(name) {
        (
          var_lane(name, 0),
          var_lane(name, 1),
          var_lane(name, 2),
          var_lane(name, 3),
        )
      } else {
        let t0 = ctx.fresh()
        let t1 = ctx.fresh()
        let t2 = ctx.fresh()
        let t3 = ctx.fresh()
        sb.write_string(
          pad +
          "let " +
          t0 +
          " = @simd.i32x4_extract_lane(" +
          name +
          ", 0).reinterpret_as_int()\n",
        )
        sb.write_string(
          pad +
          "let " +
          t1 +
          " = @simd.i32x4_extract_lane(" +
          name +
          ", 1).reinterpret_as_int()\n",
        )
        sb.write_string(
          pad +
          "let " +
          t2 +
          " = @simd.i32x4_extract_lane(" +
          name +
          ", 2).reinterpret_as_int()\n",
        )
        sb.write_string(
          pad +
          "let " +
          t3 +
          " = @simd.i32x4_extract_lane(" +
          name +
          ", 3).reinterpret_as_int()\n",
        )
        (t0, t1, t2, t3)
      }
    Lit(V128Bits(lo, hi)) =>
      (
        lo.to_int().to_string(),
        (lo >> 32).to_int().to_string(),
        hi.to_int().to_string(),
        (hi >> 32).to_int().to_string(),
      )
    MemLoad(V128, memarg, addr) => {
      let a = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_v128(" + eff + ")"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      (
        "rt.mem.load_i32_unchecked(" + a + ")",
        "rt.mem.load_i32_unchecked(" + a + " + 4)",
        "rt.mem.load_i32_unchecked(" + a + " + 8)",
        "rt.mem.load_i32_unchecked(" + a + " + 12)",
      )
    }
    MemLoad(V128Load8Splat, memarg, addr) => {
      let a = ctx.fresh()
      let v = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 1)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      sb.write_string(
        pad +
        "let " +
        v +
        " = @rt.simd_splat_i8(rt.mem.load_i8_u_unchecked(" +
        a +
        "))\n",
      )
      (v, v, v, v)
    }
    MemLoad(V128Load16Splat, memarg, addr) => {
      let a = ctx.fresh()
      let v = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 2)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      sb.write_string(
        pad +
        "let " +
        v +
        " = @rt.simd_splat_i16(rt.mem.load_i16_u_unchecked(" +
        a +
        "))\n",
      )
      (v, v, v, v)
    }
    MemLoad(V128Load32Splat, memarg, addr) => {
      let a = ctx.fresh()
      let v = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 4)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      sb.write_string(
        pad + "let " + v + " = rt.mem.load_i32_unchecked(" + a + ")\n",
      )
      (v, v, v, v)
    }
    MemLoad(V128Load64Splat, memarg, addr) => {
      let a = ctx.fresh()
      let lo = ctx.fresh()
      let hi = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 8)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      sb.write_string(
        pad + "let " + lo + " = rt.mem.load_i32_unchecked(" + a + ")\n",
      )
      sb.write_string(
        pad + "let " + hi + " = rt.mem.load_i32_unchecked(" + a + " + 4)\n",
      )
      (lo, hi, lo, hi)
    }
    MemLoad(V128Load32Zero, memarg, addr) => {
      let a = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 4)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      ("rt.mem.load_i32_unchecked(" + a + ")", "0", "0", "0")
    }
    MemLoad(V128Load64Zero, memarg, addr) => {
      let a = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_bytes(" + eff + ", 8)"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      (
        "rt.mem.load_i32_unchecked(" + a + ")",
        "rt.mem.load_i32_unchecked(" + a + " + 4)",
        "0",
        "0",
      )
    }
    SimdSplat(kind, val) => {
      let s = scalar_expr_str(ctx, val, 0, false)
      match kind {
        I8x16 => {
          let t = ctx.fresh()
          sb.write_string(
            pad + "let " + t + " = @rt.simd_splat_i8(" + s + ")\n",
          )
          (t, t, t, t)
        }
        I16x8 => {
          let t = ctx.fresh()
          sb.write_string(
            pad + "let " + t + " = @rt.simd_splat_i16(" + s + ")\n",
          )
          (t, t, t, t)
        }
        I32x4 => {
          let t = ctx.fresh()
          sb.write_string(pad + "let " + t + " = " + s + "\n")
          (t, t, t, t)
        }
        I64x2 => {
          let t = ctx.fresh()
          let lo = ctx.fresh()
          let hi = ctx.fresh()
          sb.write_string(pad + "let " + t + " = " + s + "\n")
          sb.write_string(pad + "let " + lo + " = " + t + ".to_int()\n")
          sb.write_string(pad + "let " + hi + " = (" + t + " >> 32).to_int()\n")
          (lo, hi, lo, hi)
        }
      }
    }
    SimdFloatSplat(shape, val) => {
      let s = scalar_expr_str(ctx, val, 0, false)
      match shape {
        F32x4 => {
          let t = ctx.fresh()
          sb.write_string(
            pad + "let " + t + " = (" + s + ").reinterpret_as_int()\n",
          )
          (t, t, t, t)
        }
        F64x2 => {
          let t = ctx.fresh()
          let lo = ctx.fresh()
          let hi = ctx.fresh()
          sb.write_string(
            pad + "let " + t + " = (" + s + ").reinterpret_as_int64()\n",
          )
          sb.write_string(pad + "let " + lo + " = " + t + ".to_int()\n")
          sb.write_string(pad + "let " + hi + " = (" + t + " >> 32).to_int()\n")
          (lo, hi, lo, hi)
        }
      }
    }
    SimdReplace(I32x4, vec, repl, lane) => {
      let (v0, v1, v2, v3) = eval_v128_lanes(sb, ctx, vec, pad)
      let r = ctx.fresh()
      sb.write_string(
        pad + "let " + r + " = " + scalar_expr_str(ctx, repl, 0, false) + "\n",
      )
      match lane {
        0 => (r, v1, v2, v3)
        1 => (v0, r, v2, v3)
        2 => (v0, v1, r, v3)
        _ => (v0, v1, v2, r)
      }
    }
    SimdReplace(I64x2, vec, repl, lane) => {
      let (v0, v1, v2, v3) = eval_v128_lanes(sb, ctx, vec, pad)
      let t = ctx.fresh()
      let lo = ctx.fresh()
      let hi = ctx.fresh()
      sb.write_string(
        pad + "let " + t + " = " + scalar_expr_str(ctx, repl, 0, false) + "\n",
      )
      sb.write_string(pad + "let " + lo + " = " + t + ".to_int()\n")
      sb.write_string(pad + "let " + hi + " = (" + t + " >> 32).to_int()\n")
      if lane == 0 {
        (lo, hi, v2, v3)
      } else {
        (v0, v1, lo, hi)
      }
    }
    SimdFloatReplaceLane(F32x4, vec, repl, lane) => {
      let (v0, v1, v2, v3) = eval_v128_lanes(sb, ctx, vec, pad)
      let r = ctx.fresh()
      sb.write_string(
        pad +
        "let " +
        r +
        " = (" +
        scalar_expr_str(ctx, repl, 0, false) +
        ").reinterpret_as_int()\n",
      )
      match lane {
        0 => (r, v1, v2, v3)
        1 => (v0, r, v2, v3)
        2 => (v0, v1, r, v3)
        _ => (v0, v1, v2, r)
      }
    }
    SimdFloatReplaceLane(F64x2, vec, repl, lane) => {
      let (v0, v1, v2, v3) = eval_v128_lanes(sb, ctx, vec, pad)
      let t = ctx.fresh()
      let lo = ctx.fresh()
      let hi = ctx.fresh()
      sb.write_string(
        pad +
        "let " +
        t +
        " = (" +
        scalar_expr_str(ctx, repl, 0, false) +
        ").reinterpret_as_int64()\n",
      )
      sb.write_string(pad + "let " + lo + " = " + t + ".to_int()\n")
      sb.write_string(pad + "let " + hi + " = (" + t + " >> 32).to_int()\n")
      if lane == 0 {
        (lo, hi, v2, v3)
      } else {
        (v0, v1, lo, hi)
      }
    }
    Bin(V128And, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " & " + b0, a1 + " & " + b1, a2 + " & " + b2, a3 + " & " + b3)
    }
    Bin(V128Or, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " | " + b0, a1 + " | " + b1, a2 + " | " + b2, a3 + " | " + b3)
    }
    Bin(V128Xor, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " ^ " + b0, a1 + " ^ " + b1, a2 + " ^ " + b2, a3 + " ^ " + b3)
    }
    Bin(V128AndNot, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        a0 + " & (" + b0 + " ^ -1)",
        a1 + " & (" + b1 + " ^ -1)",
        a2 + " & (" + b2 + " ^ -1)",
        a3 + " & (" + b3 + " ^ -1)",
      )
    }
    Un(V128Not, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (a0 + " ^ -1", a1 + " ^ -1", a2 + " ^ -1", a3 + " ^ -1")
    }
    SimdBitselect(a, b, m) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let (m0, m1, m2, m3) = eval_v128_lanes(sb, ctx, m, pad)
      (
        "(" + a0 + " & " + m0 + ") | (" + b0 + " & (" + m0 + " ^ -1))",
        "(" + a1 + " & " + m1 + ") | (" + b1 + " & (" + m1 + " ^ -1))",
        "(" + a2 + " & " + m2 + ") | (" + b2 + " & (" + m2 + " ^ -1))",
        "(" + a3 + " & " + m3 + ") | (" + b3 + " & (" + m3 + " ^ -1))",
      )
    }
    Bin(I32x4Add, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " + " + b0, a1 + " + " + b1, a2 + " + " + b2, a3 + " + " + b3)
    }
    Bin(I32x4Sub, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " - " + b0, a1 + " - " + b1, a2 + " - " + b2, a3 + " - " + b3)
    }
    Bin(I32x4Mul, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (a0 + " * " + b0, a1 + " * " + b1, a2 + " * " + b2, a3 + " * " + b3)
    }
    Bin(I32x4MinS, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i32_min_s(" + a0 + ", " + b0 + ")",
        "@rt.simd_i32_min_s(" + a1 + ", " + b1 + ")",
        "@rt.simd_i32_min_s(" + a2 + ", " + b2 + ")",
        "@rt.simd_i32_min_s(" + a3 + ", " + b3 + ")",
      )
    }
    Bin(I32x4MinU, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i32_min_u(" + a0 + ", " + b0 + ")",
        "@rt.simd_i32_min_u(" + a1 + ", " + b1 + ")",
        "@rt.simd_i32_min_u(" + a2 + ", " + b2 + ")",
        "@rt.simd_i32_min_u(" + a3 + ", " + b3 + ")",
      )
    }
    Bin(I32x4MaxS, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i32_max_s(" + a0 + ", " + b0 + ")",
        "@rt.simd_i32_max_s(" + a1 + ", " + b1 + ")",
        "@rt.simd_i32_max_s(" + a2 + ", " + b2 + ")",
        "@rt.simd_i32_max_s(" + a3 + ", " + b3 + ")",
      )
    }
    Bin(I32x4MaxU, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i32_max_u(" + a0 + ", " + b0 + ")",
        "@rt.simd_i32_max_u(" + a1 + ", " + b1 + ")",
        "@rt.simd_i32_max_u(" + a2 + ", " + b2 + ")",
        "@rt.simd_i32_max_u(" + a3 + ", " + b3 + ")",
      )
    }
    Un(I32x4Abs, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (
        "@rt.simd_i32_abs(" + a0 + ")",
        "@rt.simd_i32_abs(" + a1 + ")",
        "@rt.simd_i32_abs(" + a2 + ")",
        "@rt.simd_i32_abs(" + a3 + ")",
      )
    }
    Un(I32x4Neg, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      ("0 - " + a0, "0 - " + a1, "0 - " + a2, "0 - " + a3)
    }
    SimdI32x4Shift(kind, a, s) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let sh = ctx.fresh()
      sb.write_string(
        pad +
        "let " +
        sh +
        " = (" +
        scalar_expr_str(ctx, s, 0, false) +
        ") & 31\n",
      )
      match kind {
        Shl =>
          (
            a0 + " << " + sh,
            a1 + " << " + sh,
            a2 + " << " + sh,
            a3 + " << " + sh,
          )
        ShrS =>
          (
            a0 + " >> " + sh,
            a1 + " >> " + sh,
            a2 + " >> " + sh,
            a3 + " >> " + sh,
          )
        ShrU =>
          (
            "@rt.simd_shr_u32(" + a0 + ", " + sh + ")",
            "@rt.simd_shr_u32(" + a1 + ", " + sh + ")",
            "@rt.simd_shr_u32(" + a2 + ", " + sh + ")",
            "@rt.simd_shr_u32(" + a3 + ", " + sh + ")",
          )
      }
    }
    Bin(I64x2Add, a, b) | Bin(I64x2Sub, a, b) | Bin(I64x2Mul, a, b) => {
      let op_s = match e {
        Bin(I64x2Add, _, _) => " + "
        Bin(I64x2Sub, _, _) => " - "
        _ => " * "
      }
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let r0 = ctx.fresh()
      let r1 = ctx.fresh()
      sb.write_string(
        pad +
        "let " +
        r0 +
        " = @rt.simd_pack_i64(" +
        a0 +
        ", " +
        a1 +
        ")" +
        op_s +
        "@rt.simd_pack_i64(" +
        b0 +
        ", " +
        b1 +
        ")\n",
      )
      sb.write_string(
        pad +
        "let " +
        r1 +
        " = @rt.simd_pack_i64(" +
        a2 +
        ", " +
        a3 +
        ")" +
        op_s +
        "@rt.simd_pack_i64(" +
        b2 +
        ", " +
        b3 +
        ")\n",
      )
      (
        r0 + ".to_int()",
        "(" + r0 + " >> 32).to_int()",
        r1 + ".to_int()",
        "(" + r1 + " >> 32).to_int()",
      )
    }
    SimdCmp(I8x16Eq, a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i8x4_eq(" + a0 + ", " + b0 + ")",
        "@rt.simd_i8x4_eq(" + a1 + ", " + b1 + ")",
        "@rt.simd_i8x4_eq(" + a2 + ", " + b2 + ")",
        "@rt.simd_i8x4_eq(" + a3 + ", " + b3 + ")",
      )
    }
    SimdCmp(
      I32x4Eq
      | I32x4Ne
      | I32x4LtS
      | I32x4LtU
      | I32x4GtS
      | I32x4GtU
      | I32x4LeS
      | I32x4LeU
      | I32x4GeS
      | I32x4GeU as kind,
      a,
      b,
    ) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let (sym, is_u) = match kind {
        I32x4Eq => ("==", false)
        I32x4Ne => ("!=", false)
        I32x4LtS => ("<", false)
        I32x4LtU => ("<", true)
        I32x4GtS => (">", false)
        I32x4GtU => (">", true)
        I32x4LeS => ("<=", false)
        I32x4LeU => ("<=", true)
        I32x4GeS => (">=", false)
        _ => (">=", true)
      }
      let mk = fn(x : String, y : String) -> String {
        if is_u {
          "if (" +
          x +
          ").reinterpret_as_uint() " +
          sym +
          " (" +
          y +
          ").reinterpret_as_uint() { -1 } else { 0 }"
        } else {
          "if " + x + " " + sym + " " + y + " { -1 } else { 0 }"
        }
      }
      (mk(a0, b0), mk(a1, b1), mk(a2, b2), mk(a3, b3))
    }
    SimdFloatUn(F32x4Abs, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (
        a0 + " & 0x7fffffff",
        a1 + " & 0x7fffffff",
        a2 + " & 0x7fffffff",
        a3 + " & 0x7fffffff",
      )
    }
    SimdFloatUn(F32x4Neg, a) | Call(Var("_w2m_neg_f32x4"), [a]) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (
        a0 + " ^ -2147483648",
        a1 + " ^ -2147483648",
        a2 + " ^ -2147483648",
        a3 + " ^ -2147483648",
      )
    }
    SimdFloatUn(F64x2Abs, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (a0, a1 + " & 0x7fffffff", a2, a3 + " & 0x7fffffff")
    }
    SimdFloatUn(F64x2Neg, a) | Call(Var("_w2m_neg_f64x2"), [a]) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      (a0, a1 + " ^ -2147483648", a2, a3 + " ^ -2147483648")
    }
    SimdFloatUn(F32x4Sqrt, a) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let mk = fn(x : String) -> String {
        "Float::reinterpret_from_int(" + x + ").sqrt().reinterpret_as_int()"
      }
      (mk(a0), mk(a1), mk(a2), mk(a3))
    }
    SimdFloatBin(F32x4Add | F32x4Sub | F32x4Mul | F32x4Div as kind, a, b) => {
      let op_s = match kind {
        F32x4Add => " + "
        F32x4Sub => " - "
        F32x4Mul => " * "
        _ => " / "
      }
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let mk = fn(x : String, y : String) -> String {
        "(Float::reinterpret_from_int(" +
        x +
        ")" +
        op_s +
        "Float::reinterpret_from_int(" +
        y +
        ")).reinterpret_as_int()"
      }
      (mk(a0, b0), mk(a1, b1), mk(a2, b2), mk(a3, b3))
    }
    SimdFloatBin(F64x2Add | F64x2Sub | F64x2Mul | F64x2Div as kind, a, b) => {
      let op_s = match kind {
        F64x2Add => " + "
        F64x2Sub => " - "
        F64x2Mul => " * "
        _ => " / "
      }
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let r0 = ctx.fresh()
      let r1 = ctx.fresh()
      sb.write_string(
        pad +
        "let " +
        r0 +
        " = (@rt.simd_pack_i64(" +
        a0 +
        ", " +
        a1 +
        ").reinterpret_as_double()" +
        op_s +
        "@rt.simd_pack_i64(" +
        b0 +
        ", " +
        b1 +
        ").reinterpret_as_double()).reinterpret_as_int64()\n",
      )
      sb.write_string(
        pad +
        "let " +
        r1 +
        " = (@rt.simd_pack_i64(" +
        a2 +
        ", " +
        a3 +
        ").reinterpret_as_double()" +
        op_s +
        "@rt.simd_pack_i64(" +
        b2 +
        ", " +
        b3 +
        ").reinterpret_as_double()).reinterpret_as_int64()\n",
      )
      (
        r0 + ".to_int()",
        "(" + r0 + " >> 32).to_int()",
        r1 + ".to_int()",
        "(" + r1 + " >> 32).to_int()",
      )
    }
    _ => {
      let tv = ctx.fresh()
      sb.write_string(
        pad + "let " + tv + " = " + scalar_expr_str(ctx, e, 0, false) + "\n",
      )
      (
        "@simd.i32x4_extract_lane(" + tv + ", 0).reinterpret_as_int()",
        "@simd.i32x4_extract_lane(" + tv + ", 1).reinterpret_as_int()",
        "@simd.i32x4_extract_lane(" + tv + ", 2).reinterpret_as_int()",
        "@simd.i32x4_extract_lane(" + tv + ", 3).reinterpret_as_int()",
      )
    }
  }
}

///|
fn scalar_stmt_lines_block(
  sb : StringBuilder,
  ctx : ScalarCtx,
  stmts : Array[MStmt],
  indent : Int32,
) -> Unit {
  for stmt in stmts {
    scalar_stmt_lines(sb, ctx, stmt, indent)
  }
}

///|
fn materialize_v128_temp(
  sb : StringBuilder,
  ctx : ScalarCtx,
  v_expr : MExpr,
  pad : String,
) -> String {
  let tv = ctx.fresh()
  let (l0, l1, l2, l3) = eval_v128_lanes(sb, ctx, v_expr, pad)
  ctx.v128_vars[tv] = true
  sb.write_string(pad + "let " + tv + "__0 = " + l0 + "\n")
  sb.write_string(pad + "let " + tv + "__1 = " + l1 + "\n")
  sb.write_string(pad + "let " + tv + "__2 = " + l2 + "\n")
  sb.write_string(pad + "let " + tv + "__3 = " + l3 + "\n")
  tv
}

///|
fn scalar_v128_consumer(
  sb : StringBuilder,
  ctx : ScalarCtx,
  expr : MExpr,
  pad : String,
) -> MExpr {
  match expr {
    SimdExtract(kind, v_expr, lane) =>
      if v_expr is Var(_) {
        expr
      } else {
        let tv = materialize_v128_temp(sb, ctx, v_expr, pad)
        SimdExtract(kind, Var(tv), lane)
      }
    SimdFloatExtractLane(shape, v_expr, lane) =>
      if v_expr is Var(_) {
        expr
      } else {
        let tv = materialize_v128_temp(sb, ctx, v_expr, pad)
        SimdFloatExtractLane(shape, Var(tv), lane)
      }
    SimdAnyTrue(v_expr) =>
      if v_expr is Var(_) {
        expr
      } else {
        let tv = materialize_v128_temp(sb, ctx, v_expr, pad)
        SimdAnyTrue(Var(tv))
      }
    SimdAllTrue(kind, v_expr) =>
      if v_expr is Var(_) {
        expr
      } else {
        let tv = materialize_v128_temp(sb, ctx, v_expr, pad)
        SimdAllTrue(kind, Var(tv))
      }
    SimdBitmask(kind, v_expr) =>
      if v_expr is Var(_) {
        expr
      } else {
        let tv = materialize_v128_temp(sb, ctx, v_expr, pad)
        SimdBitmask(kind, Var(tv))
      }
    _ => expr
  }
}

///|
fn scalar_stmt_lines(
  sb : StringBuilder,
  ctx : ScalarCtx,
  stmt : MStmt,
  indent : Int32,
) -> Unit {
  let pad = indent_str(indent)
  match stmt {
    Let(name, expr) =>
      if expr_is_v128(expr, ctx.v128_vars) {
        let (l0, l1, l2, l3) = eval_v128_lanes(sb, ctx, expr, pad)
        ctx.v128_vars[name] = true
        sb.write_string(pad + "let " + name + "__0 = " + l0 + "\n")
        sb.write_string(pad + "let " + name + "__1 = " + l1 + "\n")
        sb.write_string(pad + "let " + name + "__2 = " + l2 + "\n")
        sb.write_string(pad + "let " + name + "__3 = " + l3 + "\n")
      } else {
        let lowered = scalar_v128_consumer(sb, ctx, expr, pad)
        sb.write_string(
          pad +
          "let " +
          name +
          " = " +
          scalar_expr_str(ctx, lowered, 0, false) +
          "\n",
        )
      }
    LetMut(binds) =>
      for b in binds {
        match b.ty {
          V128 => {
            let (l0, l1, l2, l3) = eval_v128_lanes(sb, ctx, b.expr, pad)
            ctx.v128_vars[b.name] = true
            sb.write_string(
              pad + "let mut " + b.name + "__0 : Int = " + l0 + "\n",
            )
            sb.write_string(
              pad + "let mut " + b.name + "__1 : Int = " + l1 + "\n",
            )
            sb.write_string(
              pad + "let mut " + b.name + "__2 : Int = " + l2 + "\n",
            )
            sb.write_string(
              pad + "let mut " + b.name + "__3 : Int = " + l3 + "\n",
            )
          }
          _ =>
            sb.write_string(
              pad +
              "let mut " +
              b.name +
              " : " +
              mtype_str(b.ty) +
              " = " +
              scalar_expr_str(ctx, b.expr, 0, false) +
              "\n",
            )
        }
      }
    Assign(Var(lhs), rhs) =>
      if ctx.v128_vars.contains(lhs) {
        let (l0, l1, l2, l3) = eval_v128_lanes(sb, ctx, rhs, pad)
        let t0 = ctx.fresh()
        let t1 = ctx.fresh()
        let t2 = ctx.fresh()
        let t3 = ctx.fresh()
        sb.write_string(pad + "let " + t0 + " = " + l0 + "\n")
        sb.write_string(pad + "let " + t1 + " = " + l1 + "\n")
        sb.write_string(pad + "let " + t2 + " = " + l2 + "\n")
        sb.write_string(pad + "let " + t3 + " = " + l3 + "\n")
        sb.write_string(pad + lhs + "__0 = " + t0 + "\n")
        sb.write_string(pad + lhs + "__1 = " + t1 + "\n")
        sb.write_string(pad + lhs + "__2 = " + t2 + "\n")
        sb.write_string(pad + lhs + "__3 = " + t3 + "\n")
      } else {
        let lowered = scalar_v128_consumer(sb, ctx, rhs, pad)
        sb.write_string(
          pad + lhs + " = " + scalar_expr_str(ctx, lowered, 0, false) + "\n",
        )
      }
    Assign(lhs, rhs) =>
      sb.write_string(
        pad +
        scalar_expr_str(ctx, lhs, 0, false) +
        " = " +
        scalar_expr_str(ctx, rhs, 0, false) +
        "\n",
      )
    Expr(MemStore(V128, memarg, addr, val)) => {
      let a = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_v128(" + eff + ")"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      let (v0, v1, v2, v3) = eval_v128_lanes(sb, ctx, val, pad)
      sb.write_string(
        pad + "rt.mem.store_i32_unchecked(" + a + ", " + v0 + ")\n",
      )
      sb.write_string(
        pad + "rt.mem.store_i32_unchecked(" + a + " + 4, " + v1 + ")\n",
      )
      sb.write_string(
        pad + "rt.mem.store_i32_unchecked(" + a + " + 8, " + v2 + ")\n",
      )
      sb.write_string(
        pad + "rt.mem.store_i32_unchecked(" + a + " + 12, " + v3 + ")\n",
      )
    }
    Expr(expr) =>
      sb.write_string(pad + scalar_expr_str(ctx, expr, 0, false) + "\n")
    If(cond, then_stmts, else_stmts) => {
      sb.write_string(
        pad + "if " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
      )
      scalar_stmt_lines_block(sb, ctx, then_stmts, indent + 2)
      sb.write_string(pad + "} else {\n")
      scalar_stmt_lines_block(sb, ctx, else_stmts, indent + 2)
      sb.write_string(pad + "}\n")
    }
    IfOnly(cond, then_stmts) => {
      sb.write_string(
        pad + "if " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
      )
      scalar_stmt_lines_block(sb, ctx, then_stmts, indent + 2)
      sb.write_string(pad + "}\n")
    }
    Match(scrutinee, arms, default_stmts) => {
      sb.write_string(
        pad + "match " + scalar_expr_str(ctx, scrutinee, 0, false) + " {\n",
      )
      for arm in arms {
        let (cases, body) = arm
        let pat = StringBuilder()
        for i, c in cases {
          if i > 0 {
            pat.write_string(" | ")
          }
          pat.write_string(c.to_string())
        }
        sb.write_string(pad + "  " + pat.to_string() + " => {\n")
        scalar_stmt_lines_block(sb, ctx, body, indent + 4)
        sb.write_string(pad + "  }\n")
      }
      sb.write_string(pad + "  _ => {\n")
      scalar_stmt_lines_block(sb, ctx, default_stmts, indent + 4)
      sb.write_string(pad + "  }\n")
      sb.write_string(pad + "}\n")
    }
    While(cond, body) => {
      sb.write_string(
        pad + "while " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
      )
      scalar_stmt_lines_block(sb, ctx, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    LabeledWhile(lbl, body) => {
      sb.write_string(pad + label_str(lbl) + ": while true {\n")
      scalar_stmt_lines_block(sb, ctx, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    LabeledBlock(lbl, body) => {
      sb.write_string(pad + label_str(lbl) + ": {\n")
      scalar_stmt_lines_block(sb, ctx, body, indent + 2)
      sb.write_string(pad + "}\n")
    }
    Return(None) => sb.write_string(pad + "return\n")
    Return(Some(expr)) => {
      let lowered = scalar_v128_consumer(sb, ctx, expr, pad)
      sb.write_string(
        pad + "return " + scalar_expr_str(ctx, lowered, 0, false) + "\n",
      )
    }
    GlobalSet(idx, ty, value) =>
      sb.write_string(
        pad +
        global_get_str(idx, ty) +
        " = " +
        scalar_expr_str(ctx, value, 0, false) +
        "\n",
      )
    Raise(expr) =>
      sb.write_string(
        pad + "raise " + scalar_expr_str(ctx, expr, 0, false) + "\n",
      )
    TryThrown(try_body, tag_var, args_var, skip_var, handler) =>
      if !stmts_can_raise_wasm(try_body) {
        scalar_stmt_lines_block(sb, ctx, try_body, indent)
      } else {
        sb.write_string(pad + "try {\n")
        scalar_stmt_lines_block(sb, ctx, try_body, indent + 2)
        sb.write_string(pad + "} catch {\n")
        sb.write_string(
          pad +
          "  @rt.Thrown(" +
          tag_var +
          ", " +
          args_var +
          ", " +
          skip_var +
          ") => {\n",
        )
        scalar_stmt_lines_block(sb, ctx, handler, indent + 4)
        sb.write_string(pad + "  }\n")
        sb.write_string(pad + "  _ => abort(\"unreachable exception\")\n")
        sb.write_string(pad + "}\n")
      }
  }
}

///|
pub fn print_func_scalar(f : MFunc, raise_ty : String?) -> String {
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
  let raise_suffix = match raise_ty {
    Some(ty) => " raise " + ty
    None => ""
  }
  sb.write_string(") -> " + mtype_str(f.result) + raise_suffix + " {\n")
  let ctx = ScalarCtx::new()
  for pair in f.params {
    let (name, ty) = pair
    match ty {
      V128 => {
        ctx.v128_vars[name] = true
        sb.write_string(
          "  let " +
          name +
          "__0 = @simd.i32x4_extract_lane(" +
          name +
          ", 0).reinterpret_as_int()\n",
        )
        sb.write_string(
          "  let " +
          name +
          "__1 = @simd.i32x4_extract_lane(" +
          name +
          ", 1).reinterpret_as_int()\n",
        )
        sb.write_string(
          "  let " +
          name +
          "__2 = @simd.i32x4_extract_lane(" +
          name +
          ", 2).reinterpret_as_int()\n",
        )
        sb.write_string(
          "  let " +
          name +
          "__3 = @simd.i32x4_extract_lane(" +
          name +
          ", 3).reinterpret_as_int()\n",
        )
      }
      _ => ()
    }
  }
  scalar_stmt_lines_block(sb, ctx, f.body, 2)
  sb.write_string("}\n")
  sb.to_string()
}
