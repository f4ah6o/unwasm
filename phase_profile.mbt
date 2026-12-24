///|
/// Opt-in compiler phase profiler (Phase 23).
/// Zero overhead when `enabled == false` (no timer calls or per-function records).
priv struct FuncProfileEntry {
  fidx : Int32
  mbt_name : String
  chunk_id : Int32
  total_ns : Int64
  ssa_build_ns : Int64
  ssa_simplify_ns : Int64
  lower_ns : Int64
  print_ns : Int64
  values_post : Int32
  src_bytes : Int32
}

///|
priv struct PhaseProfiler {
  enabled : Bool
  now_ns : () -> Int64
  mut validate_nesting_ns : Int64
  mut module_plan_ns : Int64
  mut validate_module_ns : Int64
  mut emit_rt_ns : Int64
  mut icall_promote_ns : Int64
  mut inline_ns : Int64
  mut ssa_build_ns : Int64
  mut ssa_verify_ns : Int64
  mut ssa_simplify_ns : Int64
  mut lower_ns : Int64
  mut print_ns : Int64
  mut chunk_finalize_ns : Int64
  mut boot_emit_ns : Int64
  mut data_bin_ns : Int64
  mut meta_json_ns : Int64
  mut total_ssa_values_pre : Int64
  mut total_ssa_values_post : Int64
  mut total_src_bytes : Int64
  top_funcs : Array[FuncProfileEntry]
  top_limit : Int32
}

///|
fn PhaseProfiler::disabled() -> PhaseProfiler {
  {
    enabled: false,
    now_ns: fn() { 0L },
    validate_nesting_ns: 0L,
    module_plan_ns: 0L,
    validate_module_ns: 0L,
    emit_rt_ns: 0L,
    icall_promote_ns: 0L,
    inline_ns: 0L,
    ssa_build_ns: 0L,
    ssa_verify_ns: 0L,
    ssa_simplify_ns: 0L,
    lower_ns: 0L,
    print_ns: 0L,
    chunk_finalize_ns: 0L,
    boot_emit_ns: 0L,
    data_bin_ns: 0L,
    meta_json_ns: 0L,
    total_ssa_values_pre: 0L,
    total_ssa_values_post: 0L,
    total_src_bytes: 0L,
    top_funcs: [],
    top_limit: 20,
  }
}

///|
fn PhaseProfiler::new(now_ns : () -> Int64) -> PhaseProfiler {
  { ..PhaseProfiler::disabled(), enabled: true, now_ns, }
}

///|
fn PhaseProfiler::now(self : PhaseProfiler) -> Int64 {
  if self.enabled {
    (self.now_ns)()
  } else {
    0L
  }
}

///|
fn PhaseProfiler::record_func(
  self : PhaseProfiler,
  entry : FuncProfileEntry,
) -> Unit {
  if !self.enabled {
    return
  }
  let n = self.top_funcs.length()
  if n < self.top_limit {
    self.top_funcs.push(entry)
    // Insertion sort descending by total_ns
    let mut i = n
    while i > 0 && self.top_funcs[i].total_ns > self.top_funcs[i - 1].total_ns {
      let tmp = self.top_funcs[i - 1]
      self.top_funcs[i - 1] = self.top_funcs[i]
      self.top_funcs[i] = tmp
      i -= 1
    }
  } else if n > 0 && entry.total_ns > self.top_funcs[n - 1].total_ns {
    self.top_funcs[n - 1] = entry
    let mut i = n - 1
    while i > 0 && self.top_funcs[i].total_ns > self.top_funcs[i - 1].total_ns {
      let tmp = self.top_funcs[i - 1]
      self.top_funcs[i - 1] = self.top_funcs[i]
      self.top_funcs[i] = tmp
      i -= 1
    }
  }
}

///|
fn PhaseProfiler::to_json(
  self : PhaseProfiler,
  stats : TranspileStats,
) -> String {
  let mut total_ops : Int64 = 0L
  for item in stats.ssa_op_counts {
    total_ops += item.1.to_int64()
  }
  let sb = StringBuilder(capacity=2048)
  sb.write_string("{\"schema\":\"unwasm-phase23-compiler-profile-v1\"")
  sb.write_string(",\"phases_ns\":{")
  sb.write_string("\"validate_nesting\":\{self.validate_nesting_ns}")
  sb.write_string(",\"module_plan\":\{self.module_plan_ns}")
  sb.write_string(",\"validate_module\":\{self.validate_module_ns}")
  sb.write_string(",\"emit_rt\":\{self.emit_rt_ns}")
  sb.write_string(",\"icall_promote\":\{self.icall_promote_ns}")
  sb.write_string(",\"inline\":\{self.inline_ns}")
  sb.write_string(",\"ssa_build\":\{self.ssa_build_ns}")
  sb.write_string(",\"ssa_verify\":\{self.ssa_verify_ns}")
  sb.write_string(",\"ssa_simplify\":\{self.ssa_simplify_ns}")
  sb.write_string(",\"lower\":\{self.lower_ns}")
  sb.write_string(",\"print\":\{self.print_ns}")
  sb.write_string(",\"chunk_finalize\":\{self.chunk_finalize_ns}")
  sb.write_string(",\"boot_emit\":\{self.boot_emit_ns}")
  sb.write_string(",\"data_bin\":\{self.data_bin_ns}")
  sb.write_string(",\"meta_json\":\{self.meta_json_ns}")
  sb.write_string("},\"counts\":{")
  sb.write_string("\"defined_funcs\":\{stats.num_defined_funcs}")
  sb.write_string(",\"dropped_funcs\":\{stats.num_dropped_funcs}")
  sb.write_string(",\"chunks\":\{stats.num_chunks}")
  sb.write_string(",\"canonical_sigs\":\{stats.num_canonical_sigs}")
  sb.write_string(",\"ssa_functions\":\{stats.ssa_functions}")
  sb.write_string(",\"ssa_ops\":\{total_ops}")
  sb.write_string(",\"ssa_values_pre\":\{self.total_ssa_values_pre}")
  sb.write_string(",\"ssa_values_post\":\{self.total_ssa_values_post}")
  sb.write_string(",\"generated_func_src_bytes\":\{self.total_src_bytes}")
  sb.write_string("},\"top_funcs\":[")
  for i = 0; i < self.top_funcs.length(); i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    let e = self.top_funcs[i]
    sb.write_string("{\"fidx\":\{e.fidx}")
    sb.write_string(",\"mbt_name\":\{json_escape_str(e.mbt_name)}")
    sb.write_string(",\"chunk_id\":\{e.chunk_id}")
    sb.write_string(",\"total_ns\":\{e.total_ns}")
    sb.write_string(",\"ssa_build_ns\":\{e.ssa_build_ns}")
    sb.write_string(",\"ssa_simplify_ns\":\{e.ssa_simplify_ns}")
    sb.write_string(",\"lower_ns\":\{e.lower_ns}")
    sb.write_string(",\"print_ns\":\{e.print_ns}")
    sb.write_string(",\"values_post\":\{e.values_post}")
    sb.write_string(",\"src_bytes\":\{e.src_bytes}}")
  }
  sb.write_string("]}")
  sb.to_string()
}
