///|
fn substr_eq(s : String, pos : Int32, pat : String) -> Bool {
  let pn = pat.length()
  if pos + pn > s.length() {
    return false
  }
  for k = 0; k < pn; k = k + 1 {
    if s.code_unit_at(pos + k) != pat.code_unit_at(k) {
      return false
    }
  }
  true
}

///|
/// Pure MoonBit single-file ESM bundler and static call devirtualizer for
/// split-compiled JS chunks (`tools/build_split_js --bundle`).
///
/// Takes pre-minified chunks (where local temporaries are shortened and
/// `rt.fn_sig_S[slot]` bounds-check wrappers are already collapsed, while
/// canonical `_M0*` / `$oob` globals remain intact), then:
/// 1. Deduplicates identical top-level runtime/stdlib declarations across chunks.
/// 2. Collects `(sig, slot) -> fn_name` registrations from `register_chunk` bodies.
/// 3. Devirtualizes static `rt.fn_sig_<S>[<slot>](` calls into direct local
///    calls `<fn>(` (skipping any slots in `override_slots` or ambiguous slots),
///    while preserving `rt.fn_sig_<S>[<slot>]=<fn>;` registrations so
///    `call_indirect`, host entrypoints, and runtime overrides continue to work.
/// 4. Emits a single `export{registerAll};` entrypoint and runs global BigInt
///    dedup, global frequency-based `_M0*` mangling, helper aliasing, and
///    `let`/`var` declaration merging.
pub(all) struct JsBundleResult {
  code : String
  deduped_decls : Int32
  devirtualized_calls : Int32
  registered_slots : Int32
}

///|
fn is_bundle_ws(c : Int32) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13
}

///|
/// Split a JS chunk into top-level statements/declarations, properly tracking
/// strings, comments, `{...}`, and `(...)` nesting.
fn split_js_top_level_stmts(src : String) -> Array[String] {
  let stmts : Array[String] = []
  let n = src.length()
  let mut i = 0
  while i < n {
    while i < n && is_bundle_ws(src.code_unit_at(i).to_int()) {
      i += 1
    }
    if i >= n {
      break
    }
    let start = i
    let mut bdepth = 0
    let mut pdepth = 0
    while i < n {
      let c = src.code_unit_at(i).to_int()
      if c == 34 || c == 39 || c == 96 {
        i = skip_js_string(src, i)
        continue
      }
      if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 47 {
        i += 2
        while i < n && src.code_unit_at(i).to_int() != 10 {
          i += 1
        }
        continue
      }
      if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 42 {
        i += 2
        while i + 1 < n {
          if src.code_unit_at(i).to_int() == 42 &&
            src.code_unit_at(i + 1).to_int() == 47 {
            i += 2
            break
          }
          i += 1
        }
        continue
      }
      if c == 123 {
        bdepth += 1
      } else if c == 125 {
        if bdepth > 0 {
          bdepth -= 1
        }
        if bdepth == 0 && pdepth == 0 {
          i += 1
          if i < n && src.code_unit_at(i).to_int() == 59 {
            i += 1
          }
          break
        }
      } else if c == 40 {
        pdepth += 1
      } else if c == 41 {
        if pdepth > 0 {
          pdepth -= 1
        }
      } else if c == 59 && bdepth == 0 && pdepth == 0 {
        i += 1
        break
      }
      i += 1
    }
    if i > start {
      stmts.push(slice_str(src, start, i))
    }
  }
  stmts
}

///|
/// Parse `export{<fn> as register_chunk}` (with optional whitespace and `;`)
/// and return `Some(<fn>)` if matched.
fn parse_register_chunk_export(stmt : String) -> String? {
  let n = stmt.length()
  if !stmt.has_prefix("export") {
    return None
  }
  let mut i = 6
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if i >= n || stmt.code_unit_at(i).to_int() != 123 {
    return None
  }
  i += 1
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if i >= n || !is_js_ident_start(stmt.code_unit_at(i).to_int()) {
    return None
  }
  let fn_start = i
  i += 1
  while i < n && is_js_ident_part(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  let fn_name = slice_str(stmt, fn_start, i)
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if !substr_eq(stmt, i, "as") {
    return None
  }
  i += 2
  if i >= n || !is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    return None
  }
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if !substr_eq(stmt, i, "register_chunk") {
    return None
  }
  i += 14
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if i >= n || stmt.code_unit_at(i).to_int() != 125 {
    return None
  }
  Some(fn_name)
}

///|
/// Extract the declared identifier name from a top-level
/// `function`/`class`/`const`/`let`/`var` declaration.
fn parse_top_level_decl_name(stmt : String) -> String? {
  let n = stmt.length()
  let mut i = 0
  if substr_eq(stmt, 0, "function") &&
    n > 8 &&
    is_bundle_ws(stmt.code_unit_at(8).to_int()) {
    i = 8
  } else if substr_eq(stmt, 0, "class") &&
    n > 5 &&
    is_bundle_ws(stmt.code_unit_at(5).to_int()) {
    i = 5
  } else if substr_eq(stmt, 0, "const") &&
    n > 5 &&
    is_bundle_ws(stmt.code_unit_at(5).to_int()) {
    i = 5
  } else if substr_eq(stmt, 0, "let") &&
    n > 3 &&
    is_bundle_ws(stmt.code_unit_at(3).to_int()) {
    i = 3
  } else if substr_eq(stmt, 0, "var") &&
    n > 3 &&
    is_bundle_ws(stmt.code_unit_at(3).to_int()) {
    i = 3
  } else {
    return None
  }
  while i < n && is_bundle_ws(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  if i >= n || !is_js_ident_start(stmt.code_unit_at(i).to_int()) {
    return None
  }
  let name_start = i
  i += 1
  while i < n && is_js_ident_part(stmt.code_unit_at(i).to_int()) {
    i += 1
  }
  Some(slice_str(stmt, name_start, i))
}

///|
/// Collect `rt.fn_sig_<S>[<slot>]=<fn>;` registrations into `slot_map`
/// (`"<S>:<slot>" -> "<fn>"`), marking overridden or multiply-registered slots
/// in `blocked`.
fn collect_fn_sig_registrations(
  src : String,
  override_slots : Array[String],
) -> (Map[String, String], Map[String, Bool]) {
  let slot_map : Map[String, String] = Map([])
  let blocked : Map[String, Bool] = Map([])
  for s in override_slots {
    blocked[s] = true
  }
  let n = src.length()
  let mut i = 0
  let mut prev_c = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_c = c
      continue
    }
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 47 {
      i += 2
      while i < n && src.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      prev_c = 10
      continue
    }
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 42 {
      i += 2
      while i + 1 < n {
        if src.code_unit_at(i).to_int() == 42 &&
          src.code_unit_at(i + 1).to_int() == 47 {
          i += 2
          break
        }
        i += 1
      }
      prev_c = 32
      continue
    }
    if c == 114 &&
      !is_js_ident_part(prev_c) &&
      prev_c != 46 &&
      substr_eq(src, i, "rt.fn_sig_") {
      let sig_start = i + 10
      let mut j = sig_start
      while j < n && is_ascii_digit_code(src.code_unit_at(j).to_int()) {
        j += 1
      }
      if j > sig_start && j < n && src.code_unit_at(j).to_int() == 91 {
        let sig_str = slice_str(src, sig_start, j)
        j += 1
        let slot_start = j
        while j < n && is_ascii_digit_code(src.code_unit_at(j).to_int()) {
          j += 1
        }
        if j > slot_start &&
          j + 1 < n &&
          src.code_unit_at(j).to_int() == 93 &&
          src.code_unit_at(j + 1).to_int() == 61 &&
          (j + 2 >= n || src.code_unit_at(j + 2).to_int() != 61) {
          let slot_str = slice_str(src, slot_start, j)
          let mut k = j + 2
          if k < n && is_js_ident_start(src.code_unit_at(k).to_int()) {
            let fn_start = k
            k += 1
            while k < n && is_js_ident_part(src.code_unit_at(k).to_int()) {
              k += 1
            }
            if k < n &&
              (
                src.code_unit_at(k).to_int() == 59 ||
                src.code_unit_at(k).to_int() == 10 ||
                src.code_unit_at(k).to_int() == 125
              ) {
              let fn_name = slice_str(src, fn_start, k)
              let key = "\{sig_str}:\{slot_str}"
              match slot_map.get(key) {
                Some(existing) => if existing != fn_name { blocked[key] = true }
                None => slot_map[key] = fn_name
              }
              prev_c = src.code_unit_at(k - 1).to_int()
              i = k
              continue
            }
          }
        }
      }
    }
    prev_c = c
    i += 1
  }
  (slot_map, blocked)
}

///|
/// Rewrite static `rt.fn_sig_<S>[<slot>](` calls to direct local calls `<fn>(`
/// for all uniquely-registered, non-overridden slots.
fn devirtualize_static_fn_sig_calls(
  src : String,
  slot_map : Map[String, String],
  blocked : Map[String, Bool],
) -> (String, Int32) {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut prev_c = 0
  let mut devirt_count = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_c = c
      i = end
      continue
    }
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 47 {
      let start = i
      i += 2
      while i < n && src.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      out.write_string(slice_str(src, start, i))
      prev_c = 10
      continue
    }
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 42 {
      let start = i
      i += 2
      while i + 1 < n {
        if src.code_unit_at(i).to_int() == 42 &&
          src.code_unit_at(i + 1).to_int() == 47 {
          i += 2
          break
        }
        i += 1
      }
      out.write_string(slice_str(src, start, i))
      prev_c = 32
      continue
    }
    if c == 114 &&
      !is_js_ident_part(prev_c) &&
      prev_c != 46 &&
      substr_eq(src, i, "rt.fn_sig_") {
      let sig_start = i + 10
      let mut j = sig_start
      while j < n && is_ascii_digit_code(src.code_unit_at(j).to_int()) {
        j += 1
      }
      if j > sig_start && j < n && src.code_unit_at(j).to_int() == 91 {
        let sig_str = slice_str(src, sig_start, j)
        j += 1
        let slot_start = j
        while j < n && is_ascii_digit_code(src.code_unit_at(j).to_int()) {
          j += 1
        }
        if j > slot_start &&
          j + 1 < n &&
          src.code_unit_at(j).to_int() == 93 &&
          src.code_unit_at(j + 1).to_int() == 40 {
          let slot_str = slice_str(src, slot_start, j)
          let key = "\{sig_str}:\{slot_str}"
          if !blocked.contains(key) {
            match slot_map.get(key) {
              Some(fn_name) => {
                out.write_string(fn_name)
                out.write_char('(')
                devirt_count += 1
                prev_c = 40
                i = j + 2
                continue
              }
              None => ()
            }
          }
        }
      }
    }
    out.write_char(Int32::unsafe_to_char(c))
    prev_c = c
    i += 1
  }
  (out.to_string(), devirt_count)
}

///|
/// Merge pre-minified split JS chunks into a single ESM bundle with
/// deduplicated runtime helpers, devirtualized static cross-chunk calls,
/// and global minification.
pub fn bundle_js_chunks(
  preminified_chunks : Array[String],
  override_slots : Array[String],
  minify : Bool,
) -> JsBundleResult {
  let seen_decls : Map[String, String] = Map([])
  let seen_other : Map[String, Bool] = Map([])
  let merged = StringBuilder(capacity=65536)
  let reg_fns : Array[String] = []
  let mut deduped_decls = 0

  for chunk in preminified_chunks {
    let stmts = split_js_top_level_stmts(chunk)
    for stmt in stmts {
      match parse_register_chunk_export(stmt) {
        Some(reg_fn) => {
          reg_fns.push(reg_fn)
          continue
        }
        None => ()
      }
      if stmt.has_prefix("export") {
        continue
      }
      match parse_top_level_decl_name(stmt) {
        Some(name) =>
          match seen_decls.get(name) {
            Some(prev) =>
              if prev == stmt {
                deduped_decls += 1
                continue
              } else {
                merged.write_string(stmt)
                merged.write_char('\n')
              }
            None => {
              seen_decls[name] = stmt
              merged.write_string(stmt)
              merged.write_char('\n')
            }
          }
        None =>
          if seen_other.contains(stmt) {
            deduped_decls += 1
            continue
          } else {
            seen_other[stmt] = true
            merged.write_string(stmt)
            merged.write_char('\n')
          }
      }
    }
  }

  // Emit registerAll(rt) entrypoint
  merged.write_string("function registerAll(rt){")
  for reg_fn in reg_fns {
    merged.write_string(reg_fn)
    merged.write_string("(rt);")
  }
  merged.write_string("}\nexport{registerAll};\n")

  let merged_str = merged.to_string()
  let (slot_map, blocked) = collect_fn_sig_registrations(
    merged_str, override_slots,
  )
  let (devirt_str, devirtualized_calls) = devirtualize_static_fn_sig_calls(
    merged_str, slot_map, blocked,
  )
  let final_code = if minify {
    finalize_bundled_js(devirt_str)
  } else {
    devirt_str
  }
  {
    code: final_code,
    deduped_decls,
    devirtualized_calls,
    registered_slots: slot_map.length(),
  }
}
