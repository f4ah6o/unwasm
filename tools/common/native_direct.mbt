///|
/// Native cross-chunk direct call planner (`tools/build_split_native --direct-cross-chunk`,
/// inspired by Two-level namespaces from arXiv:2612.23814).
///
/// Rewrites cross-chunk `(rt.fn_sig_<S>[<K>])(rt, ...)` call sites in each chunk
/// into direct `#borrow(rt) extern "C"` calls `w2m_f_<idx>(rt, ...)` for
/// non-overridden, C-ABI-scalar-eligible defined functions, while exporting only
/// the actually referenced symbols from each target chunk.

///|
#derive(Debug)
pub(all) struct DirectCrossChunkPlan {
  rewritten_chunks : Map[String, String]
  extra_exports : Map[String, Array[String]]
  devirtualized_calls : Int32
  exported_symbols : Int32
}

///|
pub fn is_c_abi_scalar_type(ty : String) -> Bool {
  let t = trim_ascii(ty)
  t == "Unit" ||
  t == "Int" ||
  t == "Int64" ||
  t == "Float" ||
  t == "Double" ||
  t == "UInt" ||
  t == "UInt64" ||
  t == "Bool"
}

///|
/// Return true if a chunk function's signature can be safely passed across
/// `#borrow(rt) extern "C"` without boxing/tuples/V128.
pub fn is_c_abi_eligible_func(cf : ChunkFunc) -> Bool {
  if cf.raises || !is_c_abi_scalar_type(cf.ret_type) {
    return false
  }
  let chars = cf.params.to_array()
  let n = chars.length()
  let mut i = 0
  let mut idx = 0
  while i < n {
    let start = i
    while i < n && chars[i] != ',' {
      i += 1
    }
    let seg = trim_ascii(slice_chars(chars, start, i))
    if seg.length() > 0 {
      let sc = seg.to_array()
      let mut colon = -1
      for k = 0; k < sc.length(); k = k + 1 {
        if sc[k] == ':' {
          colon = k
          break
        }
      }
      if colon < 0 {
        return false
      }
      let ptype = trim_ascii(slice_chars(sc, colon + 1, sc.length()))
      if idx == 0 {
        if ptype != "@rt.Runtime" {
          return false
        }
      } else if !is_c_abi_scalar_type(ptype) {
        return false
      }
      idx += 1
    }
    i += 1
  }
  idx >= 1
}

///|
priv struct SlotTarget {
  chunk : String
  func : ChunkFunc
}

///|
/// Parse `rt.fn_sig_<S>[<K>] = f_<idx>` lines inside a chunk's `register_chunk`
/// and return `(sig, slot, func_name)` tuples.
fn parse_chunk_reg_slots(funcs_mbt : String) -> Array[(String, String, String)] {
  let out : Array[(String, String, String)] = []
  let lines = split_lines(funcs_mbt)
  let mut in_reg = false
  for line in lines {
    if line.has_prefix("pub fn register_chunk(rt : @rt.Runtime)") {
      in_reg = true
      continue
    }
    if !in_reg {
      continue
    }
    if line == "}" {
      break
    }
    let t = trim_ascii(line)
    if !t.has_prefix("rt.fn_sig_") {
      continue
    }
    let chars = t.to_array()
    let n = chars.length()
    let mut j = 10
    while j < n && is_digit(chars[j]) {
      j += 1
    }
    if j == 10 || j >= n || chars[j] != '[' {
      continue
    }
    let sig = slice_chars(chars, 3, j)
    let slot_start = j + 1
    j += 1
    while j < n && is_digit(chars[j]) {
      j += 1
    }
    if j == slot_start || j >= n || chars[j] != ']' {
      continue
    }
    let slot = slice_chars(chars, slot_start, j)
    j += 1
    while j < n && (chars[j] == ' ' || chars[j] == '\t') {
      j += 1
    }
    if j >= n || chars[j] != '=' {
      continue
    }
    j += 1
    while j < n && (chars[j] == ' ' || chars[j] == '\t') {
      j += 1
    }
    let fname = trim_ascii(slice_chars(chars, j, n))
    if fname.has_prefix("f_") {
      out.push((sig, slot, fname))
    }
  }
  out
}

///|
/// Collect all `fn_sig_<S>:<K>` slots that are overridden in `boot/register.mbt`
/// or marked `is_ov == true` in `w2m_meta.json`.
pub fn collect_override_slots(
  orig_reg_mbt : String,
  meta_json : String?,
) -> Map[String, Bool] {
  let overridden : Map[String, Bool] = Map([])
  // 1. Scan boot/register.mbt for `Some(f) => rt.fn_sig_<S>[<K>] = f`
  for line in split_lines(orig_reg_mbt) {
    let t = trim_ascii(line)
    if t.has_prefix("Some(f) => rt.fn_sig_") {
      let chars = t.to_array()
      let n = chars.length()
      // "Some(f) => rt." is 14 chars; "fn_sig_" starts at 14
      let mut j = 21
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > 21 && j < n && chars[j] == '[' {
        let sig = slice_chars(chars, 14, j)
        let slot_start = j + 1
        j += 1
        while j < n && is_digit(chars[j]) {
          j += 1
        }
        if j > slot_start && j < n && chars[j] == ']' {
          let slot = slice_chars(chars, slot_start, j)
          overridden["\{sig}:\{slot}"] = true
        }
      }
    }
  }
  // 2. Also check w2m_meta.json chunkAssigns[i][5] (is_ov)
  match meta_json {
    Some(s) => {
      let parsed : Json? = Some(@json.parse(s)) catch { _ => None }
      match parsed {
        Some(Object(root)) =>
          match root.get("chunkAssigns") {
            Some(Array(items)) =>
              for item in items {
                match item {
                  Array(arr) =>
                    if arr.length() >= 6 {
                      match (arr[0], arr[1], arr[5]) {
                        (String(sig), Number(slot, ..), True) =>
                          overridden["\{sig}:\{slot.to_int()}"] = true
                        _ => ()
                      }
                    }
                  _ => ()
                }
              }
            _ => ()
          }
        _ => ()
      }
    }
    None => ()
  }
  overridden
}

///|
/// Rewrite `(rt.fn_sig_<S>[<K>])(rt` call sites on a single line of MoonBit code.
fn rewrite_line_cross_chunk(
  line : String,
  cur_chunk : String,
  slot_targets : Map[String, SlotTarget],
  used_targets : Map[String, SlotTarget],
) -> (String, Int32) {
  let trimmed = trim_ascii(line)
  if trimmed.has_prefix("//") {
    return (line, 0)
  }
  if !line.contains("(rt.fn_sig_") {
    return (line, 0)
  }
  let chars = line.to_array()
  let n = chars.length()
  let sb = StringBuilder(capacity=n + 32)
  let mut i = 0
  let mut count = 0
  while i < n {
    // Match `(rt.fn_sig_<S>[<K>])(rt` followed by `)` or `,`
    if i + 11 < n &&
      chars[i] == '(' &&
      chars[i + 1] == 'r' &&
      chars[i + 2] == 't' &&
      chars[i + 3] == '.' &&
      chars[i + 4] == 'f' &&
      chars[i + 5] == 'n' &&
      chars[i + 6] == '_' &&
      chars[i + 7] == 's' &&
      chars[i + 8] == 'i' &&
      chars[i + 9] == 'g' &&
      chars[i + 10] == '_' {
      let sig_start = i + 4
      let mut j = i + 11
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > i + 11 && j < n && chars[j] == '[' {
        let sig = slice_chars(chars, sig_start, j)
        let slot_start = j + 1
        j += 1
        while j < n && is_digit(chars[j]) {
          j += 1
        }
        if j > slot_start &&
          j + 4 < n &&
          chars[j] == ']' &&
          chars[j + 1] == ')' &&
          chars[j + 2] == '(' &&
          chars[j + 3] == 'r' &&
          chars[j + 4] == 't' &&
          (j + 5 == n || chars[j + 5] == ')' || chars[j + 5] == ',') {
          let slot = slice_chars(chars, slot_start, j)
          let key = "\{sig}:\{slot}"
          match slot_targets.get(key) {
            Some(target) =>
              if target.chunk != cur_chunk {
                sb.write_string("w2m_\{target.func.name}(rt")
                used_targets[target.func.name] = target
                count += 1
                i = j + 5
                continue
              }
            None => ()
          }
        }
      }
    }
    sb.write_char(chars[i])
    i += 1
  }
  (sb.to_string(), count)
}

///|
/// Plan native cross-chunk direct calls across all chunks.
pub fn plan_direct_cross_chunk(
  chunk_names : Array[String],
  chunk_srcs : Map[String, String],
  orig_reg_mbt : String,
  meta_json : String?,
) -> DirectCrossChunkPlan {
  let sorted_chunks = chunk_names.copy()
  sorted_chunks.sort_by(fn(a, b) { a.compare(b) })
  let overridden = collect_override_slots(orig_reg_mbt, meta_json)

  // Step 1: Index all eligible ChunkFuncs by (chunk, func_name) and by (sig:slot)
  let func_by_name : Map[String, (String, ChunkFunc)] = Map([])
  let slot_targets : Map[String, SlotTarget] = Map([])

  for cname in sorted_chunks {
    match chunk_srcs.get(cname) {
      Some(src) => {
        let funcs = parse_chunk_funcs(src)
        let local_map : Map[String, ChunkFunc] = Map([])
        for cf in funcs {
          local_map[cf.name] = cf
          func_by_name[cf.name] = (cname, cf)
        }
        // Large modules (>= 64 funcs): slots come from `register_chunk(rt)`
        for item in parse_chunk_reg_slots(src) {
          let (sig, slot, fname) = item
          let key = "\{sig}:\{slot}"
          if !overridden.contains(key) {
            match local_map.get(fname) {
              Some(cf) =>
                if is_c_abi_eligible_func(cf) {
                  slot_targets[key] = { chunk: cname, func: cf, }
                }
              None => ()
            }
          }
        }
      }
      None => ()
    }
  }

  // Small modules (< 64 funcs): slots come from `boot/register.mbt`
  for a in parse_register_assigns(orig_reg_mbt) {
    let (sig, slot, cname, fname) = a
    let key = "\{sig}:\{slot}"
    if !overridden.contains(key) && !slot_targets.contains(key) {
      match func_by_name.get(fname) {
        Some((owner, cf)) =>
          if owner == cname && is_c_abi_eligible_func(cf) {
            slot_targets[key] = { chunk: cname, func: cf, }
          }
        None => ()
      }
    }
  }

  // Step 2: Rewrite each chunk that has cross-chunk calls to eligible targets
  let rewritten_chunks : Map[String, String] = Map([])
  let exports_by_chunk_set : Map[String, Map[String, Bool]] = Map([])
  let mut total_devirt = 0

  for cname in sorted_chunks {
    match chunk_srcs.get(cname) {
      Some(src) => {
        let used_targets : Map[String, SlotTarget] = Map([])
        let lines = split_lines(src)
        let out_lines : Array[String] = Array(capacity=lines.length())
        let mut chunk_count = 0
        let mut in_reg = false
        for line in lines {
          if line.has_prefix("pub fn register_chunk(rt : @rt.Runtime)") {
            in_reg = true
            out_lines.push(line)
            continue
          }
          if in_reg {
            if line == "}" {
              in_reg = false
            }
            out_lines.push(line)
            continue
          }
          let (new_line, n_rep) = rewrite_line_cross_chunk(
            line, cname, slot_targets, used_targets,
          )
          chunk_count += n_rep
          out_lines.push(new_line)
        }
        if chunk_count > 0 {
          total_devirt += chunk_count
          let used_names : Array[String] = []
          used_targets.each(fn(fname, _) { used_names.push(fname) })
          used_names.sort_by(fn(a, b) { a.compare(b) })
          let header : Array[String] = []
          for fname in used_names {
            match used_targets.get(fname) {
              Some(t) => {
                header.push(
                  "///|\n#borrow(rt)\nextern \"C\" fn w2m_\{t.func.name}(\{t.func.params}) -> \{t.func.ret_type} = \"w2m_\{t.func.name}\"\n",
                )
                let eset = match exports_by_chunk_set.get(t.chunk) {
                  Some(m) => m
                  None => {
                    let m : Map[String, Bool] = Map([])
                    exports_by_chunk_set[t.chunk] = m
                    m
                  }
                }
                eset["\{t.func.name}:w2m_\{t.func.name}"] = true
              }
              None => ()
            }
          }
          let full = join_strings(header, "\n") +
            "\n" +
            join_strings(out_lines, "\n")
          rewritten_chunks[cname] = full
        }
      }
      None => ()
    }
  }

  let extra_exports : Map[String, Array[String]] = Map([])
  let mut total_exports = 0
  exports_by_chunk_set.each(fn(cname, eset) {
    let arr : Array[String] = []
    eset.each(fn(spec, _) { arr.push(spec) })
    arr.sort_by(fn(a, b) { a.compare(b) })
    total_exports += arr.length()
    extra_exports[cname] = arr
  })

  {
    rewritten_chunks,
    extra_exports,
    devirtualized_calls: total_devirt,
    exported_symbols: total_exports,
  }
}
