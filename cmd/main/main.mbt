///|
#borrow(path)
extern "C" fn w2m_read_file(path : Bytes) -> Bytes = "w2m_read_file"

///|
#borrow(path, data)
extern "C" fn w2m_write_file(path : Bytes, data : Bytes) -> Int32 = "w2m_write_file"

///|
#borrow(path)
extern "C" fn w2m_file_open(path : Bytes) -> Int64 = "w2m_file_open"

///|
#borrow(s)
extern "C" fn w2m_file_write_str(handle : Int64, s : String) -> Int32 = "w2m_file_write_str"

///|
extern "C" fn w2m_file_close(handle : Int64) -> Int32 = "w2m_file_close"

///|
extern "C" fn w2m_monotonic_ns() -> Int64 = "w2m_monotonic_ns"

///|
#borrow(data)
extern "C" fn w2m_write_stderr(data : Bytes, len : Int32) -> Int32 = "w2m_write_stderr"

///|
fn str_to_utf8(s : String) -> Bytes {
  let out : Array[Byte] = Array(capacity=s.length())
  for ch in s {
    let cp = ch.to_int()
    if cp < 0x80 {
      out.push(cp.to_byte())
    } else if cp < 0x800 {
      out.push((0xC0 | (cp >> 6)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else if cp < 0x10000 {
      out.push((0xE0 | (cp >> 12)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (cp >> 18)).to_byte())
      out.push((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
fn write_str_utf8_stream(handle : Int64, s : String) -> Int32 {
  w2m_file_write_str(handle, s)
}

///|
fn write_text_file_stream(path : String, s : String) -> Int32 {
  let handle = w2m_file_open(str_to_utf8(path))
  if handle == 0L {
    return -1
  }
  let rc = write_str_utf8_stream(handle, s)
  let crc = w2m_file_close(handle)
  if rc != 0 {
    return rc
  }
  crc
}

///|
fn parse_int_or(s : String, fallback : Int32) -> Int32 {
  let mut acc = 0
  let mut ok = false
  for ch in s {
    if ch >= '0' && ch <= '9' {
      acc = acc * 10 + (ch.to_int() - '0'.to_int())
      ok = true
    } else {
      return fallback
    }
  }
  if ok {
    acc
  } else {
    fallback
  }
}

///|
fn push_csv(dst : Array[String], raw : String) -> Unit {
  let sb = StringBuilder(capacity=raw.length())
  for ch in raw {
    if ch == ',' {
      let item = sb.to_string()
      if item.length() > 0 {
        dst.push(item)
      }
      sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  let last = sb.to_string()
  if last.length() > 0 {
    dst.push(last)
  }
}

///|
fn print_usage() -> Unit {
  println(
    "Usage: unwasm <input.wasm> <out_dir> [mod_name] [chunk_size] [options]",
  )
  println("Options:")
  println("  --mod-name <name>         Generated MoonBit module name")
  println(
    "  --chunk-size <n>          Functions per chunk package (default: 250)",
  )
  println(
    "  --override <name[,name]>  Allow overriding Wasm func by name/export (supports * wildcards)",
  )
  println(
    "  --drop-overridden         Drop generated bodies of overridden funcs",
  )
  println(
    "  --fast-memory             Elide bounds checks & mem_addr for trusted workloads",
  )
  println("  --inline-data             Inline all data segments (no data.bin)")
  println(
    "  --data-threshold <bytes>  External data.bin threshold (default: 65536)",
  )
  println("  --no-dce                  Disable dead code elimination")
  println("  --no-inline               Disable small-function pre-SSA inlining")
  println(
    "  --no-icall-promote        Disable static indirect-call promotion on immutable tables",
  )
  println(
    "  --icall-promote           Enable static indirect-call promotion (default)",
  )
  println(
    "  --simd <mode>             SIMD mode: auto (default), scalar, native",
  )
  println(
    "  --ssa-simplify <spec>     SSA passes: omitted = legacy15 + loop-guard,loop-unroll-adaptive (BASE default); all = legacy15; none; or explicit list incl. opt-in demand-i64,sroa,loop-guard,loop-unroll2,loop-unroll4,loop-unroll-adaptive",
  )
  println(
    "  --verify-each-pass        Verify the SSA IR after every simplify pass (slow, debug)",
  )
  println(
    "  --dump-ssa <path>         Write the deterministic Structured SSA IR dump",
  )
  println(
    "  --max-control-depth <n>   Override max Wasm control nesting depth (default: 256)",
  )
  println(
    "  --profile-phases          Emit compiler phase timing JSON to stderr",
  )
  println(
    "  --profile-phases-out <p>  Write compiler phase timing JSON to file <p>",
  )
  println(
    "  --jobs, -j <n|auto>       Parallel chunk workers (default: auto; 1 = single-process)",
  )
}

///|
/// 簡約パス・解析の規則名。root 側の契約（`ssa_simplify_all_rules`）と同期する。
/// Phase 5 の R01-R05 + Phase 9 の constprop / cse / dce / range + Phase 10 の
/// load-fwd / store-elim / licm / addr / bce + Phase 11 の expr の固定順。
fn ssa_simplify_rule_names() -> Array[String] {
  [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ]
}

///|
fn ssa_simplify_rule_known(rule : String) -> Bool {
  match rule {
    "r01"
    | "r02"
    | "r03"
    | "r04"
    | "r05"
    | "constprop"
    | "cse"
    | "dce"
    | "range"
    | "load-fwd"
    | "store-elim"
    | "licm"
    | "addr"
    | "bce"
    | "expr"
    | "loop-guard"
    | "loop-unroll2"
    | "loop-unroll4"
    | "loop-unroll-adaptive"
    | "demand-i64"
    | "sroa" => true
    _ => false
  }
}

///|
/// BASE 既定の counted-loop 動作（guard 付き適応アンロール）。`all` と
/// `--ssa-simplify` 未指定のときに legacy 15 規則へ追加する。個別の loop-*
/// 実験設定では legacy 15 規則を明示列挙してから必要な規則だけを足す。
fn ssa_simplify_default_loop_rules(holder : Array[String]) -> Unit {
  for rule in ["loop-guard", "loop-unroll-adaptive"] {
    if !holder.contains(rule) {
      holder.push(rule)
    }
  }
}

///|
/// `--ssa-simplify none|all|r01,r02,...` の値を解析する。
/// 未知の規則名は明示エラー（黙って無視しない）。重複は先勝ちで除去する。
fn set_ssa_simplify_checked(value : String, holder : Array[String]) -> Bool {
  if value == "none" {
    holder.clear()
    return true
  }
  holder.clear()
  if value == "all" {
    for rule in ssa_simplify_rule_names() {
      holder.push(rule)
    }
    return true
  }
  let items : Array[String] = []
  push_csv(items, value)
  if items.length() == 0 {
    println(
      "error: --ssa-simplify requires none, all, or a comma-separated list of r01..r05, constprop, cse, dce, range, load-fwd, store-elim, licm, addr, bce, expr, demand-i64, sroa, loop-guard, loop-unroll2, loop-unroll4, loop-unroll-adaptive",
    )
    return false
  }
  for item in items {
    if item == "all" {
      for rule in ssa_simplify_rule_names() {
        let mut seen = false
        for existing in holder {
          if existing == rule {
            seen = true
          }
        }
        if !seen {
          holder.push(rule)
        }
      }
      continue
    }
    if !ssa_simplify_rule_known(item) {
      println(
        "error: unknown --ssa-simplify rule '\{item}' (expected r01..r05, constprop, cse, dce, range, load-fwd, store-elim, licm, addr, bce, expr, demand-i64, sroa, loop-guard, loop-unroll2, loop-unroll4, loop-unroll-adaptive, all, or none)",
      )
      return false
    }
    let mut duplicate = false
    for seen in holder {
      if seen == item {
        duplicate = true
      }
    }
    if !duplicate {
      holder.push(item)
    }
  }
  true
}

///|
/// パス別適用回数を r01..expr の固定順（0 含む）で整形する。
/// 統計に現れない規則（適用 0）も 0 として表示し、CLI の観測を決定論にする。
fn ssa_simplify_summary(list : Array[(String, Int32)]) -> String {
  let parts : Array[String] = []
  let extras : Array[String] = []
  for rule in ssa_simplify_rule_names() {
    let mut count = 0
    for pair in list {
      let (key, n) = pair
      if key == rule {
        count = n
      }
    }
    parts.push(rule + "=" + count.to_string())
  }
  for pair in list {
    let (key, count) = pair
    if count > 0 &&
      !ssa_simplify_rule_names().contains(key) &&
      !extras.contains(key) {
      extras.push(key)
    }
  }
  extras.sort_by(fn(a, b) { a.compare(b) })
  for key in extras {
    let mut count = 0
    for pair in list {
      if pair.0 == key {
        count = pair.1
      }
    }
    parts.push(key + "=" + count.to_string())
  }
  let sb = StringBuilder()
  for i = 0; i < parts.length(); i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    sb.write_string(parts[i])
  }
  sb.to_string()
}

///|
/// 不適用理由を `key=count` の昇順で整形する（件数 > 0 のみ）。
fn ssa_rejected_summary(list : Array[(String, Int32)]) -> String {
  let keys : Array[String] = []
  for pair in list {
    let (key, count) = pair
    if count > 0 && !keys.contains(key) {
      keys.push(key)
    }
  }
  keys.sort_by(fn(a, b) { a.compare(b) })
  let sb = StringBuilder()
  for i = 0; i < keys.length(); i = i + 1 {
    if i > 0 {
      sb.write_char(',')
    }
    let key = keys[i]
    let mut count = 0
    for pair in list {
      if pair.0 == key {
        count = pair.1
      }
    }
    sb.write_string(key + "=" + count.to_string())
  }
  sb.to_string()
}

///|
fn parse_simd_mode(value : String) -> @w2m.SimdMode? {
  match value {
    "native" => Some(@w2m.SimdMode::Native)
    "auto" => Some(@w2m.SimdMode::Auto)
    "scalar" => Some(@w2m.SimdMode::Scalar)
    _ => None
  }
}

///|
fn main {
  let args = @env.args()
  let positional : Array[String] = []
  let mut mod_name_opt : String? = None
  let mut chunk_size_opt : Int32? = None
  let mut external_data_threshold : Int32 = 65536
  let mut enable_dce = true
  let mut cli_parse_error = false
  let mut help_requested = false
  let ssa_simplify_ref : Array[String] = []
  let mut explicit_simplify = false
  let mut verify_each_pass = false
  let mut dump_ssa_path : String? = None
  let override_funcs : Array[String] = []
  let mut drop_overridden_bodies = false
  let mut fast_memory = false
  let mut enable_inline = true
  let mut enable_icall_promote = true
  let mut simd_mode : @w2m.SimdMode = @w2m.SimdMode::Auto
  let mut max_control_depth : Int32 = 256
  let mut profile_phases = false
  let mut profile_phases_out : String? = None
  let mut jobs : Int32 = 0 // 0 = auto, >= 1 = explicit worker count

  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      help_requested = true
    } else if a == "--override" {
      if i + 1 >= args.length() {
        println("error: --override requires a value")
        cli_parse_error = true
      } else {
        i += 1
        push_csv(override_funcs, args[i])
      }
    } else if a == "--drop-overridden" {
      drop_overridden_bodies = true
    } else if a == "--fast-memory" {
      fast_memory = true
    } else if a == "--inline-data" {
      external_data_threshold = 2147483647
    } else if a == "--data-threshold" {
      if i + 1 >= args.length() {
        println("error: --data-threshold requires a value")
        cli_parse_error = true
      } else {
        i += 1
        external_data_threshold = parse_int_or(args[i], 65536)
      }
    } else if a == "--no-dce" {
      enable_dce = false
    } else if a == "--no-inline" {
      enable_inline = false
    } else if a == "--inline" {
      enable_inline = true
    } else if a == "--no-icall-promote" {
      enable_icall_promote = false
    } else if a == "--icall-promote" {
      enable_icall_promote = true
    } else if a == "--simd" {
      if i + 1 >= args.length() {
        println("error: --simd requires a value")
        cli_parse_error = true
      } else {
        i += 1
        match parse_simd_mode(args[i]) {
          Some(mode) => simd_mode = mode
          None => {
            println(
              "error: unknown --simd mode '\{args[i]}' (expected native, auto, or scalar)",
            )
            cli_parse_error = true
          }
        }
      }
    } else if a.has_prefix("--simd=") {
      let val = a[7:].to_owned()
      match parse_simd_mode(val) {
        Some(mode) => simd_mode = mode
        None => {
          println(
            "error: unknown --simd mode '\{val}' (expected native, auto, or scalar)",
          )
          cli_parse_error = true
        }
      }
    } else if a == "--mod-name" {
      if i + 1 >= args.length() {
        println("error: --mod-name requires a value")
        cli_parse_error = true
      } else {
        i += 1
        mod_name_opt = Some(args[i])
      }
    } else if a == "--chunk-size" {
      if i + 1 >= args.length() {
        println("error: --chunk-size requires a value")
        cli_parse_error = true
      } else {
        i += 1
        chunk_size_opt = Some(parse_int_or(args[i], 250))
      }
    } else if a == "--ssa-simplify" {
      if i + 1 >= args.length() {
        println("error: --ssa-simplify requires a value")
        cli_parse_error = true
      } else {
        i += 1
        explicit_simplify = true
        if !set_ssa_simplify_checked(args[i], ssa_simplify_ref) {
          cli_parse_error = true
        }
      }
    } else if a.has_prefix("--ssa-simplify=") {
      explicit_simplify = true
      if !set_ssa_simplify_checked(a[15:].to_owned(), ssa_simplify_ref) {
        cli_parse_error = true
      }
    } else if a == "--verify-each-pass" {
      verify_each_pass = true
    } else if a == "--profile-phases" {
      profile_phases = true
    } else if a == "--profile-phases-out" {
      if i + 1 >= args.length() {
        println("error: --profile-phases-out requires a file path")
        cli_parse_error = true
      } else {
        i += 1
        profile_phases = true
        profile_phases_out = Some(args[i])
      }
    } else if a == "--max-control-depth" {
      if i + 1 >= args.length() {
        println("error: --max-control-depth requires a positive integer")
        cli_parse_error = true
      } else {
        i += 1
        let parsed = parse_int_or(args[i], -1)
        if parsed <= 0 {
          println("error: --max-control-depth must be > 0, got: \{args[i]}")
          cli_parse_error = true
        } else {
          max_control_depth = parsed
        }
      }
    } else if a == "--dump-ssa" {
      if i + 1 >= args.length() {
        println("error: --dump-ssa requires a value")
        cli_parse_error = true
      } else {
        i += 1
        dump_ssa_path = Some(args[i])
      }
    } else if a == "--jobs" || a == "-j" {
      if i + 1 >= args.length() {
        println("error: \{a} requires a positive integer or 'auto'")
        cli_parse_error = true
      } else {
        i += 1
        let val = args[i]
        if val == "auto" {
          jobs = 0
        } else {
          let parsed = parse_int_or(val, -1)
          if parsed < 0 {
            println("error: \{a} must be >= 0 or 'auto', got: \{val}")
            cli_parse_error = true
          } else {
            jobs = parsed
          }
        }
      }
    } else if a.has_prefix("--jobs=") {
      let val = a[7:].to_owned()
      if val == "auto" {
        jobs = 0
      } else {
        let parsed = parse_int_or(val, -1)
        if parsed < 0 {
          println("error: --jobs must be >= 0 or 'auto', got: \{val}")
          cli_parse_error = true
        } else {
          jobs = parsed
        }
      }
    } else if a.has_prefix("--") {
      println("error: unknown option \{a}")
      cli_parse_error = true
    } else {
      positional.push(a)
    }
    i += 1
  }

  // Phase 13/14/19: --ssa-simplify 未指定なら legacy 15 規則 +
  // BASE 互換の既定 loop 規則（loop-guard / loop-unroll-adaptive）。
  if !explicit_simplify {
    for rule in ssa_simplify_rule_names() {
      ssa_simplify_ref.push(rule)
    }
    ssa_simplify_default_loop_rules(ssa_simplify_ref)
  }

  // 解析エラーは引数順序に依存させず、--help よりエラーを優先する。
  if cli_parse_error {
    print_usage()
    @env.exit(1)
  }
  if help_requested {
    print_usage()
    return
  }

  if positional.length() < 2 {
    print_usage()
    return
  }
  let in_path = positional[0]
  let out_dir = positional[1]
  let mod_name = match mod_name_opt {
    Some(n) => n
    None => if positional.length() >= 3 { positional[2] } else { "unwasm/gen" }
  }
  let chunk_size = match chunk_size_opt {
    Some(n) => n
    None =>
      if positional.length() >= 4 {
        parse_int_or(positional[3], 250)
      } else {
        250
      }
  }

  let raw = w2m_read_file(str_to_utf8(in_path))
  if raw.length() == 0 {
    println("error: failed to read \{in_path}")
    return
  }
  println("Read \{in_path} (\{raw.length()} bytes)")

  let dump_handle : Ref[Int64] = { val: 0L, }
  try {
    let t_dec0 = if profile_phases { w2m_monotonic_ns() } else { 0L }
    let m = @w2m.decode(raw)
    let t_dec1 = if profile_phases { w2m_monotonic_ns() } else { 0L }
    let decode_ns = t_dec1 - t_dec0
    println("Decoded: \{@w2m.summarize(m)}")
    let cfg : @w2m.TranspileConfig = {
      mod_name,
      chunk_size,
      external_data_threshold,
      enable_dce,
      override_funcs,
      drop_overridden_bodies,
      fast_memory,
      enable_inline,
      enable_icall_promote,
      simd_mode,
    }
    let ssa_opts : @w2m.SsaOptions = {
      simplify: ssa_simplify_ref.copy(),
      verify_each_pass,
    }
    let file_count_ref : Ref[Int32] = { val: 0, }
    let mut data_bin_bytes = 0
    match dump_ssa_path {
      Some(path) => {
        let h = w2m_file_open(str_to_utf8(path))
        if h == 0L {
          println("error: failed to open SSA dump \{path}")
          @env.exit(1)
        }
        dump_handle.val = h
      }
      None => ()
    }
    let emit_ssa_dump : ((String) -> Unit raise @w2m.TranspileError)? = if dump_handle.val !=
      0L {
      Some(fn(chunk) raise @w2m.TranspileError {
        let rc = write_str_utf8_stream(dump_handle.val, chunk)
        if rc != 0 {
          raise @w2m.TranspileError("failed to write SSA dump chunk (rc=\{rc})")
        }
      })
    } else {
      None
    }
    let emit_file = fn(f : @w2m.GeneratedFile) raise @w2m.TranspileError {
      let full = out_dir + "/" + f.path
      let rc = write_text_file_stream(full, f.content)
      if rc != 0 {
        raise @w2m.TranspileError("failed to write \{full} (rc=\{rc})")
      }
      file_count_ref.val += 1
    }
    let emit_data_bin = fn(db : Bytes) raise @w2m.TranspileError {
      let full = out_dir + "/data.bin"
      let rc = w2m_write_file(str_to_utf8(full), db)
      if rc != 0 {
        raise @w2m.TranspileError("failed to write \{full} (rc=\{rc})")
      }
      data_bin_bytes = db.length()
    }
    let profile_now_ns : (() -> Int64)? = if profile_phases {
      Some(fn() { w2m_monotonic_ns() })
    } else {
      None
    }
    let emit_profile_json : ((String) -> Unit raise @w2m.TranspileError)? = if profile_phases {
      Some(fn(json_str) raise @w2m.TranspileError {
        let full_json = "{\"decode_ns\":\{decode_ns},\"wasm_bytes\":\{raw.length()},\"transpile\":\{json_str}}\n"
        match profile_phases_out {
          Some(p) => {
            let rc = write_text_file_stream(p, full_json)
            if rc != 0 {
              raise @w2m.TranspileError(
                "failed to write profile JSON to \{p} (rc=\{rc})",
              )
            }
          }
          None => {
            let b = str_to_utf8(full_json)
            let _ = w2m_write_stderr(b, b.length())
          }
        }
      })
    } else {
      None
    }
    let parallel_chunk_runner : ((
      Array[Int32],
      (Int32) -> String raise @w2m.TranspileError,
    ) -> Array[String] raise @w2m.TranspileError)? = if jobs == 1 ||
      dump_ssa_path is Some(_) ||
      w2m_fork_supported() == 0 {
      None
    } else {
      let cpu_count = w2m_cpu_count()
      let num_defined_funcs = m.codes.length()
      Some(fn(
        weights : Array[Int32],
        run_one : (Int32) -> String raise @w2m.TranspileError,
      ) raise @w2m.TranspileError {
        let eff = resolve_worker_count(
          jobs,
          weights.length(),
          num_defined_funcs,
          cpu_count,
        )
        if eff <= 1 {
          let out : Array[String] = []
          for c = 0; c < weights.length(); c = c + 1 {
            out.push(run_one(c))
          }
          out
        } else {
          run_chunks_forked(out_dir, eff, weights, run_one, file_count_ref)
        }
      })
    }
    let stats = @w2m.transpile_with_ssa_stream(
      m,
      cfg,
      ssa_opts,
      emit_file,
      emit_data_bin,
      emit_ssa_dump~,
      max_control_depth~,
      profile_now_ns~,
      emit_profile_json~,
      parallel_chunk_runner~,
    )
    if dump_handle.val != 0L {
      let crc = w2m_file_close(dump_handle.val)
      dump_handle.val = 0L
      if crc != 0 {
        println("error: failed to close SSA dump (rc=\{crc})")
        @env.exit(1)
      }
    }
    if data_bin_bytes > 0 {
      println("Wrote data.bin (\{data_bin_bytes} bytes)")
    }
    let rejected_summary = ssa_rejected_summary(stats.ssa_simplify_rejected)
    let rejected_suffix = if rejected_summary.length() > 0 {
      ", ssa_rejected=[\{rejected_summary}]"
    } else {
      ""
    }
    println(
      "Generated \{file_count_ref.val} files in \{out_dir} (chunks=\{stats.num_chunks}, live_funcs=\{stats.num_defined_funcs}, dropped_funcs=\{stats.num_dropped_funcs}, overridden=\{stats.num_overridden_funcs}, sigs=\{stats.num_canonical_sigs}, direct_calls=\{stats.direct_intra_chunk_calls}, indirect_calls=\{stats.indirect_cross_chunk_calls}, icall_promoted=\{stats.icall_promoted_sites}, icall_inlined=\{stats.icall_inlined_after_promotion}, ssa_funcs=\{stats.ssa_functions}, ssa_simplify=[\{ssa_simplify_summary(stats.ssa_simplify_applied)}]\{rejected_suffix})",
    )
  } catch {
    e => {
      if dump_handle.val != 0L {
        let _ = w2m_file_close(dump_handle.val)
        dump_handle.val = 0L
      }
      println("error: \{e}")
      @env.exit(1)
    }
  }
}
