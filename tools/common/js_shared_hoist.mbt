///|
/// Split-ESM shared runtime/stdlib helper hoisting (`tools/build_split_js --hoist-shared`).
///
/// In split-ESM mode, `moonc link-core` compiles each chunk independently,
/// embedding a duplicate copy of MoonBit's runtime/stdlib helpers (`$oob`,
/// `$PanicError`, `$panic`, `Memory::copy`, `js_load_*`, `js_store_*`, etc.)
/// into every `chunk_NNN.mjs`. Across dozens or hundreds of chunks, V8 parses,
/// compiles, and allocates those helpers N times.
///
/// `hoist_shared_split_chunks` extracts top-level declarations whose exact text
/// appears identically in >= 2 chunks, are stateless/immutable (functions,
/// classes, arrow/function `var`/`const` helpers, or `$reinterpret_view`), are
/// never reassigned anywhere, and are transitively closed with respect to other
/// top-level declarations. It emits a single shared ESM module (`_shared.mjs`)
/// and rewrites each participating chunk to `import` the hoisted bindings.
pub(all) struct SharedHoistResult {
  shared_code : String
  chunks : Array[String]
  hoisted_decls : Int32
  bytes_saved : Int32
}

///|
/// Explicit cost-model breakdown for hoisting a single shared declaration.
///
/// Formula:
///   estimated_savings = removed_duplicated_bytes
///                     - shared_helper_bytes
///                     - import_export_overhead
///                     - minification_penalty
pub(all) struct HoistCostEstimate {
  removed_duplicated_bytes : Int32
  shared_helper_bytes : Int32
  import_export_overhead : Int32
  minification_penalty : Int32
  estimated_savings : Int32
}

///|
/// Compute net byte savings for hoisting `name` (declared by `stmt`) across
/// `chunk_count` identical chunks.
///
/// - `removed_duplicated_bytes`: `chunk_count * (stmt.length() + 1)`
/// - `shared_helper_bytes`: `stmt.length() + 1` (single copy in `_shared.mjs`)
/// - `import_export_overhead`: `(name.length() + 1) * (1 + chunk_count)`
///   accounting for `name,` in `_shared.mjs`'s `export{...};` and in each
///   participating chunk's `import{...}from"./_shared.mjs";`.
/// - `minification_penalty`: caller-supplied byte penalty (e.g. when a symbol
///   cannot be mangled across module boundaries).
pub fn estimate_hoist_savings(
  name : String,
  stmt : String,
  chunk_count : Int32,
  minification_penalty~ : Int32 = 0,
) -> HoistCostEstimate {
  if chunk_count < 2 {
    return {
      removed_duplicated_bytes: 0,
      shared_helper_bytes: 0,
      import_export_overhead: 0,
      minification_penalty,
      estimated_savings: -minification_penalty,
    }
  }
  let decl_bytes = stmt.length() + 1
  let removed_duplicated_bytes = chunk_count * decl_bytes
  let shared_helper_bytes = decl_bytes
  let binding_bytes = name.length() + 1
  let import_export_overhead = binding_bytes + chunk_count * binding_bytes
  let estimated_savings = removed_duplicated_bytes -
    shared_helper_bytes -
    import_export_overhead -
    minification_penalty
  {
    removed_duplicated_bytes,
    shared_helper_bytes,
    import_export_overhead,
    minification_penalty,
    estimated_savings,
  }
}

///|
fn is_hoistable_decl_stmt(stmt : String, name : String) -> Bool {
  let n = stmt.length()
  if substr_eq(stmt, 0, "function") &&
    n > 8 &&
    is_bundle_ws(stmt.code_unit_at(8).to_int()) {
    return true
  }
  if substr_eq(stmt, 0, "class") &&
    n > 5 &&
    is_bundle_ws(stmt.code_unit_at(5).to_int()) {
    return true
  }
  let is_var_or_const = (
      substr_eq(stmt, 0, "var") &&
      n > 3 &&
      is_bundle_ws(stmt.code_unit_at(3).to_int())
    ) ||
    (
      substr_eq(stmt, 0, "const") &&
      n > 5 &&
      is_bundle_ws(stmt.code_unit_at(5).to_int())
    )
  if !is_var_or_const {
    return false
  }
  // Reject multi-declarator statements (top-level comma at depth 0)
  let mut i = 0
  let mut bdepth = 0
  let mut pdepth = 0
  let mut sqdepth = 0
  let mut eq_pos = -1
  while i < n {
    let c = stmt.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(stmt, i)
      continue
    }
    if c == 123 {
      bdepth += 1
    } else if c == 125 {
      if bdepth > 0 {
        bdepth -= 1
      }
    } else if c == 40 {
      pdepth += 1
    } else if c == 41 {
      if pdepth > 0 {
        pdepth -= 1
      }
    } else if c == 91 {
      sqdepth += 1
    } else if c == 93 {
      if sqdepth > 0 {
        sqdepth -= 1
      }
    } else if bdepth == 0 && pdepth == 0 && sqdepth == 0 {
      if c == 44 {
        return false
      }
      if c == 61 &&
        eq_pos < 0 &&
        (i + 1 >= n || stmt.code_unit_at(i + 1).to_int() != 61) {
        eq_pos = i
      }
    }
    i += 1
  }
  if eq_pos < 0 {
    return false
  }
  if name == "$reinterpret_view" {
    return stmt.contains("new DataView(new ArrayBuffer(8))")
  }
  // Inspect RHS: must start with function(...) or an arrow function (...)=> / ident=>
  let mut r = eq_pos + 1
  while r < n && is_bundle_ws(stmt.code_unit_at(r).to_int()) {
    r += 1
  }
  if r >= n {
    return false
  }
  if substr_eq(stmt, r, "function") {
    let after = r + 8
    if after < n &&
      (
        is_bundle_ws(stmt.code_unit_at(after).to_int()) ||
        stmt.code_unit_at(after).to_int() == 40
      ) {
      return true
    }
  }
  // Arrow function: `(...) =>` or `ident =>`
  if stmt.code_unit_at(r).to_int() == 40 {
    let mut j = r + 1
    let mut pd = 1
    while j < n && pd > 0 {
      let c = stmt.code_unit_at(j).to_int()
      if c == 34 || c == 39 || c == 96 {
        j = skip_js_string(stmt, j)
        continue
      }
      if c == 40 {
        pd += 1
      } else if c == 41 {
        pd -= 1
      }
      j += 1
    }
    while j < n && is_bundle_ws(stmt.code_unit_at(j).to_int()) {
      j += 1
    }
    if substr_eq(stmt, j, "=>") {
      return true
    }
  } else if is_js_ident_start(stmt.code_unit_at(r).to_int()) {
    let mut j = r + 1
    while j < n && is_js_ident_part(stmt.code_unit_at(j).to_int()) {
      j += 1
    }
    while j < n && is_bundle_ws(stmt.code_unit_at(j).to_int()) {
      j += 1
    }
    if substr_eq(stmt, j, "=>") {
      return true
    }
  }
  false
}

///|
/// Collect all standalone identifier references in `src`, skipping string
/// literals, comments, and property accesses immediately following `.`.
/// Also records any identifier that appears on the LHS of an assignment or
/// increment/decrement (`ident =`, `ident +=`, `ident++`, `++ident`, etc.).
fn scan_ident_refs_and_mutations(
  src : String,
  skip_decl_name : String?,
  refs : Map[String, Bool],
  mutated : Map[String, Bool],
) -> Unit {
  let n = src.length()
  let mut i = 0
  let mut prev_non_ws = 0
  let mut prev_two_op = 0 // 43 for ++, 45 for --
  let mut skipped_decl = false
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(src, i)
      prev_non_ws = c
      prev_two_op = 0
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
    if is_bundle_ws(c) {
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
      if prev_non_ws != 46 {
        let is_own_decl = match skip_decl_name {
          Some(dn) => !skipped_decl && ident == dn
          None => false
        }
        if is_own_decl {
          skipped_decl = true
        } else {
          refs[ident] = true
          // Check prefix ++/--
          if prev_two_op == 43 || prev_two_op == 45 {
            mutated[ident] = true
          } else {
            let mut k = i
            while k < n && is_bundle_ws(src.code_unit_at(k).to_int()) {
              k += 1
            }
            if k < n {
              let nc = src.code_unit_at(k).to_int()
              let nc2 = if k + 1 < n {
                src.code_unit_at(k + 1).to_int()
              } else {
                0
              }
              let nc3 = if k + 2 < n {
                src.code_unit_at(k + 2).to_int()
              } else {
                0
              }
              let nc4 = if k + 3 < n {
                src.code_unit_at(k + 3).to_int()
              } else {
                0
              }
              if (nc == 61 && nc2 != 61 && nc2 != 62) ||
                (nc == 43 && nc2 == 43) ||
                (nc == 45 && nc2 == 45) ||
                (
                  (
                    nc == 43 ||
                    nc == 45 ||
                    nc == 42 ||
                    nc == 47 ||
                    nc == 37 ||
                    nc == 38 ||
                    nc == 124 ||
                    nc == 94
                  ) &&
                  nc2 == 61
                ) ||
                (
                  (
                    (nc == 60 && nc2 == 60) ||
                    (nc == 62 && nc2 == 62) ||
                    (nc == 42 && nc2 == 42) ||
                    (nc == 38 && nc2 == 38) ||
                    (nc == 124 && nc2 == 124) ||
                    (nc == 63 && nc2 == 63)
                  ) &&
                  nc3 == 61
                ) ||
                (nc == 62 && nc2 == 62 && nc3 == 62 && nc4 == 61) {
                mutated[ident] = true
              }
            }
          }
        }
      }
      prev_non_ws = 97
      prev_two_op = 0
      continue
    }
    if (c == 43 || c == 45) &&
      i + 1 < n &&
      src.code_unit_at(i + 1).to_int() == c {
      prev_two_op = c
      prev_non_ws = c
      i += 2
      continue
    }
    prev_non_ws = c
    prev_two_op = 0
    i += 1
  }
}

///|
/// Collect all top-level declared identifier names from a statement, including
/// comma-separated secondary bindings in `var a = 1, b = 2;`.
fn collect_top_level_decl_names(stmt : String) -> Array[String] {
  let names : Array[String] = []
  let n = stmt.length()
  let mut i = 0
  let mut is_var_like = false
  if substr_eq(stmt, 0, "var") &&
    n > 3 &&
    is_bundle_ws(stmt.code_unit_at(3).to_int()) {
    i = 3
    is_var_like = true
  } else if substr_eq(stmt, 0, "let") &&
    n > 3 &&
    is_bundle_ws(stmt.code_unit_at(3).to_int()) {
    i = 3
    is_var_like = true
  } else if substr_eq(stmt, 0, "const") &&
    n > 5 &&
    is_bundle_ws(stmt.code_unit_at(5).to_int()) {
    i = 5
    is_var_like = true
  }
  if !is_var_like {
    match parse_top_level_decl_name(stmt) {
      Some(name) => names.push(name)
      None => ()
    }
    return names
  }
  let mut bdepth = 0
  let mut pdepth = 0
  let mut sqdepth = 0
  let mut expect_name = true
  while i < n {
    let c = stmt.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      i = skip_js_string(stmt, i)
      continue
    }
    if c == 47 && i + 1 < n && stmt.code_unit_at(i + 1).to_int() == 47 {
      i += 2
      while i < n && stmt.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      continue
    }
    if c == 47 && i + 1 < n && stmt.code_unit_at(i + 1).to_int() == 42 {
      i += 2
      while i + 1 < n {
        if stmt.code_unit_at(i).to_int() == 42 &&
          stmt.code_unit_at(i + 1).to_int() == 47 {
          i += 2
          break
        }
        i += 1
      }
      continue
    }
    if is_bundle_ws(c) {
      i += 1
      continue
    }
    if expect_name && bdepth == 0 && pdepth == 0 && sqdepth == 0 {
      if is_js_ident_start(c) {
        let start = i
        i += 1
        while i < n && is_js_ident_part(stmt.code_unit_at(i).to_int()) {
          i += 1
        }
        names.push(slice_str(stmt, start, i))
        expect_name = false
        continue
      }
      expect_name = false
    }
    if c == 123 {
      bdepth += 1
    } else if c == 125 {
      if bdepth > 0 {
        bdepth -= 1
      }
    } else if c == 40 {
      pdepth += 1
    } else if c == 41 {
      if pdepth > 0 {
        pdepth -= 1
      }
    } else if c == 91 {
      sqdepth += 1
    } else if c == 93 {
      if sqdepth > 0 {
        sqdepth -= 1
      }
    } else if c == 44 && bdepth == 0 && pdepth == 0 && sqdepth == 0 {
      expect_name = true
    }
    i += 1
  }
  names
}

///|
/// Hoist duplicated stateless top-level runtime/stdlib helpers from split ESM
/// chunks into a single shared ESM module.
pub fn hoist_shared_split_chunks(
  chunks : Array[String],
  shared_specifier~ : String = "./_shared.mjs",
  minification_penalty_per_decl~ : Int32 = 0,
) -> SharedHoistResult {
  if chunks.length() < 2 {
    return {
      shared_code: "",
      chunks: chunks.copy(),
      hoisted_decls: 0,
      bytes_saved: 0,
    }
  }
  let parsed_chunks : Array[Array[String]] = Array(capacity=chunks.length())
  let all_top_decls : Map[String, Bool] = Map([])
  let decl_text : Map[String, String] = Map([])
  let decl_count : Map[String, Int32] = Map([])
  let decl_conflict : Map[String, Bool] = Map([])
  let decl_order : Array[String] = []
  let mutated_names : Map[String, Bool] = Map([])

  // Pass 1: parse statements, count identical declarations, track conflicts & mutations
  for src in chunks {
    let stmts = split_js_top_level_stmts(src)
    parsed_chunks.push(stmts)
    let seen_in_chunk : Map[String, Bool] = Map([])
    for stmt in stmts {
      let dname = parse_top_level_decl_name(stmt)
      for any_name in collect_top_level_decl_names(stmt) {
        all_top_decls[any_name] = true
      }
      let dummy_refs : Map[String, Bool] = Map([])
      scan_ident_refs_and_mutations(stmt, dname, dummy_refs, mutated_names)
      match dname {
        Some(name) => {
          if seen_in_chunk.contains(name) {
            decl_conflict[name] = true
          } else {
            seen_in_chunk[name] = true
          }
          match decl_text.get(name) {
            Some(prev) =>
              if prev != stmt {
                decl_conflict[name] = true
              } else {
                decl_count[name] = decl_count.get(name).unwrap_or(0) + 1
              }
            None => {
              decl_text[name] = stmt
              decl_count[name] = 1
              decl_order.push(name)
            }
          }
        }
        None => ()
      }
    }
  }

  // Pass 2: initial candidate set (appears identically in >= 2 chunks, hoistable,
  // unmutated, and strictly positive estimated net byte savings)
  let candidates : Map[String, Bool] = Map([])
  for name in decl_order {
    if decl_conflict.contains(name) || mutated_names.contains(name) {
      continue
    }
    let count = decl_count.get(name).unwrap_or(0)
    if count < 2 {
      continue
    }
    match decl_text.get(name) {
      Some(stmt) =>
        if is_hoistable_decl_stmt(stmt, name) {
          let est = estimate_hoist_savings(
            name,
            stmt,
            count,
            minification_penalty=minification_penalty_per_decl,
          )
          if est.estimated_savings > 0 {
            candidates[name] = true
          }
        }
      None => ()
    }
  }

  // Pass 3: transitive closure pruning — any hoisted decl referencing a
  // non-hoisted top-level decl from the chunks cannot live in `_shared.mjs`.
  let candidate_refs : Map[String, Array[String]] = Map([])
  candidates.each(fn(name, _v) {
    match decl_text.get(name) {
      Some(stmt) => {
        let refs : Map[String, Bool] = Map([])
        let dummy_mut : Map[String, Bool] = Map([])
        scan_ident_refs_and_mutations(stmt, Some(name), refs, dummy_mut)
        let top_refs : Array[String] = []
        refs.each(fn(r, _rv) {
          if r != name && all_top_decls.contains(r) {
            top_refs.push(r)
          }
        })
        candidate_refs[name] = top_refs
      }
      None => ()
    }
  })

  let mut changed = true
  while changed {
    changed = false
    let to_remove : Array[String] = []
    candidates.each(fn(name, _v) {
      match candidate_refs.get(name) {
        Some(refs) =>
          for r in refs {
            if !candidates.contains(r) {
              to_remove.push(name)
              break
            }
          }
        None => ()
      }
    })
    for name in to_remove {
      candidates.remove(name)
      changed = true
    }
  }

  let hoisted_list : Array[String] = []
  for name in decl_order {
    if candidates.contains(name) {
      hoisted_list.push(name)
    }
  }
  if hoisted_list.length() == 0 {
    return {
      shared_code: "",
      chunks: chunks.copy(),
      hoisted_decls: 0,
      bytes_saved: 0,
    }
  }

  // Pass 4: emit `_shared.mjs`
  let shared_sb = StringBuilder(capacity=4096)
  for name in hoisted_list {
    match decl_text.get(name) {
      Some(stmt) => {
        shared_sb.write_string(stmt)
        shared_sb.write_char('\n')
      }
      None => ()
    }
  }
  shared_sb.write_string("export{")
  shared_sb.write_string(join_strings(hoisted_list, ","))
  shared_sb.write_string("};\n")
  let shared_code = shared_sb.to_string()

  // Pass 5: rewrite each chunk to import its hoisted declarations
  let out_chunks : Array[String] = Array(capacity=chunks.length())
  let mut orig_total = 0
  let mut new_total = shared_code.length()
  for ci = 0; ci < chunks.length(); ci = ci + 1 {
    orig_total += chunks[ci].length()
    let stmts = parsed_chunks[ci]
    let imported : Array[String] = []
    let kept : Array[String] = []
    for stmt in stmts {
      match parse_top_level_decl_name(stmt) {
        Some(name) =>
          if candidates.contains(name) {
            imported.push(name)
          } else {
            kept.push(stmt)
          }
        None => kept.push(stmt)
      }
    }
    let rewritten = if imported.length() == 0 {
      chunks[ci]
    } else {
      let sb = StringBuilder(capacity=chunks[ci].length())
      sb.write_string("import{")
      sb.write_string(join_strings(imported, ","))
      sb.write_string("}from\"")
      sb.write_string(shared_specifier)
      sb.write_string("\";\n")
      for k in kept {
        sb.write_string(k)
        sb.write_char('\n')
      }
      sb.to_string()
    }
    new_total += rewritten.length()
    out_chunks.push(rewritten)
  }

  let saved = orig_total - new_total
  if saved <= 0 {
    return {
      shared_code: "",
      chunks: chunks.copy(),
      hoisted_decls: 0,
      bytes_saved: 0,
    }
  }
  {
    shared_code,
    chunks: out_chunks,
    hoisted_decls: hoisted_list.length(),
    bytes_saved: saved,
  }
}

///|
fn count_global_ident_freqs(
  src : String,
  freq : Map[String, Int32],
  reserved : Map[String, Bool],
) -> Unit {
  let n = src.length()
  let mut i = 0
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
    if is_bundle_ws(c) {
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
      if is_global_renameable_ident(ident, prev_non_ws) {
        freq[ident] = freq.get(ident).unwrap_or(0) + 1
      } else if prev_non_ws != 46 &&
        ident.length() > 0 &&
        ident.code_unit_at(0).to_int() == 36 {
        reserved[ident] = true
      }
      prev_non_ws = 97
      continue
    }
    prev_non_ws = c
    i += 1
  }
}

///|
fn apply_global_rename_map(
  src : String,
  rename_map : Map[String, String],
) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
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
    if is_bundle_ws(c) {
      out.write_char(Int32::unsafe_to_char(c))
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
      if is_global_renameable_ident(ident, prev_non_ws) {
        out.write_string(rename_map.get(ident).unwrap_or(ident))
      } else {
        out.write_string(ident)
      }
      prev_non_ws = 97
      continue
    }
    out.write_char(Int32::unsafe_to_char(c))
    prev_non_ws = c
    i += 1
  }
  out.to_string()
}

///|
/// Finalize split-ESM chunks (with or without `_shared.mjs`): computes one
/// unified frequency-based global identifier rename map for `_M0*` / `$oob`
/// across `_shared.mjs` and every chunk so ESM `export{...}` / `import{...}`
/// bindings stay consistent while shrinking both declaration bodies and
/// import/export lists, then runs optional builtin helper aliasing (`$0`..`$3`)
/// and `let`/`var` declaration merging per file.
pub fn finalize_hoisted_split_chunks(
  shared_code : String,
  chunks : Array[String],
  run_builtin_alias~ : Bool = false,
  run_merge_let~ : Bool = true,
) -> (String, Array[String]) {
  let global_freq : Map[String, Int32] = Map([])
  let reserved : Map[String, Bool] = Map([])
  if shared_code.length() > 0 {
    count_global_ident_freqs(shared_code, global_freq, reserved)
  }
  for c in chunks {
    count_global_ident_freqs(c, global_freq, reserved)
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
  let mut next_idx = 0
  for idx = 0; idx < pairs.length(); idx = idx + 1 {
    let orig = pairs[idx].0
    let mut short_name = encode_global_name(next_idx)
    while reserved.contains(short_name) || global_freq.contains(short_name) {
      next_idx += 1
      short_name = encode_global_name(next_idx)
    }
    if short_name.length() < orig.length() {
      global_rename[orig] = short_name
      next_idx += 1
    }
  }
  let finalize_one = fn(src : String) -> String {
    if src.length() == 0 {
      return src
    }
    let renamed = if global_rename.length() > 0 {
      apply_global_rename_map(src, global_rename)
    } else {
      src
    }
    let aliased = if run_builtin_alias {
      alias_builtin_helpers(renamed)
    } else {
      renamed
    }
    if run_merge_let {
      merge_let_decls(aliased)
    } else {
      aliased
    }
  }
  let final_shared = finalize_one(shared_code)
  let final_chunks : Array[String] = Array(capacity=chunks.length())
  for c in chunks {
    final_chunks.push(finalize_one(c))
  }
  (final_shared, final_chunks)
}
