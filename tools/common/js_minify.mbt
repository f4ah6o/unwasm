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
fn has_prefix_and_optional_dollar_digits(
  ident : String,
  prefix : String,
) -> Bool {
  let pn = prefix.length()
  let n = ident.length()
  if n < pn || !ident.has_prefix(prefix) {
    return false
  }
  if n == pn {
    return true
  }
  ident.code_unit_at(pn).to_int() == 36 && is_all_digits(ident, pn + 1, n)
}

///|
/// Returns true if an identifier is a top-level compiler-generated symbol that
/// can be safely shortened file-globally (prefixed with `$`).
fn is_global_renameable_ident(ident : String, prev_non_ws : Int32) -> Bool {
  if prev_non_ws == 46 {
    return false
  }
  let n = ident.length()
  if n < 3 {
    return false
  }
  if ident.has_prefix("_M0") || ident == "$oob" {
    return true
  }
  false
}

///|
/// Returns true if an identifier is a strictly function-local compiler/SSA
/// temporary, parameter, or block label that can be shortened per-function.
fn is_local_renameable_ident(ident : String, prev_non_ws : Int32) -> Bool {
  if prev_non_ws == 46 {
    return false
  }
  let n = ident.length()
  if n < 2 {
    return false
  }
  let c0 = ident.code_unit_at(0).to_int()
  let c1 = ident.code_unit_at(1).to_int()
  // `_L`, `_L$<digits>`, `_p`, `_p$<digits>`, `_tmp`, `_tmp$<digits>`,
  // `_func`, `_func$<digits>`, `_ci_fidx*`, `_ci_p*`, `_labelled_block_result*`
  if c0 == 95 {
    if ident.has_prefix("_labelled_block_result") {
      return true
    }
    if ident.has_prefix("_w2m_") {
      return true
    }
    if has_prefix_and_optional_dollar_digits(ident, "_L") ||
      has_prefix_and_optional_dollar_digits(ident, "_p") ||
      has_prefix_and_optional_dollar_digits(ident, "_tmp") ||
      has_prefix_and_optional_dollar_digits(ident, "_func") ||
      has_prefix_and_optional_dollar_digits(ident, "_ci_fidx") ||
      has_prefix_and_optional_dollar_digits(ident, "_ci_p") {
      return true
    }
    return false
  }
  // unwasm SSA / local / param temporaries: `v_<digits>`, `l_<digits>`, `p_<digits>`
  if (c0 == 118 || c0 == 108 || c0 == 112) && c1 == 95 {
    return is_all_digits(ident, 2, n)
  }
  // `rs_<digits>_<digits>`
  if c0 == 114 && c1 == 115 && n >= 6 && ident.code_unit_at(2).to_int() == 95 {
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
fn is_js_reserved_word(s : String) -> Bool {
  match s {
    "do"
    | "if"
    | "in"
    | "of"
    | "as"
    | "for"
    | "let"
    | "new"
    | "try"
    | "var"
    | "case"
    | "else"
    | "enum"
    | "eval"
    | "null"
    | "this"
    | "true"
    | "void"
    | "with"
    | "await"
    | "break"
    | "catch"
    | "class"
    | "const"
    | "false"
    | "super"
    | "throw"
    | "while"
    | "yield"
    | "async"
    | "delete"
    | "export"
    | "import"
    | "return"
    | "static"
    | "switch"
    | "typeof"
    | "default"
    | "extends"
    | "finally"
    | "package"
    | "private"
    | "continue"
    | "debugger"
    | "function"
    | "arguments"
    | "interface"
    | "protected"
    | "implements"
    | "instanceof" => true
    _ => false
  }
}

///|
/// Encode index 0, 1, 2, ... as short `$`-prefixed base-62 identifier (`$a`, `$b`, ...).
/// Skips `$0`, `$1`, `$2`, `$3` (indices 52..55) so those 4 names are reserved for
/// builtin helper aliases.
fn encode_global_name(idx : Int32) -> String {
  let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  let base = alphabet.length()
  let adjusted = if idx < 52 { idx } else { idx + 4 }
  let digits : Array[Char] = []
  let mut v = adjusted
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
/// Encode index 0, 1, 2, ... as a short non-`$` identifier (`a`..`z`, `A`..`Z`, `aa`..).
/// Disjoint from `$`-prefixed global symbols and never starts with a digit.
fn encode_local_name(idx : Int32) -> String {
  let first_alpha = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
  let rest_alpha = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  let fbase = first_alpha.length()
  let rbase = rest_alpha.length()
  if idx < fbase {
    let sb = StringBuilder(capacity=1)
    sb.write_char(Int32::unsafe_to_char(first_alpha.code_unit_at(idx).to_int()))
    return sb.to_string()
  }
  let mut v = idx - fbase
  let tail : Array[Char] = []
  while true {
    let rem = v % rbase
    tail.push(Int32::unsafe_to_char(rest_alpha.code_unit_at(rem).to_int()))
    v = v / rbase
    if v < fbase {
      break
    }
    v -= fbase
  }
  let sb = StringBuilder(capacity=tail.length() + 1)
  sb.write_char(Int32::unsafe_to_char(first_alpha.code_unit_at(v).to_int()))
  for i = tail.length() - 1; i >= 0; i = i - 1 {
    sb.write_char(tail[i])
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
fn starts_with_at(s : String, pos : Int32, pat : String) -> Bool {
  let plen = pat.length()
  if pos + plen > s.length() {
    return false
  }
  for k = 0; k < plen; k = k + 1 {
    if s.code_unit_at(pos + k) != pat.code_unit_at(k) {
      return false
    }
  }
  true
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
  if is_js_ident_part(prev) && is_js_ident_part(next) {
    return true
  }
  if (prev == 43 && next == 43) ||
    (prev == 45 && next == 45) ||
    (prev == 47 && next == 47) ||
    (prev == 47 && next == 42) {
    return true
  }
  false
}

///|
fn is_assign_op_at(s : String, pos : Int32) -> Bool {
  let n = s.length()
  if pos >= n {
    return false
  }
  let c = s.code_unit_at(pos).to_int()
  if c == 61 {
    if pos + 1 < n {
      let c2 = s.code_unit_at(pos + 1).to_int()
      if c2 == 61 || c2 == 62 {
        return false
      }
    }
    return true
  }
  if (c == 43 || c == 45) &&
    pos + 1 < n &&
    s.code_unit_at(pos + 1).to_int() == c {
    return true
  }
  if (
      c == 43 ||
      c == 45 ||
      c == 42 ||
      c == 47 ||
      c == 37 ||
      c == 38 ||
      c == 124 ||
      c == 94
    ) &&
    pos + 1 < n &&
    s.code_unit_at(pos + 1).to_int() == 61 {
    return true
  }
  false
}

///|
fn skip_js_string(s : String, pos : Int32) -> Int32 {
  let n = s.length()
  let quote = s.code_unit_at(pos).to_int()
  let mut i = pos + 1
  while i < n {
    let ch = s.code_unit_at(i).to_int()
    if ch == 92 {
      i += 2
      continue
    }
    i += 1
    if ch == quote {
      break
    }
  }
  i
}

///|
/// Scans top-level hoisted MoonBit BigInt constants (`var _M0... = 42n;` /
/// `const _M0... = -1n;`), verifies they are never reassigned, and returns:
/// - `alias_map`: duplicate ident -> canonical ident
/// - `skip_ranges`: sorted `(start, end)` byte ranges of duplicate declarations to drop
fn collect_bigint_const_dedup(
  src : String,
) -> (Map[String, String], Array[(Int32, Int32)]) {
  let n = src.length()
  let candidates : Array[(Int32, Int32, String, String)] = []
  let decl_eq_pos : Map[String, Int32] = Map([])
  let mutated : Map[String, Bool] = Map([])
  let mut i = 0
  let mut depth = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_non_ws = c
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
      depth += 1
      prev_non_ws = c
      i += 1
      continue
    }
    if c == 125 {
      if depth > 0 {
        depth -= 1
      }
      prev_non_ws = c
      i += 1
      continue
    }
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let len = i - start
      if depth == 0 &&
        (prev_non_ws == 0 || prev_non_ws == 59 || prev_non_ws == 125) &&
        (
          (
            len == 3 &&
            src.code_unit_at(start).to_int() == 118 &&
            src.code_unit_at(start + 1).to_int() == 97 &&
            src.code_unit_at(start + 2).to_int() == 114
          ) ||
          (
            len == 5 &&
            src.code_unit_at(start).to_int() == 99 &&
            src.code_unit_at(start + 1).to_int() == 111 &&
            src.code_unit_at(start + 2).to_int() == 110 &&
            src.code_unit_at(start + 3).to_int() == 115 &&
            src.code_unit_at(start + 4).to_int() == 116
          )
        ) {
        let mut p = i
        while p < n && is_ascii_space_code(src.code_unit_at(p).to_int()) {
          p += 1
        }
        if p + 3 < n &&
          src.code_unit_at(p).to_int() == 95 &&
          src.code_unit_at(p + 1).to_int() == 77 &&
          src.code_unit_at(p + 2).to_int() == 48 {
          let id_start = p
          p += 3
          while p < n && is_js_ident_part(src.code_unit_at(p).to_int()) {
            p += 1
          }
          let id_end = p
          while p < n && is_ascii_space_code(src.code_unit_at(p).to_int()) {
            p += 1
          }
          if p < n && src.code_unit_at(p).to_int() == 61 {
            let eq_pos = p
            p += 1
            while p < n && is_ascii_space_code(src.code_unit_at(p).to_int()) {
              p += 1
            }
            let lit_start = p
            if p < n && src.code_unit_at(p).to_int() == 45 {
              p += 1
            }
            let digits_start = p
            while p < n && is_ascii_digit_code(src.code_unit_at(p).to_int()) {
              p += 1
            }
            if p > digits_start && p < n && src.code_unit_at(p).to_int() == 110 {
              p += 1
              let lit_end = p
              while p < n && is_ascii_space_code(src.code_unit_at(p).to_int()) {
                p += 1
              }
              if p < n && src.code_unit_at(p).to_int() == 59 {
                let decl_end = p + 1
                let ident = slice_str(src, id_start, id_end)
                let lit = slice_str(src, lit_start, lit_end)
                if decl_eq_pos.contains(ident) {
                  mutated[ident] = true
                } else {
                  decl_eq_pos[ident] = eq_pos
                  candidates.push((start, decl_end, ident, lit))
                }
                i = decl_end
                prev_non_ws = 59
                continue
              }
            }
          }
        }
      }
      if prev_non_ws != 46 &&
        len >= 4 &&
        src.code_unit_at(start).to_int() == 95 &&
        src.code_unit_at(start + 1).to_int() == 77 &&
        src.code_unit_at(start + 2).to_int() == 48 {
        let mut p = i
        while p < n && is_ascii_space_code(src.code_unit_at(p).to_int()) {
          p += 1
        }
        if is_assign_op_at(src, p) ||
          (
            p + 2 < n &&
            src.code_unit_at(p).to_int() == 97 &&
            src.code_unit_at(p + 1).to_int() == 115 &&
            is_ascii_space_code(src.code_unit_at(p + 2).to_int())
          ) {
          let ident = slice_str(src, start, i)
          mutated[ident] = true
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

  let lit_to_canon : Map[String, String] = Map([])
  let alias_map : Map[String, String] = Map([])
  let skip_ranges : Array[(Int32, Int32)] = []
  for item in candidates {
    let (decl_start, decl_end, ident, lit) = item
    if mutated.contains(ident) {
      continue
    }
    if lit.length() <= 2 && is_ascii_digit_code(lit.code_unit_at(0).to_int()) {
      alias_map[ident] = lit
      skip_ranges.push((decl_start, decl_end))
      continue
    }
    match lit_to_canon.get(lit) {
      Some(canon) => {
        alias_map[ident] = canon
        skip_ranges.push((decl_start, decl_end))
      }
      None => lit_to_canon[lit] = ident
    }
  }
  (alias_map, skip_ranges)
}

///|
priv struct FuncScope {
  start : Int32
  end : Int32
  local_rename : Map[String, String]
}

///|
fn build_local_rename_map(
  local_freq : Map[String, Int32],
  used_non_local : Map[String, Bool],
) -> Map[String, String] {
  let pairs : Array[(String, Int32)] = Array(capacity=local_freq.length())
  local_freq.each(fn(k, v) { pairs.push((k, v)) })
  pairs.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  let rename_map : Map[String, String] = Map([])
  let mut next_idx = 0
  for item in pairs {
    let orig = item.0
    let mut cand = encode_local_name(next_idx)
    next_idx += 1
    while is_js_reserved_word(cand) || used_non_local.contains(cand) {
      cand = encode_local_name(next_idx)
      next_idx += 1
    }
    if cand.length() < orig.length() {
      rename_map[orig] = cand
    }
  }
  rename_map
}

///|
fn has_standalone_ident(s : String, target : String) -> Bool {
  let n = s.length()
  let tlen = target.length()
  let mut i = 0
  while i + tlen <= n {
    let c = s.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(s, i)
      continue
    }
    if starts_with_at(s, i, target) {
      let prev_ok = i == 0 || !is_js_ident_part(s.code_unit_at(i - 1).to_int())
      let next_ok = i + tlen == n ||
        !is_js_ident_part(s.code_unit_at(i + tlen).to_int())
      if prev_ok && next_ok {
        return true
      }
    }
    i += 1
  }
  false
}

///|
/// Checks whether `ident` is NOT read anywhere from `from_pos` until the
/// enclosing `{ ... }` block ends (stopping early if `ident` is redeclared
/// at the same block depth via `const`/`let`).
fn is_ident_dead_in_block(
  s : String,
  from_pos : Int32,
  fn_end : Int32,
  ident : String,
) -> Bool {
  let ilen = ident.length()
  let mut p = from_pos
  let mut depth = 0
  let mut prev_non_ws = 0
  while p < fn_end {
    let c = s.code_unit_at(p).to_int()
    if c == 34 || c == 39 || c == 96 {
      p = skip_js_string(s, p)
      prev_non_ws = c
      continue
    }
    if c == 123 {
      depth += 1
      prev_non_ws = c
      p += 1
      continue
    }
    if c == 125 {
      if depth == 0 {
        return true
      }
      depth -= 1
      prev_non_ws = c
      p += 1
      continue
    }
    if is_js_ident_start(c) {
      let start = p
      p += 1
      while p < fn_end && is_js_ident_part(s.code_unit_at(p).to_int()) {
        p += 1
      }
      if prev_non_ws != 46 &&
        p - start == ilen &&
        starts_with_at(s, start, ident) {
        return false
      }
      prev_non_ws = s.code_unit_at(p - 1).to_int()
      continue
    }
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    p += 1
  }
  true
}

///|
/// Pass 2A: Collapses dead boolean-to-int `if` chains inside function bodies:
///   `const <v1>=<expr>;const <v2>=<v1>?1:0;if(<v2>!==0){` -> `if(<expr>){`
///   `const <v1>=<expr>;const <v2>=<v1>?1:0;if(<v2>===0){` -> `if(!(<expr>)){`
/// Strictly verified: `<v1>` and `<v2>` must each occur exactly twice in the
/// enclosing top-level function body.
fn collapse_bool_if_chains(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut depth = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      i = end
      continue
    }
    if depth == 0 &&
      prev_non_ws != 46 &&
      starts_with_at(src, i, "function") &&
      (i + 8 >= n || !is_js_ident_part(src.code_unit_at(i + 8).to_int())) {
      // Find function body `{ ... }`
      let fn_start = i
      let mut p = i + 8
      let mut fn_depth = 0
      let mut entered = false
      while p < n {
        let ch = src.code_unit_at(p).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          p = skip_js_string(src, p)
          continue
        }
        if ch == 123 {
          fn_depth += 1
          entered = true
        } else if ch == 125 {
          fn_depth -= 1
          if entered && fn_depth == 0 {
            p += 1
            break
          }
        }
        p += 1
      }
      let fn_end = p
      // Count identifier occurrences inside this function
      let counts : Map[String, Int32] = Map([])
      let mut k = fn_start
      let mut pnw = 0
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          k = skip_js_string(src, k)
          pnw = ch
          continue
        }
        if is_js_ident_start(ch) {
          let s0 = k
          k += 1
          while k < fn_end && is_js_ident_part(src.code_unit_at(k).to_int()) {
            k += 1
          }
          if pnw != 46 {
            let id = slice_str(src, s0, k)
            match counts.get(id) {
              Some(cnt) => counts[id] = cnt + 1
              None => counts[id] = 1
            }
          }
          pnw = src.code_unit_at(k - 1).to_int()
          continue
        }
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        }
        k += 1
      }
      // Rewrite dead `const v1=expr;const v2=v1?1:0;if(v2!==0){` chains
      k = fn_start
      pnw = 0
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          let end = skip_js_string(src, k)
          out.write_string(slice_str(src, k, end))
          pnw = ch
          k = end
          continue
        }
        if (pnw == 0 || pnw == 59 || pnw == 123 || pnw == 125 || pnw == 10) &&
          starts_with_at(src, k, "const ") {
          // Try to match `const <v1>=<expr>;const <v2>=<v1>?1:0;if(<v2>!==0){`
          let mut q = k + 6
          if q < fn_end && is_js_ident_start(src.code_unit_at(q).to_int()) {
            let v1_s = q
            q += 1
            while q < fn_end && is_js_ident_part(src.code_unit_at(q).to_int()) {
              q += 1
            }
            let v1_e = q
            let v1 = slice_str(src, v1_s, v1_e)
            if q < fn_end && src.code_unit_at(q).to_int() == 61 {
              q += 1
              let expr_s = q
              let mut pdepth = 0
              let mut bdepth = 0
              let mut cdepth = 0
              while q < fn_end {
                let ec = src.code_unit_at(q).to_int()
                if ec == 34 || ec == 39 || ec == 96 {
                  q = skip_js_string(src, q)
                  continue
                }
                if ec == 40 {
                  pdepth += 1
                } else if ec == 41 {
                  pdepth -= 1
                } else if ec == 91 {
                  bdepth += 1
                } else if ec == 93 {
                  bdepth -= 1
                } else if ec == 123 {
                  cdepth += 1
                } else if ec == 125 {
                  cdepth -= 1
                } else if ec == 59 && pdepth == 0 && bdepth == 0 && cdepth == 0 {
                  break
                }
                q += 1
              }
              let expr_e = q
              if expr_e > expr_s &&
                q < fn_end &&
                src.code_unit_at(q).to_int() == 59 &&
                starts_with_at(src, q + 1, "const ") {
                let mut q2 = q + 7
                if q2 < fn_end &&
                  is_js_ident_start(src.code_unit_at(q2).to_int()) {
                  let v2_s = q2
                  q2 += 1
                  while q2 < fn_end &&
                        is_js_ident_part(src.code_unit_at(q2).to_int()) {
                    q2 += 1
                  }
                  let v2 = slice_str(src, v2_s, q2)
                  if v2 != v1 && counts.get(v2).unwrap_or(0) == 2 {
                    let mid_pat = "=\{v1}?1:0;if(\{v2}"
                    if starts_with_at(src, q2, mid_pat) {
                      let q3 = q2 + mid_pat.length()
                      let v1_dead = counts.get(v1).unwrap_or(0) == 2 ||
                        is_ident_dead_in_block(src, q3 + 6, fn_end, v1)
                      if v1_dead && starts_with_at(src, q3, "!==0){") {
                        out.write_string("if(")
                        out.write_string(slice_str(src, expr_s, expr_e))
                        out.write_string("){")
                        k = q3 + 6
                        pnw = 123
                        continue
                      } else if v1_dead && starts_with_at(src, q3, "===0){") {
                        out.write_string("if(!(")
                        out.write_string(slice_str(src, expr_s, expr_e))
                        out.write_string(")){")
                        k = q3 + 6
                        pnw = 123
                        continue
                      }
                    }
                  }
                }
              }
            }
          }
        }
        if (pnw == 0 || pnw == 59 || pnw == 123 || pnw == 125 || pnw == 10) &&
          starts_with_at(src, k, "if(") {
          let close_p = find_matching_paren(src, k + 2)
          if close_p > k + 3 && starts_with_at(src, close_p, "){}else{") {
            // Check for single top-level `!==` or `===` with no `&&`/`||`
            let mut op_pos = -1
            let mut op_is_ne = false
            let mut valid = true
            let mut pd = 0
            let mut r = k + 3
            while r < close_p {
              let rc = src.code_unit_at(r).to_int()
              if rc == 34 || rc == 39 || rc == 96 {
                r = skip_js_string(src, r)
                continue
              }
              if rc == 40 {
                pd += 1
              } else if rc == 41 {
                pd -= 1
              } else if pd == 0 {
                if (
                    rc == 38 &&
                    r + 1 < close_p &&
                    src.code_unit_at(r + 1).to_int() == 38
                  ) ||
                  (
                    rc == 124 &&
                    r + 1 < close_p &&
                    src.code_unit_at(r + 1).to_int() == 124
                  ) ||
                  rc == 63 {
                  valid = false
                  break
                }
                if starts_with_at(src, r, "!==") {
                  if op_pos != -1 {
                    valid = false
                    break
                  }
                  op_pos = r
                  op_is_ne = true
                  r += 3
                  continue
                }
                if starts_with_at(src, r, "===") {
                  if op_pos != -1 {
                    valid = false
                    break
                  }
                  op_pos = r
                  op_is_ne = false
                  r += 3
                  continue
                }
              }
              r += 1
            }
            if valid && op_pos > k + 3 {
              out.write_string("if(")
              out.write_string(slice_str(src, k + 3, op_pos))
              out.write_string(if op_is_ne { "===" } else { "!==" })
              out.write_string(slice_str(src, op_pos + 3, close_p))
              out.write_string("){")
              k = close_p + 8
              pnw = 123
              continue
            }
          }
        }
        out.write_char(Int32::unsafe_to_char(ch))
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        } else if ch == 10 {
          pnw = 10
        }
        k += 1
      }
      i = fn_end
      prev_non_ws = 125
      continue
    }
    if c == 123 {
      depth += 1
    } else if c == 125 && depth > 0 {
      depth -= 1
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  out.to_string()
}

///|
/// Finds the matching `)` for an open `(` at `open_paren_pos`, skipping strings.
/// Returns the index of `)` or -1 if unmatched.
fn find_matching_paren(s : String, open_paren_pos : Int32) -> Int32 {
  let n = s.length()
  let mut p = open_paren_pos + 1
  let mut depth = 1
  while p < n {
    let c = s.code_unit_at(p).to_int()
    if c == 34 || c == 39 || c == 96 {
      p = skip_js_string(s, p)
      continue
    }
    if c == 40 {
      depth += 1
    } else if c == 41 {
      depth -= 1
      if depth == 0 {
        return p
      }
    }
    p += 1
  }
  -1
}

///|
/// Pass 2B: Replaces high-frequency MoonBit JS BigInt/Number/undefined idioms
/// with short reserved top-level helpers (`$0`, `$1`, `$2`, `$3`) when used >= 3 times:
/// - `BigInt.asUintN(64,x)`         -> `$0(x)`
/// - `Number(BigInt.asIntN(32,x))|0` -> `$1(x)`
/// - `BigInt.asIntN(64,x)`          -> `$2(x)`
/// - standalone `undefined`          -> `$3`
fn alias_builtin_helpers(src : String) -> String {
  let n = src.length()
  // Guard: never inject reserved helper names if already present in source
  let can_u64 = !has_standalone_ident(src, "$0")
  let can_i32 = !has_standalone_ident(src, "$1")
  let can_i64 = !has_standalone_ident(src, "$2")
  let can_undef = !has_standalone_ident(src, "$3")
  let mut cnt_u64 = 0
  let mut cnt_i32 = 0
  let mut cnt_i64 = 0
  let mut cnt_undef = 0

  // Scan pass to count occurrences
  let mut i = 0
  let mut prev_non_ws = 0
  let mut prev_ident = ""
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_non_ws = c
      prev_ident = ""
      continue
    }
    if is_js_ident_start(c) {
      if prev_non_ws != 46 {
        if can_i32 && starts_with_at(src, i, "Number(BigInt.asIntN(32,") {
          let close_inner = find_matching_paren(src, i + 20)
          if close_inner > 0 && starts_with_at(src, close_inner, "))|0") {
            cnt_i32 += 1
            // Still scan inside the argument for nested BigInt.asUintN(64,
            i += 24
            prev_non_ws = 44
            prev_ident = ""
            continue
          }
        }
        if can_u64 && starts_with_at(src, i, "BigInt.asUintN(64,") {
          cnt_u64 += 1
          i += 18
          prev_non_ws = 44
          prev_ident = ""
          continue
        }
        if can_i64 && starts_with_at(src, i, "BigInt.asIntN(64,") {
          cnt_i64 += 1
          i += 17
          prev_non_ws = 44
          prev_ident = ""
          continue
        }
      }
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let ident = slice_str(src, start, i)
      if can_undef &&
        ident == "undefined" &&
        prev_non_ws != 46 &&
        prev_ident != "var" &&
        prev_ident != "let" &&
        prev_ident != "const" &&
        prev_ident != "function" &&
        peek_next_non_ws(src, i) != 58 {
        cnt_undef += 1
      }
      prev_non_ws = src.code_unit_at(i - 1).to_int()
      prev_ident = ident
      continue
    }
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
      prev_ident = ""
    }
    i += 1
  }

  let use_u64 = can_u64 && cnt_u64 >= 3
  let use_i32 = can_i32 && cnt_i32 >= 3
  let use_i64 = can_i64 && cnt_i64 >= 3
  let use_undef = can_undef && cnt_undef >= 3
  if !use_u64 && !use_i32 && !use_i64 && !use_undef {
    return src
  }

  let out = StringBuilder(capacity=n)
  if use_u64 {
    out.write_string("const $0=x=>BigInt.asUintN(64,x);")
  }
  if use_i32 {
    out.write_string("const $1=x=>Number(BigInt.asIntN(32,x))|0;")
  }
  if use_i64 {
    out.write_string("const $2=x=>BigInt.asIntN(64,x);")
  }
  if use_undef {
    out.write_string("let $3;")
  }

  // Rewrite pass using a stack of closing positions for `Number(BigInt.asIntN(32, ...))|0`
  let close_stack : Array[Int32] = []
  i = 0
  prev_non_ws = 0
  prev_ident = ""
  while i < n {
    if close_stack.length() > 0 && i == close_stack[close_stack.length() - 1] {
      let _ = close_stack.pop()
      // Replace `))|0` with `)`
      out.write_char(')')
      i += 4
      prev_non_ws = 41
      prev_ident = ""
      continue
    }
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      prev_ident = ""
      i = end
      continue
    }
    if is_js_ident_start(c) {
      if prev_non_ws != 46 {
        if use_i32 && starts_with_at(src, i, "Number(BigInt.asIntN(32,") {
          let close_inner = find_matching_paren(src, i + 20)
          if close_inner > 0 && starts_with_at(src, close_inner, "))|0") {
            out.write_string("$1(")
            close_stack.push(close_inner)
            i += 24
            prev_non_ws = 40
            prev_ident = ""
            continue
          }
        }
        if use_u64 && starts_with_at(src, i, "BigInt.asUintN(64,") {
          out.write_string("$0(")
          i += 18
          prev_non_ws = 40
          prev_ident = ""
          continue
        }
        if use_i64 && starts_with_at(src, i, "BigInt.asIntN(64,") {
          out.write_string("$2(")
          i += 17
          prev_non_ws = 40
          prev_ident = ""
          continue
        }
      }
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let ident = slice_str(src, start, i)
      if use_undef &&
        ident == "undefined" &&
        prev_non_ws != 46 &&
        prev_ident != "var" &&
        prev_ident != "let" &&
        prev_ident != "const" &&
        prev_ident != "function" &&
        peek_next_non_ws(src, i) != 58 {
        out.write_string("$3")
        prev_non_ws = 51
        prev_ident = "$3"
      } else {
        out.write_string(ident)
        prev_non_ws = src.code_unit_at(i - 1).to_int()
        prev_ident = ident
      }
      continue
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
      prev_ident = ""
    }
    i += 1
  }
  out.to_string()
}

///|
/// Pass 2C: Inside function bodies (`brace_depth >= 1`), converts `const ` -> `let `
/// and merges consecutive `let`/`const` declaration statements (`;let ` -> `,`).
fn merge_let_decls(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let in_let : Array[Bool] = [false]
  let mut in_top_var = false
  let mut paren_depth = 0
  let mut bracket_depth = 0
  let mut prev_non_ws = 0
  let mut prev_ident = ""
  let mut i = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      prev_ident = ""
      i = end
      continue
    }
    let bdepth = in_let.length() - 1
    if c == 123 {
      in_let.push(false)
      out.write_char('{')
      prev_non_ws = 123
      prev_ident = ""
      i += 1
      continue
    }
    if c == 125 {
      if in_let.length() > 1 {
        let _ = in_let.pop()
      }
      out.write_char('}')
      prev_non_ws = 125
      prev_ident = ""
      i += 1
      continue
    }
    if c == 40 {
      paren_depth += 1
      out.write_char('(')
      prev_non_ws = 40
      prev_ident = ""
      i += 1
      continue
    }
    if c == 41 {
      if paren_depth > 0 {
        paren_depth -= 1
      }
      out.write_char(')')
      prev_non_ws = 41
      prev_ident = ""
      i += 1
      continue
    }
    if c == 91 {
      bracket_depth += 1
      out.write_char('[')
      prev_non_ws = 91
      prev_ident = ""
      i += 1
      continue
    }
    if c == 93 {
      if bracket_depth > 0 {
        bracket_depth -= 1
      }
      out.write_char(']')
      prev_non_ws = 93
      prev_ident = ""
      i += 1
      continue
    }
    if c == 59 {
      if bdepth >= 1 && paren_depth == 0 && bracket_depth == 0 && in_let[bdepth] {
        if starts_with_at(src, i + 1, "const ") &&
          i + 7 < n &&
          is_js_ident_start(src.code_unit_at(i + 7).to_int()) {
          out.write_char(',')
          i += 7
          prev_non_ws = 44
          prev_ident = ""
          continue
        }
        if starts_with_at(src, i + 1, "let ") &&
          i + 5 < n &&
          is_js_ident_start(src.code_unit_at(i + 5).to_int()) {
          out.write_char(',')
          i += 5
          prev_non_ws = 44
          prev_ident = ""
          continue
        }
      }
      if bdepth == 0 && paren_depth == 0 && bracket_depth == 0 && in_top_var {
        if starts_with_at(src, i + 1, "var ") &&
          i + 5 < n &&
          is_js_ident_start(src.code_unit_at(i + 5).to_int()) {
          out.write_char(',')
          i += 5
          prev_non_ws = 44
          prev_ident = ""
          continue
        }
      }
      if paren_depth == 0 && bracket_depth == 0 {
        in_let[bdepth] = false
        if bdepth == 0 {
          in_top_var = false
        }
      }
      out.write_char(';')
      prev_non_ws = 59
      prev_ident = ""
      i += 1
      continue
    }
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let ident = slice_str(src, start, i)
      let at_stmt_start = prev_non_ws == 0 ||
        prev_non_ws == 59 ||
        prev_non_ws == 123 ||
        prev_non_ws == 125 ||
        prev_non_ws == 10
      if bdepth >= 1 &&
        paren_depth == 0 &&
        bracket_depth == 0 &&
        at_stmt_start &&
        prev_ident != "export" {
        if ident == "const" && i < n && src.code_unit_at(i).to_int() == 32 {
          out.write_string("let")
          in_let[bdepth] = true
          prev_non_ws = 116
          prev_ident = "let"
          continue
        }
        if ident == "let" && i < n && src.code_unit_at(i).to_int() == 32 {
          out.write_string("let")
          in_let[bdepth] = true
          prev_non_ws = 116
          prev_ident = "let"
          continue
        }
        in_let[bdepth] = false
      } else if bdepth == 0 &&
        paren_depth == 0 &&
        bracket_depth == 0 &&
        at_stmt_start &&
        prev_ident != "export" {
        if ident == "var" && i < n && src.code_unit_at(i).to_int() == 32 {
          in_top_var = true
        } else {
          in_top_var = false
        }
      }
      out.write_string(ident)
      prev_non_ws = src.code_unit_at(i - 1).to_int()
      prev_ident = ident
      continue
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
      prev_ident = ""
    } else if c == 10 {
      prev_non_ws = 10
      prev_ident = ""
    }
    i += 1
  }
  out.to_string()
}

///|
/// Fast, semantics-preserving Pure MoonBit JS minifier for MoonBit split ESM chunks.
/// - Pass 0: Deduplicates top-level hoisted BigInt constants (`var _M0... = <lit>n;`).
/// - Pass 1: Scope-aware identifier mangling — global `_M0*`/`$oob` shortened to `$a..`,
///   and function-local temporaries/params/labels (`v_*`, `l_*`, `p_*`, `_tmp*`, `_p*`,
///   `_func*`, `_L*`, `_ci_*`, `_labelled_block_result*`) shortened per-function to 1-char
///   names (`a`..`Z`), plus comment/whitespace stripping.
/// - Pass 2A: Collapses dead boolean-to-int `if` chains (`const p=e;const b=p?1:0;if(b!==0){`).
/// - Pass 2B: Aliases repeated `BigInt.asUintN(64,)`, `Number(BigInt.asIntN(32,))|0`,
///   `BigInt.asIntN(64,)`, and `undefined` to short reserved helpers (`$0`..`$3`).
/// - Pass 2C: Converts function-body `const` -> `let` and merges consecutive `let` decls.
pub fn minify_js_chunk(src : String) -> String {
  minify_js_chunk_impl(src, true, true, true)
}

///|
/// V8-friendly variant of `minify_js_chunk` that skips Pass 2B (`$0`/`$1`/`$2`
/// arrow-function wrappers around `BigInt.asUintN`/`BigInt.asIntN`).
/// Keeping `BigInt.asUintN(64, ...)` and `Number(BigInt.asIntN(32, ...))|0`
/// inline lets V8 TurboFan lower them to native 64-bit intrinsics without
/// closure call overhead or BigInt heap boxing in large hot loops, while
/// gzip/brotli still compresses the repeated literal tokens away.
pub fn minify_js_chunk_fast(src : String) -> String {
  minify_js_chunk_impl(src, true, false, true)
}

///|
/// Pre-minify a single split chunk for `--bundle` mode: runs whitespace
/// stripping, function-local variable shortening, and Passes 2D/2A/2F/2E while
/// preserving canonical `_M0*` / `$oob` global names for cross-chunk
/// deduplication and static `fn_sig` call devirtualization.
pub fn minify_js_chunk_for_bundle(src : String) -> String {
  minify_js_chunk_impl(src, false, false, false)
}

///|
/// Finalize a merged bundle: runs global BigInt constant deduplication,
/// frequency-based global `_M0*` / `$oob` mangling, single-copy builtin helper
/// aliasing (`$0`..`$3`), and `let`/`var` declaration merging.
pub fn finalize_bundled_js(src : String) -> String {
  let n = src.length()
  let (alias_map, skip_ranges) = collect_bigint_const_dedup(src)
  let num_skips = skip_ranges.length()
  let global_freq : Map[String, Int32] = Map([])
  let mut i = 0
  let mut skip_idx = 0
  let mut prev_non_ws = 0
  while i < n {
    if skip_idx < num_skips && i == skip_ranges[skip_idx].0 {
      i = skip_ranges[skip_idx].1
      skip_idx += 1
      continue
    }
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_non_ws = c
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
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let raw_ident = slice_str(src, start, i)
      if is_global_renameable_ident(raw_ident, prev_non_ws) {
        let ident = alias_map.get(raw_ident).unwrap_or(raw_ident)
        if !is_ascii_digit_code(ident.code_unit_at(0).to_int()) {
          match global_freq.get(ident) {
            Some(cnt) => global_freq[ident] = cnt + 1
            None => global_freq[ident] = 1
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
  let pairs : Array[(String, Int32)] = Array(capacity=global_freq.length())
  global_freq.each(fn(k, v) { pairs.push((k, v)) })
  pairs.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  let global_rename : Map[String, String] = Map([])
  for idx = 0; idx < pairs.length(); idx = idx + 1 {
    let orig = pairs[idx].0
    let short_name = encode_global_name(idx)
    if short_name.length() < orig.length() {
      global_rename[orig] = short_name
    }
  }
  let out = StringBuilder(capacity=n)
  i = 0
  skip_idx = 0
  prev_non_ws = 0
  while i < n {
    if skip_idx < num_skips && i == skip_ranges[skip_idx].0 {
      i = skip_ranges[skip_idx].1
      skip_idx += 1
      continue
    }
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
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
      continue
    }
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let raw_ident = slice_str(src, start, i)
      let tok = if is_global_renameable_ident(raw_ident, prev_non_ws) {
        let ident = alias_map.get(raw_ident).unwrap_or(raw_ident)
        global_rename.get(ident).unwrap_or(ident)
      } else {
        raw_ident
      }
      out.write_string(tok)
      prev_non_ws = tok.code_unit_at(tok.length() - 1).to_int()
      continue
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  let renamed = out.to_string()
  let aliased = alias_builtin_helpers(renamed)
  merge_let_decls(aliased)
}

///|
fn minify_js_chunk_impl(
  src : String,
  rename_globals : Bool,
  run_builtin_alias : Bool,
  run_merge_let : Bool,
) -> String {
  let n = src.length()
  // Pass 0: Deduplicate top-level hoisted BigInt constants
  let (alias_map, skip_ranges) = if rename_globals {
    collect_bigint_const_dedup(src)
  } else {
    (Map([]), [])
  }
  let num_skips = skip_ranges.length()

  // Pass 1A: Scan global frequencies and per-function local scopes
  let global_freq : Map[String, Int32] = Map([])
  let scopes : Array[FuncScope] = []
  let mut in_func = false
  let mut func_start = 0
  let mut func_entered_body = false
  let mut func_local_freq : Map[String, Int32] = Map([])
  let mut func_used_non_local : Map[String, Bool] = Map([])
  let mut depth = 0
  let mut i = 0
  let mut skip_idx = 0
  let mut prev_non_ws = 0
  while i < n {
    if skip_idx < num_skips && i == skip_ranges[skip_idx].0 {
      i = skip_ranges[skip_idx].1
      skip_idx += 1
      continue
    }
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_non_ws = c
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
      depth += 1
      if in_func && depth == 1 {
        func_entered_body = true
      }
      prev_non_ws = c
      i += 1
      continue
    }
    if c == 125 {
      if depth > 0 {
        depth -= 1
      }
      if in_func && func_entered_body && depth == 0 {
        let local_rename = build_local_rename_map(
          func_local_freq, func_used_non_local,
        )
        scopes.push({ start: func_start, end: i + 1, local_rename, })
        in_func = false
        func_entered_body = false
      }
      prev_non_ws = c
      i += 1
      continue
    }
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let raw_ident = slice_str(src, start, i)
      if !in_func && depth == 0 && prev_non_ws != 46 && raw_ident == "function" {
        in_func = true
        func_start = start
        func_entered_body = false
        func_local_freq = Map([])
        func_used_non_local = Map([])
      } else if is_global_renameable_ident(raw_ident, prev_non_ws) {
        let ident = alias_map.get(raw_ident).unwrap_or(raw_ident)
        if !is_ascii_digit_code(ident.code_unit_at(0).to_int()) {
          match global_freq.get(ident) {
            Some(cnt) => global_freq[ident] = cnt + 1
            None => global_freq[ident] = 1
          }
        }
      } else if is_local_renameable_ident(raw_ident, prev_non_ws) {
        if in_func {
          match func_local_freq.get(raw_ident) {
            Some(cnt) => func_local_freq[raw_ident] = cnt + 1
            None => func_local_freq[raw_ident] = 1
          }
        } else {
          match global_freq.get(raw_ident) {
            Some(cnt) => global_freq[raw_ident] = cnt + 1
            None => global_freq[raw_ident] = 1
          }
        }
      } else if in_func && prev_non_ws != 46 {
        func_used_non_local[raw_ident] = true
      }
      prev_non_ws = src.code_unit_at(i - 1).to_int()
      continue
    }
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }

  // Assign shortest global `$` names by frequency descending
  let pairs : Array[(String, Int32)] = Array(capacity=global_freq.length())
  global_freq.each(fn(k, v) { pairs.push((k, v)) })
  pairs.sort_by(fn(a, b) {
    if a.1 != b.1 {
      b.1.compare(a.1)
    } else {
      a.0.compare(b.0)
    }
  })
  let global_rename : Map[String, String] = Map([])
  if rename_globals {
    for idx = 0; idx < pairs.length(); idx = idx + 1 {
      let orig = pairs[idx].0
      let short_name = encode_global_name(idx)
      if short_name.length() < orig.length() {
        global_rename[orig] = short_name
      }
    }
  }

  // Pass 1B: Emit stripped and renamed JS
  let out = StringBuilder(capacity=n / 2 + 64)
  let num_scopes = scopes.length()
  let mut scope_idx = 0
  i = 0
  skip_idx = 0
  prev_non_ws = 0
  let mut last_emitted = 0
  let mut pending_space = false
  let mut line_has_content = false
  while i < n {
    if skip_idx < num_skips && i == skip_ranges[skip_idx].0 {
      i = skip_ranges[skip_idx].1
      skip_idx += 1
      continue
    }
    while scope_idx < num_scopes && i >= scopes[scope_idx].end {
      scope_idx += 1
    }
    let c = src.code_unit_at(i).to_int()
    if c == 10 {
      if line_has_content {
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
    if is_ascii_space_code(c) {
      if line_has_content {
        pending_space = true
      }
      i += 1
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
      if line_has_content {
        pending_space = true
      }
      continue
    }
    if c == 34 || c == 39 || c == 96 {
      if pending_space && needs_space_between(last_emitted, c) {
        out.write_char(' ')
      }
      pending_space = false
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      last_emitted = c
      line_has_content = true
      i = end
      continue
    }
    if is_js_ident_start(c) {
      let start = i
      i += 1
      while i < n && is_js_ident_part(src.code_unit_at(i).to_int()) {
        i += 1
      }
      let raw_ident = slice_str(src, start, i)
      let tok = if is_global_renameable_ident(raw_ident, prev_non_ws) {
        let ident = alias_map.get(raw_ident).unwrap_or(raw_ident)
        global_rename.get(ident).unwrap_or(ident)
      } else if is_local_renameable_ident(raw_ident, prev_non_ws) {
        if scope_idx < num_scopes && start >= scopes[scope_idx].start {
          scopes[scope_idx].local_rename.get(raw_ident).unwrap_or(raw_ident)
        } else {
          global_rename.get(raw_ident).unwrap_or(raw_ident)
        }
      } else {
        raw_ident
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
  let stage1 = out.to_string()
  let stage2d = elim_dead_undef_locals(stage1)
  let stage2a = collapse_bool_if_chains(stage2d)
  let stage2f = collapse_fn_sig_calls(stage2a)
  let stage2b = if run_builtin_alias {
    alias_builtin_helpers(stage2f)
  } else {
    stage2f
  }
  let stage2e = hoist_rt_mem(stage2b)
  if run_merge_let {
    merge_let_decls(stage2e)
  } else {
    stage2e
  }
}
