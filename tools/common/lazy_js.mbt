///|
/// Build-time chunk dependency graph + lazy on-demand ESM loader generator
/// for `tools/build_split_js --lazy` (inspired by Page-in linking & parallel
/// loading from arXiv:2612.23814).

///|
fn js_escape_string(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 2)
  sb.write_char('"')
  for c in s {
    match c {
      '"' => sb.write_string("\\\"")
      '\\' => sb.write_string("\\\\")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => sb.write_char(c)
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn parse_register_assigns(
  orig_reg_mbt : String,
) -> Array[(String, String, String, String)] {
  let assigns : Array[(String, String, String, String)] = []
  let chars = orig_reg_mbt.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n {
    if i + 10 < n &&
      chars[i] == 'r' &&
      chars[i + 1] == 't' &&
      chars[i + 2] == '.' &&
      chars[i + 3] == 'f' &&
      chars[i + 4] == 'n' &&
      chars[i + 5] == '_' &&
      chars[i + 6] == 's' &&
      chars[i + 7] == 'i' &&
      chars[i + 8] == 'g' &&
      chars[i + 9] == '_' {
      let sig_start = i + 3
      let mut j = i + 10
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > i + 10 && j < n && chars[j] == '[' {
        let sig = slice_chars(chars, sig_start, j)
        let slot_start = j + 1
        j += 1
        while j < n && is_digit(chars[j]) {
          j += 1
        }
        if j > slot_start && j < n && chars[j] == ']' {
          let slot = slice_chars(chars, slot_start, j)
          j += 1
          while j < n && (chars[j] == ' ' || chars[j] == '\t') {
            j += 1
          }
          if j < n && chars[j] == '=' {
            j += 1
            while j < n && (chars[j] == ' ' || chars[j] == '\t') {
              j += 1
            }
            if j + 7 < n &&
              chars[j] == '@' &&
              chars[j + 1] == 'c' &&
              chars[j + 2] == 'h' &&
              chars[j + 3] == 'u' &&
              chars[j + 4] == 'n' &&
              chars[j + 5] == 'k' &&
              chars[j + 6] == '_' {
              let c_start = j + 1
              let mut k = j + 7
              while k < n && is_digit(chars[k]) {
                k += 1
              }
              if k > j + 7 &&
                k + 3 < n &&
                chars[k] == '.' &&
                chars[k + 1] == 'f' &&
                chars[k + 2] == '_' {
                let cname = slice_chars(chars, c_start, k)
                let fn_start = k + 1
                let mut m = k + 3
                while m < n && is_digit(chars[m]) {
                  m += 1
                }
                if m > k + 3 {
                  if m + 3 <= n &&
                    chars[m] == '_' &&
                    chars[m + 1] == 'e' &&
                    chars[m + 2] == 'h' {
                    m += 3
                  }
                  let fn_name = slice_chars(chars, fn_start, m)
                  assigns.push((sig, slot, cname, fn_name))
                  i = m
                  continue
                }
              }
            }
          }
        }
      }
    }
    i += 1
  }
  assigns
}

///|
priv struct LazyChunkMeta {
  chunk_deps : Map[String, Array[String]]
  export_chunks : Map[String, Array[String]]
  start_chunks : Array[String]
}

///|
fn parse_lazy_chunk_meta(
  meta_json : String,
  known_chunks : Map[String, Bool],
) -> LazyChunkMeta {
  let chunk_deps_set : Map[String, Map[String, Bool]] = Map([])
  let export_chunks : Map[String, Array[String]] = Map([])
  let mut start_chunks : Array[String] = []
  let parsed : Json? = Some(@json.parse(meta_json)) catch { _ => None }
  match parsed {
    Some(Object(root)) => {
      let func_to_chunk : Map[String, String] = Map([])
      let slot_to_func : Map[String, String] = Map([])
      match root.get("chunkAssigns") {
        Some(Array(items)) =>
          for item in items {
            match item {
              Array(arr) =>
                if arr.length() >= 4 {
                  match (arr[0], arr[1], arr[2], arr[3]) {
                    (String(sig), Number(slot, ..), String(cname), String(fname)
                    ) => {
                      func_to_chunk[fname] = cname
                      slot_to_func["\{sig}:\{slot.to_int()}"] = fname
                    }
                    _ => ()
                  }
                }
              _ => ()
            }
          }
        _ => ()
      }
      // Map indirect sig -> list of address-taken function names
      let sig_to_indirect_funcs : Map[String, Array[String]] = Map([])
      match root.get("addressTakenBySig") {
        Some(Object(at_obj)) =>
          at_obj.each(fn(sig_name, val) {
            match val {
              Array(fnames) => {
                let arr : Array[String] = []
                for fn_val in fnames {
                  match fn_val {
                    String(fname) => arr.push(fname)
                    _ => ()
                  }
                }
                sig_to_indirect_funcs[sig_name] = arr
              }
              _ => ()
            }
          })
        _ => ()
      }
      // Parse function-level callGraph: func -> (direct callees, indirect sigs)
      let func_direct : Map[String, Array[String]] = Map([])
      let func_indirect_sigs : Map[String, Array[String]] = Map([])
      match root.get("callGraph") {
        Some(Object(cg_obj)) =>
          cg_obj.each(fn(fname, node) {
            match node {
              Object(nobj) => {
                let dirs : Array[String] = []
                match nobj.get("direct") {
                  Some(Array(directs)) =>
                    for d in directs {
                      match d {
                        String(callee) => dirs.push(callee)
                        _ => ()
                      }
                    }
                  _ => ()
                }
                func_direct[fname] = dirs
                let isigs : Array[String] = []
                match nobj.get("indirectSigs") {
                  Some(Array(arr)) =>
                    for isig in arr {
                      match isig {
                        String(sig_name) => isigs.push(sig_name)
                        _ => ()
                      }
                    }
                  _ => ()
                }
                func_indirect_sigs[fname] = isigs
                // Also populate chunk-level deps for loadForChunks()
                match nobj.get("chunk") {
                  Some(String(src_chunk)) =>
                    if known_chunks.contains(src_chunk) {
                      let deps = match chunk_deps_set.get(src_chunk) {
                        Some(m) => m
                        None => {
                          let m : Map[String, Bool] = Map([])
                          chunk_deps_set[src_chunk] = m
                          m
                        }
                      }
                      for callee in dirs {
                        match func_to_chunk.get(callee) {
                          Some(dst_chunk) =>
                            if dst_chunk != src_chunk &&
                              known_chunks.contains(dst_chunk) {
                              deps[dst_chunk] = true
                            }
                          None => ()
                        }
                      }
                      for sig_name in isigs {
                        match sig_to_indirect_funcs.get(sig_name) {
                          Some(cands) =>
                            for cand in cands {
                              match func_to_chunk.get(cand) {
                                Some(dst_chunk) =>
                                  if dst_chunk != src_chunk &&
                                    known_chunks.contains(dst_chunk) {
                                    deps[dst_chunk] = true
                                  }
                                None => ()
                              }
                            }
                          None => ()
                        }
                      }
                    }
                  _ => ()
                }
              }
              _ => ()
            }
          })
        _ => ()
      }
      // Helper: exact function-level BFS closure -> sorted unique chunks
      fn compute_func_chunks(entry_fn : String) -> Array[String] {
        let visited_fn : Map[String, Bool] = Map([])
        let visited_sig : Map[String, Bool] = Map([])
        let queue : Array[String] = [entry_fn]
        visited_fn[entry_fn] = true
        let chunk_set : Map[String, Bool] = Map([])
        let mut qi = 0
        while qi < queue.length() {
          let cur = queue[qi]
          qi += 1
          match func_to_chunk.get(cur) {
            Some(c) => if known_chunks.contains(c) { chunk_set[c] = true }
            None => ()
          }
          match func_direct.get(cur) {
            Some(dirs) =>
              for d in dirs {
                if !visited_fn.contains(d) {
                  visited_fn[d] = true
                  queue.push(d)
                }
              }
            None => ()
          }
          match func_indirect_sigs.get(cur) {
            Some(isigs) =>
              for sig_name in isigs {
                if !visited_sig.contains(sig_name) {
                  visited_sig[sig_name] = true
                  match sig_to_indirect_funcs.get(sig_name) {
                    Some(cands) =>
                      for cand in cands {
                        if !visited_fn.contains(cand) {
                          visited_fn[cand] = true
                          queue.push(cand)
                        }
                      }
                    None => ()
                  }
                }
              }
            None => ()
          }
        }
        let out : Array[String] = []
        chunk_set.each(fn(k, _) { out.push(k) })
        out.sort_by(fn(a, b) { a.compare(b) })
        out
      }
      // Map exportsFn -> exact minimal reachable chunks
      match root.get("exportsFn") {
        Some(Object(exp_obj)) =>
          exp_obj.each(fn(exp_name, val) {
            match val {
              Array(arr) =>
                if arr.length() >= 2 {
                  match (arr[0], arr[1]) {
                    (String(sig), Number(slot, ..)) =>
                      match slot_to_func.get("\{sig}:\{slot.to_int()}") {
                        Some(fname) =>
                          export_chunks[exp_name] = compute_func_chunks(fname)
                        None => ()
                      }
                    _ => ()
                  }
                }
              _ => ()
            }
          })
        _ => ()
      }
      // Map startCall -> exact minimal reachable chunks
      match root.get("startCall") {
        Some(Array(arr)) =>
          if arr.length() >= 2 {
            match (arr[0], arr[1]) {
              (String(sig), Number(slot, ..)) =>
                match slot_to_func.get("\{sig}:\{slot.to_int()}") {
                  Some(fname) => start_chunks = compute_func_chunks(fname)
                  None => ()
                }
              _ => ()
            }
          }
        _ => ()
      }
    }
    _ => ()
  }
  let chunk_deps : Map[String, Array[String]] = Map([])
  chunk_deps_set.each(fn(k, set) {
    let arr : Array[String] = []
    set.each(fn(d, _) { arr.push(d) })
    arr.sort_by(fn(a, b) { a.compare(b) })
    chunk_deps[k] = arr
  })
  { chunk_deps, export_chunks, start_chunks, }
}

///|
/// Generate a lazy on-demand ESM loader (`index.mjs`) with zero top-level
/// static chunk imports, parallel `Promise.all` chunk loading, and transitive
/// dependency resolution (`loadForExport` / `loadForChunks`).
pub fn gen_lazy_register_js(
  orig_reg_mbt : String,
  chunks : Array[String],
  meta_json : String?,
) -> (String, Int32) {
  let sorted_chunks = chunks.copy()
  sorted_chunks.sort_by(fn(a, b) { a.compare(b) })
  let known_chunks : Map[String, Bool] = Map([])
  for c in sorted_chunks {
    known_chunks[c] = true
  }
  let assigns = parse_register_assigns(orig_reg_mbt)
  let use_chunk_reg = assigns.length() == 0 &&
    orig_reg_mbt.contains(".register_chunk(rt)")

  let meta : LazyChunkMeta = match meta_json {
    Some(s) => parse_lazy_chunk_meta(s, known_chunks)
    None => { chunk_deps: Map([]), export_chunks: Map([]), start_chunks: [], }
  }

  let lines : Array[String] = [
    "// Auto-generated by tools/build_split_js --lazy — on-demand ESM chunk loader",
    "const _chunkModCache = new Map();", "const _chunkInFlight = new Map();", "const _rtLoaded = new WeakMap();",
    "",
  ]

  // allChunks
  let quoted_chunks : Array[String] = []
  for c in sorted_chunks {
    quoted_chunks.push(js_escape_string(c))
  }
  let all_chunks_csv = join_strings(quoted_chunks, ", ")
  lines.push("export const allChunks = [\{all_chunks_csv}];")

  // chunkDeps
  lines.push("export const chunkDeps = {")
  for c in sorted_chunks {
    let deps = meta.chunk_deps.get(c).unwrap_or([])
    let qdeps : Array[String] = []
    for d in deps {
      qdeps.push(js_escape_string(d))
    }
    let qdeps_csv = join_strings(qdeps, ", ")
    lines.push("  \{js_escape_string(c)}: [\{qdeps_csv}],")
  }
  lines.push("};")

  // exportChunks
  let exp_keys : Array[String] = []
  meta.export_chunks.each(fn(k, _) { exp_keys.push(k) })
  exp_keys.sort_by(fn(a, b) { a.compare(b) })
  lines.push("export const exportChunks = {")
  for k in exp_keys {
    match meta.export_chunks.get(k) {
      Some(clist) => {
        let qlist : Array[String] = []
        for c in clist {
          qlist.push(js_escape_string(c))
        }
        let qcsv = join_strings(qlist, ", ")
        lines.push("  \{js_escape_string(k)}: [\{qcsv}],")
      }
      None => ()
    }
  }
  lines.push("};")

  // startChunk
  let qstart : Array[String] = []
  for c in meta.start_chunks {
    qstart.push(js_escape_string(c))
  }
  let qstart_csv = join_strings(qstart, ", ")
  lines.push("export const startChunks = [\{qstart_csv}];")
  lines.push("")

  // Per-chunk assignment table when < 64 funcs (no register_chunk)
  if !use_chunk_reg && assigns.length() > 0 {
    let by_chunk : Map[String, Array[(String, String, String)]] = Map([])
    for a in assigns {
      let (sig, slot, cname, fn_name) = a
      let list = match by_chunk.get(cname) {
        Some(l) => l
        None => {
          let l : Array[(String, String, String)] = []
          by_chunk[cname] = l
          l
        }
      }
      list.push((sig, slot, fn_name))
    }
    lines.push("const _chunkAssigns = {")
    for c in sorted_chunks {
      match by_chunk.get(c) {
        Some(list) => {
          let entries : Array[String] = []
          for item in list {
            let (sig, slot, fn_name) = item
            entries.push(
              "[\{js_escape_string(sig)}, \{slot}, \{js_escape_string(fn_name)}]",
            )
          }
          let entries_csv = join_strings(entries, ", ")
          lines.push("  \{js_escape_string(c)}: [\{entries_csv}],")
        }
        None => ()
      }
    }
    lines.push("};")
    lines.push("")
  }

  lines.push("function _getRtSet(rt) {")
  lines.push("  let s = _rtLoaded.get(rt);")
  lines.push("  if (!s) { s = new Set(); _rtLoaded.set(rt, s); }")
  lines.push("  return s;")
  lines.push("}")
  lines.push("")
  lines.push("async function _importChunk(cname) {")
  lines.push("  const cached = _chunkModCache.get(cname);")
  lines.push("  if (cached) return cached;")
  lines.push("  let p = _chunkInFlight.get(cname);")
  lines.push("  if (!p) {")
  lines.push("    p = import(`./${cname}.mjs`)")
  lines.push("      .then((mod) => {")
  lines.push("        _chunkModCache.set(cname, mod);")
  lines.push("        return mod;")
  lines.push("      })")
  lines.push("      .finally(() => {")
  lines.push("        if (_chunkInFlight.get(cname) === p) {")
  lines.push("          _chunkInFlight.delete(cname);")
  lines.push("        }")
  lines.push("      });")
  lines.push("    _chunkInFlight.set(cname, p);")
  lines.push("  }")
  lines.push("  return p;")
  lines.push("}")
  lines.push("")
  lines.push("export async function loadChunk(rt, cname) {")
  lines.push("  const loaded = _getRtSet(rt);")
  lines.push("  if (loaded.has(cname)) return;")
  lines.push("  const mod = await _importChunk(cname);")
  lines.push("  if (loaded.has(cname)) return;")
  if use_chunk_reg {
    lines.push("  mod.register_chunk(rt);")
  } else if assigns.length() > 0 {
    lines.push("  const entries = _chunkAssigns[cname];")
    lines.push("  if (entries) {")
    lines.push("    for (const [sig, slot, fnName] of entries) {")
    lines.push("      rt[sig][slot] = mod[fnName];")
    lines.push("    }")
    lines.push("  }")
  }
  lines.push("  loaded.add(cname);")
  lines.push("}")
  lines.push("")
  lines.push("export async function loadChunks(rt, cnames) {")
  lines.push("  await Promise.all(cnames.map((c) => loadChunk(rt, c)));")
  lines.push("}")
  lines.push("")
  lines.push("export function resolveClosure(entryChunks) {")
  lines.push("  const visited = new Set();")
  lines.push("  const queue = [];")
  lines.push("  for (const c of entryChunks) {")
  lines.push("    if (c && !visited.has(c)) { visited.add(c); queue.push(c); }")
  lines.push("  }")
  lines.push("  for (let i = 0; i < queue.length; i++) {")
  lines.push("    const deps = chunkDeps[queue[i]];")
  lines.push("    if (!deps) continue;")
  lines.push("    for (const d of deps) {")
  lines.push("      if (!visited.has(d)) { visited.add(d); queue.push(d); }")
  lines.push("    }")
  lines.push("  }")
  lines.push("  return queue;")
  lines.push("}")
  lines.push("")
  lines.push("export async function loadForChunks(rt, entryChunks) {")
  lines.push("  const needed = resolveClosure(entryChunks);")
  lines.push("  await loadChunks(rt, needed);")
  lines.push("  return needed;")
  lines.push("}")
  lines.push("")
  lines.push("export async function loadForExport(rt, exportName) {")
  lines.push("  const needed = exportChunks[exportName];")
  lines.push("  if (!needed) {")
  lines.push(
    "    throw new Error(`Unknown export for lazy load: ${exportName}`);",
  )
  lines.push("  }")
  lines.push(
    "  const merged = startChunks.length > 0 ? Array.from(new Set([...startChunks, ...needed])) : needed;",
  )
  lines.push("  await loadChunks(rt, merged);")
  lines.push("  return merged;")
  lines.push("}")
  lines.push("")
  lines.push("export async function registerAll(rt) {")
  lines.push("  await loadChunks(rt, allChunks);")
  lines.push("}")
  lines.push("")
  lines.push("export function getLoadedChunks(rt) {")
  lines.push("  const loaded = _rtLoaded.get(rt);")
  lines.push("  return loaded ? Array.from(loaded).sort() : [];")
  lines.push("}")
  lines.push("")

  let count = if assigns.length() > 0 {
    assigns.length()
  } else if use_chunk_reg {
    sorted_chunks.length()
  } else {
    0
  }
  (join_strings(lines, "\n"), count)
}
