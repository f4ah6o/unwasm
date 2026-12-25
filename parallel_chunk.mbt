///|
/// Phase 25-F: Parallel chunk emission helpers (pure MoonBit, target-independent).
/// Computes deterministic per-chunk work weights for LPT scheduling and
/// serializes/merges per-chunk `SsaBuildStats` and `PhaseProfiler` data across
/// worker processes without losing determinism.

///|
fn count_instrs_rec(instrs : Array[Instr]) -> Int32 {
  let stack : Array[Array[Instr]] = [instrs]
  let mut total = 0
  while stack.length() > 0 {
    let cur = stack.unsafe_pop()
    total += cur.length()
    for ins in cur {
      match ins {
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(then_b)
          if else_b.length() > 0 {
            stack.push(else_b)
          }
        }
        LegacyTry(_, try_b, catches, _) => {
          stack.push(try_b)
          for c in catches {
            stack.push(c.body)
          }
        }
        _ => ()
      }
    }
  }
  total
}

///|
fn compute_chunk_weights(m : WasmModule, plan : ModulePlan) -> Array[Int32] {
  let weights : Array[Int32] = Array::make(plan.num_chunks, 0)
  let num_live = plan.reachable_def_indices.length()
  for c = 0; c < plan.num_chunks; c = c + 1 {
    let start_i = c * plan.chunk_size
    let end_i = if start_i + plan.chunk_size < num_live {
      start_i + plan.chunk_size
    } else {
      num_live
    }
    let mut w = 0
    for k = start_i; k < end_i; k = k + 1 {
      let def_i = plan.reachable_def_indices[k]
      if def_i >= 0 && def_i < m.codes.length() {
        let b = m.codes[def_i]
        let n = count_instrs_rec(b.body) + b.locals.length() + 1
        // Saturate to avoid Int32 overflow on extreme modules
        if w > 1000000000 - n {
          w = 1000000000
        } else {
          w += n
        }
      }
    }
    weights[c] = w
  }
  weights
}

///|
fn parse_i32_field(s : String) -> Int32 raise TranspileError {
  let mut neg = false
  let mut start = 0
  if s.length() == 0 {
    raise TranspileError("parallel worker: empty i32 field")
  }
  let bytes = s.to_array()
  if bytes[0] == '-' {
    neg = true
    start = 1
  }
  let mut acc : Int64 = 0L
  for i = start; i < bytes.length(); i = i + 1 {
    let ch = bytes[i]
    if ch < '0' || ch > '9' {
      raise TranspileError("parallel worker: invalid i32 field '\{s}'")
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
  }
  if neg {
    (-acc).to_int()
  } else {
    acc.to_int()
  }
}

///|
fn parse_i64_field(s : String) -> Int64 raise TranspileError {
  let mut neg = false
  let mut start = 0
  if s.length() == 0 {
    raise TranspileError("parallel worker: empty i64 field")
  }
  let bytes = s.to_array()
  if bytes[0] == '-' {
    neg = true
    start = 1
  }
  let mut acc : Int64 = 0L
  for i = start; i < bytes.length(); i = i + 1 {
    let ch = bytes[i]
    if ch < '0' || ch > '9' {
      raise TranspileError("parallel worker: invalid i64 field '\{s}'")
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
  }
  if neg {
    -acc
  } else {
    acc
  }
}

///|
fn split_tab_fields(line : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder(capacity=line.length())
  for ch in line {
    if ch == '\t' {
      out.push(sb.to_string())
      sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  out.push(sb.to_string())
  out
}

///|
fn serialize_chunk_worker_result(
  ssa_stats : SsaBuildStats,
  prof : PhaseProfiler,
) -> String {
  let sb = StringBuilder(capacity=512)
  // Line 0: SsaBuildStats scalar counters
  sb.write_string(
    "S\t\{ssa_stats.functions}\t\{ssa_stats.direct_intra_chunk_calls}\t\{ssa_stats.indirect_cross_chunk_calls}\t\{ssa_stats.icall_promoted_sites}\t\{ssa_stats.icall_inlined_after_promotion}\n",
  )
  // Op counts (deterministic sorted order)
  for pair in ssa_stats.op_count_list() {
    sb.write_string("O\t\{pair.0}\t\{pair.1}\n")
  }
  // Simplify applied
  for pair in ssa_stats.simplify_applied_list() {
    sb.write_string("A\t\{pair.0}\t\{pair.1}\n")
  }
  // Simplify rejected
  for pair in ssa_stats.simplify_rejected_list() {
    sb.write_string("R\t\{pair.0}\t\{pair.1}\n")
  }
  // Profiler counters (if enabled)
  if prof.enabled {
    sb.write_string(
      "P\t\{prof.icall_promote_ns}\t\{prof.inline_ns}\t\{prof.ssa_build_ns}\t\{prof.ssa_verify_ns}\t\{prof.ssa_simplify_ns}\t\{prof.lower_ns}\t\{prof.print_ns}\t\{prof.chunk_finalize_ns}\t\{prof.total_ssa_values_pre}\t\{prof.total_ssa_values_post}\t\{prof.total_src_bytes}\n",
    )
    for e in prof.top_funcs {
      sb.write_string(
        "F\t\{e.fidx}\t\{e.mbt_name}\t\{e.chunk_id}\t\{e.total_ns}\t\{e.ssa_build_ns}\t\{e.ssa_simplify_ns}\t\{e.lower_ns}\t\{e.print_ns}\t\{e.values_post}\t\{e.src_bytes}\n",
      )
    }
  }
  // Optional SSA dump at the very end (everything after "D\n")
  let dump_str = ssa_stats.dump.to_string()
  if dump_str.length() > 0 {
    sb.write_string("D\n")
    sb.write_string(dump_str)
  } else {
    sb.write_string("E\n")
  }
  sb.to_string()
}

///|
fn merge_map_count(
  dst : Map[String, Int32],
  key : String,
  delta : Int32,
) -> Unit {
  match dst.get(key) {
    Some(prev) => dst[key] = prev + delta
    None => dst[key] = delta
  }
}

///|
fn deserialize_and_merge_chunk_worker_result(
  payload : String,
  dst_ssa : SsaBuildStats,
  dst_prof : PhaseProfiler,
) -> Unit raise TranspileError {
  let chars = payload.to_array()
  let n = chars.length()
  let mut pos = 0
  while pos < n {
    // Find end of line
    let mut eol = pos
    while eol < n && chars[eol] != '\n' {
      eol += 1
    }
    let line_sb = StringBuilder(capacity=eol - pos)
    for i = pos; i < eol; i = i + 1 {
      line_sb.write_char(chars[i])
    }
    let line = line_sb.to_string()
    pos = if eol < n { eol + 1 } else { n }
    if line == "E" {
      break
    }
    if line == "D" {
      if pos < n && dst_ssa.emit_dump {
        let dump_sb = StringBuilder(capacity=n - pos)
        for i = pos; i < n; i = i + 1 {
          dump_sb.write_char(chars[i])
        }
        dst_ssa.write_dump_str(dump_sb.to_string())
      }
      break
    }
    let fields = split_tab_fields(line)
    if fields.length() == 0 {
      continue
    }
    match fields[0] {
      "S" => {
        if fields.length() != 6 {
          raise TranspileError("parallel worker: malformed S record")
        }
        dst_ssa.functions += parse_i32_field(fields[1])
        dst_ssa.direct_intra_chunk_calls += parse_i32_field(fields[2])
        dst_ssa.indirect_cross_chunk_calls += parse_i32_field(fields[3])
        dst_ssa.icall_promoted_sites += parse_i32_field(fields[4])
        dst_ssa.icall_inlined_after_promotion += parse_i32_field(fields[5])
      }
      "O" => {
        if fields.length() != 3 {
          raise TranspileError("parallel worker: malformed O record")
        }
        merge_map_count(
          dst_ssa.op_counts,
          fields[1],
          parse_i32_field(fields[2]),
        )
      }
      "A" => {
        if fields.length() != 3 {
          raise TranspileError("parallel worker: malformed A record")
        }
        merge_map_count(
          dst_ssa.simplify_applied,
          fields[1],
          parse_i32_field(fields[2]),
        )
      }
      "R" => {
        if fields.length() != 3 {
          raise TranspileError("parallel worker: malformed R record")
        }
        merge_map_count(
          dst_ssa.simplify_rejected,
          fields[1],
          parse_i32_field(fields[2]),
        )
      }
      "P" => {
        if fields.length() != 12 {
          raise TranspileError("parallel worker: malformed P record")
        }
        if dst_prof.enabled {
          dst_prof.icall_promote_ns += parse_i64_field(fields[1])
          dst_prof.inline_ns += parse_i64_field(fields[2])
          dst_prof.ssa_build_ns += parse_i64_field(fields[3])
          dst_prof.ssa_verify_ns += parse_i64_field(fields[4])
          dst_prof.ssa_simplify_ns += parse_i64_field(fields[5])
          dst_prof.lower_ns += parse_i64_field(fields[6])
          dst_prof.print_ns += parse_i64_field(fields[7])
          dst_prof.chunk_finalize_ns += parse_i64_field(fields[8])
          dst_prof.total_ssa_values_pre += parse_i64_field(fields[9])
          dst_prof.total_ssa_values_post += parse_i64_field(fields[10])
          dst_prof.total_src_bytes += parse_i64_field(fields[11])
        }
      }
      "F" => {
        if fields.length() != 11 {
          raise TranspileError("parallel worker: malformed F record")
        }
        if dst_prof.enabled {
          dst_prof.record_func({
            fidx: parse_i32_field(fields[1]),
            mbt_name: fields[2],
            chunk_id: parse_i32_field(fields[3]),
            total_ns: parse_i64_field(fields[4]),
            ssa_build_ns: parse_i64_field(fields[5]),
            ssa_simplify_ns: parse_i64_field(fields[6]),
            lower_ns: parse_i64_field(fields[7]),
            print_ns: parse_i64_field(fields[8]),
            values_post: parse_i32_field(fields[9]),
            src_bytes: parse_i32_field(fields[10]),
          })
        }
      }
      _ =>
        raise TranspileError(
          "parallel worker: unknown record tag '\{fields[0]}'",
        )
    }
  }
}
