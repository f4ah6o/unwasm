///|
#borrow(path)
extern "C" fn w2m_read_file(path : Bytes) -> Bytes = "w2m_read_file"

///|
#borrow(path, data)
extern "C" fn w2m_write_file(path : Bytes, data : Bytes) -> Int32 = "w2m_write_file"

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
    "Usage: wasm2moon <input.wasm> <out_dir> [mod_name] [chunk_size] [options]",
  )
  println("Options:")
  println("  --mod-name <name>         Generated MoonBit module name")
  println(
    "  --chunk-size <n>          Functions per chunk package (default: 250)",
  )
  println(
    "  --override <name[,name]>  Allow overriding Wasm func by name/export",
  )
  println(
    "  --drop-overridden         Drop generated bodies of overridden funcs",
  )
  println("  --inline-data             Inline all data segments (no data.bin)")
  println(
    "  --data-threshold <bytes>  External data.bin threshold (default: 65536)",
  )
  println("  --no-dce                  Disable dead code elimination")
  println(
    "  --no-opt                  Disable static range/alignment/BCE optimizations",
  )
  println(
    "  --ssa <legacy|off|on>     Generation path: ssa-on strict (default), ssa-off, legacy",
  )
  println(
    "  --ssa-strict              Fail instead of falling back (default; kept for compatibility)",
  )
  println(
    "  --ssa-simplify <spec>     SSA passes: all (default), none, or r01,r02,... / constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr",
  )
  println(
    "                            (requires the SSA path; default is all 15 rules)",
  )
  println(
    "  --dump-ssa <path>         Write the deterministic Structured SSA IR dump",
  )
  println(
    "                            (--no-opt/--no-recover/--recover require --ssa=legacy)",
  )
}

///|
/// `--ssa legacy|off|on` / `--ssa=legacy|off|on` の値を解析して保持先へ書く。
/// 不正値はメッセージを出して false（呼び出し側で exit 判定を集約する）。
fn set_ssa_mode_checked(value : String, holder : Array[@w2m.SsaMode]) -> Bool {
  match value {
    "legacy" => {
      holder[0] = @w2m.SsaMode::Legacy
      true
    }
    "off" => {
      holder[0] = @w2m.SsaMode::SsaOff
      true
    }
    "on" => {
      holder[0] = @w2m.SsaMode::SsaOn
      true
    }
    _ => {
      println("error: --ssa must be legacy, off, or on")
      false
    }
  }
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
    | "expr" => true
    _ => false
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
      "error: --ssa-simplify requires none, all, or a comma-separated list of r01..r05, constprop, cse, dce, range, load-fwd, store-elim, licm, addr, bce, expr",
    )
    return false
  }
  for item in items {
    if !ssa_simplify_rule_known(item) {
      println(
        "error: unknown --ssa-simplify rule '\{item}' (expected r01..r05, constprop, cse, dce, range, load-fwd, store-elim, licm, addr, bce, expr, all, or none)",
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
fn main {
  let args = @env.args()
  let positional : Array[String] = []
  let mut mod_name_opt : String? = None
  let mut chunk_size_opt : Int32? = None
  let mut external_data_threshold : Int32 = 65536
  let mut enable_dce = true
  let mut enable_opt = true
  let mut enable_recover = true
  let mut explicit_recover = false
  let mut explicit_legacy_flag = false
  let mut cli_parse_error = false
  let mut cli_fatal_error = false
  let mut help_requested = false
  // Phase 13: 既定は strict SSA（SsaOn / strict=true）＋全 15 簡約規則。
  // `--ssa=legacy` を明示した場合だけ旧経路の既定（非 strict・簡約 OFF）へ戻す。
  let ssa_mode_ref : Array[@w2m.SsaMode] = [@w2m.SsaMode::SsaOn]
  let mut ssa_strict = true
  let mut explicit_strict = false
  let ssa_simplify_ref : Array[String] = []
  let mut explicit_simplify = false
  let mut dump_ssa_path : String? = None
  let override_funcs : Array[String] = []
  let mut drop_overridden_bodies = false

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
    } else if a == "--no-opt" {
      enable_opt = false
      explicit_legacy_flag = true
    } else if a == "--no-recover" {
      enable_recover = false
      explicit_legacy_flag = true
    } else if a == "--recover" {
      enable_recover = true
      explicit_recover = true
      explicit_legacy_flag = true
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
    } else if a == "--ssa" {
      if i + 1 >= args.length() {
        println("error: --ssa requires a value")
        cli_fatal_error = true
      } else {
        i += 1
        if !set_ssa_mode_checked(args[i], ssa_mode_ref) {
          cli_fatal_error = true
        }
      }
    } else if a.has_prefix("--ssa=") {
      if !set_ssa_mode_checked(a[6:].to_owned(), ssa_mode_ref) {
        cli_fatal_error = true
      }
    } else if a == "--ssa-strict" {
      explicit_strict = true
      ssa_strict = true
    } else if a == "--ssa-simplify" {
      if i + 1 >= args.length() {
        println("error: --ssa-simplify requires a value")
        cli_fatal_error = true
      } else {
        i += 1
        explicit_simplify = true
        if !set_ssa_simplify_checked(args[i], ssa_simplify_ref) {
          cli_fatal_error = true
        }
      }
    } else if a.has_prefix("--ssa-simplify=") {
      explicit_simplify = true
      if !set_ssa_simplify_checked(a[15:].to_owned(), ssa_simplify_ref) {
        cli_fatal_error = true
      }
    } else if a == "--dump-ssa" {
      if i + 1 >= args.length() {
        println("error: --dump-ssa requires a value")
        cli_fatal_error = true
      } else {
        i += 1
        dump_ssa_path = Some(args[i])
      }
    } else if a.has_prefix("--") {
      // 後続の --ssa=legacy で Legacy 互換（exit 0）が決まる場合があるため、
      // ここで break せず解析を続けてから判定する（順序依存を避ける）。
      println("error: unknown option \{a}")
      cli_parse_error = true
    } else {
      positional.push(a)
    }
    i += 1
  }

  // Phase 13 defaults: legacy 明示時のみ旧既定へ戻す。SSA 経路の簡約規則は
  // --ssa-simplify 未指定なら全 15 規則を有効化する。
  if ssa_mode_ref[0] is @w2m.SsaMode::Legacy {
    if !explicit_strict {
      ssa_strict = false
    }
    if !explicit_simplify {
      ssa_simplify_ref.clear()
    }
  } else if !explicit_simplify {
    for rule in ssa_simplify_rule_names() {
      ssa_simplify_ref.push(rule)
    }
  }

  // 解析エラーはすべて最終判定へ集約する（引数順序に依存させない）。
  // --ssa / --ssa-simplify / --dump-ssa の値不足・不正値は Legacy 互換でも
  // 従来どおり非ゼロ（fatal）。不明オプションや旧オプションの値不足は
  // Legacy 明示時のみ exit 0 互換を維持する。
  if cli_fatal_error {
    print_usage()
    @env.exit(1)
  }
  if cli_parse_error {
    // Legacy の CLI 挙動（exit 0）を維持する。既定（strict SSA）と明示 SSA は非ゼロ。
    print_usage()
    if ssa_mode_ref[0] is @w2m.SsaMode::Legacy && !ssa_strict {
      return
    }
    @env.exit(1)
  }
  if help_requested {
    print_usage()
    return
  }
  if !enable_opt && explicit_recover {
    println("error: --recover cannot be combined with --no-opt")
    // Legacy の CLI 挙動（exit 0）を維持する。
    if ssa_mode_ref[0] is @w2m.SsaMode::Legacy && !ssa_strict {
      return
    }
    @env.exit(1)
  }
  // SSA モードは Legacy 専用フラグ（--no-opt / --no-recover / --recover）と併用しない。
  // 併用時の挙動が不定にならないよう、明示エラーにする（設計 §9.1）。
  match ssa_mode_ref[0] {
    @w2m.SsaMode::Legacy => ()
    _ =>
      if explicit_legacy_flag {
        println(
          "error: --no-opt, --no-recover, and --recover are Legacy-only (use --ssa=legacy; default is strict SSA)",
        )
        @env.exit(1)
      }
  }
  // 簡約設定は SSA 経路でのみ有効。明示 Legacy との併用は明示エラーにする。
  if explicit_simplify && ssa_mode_ref[0] is @w2m.SsaMode::Legacy {
    println(
      "error: --ssa-simplify requires the SSA path (default or --ssa=off/on; not --ssa=legacy)",
    )
    @env.exit(1)
  }
  if !enable_opt {
    enable_recover = false
  }

  if positional.length() < 2 {
    print_usage()
    return
  }
  let in_path = positional[0]
  let out_dir = positional[1]
  let mod_name = match mod_name_opt {
    Some(n) => n
    None =>
      if positional.length() >= 3 {
        positional[2]
      } else {
        "wasm2moon/gen"
      }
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

  try {
    let m = @w2m.decode(raw)
    println("Decoded: \{@w2m.summarize(m)}")
    let cfg : @w2m.TranspileConfig = {
      mod_name,
      chunk_size,
      external_data_threshold,
      enable_dce,
      enable_opt,
      enable_recover,
      override_funcs,
      drop_overridden_bodies,
    }
    let ssa_opts : @w2m.SsaOptions = {
      mode: ssa_mode_ref[0],
      strict: ssa_strict,
      simplify: ssa_simplify_ref.copy(),
    }
    let out = @w2m.transpile_with_ssa(m, cfg, ssa_opts)
    match dump_ssa_path {
      Some(path) =>
        if out.ssa_dump.length() > 0 {
          let rc = w2m_write_file(str_to_utf8(path), str_to_utf8(out.ssa_dump))
          if rc != 0 {
            println("error: failed to write SSA dump to \{path}")
            @env.exit(1)
          }
        }
      None => ()
    }
    for f in out.files {
      let full = out_dir + "/" + f.path
      let rc = w2m_write_file(str_to_utf8(full), str_to_utf8(f.content))
      if rc != 0 {
        println("error: failed to write \{full} (rc=\{rc})")
        return
      }
    }
    match out.data_bin {
      Some(db) => {
        let full = out_dir + "/data.bin"
        let rc = w2m_write_file(str_to_utf8(full), db)
        if rc != 0 {
          println("error: failed to write \{full} (rc=\{rc})")
          return
        }
        println("Wrote data.bin (\{db.length()} bytes)")
      }
      None => ()
    }
    println(
      "Generated \{out.files.length()} files in \{out_dir} (chunks=\{out.stats.num_chunks}, live_funcs=\{out.stats.num_defined_funcs}, dropped_funcs=\{out.stats.num_dropped_funcs}, overridden=\{out.stats.num_overridden_funcs}, sigs=\{out.stats.num_canonical_sigs}, opt_bce=\{out.stats.opt_mem_bce_elided}, opt_dom_bce=\{out.stats.opt_mem_dom_bce_elided}, opt_addr=\{out.stats.opt_mem_addr_elided}, opt_div=\{out.stats.opt_div_trap_elided}, opt_align=\{out.stats.opt_atomic_align_elided}, opt_b2i=\{out.stats.opt_b2i_elided}, opt_flush=\{out.stats.opt_stack_flushes_elided}, opt_rec_r01=\{out.stats.opt_recover_r01_applied}, opt_rec_r02=\{out.stats.opt_recover_r02_applied}, opt_rec_r03=\{out.stats.opt_recover_r03_applied}, opt_rec_r04=\{out.stats.opt_recover_r04_applied}, opt_rec_r05=\{out.stats.opt_recover_r05_applied}, opt_rec_if=\{out.stats.opt_recover_if_expr_applied}, direct_calls=\{out.stats.direct_intra_chunk_calls}, indirect_calls=\{out.stats.indirect_cross_chunk_calls}, ssa_funcs=\{out.stats.ssa_functions}, ssa_fallbacks=\{out.stats.ssa_fallback_functions}, ssa_simplify=[\{ssa_simplify_summary(out.stats.ssa_simplify_applied)}])",
    )
  } catch {
    e => {
      println("error: \{e}")
      let msg = "\{e}"
      // SIMD 入りモジュールを Legacy で受けた場合の新規の明示エラー。新規入力
      // なので Legacy の exit 0 互換より優先し、非ゼロ終了する（S1 plan §0-1）。
      // v128 を型に使うだけの関数も Legacy では同じ prefix で拒否する（S2）。
      // v128 global も Phase 7-global で SSA が対応したため、Legacy のみで
      // 同じ prefix の明示エラーにする（`ssa_legacy_global_v128_error`）。
      if msg.contains("SIMD requires --ssa=on:") {
        @env.exit(1)
      }
      // Legacy は従来どおり exit 0（design §15-3）。SSA を明示した場合のみ非ゼロ。
      if ssa_mode_ref[0] is @w2m.SsaMode::Legacy && !ssa_strict {
        return
      }
      @env.exit(1)
    }
  }
}
