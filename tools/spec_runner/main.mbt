///|
struct RunnerArgs {
  spec_json_dir : String
  target : String
  ssa : String
  filter : Array[String]
  jobs : Int32
  batch_size : Int32
  external_data_threshold : Int32
  check_negative : Bool
  negative_details : Bool
  fail_on_target_diff : Bool
  strict_f32_snan : Bool
  out_json : String
  baseline : String
  write_baseline : String
  show_help : Bool
}

///|
fn print_usage() -> Unit {
  println(
    "Usage: moon run tools/spec_runner -- [--spec-json-dir DIR] [--target js|native|both] [--ssa off|on|strict] [--filter a,b] [--jobs N] [--batch-size N] [--external-data-threshold N] [--check-negative] [--negative-details] [--fail-on-target-diff] [--strict-f32-snan] [--out-json FILE] [--baseline FILE] [--write-baseline FILE]",
  )
}

///|
fn split_csv(s : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for ch in s {
    if ch == ',' {
      let item = @common.trim_ascii(sb.to_string())
      if item.length() > 0 {
        out.push(item)
      }
      sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  let last = @common.trim_ascii(sb.to_string())
  if last.length() > 0 {
    out.push(last)
  }
  out
}

///|
fn parse_args(args : Array[String]) -> Result[RunnerArgs, String] {
  let mut spec_json_dir = "/tmp/spec_json"
  let mut target = "js"
  let mut ssa = "off"
  let mut filter : Array[String] = []
  let mut jobs = @sys.cpu_count()
  if jobs < 1 {
    jobs = 1
  }
  let mut batch_size = 16
  let mut external_data_threshold = 2147483647
  let mut check_negative = false
  let mut negative_details = false
  let mut fail_on_target_diff = false
  let mut strict_f32_snan = false
  let mut out_json = ""
  let mut baseline = ""
  let mut write_baseline = ""
  let mut show_help = false

  let mut i = 0
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      show_help = true
    } else if a == "--spec-json-dir" {
      if i + 1 >= args.length() {
        return Err("error: --spec-json-dir requires a value")
      }
      i += 1
      spec_json_dir = args[i]
    } else if a == "--target" {
      if i + 1 >= args.length() {
        return Err("error: --target requires a value")
      }
      i += 1
      target = args[i]
      if target != "js" && target != "native" && target != "both" {
        return Err("error: --target must be 'js', 'native', or 'both'")
      }
    } else if a == "--ssa" {
      if i + 1 >= args.length() {
        return Err("error: --ssa requires a value")
      }
      i += 1
      ssa = args[i]
      if ssa != "off" && ssa != "on" && ssa != "strict" {
        return Err("error: --ssa must be 'off', 'on', or 'strict'")
      }
    } else if a == "--filter" {
      if i + 1 >= args.length() {
        return Err("error: --filter requires a value")
      }
      i += 1
      filter = split_csv(args[i])
    } else if a == "--jobs" {
      if i + 1 >= args.length() {
        return Err("error: --jobs requires a value")
      }
      i += 1
      jobs = @common.parse_int_or(args[i], 4)
      if jobs < 1 {
        jobs = 1
      }
    } else if a == "--batch-size" {
      if i + 1 >= args.length() {
        return Err("error: --batch-size requires a value")
      }
      i += 1
      batch_size = @common.parse_int_or(args[i], 16)
      if batch_size < 1 {
        batch_size = 1
      }
    } else if a == "--external-data-threshold" {
      if i + 1 >= args.length() {
        return Err("error: --external-data-threshold requires a value")
      }
      i += 1
      external_data_threshold = @common.parse_int_or(args[i], 2147483647)
      if external_data_threshold < 0 {
        external_data_threshold = 0
      }
    } else if a == "--check-negative" {
      check_negative = true
    } else if a == "--negative-details" {
      negative_details = true
    } else if a == "--fail-on-target-diff" {
      fail_on_target_diff = true
    } else if a == "--strict-f32-snan" {
      strict_f32_snan = true
    } else if a == "--out-json" {
      if i + 1 >= args.length() {
        return Err("error: --out-json requires a value")
      }
      i += 1
      out_json = args[i]
    } else if a == "--baseline" {
      if i + 1 >= args.length() {
        return Err("error: --baseline requires a value")
      }
      i += 1
      baseline = args[i]
    } else if a == "--write-baseline" {
      if i + 1 >= args.length() {
        return Err("error: --write-baseline requires a value")
      }
      i += 1
      write_baseline = args[i]
    } else {
      return Err("error: unknown argument \{a}")
    }
    i += 1
  }

  Ok({
    spec_json_dir,
    target,
    ssa,
    filter,
    jobs,
    batch_size,
    external_data_threshold,
    check_negative,
    negative_details,
    fail_on_target_diff,
    strict_f32_snan,
    out_json,
    baseline,
    write_baseline,
    show_help,
  })
}

///|
/// `--ssa` の CLI 値を `transpile_with_ssa` の設定へ写す。
/// `off` は従来の Legacy 経路（既定）、`on` / `strict` は Structured SSA。
fn ssa_options_for(ssa : String) -> @w2m.SsaOptions {
  match ssa {
    "on" => { mode: @w2m.SsaMode::SsaOn, strict: false, simplify: [], }
    "strict" => { mode: @w2m.SsaMode::SsaOn, strict: true, simplify: [], }
    _ => { mode: @w2m.SsaMode::Legacy, strict: false, simplify: [], }
  }
}

///|
fn sanitize_ident(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 4)
  for ch in s {
    if (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
  }
  let res = sb.to_string()
  if res.length() == 0 {
    return "item"
  }
  let first = res[0]
  if (first >= '0' && first <= '9') || (first >= 'A' && first <= 'Z') {
    "w_" + res
  } else if res == "_" ||
    res == "fn" ||
    res == "let" ||
    res == "mut" ||
    res == "if" ||
    res == "else" ||
    res == "while" ||
    res == "for" ||
    res == "loop" ||
    res == "match" ||
    res == "return" ||
    res == "break" ||
    res == "continue" ||
    res == "type" ||
    res == "struct" ||
    res == "enum" ||
    res == "trait" ||
    res == "impl" ||
    res == "pub" ||
    res == "priv" ||
    res == "in" ||
    res == "as" ||
    res == "is" ||
    res == "try" ||
    res == "catch" ||
    res == "raise" ||
    res == "test" ||
    res == "init" ||
    res == "main" ||
    res == "and" ||
    res == "or" ||
    res == "not" ||
    res == "const" ||
    res == "extern" ||
    res == "import" ||
    res == "export" ||
    res == "guard" ||
    res == "derive" ||
    res == "suberror" ||
    res == "noraise" ||
    res == "async" ||
    res == "with" ||
    res == "where" ||
    res == "using" ||
    res == "readonly" ||
    res == "local" ||
    res == "ref" ||
    res == "self" ||
    res == "super" ||
    res == "true" ||
    res == "false" ||
    res == "module" ||
    res == "package" ||
    res == "interface" ||
    res == "open" ||
    res == "defer" {
    "w_" + res
  } else {
    res
  }
}

///|
fn build_export_map(exports : Array[@w2m.Export]) -> Map[String, String] {
  let used : Map[String, Int32] = Map([])
  used["new"] = 1
  used["snapshot"] = 1
  used["restore"] = 1
  let mapping : Map[String, String] = Map([])
  for exp in exports {
    let base = sanitize_ident(exp.name)
    let mname = match used.get(base) {
      None => {
        used[base] = 1
        base
      }
      Some(c) => {
        used[base] = c + 1
        "\{base}_\{c}"
      }
    }
    mapping[exp.name] = mname
  }
  mapping
}

///|
fn json_obj_get(obj : Map[String, Json], key : String) -> Json? {
  obj.get(key)
}

///|
fn json_get_string(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn json_get_int(obj : Map[String, Json], key : String) -> Int32 {
  match obj.get(key) {
    Some(Number(n, ..)) => n.to_int()
    _ => 0
  }
}

///|
fn json_get_array(obj : Map[String, Json], key : String) -> Array[Json] {
  match obj.get(key) {
    Some(Array(a)) => a
    _ => []
  }
}

///|
fn parse_u64_str(s : String) -> UInt64 {
  let mut neg = false
  let mut acc : UInt64 = 0UL
  let mut first = true
  for ch in s {
    if first && ch == '-' {
      neg = true
    } else if ch >= '0' && ch <= '9' {
      acc = acc * 10UL + (ch.to_int() - '0'.to_int()).to_uint64()
    }
    first = false
  }
  if neg {
    0UL - acc
  } else {
    acc
  }
}

///|
fn to_i32_signed(s : String) -> Int32 {
  parse_u64_str(s).to_uint().reinterpret_as_int()
}

///|
fn to_i64_signed(s : String) -> Int64 {
  parse_u64_str(s).reinterpret_as_int64()
}

///|
fn is_v128_json(j : Json) -> Bool {
  match j {
    Object(obj) =>
      match json_get_string(obj, "type") {
        Some("v128") => true
        _ => false
      }
    _ => false
  }
}

///|
/// `assert_return` の期待値が複数結果で、そのうち 1 つでも v128 を含むか。
/// 多値戻り値の v128 は Phase 7 未実装のため検証せず skip する。
fn command_expected_has_multivalue_v128(c : Map[String, Json]) -> Bool {
  let expected = json_get_array(c, "expected")
  if expected.length() <= 1 {
    return false
  }
  for e in expected {
    if is_v128_json(e) {
      return true
    }
  }
  false
}

///|
/// v128 の lane 値は wast2json が符号なし 10 進文字列で出力する。
/// `nan:canonical` / `nan:arithmetic` や範囲外の値は None（skip）。
fn parse_unsigned_decimal(s : String) -> UInt64? {
  if s.length() == 0 {
    return None
  }
  let mut acc : UInt64 = 0UL
  for ch in s {
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10UL + (ch.to_int() - '0'.to_int()).to_uint64()
  }
  Some(acc)
}

///|
fn parse_lane_uint(s : String, max : UInt64) -> UInt64? {
  match parse_unsigned_decimal(s) {
    Some(v) => if v <= max { Some(v) } else { None }
    None => None
  }
}

///|
fn v128_lane_count(lane_type : String) -> Int32 {
  match lane_type {
    "i8" => 16
    "i16" => 8
    "i32" | "f32" => 4
    "i64" | "f64" => 2
    _ => 0
  }
}

///|
fn json_v128_lanes(obj : Map[String, Json]) -> Array[String]? {
  let arr = json_get_array(obj, "value")
  let lanes : Array[String] = []
  for x in arr {
    match x {
      String(s) => lanes.push(s)
      _ => return None
    }
  }
  Some(lanes)
}

///|
/// `UInt32` を 16 進 8 桁（小文字・ゼロ埋め）＋ `U` 接尾辞で描画する。
/// 生成コードは `@simd.i32x4_const(w0, w1, w2, w3)` の 4 ワード表記。
fn hex32_u32(v : UInt32) -> String {
  let hex = v.to_string(radix=16)
  let sb = StringBuilder(capacity=11)
  sb.write_string("0x")
  for i = hex.length(); i < 8; i = i + 1 {
    sb.write_char('0')
  }
  sb.write_string(hex)
  sb.write_char('U')
  sb.to_string()
}

///|
/// lane 配列を 16 バイト（リトルエンディアン）の 4 個の `UInt32` ワードへ
/// パックする。整数 lane は値をそのまま、f32/f64 はビットパターンとして解釈する。
fn v128_words(lane_type : String, lanes : Array[String]) -> Array[UInt32]? {
  if v128_lane_count(lane_type) != lanes.length() {
    return None
  }
  let vals : Array[UInt64] = []
  for s in lanes {
    match parse_unsigned_decimal(s) {
      Some(v) => vals.push(v)
      None => return None
    }
  }
  let words : Array[UInt32] = []
  match lane_type {
    "i8" =>
      for w = 0; w < 4; w = w + 1 {
        let mut word : UInt32 = 0U
        for k = 0; k < 4; k = k + 1 {
          let v = vals[w * 4 + k]
          if v > 0xFFUL {
            return None
          }
          word = word | (v.to_uint() << (k * 8))
        }
        words.push(word)
      }
    "i16" =>
      for w = 0; w < 4; w = w + 1 {
        let mut word : UInt32 = 0U
        for k = 0; k < 2; k = k + 1 {
          let v = vals[w * 2 + k]
          if v > 0xFFFFUL {
            return None
          }
          word = word | (v.to_uint() << (k * 16))
        }
        words.push(word)
      }
    "i32" | "f32" =>
      for w = 0; w < 4; w = w + 1 {
        let v = vals[w]
        if v > 0xFFFFFFFFUL {
          return None
        }
        words.push(v.to_uint())
      }
    "i64" | "f64" =>
      for w = 0; w < 4; w = w + 1 {
        let v = vals[w / 2]
        if w % 2 == 0 {
          words.push(v.to_uint())
        } else {
          words.push((v >> 32).to_uint())
        }
      }
    _ => return None
  }
  Some(words)
}

///|
fn v128_arg_expr(lane_type : String, lanes : Array[String]) -> String? {
  match v128_words(lane_type, lanes) {
    Some(words) =>
      Some(
        "@simd.i32x4_const(\{hex32_u32(words[0])}, \{hex32_u32(words[1])}, \{hex32_u32(words[2])}, \{hex32_u32(words[3])})",
      )
    None => None
  }
}

///|
/// v128 期待値の lane 比較式を生成する。整数 lane は符号なし抽出値のビット一致、
/// f32/f64 lane は通常値をビット一致、`nan:canonical` / `nan:arithmetic` を
/// パターン一致で判定する。全 lane の `&&` を 1 つの括弧で包む。
fn v128_lane_check(
  var_name : String,
  lane_type : String,
  lanes : Array[String],
) -> String? {
  if v128_lane_count(lane_type) != lanes.length() {
    return None
  }
  let checks : Array[String] = []
  match lane_type {
    "i8" =>
      for i = 0; i < 16; i = i + 1 {
        match parse_lane_uint(lanes[i], 0xFFUL) {
          Some(v) =>
            checks.push(
              "@simd.i8x16_extract_lane_u(\{var_name}, \{i}) == \{v.to_string()}U",
            )
          None => return None
        }
      }
    "i16" =>
      for i = 0; i < 8; i = i + 1 {
        match parse_lane_uint(lanes[i], 0xFFFFUL) {
          Some(v) =>
            checks.push(
              "@simd.i16x8_extract_lane_u(\{var_name}, \{i}) == \{v.to_string()}U",
            )
          None => return None
        }
      }
    "i32" =>
      for i = 0; i < 4; i = i + 1 {
        match parse_lane_uint(lanes[i], 0xFFFFFFFFUL) {
          Some(v) =>
            checks.push(
              "@simd.i32x4_extract_lane(\{var_name}, \{i}) == \{v.to_string()}U",
            )
          None => return None
        }
      }
    "i64" =>
      for i = 0; i < 2; i = i + 1 {
        match parse_unsigned_decimal(lanes[i]) {
          Some(v) =>
            checks.push(
              "@simd.i64x2_extract_lane(\{var_name}, \{i}) == \{v.to_string()}UL",
            )
          None => return None
        }
      }
    "f32" =>
      // f32/f64 lane もビット比較は整数 lane 抽出で行う。Float へ取り出して
      // reinterpret すると JS ターゲットで signaling NaN が quiet 化され、
      // ビット保持を要求する assert_return（pmin/pmax 等）が誤判定になる。
      for i = 0; i < 4; i = i + 1 {
        let lane_expr = "@simd.i32x4_extract_lane(\{var_name}, \{i})"
        match lanes[i] {
          "nan:canonical" =>
            checks.push("((\{lane_expr} & 0x7FFFFFFFU) == 0x7FC00000U)")
          "nan:arithmetic" =>
            checks.push("((\{lane_expr} & 0x7FC00000U) == 0x7FC00000U)")
          s =>
            match parse_lane_uint(s, 0xFFFFFFFFUL) {
              Some(v) => checks.push("\{lane_expr} == \{v.to_string()}U")
              None => return None
            }
        }
      }
    "f64" =>
      for i = 0; i < 2; i = i + 1 {
        let lane_expr = "@simd.i64x2_extract_lane(\{var_name}, \{i})"
        match lanes[i] {
          "nan:canonical" =>
            checks.push(
              "((\{lane_expr} & 0x7FFFFFFFFFFFFFFFUL) == 0x7FF8000000000000UL)",
            )
          "nan:arithmetic" =>
            checks.push(
              "((\{lane_expr} & 0x7FF8000000000000UL) == 0x7FF8000000000000UL)",
            )
          s =>
            match parse_unsigned_decimal(s) {
              Some(v) => checks.push("\{lane_expr} == \{v.to_string()}UL")
              None => return None
            }
        }
      }
    _ => return None
  }
  Some("(" + @common.join_strings(checks, " && ") + ")")
}

///|
fn fmt_arg(arg : Json) -> String? {
  match arg {
    Object(obj) => {
      let t = match json_get_string(obj, "type") {
        Some(s) => s
        None => return None
      }
      let v = json_get_string(obj, "value")
      match t {
        "i32" =>
          match v {
            Some(s) => Some("(\{to_i32_signed(s)})")
            None => None
          }
        "i64" =>
          match v {
            Some(s) => Some("(\{to_i64_signed(s)}L)")
            None => None
          }
        "f32" =>
          match v {
            Some(s) => Some("Float::reinterpret_from_int(\{to_i32_signed(s)})")
            None => None
          }
        "f64" =>
          match v {
            Some(s) => Some("(\{to_i64_signed(s)}L).reinterpret_as_double()")
            None => None
          }
        "funcref" | "externref" =>
          match v {
            None | Some("null") => Some("(-1)")
            Some(s) => Some("(\{to_i32_signed(s)})")
          }
        "v128" =>
          match json_get_string(obj, "lane_type") {
            Some(lane_type) =>
              match json_v128_lanes(obj) {
                Some(lanes) => v128_arg_expr(lane_type, lanes)
                None => None
              }
            None => None
          }
        _ => None
      }
    }
    _ => None
  }
}

///|
/// Returns true when `bits` is an IEEE-754 binary32 signaling NaN:
/// exponent all 1s (`0x7F800000`), quiet bit (`0x00400000`) clear,
/// and non-zero payload (`0x003FFFFF`).
fn is_f32_snan(bits : Int32) -> Bool {
  (bits & 0x7FC00000) == 0x7F800000 && (bits & 0x003FFFFF) != 0
}

///|
fn has_matching_f32_snan_arg(raw_args : Array[Json], bits : Int32) -> Bool {
  if !is_f32_snan(bits) {
    return false
  }
  for a in raw_args {
    match a {
      Object(obj) =>
        match (json_get_string(obj, "type"), json_get_string(obj, "value")) {
          (Some("f32"), Some(s)) => if to_i32_signed(s) == bits { return true }
          _ => ()
        }
      _ => ()
    }
  }
  false
}

///|
fn fmt_check(
  var_name : String,
  exp : Json,
  raw_args : Array[Json],
  strict_f32_snan : Bool,
) -> String? {
  match exp {
    Object(obj) => {
      let t = match json_get_string(obj, "type") {
        Some(s) => s
        None => return None
      }
      let v = json_get_string(obj, "value")
      match t {
        "i32" =>
          match v {
            Some(s) => {
              let bits = to_i32_signed(s)
              if !strict_f32_snan && has_matching_f32_snan_arg(raw_args, bits) {
                let quiet = bits | 0x00400000
                Some(
                  "(\{var_name} == \{bits} || (_host_quiets_f32_snan && \{var_name} == \{quiet}))",
                )
              } else {
                Some("(\{var_name} == \{bits})")
              }
            }
            None => None
          }
        "i64" =>
          match v {
            Some(s) => Some("(\{var_name} == \{to_i64_signed(s)}L)")
            None => None
          }
        "f32" =>
          match v {
            Some("nan:canonical") =>
              Some(
                "((\{var_name}.reinterpret_as_int() & 0x7FFFFFFF) == 0x7FC00000)",
              )
            Some("nan:arithmetic") =>
              Some(
                "((\{var_name}.reinterpret_as_int() & 0x7FC00000) == 0x7FC00000)",
              )
            Some(s) => {
              let bits = to_i32_signed(s)
              if !strict_f32_snan && is_f32_snan(bits) {
                let quiet = bits | 0x00400000
                Some(
                  "(\{var_name}.reinterpret_as_int() == \{bits} || (_host_quiets_f32_snan && \{var_name}.reinterpret_as_int() == \{quiet}))",
                )
              } else {
                Some("(\{var_name}.reinterpret_as_int() == \{bits})")
              }
            }
            None => None
          }
        "f64" =>
          match v {
            Some("nan:canonical") =>
              Some(
                "((\{var_name}.reinterpret_as_int64() & 0x7FFFFFFFFFFFFFFFL) == 0x7FF8000000000000L)",
              )
            Some("nan:arithmetic") =>
              Some(
                "((\{var_name}.reinterpret_as_int64() & 0x7FF8000000000000L) == 0x7FF8000000000000L)",
              )
            Some(s) =>
              Some(
                "(\{var_name}.reinterpret_as_int64() == \{to_i64_signed(s)}L)",
              )
            None => None
          }
        "funcref" | "externref" =>
          match v {
            Some("null") => Some("(\{var_name} == -1)")
            None => Some("(\{var_name} >= 0)")
            Some(s) => Some("(\{var_name} == \{to_i32_signed(s)})")
          }
        "v128" =>
          match json_get_string(obj, "lane_type") {
            Some(lane_type) =>
              match json_v128_lanes(obj) {
                Some(lanes) => v128_lane_check(var_name, lane_type, lanes)
                None => None
              }
            None => None
          }
        _ => None
      }
    }
    _ => None
  }
}

///|
struct ModuleTask {
  wast_name : String
  mod_idx : Int32
  wasm_path : String
  commands : Array[Map[String, Json]]
}

///|
struct ModuleResult {
  mod_id : String
  mut transpile_ok : Bool
  mut compile_ok : Bool
  mut skipped_reason : String?
  mut error : String?
  mut ret_total : Int32
  mut ret_pass : Int32
  mut ret_fail : Int32
  mut ret_skip : Int32
  mut trap_total : Int32
  mut trap_pass : Int32
  mut trap_skip : Int32
  ret_skip_reasons : Array[String]
  trap_skip_reasons : Array[String]
  fail_samples : Array[String]
}

///|
fn ModuleResult::new(mod_id : String) -> ModuleResult {
  {
    mod_id,
    transpile_ok: false,
    compile_ok: false,
    skipped_reason: None,
    error: None,
    ret_total: 0,
    ret_pass: 0,
    ret_fail: 0,
    ret_skip: 0,
    trap_total: 0,
    trap_pass: 0,
    trap_skip: 0,
    ret_skip_reasons: [],
    trap_skip_reasons: [],
    fail_samples: [],
  }
}

///|
fn ModuleResult::clone_base(self : ModuleResult) -> ModuleResult {
  {
    mod_id: self.mod_id,
    transpile_ok: self.transpile_ok,
    compile_ok: false,
    skipped_reason: self.skipped_reason,
    error: self.error,
    ret_total: self.ret_total,
    ret_pass: 0,
    ret_fail: self.ret_fail,
    ret_skip: self.ret_skip,
    trap_total: self.trap_total,
    trap_pass: 0,
    trap_skip: self.trap_skip,
    ret_skip_reasons: self.ret_skip_reasons.copy(),
    trap_skip_reasons: self.trap_skip_reasons.copy(),
    fail_samples: [],
  }
}

///|
/// assert_return 1 件を skip として数える。`ret_total` は呼び出し側で既に
/// 加算済みの前提（skip は active = total - skip から除かれる）。
fn ModuleResult::record_ret_skip(self : ModuleResult, reason : String) -> Unit {
  self.ret_skip += 1
  self.ret_skip_reasons.push(reason)
}

///|
fn ModuleResult::record_trap_skip(self : ModuleResult, reason : String) -> Unit {
  self.trap_skip += 1
  self.trap_skip_reasons.push(reason)
}

///|
struct PreparedModule {
  pkg_name : String
  wasm_mod : @w2m.WasmModule
  test_code : String
  base_res : ModuleResult
}

///|
struct BatchJob {
  batch_dir : String
  items : Array[PreparedModule]
  is_fallback : Bool
}

///|
struct RunningBatchJob {
  job : BatchJob
  results : Array[ModuleResult]
  out_log : String
  err_log : String
}

///|
struct TargetReport {
  target : String
  results : Array[ModuleResult]
  elapsed_ms : Int64
}

///|
fn pkg_safe_name(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 4)
  for ch in s {
    if (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
  }
  let raw = sb.to_string()
  if raw.length() == 0 {
    return "m"
  }
  let c0 = raw.to_array()[0]
  if (c0 >= 'a' && c0 <= 'z') || (c0 >= 'A' && c0 <= 'Z') {
    raw
  } else {
    "m_" + raw
  }
}

///|
fn format_bytes_literal(b : Bytes) -> String {
  let sb = StringBuilder(capacity=b.length() * 4 + 4)
  sb.write_string("b\"")
  let hex = "0123456789abcdef"
  for i = 0; i < b.length(); i = i + 1 {
    let v = b[i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    sb.write_string("\\x")
    sb.write_char(hex[hi].to_int().unsafe_to_char())
    sb.write_char(hex[lo].to_int().unsafe_to_char())
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn classify_compile_error(combined : String) -> String {
  for line in @common.split_lines(combined) {
    if line.contains("Parse error, unexpected token") {
      return "parse error: " + @common.trim_ascii(line)
    }
    if line.contains("Expr Type Mismatch") || line.contains("type mismatch") {
      return "type mismatch"
    }
    if line.contains("is unbound") || line.contains("not found") {
      return "unbound identifier"
    }
    if line.contains("Duplicate") || line.contains("already defined") {
      return "duplicate symbol"
    }
  }
  for line in @common.split_lines(combined) {
    if line.contains("Error:") || line.contains("error:") {
      return @common.tail_string(@common.trim_ascii(line), 80)
    }
  }
  "compile error"
}

///|
fn parse_int_from_chars(chars : Array[Char], start : Int32) -> (Int32, Int32) {
  let mut i = start
  let mut acc = 0
  let n = chars.length()
  while i < n && chars[i] >= '0' && chars[i] <= '9' {
    acc = acc * 10 + (chars[i].to_int() - '0'.to_int())
    i += 1
  }
  (acc, i)
}

///|
fn find_substr(haystack : String, needle : String) -> Int32 {
  match haystack.find(needle) {
    Some(idx) => idx
    None => -1
  }
}

///|
fn parse_total_tests(combined : String) -> (Int32, Int32, Int32, Int32)? {
  let marker = "Total tests: "
  let pos = find_substr(combined, marker)
  if pos < 0 {
    return None
  }
  let chars = combined.to_array()
  let (tot, p1) = parse_int_from_chars(chars, pos + marker.length())
  let tail1 = @common.slice_chars(chars, p1, chars.length())
  let p_marker = ", passed: "
  let p_pos = find_substr(tail1, p_marker)
  if p_pos < 0 {
    return None
  }
  let t1_chars = tail1.to_array()
  let (passed, p2) = parse_int_from_chars(t1_chars, p_pos + p_marker.length())
  let tail2 = @common.slice_chars(t1_chars, p2, t1_chars.length())
  let f_marker = ", failed: "
  let f_pos = find_substr(tail2, f_marker)
  if f_pos < 0 {
    return None
  }
  let t2_chars = tail2.to_array()
  let (failed, p3) = parse_int_from_chars(t2_chars, f_pos + f_marker.length())
  let tail3 = @common.slice_chars(t2_chars, p3, t2_chars.length())
  // moon 0.1.20261207 の native は expected-panic テストを実行せず
  // `, unsupported: N` として報告する。この N を pass 扱いしない。
  let u_marker = ", unsupported: "
  let u_pos = find_substr(tail3, u_marker)
  let unsupported = if u_pos < 0 {
    0
  } else {
    let t3_chars = tail3.to_array()
    let (u, _) = parse_int_from_chars(t3_chars, u_pos + u_marker.length())
    u
  }
  Some((tot, passed, failed, unsupported))
}

///|
fn parse_spec_fails_for(
  combined : String,
  mod_id : String,
) -> (Int32, Array[String])? {
  let marker = "SPEC_FAILS[\{mod_id}]="
  let pos = find_substr(combined, marker)
  if pos < 0 {
    return None
  }
  let chars = combined.to_array()
  let (nf, p1) = parse_int_from_chars(chars, pos + marker.length())
  let samples : Array[String] = []
  if p1 < chars.length() && chars[p1] == ':' {
    let mut i = p1 + 1
    let sb = StringBuilder()
    while i < chars.length() &&
          chars[i] != '\n' &&
          chars[i] != '\r' &&
          chars[i] != '"' {
      if chars[i] == ',' {
        let s = sb.to_string()
        if s.length() > 0 && samples.length() < 5 {
          samples.push(s)
        }
        sb.reset()
      } else {
        sb.write_char(chars[i])
      }
      i += 1
    }
    let last = sb.to_string()
    if last.length() > 0 && samples.length() < 5 {
      samples.push(last)
    }
  }
  Some((nf, samples))
}

///|
fn count_failed_traps_for(combined : String, mod_id : String) -> Int32 {
  let needle = "(\"panic trap__\{mod_id}__"
  let mut count = 0
  for line in @common.split_lines(combined) {
    if line.contains(needle) && line.contains(") failed:") {
      count += 1
    }
  }
  count
}

///|
fn apply_batch_output(combined : String, results : Array[ModuleResult]) -> Bool {
  match parse_total_tests(combined) {
    None => false
    Some((_, _, failed_t, unsupported_t)) => {
      if failed_t == 0 && unsupported_t == 0 {
        for res in results {
          let active_ret = res.ret_total - res.ret_skip
          let active_trap = res.trap_total - res.trap_skip
          res.compile_ok = true
          res.ret_pass = active_ret
          res.ret_fail = 0
          res.trap_pass = active_trap
        }
        return true
      }
      for res in results {
        let active_ret = res.ret_total - res.ret_skip
        let active_trap = res.trap_total - res.trap_skip
        res.compile_ok = true
        match parse_spec_fails_for(combined, res.mod_id) {
          Some((nf, samples)) => {
            res.ret_fail = nf
            res.ret_pass = if active_ret > nf { active_ret - nf } else { 0 }
            for s in samples {
              res.fail_samples.push(s)
            }
          }
          None => {
            let ret_failed_marker = "(\"spec_returns__\{res.mod_id}\") failed:"
            if combined.contains(ret_failed_marker) {
              res.ret_fail = active_ret
              res.ret_pass = 0
              res.fail_samples.push("runtime trap/crash in spec_returns")
            } else {
              res.ret_pass = active_ret
              res.ret_fail = 0
            }
          }
        }
        let mut trap_failed = count_failed_traps_for(combined, res.mod_id)
        if trap_failed > active_trap {
          trap_failed = active_trap
        }
        res.trap_pass = active_trap - trap_failed
      }
      // unsupported は「未実行」であり合格ではない。trap テスト（native の
      // expected-panic）から優先的に差し引き、残りは return テストから差し引く。
      let mut unsup_left = unsupported_t
      for res in results {
        if unsup_left <= 0 {
          break
        }
        let active_trap = res.trap_total - res.trap_skip
        let ut = if unsup_left < active_trap { unsup_left } else { active_trap }
        let tp = if res.trap_pass > ut { res.trap_pass - ut } else { 0 }
        res.trap_pass = tp
        unsup_left -= ut
      }
      for res in results {
        if unsup_left <= 0 {
          break
        }
        let active_ret = res.ret_total - res.ret_skip
        let ur = if unsup_left < active_ret { unsup_left } else { active_ret }
        let rp = if res.ret_pass > ur { res.ret_pass - ur } else { 0 }
        res.ret_pass = rp
        unsup_left -= ur
      }
      true
    }
  }
}

///|
fn prepare_module(
  task : ModuleTask,
  external_data_threshold : Int32,
  strict_f32_snan : Bool,
  ssa : @w2m.SsaOptions,
) -> (ModuleResult, PreparedModule?) {
  let mod_id = "\{task.wast_name}_m\{task.mod_idx}"
  let res = ModuleResult::new(mod_id)
  let wasm_bytes = @sys.read_file(task.wasm_path)
  let m = @w2m.decode(wasm_bytes) catch {
    @w2m.DecodeError(msg) => {
      res.error = Some("DecodeError: " + msg)
      for c in task.commands {
        match json_get_string(c, "type") {
          Some("assert_return") => {
            res.ret_total += 1
            res.ret_fail += 1
          }
          Some("assert_trap") => res.trap_total += 1
          _ => ()
        }
      }
      return (res, None)
    }
  }

  // Skip modules requiring cross-module linking or non-func imports
  let mut needs_linking = false
  for imp in m.imports {
    if imp.module_name != "spectest" {
      needs_linking = true
      break
    }
    match imp.desc {
      Func(_) => ()
      _ => {
        needs_linking = true
        break
      }
    }
  }
  if needs_linking {
    res.skipped_reason = Some("imports/linking")
    for c in task.commands {
      match json_get_string(c, "type") {
        Some("assert_return") => {
          res.ret_total += 1
          res.record_ret_skip("module-skipped:imports/linking")
        }
        Some("assert_trap") => {
          res.trap_total += 1
          res.record_trap_skip("module-skipped:imports/linking")
        }
        _ => ()
      }
    }
    return (res, None)
  }

  // Probe transpile once with default module name to validate transpile_ok
  // and check whether external data_bin is emitted.
  let probe_cfg : @w2m.TranspileConfig = {
    ..@w2m.TranspileConfig::default("spec/\{pkg_safe_name(mod_id)}"),
    external_data_threshold,
  }
  let probe_out = @w2m.transpile_with_ssa(m, probe_cfg, ssa) catch {
    @w2m.TranspileError(msg) => {
      res.error = Some("TranspileError: " + msg)
      for c in task.commands {
        match json_get_string(c, "type") {
          Some("assert_return") => {
            res.ret_total += 1
            if command_expected_has_multivalue_v128(c) {
              res.record_ret_skip("multivalue-v128")
            } else {
              res.ret_fail += 1
            }
          }
          Some("assert_trap") => res.trap_total += 1
          _ => ()
        }
      }
      return (res, None)
    }
  }
  res.transpile_ok = true

  let data_bin_opt = match probe_out.data_bin {
    Some(b) => if b.length() > 0 { Some(b) } else { None }
    None => None
  }
  let mod_ctor = match data_bin_opt {
    Some(_) => "Module::new(data_bin=_spec_data_bin)"
    None => "Module::new()"
  }

  let has_state = m.tables.length() > 0 ||
    m.memories.length() > 0 ||
    m.globals.length() > 0
  let export_map = build_export_map(m.exports)

  let lines : Array[String] = []
  match data_bin_opt {
    Some(db) => {
      lines.push("///|")
      lines.push("let _spec_data_bin : Bytes = " + format_bytes_literal(db))
      lines.push("")
    }
    None => ()
  }
  lines.push("///|")
  lines.push("test \"spec_returns__\{mod_id}\" {")
  lines.push("  let m = \{mod_ctor}")
  lines.push("  ignore(m)")
  lines.push("  let fails : Array[String] = []")
  lines.push(
    "  let _host_quiets_f32_snan = Float::reinterpret_from_int(0x7FA00000).reinterpret_as_int() == 0x7FE00000",
  )
  lines.push("  ignore(_host_quiets_f32_snan)")

  let prior_calls : Array[String] = []
  let trap_tests : Array[String] = []
  let mut ret_idx = 0
  let mut trap_idx = 0

  for c in task.commands {
    let ctype = match json_get_string(c, "type") {
      Some(s) => s
      None => continue
    }
    let line_no = json_get_int(c, "line")
    let act = match json_obj_get(c, "action") {
      Some(Object(a)) => a
      _ => continue
    }
    if json_get_string(act, "module") is Some(_) {
      if ctype == "assert_return" {
        res.ret_total += 1
        res.record_ret_skip("action-module")
      } else if ctype == "assert_trap" {
        res.trap_total += 1
        res.record_trap_skip("action-module")
      }
      continue
    }
    let field = match json_get_string(act, "field") {
      Some(s) => s
      None => ""
    }
    let mname = match export_map.get(field) {
      Some(n) => n
      None => {
        if ctype == "assert_return" {
          res.ret_total += 1
          res.record_ret_skip("export-missing")
        } else if ctype == "assert_trap" {
          res.trap_total += 1
          res.record_trap_skip("export-missing")
        }
        continue
      }
    }

    let atype = match json_get_string(act, "type") {
      Some(s) => s
      None => continue
    }
    let raw_args = if atype == "invoke" {
      json_get_array(act, "args")
    } else {
      []
    }
    let call_expr = if atype == "invoke" {
      let fmt_args : Array[String] = []
      let mut bad_arg = false
      let mut bad_arg_reason = "arg-unsupported"
      for a in raw_args {
        match fmt_arg(a) {
          Some(s) => fmt_args.push(s)
          None => {
            bad_arg = true
            bad_arg_reason = if is_v128_json(a) {
              "arg-v128-unsupported"
            } else {
              "arg-unsupported"
            }
            break
          }
        }
      }
      if bad_arg {
        if ctype == "assert_return" {
          res.ret_total += 1
          res.record_ret_skip(bad_arg_reason)
        } else if ctype == "assert_trap" {
          res.trap_total += 1
          res.record_trap_skip(bad_arg_reason)
        }
        continue
      }
      let joined = @common.join_strings(fmt_args, ", ")
      "m.\{mname}(\{joined})"
    } else if atype == "get" {
      "m.\{mname}()"
    } else {
      continue
    }

    if ctype == "action" {
      lines.push("  ignore(\{call_expr})")
      if has_state {
        prior_calls.push("  ignore(\{call_expr})")
      }
    } else if ctype == "assert_return" {
      res.ret_total += 1
      let expected = json_get_array(c, "expected")
      if expected.length() == 0 {
        lines.push("  \{call_expr}")
        if has_state {
          prior_calls.push("  \{call_expr}")
        }
      } else if expected.length() == 1 {
        let vname = "_r\{ret_idx}"
        match fmt_check(vname, expected[0], raw_args, strict_f32_snan) {
          None => {
            res.record_ret_skip(
              if is_v128_json(expected[0]) {
                "expected-v128-unsupported"
              } else {
                "expected-unsupported"
              },
            )
            continue
          }
          Some(chk) => {
            lines.push("  let \{vname} = \{call_expr}")
            lines.push("  if !\{chk} { fails.push(\"L\{line_no}:\{mname}\") }")
            if has_state {
              prior_calls.push("  ignore(\{call_expr})")
            }
          }
        }
      } else {
        if command_expected_has_multivalue_v128(c) {
          // Phase 7 の多値戻り値対応までは v128 を含む多値結果を検証しない。
          // 合格扱いにせず skip として理由付きで集計する。
          res.record_ret_skip("multivalue-v128")
          continue
        }
        let vnames : Array[String] = []
        let chks : Array[String] = []
        let mut bad_chk = false
        for k = 0; k < expected.length(); k = k + 1 {
          let vn = "_r\{ret_idx}_\{k}"
          vnames.push(vn)
          match fmt_check(vn, expected[k], raw_args, strict_f32_snan) {
            Some(chk) => chks.push(chk)
            None => {
              bad_chk = true
              break
            }
          }
        }
        if bad_chk {
          res.record_ret_skip("expected-unsupported")
          continue
        }
        let v_csv = @common.join_strings(vnames, ", ")
        let cond = @common.join_strings(chks, " && ")
        lines.push("  let (\{v_csv}) = \{call_expr}")
        lines.push("  if !(\{cond}) { fails.push(\"L\{line_no}:\{mname}\") }")
        if has_state {
          prior_calls.push("  ignore(\{call_expr})")
        }
      }
      ret_idx += 1
    } else if ctype == "assert_trap" {
      res.trap_total += 1
      let tlines : Array[String] = [
        "///|",
        "test \"panic trap__\{mod_id}__\{trap_idx}_L\{line_no}\" {",
        "  let m = \{mod_ctor}",
      ]
      if has_state && prior_calls.length() <= 100 {
        for pc in prior_calls {
          tlines.push(pc)
        }
      }
      tlines.push("  ignore(\{call_expr})")
      tlines.push("}")
      trap_tests.push(@common.join_strings(tlines, "\n"))
      trap_idx += 1
    }
  }

  lines.push("  if fails.length() > 0 {")
  lines.push("    let sb = StringBuilder()")
  lines.push(
    "    sb.write_string(\"SPEC_FAILS[\{mod_id}]=\" + fails.length().to_string() + \":\")",
  )
  lines.push("    for i = 0; i < fails.length() && i < 8; i = i + 1 {")
  lines.push("      if i > 0 { sb.write_string(\",\") }")
  lines.push("      sb.write_string(fails[i])")
  lines.push("    }")
  lines.push("    fail(sb.to_string())")
  lines.push("  }")
  lines.push("}")

  let test_code = @common.join_strings(lines, "\n") +
    "\n\n" +
    @common.join_strings(trap_tests, "\n\n") +
    "\n"

  let pkg_name = pkg_safe_name(mod_id)
  (res, Some({ pkg_name, wasm_mod: m, test_code, base_res: res, }))
}

///|
fn test_code_uses_simd(test_code : String) -> Bool {
  test_code.contains("@simd.")
}

///|
/// 生成した spec テストが `@simd` を参照する場合だけ、テストを置くパッケージ
/// （`boot/moon.pkg`）へ import と実験的パッケージの許可・warnings 設定を足す。
/// 生成 chunk の `moon.pkg` と同じ設定（docs/simd/constraints.md §2.4）。
/// `@simd` を使わないテストでは入力をそのまま返す（既存の非 SIMD 生成物は不変）。
fn boot_pkg_with_simd_test(pkg : String) -> String {
  // 生成側（wasm2moon の emitter）が v128 global 等で既に @simd import と
  // experimental options を追加している場合は二重追加しない（options の重複で
  // moon check が E4192 になるため）。
  if find_substr(pkg, "moonbitlang/core/simd") >= 0 ||
    find_substr(pkg, "@simd") >= 0 {
    return pkg
  }
  let out = StringBuilder(capacity=pkg.length() + 160)
  let mut inserted = false
  let mut found_brace = false
  for ch in pkg {
    if !inserted && ch == '}' {
      out.write_string("  \"moonbitlang/core/simd\" @simd,\n")
      inserted = true
      found_brace = true
    }
    out.write_char(ch)
  }
  if !found_brace {
    return pkg
  }
  out.write_string(
    "\noptions(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\nwarnings = \"-1-2-10-14-15-29-37\"\n",
  )
  out.to_string()
}

///|
fn materialize_batch(
  work_root : String,
  batch_id : Int32,
  items : Array[PreparedModule],
  external_data_threshold : Int32,
  is_fallback : Bool,
  ssa : @w2m.SsaOptions,
) -> BatchJob {
  let prefix = if is_fallback { "solo" } else { "batch" }
  let batch_mod = "spec/\{prefix}_\{batch_id}"
  let batch_dir = @common.path_join(work_root, "\{prefix}_\{batch_id}")
  let _ = @sys.mkdir_p(batch_dir)
  let root_mod = "name = \"\{batch_mod}\"\nversion = \"0.1.0\"\npreferred_target = \"native\"\n"
  let _ = @sys.write_text(@common.path_join(batch_dir, "moon.mod"), root_mod)

  for item in items {
    let sub_mod_name = "\{batch_mod}/\{item.pkg_name}"
    let cfg : @w2m.TranspileConfig = {
      ..@w2m.TranspileConfig::default(sub_mod_name),
      external_data_threshold,
    }
    let out = @w2m.transpile_with_ssa(item.wasm_mod, cfg, ssa) catch {
      _ => continue
    }
    let needs_simd_test = test_code_uses_simd(item.test_code)
    let sub_dir = @common.path_join(batch_dir, item.pkg_name)
    let _ = @sys.mkdir_p(sub_dir)
    for f in out.files {
      if f.path == "moon.mod" {
        continue
      }
      let content = if f.path == "boot/moon.pkg" && needs_simd_test {
        boot_pkg_with_simd_test(f.content)
      } else {
        f.content
      }
      let fpath = @common.path_join(sub_dir, f.path)
      let _ = @sys.write_text(fpath, content)
    }
    let test_path = @common.path_join(sub_dir, "boot/spec_test.mbt")
    let _ = @sys.write_text(test_path, item.test_code)
  }

  { batch_dir, items, is_fallback, }
}

///|
fn run_batches_for_target(
  target : String,
  batches : Array[BatchJob],
  static_results : Array[ModuleResult],
  work_root : String,
  log_dir : String,
  jobs : Int32,
  external_data_threshold : Int32,
  ssa : @w2m.SsaOptions,
) -> TargetReport {
  let t0 = @sys.now_ms()
  let all_results : Array[ModuleResult] = []
  for sr in static_results {
    all_results.push(sr.clone_base())
  }

  // Queue of (BatchJob, Array[ModuleResult]) so fallback jobs can append dynamically
  let queue : Array[(BatchJob, Array[ModuleResult])] = []
  for b in batches {
    let b_res : Array[ModuleResult] = []
    for item in b.items {
      let mr = item.base_res.clone_base()
      all_results.push(mr)
      b_res.push(mr)
    }
    queue.push((b, b_res))
  }

  let active : Map[Int64, RunningBatchJob] = Map([])
  let mut next_idx = 0
  let mut next_fallback_id = 100000

  while next_idx < queue.length() || active.length() > 0 {
    while next_idx < queue.length() && active.length() < jobs {
      let (bjob, bres) = queue[next_idx]
      let jid = next_idx
      next_idx += 1
      let out_log = @common.path_join(log_dir, "\{target}_job_\{jid}.out")
      let err_log = @common.path_join(log_dir, "\{target}_job_\{jid}.err")
      let pid = @sys.spawn_cmd(
        ["moon", "test", "--target", target],
        bjob.batch_dir,
        out_log,
        err_log,
      )
      if pid <= 0L {
        for r in bres {
          r.compile_ok = false
          r.error = Some("failed to spawn moon test")
          r.ret_fail = r.ret_total - r.ret_skip
        }
      } else {
        active[pid] = { job: bjob, results: bres, out_log, err_log, }
      }
    }
    if active.length() > 0 {
      let (pid, _) = @sys.wait_any()
      match active.get(pid) {
        Some(rjob) => {
          active.remove(pid)
          let stdout = if @sys.is_file(rjob.out_log) {
            @sys.read_text(rjob.out_log)
          } else {
            ""
          }
          let stderr = if @sys.is_file(rjob.err_log) {
            @sys.read_text(rjob.err_log)
          } else {
            ""
          }
          let combined = stdout + "\n" + stderr
          let ok = apply_batch_output(combined, rjob.results)
          if !ok {
            if rjob.job.items.length() > 1 && !rjob.job.is_fallback {
              // Batch failed to compile: isolate by running each module solo.
              for k = 0; k < rjob.job.items.length(); k = k + 1 {
                let item = rjob.job.items[k]
                let mr = rjob.results[k]
                let fb_id = next_fallback_id
                next_fallback_id += 1
                let solo = materialize_batch(
                  work_root,
                  fb_id,
                  [item],
                  external_data_threshold,
                  true,
                  ssa,
                )
                queue.push((solo, [mr]))
              }
            } else {
              let err_msg = classify_compile_error(combined)
              for r in rjob.results {
                r.compile_ok = false
                r.error = Some(err_msg)
                r.ret_fail = r.ret_total - r.ret_skip
              }
            }
          }
        }
        None => ()
      }
    }
  }

  all_results.sort_by(fn(a, b) { a.mod_id.compare(b.mod_id) })
  { target, results: all_results, elapsed_ms: @sys.now_ms() - t0, }
}

///|
/// `--check-negative` の対象 1 件（binary の assert_invalid / assert_malformed）。
struct NegativeCase {
  path : String
  line : Int32
  expected : String
}

///|
/// 負例検査の結果（区分ごとの件数と、`--negative-details` 用の各件の結末）。
struct NegativeCheckResult {
  decode_rejected : Int32
  transpile_rejected : Int32
  accepted : Int32
  outcomes : Array[(Int32, String)]
}

///|
/// 負例モジュール 1 件を検査し、`0` = decode 拒否、`1` = transpile 拒否、
/// `2` = 受理（負例として失敗）を返す。あわせて拒否時のエラー文字列
/// （受理なら空文字列）を返す。decode と transpile を分けるのは、
/// SSA モードでの拒否理由（Legacy の SIMD 拒否など）の取り違えを避けるため。
fn classify_negative_module(
  path : String,
  index : Int32,
  ssa : @w2m.SsaOptions,
) -> (Int32, String) {
  let raw = @sys.read_file(path)
  let m = @w2m.decode(raw) catch { e => return (0, "\{e}") }
  let cfg : @w2m.TranspileConfig = {
    ..@w2m.TranspileConfig::default("spec/neg_\{index}"),
    external_data_threshold: 2147483647,
  }
  let _ = @w2m.transpile_with_ssa(m, cfg, ssa) catch { e => return (1, "\{e}") }
  (2, "")
}

///|
/// 負例の集計。`--ssa` と同じ設定で `decode` → `transpile_with_ssa` を実行する。
fn check_negative_modules(
  cases : Array[NegativeCase],
  ssa : @w2m.SsaOptions,
) -> NegativeCheckResult {
  let mut decode_rejected = 0
  let mut transpile_rejected = 0
  let mut accepted = 0
  let outcomes : Array[(Int32, String)] = []
  for i = 0; i < cases.length(); i = i + 1 {
    let (kind, err) = classify_negative_module(cases[i].path, i, ssa)
    outcomes.push((kind, err))
    match kind {
      0 => decode_rejected += 1
      1 => transpile_rejected += 1
      _ => accepted += 1
    }
  }
  { decode_rejected, transpile_rejected, accepted, outcomes, }
}

///|
/// 負例検査の区分ラベル（`--negative-details` の表示用）。
fn negative_kind_label(kind : Int32) -> String {
  match kind {
    0 => "decode-reject"
    1 => "transpile-reject"
    _ => "accepted"
  }
}

///|
/// `--negative-details` の 1 行を組み立てる。
/// 例: `[transpile-reject] simd_align/simd_align.44.wasm (L54, expected "..."): invalid wasm: ...`
/// 受理（負例として失敗）のときはエラー文言を付けない。
fn format_negative_detail(
  label : String,
  line : Int32,
  expected : String,
  kind : Int32,
  error : String,
) -> String {
  let loc = if line > 0 {
    " (L\{line}, expected \"\{expected}\")"
  } else {
    " (expected \"\{expected}\")"
  }
  let head = "[\{negative_kind_label(kind)}] \{label}\{loc}"
  if kind == 2 {
    head
  } else {
    head + ": " + error
  }
}

///|
/// `path` から `spec_json_dir` の前置きを除いた表示用ラベル。
fn negative_case_label(base : String, path : String) -> String {
  if base.length() > 0 && path.has_prefix(base) {
    let rest = path[base.length():]
    if base.has_suffix("/") {
      return rest.to_owned()
    }
    if rest.has_prefix("/") {
      return rest[1:].to_owned()
    }
  }
  path.to_string()
}

///|
/// `--negative-details` の一覧を出力する。
fn print_negative_details(
  title : String,
  spec_json_dir : String,
  cases : Array[NegativeCase],
  outcomes : Array[(Int32, String)],
) -> Unit {
  if cases.length() == 0 {
    return
  }
  println("")
  println("--- \{title} details (\{cases.length()} case(s)) ---")
  for i = 0; i < cases.length() && i < outcomes.length(); i = i + 1 {
    let c = cases[i]
    let (kind, err) = outcomes[i]
    println(
      format_negative_detail(
        negative_case_label(spec_json_dir, c.path),
        c.line,
        c.expected,
        kind,
        err,
      ),
    )
  }
}

///|
fn format_pct(num : Int32, den : Int32) -> String {
  if den <= 0 {
    return "0.0%"
  }
  let tenths = (num.to_int64() * 1000L + den.to_int64() / 2L) / den.to_int64()
  let whole = tenths / 10L
  let frac = tenths % 10L
  "\{whole}.\{frac}%"
}

///|
fn escape_json_str(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 4)
  sb.write_char('"')
  for ch in s {
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else if ch == '\r' {
      sb.write_string("\\r")
    } else if ch == '\t' {
      sb.write_string("\\t")
    } else {
      sb.write_char(ch)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
struct TargetStats {
  mods_total : Int32
  mods_skipped : Int32
  mods_transpile_ok : Int32
  mods_compile_ok : Int32
  ret_total : Int32
  ret_pass : Int32
  ret_skip : Int32
  trap_total : Int32
  trap_pass : Int32
  trap_skip : Int32
  ret_skip_reasons : Array[(String, Int32)]
  trap_skip_reasons : Array[(String, Int32)]
  errors : Array[(String, Int32)]
}

///|
fn aggregate_report(rep : TargetReport) -> TargetStats {
  let mut mods_total = 0
  let mut mods_skipped = 0
  let mut mods_transpile_ok = 0
  let mut mods_compile_ok = 0
  let mut ret_total = 0
  let mut ret_pass = 0
  let mut ret_skip = 0
  let mut trap_total = 0
  let mut trap_pass = 0
  let mut trap_skip = 0
  let error_counts : Map[String, Int32] = Map([])
  let ret_reason_counts : Map[String, Int32] = Map([])
  let trap_reason_counts : Map[String, Int32] = Map([])

  for r in rep.results {
    mods_total += 1
    if r.skipped_reason is Some(_) {
      mods_skipped += 1
    }
    if r.transpile_ok {
      mods_transpile_ok += 1
    }
    if r.compile_ok {
      mods_compile_ok += 1
    }
    ret_total += r.ret_total
    ret_pass += r.ret_pass
    ret_skip += r.ret_skip
    trap_total += r.trap_total
    trap_pass += r.trap_pass
    trap_skip += r.trap_skip
    for reason in r.ret_skip_reasons {
      let prev = match ret_reason_counts.get(reason) {
        Some(c) => c
        None => 0
      }
      ret_reason_counts[reason] = prev + 1
    }
    for reason in r.trap_skip_reasons {
      let prev = match trap_reason_counts.get(reason) {
        Some(c) => c
        None => 0
      }
      trap_reason_counts[reason] = prev + 1
    }
    match r.error {
      Some(err) => {
        let prev = match error_counts.get(err) {
          Some(c) => c
          None => 0
        }
        error_counts[err] = prev + 1
      }
      None => ()
    }
  }

  let err_list : Array[(String, Int32)] = []
  error_counts.each(fn(k, v) { err_list.push((k, v)) })
  err_list.sort_by(fn(a, b) { b.1.compare(a.1) })
  let ret_reason_list : Array[(String, Int32)] = []
  ret_reason_counts.each(fn(k, v) { ret_reason_list.push((k, v)) })
  ret_reason_list.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  let trap_reason_list : Array[(String, Int32)] = []
  trap_reason_counts.each(fn(k, v) { trap_reason_list.push((k, v)) })
  trap_reason_list.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })

  {
    mods_total,
    mods_skipped,
    mods_transpile_ok,
    mods_compile_ok,
    ret_total,
    ret_pass,
    ret_skip,
    trap_total,
    trap_pass,
    trap_skip,
    ret_skip_reasons: ret_reason_list,
    trap_skip_reasons: trap_reason_list,
    errors: err_list,
  }
}

///|
fn print_target_summary(rep : TargetReport, st : TargetStats) -> Unit {
  let runnable = st.mods_total - st.mods_skipped
  let active_ret = st.ret_total - st.ret_skip
  let active_trap = st.trap_total - st.trap_skip
  let active_all = active_ret + active_trap
  let pass_all = st.ret_pass + st.trap_pass

  println("")
  println("=== SUMMARY (target=\{rep.target}) ===")
  println("Elapsed: \{@common.format_elapsed_ms(rep.elapsed_ms)}")
  println(
    "Modules: \{st.mods_total} total, \{st.mods_skipped} skipped (linking/imports), \{runnable} runnable",
  )
  if runnable > 0 {
    println(
      "  Transpile OK: \{st.mods_transpile_ok}/\{runnable} (\{format_pct(st.mods_transpile_ok, runnable)})",
    )
    println(
      "  Compile OK:   \{st.mods_compile_ok}/\{runnable} (\{format_pct(st.mods_compile_ok, runnable)})",
    )
  }
  if st.ret_total > 0 {
    println(
      "assert_return: \{st.ret_pass}/\{active_ret} (\{format_pct(st.ret_pass, active_ret)}) [skipped: \{st.ret_skip}]",
    )
    if st.ret_skip_reasons.length() > 0 {
      let sb = StringBuilder()
      for i = 0; i < st.ret_skip_reasons.length(); i = i + 1 {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(
          "\{st.ret_skip_reasons[i].0}=\{st.ret_skip_reasons[i].1}",
        )
      }
      println("  assert_return skip reasons: \{sb.to_string()}")
    }
  }
  if st.trap_total > 0 {
    println(
      "assert_trap:   \{st.trap_pass}/\{active_trap} (\{format_pct(st.trap_pass, active_trap)}) [skipped: \{st.trap_skip}]",
    )
    if st.trap_skip_reasons.length() > 0 {
      let sb = StringBuilder()
      for i = 0; i < st.trap_skip_reasons.length(); i = i + 1 {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_string(
          "\{st.trap_skip_reasons[i].0}=\{st.trap_skip_reasons[i].1}",
        )
      }
      println("  assert_trap skip reasons: \{sb.to_string()}")
    }
  }
  if active_all > 0 {
    println(
      "OVERALL EXEC:  \{pass_all}/\{active_all} (\{format_pct(pass_all, active_all)})",
    )
  }

  if st.errors.length() > 0 {
    println("")
    println("Top module errors (\{rep.target}):")
    let max_err = if st.errors.length() < 15 { st.errors.length() } else { 15 }
    for i = 0; i < max_err; i = i + 1 {
      let (err, cnt) = st.errors[i]
      println("  \{cnt}x  \{err}")
    }
  }
}

///|
fn diff_target_reports(
  js_rep : TargetReport,
  nat_rep : TargetReport,
) -> Array[String] {
  let nat_map : Map[String, ModuleResult] = Map([])
  for r in nat_rep.results {
    nat_map[r.mod_id] = r
  }
  let diffs : Array[String] = []
  for jr in js_rep.results {
    if jr.skipped_reason is Some(_) {
      continue
    }
    match nat_map.get(jr.mod_id) {
      None => diffs.push("\{jr.mod_id}: missing in native report")
      Some(nr) =>
        if jr.compile_ok != nr.compile_ok || jr.ret_pass != nr.ret_pass {
          diffs.push(
            "\{jr.mod_id}: js(compile=\{jr.compile_ok}, ret=\{jr.ret_pass}/\{jr.ret_total - jr.ret_skip}) != native(compile=\{nr.compile_ok}, ret=\{nr.ret_pass}/\{nr.ret_total - nr.ret_skip})",
          )
        }
    }
  }
  diffs
}

///|
fn format_target_baseline_json(rep : TargetReport, st : TargetStats) -> String {
  let sb = StringBuilder(capacity=4096)
  let active_ret = st.ret_total - st.ret_skip
  let active_trap = st.trap_total - st.trap_skip
  sb.write_string("    {\n")
  sb.write_string("      \"mods_total\": \{st.mods_total},\n")
  sb.write_string("      \"mods_skipped\": \{st.mods_skipped},\n")
  sb.write_string("      \"transpile_ok\": \{st.mods_transpile_ok},\n")
  sb.write_string("      \"compile_ok\": \{st.mods_compile_ok},\n")
  sb.write_string("      \"ret_pass\": \{st.ret_pass},\n")
  sb.write_string("      \"ret_active\": \{active_ret},\n")
  sb.write_string("      \"trap_pass\": \{st.trap_pass},\n")
  sb.write_string("      \"trap_active\": \{active_trap},\n")
  sb.write_string("      \"modules\": {\n")
  for i = 0; i < rep.results.length(); i = i + 1 {
    let r = rep.results[i]
    let comma = if i + 1 < rep.results.length() { "," } else { "" }
    let r_act = r.ret_total - r.ret_skip
    let t_act = r.trap_total - r.trap_skip
    let sk = r.skipped_reason is Some(_)
    sb.write_string(
      "        \{escape_json_str(r.mod_id)}: {\"compile_ok\": \{r.compile_ok}, \"skipped\": \{sk}, \"ret_pass\": \{r.ret_pass}, \"ret_active\": \{r_act}, \"trap_pass\": \{r.trap_pass}, \"trap_active\": \{t_act}}\{comma}\n",
    )
  }
  sb.write_string("      }\n")
  sb.write_string("    }")
  sb.to_string()
}

///|
fn format_baseline_document(
  target_arg : String,
  reports : Array[(TargetReport, TargetStats)],
) -> String {
  let sb = StringBuilder(capacity=8192)
  sb.write_string("{\n")
  sb.write_string("  \"target\": \{escape_json_str(target_arg)},\n")
  sb.write_string("  \"targets\": {\n")
  for i = 0; i < reports.length(); i = i + 1 {
    let (rep, st) = reports[i]
    let comma = if i + 1 < reports.length() { "," } else { "" }
    sb.write_string("    \{escape_json_str(rep.target)}:\n")
    sb.write_string(format_target_baseline_json(rep, st))
    sb.write_string("\{comma}\n")
  }
  sb.write_string("  }\n")
  sb.write_string("}\n")
  sb.to_string()
}

///|
fn json_get_bool(obj : Map[String, Json], key : String) -> Bool {
  match obj.get(key) {
    Some(True) => true
    _ => false
  }
}

///|
fn check_baseline_ratchet(
  baseline_text : String,
  reports : Array[TargetReport],
) -> Result[(Array[String], Array[String]), String] {
  let parsed = @json.parse(baseline_text) catch {
    e => return Err("failed to parse baseline JSON: \{e}")
  }
  let targets_obj = match parsed {
    Object(root) =>
      match root.get("targets") {
        Some(Object(t)) => t
        _ => return Err("baseline JSON missing 'targets' object")
      }
    _ => return Err("baseline JSON root must be an object")
  }
  let regressions : Array[String] = []
  let improvements : Array[String] = []
  for rep in reports {
    let base_target = match targets_obj.get(rep.target) {
      Some(Object(o)) => o
      _ => continue
    }
    let base_mods = match base_target.get("modules") {
      Some(Object(m)) => m
      _ => continue
    }
    let cur_map : Map[String, ModuleResult] = Map([])
    for r in rep.results {
      cur_map[r.mod_id] = r
    }
    for r in rep.results {
      match base_mods.get(r.mod_id) {
        Some(Object(bm)) => {
          let b_skip = json_get_bool(bm, "skipped")
          if b_skip {
            continue
          }
          let b_compile = json_get_bool(bm, "compile_ok")
          let b_ret = json_get_int(bm, "ret_pass")
          let b_trap = json_get_int(bm, "trap_pass")
          if b_compile && !r.compile_ok {
            regressions.push(
              "[\{rep.target}] \{r.mod_id}: compile_ok regressed (true -> false)",
            )
          }
          if r.ret_pass < b_ret {
            regressions.push(
              "[\{rep.target}] \{r.mod_id}: ret_pass regressed (\{b_ret} -> \{r.ret_pass})",
            )
          } else if r.ret_pass > b_ret {
            improvements.push(
              "[\{rep.target}] \{r.mod_id}: ret_pass improved (\{b_ret} -> \{r.ret_pass})",
            )
          }
          if r.trap_pass < b_trap {
            regressions.push(
              "[\{rep.target}] \{r.mod_id}: trap_pass regressed (\{b_trap} -> \{r.trap_pass})",
            )
          } else if r.trap_pass > b_trap {
            improvements.push(
              "[\{rep.target}] \{r.mod_id}: trap_pass improved (\{b_trap} -> \{r.trap_pass})",
            )
          }
        }
        _ => ()
      }
    }
  }
  Ok((regressions, improvements))
}

///|
fn main {
  let raw_args = @env.args()
  let cli_args : Array[String] = []
  for i = 1; i < raw_args.length(); i = i + 1 {
    cli_args.push(raw_args[i])
  }
  let args = match parse_args(cli_args) {
    Ok(a) => a
    Err(msg) => {
      println(msg)
      print_usage()
      @env.exit(1)
    }
  }
  if args.show_help {
    print_usage()
    return
  }

  let ssa_opts = ssa_options_for(args.ssa)
  let t0 = @sys.now_ms()
  let filter_set : Map[String, Bool] = Map([])
  for f in args.filter {
    filter_set[f] = true
  }

  let json_entries : Array[(String, String, String)] = []
  for sub in @sys.list_dir(args.spec_json_dir) {
    let subdir = @common.path_join(args.spec_json_dir, sub)
    if !@sys.is_dir(subdir) {
      continue
    }
    for fname in @sys.list_dir(subdir) {
      if !fname.has_suffix(".json") {
        continue
      }
      let chars = fname.to_array()
      let wast_name = @common.slice_chars(chars, 0, chars.length() - 5)
      if filter_set.length() > 0 && !filter_set.contains(wast_name) {
        continue
      }
      json_entries.push((wast_name, subdir, @common.path_join(subdir, fname)))
    }
  }
  json_entries.sort_by(fn(a, b) { a.0.compare(b.0) })

  let tasks : Array[ModuleTask] = []
  let neg_malformed : Array[NegativeCase] = []
  let neg_invalid : Array[NegativeCase] = []
  let mut neg_malformed_text = 0

  for entry in json_entries {
    let (wast_name, jdir, jpath) = entry
    let raw_text = @sys.read_text(jpath)
    let parsed = @json.parse(raw_text) catch {
      e => {
        println("warning: failed to parse \{jpath}: \{e}")
        continue
      }
    }
    let cmds = match parsed {
      Object(root) => json_get_array(root, "commands")
      _ => []
    }
    let mut cur_mod : String? = None
    let mut cur_cmds : Array[Map[String, Json]] = []
    let mut mod_idx = 0

    for item in cmds {
      let c = match item {
        Object(o) => o
        _ => continue
      }
      let ct = match json_get_string(c, "type") {
        Some(s) => s
        None => continue
      }
      if ct == "module" {
        match cur_mod {
          Some(mp) =>
            if cur_cmds.length() > 0 {
              tasks.push({
                wast_name,
                mod_idx,
                wasm_path: mp,
                commands: cur_cmds,
              })
              mod_idx += 1
            }
          None => ()
        }
        let mtype = match json_get_string(c, "module_type") {
          Some(s) => s
          None => "binary"
        }
        if mtype == "binary" {
          match json_get_string(c, "filename") {
            Some(fn_name) => {
              cur_mod = Some(@common.path_join(jdir, fn_name))
              cur_cmds = []
            }
            None => {
              cur_mod = None
              cur_cmds = []
            }
          }
        } else {
          cur_mod = None
          cur_cmds = []
        }
      } else if ct == "assert_return" || ct == "assert_trap" || ct == "action" {
        if cur_mod is Some(_) {
          cur_cmds.push(c)
        }
      } else if ct == "assert_malformed" {
        if json_get_string(c, "module_type") == Some("binary") {
          match json_get_string(c, "filename") {
            Some(fn_name) =>
              neg_malformed.push({
                path: @common.path_join(jdir, fn_name),
                line: json_get_int(c, "line"),
                expected: match json_get_string(c, "text") {
                  Some(t) => t
                  None => ""
                },
              })
            None => ()
          }
        } else {
          // text 形式は wast2json が .wat を残すだけで binary 化されないため
          // --check-negative の対象外。件数だけ数えて注記する。
          neg_malformed_text += 1
        }
      } else if ct == "assert_invalid" {
        let mtype = match json_get_string(c, "module_type") {
          Some(s) => s
          None => "binary"
        }
        if mtype == "binary" {
          match json_get_string(c, "filename") {
            Some(fn_name) =>
              neg_invalid.push({
                path: @common.path_join(jdir, fn_name),
                line: json_get_int(c, "line"),
                expected: match json_get_string(c, "text") {
                  Some(t) => t
                  None => ""
                },
              })
            None => ()
          }
        }
      }
    }
    match cur_mod {
      Some(mp) =>
        if cur_cmds.length() > 0 {
          tasks.push({ wast_name, mod_idx, wasm_path: mp, commands: cur_cmds, })
        }
      None => ()
    }
  }

  println(
    "Running \{tasks.length()} module blocks across \{json_entries.length()} .wast files (target=\{args.target}, ssa=\{args.ssa}, jobs=\{args.jobs}, batch_size=\{args.batch_size})...",
  )

  let work_root = @sys.mkdtemp("w2m_spec_")
  let log_dir = @common.path_join(work_root, "_logs")
  let _ = @sys.mkdir_p(log_dir)

  let static_results : Array[ModuleResult] = []
  let prepared : Array[PreparedModule] = []

  for task in tasks {
    let (res, prep_opt) = prepare_module(
      task,
      args.external_data_threshold,
      args.strict_f32_snan,
      ssa_opts,
    )
    match prep_opt {
      Some(p) => prepared.push(p)
      None => static_results.push(res)
    }
  }

  // Group prepared modules into batches sharing a single moon.mod
  let batches : Array[BatchJob] = []
  let mut bi = 0
  let mut b_idx = 0
  while bi < prepared.length() {
    let chunk : Array[PreparedModule] = []
    let mut k = 0
    while k < args.batch_size && bi < prepared.length() {
      chunk.push(prepared[bi])
      bi += 1
      k += 1
    }
    batches.push(
      materialize_batch(
        work_root,
        b_idx,
        chunk,
        args.external_data_threshold,
        false,
        ssa_opts,
      ),
    )
    b_idx += 1
  }

  let targets : Array[String] = if args.target == "both" {
    ["js", "native"]
  } else {
    [args.target]
  }

  let reports : Array[(TargetReport, TargetStats)] = []
  let raw_reports : Array[TargetReport] = []
  for tgt in targets {
    let rep = run_batches_for_target(
      tgt,
      batches,
      static_results,
      work_root,
      log_dir,
      args.jobs,
      args.external_data_threshold,
      ssa_opts,
    )
    let st = aggregate_report(rep)
    print_target_summary(rep, st)
    reports.push((rep, st))
    raw_reports.push(rep)
  }

  let mut neg_m_pass = 0
  let mut neg_m_fail = 0
  let mut neg_i_pass = 0
  let mut neg_i_fail = 0
  if args.check_negative {
    let mres = check_negative_modules(neg_malformed, ssa_opts)
    let ires = check_negative_modules(neg_invalid, ssa_opts)
    let m_decode = mres.decode_rejected
    let m_transpile = mres.transpile_rejected
    let m_accepted = mres.accepted
    let i_decode = ires.decode_rejected
    let i_transpile = ires.transpile_rejected
    let i_accepted = ires.accepted
    neg_m_pass = m_decode + m_transpile
    neg_m_fail = m_accepted
    neg_i_pass = i_decode + i_transpile
    neg_i_fail = i_accepted
    let mt = neg_m_pass + neg_m_fail
    let it = neg_i_pass + neg_i_fail
    println("")
    if mt > 0 || neg_malformed_text > 0 {
      println(
        "assert_malformed (bin, ssa=\{args.ssa}): \{neg_m_pass}/\{mt} (\{format_pct(neg_m_pass, mt)}) [decode-reject=\{m_decode}, transpile-reject=\{m_transpile}, fail=\{neg_m_fail}]",
      )
    }
    if neg_malformed_text > 0 {
      println(
        "assert_malformed (text): \{neg_malformed_text} case(s) ignored (out of scope: wast2json emits .wat; only binary malformed modules are checked)",
      )
    }
    if it > 0 {
      println(
        "assert_invalid (ssa=\{args.ssa}): \{neg_i_pass}/\{it} (\{format_pct(neg_i_pass, it)}) [decode-reject=\{i_decode}, transpile-reject=\{i_transpile}, fail=\{neg_i_fail}]",
      )
    }
    if args.negative_details {
      print_negative_details(
        "assert_malformed (bin, ssa=\{args.ssa})",
        args.spec_json_dir,
        neg_malformed,
        mres.outcomes,
      )
      print_negative_details(
        "assert_invalid (ssa=\{args.ssa})",
        args.spec_json_dir,
        neg_invalid,
        ires.outcomes,
      )
    }
  }

  let _ = @sys.remove_dir_all(work_root)
  let total_elapsed_ms = @sys.now_ms() - t0
  if targets.length() > 1 {
    println("")
    println("Total elapsed: \{@common.format_elapsed_ms(total_elapsed_ms)}")
  }

  let mut exit_code = 0

  if args.target == "both" && raw_reports.length() == 2 {
    let diffs = diff_target_reports(raw_reports[0], raw_reports[1])
    println("")
    if diffs.length() == 0 {
      println("=== TARGET DIFF (js vs native): 0 divergences ===")
    } else {
      println(
        "=== TARGET DIFF (js vs native): \{diffs.length()} divergence(s) ===",
      )
      for d in diffs {
        println("  DIFF: \{d}")
      }
      if args.fail_on_target_diff {
        exit_code = 1
      }
    }
  }

  if args.write_baseline.length() > 0 {
    let doc = format_baseline_document(args.target, reports)
    let _ = @sys.write_text(args.write_baseline, doc)
    println("Wrote baseline to \{args.write_baseline}")
  }

  if args.baseline.length() > 0 {
    if !@sys.is_file(args.baseline) {
      println("error: baseline file not found: \{args.baseline}")
      @env.exit(1)
    }
    let btext = @sys.read_text(args.baseline)
    match check_baseline_ratchet(btext, raw_reports) {
      Err(msg) => {
        println("error: \{msg}")
        exit_code = 1
      }
      Ok((regs, imps)) => {
        println("")
        if imps.length() > 0 {
          println(
            "=== BASELINE RATCHET: \{imps.length()} improvement(s) (update with --write-baseline) ===",
          )
          let max_i = if imps.length() < 10 { imps.length() } else { 10 }
          for i = 0; i < max_i; i = i + 1 {
            println("  + \{imps[i]}")
          }
        }
        if regs.length() == 0 {
          println("=== BASELINE RATCHET: OK (0 regressions) ===")
        } else {
          println(
            "=== BASELINE RATCHET: FAILED (\{regs.length()} regression(s)) ===",
          )
          for r in regs {
            println("  - \{r}")
          }
          exit_code = 1
        }
      }
    }
  }

  if args.out_json.length() > 0 {
    let (_, primary_st) = reports[0]
    let active_ret = primary_st.ret_total - primary_st.ret_skip
    let active_trap = primary_st.trap_total - primary_st.trap_skip
    let sb = StringBuilder(capacity=8192)
    sb.write_string("{\n")
    sb.write_string("  \"target\": \{escape_json_str(args.target)},\n")
    sb.write_string("  \"elapsed_ms\": \{total_elapsed_ms},\n")
    sb.write_string("  \"mods_total\": \{primary_st.mods_total},\n")
    sb.write_string("  \"mods_skipped\": \{primary_st.mods_skipped},\n")
    sb.write_string("  \"transpile_ok\": \{primary_st.mods_transpile_ok},\n")
    sb.write_string("  \"compile_ok\": \{primary_st.mods_compile_ok},\n")
    sb.write_string("  \"ret_pass\": \{primary_st.ret_pass},\n")
    sb.write_string("  \"ret_active\": \{active_ret},\n")
    sb.write_string("  \"ret_skip\": \{primary_st.ret_skip},\n")
    sb.write_string("  \"trap_pass\": \{primary_st.trap_pass},\n")
    sb.write_string("  \"trap_active\": \{active_trap},\n")
    sb.write_string("  \"trap_skip\": \{primary_st.trap_skip},\n")
    sb.write_string("  \"errors\": [\n")
    for i = 0; i < primary_st.errors.length(); i = i + 1 {
      let (err, cnt) = primary_st.errors[i]
      let comma = if i + 1 < primary_st.errors.length() { "," } else { "" }
      sb.write_string(
        "    {\"error\": \{escape_json_str(err)}, \"count\": \{cnt}}\{comma}\n",
      )
    }
    sb.write_string("  ],\n")
    sb.write_string("  \"targets\": {\n")
    for i = 0; i < reports.length(); i = i + 1 {
      let (rep, st) = reports[i]
      let comma = if i + 1 < reports.length() { "," } else { "" }
      sb.write_string("    \{escape_json_str(rep.target)}:\n")
      sb.write_string(format_target_baseline_json(rep, st))
      sb.write_string("\{comma}\n")
    }
    sb.write_string("  }\n")
    sb.write_string("}\n")
    let _ = @sys.write_text(args.out_json, sb.to_string())
  }

  if exit_code != 0 {
    @env.exit(exit_code)
  }
}
