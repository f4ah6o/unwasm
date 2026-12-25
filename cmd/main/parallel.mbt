///|
/// Phase 25-F: Process-based parallel chunk lowering & emission for `unwasm` CLI.
/// Uses POSIX `fork()` after decode + module_plan + validate_module so all
/// workers share the read-only `WasmModule` and `ModulePlan` via Linux COW pages
/// with zero per-worker decode cost and zero AST/plan serialization overhead.

///|
extern "C" fn w2m_cpu_count() -> Int32 = "w2m_cpu_count"

///|
extern "C" fn w2m_getpid() -> Int32 = "w2m_getpid"

///|
extern "C" fn w2m_fork_supported() -> Int32 = "w2m_fork_supported"

///|
extern "C" fn w2m_fork() -> Int32 = "w2m_fork"

///|
extern "C" fn w2m_exit_raw(code : Int32) -> Unit = "w2m_exit_raw"

///|
extern "C" fn w2m_waitpid(pid : Int32) -> Int32 = "w2m_waitpid"

///|
#borrow(path)
extern "C" fn w2m_remove_file(path : Bytes) -> Int32 = "w2m_remove_file"

///|
/// Auto-tuning threshold: below this many defined functions, single-process
/// execution avoids fork/IPC overhead completely.
let auto_parallel_func_threshold : Int32 = 500

///|
/// Resolve effective worker count from `--jobs` setting (`0` = auto, `>= 1` = explicit).
fn resolve_worker_count(
  jobs : Int32,
  num_chunks : Int32,
  num_defined_funcs : Int32,
  cpu_count : Int32,
) -> Int32 {
  if num_chunks < 2 {
    return 1
  }
  let target = if jobs <= 0 {
    // Auto mode: only parallelize above function-count threshold, capped at 4
    // to keep peak RSS predictable.
    if num_defined_funcs < auto_parallel_func_threshold {
      1
    } else if cpu_count > 4 {
      4
    } else if cpu_count < 1 {
      1
    } else {
      cpu_count
    }
  } else {
    jobs
  }
  if target > num_chunks {
    num_chunks
  } else if target < 1 {
    1
  } else {
    target
  }
}

///|
/// Deterministic Longest-Processing-Time (LPT) chunk scheduler.
/// Assigns heavier chunks first to the least-loaded worker, breaking ties by
/// chunk index / worker index so the schedule is 100% deterministic.
/// Each worker's chunk list is sorted ascending by chunk index.
fn schedule_chunks_lpt(
  weights : Array[Int32],
  num_workers : Int32,
) -> Array[Array[Int32]] {
  let w_count = if num_workers < 1 { 1 } else { num_workers }
  let buckets : Array[Array[Int32]] = []
  let loads : Array[Int64] = []
  for _w = 0; _w < w_count; _w = _w + 1 {
    buckets.push([])
    loads.push(0L)
  }
  let order : Array[(Int32, Int32)] = []
  for c = 0; c < weights.length(); c = c + 1 {
    order.push((c, weights[c]))
  }
  // Sort descending by weight, ascending by chunk index on ties.
  order.sort_by(fn(a, b) {
    if b.1 != a.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  for item in order {
    let (c, wt) = item
    let mut best_w = 0
    for w = 1; w < w_count; w = w + 1 {
      if loads[w] < loads[best_w] {
        best_w = w
      }
    }
    buckets[best_w].push(c)
    loads[best_w] += wt.to_int64()
  }
  for w = 0; w < w_count; w = w + 1 {
    buckets[w].sort_by(fn(a, b) { a.compare(b) })
  }
  buckets
}

///|
fn utf8_bytes_to_string(b : Bytes) -> String {
  let sb = StringBuilder(capacity=b.length())
  let n = b.length()
  let mut i = 0
  while i < n {
    let c0 = b[i].to_int()
    if c0 < 0x80 {
      sb.write_char(Int32::unsafe_to_char(c0))
      i += 1
    } else if (c0 & 0xE0) == 0xC0 && i + 1 < n {
      let c1 = b[i + 1].to_int()
      let cp = ((c0 & 0x1F) << 6) | (c1 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i += 2
    } else if (c0 & 0xF0) == 0xE0 && i + 2 < n {
      let c1 = b[i + 1].to_int()
      let c2 = b[i + 2].to_int()
      let cp = ((c0 & 0x0F) << 12) | ((c1 & 0x3F) << 6) | (c2 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i += 3
    } else if (c0 & 0xF8) == 0xF0 && i + 3 < n {
      let c1 = b[i + 1].to_int()
      let c2 = b[i + 2].to_int()
      let c3 = b[i + 3].to_int()
      let cp = ((c0 & 0x07) << 18) |
        ((c1 & 0x3F) << 12) |
        ((c2 & 0x3F) << 6) |
        (c3 & 0x3F)
      sb.write_char(Int32::unsafe_to_char(cp))
      i += 4
    } else {
      sb.write_char('\u{FFFD}')
      i += 1
    }
  }
  sb.to_string()
}

///|
/// Encode a worker's chunk results as length-prefixed records:
///   `<chunk_id> <file_count_delta> <payload_char_len>\n<payload>`
fn encode_worker_bundle(items : Array[(Int32, Int32, String)]) -> String {
  let sb = StringBuilder(capacity=4096)
  for item in items {
    let (cid, fcount, payload) = item
    sb.write_string("\{cid} \{fcount} \{payload.to_array().length()}\n")
    sb.write_string(payload)
  }
  sb.to_string()
}

///|
/// Decode a worker's bundle into `results[chunk_id] = payload` and accumulate
/// `file_count_ref`.
fn decode_worker_bundle(
  raw : String,
  results : Array[String],
  seen : Array[Bool],
  file_count_ref : Ref[Int32],
) -> Unit raise @w2m.TranspileError {
  let chars = raw.to_array()
  let n = chars.length()
  let mut pos = 0
  while pos < n {
    let mut eol = pos
    while eol < n && chars[eol] != '\n' {
      eol += 1
    }
    let header_sb = StringBuilder(capacity=eol - pos)
    for i = pos; i < eol; i = i + 1 {
      header_sb.write_char(chars[i])
    }
    let header = header_sb.to_string()
    pos = if eol < n { eol + 1 } else { n }
    // Parse "<cid> <fcount> <plen>"
    let parts : Array[String] = []
    let cur = StringBuilder()
    for ch in header {
      if ch == ' ' {
        parts.push(cur.to_string())
        cur.reset()
      } else {
        cur.write_char(ch)
      }
    }
    parts.push(cur.to_string())
    if parts.length() != 3 {
      raise @w2m.TranspileError(
        "parallel worker: malformed bundle header '\{header}'",
      )
    }
    let cid = parse_int_or(parts[0], -1)
    let fcount = parse_int_or(parts[1], -1)
    let plen = parse_int_or(parts[2], -1)
    if cid < 0 ||
      cid >= results.length() ||
      fcount < 0 ||
      plen < 0 ||
      pos + plen > n {
      raise @w2m.TranspileError(
        "parallel worker: invalid bundle header values '\{header}'",
      )
    }
    let payload_sb = StringBuilder(capacity=plen)
    for i = pos; i < pos + plen; i = i + 1 {
      payload_sb.write_char(chars[i])
    }
    pos += plen
    results[cid] = payload_sb.to_string()
    seen[cid] = true
    file_count_ref.val += fcount
  }
}

///|
/// Run chunk emission across `effective_workers` forked child processes.
fn run_chunks_forked(
  out_dir : String,
  effective_workers : Int32,
  chunk_weights : Array[Int32],
  run_one : (Int32) -> String raise @w2m.TranspileError,
  file_count_ref : Ref[Int32],
) -> Array[String] raise @w2m.TranspileError {
  let num_chunks = chunk_weights.length()
  let schedule = schedule_chunks_lpt(chunk_weights, effective_workers)
  let parent_pid = w2m_getpid()
  let pids : Array[Int32] = []
  let tmp_paths : Array[String] = []
  let err_paths : Array[String] = []

  for w = 0; w < schedule.length(); w = w + 1 {
    let chunks = schedule[w]
    if chunks.length() == 0 {
      continue
    }
    let tmp_path = "\{out_dir}/.unwasm_worker_\{parent_pid}_\{w}.tmp"
    let err_path = "\{out_dir}/.unwasm_worker_\{parent_pid}_\{w}.err"
    let pid = w2m_fork()
    if pid < 0 {
      // Fork failed (e.g. Windows or resource limit): wait for already-spawned
      // workers, clean up, and fall back to raising an error.
      for prev_pid in pids {
        let _ = w2m_waitpid(prev_pid)
      }
      for p in tmp_paths {
        let _ = w2m_remove_file(str_to_utf8(p))
      }
      for p in err_paths {
        let _ = w2m_remove_file(str_to_utf8(p))
      }
      raise @w2m.TranspileError("parallel worker: fork() failed")
    } else if pid == 0 {
      // Child worker process
      let items : Array[(Int32, Int32, String)] = []
      try {
        for c in chunks {
          let before_fc = file_count_ref.val
          let payload = run_one(c)
          let delta_fc = file_count_ref.val - before_fc
          items.push((c, delta_fc, payload))
        }
        let bundle = encode_worker_bundle(items)
        let rc = write_text_file_stream(tmp_path, bundle)
        if rc != 0 {
          let _ = write_text_file_stream(
            err_path,
            "failed to write worker bundle \{tmp_path} (rc=\{rc})",
          )
          w2m_exit_raw(1)
        }
        w2m_exit_raw(0)
      } catch {
        e => {
          let _ = write_text_file_stream(err_path, "\{e}")
          w2m_exit_raw(1)
        }
      }
    } else {
      pids.push(pid)
      tmp_paths.push(tmp_path)
      err_paths.push(err_path)
    }
  }

  // Parent waits for all workers
  let mut first_error : String? = None
  for idx = 0; idx < pids.length(); idx = idx + 1 {
    let status = w2m_waitpid(pids[idx])
    if status != 0 && first_error is None {
      let err_bytes = w2m_read_file(str_to_utf8(err_paths[idx]))
      if err_bytes.length() > 0 {
        first_error = Some(utf8_bytes_to_string(err_bytes))
      } else {
        first_error = Some(
          "parallel worker #\{idx} exited with status \{status}",
        )
      }
    }
  }

  // Always clean up error files
  for p in err_paths {
    let _ = w2m_remove_file(str_to_utf8(p))
  }

  match first_error {
    Some(msg) => {
      for p in tmp_paths {
        let _ = w2m_remove_file(str_to_utf8(p))
      }
      raise @w2m.TranspileError(msg)
    }
    None => ()
  }

  // Read and decode all worker bundles in deterministic order
  let results : Array[String] = Array::make(num_chunks, "")
  let seen : Array[Bool] = Array::make(num_chunks, false)
  for idx = 0; idx < tmp_paths.length(); idx = idx + 1 {
    let raw_bytes = w2m_read_file(str_to_utf8(tmp_paths[idx]))
    let _ = w2m_remove_file(str_to_utf8(tmp_paths[idx]))
    if raw_bytes.length() == 0 {
      for j = idx + 1; j < tmp_paths.length(); j = j + 1 {
        let _ = w2m_remove_file(str_to_utf8(tmp_paths[j]))
      }
      raise @w2m.TranspileError(
        "parallel worker #\{idx} produced empty result bundle",
      )
    }
    decode_worker_bundle(
      utf8_bytes_to_string(raw_bytes),
      results,
      seen,
      file_count_ref,
    )
  }

  for c = 0; c < num_chunks; c = c + 1 {
    if !seen[c] {
      raise @w2m.TranspileError(
        "parallel worker: missing result for chunk \{c}",
      )
    }
  }
  results
}
