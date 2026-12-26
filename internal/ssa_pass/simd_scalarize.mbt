///|
/// Pillar 1: SIMD usage analysis and scalarization readiness report.
///
/// Inspects a Structured SSA function across all nested regions and classifies
/// every Wasm SIMD operation into deterministic categories so callers can
/// choose between native `@simd` lowering and pure MoonBit scalar fallback.
pub(all) struct SimdUsageReport {
  total_simd_ops : Int32
  has_v128_values : Bool
  has_simd_memory : Bool
  has_simd_float : Bool
  has_simd_int : Bool
  has_simd_shuffle : Bool
  has_simd_convert : Bool
  categories : Array[(String, Int32)]
}

///|
/// Returns `true` when the function can be lowered cleanly to pure scalar
/// helpers without relying on experimental `@simd` intrinsics.
pub fn SimdUsageReport::can_scalarize_pure(self : SimdUsageReport) -> Bool {
  !self.has_simd_shuffle && !self.has_simd_convert
}

///|
fn simd_bump_category(counts : Map[String, Int32], key : String) -> Unit {
  match counts.get(key) {
    Some(n) => counts[key] = n + 1
    None => counts[key] = 1
  }
}

///|
fn simd_is_load_kind(kind : @ssa.LoadKind) -> Bool {
  match kind {
    @ssa.V128Load
    | @ssa.V128Load8x8S
    | @ssa.V128Load8x8U
    | @ssa.V128Load16x4S
    | @ssa.V128Load16x4U
    | @ssa.V128Load32x2S
    | @ssa.V128Load32x2U
    | @ssa.V128Load8Splat
    | @ssa.V128Load16Splat
    | @ssa.V128Load32Splat
    | @ssa.V128Load64Splat
    | @ssa.V128Load32Zero
    | @ssa.V128Load64Zero => true
    _ => false
  }
}

///|
fn simd_binop_category(op : @ssa.BinOp) -> String? {
  match op {
    @ssa.V128Xor | @ssa.V128And | @ssa.V128AndNot | @ssa.V128Or =>
      Some("bitwise")
    @ssa.I8x16Swizzle => Some("shuffle")
    @ssa.I8x16Add
    | @ssa.I8x16AddSatS
    | @ssa.I8x16AddSatU
    | @ssa.I8x16Sub
    | @ssa.I8x16SubSatS
    | @ssa.I8x16SubSatU
    | @ssa.I8x16MinS
    | @ssa.I8x16MinU
    | @ssa.I8x16MaxS
    | @ssa.I8x16MaxU
    | @ssa.I8x16AvgrU
    | @ssa.I16x8Q15MulrSatS
    | @ssa.I16x8Add
    | @ssa.I16x8AddSatS
    | @ssa.I16x8AddSatU
    | @ssa.I16x8Sub
    | @ssa.I16x8SubSatS
    | @ssa.I16x8SubSatU
    | @ssa.I16x8Mul
    | @ssa.I16x8MinS
    | @ssa.I16x8MinU
    | @ssa.I16x8MaxS
    | @ssa.I16x8MaxU
    | @ssa.I16x8AvgrU
    | @ssa.I32x4Add
    | @ssa.I32x4Sub
    | @ssa.I32x4Mul
    | @ssa.I32x4MinS
    | @ssa.I32x4MinU
    | @ssa.I32x4MaxS
    | @ssa.I32x4MaxU
    | @ssa.I64x2Add
    | @ssa.I64x2Sub
    | @ssa.I64x2Mul => Some("int_bin")
    _ => None
  }
}

///|
fn simd_unop_category(op : @ssa.UnOp) -> String? {
  match op {
    @ssa.V128Not => Some("bitwise")
    @ssa.I8x16Abs
    | @ssa.I8x16Neg
    | @ssa.I8x16Popcnt
    | @ssa.I16x8Abs
    | @ssa.I16x8Neg
    | @ssa.I32x4Abs
    | @ssa.I32x4Neg
    | @ssa.I64x2Abs
    | @ssa.I64x2Neg => Some("int_un")
    _ => None
  }
}

///|
fn simd_scan_region(
  root_region : @ssa.Region,
  counts : Map[String, Int32],
) -> Unit {
  let stack : Array[@ssa.Region] = [root_region]
  while stack.length() > 0 {
    let region = stack.pop().unwrap()
    for op in region.ops {
      match op.kind {
        @ssa.Const(@ssa.V128(_, _), _) => simd_bump_category(counts, "const")
        @ssa.Bin(binop, _, _, _) =>
          match simd_binop_category(binop) {
            Some(cat) => simd_bump_category(counts, cat)
            None => ()
          }
        @ssa.Un(unop, _, _) =>
          match simd_unop_category(unop) {
            Some(cat) => simd_bump_category(counts, cat)
            None => ()
          }
        @ssa.ExtractLane(_, _, _, _)
        | @ssa.ReplaceLane(_, _, _, _, _)
        | @ssa.Splat(_, _, _)
        | @ssa.Bitmask(_, _, _)
        | @ssa.AllTrue(_, _, _)
        | @ssa.AnyTrue(_, _) => simd_bump_category(counts, "lane")
        @ssa.V128Bitselect(_, _, _, _) => simd_bump_category(counts, "bitwise")
        @ssa.I8x16Shuffle(_, _, _, _) => simd_bump_category(counts, "shuffle")
        @ssa.V128Shift(_, _, _, _, _) => simd_bump_category(counts, "int_shift")
        @ssa.V128Cmp(_, _, _, _) => simd_bump_category(counts, "int_cmp")
        @ssa.V128Narrow(_, _, _, _)
        | @ssa.V128Extend(_, _, _)
        | @ssa.V128ExtMul(_, _, _, _)
        | @ssa.V128ExtAddPairwise(_, _, _)
        | @ssa.V128Dot(_, _, _) => simd_bump_category(counts, "convert")
        @ssa.F32x4Splat(_, _)
        | @ssa.F64x2Splat(_, _)
        | @ssa.F32x4ExtractLane(_, _, _)
        | @ssa.F64x2ExtractLane(_, _, _)
        | @ssa.F32x4ReplaceLane(_, _, _, _)
        | @ssa.F64x2ReplaceLane(_, _, _, _)
        | @ssa.F32x4Un(_, _, _)
        | @ssa.F64x2Un(_, _, _)
        | @ssa.F32x4Bin(_, _, _, _)
        | @ssa.F64x2Bin(_, _, _, _)
        | @ssa.F32x4Cmp(_, _, _, _)
        | @ssa.F64x2Cmp(_, _, _, _) => simd_bump_category(counts, "float")
        @ssa.V128Convert(_, _, _) => simd_bump_category(counts, "convert")
        @ssa.Load(kind, _, _, _) =>
          if simd_is_load_kind(kind) {
            simd_bump_category(counts, "memory")
          }
        @ssa.Store(@ssa.V128Store, _, _, _) =>
          simd_bump_category(counts, "memory")
        @ssa.LoadLane(_, _, _, _, _, _) | @ssa.StoreLane(_, _, _, _, _) =>
          simd_bump_category(counts, "memory")
        @ssa.Block(_, inner, _) | @ssa.Loop(_, inner, _) => stack.push(inner)
        @ssa.If(_, _, then_r, else_r, _) => {
          stack.push(else_r)
          stack.push(then_r)
        }
        @ssa.LegacyTry(_, body, catches, _, _) => {
          for c in catches {
            stack.push(c.region)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
}

///|
/// Scans an SSA function and produces a deterministic `SimdUsageReport`.
pub fn analyze_simd_usage(f : @ssa.Func) -> SimdUsageReport {
  let mut has_v128_values = false
  for ty in f.values {
    if ty == @ssa.V128 {
      has_v128_values = true
      break
    }
  }
  let counts : Map[String, Int32] = Map([])
  simd_scan_region(f.body, counts)
  let order = [
    "bitwise", "const", "convert", "float", "int_bin", "int_cmp", "int_shift", "int_un",
    "lane", "memory", "shuffle",
  ]
  let categories : Array[(String, Int32)] = []
  let mut total_simd_ops : Int32 = 0
  for key in order {
    match counts.get(key) {
      Some(n) =>
        if n > 0 {
          categories.push((key, n))
          total_simd_ops = total_simd_ops + n
        }
      None => ()
    }
  }
  let has_cat = fn(k : String) -> Bool {
    match counts.get(k) {
      Some(n) => n > 0
      None => false
    }
  }
  {
    total_simd_ops,
    has_v128_values,
    has_simd_memory: has_cat("memory"),
    has_simd_float: has_cat("float"),
    has_simd_int: has_cat("int_bin") ||
    has_cat("int_un") ||
    has_cat("int_shift") ||
    has_cat("int_cmp"),
    has_simd_shuffle: has_cat("shuffle"),
    has_simd_convert: has_cat("convert"),
    categories,
  }
}

///|
/// Fast check whether an SSA function references any `V128` values or SIMD ops.
pub fn func_uses_simd(f : @ssa.Func) -> Bool {
  let report = analyze_simd_usage(f)
  report.has_v128_values || report.total_simd_ops > 0
}
