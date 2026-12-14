///|
/// Phase 1 の Structured SSA 経路（Wasm AST → SSI → MoonBit AST → ソース）。
///
/// 契約: docs/ssa/design.md。Phase 1 ホワイトリストは
/// `nop` / `unreachable` / `return` / `local.get`（パラメータのみ）/
/// `i32.const` / `i32.add` / `i32.mul` の 7 命令。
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
/// Phase 1 で SSI 構築できる命令の wasm mnemonic。
/// `local.get` はパラメータのみ許可する（可変 local は Phase 2）。
fn ssa_phase1_mnemonic(instr : Instr, num_params : Int32) -> String? {
  match instr {
    Nop => Some("nop")
    Unreachable => Some("unreachable")
    Return => Some("return")
    LocalGet(idx) =>
      if idx >= 0 && idx < num_params {
        Some("local.get")
      } else {
        None
      }
    I32Const(_) => Some("i32.const")
    I32Add => Some("i32.add")
    I32Mul => Some("i32.mul")
    _ => None
  }
}

///|
/// Phase 1 の関数適格性を判定し、不適格なら理由キーを返す（設計 §9.2 / §15-5）。
///
/// 命令ホワイトリストだけでは不十分なので、シグネチャ型・結果個数・可変 local・
/// 非パラメータ local.get を関数レベルで検査する。
/// 理由キーは `"type:<name>"` / `"multi-value-result"` / `"mutable-local"` /
/// `"<mnemonic>@<instr_index>"`。
fn ssa_eligibility_reason(ft : FuncType, body : Array[Instr]) -> String? {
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
  let mutable_locals : Map[Int32, Bool] = Map([])
  collect_modified_locals(body, mutable_locals)
  if mutable_locals.length() > 0 {
    return Some("mutable-local")
  }
  let num_params = ft.params.length()
  for i, instr in body {
    match ssa_phase1_mnemonic(instr, num_params) {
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
/// 関数本体を Builder で構築し、Verifier を通す。
fn build_ssa_phase1(
  ft : FuncType,
  body : Array[Instr],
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
    let b = @ssa.Builder::new(params, results, [])
    for instr in body {
      if b.is_terminated() {
        break
      }
      match instr {
        Nop => stats.record_op("nop")
        Unreachable => {
          b.unreachable_()
          stats.record_op("unreachable")
        }
        Return => {
          b.return_()
          stats.record_op("return")
        }
        LocalGet(idx) => {
          b.local_get(idx.to_int())
          stats.record_op("local.get")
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
  let body = m.codes[def_idx]
  let doc : Array[String] = []
  match m.func_names.get(fidx) {
    Some(name) => doc.push("// wasm func #\{fidx}: \{name}")
    None => ()
  }
  let f = build_ssa_phase1(ft, body.body, stats)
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
      let body = m.codes[def_idx]
      match ssa_eligibility_reason(ft, body.body) {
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
