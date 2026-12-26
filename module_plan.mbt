///|
/// Phase 14: SSA 経路と SSA 以外の共通生成（runtime/boot/メタ）が使うモジュール計画。
/// 旧 Legacy emitter 撤去に伴い `emitter_func.mbt` から共有部分だけを分離した。

///|
priv struct FuncPlan {
  wasm_idx : Int32
  sig_id : Int32
  slot_in_sig : Int32
  chunk_id : Int32 // -1 for imported, -2 for dead/dropped, -3 for overridden w/ dropped body
  mbt_name : String
  import_field : String? // field name on Host struct if imported
  import_origin : (String, String)? // original (module_name, name) if imported
  override_field : String? // field name on Overrides struct if overridable
}

///|
priv struct ModulePlan {
  mod_name : String
  chunk_size : Int32
  num_chunks : Int32
  num_dropped_funcs : Int32
  num_overridden_funcs : Int32
  reachable_def_indices : Array[Int32]
  canonical_sigs : Array[FuncType]
  type_to_sig : Array[Int32] // wasm type_idx -> canonical sig_id
  sig_counts : Array[Int32] // number of functions per canonical sig_id
  funcs : Array[FuncPlan] // indexed by wasm func idx (imports first, then defined)
  num_imported_funcs : Int32
  global_types : Array[ValType]
  num_imported_globals : Int32
  mem_min : Int32
  mem_max : Int32
  mem_shared : Bool
  eh : Bool
  func_may_throw : Array[Bool]
  has_memory : Bool
  table_types : Array[ValType]
  table_mins : Array[Int32]
  table_maxs : Array[Int32]
  // Step 4: 静的 indirect call promotion 用のテーブル解析結果。
  // 添字は Wasm テーブル索引空間（imported tables → defined tables）。
  // `table_immutable[t]`: 実行中にスロット内容が変化し得ないテーブル。
  // `table_static_known[t]`: active elem のオフセットが全て静的に既知。
  // `table_slots[t]`: immutable かつ static-known なテーブルの slot -> func_idx
  // （active elem をモジュール順に適用した結果。未初期化/null は -1）。
  table_immutable : Array[Bool]
  table_static_known : Array[Bool]
  table_slots : Array[Map[Int32, Int32]]
  use_external_data : Bool
  total_data_bytes : Int32
}

///|
fn build_module_plan(
  m : WasmModule,
  cfg : TranspileConfig,
) -> ModulePlan raise TranspileError {
  let sig_map : Map[String, Int32] = Map([])
  let canonical_sigs : Array[FuncType] = []
  let type_to_sig : Array[Int32] = Array(capacity=m.types.length())
  for ft in m.types {
    let k = sig_key(ft)
    let sid = match sig_map.get(k) {
      Some(id) => id
      None => {
        let id = canonical_sigs.length()
        sig_map[k] = id
        canonical_sigs.push(ft)
        id
      }
    }
    type_to_sig.push(sid)
  }

  let sig_counts = Array::make(canonical_sigs.length(), 0)
  let funcs : Array[FuncPlan] = []
  let used_import_fields : Map[String, Int32] = Map([])

  let mut mem_min = 0
  let mut mem_max = 65536
  let mut mem_shared = false
  let mut has_memory = false
  let global_types : Array[ValType] = []
  let table_types : Array[ValType] = []
  let table_mins : Array[Int32] = []
  let table_maxs : Array[Int32] = []
  let mut num_imported_tables = 0

  for imp in m.imports {
    match imp.desc {
      Func(tidx) => {
        if tidx < 0 || tidx >= type_to_sig.length() {
          raise TranspileError("invalid import type index \{tidx}")
        }
        let sid = type_to_sig[tidx]
        let slot = sig_counts[sid]
        sig_counts[sid] = slot + 1
        let base_field = sanitize_ident(imp.module_name + "_" + imp.name)
        let field = match used_import_fields.get(base_field) {
          None => {
            used_import_fields[base_field] = 1
            base_field
          }
          Some(c) => {
            used_import_fields[base_field] = c + 1
            base_field + "_" + c.to_string()
          }
        }
        let fidx = funcs.length()
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id: -1,
          mbt_name: "imp_" + fidx.to_string(),
          import_field: Some(field),
          import_origin: Some((imp.module_name, imp.name)),
          override_field: None,
        })
      }
      Memory(lim) => {
        has_memory = true
        mem_min = lim.min
        mem_shared = lim.shared
        mem_max = match lim.max {
          Some(mx) => mx
          None => 65536
        }
      }
      Global(vt, _) => global_types.push(vt)
      Table(elem, lim) => {
        num_imported_tables += 1
        table_types.push(elem)
        table_mins.push(lim.min)
        table_maxs.push(
          match lim.max {
            Some(mx) => mx
            None => -1
          },
        )
      }
    }
  }
  let num_imported_funcs = funcs.length()
  let num_imported_globals = global_types.length()

  for mem in m.memories {
    if !has_memory {
      has_memory = true
      mem_min = mem.min
      mem_shared = mem.shared
      mem_max = match mem.max {
        Some(mx) => mx
        None => 65536
      }
    }
  }
  for g in m.globals {
    global_types.push(g.val_type)
  }
  for t in m.tables {
    table_types.push(t.elem_type)
    table_mins.push(t.limits.min)
    table_maxs.push(
      match t.limits.max {
        Some(mx) => mx
        None => -1
      },
    )
  }

  let chunk_size = if cfg.chunk_size <= 0 { 250 } else { cfg.chunk_size }
  let num_defined = m.func_type_indices.length()

  let override_set : Map[String, Bool] = Map([])
  let override_globs : Array[String] = []
  for name in cfg.override_funcs {
    if name.contains("*") {
      override_globs.push(name)
    } else {
      override_set[name] = true
    }
  }
  fn matches_override_name(name : String) -> Bool {
    if override_set.contains(name) {
      return true
    }
    for pat in override_globs {
      if match_override_glob(name, pat) {
        return true
      }
    }
    false
  }
  let export_func_names : Map[Int32, Array[String]] = Map([])
  for exp in m.exports {
    match exp.kind {
      Func =>
        match export_func_names.get(exp.index) {
          Some(arr) => arr.push(exp.name)
          None => export_func_names[exp.index] = [exp.name]
        }
      _ => ()
    }
  }
  let matched_overrides : Map[Int32, String] = Map([])
  let skip_body_fidxs : Map[Int32, Bool] = Map([])
  if override_set.length() > 0 || override_globs.length() > 0 {
    for i = 0; i < num_defined; i = i + 1 {
      let fidx = num_imported_funcs + i
      let mut hit : String? = None
      match m.func_names.get(fidx) {
        Some(n) => if matches_override_name(n) { hit = Some(n) }
        None => ()
      }
      if hit is None {
        match export_func_names.get(fidx) {
          Some(names) =>
            for n in names {
              if matches_override_name(n) {
                hit = Some(n)
                break
              }
            }
          None => ()
        }
      }
      match hit {
        Some(n) => {
          matched_overrides[fidx] = n
          if cfg.drop_overridden_bodies {
            skip_body_fidxs[fidx] = true
          }
        }
        None => ()
      }
    }
  }

  let reachable = if cfg.enable_dce {
    compute_reachable_funcs(m, num_imported_funcs, skip_body_fidxs)
  } else {
    FixedArray::make(num_imported_funcs + num_defined, true)
  }
  let reachable_def_indices : Array[Int32] = []
  let used_override_fields : Map[String, Int32] = Map([])
  let mut num_dropped_funcs = 0
  let mut num_overridden_funcs = 0

  for i = 0; i < num_defined; i = i + 1 {
    let fidx = num_imported_funcs + i
    let tidx = m.func_type_indices[i]
    let sid = type_to_sig[tidx]
    if reachable[fidx] {
      let slot = sig_counts[sid]
      sig_counts[sid] = slot + 1
      let override_field : String? = match matched_overrides.get(fidx) {
        Some(raw_name) => {
          num_overridden_funcs += 1
          let base = sanitize_ident(raw_name)
          let field = match used_override_fields.get(base) {
            None => {
              used_override_fields[base] = 1
              base
            }
            Some(c) => {
              used_override_fields[base] = c + 1
              base + "_" + c.to_string()
            }
          }
          Some(field)
        }
        None => None
      }
      if override_field is Some(_) && cfg.drop_overridden_bodies {
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id: -3,
          mbt_name: "f_" + fidx.to_string(),
          import_field: None,
          import_origin: None,
          override_field,
        })
      } else {
        let live_idx = reachable_def_indices.length()
        reachable_def_indices.push(i)
        let chunk_id = live_idx / chunk_size
        funcs.push({
          wasm_idx: fidx,
          sig_id: sid,
          slot_in_sig: slot,
          chunk_id,
          mbt_name: "f_" + fidx.to_string(),
          import_field: None,
          import_origin: None,
          override_field,
        })
      }
    } else {
      num_dropped_funcs += 1
      funcs.push({
        wasm_idx: fidx,
        sig_id: sid,
        slot_in_sig: -1,
        chunk_id: -2,
        mbt_name: "f_" + fidx.to_string(),
        import_field: None,
        import_origin: None,
        override_field: None,
      })
    }
  }
  if canonical_sigs.length() >= 1024 {
    raise TranspileError(
      "too many canonical signatures (\{canonical_sigs.length()} >= 1024) for func_packed",
    )
  }
  for sid = 0; sid < sig_counts.length(); sid = sid + 1 {
    if sig_counts[sid] >= 1048576 {
      raise TranspileError(
        "too many functions in signature \{sid} (\{sig_counts[sid]} >= 1048576) for func_packed",
      )
    }
  }

  let num_live = reachable_def_indices.length()
  let num_chunks = if num_live == 0 {
    0
  } else {
    ((num_live.to_int64() + chunk_size.to_int64() - 1L) / chunk_size.to_int64()).to_int()
  }

  // Deterministic Tarjan SCC + weighted call-graph locality chunk packing
  let packed_reachable_def_indices = if num_chunks > 1 {
    pack_chunks_by_locality(
      m, reachable_def_indices, num_imported_funcs, num_defined, chunk_size, funcs,
    )
  } else {
    reachable_def_indices
  }

  // Step 4: テーブル不変性解析と静的スロットマップ。
  //
  // 不変（immutable）とみなせる条件（全て満たす場合のみ）:
  //   1. imported table でないこと。imported table はホスト側が所有し、
  //      ホストが table.set / table.grow / table.copy 等を直接呼べるため可変。
  //   2. exported table でないこと。export されたテーブルはホストが同じ
  //      テーブルを参照でき、table.set / table.grow 等で書き換えられるため可変。
  //   3. 到達可能な定義関数（compute_reachable_funcs。start・export・elem・
  //      global 初期化式から到達）の本体に、そのテーブルを書き換える命令が
  //      無いこと: table.set / table.grow / table.fill / table.init(eidx, t) /
  //      table.copy(dst=t, src)。table.get / table.size は読み取り専用。
  //      到達不能関数は実行されないので検査対象外（保守的には到達可能のみ）。
  //      override で本体を破棄する関数もここでは本体を走査する（保守的）。
  //      global 初期化式は定数式なのでテーブルを変更できない。start 関数は
  //      compute_reachable_funcs が到達可能として含める。
  //   4. （スロットマップが既知であること）そのテーブルを対象とする全 active
  //      elem セグメントのオフセットが単一の i32.const であること。非定数
  //      オフセットがあると実行時の初期化内容が静的に分からないため
  //      `table_static_known[t] = false` として promotion をスキップする。
  //      テーブル自体は不変でも、スロット内容が既知とは限らない。
  //      passive / declarative elem は instantiation でテーブルを変更しない
  //      （passive は table.init 経由のみで、それは条件 3 で検出される）。
  //   5. 要素型が funcref であること（call_indirect の対象として有効）。
  //
  // 静的スロットマップは active elem セグメントをモジュール順に適用して作る。
  // 後続の active elem は先行する同じ slot を上書きする（Wasm の
  // instantiation 順）。func_indices[i] == -1 は ref.null なので -1 を格納。
  let num_tables = table_types.length()
  let table_immutable = Array::make(num_tables, true)
  let table_static_known = Array::make(num_tables, true)
  for t = 0; t < num_imported_tables; t = t + 1 {
    table_immutable[t] = false
  }
  for exp in m.exports {
    match exp.kind {
      Table =>
        if exp.index >= 0 && exp.index.to_int() < num_tables {
          table_immutable[exp.index] = false
        }
      _ => ()
    }
  }
  let table_mutated = FixedArray::make(num_tables, false)
  for i = 0; i < num_defined; i = i + 1 {
    let fidx = num_imported_funcs + i
    if reachable[fidx] && i < m.codes.length() {
      collect_table_mutations(m.codes[i].body, table_mutated)
    }
  }
  for t = 0; t < num_tables; t = t + 1 {
    if table_mutated[t] {
      table_immutable[t] = false
    }
    if table_types[t] != FuncRef {
      table_immutable[t] = false
    }
  }
  let table_slots : Array[Map[Int32, Int32]] = Array(capacity=num_tables)
  for t = 0; t < num_tables; t = t + 1 {
    table_slots.push(Map([]))
  }
  for seg in m.elems {
    match seg.mode {
      Active(tidx, offset_expr) =>
        if tidx >= 0 && tidx.to_int() < num_tables && table_immutable[tidx] {
          let mut offset : Int32? = None
          if offset_expr.length() == 1 {
            match offset_expr[0] {
              I32Const(v) => offset = Some(v)
              _ => ()
            }
          }
          if seg.elem_type != FuncRef {
            table_static_known[tidx] = false
          } else {
            match offset {
              None => table_static_known[tidx] = false
              Some(off) => {
                // Wasm の elem offset は i32 を unsigned として扱う。
                let off_u = if off < 0 {
                  off.to_int64() + 4294967296L
                } else {
                  off.to_int64()
                }
                let slots = table_slots[tidx]
                for i = 0; i < seg.func_indices.length(); i = i + 1 {
                  let slot64 = off_u + i.to_int64()
                  if slot64 < 0L || slot64 > 2147483647L {
                    table_static_known[tidx] = false
                  } else {
                    slots[slot64.to_int()] = seg.func_indices[i]
                  }
                }
              }
            }
          }
        }
      _ => ()
    }
  }

  let mut total_data_bytes_64 = 0L
  for d in m.datas {
    total_data_bytes_64 += d.data.length().to_int64()
    if total_data_bytes_64 > 2147483647L {
      raise TranspileError("total data segment size exceeds Int32 limit")
    }
  }
  let total_data_bytes = total_data_bytes_64.to_int()
  let use_external_data = total_data_bytes > cfg.external_data_threshold

  {
    mod_name: cfg.mod_name,
    chunk_size,
    num_chunks,
    num_dropped_funcs,
    num_overridden_funcs,
    reachable_def_indices: packed_reachable_def_indices,
    canonical_sigs,
    type_to_sig,
    sig_counts,
    funcs,
    num_imported_funcs,
    global_types,
    num_imported_globals,
    mem_min,
    mem_max,
    mem_shared,
    eh: module_has_legacy_eh(m),
    func_may_throw: compute_func_may_throw(
      m,
      module_has_legacy_eh(m),
      funcs,
      num_imported_funcs,
    ),
    has_memory,
    table_types,
    table_mins,
    table_maxs,
    table_immutable,
    table_static_known,
    table_slots,
    use_external_data,
    total_data_bytes,
  }
}

///|
/// Step 4: テーブルを書き換え得る命令を集める（到達不能コードも含む）。
/// `table.set` / `table.grow` / `table.fill` は対象テーブルを直接変更し、
/// `table.init(eidx, t)` は passive elem を t へコピーする。`table.copy(dst, src)`
/// は dst だけを書き換える（src は読み取りのみ）。`table.get` / `table.size` は
/// 読み取り専用なので含めない。
fn collect_table_mutations(
  instrs : Array[Instr],
  mutated : FixedArray[Bool],
) -> Unit {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        TableSet(t) | TableGrow(t) | TableFill(t) =>
          if t >= 0 && t.to_int() < mutated.length() {
            mutated[t] = true
          }
        TableInit(_, t) =>
          if t >= 0 && t.to_int() < mutated.length() {
            mutated[t] = true
          }
        TableCopy(dst, _) =>
          if dst >= 0 && dst.to_int() < mutated.length() {
            mutated[dst] = true
          }
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(else_b)
          stack.push(then_b)
        }
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push(c.body)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
}

///|
fn collect_instr_refs(instrs : Array[Instr], out : Array[Int32]) -> Unit {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, 0)]
  while stack.length() > 0 {
    let top = stack.length() - 1
    let (cur, idx) = stack[top]
    if idx >= cur.length() {
      let _ = stack.pop()
      continue
    }
    stack[top] = (cur, idx + 1)
    match cur[idx] {
      Call(fidx) | RefFunc(fidx) => out.push(fidx)
      Block(_, body) | Loop(_, body) => stack.push((body, 0))
      If(_, then_b, else_b) => {
        stack.push((else_b, 0))
        stack.push((then_b, 0))
      }
      LegacyTry(_, body, catches, _) => {
        for i = catches.length() - 1; i >= 0; i = i - 1 {
          stack.push((catches[i].body, 0))
        }
        stack.push((body, 0))
      }
      _ => ()
    }
  }
}

///|
/// Exports・start・elem（間接呼び出しテーブル）・global 初期化式から到達可能な
/// Wasm 関数集合を求める。`skip_body_fidxs` は本体を辿らない（override で本体破棄）。
fn compute_reachable_funcs(
  m : WasmModule,
  num_imported_funcs : Int32,
  skip_body_fidxs : Map[Int32, Bool],
) -> FixedArray[Bool] {
  let total = num_imported_funcs + m.codes.length()
  let visited = FixedArray::make(total, false)
  let queue : Array[Int32] = []

  fn mark(fidx : Int32) -> Unit {
    if fidx >= 0 && fidx < total && !visited[fidx] {
      visited[fidx] = true
      queue.push(fidx)
    }
  }

  for exp in m.exports {
    match exp.kind {
      Func => mark(exp.index)
      _ => ()
    }
  }
  match m.start {
    Some(fidx) => mark(fidx)
    None => ()
  }
  for seg in m.elems {
    for fidx in seg.func_indices {
      if fidx >= 0 {
        mark(fidx)
      }
    }
  }
  let init_refs : Array[Int32] = []
  for g in m.globals {
    collect_instr_refs(g.init, init_refs)
  }
  for fidx in init_refs {
    mark(fidx)
  }

  let mut head = 0
  let refs : Array[Int32] = []
  while head < queue.length() {
    let fidx = queue[head]
    head += 1
    if fidx >= num_imported_funcs && !skip_body_fidxs.contains(fidx) {
      let def_idx = fidx - num_imported_funcs
      refs.clear()
      collect_instr_refs(m.codes[def_idx].body, refs)
      for target in refs {
        mark(target)
      }
    }
  }
  visited
}

///|
/// 本体で書き込みのある local 添字を集める（到達不能コードも含む）。
fn collect_modified_locals(
  instrs : Array[Instr],
  modified : Map[Int32, Bool],
) -> Unit {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        LocalSet(idx) | LocalTee(idx) => modified[idx] = true
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, then_b, else_b) => {
          stack.push(else_b)
          stack.push(then_b)
        }
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push(c.body)
          }
          stack.push(body)
        }
        _ => ()
      }
    }
  }
}

///|
fn sat_add_i32(a : Int32, b : Int32) -> Int32 {
  let cap = 1000000000
  if a >= cap - b {
    cap
  } else {
    a + b
  }
}

///|
fn collect_call_weights(
  instrs : Array[Instr],
  loop_depth : Int32,
  num_imported_funcs : Int32,
  def_to_live : FixedArray[Int32],
  src_u : Int32,
  out_edges : Map[Int32, Int32],
) -> Unit {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, loop_depth)]
  while stack.length() > 0 {
    let (cur, ld) = stack.pop().unwrap()
    for instr in cur {
      match instr {
        Call(fidx) =>
          if fidx >= num_imported_funcs {
            let def_i = fidx - num_imported_funcs
            if def_i >= 0 && def_i < def_to_live.length() {
              let v = def_to_live[def_i]
              if v >= 0 && v != src_u {
                let shift = if ld * 3 > 12 { 12 } else { ld * 3 }
                let w = 1 << shift
                let prev = out_edges.get(v).unwrap_or(0)
                out_edges[v] = sat_add_i32(prev, w)
              }
            }
          }
        Block(_, body) => stack.push((body, ld))
        Loop(_, body) => stack.push((body, ld + 1))
        If(_, then_b, else_b) => {
          stack.push((else_b, ld))
          stack.push((then_b, ld))
        }
        LegacyTry(_, body, catches, _) => {
          for c in catches {
            stack.push((c.body, ld))
          }
          stack.push((body, ld))
        }
        _ => ()
      }
    }
  }
}

///|
fn pack_chunks_by_locality(
  m : WasmModule,
  reachable_def_indices : Array[Int32],
  num_imported_funcs : Int32,
  num_defined : Int32,
  chunk_size : Int32,
  funcs : Array[FuncPlan],
) -> Array[Int32] {
  let n = reachable_def_indices.length()
  let def_to_live = FixedArray::make(num_defined, -1)
  for u = 0; u < n; u = u + 1 {
    def_to_live[reachable_def_indices[u]] = u
  }

  // 1. Build directed adjacency (sorted) and undirected affinity lists
  let adj : Array[Array[Int32]] = Array(capacity=n)
  let aff_map : Array[Map[Int32, Int32]] = Array(capacity=n)
  for _u = 0; _u < n; _u = _u + 1 {
    adj.push([])
    aff_map.push(Map([]))
  }
  for u = 0; u < n; u = u + 1 {
    let def_i = reachable_def_indices[u]
    let out_edges : Map[Int32, Int32] = Map([])
    if def_i >= 0 && def_i < m.codes.length() {
      collect_call_weights(
        m.codes[def_i].body,
        0,
        num_imported_funcs,
        def_to_live,
        u,
        out_edges,
      )
    }
    let targets : Array[Int32] = []
    out_edges.each(fn(v, w) {
      targets.push(v)
      let prev_uv = aff_map[u].get(v).unwrap_or(0)
      aff_map[u][v] = sat_add_i32(prev_uv, w)
      let prev_vu = aff_map[v].get(u).unwrap_or(0)
      aff_map[v][u] = sat_add_i32(prev_vu, w)
    })
    targets.sort()
    adj[u] = targets
  }
  let aff : Array[Array[(Int32, Int32)]] = Array(capacity=n)
  for u = 0; u < n; u = u + 1 {
    let pairs : Array[(Int32, Int32)] = []
    aff_map[u].each(fn(v, w) { pairs.push((v, w)) })
    pairs.sort_by(fn(a, b) { a.0.compare(b.0) })
    aff.push(pairs)
  }

  // 2. Iterative Tarjan SCC in ascending live index order
  let index_arr = FixedArray::make(n, -1)
  let lowlink = FixedArray::make(n, 0)
  let on_stack = FixedArray::make(n, false)
  let tarjan_stack : Array[Int32] = []
  let scc_id = FixedArray::make(n, -1)
  let sccs : Array[Array[Int32]] = []
  let mut cur_index = 0

  // Explicit DFS stack: (node, next_edge_idx)
  let dfs_stack : Array[(Int32, Int32)] = []
  for start = 0; start < n; start = start + 1 {
    if index_arr[start] != -1 {
      continue
    }
    index_arr[start] = cur_index
    lowlink[start] = cur_index
    cur_index += 1
    tarjan_stack.push(start)
    on_stack[start] = true
    dfs_stack.push((start, 0))

    while dfs_stack.length() > 0 {
      let top_pos = dfs_stack.length() - 1
      let (v, ei) = dfs_stack[top_pos]
      let edges = adj[v]
      if ei < edges.length() {
        dfs_stack[top_pos] = (v, ei + 1)
        let w = edges[ei]
        if index_arr[w] == -1 {
          index_arr[w] = cur_index
          lowlink[w] = cur_index
          cur_index += 1
          tarjan_stack.push(w)
          on_stack[w] = true
          dfs_stack.push((w, 0))
        } else if on_stack[w] {
          if index_arr[w] < lowlink[v] {
            lowlink[v] = index_arr[w]
          }
        }
      } else {
        ignore(dfs_stack.pop())
        if lowlink[v] == index_arr[v] {
          let sid = sccs.length()
          let comp : Array[Int32] = []
          while true {
            let w = tarjan_stack.pop().unwrap()
            on_stack[w] = false
            scc_id[w] = sid
            comp.push(w)
            if w == v {
              break
            }
          }
          comp.sort()
          sccs.push(comp)
        }
        if dfs_stack.length() > 0 {
          let parent = dfs_stack[dfs_stack.length() - 1].0
          if lowlink[v] < lowlink[parent] {
            lowlink[parent] = lowlink[v]
          }
        }
      }
    }
  }

  // 3. Deterministic greedy SCC + degree-normalized affinity chunk packing
  // Normalizing candidate affinity by sqrt(total_deg[c]) prevents global utility
  // hubs (e.g. allocators, printk) from pulling unrelated subsystems together.
  let inv_sqrt_deg = FixedArray::make(n, 1.0)
  for u = 0; u < n; u = u + 1 {
    let mut deg = 0
    for pair in aff[u] {
      deg = sat_add_i32(deg, pair.1)
    }
    if deg > 0 {
      inv_sqrt_deg[u] = 1.0 / deg.to_double().sqrt()
    }
  }

  let assigned = FixedArray::make(n, false)
  let score = FixedArray::make(n, 0)
  let in_cands = FixedArray::make(n, false)
  let cands : Array[Int32] = []
  let ordered_defs : Array[Int32] = Array(capacity=n)
  let mut next_unassigned = 0
  let mut cur_chunk_id = 0

  fn add_node(
    u : Int32,
    cur : Array[Int32],
    assigned : FixedArray[Bool],
    score : FixedArray[Int32],
    in_cands : FixedArray[Bool],
    cands : Array[Int32],
    aff : Array[Array[(Int32, Int32)]],
  ) -> Unit {
    assigned[u] = true
    cur.push(u)
    for pair in aff[u] {
      let nb = pair.0
      let w = pair.1
      if !assigned[nb] {
        if !in_cands[nb] {
          in_cands[nb] = true
          cands.push(nb)
        }
        score[nb] = sat_add_i32(score[nb], w)
      }
    }
  }

  while ordered_defs.length() < n {
    while next_unassigned < n && assigned[next_unassigned] {
      next_unassigned += 1
    }
    if next_unassigned >= n {
      break
    }
    let cur : Array[Int32] = Array(capacity=chunk_size)
    // Seed chunk with next_unassigned and its SCC members
    let seed = next_unassigned
    let seed_scc = sccs[scc_id[seed]]
    for node in seed_scc {
      if !assigned[node] && cur.length() < chunk_size {
        add_node(node, cur, assigned, score, in_cands, cands, aff)
      }
    }
    if !assigned[seed] && cur.length() < chunk_size {
      add_node(seed, cur, assigned, score, in_cands, cands, aff)
    }

    while cur.length() < chunk_size {
      let mut best = -1
      let mut best_score = -1.0
      for c in cands {
        if !assigned[c] {
          let sc = score[c].to_double() * inv_sqrt_deg[c]
          if sc > best_score || (sc == best_score && (best == -1 || c < best)) {
            best = c
            best_score = sc
          }
        }
      }
      if best == -1 {
        while next_unassigned < n && assigned[next_unassigned] {
          next_unassigned += 1
        }
        if next_unassigned >= n {
          break
        }
        best = next_unassigned
      }
      let comp = sccs[scc_id[best]]
      let mut unassigned_in_comp = 0
      for node in comp {
        if !assigned[node] {
          unassigned_in_comp += 1
        }
      }
      if unassigned_in_comp > 1 &&
        cur.length() + unassigned_in_comp <= chunk_size {
        for node in comp {
          if !assigned[node] {
            add_node(node, cur, assigned, score, in_cands, cands, aff)
          }
        }
      } else {
        add_node(best, cur, assigned, score, in_cands, cands, aff)
      }
    }

    for c in cands {
      score[c] = 0
      in_cands[c] = false
    }
    cands.clear()

    for u in cur {
      let def_i = reachable_def_indices[u]
      let fidx = num_imported_funcs + def_i
      let fp = funcs[fidx]
      funcs[fidx] = { ..fp, chunk_id: cur_chunk_id, }
      ordered_defs.push(def_i)
    }
    cur_chunk_id += 1
  }
  ordered_defs
}

///|
/// Simple `*` glob matcher for `--override` patterns (supports prefix*, *suffix,
/// *mid*, and multi-wildcard patterns).
fn match_override_glob(name : String, pattern : String) -> Bool {
  let n_len = name.length()
  let p_len = pattern.length()
  let mut ni = 0
  let mut pi = 0
  let mut star_pi = -1
  let mut star_ni = 0
  while ni < n_len {
    if pi < p_len && pattern.code_unit_at(pi) == 42 {
      // '*'
      star_pi = pi
      star_ni = ni
      pi += 1
    } else if pi < p_len && pattern.code_unit_at(pi) == name.code_unit_at(ni) {
      ni += 1
      pi += 1
    } else if star_pi != -1 {
      pi = star_pi + 1
      star_ni += 1
      ni = star_ni
    } else {
      return false
    }
  }
  while pi < p_len && pattern.code_unit_at(pi) == 42 {
    pi += 1
  }
  pi == p_len
}

///|
fn has_legacy_eh_instrs(instrs : Array[Instr]) -> Bool {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        LegacyTry(_, _, _, _) | Throw(_) | Rethrow(_) => return true
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, lhs, rhs) => {
          stack.push(rhs)
          stack.push(lhs)
        }
        _ => ()
      }
    }
  }
  false
}

///|
fn module_has_legacy_eh(m : WasmModule) -> Bool {
  if !m.tags.is_empty() {
    return true
  }
  for code in m.codes {
    if has_legacy_eh_instrs(code.body) {
      return true
    }
  }
  false
}

///|
/// Phase 29-C: Whole-module conservative fixed-point analysis determining which
/// functions may raise `@rt.WasmException`.
///
/// A function is conservatively marked `may_throw = true` if:
/// - it is an imported function or has an override field,
/// - its body contains `LegacyTry`, `Throw`, `Rethrow`, or `CallIndirect`,
/// - it directly calls a function in a different chunk (dispatched via `rt.fn_sig_*`,
///   which has raising signature) or an overridden/imported function,
/// - or it transitively calls another `may_throw` function in the same chunk.
///
/// Functions with `may_throw == false` are emitted without `raise @rt.WasmException`
/// (eliminating MoonBit JS `Result` boxing on hot internal paths), while a thin
/// `f_<N>_eh` boundary wrapper adapts them for `rt.fn_sig_*` table registration.
fn compute_func_may_throw(
  m : WasmModule,
  eh : Bool,
  funcs : Array[FuncPlan],
  num_imported_funcs : Int32,
) -> Array[Bool] {
  let total_funcs = funcs.length()
  let may_throw : Array[Bool] = Array::make(total_funcs, false)
  if !eh {
    return may_throw
  }
  for i = 0; i < num_imported_funcs; i = i + 1 {
    if i < total_funcs {
      may_throw[i] = true
    }
  }
  let num_defs = m.codes.length()
  let same_chunk_callees : Array[Array[Int32]] = Array::make(num_defs, [])
  for def_i = 0; def_i < num_defs; def_i = def_i + 1 {
    let fidx = num_imported_funcs + def_i
    if fidx < 0 || fidx >= total_funcs {
      continue
    }
    let fp = funcs[fidx]
    if fp.chunk_id < 0 || fp.override_field is Some(_) {
      may_throw[fidx] = true
      continue
    }
    let callees : Array[Int32] = []
    let mut throws = false
    let stack : Array[Array[Instr]] = [m.codes[def_i].body]
    while stack.length() > 0 && !throws {
      let cur = stack.pop().unwrap()
      for instr in cur {
        match instr {
          LegacyTry(_, _, _, _) | Throw(_) | Rethrow(_) | CallIndirect(_, _) => {
            throws = true
            break
          }
          Call(callee) =>
            if callee < 0 || callee >= total_funcs {
              throws = true
              break
            } else {
              let cfp = funcs[callee]
              if cfp.chunk_id != fp.chunk_id || cfp.override_field is Some(_) {
                // Cross-chunk, imported, or overridden calls go through
                // `rt.fn_sig_*`, whose signature carries `raise WasmException`.
                throws = true
                break
              }
              callees.push(callee)
            }
          Block(_, body) | Loop(_, body) => stack.push(body)
          If(_, lhs, rhs) => {
            stack.push(rhs)
            stack.push(lhs)
          }
          _ => ()
        }
      }
    }
    if throws {
      may_throw[fidx] = true
    } else {
      same_chunk_callees[def_i] = callees
    }
  }
  let mut changed = true
  while changed {
    changed = false
    for def_i = 0; def_i < num_defs; def_i = def_i + 1 {
      let fidx = num_imported_funcs + def_i
      if fidx < 0 || fidx >= total_funcs || may_throw[fidx] {
        continue
      }
      for callee in same_chunk_callees[def_i] {
        if may_throw[callee] {
          may_throw[fidx] = true
          changed = true
          break
        }
      }
    }
  }
  may_throw
}
