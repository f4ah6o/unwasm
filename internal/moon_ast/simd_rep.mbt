///|
/// SIMD value representation chosen by Step 3 representation selection.
///
/// `RepI32x4` keeps four `Int` lane variables (raw 32-bit patterns),
/// `RepF32x4` four `Float` lanes, `RepF64x2` two `Double` lanes, and
/// `RepPacked` keeps the original packed `V128` variable and relies on the
/// existing `@simd` lowering. Cross-representation edges are converted
/// explicitly by the scalar printer.
#derive(Eq, Debug)
pub(all) enum SimdRep {
  RepI32x4
  RepF32x4
  RepF64x2
  RepPacked
}

///|
/// Number of scalar lanes held by a representation (word-level lanes).
pub fn SimdRep::lane_count(self : SimdRep) -> Int32 {
  match self {
    RepI32x4 | RepF32x4 | RepPacked => 4
    RepF64x2 => 2
  }
}

///|
/// Backward lane demand mask covering every lane of the representation.
pub fn SimdRep::full_mask(self : SimdRep) -> Int32 {
  match self {
    RepF64x2 => 0x3
    _ => 0xF
  }
}

///|
/// `true` when the representation is decomposed into typed scalar lanes.
pub fn SimdRep::is_typed(self : SimdRep) -> Bool {
  match self {
    RepI32x4 | RepF32x4 | RepF64x2 => true
    RepPacked => false
  }
}

///|
/// Deterministic plan produced by `internal/ssa_pass`'s `analyze_simd_rep`.
/// Lookups are provided both by SSA value/local index and by the deterministic
/// generated variable names (`v_<id>`, `p_<id>`, `l_<idx>`) used by the
/// scalar pretty-printer.
pub(all) struct SimdRepPlan {
  value_reps : Map[Int32, SimdRep]
  value_demands : Map[Int32, Int32]
  local_reps : Map[Int32, SimdRep]
  local_demands : Map[Int32, Int32]
  name_reps : Map[String, SimdRep]
  name_demands : Map[String, Int32]
}

///|
pub fn SimdRepPlan::empty() -> SimdRepPlan {
  {
    value_reps: Map([]),
    value_demands: Map([]),
    local_reps: Map([]),
    local_demands: Map([]),
    name_reps: Map([]),
    name_demands: Map([]),
  }
}

///|
/// Representation assigned to SSA value `index` (default `RepI32x4`).
pub fn SimdRepPlan::value_rep(self : SimdRepPlan, index : Int32) -> SimdRep {
  match self.value_reps.get(index) {
    Some(rep) => rep
    None => RepI32x4
  }
}

///|
/// Lane demand mask assigned to SSA value `index` (default all lanes).
pub fn SimdRepPlan::value_demand(self : SimdRepPlan, index : Int32) -> Int32 {
  match self.value_demands.get(index) {
    Some(mask) => mask
    None => 0xF
  }
}

///|
/// Representation assigned to Wasm local `idx` (default `RepI32x4`).
pub fn SimdRepPlan::local_rep(self : SimdRepPlan, idx : Int32) -> SimdRep {
  match self.local_reps.get(idx) {
    Some(rep) => rep
    None => RepI32x4
  }
}

///|
/// Lane demand mask assigned to Wasm local `idx` (default all lanes).
pub fn SimdRepPlan::local_demand(self : SimdRepPlan, idx : Int32) -> Int32 {
  match self.local_demands.get(idx) {
    Some(mask) => mask
    None => 0xF
  }
}

///|
/// Representation for a generated variable name, if the plan knows it.
pub fn SimdRepPlan::rep_of_name(self : SimdRepPlan, name : String) -> SimdRep? {
  self.name_reps.get(name)
}

///|
/// Demand mask for a generated variable name, if the plan knows it.
pub fn SimdRepPlan::demand_of_name(self : SimdRepPlan, name : String) -> Int32? {
  self.name_demands.get(name)
}
