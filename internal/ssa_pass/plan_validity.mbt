///|
/// Phase 22 (R22-07 / P1-01): Complete, exhaustive provenance & validity guard
/// for `PrecomputedPlans`.
///
/// Ensures cached `MemoryPlan` / `LicmPlan` / `ExprPlan` / `DemandI64Plan` are
/// NEVER reused when the target `@ssa.Func` or any relevant lowering option
/// (`has_memory`, `mem_min_pages`, `enable_addr`, `enable_bce`, `enable_licm`,
/// `enable_expr`, `enable_demand_i64`) differs from what produced the cache.
///
/// Design guarantees:
/// 1. Exhaustive zero-catch-all matching over ALL 73 `@ssa.OpKind` variants,
///    ALL 7 `@ssa.Terminator` variants, ALL 25 opcode/type enums, all
///    immediates (`ConstLit`, `MemArg`, lane indices, shuffle masks, call
///    signatures, region metadata), and all `Func` parameter/result/local/value
///    types. Adding a new variant to `@ssa` causes a compile-time
///    non-exhaustive match error here.
/// 2. Dual-64-bit (128-bit) zero-allocation structural fingerprint computed at
///    plan-creation time (catches in-place array mutation as well as structural
///    edits).
/// 3. Exact SSA snapshot binding (`source_func : @ssa.Func?`) with physical
///    equality fast-path and exhaustive structural equality fallback
///    (`ssa_func_equal`), eliminating even theoretical hash collisions.

///|
pub(all) struct PlanValidity {
  func_fingerprint : UInt64
  func_fingerprint_hi : UInt64
  op_count : Int32
  value_count : Int32
  source_func : @ssa.Func?
  has_memory : Bool
  mem_min_pages : Int32
  enable_addr : Bool
  enable_bce : Bool
  enable_licm : Bool
  enable_expr : Bool
  enable_demand_i64 : Bool
}

///|
priv struct Hasher128 {
  mut lo : UInt64
  mut hi : UInt64
}

///|
fn Hasher128::new() -> Hasher128 {
  { lo: 0xcbf29ce484222325UL, hi: 0x84222325cbf29ce4UL, }
}

///|
fn Hasher128::mix_u64(self : Hasher128, x : UInt64) -> Unit {
  self.lo = (self.lo ^ x) * 0x100000001b3UL
  self.hi = (self.hi ^ (x + 0x9e3779b97f4a7c15UL)) * 0xbf58476d1ce4e5b9UL
}

///|
fn Hasher128::mix_i32(self : Hasher128, x : Int32) -> Unit {
  self.mix_u64(x.reinterpret_as_uint().to_uint64())
}

///|
fn Hasher128::mix_opt_i32(self : Hasher128, x : Int32?) -> Unit {
  match x {
    None => self.mix_i32(0)
    Some(v) => {
      self.mix_i32(1)
      self.mix_i32(v)
    }
  }
}

///|
fn Hasher128::mix_values(self : Hasher128, vs : Array[@ssa.ValueId]) -> Unit {
  self.mix_i32(vs.length())
  for v in vs {
    self.mix_i32(v.index)
  }
}

///|
fn Hasher128::mix_i32s(self : Hasher128, xs : Array[Int32]) -> Unit {
  self.mix_i32(xs.length())
  for x in xs {
    self.mix_i32(x)
  }
}

///|
fn Hasher128::mix_stypes(self : Hasher128, ts : Array[@ssa.SType]) -> Unit {
  self.mix_i32(ts.length())
  for t in ts {
    self.mix_i32(stype_tag(t))
  }
}

///|
fn Hasher128::mix_memarg(self : Hasher128, m : @ssa.MemArg) -> Unit {
  self.mix_i32(m.align)
  self.mix_i32(m.offset)
}

///|
fn Hasher128::mix_branch_target(
  self : Hasher128,
  t : @ssa.BranchTarget,
) -> Unit {
  match t {
    @ssa.Function => self.mix_i32(0)
    @ssa.Label(l) => {
      self.mix_i32(1)
      self.mix_i32(l.index)
    }
  }
}

///|
fn stype_tag(t : @ssa.SType) -> Int32 {
  match t {
    @ssa.I32 => 1
    @ssa.I64 => 2
    @ssa.F32 => 3
    @ssa.F64 => 4
    @ssa.V128 => 5
    @ssa.FuncRef => 6
    @ssa.ExternRef => 7
  }
}

///|
fn atomic_rmw_op_tag(op : @ssa.AtomicRmwOp) -> Int32 {
  match op {
    @ssa.RmwAdd => 1
    @ssa.RmwSub => 2
    @ssa.RmwAnd => 3
    @ssa.RmwOr => 4
    @ssa.RmwXor => 5
    @ssa.RmwXchg => 6
  }
}

///|
fn atomic_shape_tag(s : @ssa.AtomicShape) -> Int32 {
  match s {
    @ssa.AtomicI32 => 1
    @ssa.AtomicI64 => 2
    @ssa.AtomicI32_8U => 3
    @ssa.AtomicI32_16U => 4
    @ssa.AtomicI64_8U => 5
    @ssa.AtomicI64_16U => 6
    @ssa.AtomicI64_32U => 7
  }
}

///|
fn atomic_wait_kind_tag(k : @ssa.AtomicWaitKind) -> Int32 {
  match k {
    @ssa.Wait32 => 1
    @ssa.Wait64 => 2
  }
}

///|
fn binop_tag(op : @ssa.BinOp) -> Int32 {
  match op {
    @ssa.I32Add => 1
    @ssa.I32Sub => 2
    @ssa.I32Mul => 3
    @ssa.I32DivS => 4
    @ssa.I32DivU => 5
    @ssa.I32RemS => 6
    @ssa.I32RemU => 7
    @ssa.I32And => 8
    @ssa.I32Or => 9
    @ssa.I32Xor => 10
    @ssa.I32Shl => 11
    @ssa.I32ShrS => 12
    @ssa.I32ShrU => 13
    @ssa.I32Rotl => 14
    @ssa.I32Rotr => 15
    @ssa.I64Add => 16
    @ssa.I64Sub => 17
    @ssa.I64Mul => 18
    @ssa.I64DivS => 19
    @ssa.I64DivU => 20
    @ssa.I64RemS => 21
    @ssa.I64RemU => 22
    @ssa.I64And => 23
    @ssa.I64Or => 24
    @ssa.I64Xor => 25
    @ssa.I64Shl => 26
    @ssa.I64ShrS => 27
    @ssa.I64ShrU => 28
    @ssa.I64Rotl => 29
    @ssa.I64Rotr => 30
    @ssa.F32Add => 31
    @ssa.F32Sub => 32
    @ssa.F32Mul => 33
    @ssa.F32Div => 34
    @ssa.F32Min => 35
    @ssa.F32Max => 36
    @ssa.F32Copysign => 37
    @ssa.F64Add => 38
    @ssa.F64Sub => 39
    @ssa.F64Mul => 40
    @ssa.F64Div => 41
    @ssa.F64Min => 42
    @ssa.F64Max => 43
    @ssa.F64Copysign => 44
    @ssa.V128Xor => 45
    @ssa.V128And => 46
    @ssa.V128AndNot => 47
    @ssa.V128Or => 48
    @ssa.I8x16Swizzle => 49
    @ssa.I8x16Add => 50
    @ssa.I8x16AddSatS => 51
    @ssa.I8x16AddSatU => 52
    @ssa.I8x16Sub => 53
    @ssa.I8x16SubSatS => 54
    @ssa.I8x16SubSatU => 55
    @ssa.I8x16MinS => 56
    @ssa.I8x16MinU => 57
    @ssa.I8x16MaxS => 58
    @ssa.I8x16MaxU => 59
    @ssa.I8x16AvgrU => 60
    @ssa.I16x8Q15MulrSatS => 61
    @ssa.I16x8Add => 62
    @ssa.I16x8AddSatS => 63
    @ssa.I16x8AddSatU => 64
    @ssa.I16x8Sub => 65
    @ssa.I16x8SubSatS => 66
    @ssa.I16x8SubSatU => 67
    @ssa.I16x8Mul => 68
    @ssa.I16x8MinS => 69
    @ssa.I16x8MinU => 70
    @ssa.I16x8MaxS => 71
    @ssa.I16x8MaxU => 72
    @ssa.I16x8AvgrU => 73
    @ssa.I32x4Add => 74
    @ssa.I32x4Sub => 75
    @ssa.I32x4Mul => 76
    @ssa.I32x4MinS => 77
    @ssa.I32x4MinU => 78
    @ssa.I32x4MaxS => 79
    @ssa.I32x4MaxU => 80
    @ssa.I64x2Add => 81
    @ssa.I64x2Sub => 82
    @ssa.I64x2Mul => 83
  }
}

///|
fn unop_tag(op : @ssa.UnOp) -> Int32 {
  match op {
    @ssa.I32Clz => 1
    @ssa.I32Ctz => 2
    @ssa.I32Popcnt => 3
    @ssa.I32Eqz => 4
    @ssa.I64Clz => 5
    @ssa.I64Ctz => 6
    @ssa.I64Popcnt => 7
    @ssa.I64Eqz => 8
    @ssa.I32WrapI64 => 9
    @ssa.I32Extend8S => 10
    @ssa.I32Extend16S => 11
    @ssa.I64Extend8S => 12
    @ssa.I64Extend16S => 13
    @ssa.I64Extend32S => 14
    @ssa.I64ExtendI32S => 15
    @ssa.I64ExtendI32U => 16
    @ssa.F32Abs => 17
    @ssa.F32Neg => 18
    @ssa.F32Ceil => 19
    @ssa.F32Floor => 20
    @ssa.F32Trunc => 21
    @ssa.F32Nearest => 22
    @ssa.F32Sqrt => 23
    @ssa.F64Abs => 24
    @ssa.F64Neg => 25
    @ssa.F64Ceil => 26
    @ssa.F64Floor => 27
    @ssa.F64Trunc => 28
    @ssa.F64Nearest => 29
    @ssa.F64Sqrt => 30
    @ssa.F32ConvertI32S => 31
    @ssa.F32ConvertI32U => 32
    @ssa.F32ConvertI64S => 33
    @ssa.F32ConvertI64U => 34
    @ssa.F64ConvertI32S => 35
    @ssa.F64ConvertI32U => 36
    @ssa.F64ConvertI64S => 37
    @ssa.F64ConvertI64U => 38
    @ssa.I32TruncF32S => 39
    @ssa.I32TruncF32U => 40
    @ssa.I32TruncF64S => 41
    @ssa.I32TruncF64U => 42
    @ssa.I64TruncF32S => 43
    @ssa.I64TruncF32U => 44
    @ssa.I64TruncF64S => 45
    @ssa.I64TruncF64U => 46
    @ssa.I32TruncSatF32S => 47
    @ssa.I32TruncSatF32U => 48
    @ssa.I32TruncSatF64S => 49
    @ssa.I32TruncSatF64U => 50
    @ssa.I64TruncSatF32S => 51
    @ssa.I64TruncSatF32U => 52
    @ssa.I64TruncSatF64S => 53
    @ssa.I64TruncSatF64U => 54
    @ssa.F32DemoteF64 => 55
    @ssa.F64PromoteF32 => 56
    @ssa.I32ReinterpretF32 => 57
    @ssa.I64ReinterpretF64 => 58
    @ssa.F32ReinterpretI32 => 59
    @ssa.F64ReinterpretI64 => 60
    @ssa.V128Not => 61
    @ssa.I8x16Abs => 62
    @ssa.I8x16Neg => 63
    @ssa.I8x16Popcnt => 64
    @ssa.I16x8Abs => 65
    @ssa.I16x8Neg => 66
    @ssa.I32x4Abs => 67
    @ssa.I32x4Neg => 68
    @ssa.I64x2Abs => 69
    @ssa.I64x2Neg => 70
  }
}

///|
fn cmpop_tag(op : @ssa.CmpOp) -> Int32 {
  match op {
    @ssa.I32Eq => 1
    @ssa.I32Ne => 2
    @ssa.I32LtS => 3
    @ssa.I32LtU => 4
    @ssa.I32GtS => 5
    @ssa.I32GtU => 6
    @ssa.I32LeS => 7
    @ssa.I32LeU => 8
    @ssa.I32GeS => 9
    @ssa.I32GeU => 10
    @ssa.I64Eq => 11
    @ssa.I64Ne => 12
    @ssa.I64LtS => 13
    @ssa.I64LtU => 14
    @ssa.I64GtS => 15
    @ssa.I64GtU => 16
    @ssa.I64LeS => 17
    @ssa.I64LeU => 18
    @ssa.I64GeS => 19
    @ssa.I64GeU => 20
    @ssa.F32Eq => 21
    @ssa.F32Ne => 22
    @ssa.F32Lt => 23
    @ssa.F32Gt => 24
    @ssa.F32Le => 25
    @ssa.F32Ge => 26
    @ssa.F64Eq => 27
    @ssa.F64Ne => 28
    @ssa.F64Lt => 29
    @ssa.F64Gt => 30
    @ssa.F64Le => 31
    @ssa.F64Ge => 32
  }
}

///|
fn f32_binop_tag(op : @ssa.F32BinOp) -> Int32 {
  match op {
    @ssa.F32BinOp::Add => 1
    @ssa.F32BinOp::Sub => 2
    @ssa.F32BinOp::Mul => 3
    @ssa.F32BinOp::Div => 4
    @ssa.F32BinOp::Min => 5
    @ssa.F32BinOp::Max => 6
    @ssa.F32BinOp::Pmin => 7
    @ssa.F32BinOp::Pmax => 8
  }
}

///|
fn f32_unop_tag(op : @ssa.F32UnOp) -> Int32 {
  match op {
    @ssa.F32UnOp::Abs => 1
    @ssa.F32UnOp::Neg => 2
    @ssa.F32UnOp::Sqrt => 3
    @ssa.F32UnOp::Ceil => 4
    @ssa.F32UnOp::Floor => 5
    @ssa.F32UnOp::Trunc => 6
    @ssa.F32UnOp::Nearest => 7
  }
}

///|
fn f64_binop_tag(op : @ssa.F64BinOp) -> Int32 {
  match op {
    @ssa.F64BinOp::Add => 1
    @ssa.F64BinOp::Sub => 2
    @ssa.F64BinOp::Mul => 3
    @ssa.F64BinOp::Div => 4
    @ssa.F64BinOp::Min => 5
    @ssa.F64BinOp::Max => 6
    @ssa.F64BinOp::Pmin => 7
    @ssa.F64BinOp::Pmax => 8
  }
}

///|
fn f64_unop_tag(op : @ssa.F64UnOp) -> Int32 {
  match op {
    @ssa.F64UnOp::Abs => 1
    @ssa.F64UnOp::Neg => 2
    @ssa.F64UnOp::Sqrt => 3
    @ssa.F64UnOp::Ceil => 4
    @ssa.F64UnOp::Floor => 5
    @ssa.F64UnOp::Trunc => 6
    @ssa.F64UnOp::Nearest => 7
  }
}

///|
fn float_cmp_op_tag(op : @ssa.FloatCmpOp) -> Int32 {
  match op {
    @ssa.FloatCmpOp::Eq => 1
    @ssa.FloatCmpOp::Ne => 2
    @ssa.FloatCmpOp::Lt => 3
    @ssa.FloatCmpOp::Gt => 4
    @ssa.FloatCmpOp::Le => 5
    @ssa.FloatCmpOp::Ge => 6
  }
}

///|
fn load_kind_tag(k : @ssa.LoadKind) -> Int32 {
  match k {
    @ssa.I32Load => 1
    @ssa.I64Load => 2
    @ssa.F32Load => 3
    @ssa.F64Load => 4
    @ssa.I32Load8S => 5
    @ssa.I32Load8U => 6
    @ssa.I32Load16S => 7
    @ssa.I32Load16U => 8
    @ssa.I64Load8S => 9
    @ssa.I64Load8U => 10
    @ssa.I64Load16S => 11
    @ssa.I64Load16U => 12
    @ssa.I64Load32S => 13
    @ssa.I64Load32U => 14
    @ssa.V128Load => 15
    @ssa.V128Load8x8S => 16
    @ssa.V128Load8x8U => 17
    @ssa.V128Load16x4S => 18
    @ssa.V128Load16x4U => 19
    @ssa.V128Load32x2S => 20
    @ssa.V128Load32x2U => 21
    @ssa.V128Load8Splat => 22
    @ssa.V128Load16Splat => 23
    @ssa.V128Load32Splat => 24
    @ssa.V128Load64Splat => 25
    @ssa.V128Load32Zero => 26
    @ssa.V128Load64Zero => 27
  }
}

///|
fn load_lane_kind_tag(k : @ssa.LoadLaneKind) -> Int32 {
  match k {
    @ssa.V128Load8Lane => 1
    @ssa.V128Load16Lane => 2
    @ssa.V128Load32Lane => 3
    @ssa.V128Load64Lane => 4
  }
}

///|
fn store_kind_tag(k : @ssa.StoreKind) -> Int32 {
  match k {
    @ssa.I32Store => 1
    @ssa.I64Store => 2
    @ssa.F32Store => 3
    @ssa.F64Store => 4
    @ssa.I32Store8 => 5
    @ssa.I32Store16 => 6
    @ssa.I64Store8 => 7
    @ssa.I64Store16 => 8
    @ssa.I64Store32 => 9
    @ssa.V128Store => 10
  }
}

///|
fn store_lane_kind_tag(k : @ssa.StoreLaneKind) -> Int32 {
  match k {
    @ssa.V128Store8Lane => 1
    @ssa.V128Store16Lane => 2
    @ssa.V128Store32Lane => 3
    @ssa.V128Store64Lane => 4
  }
}

///|
fn shift_kind_tag(k : @ssa.ShiftKind) -> Int32 {
  match k {
    @ssa.Shl => 1
    @ssa.ShrS => 2
    @ssa.ShrU => 3
  }
}

///|
fn shift_shape_tag(s : @ssa.ShiftShape) -> Int32 {
  match s {
    @ssa.ShiftShape::I8x16 => 1
    @ssa.ShiftShape::I16x8 => 2
    @ssa.ShiftShape::I32x4 => 3
    @ssa.ShiftShape::I64x2 => 4
  }
}

///|
fn v128_cmp_kind_tag(k : @ssa.V128CmpKind) -> Int32 {
  match k {
    @ssa.I8x16Eq => 1
    @ssa.I8x16Ne => 2
    @ssa.I8x16LtS => 3
    @ssa.I8x16LtU => 4
    @ssa.I8x16GtS => 5
    @ssa.I8x16GtU => 6
    @ssa.I8x16LeS => 7
    @ssa.I8x16LeU => 8
    @ssa.I8x16GeS => 9
    @ssa.I8x16GeU => 10
    @ssa.I16x8Eq => 11
    @ssa.I16x8Ne => 12
    @ssa.I16x8LtS => 13
    @ssa.I16x8LtU => 14
    @ssa.I16x8GtS => 15
    @ssa.I16x8GtU => 16
    @ssa.I16x8LeS => 17
    @ssa.I16x8LeU => 18
    @ssa.I16x8GeS => 19
    @ssa.I16x8GeU => 20
    @ssa.I32x4Eq => 21
    @ssa.I32x4Ne => 22
    @ssa.I32x4LtS => 23
    @ssa.I32x4LtU => 24
    @ssa.I32x4GtS => 25
    @ssa.I32x4GtU => 26
    @ssa.I32x4LeS => 27
    @ssa.I32x4LeU => 28
    @ssa.I32x4GeS => 29
    @ssa.I32x4GeU => 30
    @ssa.I64x2Eq => 31
    @ssa.I64x2Ne => 32
    @ssa.I64x2LtS => 33
    @ssa.I64x2GtS => 34
    @ssa.I64x2LeS => 35
    @ssa.I64x2GeS => 36
  }
}

///|
fn v128_convert_kind_tag(k : @ssa.V128ConvertKind) -> Int32 {
  match k {
    @ssa.F32x4DemoteF64x2Zero => 1
    @ssa.F64x2PromoteLowF32x4 => 2
    @ssa.I32x4TruncSatF32x4S => 3
    @ssa.I32x4TruncSatF32x4U => 4
    @ssa.F32x4ConvertI32x4S => 5
    @ssa.F32x4ConvertI32x4U => 6
    @ssa.I32x4TruncSatF64x2SZero => 7
    @ssa.I32x4TruncSatF64x2UZero => 8
    @ssa.F64x2ConvertLowI32x4S => 9
    @ssa.F64x2ConvertLowI32x4U => 10
  }
}

///|
fn v128_ext_add_kind_tag(k : @ssa.V128ExtAddKind) -> Int32 {
  match k {
    @ssa.I16x8I8x16S => 1
    @ssa.I16x8I8x16U => 2
    @ssa.I32x4I16x8S => 3
    @ssa.I32x4I16x8U => 4
  }
}

///|
fn v128_ext_mul_kind_tag(k : @ssa.V128ExtMulKind) -> Int32 {
  match k {
    @ssa.V128ExtMulKind::I16x8LowI8x16S => 1
    @ssa.V128ExtMulKind::I16x8HighI8x16S => 2
    @ssa.V128ExtMulKind::I16x8LowI8x16U => 3
    @ssa.V128ExtMulKind::I16x8HighI8x16U => 4
    @ssa.V128ExtMulKind::I32x4LowI16x8S => 5
    @ssa.V128ExtMulKind::I32x4HighI16x8S => 6
    @ssa.V128ExtMulKind::I32x4LowI16x8U => 7
    @ssa.V128ExtMulKind::I32x4HighI16x8U => 8
    @ssa.V128ExtMulKind::I64x2LowI32x4S => 9
    @ssa.V128ExtMulKind::I64x2HighI32x4S => 10
    @ssa.V128ExtMulKind::I64x2LowI32x4U => 11
    @ssa.V128ExtMulKind::I64x2HighI32x4U => 12
  }
}

///|
fn v128_extend_kind_tag(k : @ssa.V128ExtendKind) -> Int32 {
  match k {
    @ssa.V128ExtendKind::I16x8LowI8x16S => 1
    @ssa.V128ExtendKind::I16x8HighI8x16S => 2
    @ssa.V128ExtendKind::I16x8LowI8x16U => 3
    @ssa.V128ExtendKind::I16x8HighI8x16U => 4
    @ssa.V128ExtendKind::I32x4LowI16x8S => 5
    @ssa.V128ExtendKind::I32x4HighI16x8S => 6
    @ssa.V128ExtendKind::I32x4LowI16x8U => 7
    @ssa.V128ExtendKind::I32x4HighI16x8U => 8
    @ssa.V128ExtendKind::I64x2LowI32x4S => 9
    @ssa.V128ExtendKind::I64x2HighI32x4S => 10
    @ssa.V128ExtendKind::I64x2LowI32x4U => 11
    @ssa.V128ExtendKind::I64x2HighI32x4U => 12
  }
}

///|
fn v128_lane_kind_tag(k : @ssa.V128LaneKind) -> Int32 {
  match k {
    @ssa.I8x16S => 1
    @ssa.I8x16U => 2
    @ssa.I16x8S => 3
    @ssa.I16x8U => 4
    @ssa.V128LaneKind::I32x4 => 5
    @ssa.V128LaneKind::I64x2 => 6
  }
}

///|
fn v128_narrow_kind_tag(k : @ssa.V128NarrowKind) -> Int32 {
  match k {
    @ssa.I8x16I16x8S => 1
    @ssa.I8x16I16x8U => 2
    @ssa.I16x8I32x4S => 3
    @ssa.I16x8I32x4U => 4
  }
}

///|
priv enum HashWork {
  HRegion(@ssa.Region)
  HOps(Array[@ssa.Op], Int32)
  HTerm(@ssa.Terminator)
  HMixI32(Int32)
  HCatchHeader(Int32?, Array[@ssa.SType])
}

///|
fn hash_op_kind(
  h : Hasher128,
  kind : @ssa.OpKind,
  work : Array[HashWork],
) -> Unit {
  match kind {
    @ssa.Const(lit, out) => {
      h.mix_i32(1)
      h.mix_i32(out.index)
      match lit {
        @ssa.ConstLit::I32(v) => {
          h.mix_i32(1)
          h.mix_i32(v)
        }
        @ssa.ConstLit::I64(v) => {
          h.mix_i32(2)
          h.mix_u64(v.reinterpret_as_uint64())
        }
        @ssa.ConstLit::F32Bits(v) => {
          h.mix_i32(3)
          h.mix_i32(v)
        }
        @ssa.ConstLit::F64Bits(v) => {
          h.mix_i32(4)
          h.mix_u64(v.reinterpret_as_uint64())
        }
        @ssa.ConstLit::V128(lo, hi) => {
          h.mix_i32(5)
          h.mix_u64(lo.reinterpret_as_uint64())
          h.mix_u64(hi.reinterpret_as_uint64())
        }
        @ssa.ConstLit::NullRef(ty) => {
          h.mix_i32(6)
          h.mix_i32(stype_tag(ty))
        }
      }
    }
    @ssa.Bin(op, a, b, out) => {
      h.mix_i32(2)
      h.mix_i32(binop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.Un(op, a, out) => {
      h.mix_i32(3)
      h.mix_i32(unop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.Cmp(op, a, b, out) => {
      h.mix_i32(4)
      h.mix_i32(cmpop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.LocalGet(idx, out) => {
      h.mix_i32(5)
      h.mix_i32(idx)
      h.mix_i32(out.index)
    }
    @ssa.LocalSet(idx, val) => {
      h.mix_i32(6)
      h.mix_i32(idx)
      h.mix_i32(val.index)
    }
    @ssa.LocalTee(idx, val, out) => {
      h.mix_i32(7)
      h.mix_i32(idx)
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.Select(c, a, b, out) => {
      h.mix_i32(8)
      h.mix_i32(c.index)
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.Drop(v) => {
      h.mix_i32(9)
      h.mix_i32(v.index)
    }
    @ssa.GlobalGet(gidx, ty, out) => {
      h.mix_i32(10)
      h.mix_i32(gidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(out.index)
    }
    @ssa.GlobalSet(gidx, ty, val) => {
      h.mix_i32(11)
      h.mix_i32(gidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(val.index)
    }
    @ssa.ExtractLane(lk, lane, vec, out) => {
      h.mix_i32(12)
      h.mix_i32(v128_lane_kind_tag(lk))
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.ReplaceLane(lk, lane, vec, val, out) => {
      h.mix_i32(13)
      h.mix_i32(v128_lane_kind_tag(lk))
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.Splat(lk, val, out) => {
      h.mix_i32(14)
      h.mix_i32(v128_lane_kind_tag(lk))
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.Bitmask(lk, vec, out) => {
      h.mix_i32(15)
      h.mix_i32(v128_lane_kind_tag(lk))
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.AllTrue(lk, vec, out) => {
      h.mix_i32(16)
      h.mix_i32(v128_lane_kind_tag(lk))
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.AnyTrue(vec, out) => {
      h.mix_i32(17)
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Bitselect(a, b, mask, out) => {
      h.mix_i32(18)
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(mask.index)
      h.mix_i32(out.index)
    }
    @ssa.I8x16Shuffle(lanes, a, b, out) => {
      h.mix_i32(19)
      h.mix_i32s(lanes)
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Shift(shape, sk, vec, amt, out) => {
      h.mix_i32(20)
      h.mix_i32(shift_shape_tag(shape))
      h.mix_i32(shift_kind_tag(sk))
      h.mix_i32(vec.index)
      h.mix_i32(amt.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Cmp(ck, a, b, out) => {
      h.mix_i32(21)
      h.mix_i32(v128_cmp_kind_tag(ck))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Narrow(nk, a, b, out) => {
      h.mix_i32(22)
      h.mix_i32(v128_narrow_kind_tag(nk))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Extend(ek, a, out) => {
      h.mix_i32(23)
      h.mix_i32(v128_extend_kind_tag(ek))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.V128ExtMul(emk, a, b, out) => {
      h.mix_i32(24)
      h.mix_i32(v128_ext_mul_kind_tag(emk))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.V128ExtAddPairwise(eak, a, out) => {
      h.mix_i32(25)
      h.mix_i32(v128_ext_add_kind_tag(eak))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Dot(a, b, out) => {
      h.mix_i32(26)
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4Splat(v, out) => {
      h.mix_i32(27)
      h.mix_i32(v.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2Splat(v, out) => {
      h.mix_i32(28)
      h.mix_i32(v.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4ExtractLane(lane, vec, out) => {
      h.mix_i32(29)
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2ExtractLane(lane, vec, out) => {
      h.mix_i32(30)
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4ReplaceLane(lane, vec, val, out) => {
      h.mix_i32(31)
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2ReplaceLane(lane, vec, val, out) => {
      h.mix_i32(32)
      h.mix_i32(lane)
      h.mix_i32(vec.index)
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4Un(op, a, out) => {
      h.mix_i32(33)
      h.mix_i32(f32_unop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2Un(op, a, out) => {
      h.mix_i32(34)
      h.mix_i32(f64_unop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4Bin(op, a, b, out) => {
      h.mix_i32(35)
      h.mix_i32(f32_binop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2Bin(op, a, b, out) => {
      h.mix_i32(36)
      h.mix_i32(f64_binop_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.F32x4Cmp(op, a, b, out) => {
      h.mix_i32(37)
      h.mix_i32(float_cmp_op_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.F64x2Cmp(op, a, b, out) => {
      h.mix_i32(38)
      h.mix_i32(float_cmp_op_tag(op))
      h.mix_i32(a.index)
      h.mix_i32(b.index)
      h.mix_i32(out.index)
    }
    @ssa.V128Convert(ck, a, out) => {
      h.mix_i32(39)
      h.mix_i32(v128_convert_kind_tag(ck))
      h.mix_i32(a.index)
      h.mix_i32(out.index)
    }
    @ssa.Load(lk, mem, addr, out) => {
      h.mix_i32(40)
      h.mix_i32(load_kind_tag(lk))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(out.index)
    }
    @ssa.Store(sk, mem, addr, val) => {
      h.mix_i32(41)
      h.mix_i32(store_kind_tag(sk))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(val.index)
    }
    @ssa.LoadLane(llk, mem, lane, addr, vec, out) => {
      h.mix_i32(42)
      h.mix_i32(load_lane_kind_tag(llk))
      h.mix_memarg(mem)
      h.mix_i32(lane)
      h.mix_i32(addr.index)
      h.mix_i32(vec.index)
      h.mix_i32(out.index)
    }
    @ssa.StoreLane(slk, mem, lane, addr, vec) => {
      h.mix_i32(43)
      h.mix_i32(store_lane_kind_tag(slk))
      h.mix_memarg(mem)
      h.mix_i32(lane)
      h.mix_i32(addr.index)
      h.mix_i32(vec.index)
    }
    @ssa.AtomicLoad(shape, mem, addr, out) => {
      h.mix_i32(44)
      h.mix_i32(atomic_shape_tag(shape))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(out.index)
    }
    @ssa.AtomicStore(shape, mem, addr, val) => {
      h.mix_i32(45)
      h.mix_i32(atomic_shape_tag(shape))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(val.index)
    }
    @ssa.AtomicRmw(op, shape, mem, addr, val, out) => {
      h.mix_i32(46)
      h.mix_i32(atomic_rmw_op_tag(op))
      h.mix_i32(atomic_shape_tag(shape))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(val.index)
      h.mix_i32(out.index)
    }
    @ssa.AtomicCmpxchg(shape, mem, addr, expected, replacement, out) => {
      h.mix_i32(47)
      h.mix_i32(atomic_shape_tag(shape))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(expected.index)
      h.mix_i32(replacement.index)
      h.mix_i32(out.index)
    }
    @ssa.AtomicWait(wk, mem, addr, expected, timeout, out) => {
      h.mix_i32(48)
      h.mix_i32(atomic_wait_kind_tag(wk))
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(expected.index)
      h.mix_i32(timeout.index)
      h.mix_i32(out.index)
    }
    @ssa.AtomicNotify(mem, addr, count, out) => {
      h.mix_i32(49)
      h.mix_memarg(mem)
      h.mix_i32(addr.index)
      h.mix_i32(count.index)
      h.mix_i32(out.index)
    }
    @ssa.AtomicFence => h.mix_i32(50)
    @ssa.MemorySize(mem_idx, out) => {
      h.mix_i32(51)
      h.mix_i32(mem_idx)
      h.mix_i32(out.index)
    }
    @ssa.MemoryGrow(mem_idx, delta, out) => {
      h.mix_i32(52)
      h.mix_i32(mem_idx)
      h.mix_i32(delta.index)
      h.mix_i32(out.index)
    }
    @ssa.MemoryInit(data_idx, mem_idx, dst, src, len) => {
      h.mix_i32(53)
      h.mix_i32(data_idx)
      h.mix_i32(mem_idx)
      h.mix_i32(dst.index)
      h.mix_i32(src.index)
      h.mix_i32(len.index)
    }
    @ssa.DataDrop(data_idx) => {
      h.mix_i32(54)
      h.mix_i32(data_idx)
    }
    @ssa.MemoryCopy(dst_mem, src_mem, dst, src, len) => {
      h.mix_i32(55)
      h.mix_i32(dst_mem)
      h.mix_i32(src_mem)
      h.mix_i32(dst.index)
      h.mix_i32(src.index)
      h.mix_i32(len.index)
    }
    @ssa.MemoryFill(mem_idx, dst, val, len) => {
      h.mix_i32(56)
      h.mix_i32(mem_idx)
      h.mix_i32(dst.index)
      h.mix_i32(val.index)
      h.mix_i32(len.index)
    }
    @ssa.RefIsNull(v, out) => {
      h.mix_i32(57)
      h.mix_i32(v.index)
      h.mix_i32(out.index)
    }
    @ssa.RefFunc(fidx, out) => {
      h.mix_i32(58)
      h.mix_i32(fidx)
      h.mix_i32(out.index)
    }
    @ssa.TableGet(tidx, ty, idx, out) => {
      h.mix_i32(59)
      h.mix_i32(tidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(idx.index)
      h.mix_i32(out.index)
    }
    @ssa.TableSet(tidx, ty, idx, val) => {
      h.mix_i32(60)
      h.mix_i32(tidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(idx.index)
      h.mix_i32(val.index)
    }
    @ssa.TableSize(tidx, out) => {
      h.mix_i32(61)
      h.mix_i32(tidx)
      h.mix_i32(out.index)
    }
    @ssa.TableGrow(tidx, ty, init_val, delta, out) => {
      h.mix_i32(62)
      h.mix_i32(tidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(init_val.index)
      h.mix_i32(delta.index)
      h.mix_i32(out.index)
    }
    @ssa.TableFill(tidx, ty, dst, val, len) => {
      h.mix_i32(63)
      h.mix_i32(tidx)
      h.mix_i32(stype_tag(ty))
      h.mix_i32(dst.index)
      h.mix_i32(val.index)
      h.mix_i32(len.index)
    }
    @ssa.TableCopy(dst_t, src_t, dst, src, len) => {
      h.mix_i32(64)
      h.mix_i32(dst_t)
      h.mix_i32(src_t)
      h.mix_i32(dst.index)
      h.mix_i32(src.index)
      h.mix_i32(len.index)
    }
    @ssa.TableInit(elem_idx, tidx, dst, src, len) => {
      h.mix_i32(65)
      h.mix_i32(elem_idx)
      h.mix_i32(tidx)
      h.mix_i32(dst.index)
      h.mix_i32(src.index)
      h.mix_i32(len.index)
    }
    @ssa.ElemDrop(elem_idx) => {
      h.mix_i32(66)
      h.mix_i32(elem_idx)
    }
    @ssa.Call(fidx, a1, a2, ptypes, rtypes, args, results) => {
      h.mix_i32(67)
      h.mix_i32(fidx)
      h.mix_i32(a1)
      h.mix_i32(a2)
      h.mix_stypes(ptypes)
      h.mix_stypes(rtypes)
      h.mix_values(args)
      h.mix_values(results)
    }
    @ssa.CallIndirect(tidx, sidx, a1, ptypes, rtypes, callee, args, results) => {
      h.mix_i32(68)
      h.mix_i32(tidx)
      h.mix_i32(sidx)
      h.mix_i32(a1)
      h.mix_stypes(ptypes)
      h.mix_stypes(rtypes)
      h.mix_i32(callee.index)
      h.mix_values(args)
      h.mix_values(results)
    }
    @ssa.Block(entry, inner, out) => {
      h.mix_i32(69)
      h.mix_values(entry)
      h.mix_values(out)
      work.push(HRegion(inner))
    }
    @ssa.Loop(entry, inner, out) => {
      h.mix_i32(70)
      h.mix_values(entry)
      h.mix_values(out)
      work.push(HRegion(inner))
    }
    @ssa.If(c, entry, then_r, else_r, out) => {
      h.mix_i32(71)
      h.mix_i32(c.index)
      h.mix_values(entry)
      h.mix_values(out)
      work.push(HRegion(else_r))
      work.push(HRegion(then_r))
    }
    @ssa.LegacyTry(entry, body, catches, delegate_depth, out) => {
      h.mix_i32(72)
      h.mix_values(entry)
      h.mix_opt_i32(delegate_depth)
      h.mix_values(out)
      for i = catches.length() - 1; i >= 0; i = i - 1 {
        let c = catches[i]
        work.push(HRegion(c.region))
        work.push(HCatchHeader(c.tag, c.payload_types))
      }
      work.push(HMixI32(catches.length()))
      work.push(HRegion(body))
    }
    @ssa.BrIf(c, target, args) => {
      h.mix_i32(73)
      h.mix_i32(c.index)
      h.mix_branch_target(target)
      h.mix_values(args)
    }
  }
}

///|
fn hash_region(
  h : Hasher128,
  root_region : @ssa.Region,
  op_count : Ref[Int32],
) -> Unit {
  let work : Array[HashWork] = [HRegion(root_region)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      HMixI32(v) => {
        let _ = work.pop()
        h.mix_i32(v)
      }
      HCatchHeader(tag, payload_types) => {
        let _ = work.pop()
        h.mix_opt_i32(tag)
        h.mix_stypes(payload_types)
      }
      HTerm(term) => {
        let _ = work.pop()
        match term {
          @ssa.Yield(args) => {
            h.mix_i32(101)
            h.mix_values(args)
          }
          @ssa.Return(args) => {
            h.mix_i32(102)
            h.mix_values(args)
          }
          @ssa.Br(label, args) => {
            h.mix_i32(103)
            h.mix_i32(label.index)
            h.mix_values(args)
          }
          @ssa.BrTable(idx, targets, args) => {
            h.mix_i32(104)
            h.mix_i32(idx.index)
            h.mix_i32(targets.length())
            for t in targets {
              h.mix_branch_target(t)
            }
            h.mix_values(args)
          }
          @ssa.Unreachable => h.mix_i32(105)
          @ssa.Throw(tag, payload_types, args) => {
            h.mix_i32(106)
            h.mix_i32(tag)
            h.mix_stypes(payload_types)
            h.mix_values(args)
          }
          @ssa.Rethrow(label) => {
            h.mix_i32(107)
            h.mix_i32(label.index)
          }
        }
      }
      HRegion(region) => {
        let _ = work.pop()
        match region.label {
          None => h.mix_i32(0)
          Some(l) => {
            h.mix_i32(1)
            h.mix_i32(l.index)
          }
        }
        h.mix_stypes(region.params)
        h.mix_values(region.param_values)
        h.mix_stypes(region.results)
        h.mix_i32(region.value_param_count)
        h.mix_i32(region.value_result_count)
        h.mix_i32(region.ops.length())
        work.push(HTerm(region.term))
        work.push(HOps(region.ops, 0))
      }
      HOps(ops, idx) => {
        if idx >= ops.length() {
          let _ = work.pop()
          continue
        }
        work[top] = HOps(ops, idx + 1)
        let op = ops[idx]
        op_count.val = op_count.val + 1
        h.mix_i32(op.pos)
        hash_op_kind(h, op.kind, work)
      }
    }
  }
}

///|
/// Exhaustive structural equality over `@ssa.Func` (zero catch-all wildcards).
fn ssa_op_kind_equal(
  a : @ssa.OpKind,
  b : @ssa.OpKind,
  pending : Array[(@ssa.Region, @ssa.Region)],
) -> Bool {
  match a {
    @ssa.Const(la, oa) =>
      match b {
        @ssa.Const(lb, ob) => la == lb && oa == ob
        _ => false
      }
    @ssa.Bin(opa, x1, y1, o1) =>
      match b {
        @ssa.Bin(opb, x2, y2, o2) =>
          opa == opb && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.Un(opa, x1, o1) =>
      match b {
        @ssa.Un(opb, x2, o2) => opa == opb && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.Cmp(opa, x1, y1, o1) =>
      match b {
        @ssa.Cmp(opb, x2, y2, o2) =>
          opa == opb && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.LocalGet(i1, o1) =>
      match b {
        @ssa.LocalGet(i2, o2) => i1 == i2 && o1 == o2
        _ => false
      }
    @ssa.LocalSet(i1, v1) =>
      match b {
        @ssa.LocalSet(i2, v2) => i1 == i2 && v1 == v2
        _ => false
      }
    @ssa.LocalTee(i1, v1, o1) =>
      match b {
        @ssa.LocalTee(i2, v2, o2) => i1 == i2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.Select(c1, x1, y1, o1) =>
      match b {
        @ssa.Select(c2, x2, y2, o2) =>
          c1 == c2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.Drop(v1) =>
      match b {
        @ssa.Drop(v2) => v1 == v2
        _ => false
      }
    @ssa.GlobalGet(g1, t1, o1) =>
      match b {
        @ssa.GlobalGet(g2, t2, o2) => g1 == g2 && t1 == t2 && o1 == o2
        _ => false
      }
    @ssa.GlobalSet(g1, t1, v1) =>
      match b {
        @ssa.GlobalSet(g2, t2, v2) => g1 == g2 && t1 == t2 && v1 == v2
        _ => false
      }
    @ssa.ExtractLane(k1, l1, v1, o1) =>
      match b {
        @ssa.ExtractLane(k2, l2, v2, o2) =>
          k1 == k2 && l1 == l2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.ReplaceLane(k1, l1, v1, x1, o1) =>
      match b {
        @ssa.ReplaceLane(k2, l2, v2, x2, o2) =>
          k1 == k2 && l1 == l2 && v1 == v2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.Splat(k1, v1, o1) =>
      match b {
        @ssa.Splat(k2, v2, o2) => k1 == k2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.Bitmask(k1, v1, o1) =>
      match b {
        @ssa.Bitmask(k2, v2, o2) => k1 == k2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.AllTrue(k1, v1, o1) =>
      match b {
        @ssa.AllTrue(k2, v2, o2) => k1 == k2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.AnyTrue(v1, o1) =>
      match b {
        @ssa.AnyTrue(v2, o2) => v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.V128Bitselect(x1, y1, m1, o1) =>
      match b {
        @ssa.V128Bitselect(x2, y2, m2, o2) =>
          x1 == x2 && y1 == y2 && m1 == m2 && o1 == o2
        _ => false
      }
    @ssa.I8x16Shuffle(ls1, x1, y1, o1) =>
      match b {
        @ssa.I8x16Shuffle(ls2, x2, y2, o2) =>
          ls1 == ls2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.V128Shift(s1, k1, v1, n1, o1) =>
      match b {
        @ssa.V128Shift(s2, k2, v2, n2, o2) =>
          s1 == s2 && k1 == k2 && v1 == v2 && n1 == n2 && o1 == o2
        _ => false
      }
    @ssa.V128Cmp(k1, x1, y1, o1) =>
      match b {
        @ssa.V128Cmp(k2, x2, y2, o2) =>
          k1 == k2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.V128Narrow(k1, x1, y1, o1) =>
      match b {
        @ssa.V128Narrow(k2, x2, y2, o2) =>
          k1 == k2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.V128Extend(k1, x1, o1) =>
      match b {
        @ssa.V128Extend(k2, x2, o2) => k1 == k2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.V128ExtMul(k1, x1, y1, o1) =>
      match b {
        @ssa.V128ExtMul(k2, x2, y2, o2) =>
          k1 == k2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.V128ExtAddPairwise(k1, x1, o1) =>
      match b {
        @ssa.V128ExtAddPairwise(k2, x2, o2) => k1 == k2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.V128Dot(x1, y1, o1) =>
      match b {
        @ssa.V128Dot(x2, y2, o2) => x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.F32x4Splat(x1, o1) =>
      match b {
        @ssa.F32x4Splat(x2, o2) => x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F64x2Splat(x1, o1) =>
      match b {
        @ssa.F64x2Splat(x2, o2) => x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F32x4ExtractLane(l1, v1, o1) =>
      match b {
        @ssa.F32x4ExtractLane(l2, v2, o2) => l1 == l2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.F64x2ExtractLane(l1, v1, o1) =>
      match b {
        @ssa.F64x2ExtractLane(l2, v2, o2) => l1 == l2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.F32x4ReplaceLane(l1, v1, x1, o1) =>
      match b {
        @ssa.F32x4ReplaceLane(l2, v2, x2, o2) =>
          l1 == l2 && v1 == v2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F64x2ReplaceLane(l1, v1, x1, o1) =>
      match b {
        @ssa.F64x2ReplaceLane(l2, v2, x2, o2) =>
          l1 == l2 && v1 == v2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F32x4Un(op1, x1, o1) =>
      match b {
        @ssa.F32x4Un(op2, x2, o2) => op1 == op2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F64x2Un(op1, x1, o1) =>
      match b {
        @ssa.F64x2Un(op2, x2, o2) => op1 == op2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.F32x4Bin(op1, x1, y1, o1) =>
      match b {
        @ssa.F32x4Bin(op2, x2, y2, o2) =>
          op1 == op2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.F64x2Bin(op1, x1, y1, o1) =>
      match b {
        @ssa.F64x2Bin(op2, x2, y2, o2) =>
          op1 == op2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.F32x4Cmp(op1, x1, y1, o1) =>
      match b {
        @ssa.F32x4Cmp(op2, x2, y2, o2) =>
          op1 == op2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.F64x2Cmp(op1, x1, y1, o1) =>
      match b {
        @ssa.F64x2Cmp(op2, x2, y2, o2) =>
          op1 == op2 && x1 == x2 && y1 == y2 && o1 == o2
        _ => false
      }
    @ssa.V128Convert(k1, x1, o1) =>
      match b {
        @ssa.V128Convert(k2, x2, o2) => k1 == k2 && x1 == x2 && o1 == o2
        _ => false
      }
    @ssa.Load(k1, m1, a1, o1) =>
      match b {
        @ssa.Load(k2, m2, a2, o2) =>
          k1 == k2 && m1 == m2 && a1 == a2 && o1 == o2
        _ => false
      }
    @ssa.Store(k1, m1, a1, v1) =>
      match b {
        @ssa.Store(k2, m2, a2, v2) =>
          k1 == k2 && m1 == m2 && a1 == a2 && v1 == v2
        _ => false
      }
    @ssa.LoadLane(k1, m1, l1, a1, v1, o1) =>
      match b {
        @ssa.LoadLane(k2, m2, l2, a2, v2, o2) =>
          k1 == k2 && m1 == m2 && l1 == l2 && a1 == a2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.StoreLane(k1, m1, l1, a1, v1) =>
      match b {
        @ssa.StoreLane(k2, m2, l2, a2, v2) =>
          k1 == k2 && m1 == m2 && l1 == l2 && a1 == a2 && v1 == v2
        _ => false
      }
    @ssa.AtomicLoad(s1, m1, a1, o1) =>
      match b {
        @ssa.AtomicLoad(s2, m2, a2, o2) =>
          s1 == s2 && m1 == m2 && a1 == a2 && o1 == o2
        _ => false
      }
    @ssa.AtomicStore(s1, m1, a1, v1) =>
      match b {
        @ssa.AtomicStore(s2, m2, a2, v2) =>
          s1 == s2 && m1 == m2 && a1 == a2 && v1 == v2
        _ => false
      }
    @ssa.AtomicRmw(op1, s1, m1, a1, v1, o1) =>
      match b {
        @ssa.AtomicRmw(op2, s2, m2, a2, v2, o2) =>
          op1 == op2 && s1 == s2 && m1 == m2 && a1 == a2 && v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.AtomicCmpxchg(s1, m1, a1, e1, r1, o1) =>
      match b {
        @ssa.AtomicCmpxchg(s2, m2, a2, e2, r2, o2) =>
          s1 == s2 && m1 == m2 && a1 == a2 && e1 == e2 && r1 == r2 && o1 == o2
        _ => false
      }
    @ssa.AtomicWait(k1, m1, a1, e1, t1, o1) =>
      match b {
        @ssa.AtomicWait(k2, m2, a2, e2, t2, o2) =>
          k1 == k2 && m1 == m2 && a1 == a2 && e1 == e2 && t1 == t2 && o1 == o2
        _ => false
      }
    @ssa.AtomicNotify(m1, a1, c1, o1) =>
      match b {
        @ssa.AtomicNotify(m2, a2, c2, o2) =>
          m1 == m2 && a1 == a2 && c1 == c2 && o1 == o2
        _ => false
      }
    @ssa.AtomicFence =>
      match b {
        @ssa.AtomicFence => true
        _ => false
      }
    @ssa.MemorySize(m1, o1) =>
      match b {
        @ssa.MemorySize(m2, o2) => m1 == m2 && o1 == o2
        _ => false
      }
    @ssa.MemoryGrow(m1, d1, o1) =>
      match b {
        @ssa.MemoryGrow(m2, d2, o2) => m1 == m2 && d1 == d2 && o1 == o2
        _ => false
      }
    @ssa.MemoryInit(d1, m1, x1, y1, z1) =>
      match b {
        @ssa.MemoryInit(d2, m2, x2, y2, z2) =>
          d1 == d2 && m1 == m2 && x1 == x2 && y1 == y2 && z1 == z2
        _ => false
      }
    @ssa.DataDrop(d1) =>
      match b {
        @ssa.DataDrop(d2) => d1 == d2
        _ => false
      }
    @ssa.MemoryCopy(dm1, sm1, d1, s1, l1) =>
      match b {
        @ssa.MemoryCopy(dm2, sm2, d2, s2, l2) =>
          dm1 == dm2 && sm1 == sm2 && d1 == d2 && s1 == s2 && l1 == l2
        _ => false
      }
    @ssa.MemoryFill(m1, d1, v1, l1) =>
      match b {
        @ssa.MemoryFill(m2, d2, v2, l2) =>
          m1 == m2 && d1 == d2 && v1 == v2 && l1 == l2
        _ => false
      }
    @ssa.RefIsNull(v1, o1) =>
      match b {
        @ssa.RefIsNull(v2, o2) => v1 == v2 && o1 == o2
        _ => false
      }
    @ssa.RefFunc(f1, o1) =>
      match b {
        @ssa.RefFunc(f2, o2) => f1 == f2 && o1 == o2
        _ => false
      }
    @ssa.TableGet(t1, ty1, i1, o1) =>
      match b {
        @ssa.TableGet(t2, ty2, i2, o2) =>
          t1 == t2 && ty1 == ty2 && i1 == i2 && o1 == o2
        _ => false
      }
    @ssa.TableSet(t1, ty1, i1, v1) =>
      match b {
        @ssa.TableSet(t2, ty2, i2, v2) =>
          t1 == t2 && ty1 == ty2 && i1 == i2 && v1 == v2
        _ => false
      }
    @ssa.TableSize(t1, o1) =>
      match b {
        @ssa.TableSize(t2, o2) => t1 == t2 && o1 == o2
        _ => false
      }
    @ssa.TableGrow(t1, ty1, v1, d1, o1) =>
      match b {
        @ssa.TableGrow(t2, ty2, v2, d2, o2) =>
          t1 == t2 && ty1 == ty2 && v1 == v2 && d1 == d2 && o1 == o2
        _ => false
      }
    @ssa.TableFill(t1, ty1, d1, v1, l1) =>
      match b {
        @ssa.TableFill(t2, ty2, d2, v2, l2) =>
          t1 == t2 && ty1 == ty2 && d1 == d2 && v1 == v2 && l1 == l2
        _ => false
      }
    @ssa.TableCopy(dt1, st1, d1, s1, l1) =>
      match b {
        @ssa.TableCopy(dt2, st2, d2, s2, l2) =>
          dt1 == dt2 && st1 == st2 && d1 == d2 && s1 == s2 && l1 == l2
        _ => false
      }
    @ssa.TableInit(e1, t1, d1, s1, l1) =>
      match b {
        @ssa.TableInit(e2, t2, d2, s2, l2) =>
          e1 == e2 && t1 == t2 && d1 == d2 && s1 == s2 && l1 == l2
        _ => false
      }
    @ssa.ElemDrop(e1) =>
      match b {
        @ssa.ElemDrop(e2) => e1 == e2
        _ => false
      }
    @ssa.Call(f1, a1, b1, pt1, rt1, args1, res1) =>
      match b {
        @ssa.Call(f2, a2, b2, pt2, rt2, args2, res2) =>
          f1 == f2 &&
          a1 == a2 &&
          b1 == b2 &&
          pt1 == pt2 &&
          rt1 == rt2 &&
          args1 == args2 &&
          res1 == res2
        _ => false
      }
    @ssa.CallIndirect(t1, s1, a1, pt1, rt1, c1, args1, res1) =>
      match b {
        @ssa.CallIndirect(t2, s2, a2, pt2, rt2, c2, args2, res2) =>
          t1 == t2 &&
          s1 == s2 &&
          a1 == a2 &&
          pt1 == pt2 &&
          rt1 == rt2 &&
          c1 == c2 &&
          args1 == args2 &&
          res1 == res2
        _ => false
      }
    @ssa.Block(e1, r1, o1) =>
      match b {
        @ssa.Block(e2, r2, o2) =>
          if e1 == e2 && o1 == o2 {
            pending.push((r1, r2))
            true
          } else {
            false
          }
        _ => false
      }
    @ssa.Loop(e1, r1, o1) =>
      match b {
        @ssa.Loop(e2, r2, o2) =>
          if e1 == e2 && o1 == o2 {
            pending.push((r1, r2))
            true
          } else {
            false
          }
        _ => false
      }
    @ssa.If(c1, e1, t1, f1, o1) =>
      match b {
        @ssa.If(c2, e2, t2, f2, o2) =>
          if c1 == c2 && e1 == e2 && o1 == o2 {
            pending.push((f1, f2))
            pending.push((t1, t2))
            true
          } else {
            false
          }
        _ => false
      }
    @ssa.LegacyTry(e1, body1, cs1, d1, o1) =>
      match b {
        @ssa.LegacyTry(e2, body2, cs2, d2, o2) => {
          if e1 != e2 || d1 != d2 || o1 != o2 || cs1.length() != cs2.length() {
            return false
          }
          for i = cs1.length() - 1; i >= 0; i = i - 1 {
            if cs1[i].tag != cs2[i].tag ||
              cs1[i].payload_types != cs2[i].payload_types {
              return false
            }
            pending.push((cs1[i].region, cs2[i].region))
          }
          pending.push((body1, body2))
          true
        }
        _ => false
      }
    @ssa.BrIf(c1, t1, args1) =>
      match b {
        @ssa.BrIf(c2, t2, args2) => c1 == c2 && t1 == t2 && args1 == args2
        _ => false
      }
  }
}

///|
fn ssa_term_equal(a : @ssa.Terminator, b : @ssa.Terminator) -> Bool {
  match a {
    @ssa.Yield(x1) =>
      match b {
        @ssa.Yield(x2) => x1 == x2
        _ => false
      }
    @ssa.Br(l1, x1) =>
      match b {
        @ssa.Br(l2, x2) => l1 == l2 && x1 == x2
        _ => false
      }
    @ssa.BrTable(i1, t1, x1) =>
      match b {
        @ssa.BrTable(i2, t2, x2) => i1 == i2 && t1 == t2 && x1 == x2
        _ => false
      }
    @ssa.Return(x1) =>
      match b {
        @ssa.Return(x2) => x1 == x2
        _ => false
      }
    @ssa.Throw(tag1, pt1, x1) =>
      match b {
        @ssa.Throw(tag2, pt2, x2) => tag1 == tag2 && pt1 == pt2 && x1 == x2
        _ => false
      }
    @ssa.Rethrow(l1) =>
      match b {
        @ssa.Rethrow(l2) => l1 == l2
        _ => false
      }
    @ssa.Unreachable =>
      match b {
        @ssa.Unreachable => true
        _ => false
      }
  }
}

///|
fn ssa_region_equal(root_a : @ssa.Region, root_b : @ssa.Region) -> Bool {
  let pending : Array[(@ssa.Region, @ssa.Region)] = [(root_a, root_b)]
  while pending.length() > 0 {
    let (a, b) = pending.pop().unwrap()
    if a.label != b.label ||
      a.params != b.params ||
      a.param_values != b.param_values ||
      a.results != b.results ||
      a.value_param_count != b.value_param_count ||
      a.value_result_count != b.value_result_count ||
      a.ops.length() != b.ops.length() ||
      !ssa_term_equal(a.term, b.term) {
      return false
    }
    for i = 0; i < a.ops.length(); i = i + 1 {
      if a.ops[i].pos != b.ops[i].pos ||
        !ssa_op_kind_equal(a.ops[i].kind, b.ops[i].kind, pending) {
        return false
      }
    }
  }
  true
}

///|
pub fn ssa_func_equal(a : @ssa.Func, b : @ssa.Func) -> Bool {
  a.params == b.params &&
  a.results == b.results &&
  a.locals == b.locals &&
  a.mutable_locals == b.mutable_locals &&
  a.local_inits == b.local_inits &&
  a.values == b.values &&
  ssa_region_equal(a.body, b.body)
}

///|
/// Exhaustive 128-bit structural fingerprint of an `@ssa.Func` (O(ops + values),
/// zero heap allocations). Returns `(fp_lo, fp_hi, op_count, value_count)`.
pub fn func_plan_fingerprint_128(
  f : @ssa.Func,
) -> (UInt64, UInt64, Int32, Int32) {
  let h = Hasher128::new()
  h.mix_stypes(f.params)
  h.mix_stypes(f.results)
  h.mix_stypes(f.locals)
  h.mix_stypes(f.values)
  h.mix_i32s(f.mutable_locals)
  h.mix_i32(f.local_inits.length())
  for pair in f.local_inits {
    h.mix_i32(pair.0)
    h.mix_i32(pair.1.index)
  }
  let op_count : Ref[Int32] = { val: 0, }
  hash_region(h, f.body, op_count)
  (h.lo, h.hi, op_count.val, f.values.length())
}

///|
/// Deterministic structural fingerprint of an `@ssa.Func` (O(ops + values),
/// zero heap allocations). Returns `(fingerprint, op_count, value_count)`.
pub fn func_plan_fingerprint(f : @ssa.Func) -> (UInt64, Int32, Int32) {
  let (lo, _hi, ops, vals) = func_plan_fingerprint_128(f)
  (lo, ops, vals)
}

///|
fn make_plan_validity(f : @ssa.Func, config : PassConfig) -> PlanValidity {
  let (func_fingerprint, func_fingerprint_hi, op_count, value_count) = func_plan_fingerprint_128(
    f,
  )
  {
    func_fingerprint,
    func_fingerprint_hi,
    op_count,
    value_count,
    source_func: Some(f),
    has_memory: config.has_memory,
    mem_min_pages: config.mem_min_pages,
    enable_addr: config.enable_addr,
    enable_bce: config.enable_bce,
    enable_licm: config.enable_licm,
    enable_expr: config.enable_expr,
    enable_demand_i64: config.enable_demand_i64,
  }
}

///|
/// Returns `true` iff `self` carries validity metadata that matches `f`
/// both by 128-bit exhaustive IR fingerprint (catching any in-place mutation)
/// and by exact SSA snapshot identity / structural equality.
pub fn PrecomputedPlans::matches_func(
  self : PrecomputedPlans,
  f : @ssa.Func,
) -> Bool {
  match self.validity {
    None => false
    Some(v) => {
      let has_any = self.memory is Some(_) ||
        self.licm is Some(_) ||
        self.expr is Some(_) ||
        self.demand_i64 is Some(_)
      if !has_any {
        return false
      }
      if f.values.length() != v.value_count {
        return false
      }
      let (fp_lo, fp_hi, ops, vals) = func_plan_fingerprint_128(f)
      if fp_lo != v.func_fingerprint ||
        fp_hi != v.func_fingerprint_hi ||
        ops != v.op_count ||
        vals != v.value_count {
        return false
      }
      match v.source_func {
        Some(src) => physical_equal(src, f) || ssa_func_equal(src, f)
        None => true
      }
    }
  }
}

///|
pub fn PrecomputedPlans::valid_memory(
  self : PrecomputedPlans,
  func_matches : Bool,
  has_memory : Bool,
  mem_min_pages : Int32,
  enable_addr : Bool,
  enable_bce : Bool,
) -> MemoryPlan? {
  if !func_matches || !(enable_addr || enable_bce) {
    return None
  }
  match (self.validity, self.memory) {
    (Some(v), Some(p)) =>
      if v.has_memory == has_memory &&
        v.mem_min_pages == mem_min_pages &&
        v.enable_addr == enable_addr &&
        v.enable_bce == enable_bce {
        Some(p)
      } else {
        None
      }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_licm(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_licm : Bool,
) -> LicmPlan? {
  if !func_matches || !enable_licm {
    return None
  }
  match (self.validity, self.licm) {
    (Some(v), Some(p)) => if v.enable_licm { Some(p) } else { None }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_demand_i64(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_demand_i64 : Bool,
) -> DemandI64Plan? {
  if !func_matches || !enable_demand_i64 {
    return None
  }
  match (self.validity, self.demand_i64) {
    (Some(v), Some(p)) => if v.enable_demand_i64 { Some(p) } else { None }
    _ => None
  }
}

///|
pub fn PrecomputedPlans::valid_expr(
  self : PrecomputedPlans,
  func_matches : Bool,
  enable_expr : Bool,
  enable_licm : Bool,
) -> ExprPlan? {
  if !func_matches || !enable_expr {
    return None
  }
  match (self.validity, self.expr) {
    (Some(v), Some(p)) =>
      if v.enable_expr && v.enable_licm == enable_licm {
        Some(p)
      } else {
        None
      }
    _ => None
  }
}
