///|
/// Step 3 typed-lane codegen helpers for the scalar SIMD pretty-printer.
///
/// `RepI32x4` continues to use the existing raw-Int lane engine
/// (`eval_v128_lanes`), while `RepF32x4` (four `Float` lanes) and `RepF64x2`
/// (two `Double` lanes) are evaluated by `eval_float_lanes`. Cross-rep reads
/// are explicit bit reinterprets; packed fallbacks materialize a native `V128`
/// expression and extract the demanded lanes.

///|
fn simd_zero_lit(rep : SimdRep) -> String {
  match rep {
    // Keep the literal's static type equal to the lane type: an untyped `0.0`
    // is inferred as `Double`, so a non-demanded Float lane read by a
    // cross-representation consumer would fail to type-check.
    RepF32x4 => "Float::reinterpret_from_int(0)"
    RepF64x2 => "(0L).reinterpret_as_double()"
    _ => "0"
  }
}

///|
fn simd_lane_type(rep : SimdRep) -> String {
  match rep {
    RepF32x4 => "Float"
    RepF64x2 => "Double"
    _ => "Int"
  }
}

///|
/// Infer the representation of a V128-producing expression when no plan entry
/// is available (nested/inlined expressions or legacy no-plan calls).
fn infer_v128_rep(e : MExpr) -> SimdRep? {
  match e {
    SimdFloatSplat(F32x4, _)
    | SimdFloatReplaceLane(F32x4, _, _, _)
    | SimdFloatUn(
      F32x4Abs
      | F32x4Neg
      | F32x4Sqrt
      | F32x4Ceil
      | F32x4Floor
      | F32x4Trunc
      | F32x4Nearest,
      _,
    )
    | SimdFloatBin(
      F32x4Add
      | F32x4Sub
      | F32x4Mul
      | F32x4Div
      | F32x4Min
      | F32x4Max
      | F32x4Pmin
      | F32x4Pmax,
      _,
      _,
    )
    | SimdFloatCmp(
      F32x4Eq
      | F32x4Ne
      | F32x4Lt
      | F32x4Gt
      | F32x4Le
      | F32x4Ge,
      _,
      _,
    ) => Some(RepF32x4)
    SimdFloatSplat(F64x2, _)
    | SimdFloatReplaceLane(F64x2, _, _, _)
    | SimdFloatUn(
      F64x2Abs
      | F64x2Neg
      | F64x2Sqrt
      | F64x2Ceil
      | F64x2Floor
      | F64x2Trunc
      | F64x2Nearest,
      _,
    )
    | SimdFloatBin(
      F64x2Add
      | F64x2Sub
      | F64x2Mul
      | F64x2Div
      | F64x2Min
      | F64x2Max
      | F64x2Pmin
      | F64x2Pmax,
      _,
      _,
    )
    | SimdFloatCmp(
      F64x2Eq
      | F64x2Ne
      | F64x2Lt
      | F64x2Gt
      | F64x2Le
      | F64x2Ge,
      _,
      _,
    ) => Some(RepF64x2)
    Call(Var(name), _) =>
      if name == "_w2m_quiet_f32x4" ||
        name == "_w2m_neg_f32x4" ||
        name == "_w2m_pmin_f32x4" ||
        name == "_w2m_pmax_f32x4" {
        Some(RepF32x4)
      } else if name == "_w2m_quiet_f64x2" ||
        name == "_w2m_neg_f64x2" ||
        name == "_w2m_pmin_f64x2" ||
        name == "_w2m_pmax_f64x2" {
        Some(RepF64x2)
      } else {
        None
      }
    If(_, t, _) => infer_v128_rep(t)
    _ => None
  }
}

///|
fn expr_v128_rep(ctx : ScalarCtx, e : MExpr) -> SimdRep {
  match e {
    Var(name) =>
      match ctx.rep_of.get(name) {
        Some(rep) => rep
        None => RepI32x4
      }
    _ =>
      match infer_v128_rep(e) {
        Some(rep) => rep
        None => RepI32x4
      }
  }
}

///|
/// Read lane `k` of a tracked V128 variable `name` (source representation
/// `src`) as a lane of `target` (only RepF32x4 / RepF64x2 are requested here).
fn float_lane_from_var(
  ctx : ScalarCtx,
  name : String,
  k : Int32,
  target : SimdRep,
) -> String {
  let src = ctx.var_rep(name)
  match target {
    RepF32x4 =>
      match src {
        RepF32x4 => var_lane(name, k)
        RepI32x4 => "Float::reinterpret_from_int(" + var_lane(name, k) + ")"
        RepF64x2 => {
          let d = var_lane(name, k / 2)
          let word = if k % 2 == 0 {
            d + ".reinterpret_as_int64().to_int()"
          } else {
            "(" + d + ".reinterpret_as_int64() >> 32).to_int()"
          }
          "Float::reinterpret_from_int(" + word + ")"
        }
        RepPacked =>
          "@simd.f32x4_extract_lane(" + name + ", " + k.to_string() + ")"
      }
    RepF64x2 =>
      match src {
        RepF64x2 => var_lane(name, k)
        RepF32x4 =>
          "@rt.simd_pack_i64(" +
          var_lane(name, k * 2) +
          ".reinterpret_as_int(), " +
          var_lane(name, k * 2 + 1) +
          ".reinterpret_as_int()).reinterpret_as_double()"
        RepI32x4 =>
          "@rt.simd_pack_i64(" +
          var_lane(name, k * 2) +
          ", " +
          var_lane(name, k * 2 + 1) +
          ").reinterpret_as_double()"
        RepPacked =>
          "@simd.f64x2_extract_lane(" + name + ", " + k.to_string() + ")"
      }
    _ => "0.0"
  }
}

///|
fn packed_extract_lane(
  sb : StringBuilder,
  ctx : ScalarCtx,
  e : MExpr,
  pad : String,
  target : SimdRep,
  demand : Int32,
) -> Array[String] {
  let count = target.lane_count()
  let out : Array[String] = []
  let t = ctx.fresh()
  sb.write_string(
    pad + "let " + t + " = " + scalar_expr_str(ctx, e, 0, false) + "\n",
  )
  for k = 0; k < count; k = k + 1 {
    if (demand & (1 << k)) != 0 {
      match target {
        RepF32x4 =>
          out.push("@simd.f32x4_extract_lane(" + t + ", " + k.to_string() + ")")
        _ =>
          out.push("@simd.f64x2_extract_lane(" + t + ", " + k.to_string() + ")")
      }
    } else {
      out.push("0.0")
    }
  }
  out
}

///|
/// Evaluate a V128 expression into typed Float/Double lanes of `target`.
/// Only lanes present in `demand` are computed; non-demanded lanes are `0.0`.
/// Loads always emit their full-width trap check before lane selection.
fn eval_float_lanes(
  sb : StringBuilder,
  ctx : ScalarCtx,
  e : MExpr,
  pad : String,
  target : SimdRep,
  demand : Int32,
) -> Array[String] {
  let count = target.lane_count()
  let out : Array[String] = []
  match e {
    Var(name) => {
      for k = 0; k < count; k = k + 1 {
        if (demand & (1 << k)) != 0 {
          out.push(float_lane_from_var(ctx, name, k, target))
        } else {
          out.push("0.0")
        }
      }
      out
    }
    SimdFloatSplat(shape, val) => {
      let ok = match (shape, target) {
        (F32x4, RepF32x4) | (F64x2, RepF64x2) => true
        _ => false
      }
      if ok {
        let s = scalar_expr_str(ctx, val, 0, false)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push(s)
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    }
    SimdFloatBin(F32x4Add | F32x4Sub | F32x4Mul | F32x4Div as kind, a, b) =>
      if target == RepF32x4 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        let lb = eval_float_lanes(sb, ctx, b, pad, target, demand)
        let op = match kind {
          F32x4Add => " + "
          F32x4Sub => " - "
          F32x4Mul => " * "
          _ => " / "
        }
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push("(" + la[k] + op + lb[k] + ")")
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatBin(F64x2Add | F64x2Sub | F64x2Mul | F64x2Div as kind, a, b) =>
      if target == RepF64x2 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        let lb = eval_float_lanes(sb, ctx, b, pad, target, demand)
        let op = match kind {
          F64x2Add => " + "
          F64x2Sub => " - "
          F64x2Mul => " * "
          _ => " / "
        }
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push("(" + la[k] + op + lb[k] + ")")
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F32x4Abs, a) =>
      if target == RepF32x4 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push(
              "Float::reinterpret_from_int((" +
              la[k] +
              ").reinterpret_as_int() & 0x7fffffff)",
            )
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F32x4Neg, a) | Call(Var("_w2m_neg_f32x4"), [a]) =>
      if target == RepF32x4 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push(
              "Float::reinterpret_from_int((" +
              la[k] +
              ").reinterpret_as_int() ^ -2147483648)",
            )
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F64x2Abs, a) =>
      if target == RepF64x2 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push(
              "((" +
              la[k] +
              ").reinterpret_as_int64() & @rt.simd_pack_i64(-1, 2147483647)).reinterpret_as_double()",
            )
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F64x2Neg, a) | Call(Var("_w2m_neg_f64x2"), [a]) =>
      if target == RepF64x2 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push(
              "((" +
              la[k] +
              ").reinterpret_as_int64() ^ @rt.simd_pack_i64(0, -2147483648)).reinterpret_as_double()",
            )
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F32x4Sqrt, a) =>
      if target == RepF32x4 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push("(" + la[k] + ").sqrt()")
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatUn(F64x2Sqrt, a) =>
      if target == RepF64x2 {
        let la = eval_float_lanes(sb, ctx, a, pad, target, demand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            out.push("(" + la[k] + ").sqrt()")
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatReplaceLane(F32x4, vec, repl, lane) =>
      if target == RepF32x4 {
        let vdemand = demand & ((1 << lane) ^ -1)
        let lv = eval_float_lanes(sb, ctx, vec, pad, target, vdemand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            if k == lane {
              out.push(scalar_expr_str(ctx, repl, 0, false))
            } else {
              out.push(lv[k])
            }
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    SimdFloatReplaceLane(F64x2, vec, repl, lane) =>
      if target == RepF64x2 {
        let vdemand = demand & ((1 << lane) ^ -1)
        let lv = eval_float_lanes(sb, ctx, vec, pad, target, vdemand)
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            if k == lane {
              out.push(scalar_expr_str(ctx, repl, 0, false))
            } else {
              out.push(lv[k])
            }
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    MemLoad(V128, memarg, addr) => {
      let a = ctx.fresh()
      let eff = scalar_mem_eff(ctx, memarg, addr)
      let addr_rhs = match memarg.check_mode {
        AccessChecked => "rt.mem.check_v128(" + eff + ")"
        AccessUnchecked => eff
      }
      sb.write_string(pad + "let " + a + " = " + addr_rhs + "\n")
      for k = 0; k < count; k = k + 1 {
        if (demand & (1 << k)) != 0 {
          match target {
            RepF32x4 =>
              out.push(
                "rt.mem.load_f32_unchecked(" +
                a +
                (if k == 0 { ")" } else { " + " + (k * 4).to_string() + ")" }),
              )
            _ =>
              out.push(
                "rt.mem.load_f64_unchecked(" +
                a +
                (if k == 0 { ")" } else { " + " + (k * 8).to_string() + ")" }),
              )
          }
        } else {
          out.push("0.0")
        }
      }
      out
    }
    Lit(V128Bits(lo, hi)) =>
      if target == RepF32x4 {
        let w0 = lo.to_int()
        let w1 = (lo >> 32).to_int()
        let w2 = hi.to_int()
        let w3 = (hi >> 32).to_int()
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            let w = if k == 0 {
              w0
            } else if k == 1 {
              w1
            } else if k == 2 {
              w2
            } else {
              w3
            }
            out.push("Float::reinterpret_from_int(" + w.to_string() + ")")
          } else {
            out.push("0.0")
          }
        }
        out
      } else if target == RepF64x2 {
        for k = 0; k < count; k = k + 1 {
          if (demand & (1 << k)) != 0 {
            let d = if k == 0 { lo } else { hi }
            out.push("(" + d.to_string() + "L).reinterpret_as_double()")
          } else {
            out.push("0.0")
          }
        }
        out
      } else {
        packed_extract_lane(sb, ctx, e, pad, target, demand)
      }
    If(cond, then_e, else_e) => {
      let lt = eval_float_lanes(sb, ctx, then_e, pad, target, demand)
      let lf = eval_float_lanes(sb, ctx, else_e, pad, target, demand)
      let c = scalar_expr_str(ctx, cond, 0, false)
      for k = 0; k < count; k = k + 1 {
        if (demand & (1 << k)) != 0 {
          out.push("(if " + c + " { " + lt[k] + " } else { " + lf[k] + " })")
        } else {
          out.push("0.0")
        }
      }
      out
    }
    _ => packed_extract_lane(sb, ctx, e, pad, target, demand)
  }
}

///|
/// Evaluate a V128 expression into the typed lane strings of `target`.
fn typed_rhs_lanes(
  sb : StringBuilder,
  ctx : ScalarCtx,
  e : MExpr,
  pad : String,
  target : SimdRep,
  demand : Int32,
) -> Array[String] {
  match target {
    RepF32x4 | RepF64x2 => eval_float_lanes(sb, ctx, e, pad, target, demand)
    _ => {
      let (l0, l1, l2, l3) = eval_v128_lanes(sb, ctx, e, pad)
      [l0, l1, l2, l3]
    }
  }
}

///|
/// Emit a typed-lane `let` (or `let mut`) for a V128 binding. Non-demanded
/// lanes are bound to the zero literal without computing the lane expression;
/// load trap checks were already emitted by the evaluator.
fn emit_typed_lanes_bind(
  sb : StringBuilder,
  ctx : ScalarCtx,
  name : String,
  rep : SimdRep,
  lanes : Array[String],
  demand : Int32,
  pad : String,
  mut_prefix : String,
  with_type : Bool,
) -> Unit {
  ctx.set_var(name, rep)
  ctx.demand_of[name] = demand
  for k, lane in lanes {
    let line = pad + mut_prefix + var_lane(name, k)
    if with_type {
      sb.write_string(
        line +
        " : " +
        simd_lane_type(rep) +
        " = " +
        (if (demand & (1 << k)) != 0 { lane } else { simd_zero_lit(rep) }) +
        "\n",
      )
    } else {
      sb.write_string(
        line +
        " = " +
        (if (demand & (1 << k)) != 0 { lane } else { simd_zero_lit(rep) }) +
        "\n",
      )
    }
  }
}

///|
/// Read 32-bit word `word` of a tracked V128 variable as an `Int` bit pattern,
/// converting from whichever typed lane representation the variable uses.
fn raw_word_expr(ctx : ScalarCtx, name : String, word : Int32) -> String {
  match ctx.var_rep(name) {
    RepF32x4 => var_lane(name, word) + ".reinterpret_as_int()"
    RepF64x2 => {
      let d = var_lane(name, word / 2)
      if word % 2 == 0 {
        d + ".reinterpret_as_int64().to_int()"
      } else {
        "(" + d + ".reinterpret_as_int64() >> 32).to_int()"
      }
    }
    _ => var_lane(name, word)
  }
}

///|
/// Read 64-bit lane `lane` of a tracked V128 variable as `Int64` bits.
fn raw_i64_lane_expr(ctx : ScalarCtx, name : String, lane : Int32) -> String {
  match ctx.var_rep(name) {
    RepF64x2 => var_lane(name, lane) + ".reinterpret_as_int64()"
    _ =>
      "@rt.simd_pack_i64(" +
      raw_word_expr(ctx, name, lane * 2) +
      ", " +
      raw_word_expr(ctx, name, lane * 2 + 1) +
      ")"
  }
}
