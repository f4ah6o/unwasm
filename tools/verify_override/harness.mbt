///|
pub(all) struct TargetFuncInfo {
  wasm_idx : Int32
  def_idx : Int32
  func_type : @w2m.FuncType
  display_name : String
}

///|
pub(all) struct OverrideSlot {
  field : String
  sig_id : String
  slot : String
}

///|
/// Inclusive domain constraint `[min, max]` with optional stride `step >= 1`
/// for differential test generation of parameter `param_idx`.
#derive(Debug, Eq)
pub(all) struct ArgRange {
  param_idx : Int32
  min : Int64
  max : Int64
  step : Int64
}

///|
fn parse_i64_strict(s : String) -> Int64? {
  let chars = s.to_array()
  if chars.length() == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    idx = 1
  } else if chars[0] == '+' {
    idx = 1
  }
  if idx >= chars.length() {
    return None
  }
  let mut acc = 0L
  while idx < chars.length() {
    let ch = chars[idx]
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    idx += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
/// Parse `<param_idx>:<min>..<max>[:<step>]` into an `ArgRange`.
pub fn parse_arg_range(spec : String) -> ArgRange? {
  let chars = spec.to_array()
  let n = chars.length()
  let mut colon1 = -1
  for i = 0; i < n; i = i + 1 {
    if chars[i] == ':' {
      colon1 = i
      break
    }
  }
  if colon1 <= 0 {
    return None
  }
  let idx_i64 = match parse_i64_strict(@common.slice_chars(chars, 0, colon1)) {
    Some(v) => v
    None => return None
  }
  if idx_i64 < 0L || idx_i64 > 2147483647L {
    return None
  }
  let mut dots = -1
  for i = colon1 + 1; i + 1 < n; i = i + 1 {
    if chars[i] == '.' && chars[i + 1] == '.' {
      dots = i
      break
    }
  }
  if dots <= colon1 + 1 {
    return None
  }
  let min_val = match
    parse_i64_strict(@common.slice_chars(chars, colon1 + 1, dots)) {
    Some(v) => v
    None => return None
  }
  let mut colon2 = -1
  for i = dots + 2; i < n; i = i + 1 {
    if chars[i] == ':' {
      colon2 = i
      break
    }
  }
  let (max_str, step_str) = if colon2 == -1 {
    (@common.slice_chars(chars, dots + 2, n), "1")
  } else {
    (
      @common.slice_chars(chars, dots + 2, colon2),
      @common.slice_chars(chars, colon2 + 1, n),
    )
  }
  let max_val = match parse_i64_strict(max_str) {
    Some(v) => v
    None => return None
  }
  let step_val = match parse_i64_strict(step_str) {
    Some(v) => v
    None => return None
  }
  if min_val > max_val || step_val <= 0L {
    return None
  }
  Some({
    param_idx: idx_i64.to_int(),
    min: min_val,
    max: max_val,
    step: step_val,
  })
}

///|
fn find_arg_range(ranges : Array[ArgRange], idx : Int32) -> ArgRange? {
  let mut found : ArgRange? = None
  for r in ranges {
    if r.param_idx == idx {
      found = Some(r)
    }
  }
  found
}

///|
fn count_imported_funcs(m : @w2m.WasmModule) -> Int32 {
  let mut n = 0
  for imp in m.imports {
    match imp.desc {
      Func(_) => n += 1
      _ => ()
    }
  }
  n
}

///|
/// Resolve a target function by export name, name-section entry, or `f_<idx>`.
pub fn resolve_target_func(
  m : @w2m.WasmModule,
  target_name : String,
) -> TargetFuncInfo? {
  let num_imp = count_imported_funcs(m)
  let mut found_idx : Int32? = None
  for exp in m.exports {
    if exp.kind is Func && exp.name == target_name {
      found_idx = Some(exp.index)
      break
    }
  }
  if found_idx is None {
    m.func_names.each(fn(idx, name) {
      if name == target_name && found_idx is None {
        found_idx = Some(idx)
      }
    })
  }
  match found_idx {
    None => None
    Some(widx) => {
      let def_idx = widx - num_imp
      if def_idx < 0 || def_idx >= m.func_type_indices.length() {
        return None
      }
      let tidx = m.func_type_indices[def_idx]
      let ft = m.types[tidx]
      Some({
        wasm_idx: widx,
        def_idx,
        func_type: ft,
        display_name: target_name,
      })
    }
  }
}

///|
/// Extract `(field, sig_id, slot)` from `apply_overrides` in generated `boot/register.mbt`.
pub fn parse_override_slot(register_mbt : String) -> OverrideSlot? {
  let lines = @common.split_lines(register_mbt)
  let mut in_apply = false
  let mut cur_field : String? = None
  for line in lines {
    let t = @common.trim_ascii(line)
    if t.has_prefix("fn apply_overrides(") {
      in_apply = true
      continue
    }
    if !in_apply {
      continue
    }
    if t == "}" && cur_field is None {
      break
    }
    if t.has_prefix("match overrides.") {
      let chars = t.to_array()
      let start = 16 // len("match overrides.")
      let mut i = start
      while i < chars.length() && chars[i] != ' ' && chars[i] != '{' {
        i += 1
      }
      cur_field = Some(@common.slice_chars(chars, start, i))
      continue
    }
    if t.has_prefix("Some(f) => rt.fn_sig_") {
      match cur_field {
        Some(field) => {
          let chars = t.to_array()
          let sig_start = 21 // len("Some(f) => rt.fn_sig_")
          let mut j = sig_start
          while j < chars.length() && chars[j] != '[' {
            j += 1
          }
          let sig_id = @common.slice_chars(chars, sig_start, j)
          let slot_start = j + 1
          let mut k = slot_start
          while k < chars.length() && chars[k] != ']' {
            k += 1
          }
          let slot = @common.slice_chars(chars, slot_start, k)
          return Some({ field, sig_id, slot, })
        }
        None => ()
      }
    }
  }
  None
}

///|
fn vt_mbt(vt : @w2m.ValType) -> String {
  match vt {
    I32 => "Int"
    I64 => "Int64"
    F32 => "Float"
    F64 => "Double"
    _ => "Int"
  }
}

///|
fn emit_ret_eq_expr(
  results : Array[@w2m.ValType],
  lhs : String,
  rhs : String,
) -> String {
  match results.length() {
    0 => "true"
    1 =>
      match results[0] {
        F32 =>
          "(\{lhs}.reinterpret_as_int() == \{rhs}.reinterpret_as_int()) || (\{lhs}.is_nan() && \{rhs}.is_nan())"
        F64 =>
          "(\{lhs}.reinterpret_as_int64() == \{rhs}.reinterpret_as_int64()) || (\{lhs}.is_nan() && \{rhs}.is_nan())"
        _ => "\{lhs} == \{rhs}"
      }
    n => {
      let parts : Array[String] = []
      for i = 0; i < n; i = i + 1 {
        let l = "\{lhs}.\{i}"
        let r = "\{rhs}.\{i}"
        let cmp = match results[i] {
          F32 =>
            "((\{l}.reinterpret_as_int() == \{r}.reinterpret_as_int()) || (\{l}.is_nan() && \{r}.is_nan()))"
          F64 =>
            "((\{l}.reinterpret_as_int64() == \{r}.reinterpret_as_int64()) || (\{l}.is_nan() && \{r}.is_nan()))"
          _ => "(\{l} == \{r})"
        }
        parts.push(cmp)
      }
      @common.join_strings(parts, " && ")
    }
  }
}

///|
fn emit_arg_gen(
  vt : @w2m.ValType,
  idx : Int32,
  arg_ranges : Array[ArgRange],
) -> String {
  match find_arg_range(arg_ranges, idx) {
    Some(r) =>
      match vt {
        I32 =>
          "  let a_\{idx} = next_i64_range(rng, case_idx, \{r.min}L, \{r.max}L, \{r.step}L).to_int()\n"
        I64 =>
          "  let a_\{idx} = next_i64_range(rng, case_idx, \{r.min}L, \{r.max}L, \{r.step}L)\n"
        F32 =>
          "  let a_\{idx} = Float::from_int(next_i64_range(rng, case_idx, \{r.min}L, \{r.max}L, \{r.step}L).to_int())\n"
        F64 =>
          "  let a_\{idx} = next_i64_range(rng, case_idx, \{r.min}L, \{r.max}L, \{r.step}L).to_double()\n"
        _ =>
          "  let a_\{idx} = next_i64_range(rng, case_idx, \{r.min}L, \{r.max}L, \{r.step}L).to_int()\n"
      }
    None =>
      match vt {
        I32 => "  let a_\{idx} = next_i32(rng, case_idx, \{idx})\n"
        I64 => "  let a_\{idx} = next_i64(rng, case_idx, \{idx})\n"
        F32 => "  let a_\{idx} = next_f32(rng, case_idx, \{idx})\n"
        F64 => "  let a_\{idx} = next_f64(rng, case_idx, \{idx})\n"
        _ => "  let a_\{idx} = next_i32(rng, case_idx, \{idx})\n"
      }
  }
}

///|
/// Generate the Pure MoonBit differential equivalence test file (`verify/equiv_test.mbt`).
pub fn generate_diff_harness(
  info : TargetFuncInfo,
  slot : OverrideSlot,
  override_fn_name : String,
  num_cases : Int32,
  seed : UInt64,
  fuzz_mem_bytes : Int32,
  arg_ranges~ : Array[ArgRange] = [],
) -> String {
  let ft = info.func_type
  let sb = StringBuilder(capacity=4096)
  sb.write_string(
    (
      #|///|
      #|priv struct Rng {
      #|  mut state : UInt64
      #|}
      #|
      #|///|
      #|fn Rng::next_u64(self : Rng) -> UInt64 {
      #|  self.state = self.state + 0x9E3779B97F4A7C15UL
      #|  let mut z = self.state
      #|  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL
      #|  z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL
      #|  z ^ (z >> 31)
      #|}
      #|
      #|///|
      #|let corner_i32 : Array[Int] = [
      #|  0, 1, -1, 2, -2, 3, 7, 8, 15, 16, 31, 32, 63, 64, 127, 128, 255, 256,
      #|  1024, 65535, 65536, 2147483647, -2147483648,
      #|]
      #|
      #|///|
      #|let corner_i64 : Array[Int64] = [
      #|  0L, 1L, -1L, 2L, -2L, 7L, 16L, 255L, 65535L, 2147483647L, -2147483648L,
      #|  9223372036854775807L, -9223372036854775808L,
      #|]
      #|
      #|///|
      #|fn next_i32(rng : Rng, case_idx : Int, param_idx : Int) -> Int {
      #|  if case_idx < corner_i32.length() {
      #|    let idx = (case_idx + param_idx * 5) % corner_i32.length()
      #|    corner_i32[idx]
      #|  } else {
      #|    rng.next_u64().to_uint().reinterpret_as_int()
      #|  }
      #|}
      #|
      #|///|
      #|fn next_i64(rng : Rng, case_idx : Int, param_idx : Int) -> Int64 {
      #|  if case_idx < corner_i64.length() {
      #|    let idx = (case_idx + param_idx * 3) % corner_i64.length()
      #|    corner_i64[idx]
      #|  } else {
      #|    rng.next_u64().reinterpret_as_int64()
      #|  }
      #|}
      #|
      #|///|
      #|fn next_i64_range(
      #|  rng : Rng,
      #|  case_idx : Int,
      #|  lo : Int64,
      #|  hi : Int64,
      #|  step : Int64,
      #|) -> Int64 {
      #|  let span = (hi - lo).reinterpret_as_uint64()
      #|  let ustep = step.reinterpret_as_uint64()
      #|  let max_k = span / ustep
      #|  let k = match case_idx {
      #|    0 => 0UL
      #|    1 => max_k
      #|    2 => if max_k > 0UL { 1UL } else { 0UL }
      #|    3 => max_k >> 1
      #|    4 => if max_k > 1UL { max_k - 1UL } else { max_k }
      #|    _ => rng.next_u64() % (max_k + 1UL)
      #|  }
      #|  lo + (k * ustep).reinterpret_as_int64()
      #|}
      #|
      #|///|
      #|fn next_f32(rng : Rng, case_idx : Int, param_idx : Int) -> Float {
      #|  let v = next_i32(rng, case_idx, param_idx)
      #|  Float::from_int(v)
      #|}
      #|
      #|///|
      #|fn next_f64(rng : Rng, case_idx : Int, param_idx : Int) -> Double {
      #|  let v = next_i32(rng, case_idx, param_idx)
      #|  v.to_double()
      #|}
      #|
      #|///|
    ),
  )
  sb.write_string("\ntest \"override equivalence: \{info.display_name}\" {\n")
  sb.write_string("  let orig = @boot.Module::new()\n")
  sb.write_string(
    "  let ov = @boot.Module::new(overrides={ ..@rt.Overrides::none(), \{slot.field}: Some(\{override_fn_name}) })\n",
  )
  sb.write_string("  let init_snap = orig.snapshot()\n")
  sb.write_string("  let rng : Rng = { state: \{seed}UL }\n")
  sb.write_string("  let total_cases = \{num_cases}\n")
  sb.write_string(
    "  for case_idx = 0; case_idx < total_cases; case_idx = case_idx + 1 {\n",
  )
  sb.write_string("    orig.restore(init_snap)\n")
  sb.write_string("    ov.restore(init_snap)\n")
  if fuzz_mem_bytes > 0 {
    sb.write_string(
      "    let mem_n = if orig.rt.mem.data.length() < \{fuzz_mem_bytes} { orig.rt.mem.data.length() } else { \{fuzz_mem_bytes} }\n",
    )
    sb.write_string("    for mi = 0; mi < mem_n; mi = mi + 1 {\n")
    sb.write_string("      let b = (rng.next_u64() & 0xFFUL).to_byte()\n")
    sb.write_string("      orig.rt.mem.data[mi] = b\n")
    sb.write_string("      ov.rt.mem.data[mi] = b\n")
    sb.write_string("    }\n")
  }
  for i = 0; i < ft.params.length(); i = i + 1 {
    sb.write_string("  " + emit_arg_gen(ft.params[i], i, arg_ranges))
  }
  let arg_names : Array[String] = []
  for i = 0; i < ft.params.length(); i = i + 1 {
    arg_names.push("a_\{i}")
  }
  let args_suffix = if arg_names.length() > 0 {
    ", " + @common.join_strings(arg_names, ", ")
  } else {
    ""
  }
  if ft.results.length() == 0 {
    sb.write_string(
      "    (orig.rt.fn_sig_\{slot.sig_id}[\{slot.slot}])(orig.rt\{args_suffix})\n",
    )
    sb.write_string(
      "    (ov.rt.fn_sig_\{slot.sig_id}[\{slot.slot}])(ov.rt\{args_suffix})\n",
    )
  } else {
    sb.write_string(
      "    let res_orig = (orig.rt.fn_sig_\{slot.sig_id}[\{slot.slot}])(orig.rt\{args_suffix})\n",
    )
    sb.write_string(
      "    let res_ov = (ov.rt.fn_sig_\{slot.sig_id}[\{slot.slot}])(ov.rt\{args_suffix})\n",
    )
    let eq_expr = emit_ret_eq_expr(ft.results, "res_orig", "res_ov")
    sb.write_string("    if !(\{eq_expr}) {\n")
    sb.write_string(
      "      fail(\"RETURN MISMATCH at case \\{case_idx}: orig=\\{res_orig}, override=\\{res_ov}\")\n",
    )
    sb.write_string("    }\n")
  }
  sb.write_string("    let snap_orig = orig.snapshot().to_bytes()\n")
  sb.write_string("    let snap_ov = ov.snapshot().to_bytes()\n")
  sb.write_string("    if snap_orig != snap_ov {\n")
  sb.write_string(
    "      fail(\"STATE/MEMORY MISMATCH at case \\{case_idx} (linear memory or globals diverged)\")\n",
  )
  sb.write_string("    }\n")
  sb.write_string("  }\n")
  sb.write_string("}\n")
  sb.to_string()
}

///|
/// Generate the `verify/moon.pkg` file for the differential harness workspace.
pub fn generate_verify_pkg(mod_name : String) -> String {
  "import {\n  \"\{mod_name}/boot\" @boot,\n  \"\{mod_name}/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-29-37-60\"\n"
}

///|
/// Print the expected MoonBit signature of the override function for user guidance.
pub fn format_override_signature(
  ft : @w2m.FuncType,
  fn_name : String,
) -> String {
  let sb = StringBuilder(capacity=128)
  sb.write_string("fn \{fn_name}(rt : @rt.Runtime")
  for i = 0; i < ft.params.length(); i = i + 1 {
    sb.write_string(", p_\{i} : \{vt_mbt(ft.params[i])}")
  }
  sb.write_string(") -> ")
  match ft.results.length() {
    0 => sb.write_string("Unit")
    1 => sb.write_string(vt_mbt(ft.results[0]))
    n => {
      sb.write_char('(')
      for i = 0; i < n; i = i + 1 {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(vt_mbt(ft.results[i]))
      }
      sb.write_char(')')
    }
  }
  sb.to_string()
}
