///|
fn is_js_ident_start(c : Int32) -> Bool {
  (c >= 97 && c <= 122) || // a-z
  (c >= 65 && c <= 90) || // A-Z
  c == 95 || // _
  c == 36 // $
}

///|
fn is_js_ident_part(c : Int32) -> Bool {
  is_js_ident_start(c) || (c >= 48 && c <= 57) // 0-9
}

///|
fn is_ascii_digit_code(c : Int32) -> Bool {
  c >= 48 && c <= 57
}

///|
fn is_ascii_space_code(c : Int32) -> Bool {
  c == 32 || c == 9 || c == 13
}

///|
fn is_all_digits(s : String, start : Int32, end : Int32) -> Bool {
  if start >= end {
    return false
  }
  for i = start; i < end; i = i + 1 {
    if !is_ascii_digit_code(s.code_unit_at(i).to_int()) {
      return false
    }
  }
  true
}

///|
/// Returns true if an identifier is a compiler-generated private symbol that can
/// be safely shortened when not used as a property name (after `.`) or object key.
fn is_renameable_ident(
  ident : String,
  prev_non_ws : Int32,
  next_non_ws : Int32,
) -> Bool {
  // Never rename property access after `.`
  if prev_non_ws == 46 {
    return false
  }
  let n = ident.length()
  if n < 3 {
    return false
  }
  // MoonBit mangled module/func/const identifiers: `_M0...`
  if ident.has_prefix("_M0") {
    return true
  }
  // MoonBit labelled block result temporaries: `_labelled_block_result...`
  if ident.has_prefix("_labelled_block_result") {
    return true
  }
  ignore(next_non_ws)
  // wasm2moon SSA / local temporaries: `v_<digits>`, `l_<digits>`, `rs_<digits>_<digits>`
  let c0 = ident.code_unit_at(0).to_int()
  let c1 = ident.code_unit_at(1).to_int()
  if (c0 == 118 || c0 == 108) && c1 == 95 {
    // v_123 or l_123
    return is_all_digits(ident, 2, n)
  }
  if c0 == 114 && c1 == 115 && n >= 6 && ident.code_unit_at(2).to_int() == 95 {
    // rs_<digits>_<digits>
    let mut sep = -1
    for i = 3; i < n; i = i + 1 {
      let ch = ident.code_unit_at(i).to_int()
      if ch == 95 {
        sep = i
        break
      }
      if !is_ascii_digit_code(ch) {
        return false
      }
    }
    return sep > 3 && is_all_digits(ident, sep + 1, n)
  }
  false
}

///|
/// Encode index 0, 1, 2, ... as short `$`-prefixed base-62 identifier (`$a`, `$b`, ...).
/// Leading `$` guarantees zero collision with JS reserved words or globals.
fn encode_short_name(idx : Int32) -> String {
  let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  let base = alphabet.length()
  let digits : Array[Char] = []
  let mut v = idx
  while true {
    let rem = v % base
    digits.push(Int32::unsafe_to_char(alphabet.code_unit_at(rem).to_int()))
    v = v / base
    if v == 0 {
      break
    }
    v -= 1
  }
  let sb = StringBuilder(capacity=digits.length() + 1)
  sb.write_char('$')
  for i = digits.length() - 1; i >= 0; i = i - 1 {
    sb.write_char(digits[i])
  }
  sb.to_string()
}

///|
fn slice_str(s : String, start : Int32, end : Int32) -> String {
  let sb = StringBuilder(capacity=end - start)
  for i = start; i < end; i = i + 1 {
    sb.write_char(Int32::unsafe_to_char(s.code_unit_at(i).to_int()))
  }
  sb.to_string()
}

///|
fn peek_next_non_ws(s : String, from : Int32) -> Int32 {
  let n = s.length()
  let mut i = from
  while i < n {
    let c = s.code_unit_at(i).to_int()
    if !is_ascii_space_code(c) {
      return c
    }
    i += 1
  }
  0
}

///|
fn needs_space_between(prev : Int32, next : Int32) -> Bool {
  if prev == 0 || next == 0 {
    return false
  }
  // Two identifier/number characters must stay separated
  if is_js_ident_part(prev) && is_js_ident_part(next) {
    return true
  }
  // Prevent `+ +` -> `++`, `- -` -> `--`, `/ /` -> `//`
  if (prev == 43 && next == 43) ||
    (prev == 45 && next == 45) ||
    (prev == 47 && next == 47) ||
    (prev == 47 && next == 42) {
    return true
  }
  false
}

///|
/// Fast, semantics-preserving Pure MoonBit JS minifier for MoonBit split ESM chunks.
/// - Strips comments, leading/trailing indentation, empty lines, and redundant spaces.
/// - Shortens compiler-generated `_M0*`, `_labelled_block_result*`, and `v_*`/`l_*`/`rs_*`
///   identifiers by frequency descending to `$a`, `$b`, ... while preserving exports,
///   string literals, property accesses, and JS keywords/globals.
pub fn minify_js_chunk(src : String) -> String {
  let n = src.length()
  // Pass 1: Count frequencies of renameable identifiers
  let freq : Map[String, Int32] = Map([])
  let mut i = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    // String / template literals
    if c == 34 || c == 39 || c == 96 {
      let quote = c
      i += 1
      while i < n {
        let ch = src.code_unit_at(i).to_int()
        if ch == 92 {
          i += 2
          continue
        }
        i += 1
        if ch == quote {
          break
        }
      }
      prev_non_ws = quote
      continue
    }
    // Line comment //
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 47 {
      i += 2
      while i < n && src.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      continue
    }
    // Block comment /* ... */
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
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let next_nw = peek_next_non_ws(src, i)
      // Quick prefix check before allocating substring
      let c0 = src.code_unit_at(start).to_int()
      if c0 == 95 || c0 == 118 || c0 == 108 || c0 == 114 {
        let ident = slice_str(src, start, i)
        if is_renameable_ident(ident, prev_non_ws, next_nw) {
          match freq.get(ident) {
            Some(cnt) => freq[ident] = cnt + 1
            None => freq[ident] = 1
          }
        }
      }
      prev_non_ws = src.code_unit_at(i - 1).to_int()
      continue
    }
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }

  // Assign shortest names to most frequent identifiers (deterministic tie-break by name)
  let pairs : Array[(String, Int32)] = Array(capacity=freq.length())
  freq.each(fn(k, v) { pairs.push((k, v)) })
  pairs.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  let rename_map : Map[String, String] = Map([])
  for idx = 0; idx < pairs.length(); idx = idx + 1 {
    let orig = pairs[idx].0
    let short_name = encode_short_name(idx)
    if short_name.length() < orig.length() {
      rename_map[orig] = short_name
    }
  }

  // Pass 2: Emit compact JS
  let out = StringBuilder(capacity=n / 2 + 64)
  i = 0
  prev_non_ws = 0
  let mut last_emitted = 0
  let mut pending_space = false
  let mut line_has_content = false
  while i < n {
    let c = src.code_unit_at(i).to_int()
    // Newline
    if c == 10 {
      if line_has_content {
        // Keep newline for ASI safety unless line ended with `;`, `{`, `,`
        if last_emitted != 59 && last_emitted != 123 && last_emitted != 44 {
          out.write_char('\n')
          last_emitted = 10
        }
        line_has_content = false
      }
      pending_space = false
      i += 1
      continue
    }
    // Horizontal whitespace
    if is_ascii_space_code(c) {
      if line_has_content {
        pending_space = true
      }
      i += 1
      continue
    }
    // Line comment //
    if c == 47 && i + 1 < n && src.code_unit_at(i + 1).to_int() == 47 {
      i += 2
      while i < n && src.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      continue
    }
    // Block comment /* ... */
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
      if line_has_content {
        pending_space = true
      }
      continue
    }
    // String / template literals (emit verbatim)
    if c == 34 || c == 39 || c == 96 {
      if pending_space && needs_space_between(last_emitted, c) {
        out.write_char(' ')
      }
      pending_space = false
      let quote = c
      out.write_char(Int32::unsafe_to_char(c))
      i += 1
      while i < n {
        let ch = src.code_unit_at(i).to_int()
        out.write_char(Int32::unsafe_to_char(ch))
        if ch == 92 && i + 1 < n {
          i += 1
          out.write_char(Int32::unsafe_to_char(src.code_unit_at(i).to_int()))
          i += 1
          continue
        }
        i += 1
        if ch == quote {
          break
        }
      }
      prev_non_ws = quote
      last_emitted = quote
      line_has_content = true
      continue
    }
    // Identifier
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let next_nw = peek_next_non_ws(src, i)
      let c0 = src.code_unit_at(start).to_int()
      let tok = if c0 == 95 || c0 == 118 || c0 == 108 || c0 == 114 {
        let ident = slice_str(src, start, i)
        if is_renameable_ident(ident, prev_non_ws, next_nw) {
          match rename_map.get(ident) {
            Some(short_name) => short_name
            None => ident
          }
        } else {
          ident
        }
      } else {
        slice_str(src, start, i)
      }
      let first_c = tok.code_unit_at(0).to_int()
      if pending_space && needs_space_between(last_emitted, first_c) {
        out.write_char(' ')
      }
      pending_space = false
      out.write_string(tok)
      let last_c = tok.code_unit_at(tok.length() - 1).to_int()
      prev_non_ws = last_c
      last_emitted = last_c
      line_has_content = true
      continue
    }
    // Punctuation / numbers
    if pending_space && needs_space_between(last_emitted, c) {
      out.write_char(' ')
    }
    pending_space = false
    out.write_char(Int32::unsafe_to_char(c))
    prev_non_ws = c
    last_emitted = c
    line_has_content = true
    i += 1
  }
  out.to_string()
}
