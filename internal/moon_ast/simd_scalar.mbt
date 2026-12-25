///|
/// Scalarized SIMD pretty-printer for JS and wasm-gc targets.
///
/// Decomposes V128 SSA variables into 4 unboxed `Int` lanes (`<name>__0` ..
/// `<name>__3`) for hot SIMD operations while packing/unpacking cleanly at
/// function ABI boundaries and for uncommon SIMD instructions, preserving
/// 100% WebAssembly SIMD specification conformance.

///|
priv struct ScalarCtx {
  // Decomposed V128 variables (RepI32x4 / RepF32x4 / RepF64x2) held as typed
  // scalar lanes. RepPacked variables are NOT in this map; they stay as native
  // `V128` variables and use the standard `@simd` lowering.
  v128_vars : Map[String, Bool]
  rep_of : Map[String, SimdRep]
  demand_of : Map[String, Int32]
  plan : SimdRepPlan
  mut next_tmp : Int32
  f32_raw_bits : Map[String, String]
}

///|
fn ScalarCtx::with_plan(plan : SimdRepPlan) -> ScalarCtx {
  {
    v128_vars: Map([]),
    rep_of: Map([]),
    demand_of: Map([]),
    plan,
    next_tmp: 0,
    f32_raw_bits: Map([]),
  }
}

///|
fn ScalarCtx::set_var(self : ScalarCtx, name : String, rep : SimdRep) -> Unit {
  self.rep_of[name] = rep
  if rep.is_typed() {
    self.v128_vars[name] = true
  }
}

///|
fn ScalarCtx::var_rep(self : ScalarCtx, name : String) -> SimdRep {
  match self.rep_of.get(name) {
    Some(rep) => rep
    None => RepI32x4
  }
}

///|
fn ScalarCtx::var_demand(self : ScalarCtx, name : String) -> Int32 {
  match self.demand_of.get(name) {
    Some(mask) => mask
    None => self.var_rep(name).full_mask()
  }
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
  let stack : Array[Array[MStmt]] = [stmts]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for st in cur {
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
        Assign(l, r) =>
          if expr_uses_simd(l) || expr_uses_simd(r) {
            return true
          }
        If(c, t, f) => {
          if expr_uses_simd(c) {
            return true
          }
          stack.push(f)
          stack.push(t)
        }
        IfOnly(c, t) => {
          if expr_uses_simd(c) {
            return true
          }
          stack.push(t)
        }
        Match(s, arms, def_s) => {
          if expr_uses_simd(s) {
            return true
          }
          stack.push(def_s)
          for arm in arms {
            stack.push(arm.1)
          }
        }
        While(c, b) => {
          if expr_uses_simd(c) {
            return true
          }
          stack.push(b)
        }
        LabeledWhile(_, b) | LabeledBlock(_, b) => stack.push(b)
        GlobalSet(_, ty, v) =>
          match ty {
            V128 => return true
            _ => if expr_uses_simd(v) { return true }
          }
        TryThrown(t, _, _, _, h) => {
          stack.push(h)
          stack.push(t)
        }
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
fn pack_v128_var(ctx : ScalarCtx, name : String) -> String {
  match ctx.var_rep(name) {
    RepF32x4 =>
      "@simd.i32x4_const(" +
      name +
      "__0.reinterpret_as_int().reinterpret_as_uint(), " +
      name +
      "__1.reinterpret_as_int().reinterpret_as_uint(), " +
      name +
      "__2.reinterpret_as_int().reinterpret_as_uint(), " +
      name +
      "__3.reinterpret_as_int().reinterpret_as_uint())"
    RepF64x2 =>
      "@simd.i64x2_const(" +
      name +
      "__0.reinterpret_as_int64().reinterpret_as_uint64(), " +
      name +
      "__1.reinterpret_as_int64().reinterpret_as_uint64())"
    _ =>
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
        pack_v128_var(ctx, name)
      } else {
        name
      }
    SimdExtract(kind, Var(name), lane) =>
      if ctx.v128_vars.contains(name) {
        match kind {
          I32x4 =>
            match ctx.var_rep(name) {
              RepF32x4 => var_lane(name, lane) + ".reinterpret_as_int()"
              RepF64x2 => raw_word_expr(ctx, name, lane)
              _ => var_lane(name, lane)
            }
          I64x2 => raw_i64_lane_expr(ctx, name, lane)
          I8x16U => {
            let w = raw_word_expr(ctx, name, lane / 4)
            let sh = lane % 4 * 8
            if sh == 0 {
              "(" + w + " & 255)"
            } else {
              "((" + w + " >> " + sh.to_string() + ") & 255)"
            }
          }
          I8x16S => {
            let w = raw_word_expr(ctx, name, lane / 4)
            let sh = lane % 4 * 8
            if sh == 0 {
              "@rt.i32_extend8_s(" + w + ")"
            } else {
              "@rt.i32_extend8_s(" + w + " >> " + sh.to_string() + ")"
            }
          }
          I16x8U => {
            let w = raw_word_expr(ctx, name, lane / 2)
            let sh = lane % 2 * 16
            if sh == 0 {
              "(" + w + " & 65535)"
            } else {
              "((" + w + " >> " + sh.to_string() + ") & 65535)"
            }
          }
          I16x8S => {
            let w = raw_word_expr(ctx, name, lane / 2)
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
    Un(I32ReinterpretF32, Lit(MF32Bits(bits))) => bits.to_string()
    Un(I32ReinterpretF32, Var(name)) =>
      match ctx.f32_raw_bits.get(name) {
        Some(raw) => raw
        None => expr_str(e, parent_prec, is_right)
      }
    Un(I32ReinterpretF32, Un(F32ReinterpretI32, inner)) =>
      scalar_expr_str(ctx, inner, parent_prec, is_right)
    Un(I32ReinterpretF32, SimdFloatExtractLane(F32x4, Var(name), lane)) =>
      if ctx.v128_vars.contains(name) {
        raw_word_expr(ctx, name, lane)
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdFloatExtractLane(shape, Var(name), lane) =>
      if ctx.v128_vars.contains(name) {
        match shape {
          F32x4 =>
            match ctx.var_rep(name) {
              RepF32x4 => var_lane(name, lane)
              RepF64x2 =>
                "Float::reinterpret_from_int(" +
                raw_word_expr(ctx, name, lane) +
                ")"
              _ => "Float::reinterpret_from_int(" + var_lane(name, lane) + ")"
            }
          F64x2 =>
            match ctx.var_rep(name) {
              RepF64x2 => var_lane(name, lane)
              _ =>
                "@rt.simd_pack_i64(" +
                raw_word_expr(ctx, name, lane * 2) +
                ", " +
                raw_word_expr(ctx, name, lane * 2 + 1) +
                ").reinterpret_as_double()"
            }
        }
      } else {
        expr_str(e, parent_prec, is_right)
      }
    SimdAnyTrue(Var(name)) =>
      if ctx.v128_vars.contains(name) {
        let body = "(" +
          raw_word_expr(ctx, name, 0) +
          " | " +
          raw_word_expr(ctx, name, 1) +
          " | " +
          raw_word_expr(ctx, name, 2) +
          " | " +
          raw_word_expr(ctx, name, 3) +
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
            let body = raw_word_expr(ctx, name, 0) +
              " != 0 && " +
              raw_word_expr(ctx, name, 1) +
              " != 0 && " +
              raw_word_expr(ctx, name, 2) +
              " != 0 && " +
              raw_word_expr(ctx, name, 3) +
              " != 0"
            if parent_prec > 0 {
              "(" + body + ")"
            } else {
              body
            }
          }
          I64x2 => {
            let body = raw_i64_lane_expr(ctx, name, 0) +
              " != 0 && " +
              raw_i64_lane_expr(ctx, name, 1) +
              " != 0"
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
            pack_v128_var(ctx, name) +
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
            raw_word_expr(ctx, name, 0) +
            ", " +
            raw_word_expr(ctx, name, 1) +
            ", " +
            raw_word_expr(ctx, name, 2) +
            ", " +
            raw_word_expr(ctx, name, 3) +
            ")"
          I32x4 =>
            "@rt.simd_i32x4_bitmask(" +
            raw_word_expr(ctx, name, 0) +
            ", " +
            raw_word_expr(ctx, name, 1) +
            ", " +
            raw_word_expr(ctx, name, 2) +
            ", " +
            raw_word_expr(ctx, name, 3) +
            ")"
          _ =>
            "@simd." +
            lane_kind_str(kind) +
            "_bitmask(" +
            pack_v128_var(ctx, name) +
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
        Var(pack_v128_var(ctx, name))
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
    SimdExtract(k, Var(name), l) =>
      if ctx.v128_vars.contains(name) {
        match (k, ctx.var_rep(name)) {
          (I32x4, RepI32x4) => Var(var_lane(name, l))
          (I32x4, RepF32x4) =>
            MethodCall(Var(var_lane(name, l)), "reinterpret_as_int", [])
          (I64x2, RepF64x2) =>
            MethodCall(Var(var_lane(name, l)), "reinterpret_as_int64", [])
          (I8x16U, RepI32x4) => {
            let w = var_lane(name, l / 4)
            let sh = l % 4 * 8
            if sh == 0 {
              Bin(And, Var(w), Lit(MI32(255)))
            } else {
              Bin(And, Bin(ShrS, Var(w), Lit(MI32(sh))), Lit(MI32(255)))
            }
          }
          (I16x8U, RepI32x4) => {
            let w = var_lane(name, l / 2)
            let sh = l % 2 * 16
            if sh == 0 {
              Bin(And, Var(w), Lit(MI32(65535)))
            } else {
              Bin(And, Bin(ShrS, Var(w), Lit(MI32(sh))), Lit(MI32(65535)))
            }
          }
          _ => SimdExtract(k, rewrite_v128_vars_to_pack(ctx, Var(name)), l)
        }
      } else {
        SimdExtract(k, Var(name), l)
      }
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
    SimdFloatExtractLane(s, Var(name), l) =>
      if ctx.v128_vars.contains(name) {
        match (s, ctx.var_rep(name)) {
          (F32x4, RepF32x4) | (F64x2, RepF64x2) => Var(var_lane(name, l))
          (F32x4, RepI32x4) =>
            Call(Var("Float::reinterpret_from_int"), [Var(var_lane(name, l))])
          _ =>
            SimdFloatExtractLane(
              s,
              rewrite_v128_vars_to_pack(ctx, Var(name)),
              l,
            )
        }
      } else {
        SimdFloatExtractLane(s, Var(name), l)
      }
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
        match ctx.var_rep(name) {
          RepF32x4 =>
            (
              var_lane(name, 0) + ".reinterpret_as_int()",
              var_lane(name, 1) + ".reinterpret_as_int()",
              var_lane(name, 2) + ".reinterpret_as_int()",
              var_lane(name, 3) + ".reinterpret_as_int()",
            )
          RepF64x2 => {
            let d0 = var_lane(name, 0) + ".reinterpret_as_int64()"
            let d1 = var_lane(name, 1) + ".reinterpret_as_int64()"
            (
              d0 + ".to_int()",
              "(" + d0 + " >> 32).to_int()",
              d1 + ".to_int()",
              "(" + d1 + " >> 32).to_int()",
            )
          }
          _ =>
            (
              var_lane(name, 0),
              var_lane(name, 1),
              var_lane(name, 2),
              var_lane(name, 3),
            )
        }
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
    SimdFloatSplat(shape, val) =>
      match shape {
        F32x4 => {
          let t = ctx.fresh()
          let raw = match val {
            Lit(MF32Bits(bits)) => bits.to_string()
            Var(vname) =>
              match ctx.f32_raw_bits.get(vname) {
                Some(raw) => raw
                None =>
                  "(" +
                  scalar_expr_str(ctx, val, 0, false) +
                  ").reinterpret_as_int()"
              }
            Un(F32ReinterpretI32, inner) =>
              scalar_expr_str(ctx, inner, 0, false)
            SimdFloatExtractLane(F32x4, Var(name), lane) =>
              if ctx.v128_vars.contains(name) {
                raw_word_expr(ctx, name, lane)
              } else {
                "(" +
                scalar_expr_str(ctx, val, 0, false) +
                ").reinterpret_as_int()"
              }
            _ =>
              "(" +
              scalar_expr_str(ctx, val, 0, false) +
              ").reinterpret_as_int()"
          }
          sb.write_string(pad + "let " + t + " = " + raw + "\n")
          (t, t, t, t)
        }
        F64x2 => {
          let s = scalar_expr_str(ctx, val, 0, false)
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
      let raw = match repl {
        Lit(MF32Bits(bits)) => bits.to_string()
        Var(vname) =>
          match ctx.f32_raw_bits.get(vname) {
            Some(raw) => raw
            None =>
              "(" +
              scalar_expr_str(ctx, repl, 0, false) +
              ").reinterpret_as_int()"
          }
        Un(F32ReinterpretI32, inner) => scalar_expr_str(ctx, inner, 0, false)
        SimdFloatExtractLane(F32x4, Var(name), elane) =>
          if ctx.v128_vars.contains(name) {
            raw_word_expr(ctx, name, elane)
          } else {
            "(" +
            scalar_expr_str(ctx, repl, 0, false) +
            ").reinterpret_as_int()"
          }
        _ =>
          "(" + scalar_expr_str(ctx, repl, 0, false) + ").reinterpret_as_int()"
      }
      sb.write_string(pad + "let " + r + " = " + raw + "\n")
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
    SimdDot(a, b) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      (
        "@rt.simd_i16x8_dot_i32(" + a0 + ", " + b0 + ")",
        "@rt.simd_i16x8_dot_i32(" + a1 + ", " + b1 + ")",
        "@rt.simd_i16x8_dot_i32(" + a2 + ", " + b2 + ")",
        "@rt.simd_i16x8_dot_i32(" + a3 + ", " + b3 + ")",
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
    SimdFloatBin(F32x4Pmin, a, b) | Call(Var("_w2m_pmin_f32x4"), [a, b]) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let mk = fn(x : String, y : String) -> String {
        let tx = ctx.fresh()
        let ty = ctx.fresh()
        sb.write_string(pad + "let " + tx + " = " + x + "\n")
        sb.write_string(pad + "let " + ty + " = " + y + "\n")
        "(if Float::reinterpret_from_int(" +
        ty +
        ") < Float::reinterpret_from_int(" +
        tx +
        ") { " +
        ty +
        " } else { " +
        tx +
        " })"
      }
      (mk(a0, b0), mk(a1, b1), mk(a2, b2), mk(a3, b3))
    }
    SimdFloatBin(F32x4Pmax, a, b) | Call(Var("_w2m_pmax_f32x4"), [a, b]) => {
      let (a0, a1, a2, a3) = eval_v128_lanes(sb, ctx, a, pad)
      let (b0, b1, b2, b3) = eval_v128_lanes(sb, ctx, b, pad)
      let mk = fn(x : String, y : String) -> String {
        let tx = ctx.fresh()
        let ty = ctx.fresh()
        sb.write_string(pad + "let " + tx + " = " + x + "\n")
        sb.write_string(pad + "let " + ty + " = " + y + "\n")
        "(if Float::reinterpret_from_int(" +
        tx +
        ") < Float::reinterpret_from_int(" +
        ty +
        ") { " +
        ty +
        " } else { " +
        tx +
        " })"
      }
      (mk(a0, b0), mk(a1, b1), mk(a2, b2), mk(a3, b3))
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
  root_stmts : Array[MStmt],
  root_indent : Int32,
) -> Unit {
  let work : Array[PrintWork] = [PStmts(root_stmts, 0, root_indent)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      PText(text) => {
        let _ = work.pop()
        sb.write_string(text)
      }
      PStmts(stmts, idx, indent) => {
        if idx >= stmts.length() {
          let _ = work.pop()
          continue
        }
        work[top] = PStmts(stmts, idx + 1, indent)
        let stmt = stmts[idx]
        let pad = indent_str(indent)
        match stmt {
          If(cond, then_stmts, else_stmts) => {
            sb.write_string(
              pad + "if " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
            )
            work.push(PText(pad + "}\n"))
            work.push(PStmts(else_stmts, 0, indent + 2))
            work.push(PText(pad + "} else {\n"))
            work.push(PStmts(then_stmts, 0, indent + 2))
          }
          IfOnly(cond, then_stmts) => {
            sb.write_string(
              pad + "if " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
            )
            work.push(PText(pad + "}\n"))
            work.push(PStmts(then_stmts, 0, indent + 2))
          }
          Match(scrutinee, arms, default_stmts) => {
            sb.write_string(
              pad +
              "match " +
              scalar_expr_str(ctx, scrutinee, 0, false) +
              " {\n",
            )
            work.push(PText(pad + "}\n"))
            work.push(PText(pad + "  }\n"))
            work.push(PStmts(default_stmts, 0, indent + 4))
            work.push(PText(pad + "  _ => {\n"))
            for i = arms.length() - 1; i >= 0; i = i - 1 {
              let (cases, body) = arms[i]
              let pat = StringBuilder()
              for j, c in cases {
                if j > 0 {
                  pat.write_string(" | ")
                }
                pat.write_string(c.to_string())
              }
              work.push(PText(pad + "  }\n"))
              work.push(PStmts(body, 0, indent + 4))
              work.push(PText(pad + "  " + pat.to_string() + " => {\n"))
            }
          }
          While(cond, body) => {
            sb.write_string(
              pad + "while " + scalar_expr_str(ctx, cond, 0, false) + " {\n",
            )
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          LabeledWhile(lbl, body) => {
            sb.write_string(pad + label_str(lbl) + ": while true {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          LabeledBlock(lbl, body) => {
            sb.write_string(pad + label_str(lbl) + ": {\n")
            work.push(PText(pad + "}\n"))
            work.push(PStmts(body, 0, indent + 2))
          }
          TryThrown(try_body, tag_var, args_var, skip_var, handler) =>
            if !stmts_can_raise_wasm(try_body) {
              work.push(PStmts(try_body, 0, indent))
            } else {
              sb.write_string(pad + "try {\n")
              work.push(PText(pad + "}\n"))
              work.push(
                PText(pad + "  _ => abort(\"unreachable exception\")\n"),
              )
              work.push(PText(pad + "  }\n"))
              work.push(PStmts(handler, 0, indent + 4))
              work.push(
                PText(
                  pad +
                  "} catch {\n" +
                  pad +
                  "  @rt.Thrown(" +
                  tag_var +
                  ", " +
                  args_var +
                  ", " +
                  skip_var +
                  ") => {\n",
                ),
              )
              work.push(PStmts(try_body, 0, indent + 2))
            }
          _ => scalar_stmt_lines(sb, ctx, stmt, indent)
        }
      }
    }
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
  ctx.rep_of[tv] = RepI32x4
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
    Un(I32ReinterpretF32, inner) =>
      Un(I32ReinterpretF32, scalar_v128_consumer(sb, ctx, inner, pad))
    _ => expr
  }
}

///|
fn binding_is_v128(ctx : ScalarCtx, name : String, expr : MExpr) -> Bool {
  match ctx.plan.rep_of_name(name) {
    Some(_) => true
    None =>
      match expr {
        Var(n) => ctx.rep_of.contains(n)
        _ => expr_is_v128(expr, ctx.v128_vars)
      }
  }
}

///|
fn binding_rep(ctx : ScalarCtx, name : String, expr : MExpr) -> SimdRep {
  match ctx.plan.rep_of_name(name) {
    Some(rep) => rep
    None =>
      match infer_v128_rep(expr) {
        Some(rep) => rep
        None => expr_v128_rep(ctx, expr)
      }
  }
}

///|
fn emit_v128_let(
  sb : StringBuilder,
  ctx : ScalarCtx,
  raw_name : String,
  expr : MExpr,
  pad : String,
) -> Unit {
  let name = if raw_name == "_" { ctx.fresh() } else { raw_name }
  let target = binding_rep(ctx, raw_name, expr)
  let demand = match ctx.plan.demand_of_name(raw_name) {
    Some(mask) => mask & target.full_mask()
    None => target.full_mask()
  }
  if target == RepPacked {
    ctx.rep_of[name] = RepPacked
    ctx.demand_of[name] = demand
    sb.write_string(
      pad + "let " + name + " = " + scalar_expr_str(ctx, expr, 0, false) + "\n",
    )
  } else {
    let lanes = typed_rhs_lanes(sb, ctx, expr, pad, target, demand)
    emit_typed_lanes_bind(
      sb, ctx, name, target, lanes, demand, pad, "let ", false,
    )
  }
}

///|
fn emit_v128_store(
  sb : StringBuilder,
  ctx : ScalarCtx,
  memarg : MMemArg,
  addr : MExpr,
  val : MExpr,
  pad : String,
) -> Unit {
  let rep = expr_v128_rep(ctx, val)
  if rep == RepPacked {
    let s = scalar_expr_str(ctx, MemStore(V128, memarg, addr, val), 0, false)
    sb.write_string(pad + s + "\n")
    return
  }
  let a = ctx.fresh()
  let eff = scalar_mem_eff(ctx, memarg, addr)
  let addr_rhs = match memarg.check_mode {
    AccessChecked => "rt.mem.check_v128(" + eff + ")"
    AccessUnchecked => eff
  }
  sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
  let demand = rep.full_mask()
  let lanes = typed_rhs_lanes(sb, ctx, val, pad, rep, demand)
  for k, lane in lanes {
    let off = match rep {
      RepF64x2 => k * 8
      _ => k * 4
    }
    let addr_s = if off == 0 { a } else { a + " + " + off.to_string() }
    let fn_name = match rep {
      RepF32x4 => "rt.mem.store_f32_unchecked"
      RepF64x2 => "rt.mem.store_f64_unchecked"
      _ => "rt.mem.store_i32_unchecked"
    }
    sb.write_string(pad + fn_name + "(" + addr_s + ", " + lane + ")\n")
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
      if binding_is_v128(ctx, name, expr) {
        emit_v128_let(sb, ctx, name, expr, pad)
      } else {
        let lowered = scalar_v128_consumer(sb, ctx, expr, pad)
        if name.has_prefix("v_") {
          match lowered {
            SimdFloatExtractLane(F32x4, Var(src), lane) =>
              if ctx.v128_vars.contains(src) &&
                ctx.var_rep(src) == RepI32x4 &&
                (
                  src.has_prefix("v_") ||
                  src.has_prefix("p_") ||
                  src.has_prefix("_s_")
                ) {
                ctx.f32_raw_bits[name] = var_lane(src, lane)
              }
            Un(F32ReinterpretI32, Lit(MI32(bits))) =>
              ctx.f32_raw_bits[name] = bits.to_string()
            Un(F32ReinterpretI32, Var(src)) =>
              if src.has_prefix("v_") || src.has_prefix("p_") {
                ctx.f32_raw_bits[name] = src
              }
            Lit(MF32Bits(bits)) => ctx.f32_raw_bits[name] = bits.to_string()
            _ => ()
          }
        }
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
            let target = binding_rep(ctx, b.name, b.expr)
            let demand = target.full_mask()
            if target == RepPacked {
              ctx.rep_of[b.name] = RepPacked
              ctx.demand_of[b.name] = demand
              sb.write_string(
                pad +
                "let mut " +
                b.name +
                " : V128 = " +
                scalar_expr_str(ctx, b.expr, 0, false) +
                "\n",
              )
            } else {
              let lanes = typed_rhs_lanes(sb, ctx, b.expr, pad, target, demand)
              emit_typed_lanes_bind(
                sb,
                ctx,
                b.name,
                target,
                lanes,
                demand,
                pad,
                "let mut ",
                true,
              )
            }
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
      if ctx.rep_of.contains(lhs) {
        let rep = ctx.var_rep(lhs)
        if rep == RepPacked {
          sb.write_string(
            pad + lhs + " = " + scalar_expr_str(ctx, rhs, 0, false) + "\n",
          )
        } else {
          let demand = ctx.var_demand(lhs)
          let lanes = typed_rhs_lanes(sb, ctx, rhs, pad, rep, demand)
          let direct = match rhs {
            Var(rhs_name) => rhs_name != lhs
            _ => false
          }
          if direct {
            for k, lane in lanes {
              if (demand & (1 << k)) != 0 {
                sb.write_string(pad + var_lane(lhs, k) + " = " + lane + "\n")
              }
            }
          } else {
            let temps : Array[String] = []
            for k, lane in lanes {
              if (demand & (1 << k)) != 0 {
                let t = ctx.fresh()
                temps.push(t)
                sb.write_string(pad + "let " + t + " = " + lane + "\n")
              } else {
                temps.push("")
              }
            }
            for k, t in temps {
              if t != "" {
                sb.write_string(pad + var_lane(lhs, k) + " = " + t + "\n")
              }
            }
          }
        }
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
    Expr(MemStore(V128, memarg, addr, val)) =>
      emit_v128_store(sb, ctx, memarg, addr, val, pad)
    Expr(expr) =>
      sb.write_string(pad + scalar_expr_str(ctx, expr, 0, false) + "\n")
    If(_, _, _)
    | IfOnly(_, _)
    | Match(_, _, _)
    | While(_, _)
    | LabeledWhile(_, _)
    | LabeledBlock(_, _)
    | TryThrown(_, _, _, _, _) => ()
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
  }
}

///|
fn print_func_scalar_impl(
  f : MFunc,
  raise_ty : String?,
  plan : SimdRepPlan,
) -> String {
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
  let ctx = ScalarCtx::with_plan(plan)
  for pair in f.params {
    let (name, ty) = pair
    match ty {
      V128 => {
        let rep = match ctx.plan.rep_of_name(name) {
          Some(r) => r
          None => RepI32x4
        }
        let demand = match ctx.plan.demand_of_name(name) {
          Some(mask) => mask & rep.full_mask()
          None => rep.full_mask()
        }
        ctx.set_var(name, rep)
        ctx.demand_of[name] = demand
        if rep != RepPacked {
          for k = 0; k < rep.lane_count(); k = k + 1 {
            let lane_expr = if (demand & (1 << k)) != 0 {
              match rep {
                RepF32x4 =>
                  "@simd.f32x4_extract_lane(" +
                  name +
                  ", " +
                  k.to_string() +
                  ")"
                RepF64x2 =>
                  "@simd.f64x2_extract_lane(" +
                  name +
                  ", " +
                  k.to_string() +
                  ")"
                _ =>
                  "@simd.i32x4_extract_lane(" +
                  name +
                  ", " +
                  k.to_string() +
                  ").reinterpret_as_int()"
              }
            } else {
              simd_zero_lit(rep)
            }
            sb.write_string(
              "  let " + var_lane(name, k) + " = " + lane_expr + "\n",
            )
          }
        }
      }
      _ => ()
    }
  }
  scalar_stmt_lines_block(sb, ctx, f.body, 2)
  sb.write_string("}\n")
  sb.to_string()
}

///|
pub fn print_func_scalar(f : MFunc, raise_ty : String?) -> String {
  print_func_scalar_impl(f, raise_ty, SimdRepPlan::empty())
}

///|
/// Step 3 entry point: scalar pretty-printer with an SSA representation plan.
pub fn print_func_scalar_with_plan(
  f : MFunc,
  raise_ty : String?,
  plan : SimdRepPlan,
) -> String {
  print_func_scalar_impl(f, raise_ty, plan)
}
