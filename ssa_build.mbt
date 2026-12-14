///|
/// Phase 1/2a の Structured SSA 経路（Wasm AST → SSI → MoonBit AST → ソース）。
///
/// 契約: docs/ssa/design.md。Phase 2a ホワイトリストは Phase 1 の 7 命令に
/// `local.get`（全 local）/ `local.set` / `local.tee` / `select` / `drop` /
/// `i32.div_s` / `i32.div_u` / `i64.div_s` / `i64.div_u` を加えたもの。
/// 可変 local は Phase 2a から SSA 対象（状態写像は internal/ssa の Builder が持つ）。
///
/// 混在モード（ssa-off / ssa-on）では、明示的に未対応の命令を含む関数だけを
/// Legacy 経路へ回し、理由と件数を統計へ記録する。内部エラー・Verifier 失敗・
/// lower 失敗はフォールバックせず TranspileError として表面化する。

///|
priv struct SsaBuildStats {
  mut functions : Int32
  mut fallback_functions : Int32
  fallback_reasons : Map[String, Int32]
  op_counts : Map[String, Int32]
  dump : StringBuilder
}

///|
fn SsaBuildStats::new() -> SsaBuildStats {
  {
    functions: 0,
    fallback_functions: 0,
    fallback_reasons: Map([]),
    op_counts: Map([]),
    dump: StringBuilder(),
  }
}

///|
fn SsaBuildStats::record_op(self : SsaBuildStats, name : String) -> Unit {
  match self.op_counts.get(name) {
    Some(n) => self.op_counts[name] = n + 1
    None => self.op_counts[name] = 1
  }
}

///|
fn SsaBuildStats::record_fallback(self : SsaBuildStats, key : String) -> Unit {
  self.fallback_functions += 1
  match self.fallback_reasons.get(key) {
    Some(n) => self.fallback_reasons[key] = n + 1
    None => self.fallback_reasons[key] = 1
  }
}

///|
fn ssa_map_to_sorted_array(m : Map[String, Int32]) -> Array[(String, Int32)] {
  let arr : Array[(String, Int32)] = []
  m.each(fn(k, v) { arr.push((k, v)) })
  arr.sort_by(fn(a, b) { a.0.compare(b.0) })
  arr
}

///|
fn SsaBuildStats::fallback_reason_list(
  self : SsaBuildStats,
) -> Array[(String, Int32)] {
  ssa_map_to_sorted_array(self.fallback_reasons)
}

///|
fn SsaBuildStats::op_count_list(self : SsaBuildStats) -> Array[(String, Int32)] {
  ssa_map_to_sorted_array(self.op_counts)
}

///|
fn ssa_type(vt : ValType) -> @ssa.SType {
  match vt {
    I32 => @ssa.SType::I32
    I64 => @ssa.SType::I64
    F32 => @ssa.SType::F32
    F64 => @ssa.SType::F64
    V128 => @ssa.SType::V128
    FuncRef => @ssa.SType::FuncRef
    ExternRef => @ssa.SType::ExternRef
  }
}

///|
/// Phase 2a で SSI 構築できる命令の wasm mnemonic。
/// `local.get` / `local.set` / `local.tee` は全 local（可変・不変）を許すが、
/// 範囲外の local 添字は不正 Wasm なので事前判定で不適格にする。
/// `select` は typed select（`Select(Some(types))`）も同じ演算として扱う
/// （型は Builder がオペランドから解決して検査する）。
fn ssa_phase2a_mnemonic(instr : Instr, num_locals : Int32) -> String? {
  let local_ok = fn(idx : Int32) { idx >= 0 && idx < num_locals }
  match instr {
    Nop => Some("nop")
    Unreachable => Some("unreachable")
    Return => Some("return")
    LocalGet(idx) => if local_ok(idx) { Some("local.get") } else { None }
    LocalSet(idx) => if local_ok(idx) { Some("local.set") } else { None }
    LocalTee(idx) => if local_ok(idx) { Some("local.tee") } else { None }
    Select(_) => Some("select")
    Drop => Some("drop")
    I32Const(_) => Some("i32.const")
    I32Add => Some("i32.add")
    I32Mul => Some("i32.mul")
    I32DivS => Some("i32.div_s")
    I32DivU => Some("i32.div_u")
    I64DivS => Some("i64.div_s")
    I64DivU => Some("i64.div_u")
    _ => None
  }
}

///|
/// Phase 2a の関数適格性を判定し、不適格なら理由キーを返す（設計 §9.2）。
///
/// 検査順は (a) シグネチャ型、(b) 結果個数、(c) local 宣言型、(d) 命令ホワイトリスト。
/// Phase 1 の `mutable-local` 拒否は撤廃した（可変 local は SSA 対象）。
/// local 宣言型の検査は Phase 2a の lower が i32/i64 のみを扱うための追加であり、
/// 未使用の f32/f64/v128 local も安全側で Legacy へ回す（理由は `type:<name>`）。
/// 理由キーは `"type:<name>"` / `"multi-value-result"` / `"<mnemonic>@<instr_index>"`。
fn ssa_eligibility_reason(ft : FuncType, fb : FuncBody) -> String? {
  for p in ft.params {
    match p {
      I32 | I64 => ()
      _ => return Some("type:" + ssa_type_name(p))
    }
  }
  for r in ft.results {
    match r {
      I32 | I64 => ()
      _ => return Some("type:" + ssa_type_name(r))
    }
  }
  if ft.results.length() > 1 {
    return Some("multi-value-result")
  }
  for l in fb.locals {
    match l {
      I32 | I64 => ()
      _ => return Some("type:" + ssa_type_name(l))
    }
  }
  let num_locals = ft.params.length() + fb.locals.length()
  for i, instr in fb.body {
    match ssa_phase2a_mnemonic(instr, num_locals) {
      Some(_) => ()
      None => return Some(instr_mnemonic(instr) + "@" + i.to_string())
    }
    // 無条件終端より後の到達不能コードは走査しない（実行不能コードを理由に
    // フォールバックしない。設計 §5.5 / §15-4）。
    if instr is Unreachable || instr is Return {
      break
    }
  }
  None
}

///|
fn ssa_type_name(t : ValType) -> String {
  match t {
    I32 => "i32"
    I64 => "i64"
    F32 => "f32"
    F64 => "f64"
    V128 => "v128"
    FuncRef => "funcref"
    ExternRef => "externref"
  }
}

///|
/// 本体で書き込みのある local 添字を昇順・一意で返す。
/// 判定は Legacy と同じ `collect_modified_locals`（到達不能コードも含む）。
/// 状態写像の対象（可変 local）を Legacy と一致させ、生成コードの local 宣言順を
/// 決定論にする（設計 §4.4）。
fn ssa_mutable_locals(body : Array[Instr]) -> Array[Int32] {
  let modified : Map[Int32, Bool] = Map([])
  collect_modified_locals(body, modified)
  let out : Array[Int32] = []
  modified.each(fn(idx, _) { out.push(idx) })
  out.sort_by(fn(a, b) { a.compare(b) })
  out
}

///|
/// 関数本体を Builder で構築し、Verifier を通す。
fn build_ssa_func(
  ft : FuncType,
  fb : FuncBody,
  stats : SsaBuildStats,
) -> @ssa.Func raise TranspileError {
  let f = try {
    let params : Array[@ssa.SType] = []
    for p in ft.params {
      params.push(ssa_type(p))
    }
    let results : Array[@ssa.SType] = []
    for r in ft.results {
      results.push(ssa_type(r))
    }
    let locals : Array[@ssa.SType] = []
    for l in fb.locals {
      locals.push(ssa_type(l))
    }
    let mutable_locals = ssa_mutable_locals(fb.body)
    let b = @ssa.Builder::new_with_mutable_locals(
      params, results, locals, mutable_locals,
    )
    for instr in fb.body {
      if b.is_terminated() {
        break
      }
      match instr {
        Nop => {
          stats.record_op("nop")
          b.nop()
        }
        Unreachable => {
          b.unreachable_()
          stats.record_op("unreachable")
        }
        Return => {
          b.return_()
          stats.record_op("return")
        }
        LocalGet(idx) => {
          b.local_get(idx)
          stats.record_op("local.get")
        }
        LocalSet(idx) => {
          b.local_set(idx)
          stats.record_op("local.set")
        }
        LocalTee(idx) => {
          b.local_tee(idx)
          stats.record_op("local.tee")
        }
        Select(_) => {
          // typed select の注釈は Builder がオペランド型から再検査する。
          b.select()
          stats.record_op("select")
        }
        Drop => {
          b.drop()
          stats.record_op("drop")
        }
        I32Const(v) => {
          b.const_i32(v.to_int())
          stats.record_op("i32.const")
        }
        I32Add => {
          b.bin(@ssa.I32Add)
          stats.record_op("i32.add")
        }
        I32Mul => {
          b.bin(@ssa.I32Mul)
          stats.record_op("i32.mul")
        }
        I32DivS => {
          b.bin_div(@ssa.I32DivS)
          stats.record_op("i32.div_s")
        }
        I32DivU => {
          b.bin_div(@ssa.I32DivU)
          stats.record_op("i32.div_u")
        }
        I64DivS => {
          b.bin_div(@ssa.I64DivS)
          stats.record_op("i64.div_s")
        }
        I64DivU => {
          b.bin_div(@ssa.I64DivU)
          stats.record_op("i64.div_u")
        }
        _ =>
          abort("internal error: unsupported instruction reached SSA builder")
      }
    }
    if !b.is_terminated() {
      // 関数本体の通常出口（Wasm の暗黙 end）は Yield（design §4.1/§7.4）。
      b.fallthrough()
    }
    b.finish()
  } catch {
    e => raise TranspileError("SSA build failed: \{e}")
  }
  let errors = @ssa.verify(f)
  if errors.length() > 0 {
    raise TranspileError("internal error: SSA verifier failed: \{errors[0]}")
  }
  f
}

///|
fn emit_ssa_function(
  m : WasmModule,
  plan : ModulePlan,
  def_idx : Int32,
  stats : SsaBuildStats,
) -> String raise TranspileError {
  let fidx = plan.num_imported_funcs + def_idx
  let fp = plan.funcs[fidx]
  let ft = plan.canonical_sigs[fp.sig_id]
  let fb = m.codes[def_idx]
  let doc : Array[String] = []
  match m.func_names.get(fidx) {
    Some(name) => doc.push("// wasm func #\{fidx}: \{name}")
    None => ()
  }
  let f = build_ssa_func(ft, fb, stats)
  stats.functions += 1
  stats.dump.write_string("// func #\{fidx} \{fp.mbt_name}\n")
  stats.dump.write_string(@ssa.dump(f))
  stats.dump.write_string("\n")
  let mf = @moon_backend.lower_func(fp.mbt_name, doc, f) catch {
    e =>
      raise TranspileError(
        "internal error: SSA lower failed in func #\{fidx}: \{e}",
      )
  }
  @moon_ast.print_func(mf)
}

///|
/// 関数単位の経路選択。Legacy は従来どおり。
fn emit_function(
  m : WasmModule,
  plan : ModulePlan,
  def_idx : Int32,
  opt_stats : OptStats,
  ssa : SsaOptions,
  stats : SsaBuildStats,
) -> String raise TranspileError {
  match ssa.mode {
    Legacy => emit_defined_function(m, plan, def_idx, opt_stats)
    SsaOff | SsaOn => {
      let fidx = plan.num_imported_funcs + def_idx
      let ft = plan.canonical_sigs[plan.funcs[fidx].sig_id]
      let fb = m.codes[def_idx]
      match ssa_eligibility_reason(ft, fb) {
        Some(reason) =>
          if ssa.strict {
            raise TranspileError(
              "strict SSA: function #\{fidx} is not eligible: \{reason}",
            )
          } else {
            stats.record_fallback(reason)
            emit_defined_function(m, plan, def_idx, opt_stats)
          }
        None => emit_ssa_function(m, plan, def_idx, stats)
      }
    }
  }
}
