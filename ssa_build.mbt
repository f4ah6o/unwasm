///|
/// Phase 1/2a/3/4/6 の Structured SSA 経路（Wasm AST → SSI → MoonBit AST → ソース）。
///
/// 契約: docs/ssa/design.md。Phase 4 ホワイトリストは Phase 3 の構造化制御
/// （`block` / `loop` / `if` / `else` / `end` / `br` / `br_if` / `br_table`）に
/// i32/i64 の全算術・論理・比較・計数・シフト・回転・拡張・ラップ・除算・剰余と
/// `i64.const` を加えたもの。`else`/`end` は Wasm AST ではブロック本体の
/// 区切りとして現れ、SSI では `else_`/`end_*` に対応する。
/// 可変 local は Phase 2a から SSA 対象（状態写像は internal/ssa の Builder が持つ）。
///
/// Phase 6 はスカラー float の全 64 命令（f32/f64 の定数 2・比較 12・単項 14・
/// 二項 14・変換 22）をホワイトリストへ加える。定数はビット保持
/// （`const_f32_bits` / `const_f64_bits`）で IR に入れ、NaN payload と -0.0 を
/// 失わない。float の引数・戻り値・宣言 local も SSA 対象になる（従来の
/// `type:f32` / `type:f64` ゲートは撤廃）。float のメモリ load/store は
/// Phase 7、SIMD の float lane は S5 のため対象外。
///
/// Phase 7-memory-1 は **memory 0 の基本 load/store 23 命令**
/// （load 14 + store 9）をホワイトリストへ加える。IR は
/// `Load(LoadKind, MemArg, addr, out)` / `Store(StoreKind, MemArg, addr, val)`
/// で、lower は Legacy と同じ checked wrapper（`rt.mem.load_*` / `store_*`）を
/// `@rt.mem_addr(addr, offset)` 経由で呼ぶ（`*_unchecked` は Phase 9/10 まで
/// 使わない）。memory 0 固定で、multi-memory / memory64 / memory 無しの
/// モジュールは SSA 不適格（理由キー `multi-memory` / `memory64` /
/// `memory-absent`）。`memory.size/grow`・bulk memory・table/call/global は
/// Phase 7 後続のため従来ゲートのまま Legacy へ回す（global は Phase 7-global
/// で対応）。
///
/// SIMD S3a は `v128.load` / `v128.store`（16B 幅）を同じ memory 0 ゲートで
/// ホワイトリストへ加える。IR は `@ssa.LoadKind::V128Load` /
/// `@ssa.StoreKind::V128Store`（結果/値型 V128、幅 16）で、Verifier は
/// Phase 7 と同じ addr i32・効果順序検査を行う。lower は
/// `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)))`
/// の形で、境界検査だけを rt の `Memory::check_v128`（16B 幅込み）に担わせる
/// （`@simd` 側のロードは境界検査を持たないため、addr→値の評価順と trap は
/// Phase 7 と同じ）。Legacy 経路では v128 を生成できないため、S1/S2 と同じ
/// 明示 TranspileError にする。
///
/// SIMD S3b は残り 20 命令（拡張 load 6・splat 4・zero 2・lane load 4・
/// lane store 4）を同じ memory 0 ゲートでホワイトリストへ加える。拡張 load は
/// すべて 8B 読みで、`LoadKind` の 12 種（`V128Load8x8S` 〜 `V128Load64Zero`）に
/// 写す。lane は `@ssa.OpKind::LoadLane` / `StoreLane`（`LoadLaneKind` /
/// `StoreLaneKind`、lane 即値付き）で、読み書き幅は 1/2/4/8B。lower は
/// `@simd.v128_load*(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), width))`
/// と lane 系（`check_bytes(..., width), vec, lane`）で、境界検査だけを rt の
/// `Memory::check_bytes`（可変幅）に担わせる。20 命令すべて Legacy では明示
/// TranspileError にし、SSA で不適格な SIMD 関数もフォールバックしない。
///
/// SIMD S4a は v128 論理・bitselect・shuffle/swizzle の 7 命令
/// （`v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect` /
/// `i8x16.shuffle` / `i8x16.swizzle`）をホワイトリストへ加える。`not` は
/// `UnOp::V128Not`、`and` / `andnot` / `or` / `swizzle` は `BinOp` の
/// `V128And` / `V128AndNot` / `V128Or` / `I8x16Swizzle`、3 入力の
/// `bitselect` は `OpKind::V128Bitselect(a, b, mask, out)`、shuffle は
/// 16 lane 即値（0..31、decode/Builder/Verifier で検査）付きの
/// `OpKind::I8x16Shuffle(lanes, a, b, out)` に写す。すべて pure
/// （may_trap=false、読み書きなし）で DCE 可能。Legacy では従来どおり
/// 明示 TranspileError にし、SSA で不適格な SIMD 関数もフォールバックしない。
///
/// SIMD S4b は i8x16 整数演算 17 命令（`i8x16.abs` / `neg` / `popcnt`、
/// `shl` / `shr_s` / `shr_u`、`add` / `add_sat_s` / `add_sat_u` / `sub` /
/// `sub_sat_s` / `sub_sat_u` / `min_s` / `min_u` / `max_s` / `max_u` /
/// `avgr_u`）をホワイトリストへ加える。単項 3 は `UnOp::I8x16Abs/Neg/Popcnt`、
/// 二項 11 は `BinOp::I8x16Add/.../I8x16AvgrU`、shift 3 は
/// `OpKind::V128Shift(kind, shift, vec, out)`（スタック順 [vec, i32]、
/// `ShiftKind::Shl/ShrS/ShrU`）に写す。すべて pure。shift の `count & 7` は
/// lower と MoonBit simd ライブラリ（`i8x16_shl` 等の実装内 `shift & 7`）が
/// 担い、root は i32 値をそのまま渡す。Legacy では従来どおり明示
/// TranspileError にし、SSA で不適格な SIMD 関数もフォールバックしない。
///
/// SIMD S4c は整数比較 36 命令（i8x16/i16x8/i32x4 の `eq` / `ne` / `lt_s` /
/// `lt_u` / `gt_s` / `gt_u` / `le_s` / `le_u` / `ge_s` / `ge_u` と、i64x2 の
/// 符号付き `eq` / `ne` / `lt_s` / `gt_s` / `le_s` / `ge_s`）をホワイトリストへ
/// 加える。AST は `Instr::V128Cmp(kind)`（36 variant）、IR は
/// `OpKind::V128Cmp(kind, a, b, out)`（a/b/out は V128、`Builder::v128_cmp`）に
/// 写す。結果は V128 のマスク（各 lane が真なら全ビット 1、偽なら 0）で、
/// スカラー比較の i32 0/1 とは異なる。すべて pure（may_trap=false、DCE 可能）。
/// Legacy では従来どおり明示 TranspileError にし、SSA で不適格な SIMD 関数も
/// フォールバックしない。
///
/// SIMD S4d は i16x8 整数演算 18 命令（`abs` / `neg` / `q15mulr_sat_s`、
/// `shl` / `shr_s` / `shr_u`、`add` / `add_sat_s` / `add_sat_u` / `sub` /
/// `sub_sat_s` / `sub_sat_u` / `mul` / `min_s` / `min_u` / `max_s` / `max_u` /
/// `avgr_u`）をホワイトリストへ加える。単項 2 は `UnOp::I16x8Abs/Neg`、
/// 二項 13 は `BinOp::I16x8Q15MulrSatS` 〜 `I16x8AvgrU`、shift 3 は
/// `OpKind::V128Shift(ShiftShape::I16x8, kind, shift, vec, out)`（スタック順
/// [vec, i32]、`ShiftKind::Shl/ShrS/ShrU`、Builder は `v128_shift_w(I16x8,
/// kind)`）に写す。すべて pure。shift の `count & 15` は lower と MoonBit
/// simd ライブラリ（`i16x8_shl` 等の実装内 `shift & 15`）が担い、root は
/// i32 値をそのまま渡す。Legacy では従来どおり明示 TranspileError にし、
/// SSA で不適格な SIMD 関数もフォールバックしない。
///
/// SIMD S4e は i32x4 整数演算 12 命令（`abs` / `neg`、`shl` / `shr_s` /
/// `shr_u`、`add` / `sub` / `mul`、`min_s` / `min_u` / `max_s` / `max_u`）と
/// i64x2 整数演算 8 命令（`abs` / `neg`、`shl` / `shr_s` / `shr_u`、`add` /
/// `sub` / `mul`）をホワイトリストへ加える。単項 2 は `UnOp::I32x4Abs/Neg` /
/// `I64x2Abs/Neg`、二項は `BinOp::I32x4Add/Sub/Mul/MinS/MinU/MaxS/MaxU` /
/// `I64x2Add/Sub/Mul`、shift 3 は `OpKind::V128Shift(ShiftShape::I32x4|I64x2,
/// kind, shift, vec, out)`（スタック順 [vec, i32]、`ShiftKind::Shl/ShrS/ShrU`、
/// Builder は `v128_shift_w(I32x4|I64x2, kind)`）に写す。すべて pure。
/// shift の `count & 31` / `count & 63` は lower と MoonBit simd ライブラリ
/// （`i32x4_shl` 等の実装内マスク）が担い、root は i32 値をそのまま渡す。
/// Legacy では従来どおり明示 TranspileError にし、SSA で不適格な SIMD 関数も
/// フォールバックしない。
///
/// SIMD S4f は残り 33 命令（narrow 4・extend 12・extmul 12・extadd_pairwise 4・
/// `i32x4.dot_i16x8_s` 1）をホワイトリストへ加える。AST は
/// `Instr::V128Narrow(V128NarrowKind)` / `V128Extend(V128ExtendKind)` /
/// `V128ExtMul(V128ExtMulKind)` / `V128ExtAddPairwise(V128ExtAddKind)` /
/// `V128DotI16x8S`、IR は `OpKind::V128Narrow(kind, a, b, out)`（2 入力） /
/// `V128Extend(kind, v, out)`（1 入力） / `V128ExtMul(kind, a, b, out)`（2 入力） /
/// `V128ExtAddPairwise(kind, v, out)`（1 入力） / `V128Dot(a, b, out)`（2 入力）
/// に写す（Builder は `v128_narrow` / `v128_extend` / `v128_extmul` /
/// `v128_extadd_pairwise` / `v128_dot`、いずれも wasm のスタック順で pop し
/// 結果 V128 を push）。narrow の飽和・extend の下位/上位半分と符号/ゼロ拡張・
/// extmul の拡張乗算・extadd_pairwise の隣接ペア和・dot のペア積和（wrap）は
/// lower が呼ぶ core simd library の実 API が担う。すべて pure（may_trap=false、
/// DCE 可能）。Legacy では従来どおり明示 TranspileError にし、SSA で不適格な
/// SIMD 関数もフォールバックしない。
///
/// SIMD S5a は f32x4 / f64x2 の浮動小数点 36 命令（splat 2・lane 4・丸め 8・
/// 演算 22）をホワイトリストへ加える。AST は `Instr::V128SplatF(shape)` /
/// `V128ExtractLaneF(shape, lane)` / `V128ReplaceLaneF(shape, lane)` /
/// `V128FloatUn(shape, op)` / `V128FloatBin(shape, op)`（shape は F32x4/F64x2、
/// lane は f32x4 0..3 / f64x2 0..1）、IR は `OpKind::F32x4Splat` /
/// `F64x2Splat` / `F32x4ExtractLane` / `F64x2ExtractLane` /
/// `F32x4ReplaceLane` / `F64x2ReplaceLane` / `F32x4Un` / `F64x2Un` /
/// `F32x4Bin` / `F64x2Bin` に写す（Builder は `v128_f32x4_*` /
/// `v128_f64x2_*`。splat は scalar を pop して V128、extract は V128 を pop して
/// scalar、replace は [V128, scalar] を pop して V128、un は [v] を pop、bin は
/// [a, b] を pop していずれも pure）。NaN の伝播・丸め・±0 の規則は lower が
/// 呼ぶ core simd library の実 API が担い、NaN と丸めのため R01-R05 の簡約対象
/// にはしない。Legacy では従来どおり明示 TranspileError にし、SSA で不適格な
/// SIMD 関数もフォールバックしない。
///
/// SIMD S5b は最後の 22 命令（比較 12・変換 10）をホワイトリストへ加え、
/// 標準固定幅 SIMD 236 命令を 236/236 にする。AST は
/// `Instr::V128FloatCmp(V128FloatShape, FloatCmpOp)`（shape は F32x4/F64x2、
/// op は Eq/Ne/Lt/Gt/Le/Ge）と `Instr::V128Convert(V128ConvertKind)`、IR は
/// `OpKind::F32x4Cmp` / `OpKind::F64x2Cmp`（a, b -> out、結果は V128 の lane
/// マスク）と `OpKind::V128Convert(kind, v, out)` に写す（Builder は
/// `v128_f32x4_cmp` / `v128_f64x2_cmp` / `v128_convert`。比較は [a, b] を pop、
/// 変換は [v] を pop していずれも V128 を push）。NaN の全比較 false（ne のみ
/// 真）・±0 の等値・demote/promote の丸めと NaN・convert の ties-to-even・
/// trunc_sat の飽和とゼロ拡張は lower が呼ぶ core simd library の実 API が担い、
/// NaN と丸めのため R01-R05 の簡約対象にはしない（すべて pure で DCE 可能）。
/// Legacy では従来どおり明示 TranspileError にし、SSA で不適格な SIMD 関数も
/// フォールバックしない。
///
/// SIMD S1 は最小縦断の 3 命令（`v128.const` / `v128.xor` /
/// `i32x4.extract_lane`）をホワイトリストへ追加した。SIMD S2 は v128 の
/// 引数・戻り値・宣言 local と整数 lane 命令を加える。v128 を型に使う関数も
/// 不適格時は Legacy へフォールバックせず TranspileError にし、Legacy 経路では
/// モジュール入口で明示エラーにする（Legacy emitter は v128 を Int に写像する
/// ため、黙った誤生成を防ぐ。S2 で仕様変更）。
///
/// Phase 7-global は定義 global の `global.get` / `global.set`（不変・可変、
/// i32/i64/f32/f64/v128）を SSA 適格にし、v128 global の初期化
/// （`v128.const`）と `@simd` import を生成物へ含める。IR は
/// `OpKind::GlobalGet(gidx, ty, out)` / `GlobalSet(gidx, ty, val)` で、root は
/// `b.global_get(gidx, ty)` / `b.global_set(gidx, ty)` へ型付きで写す。
/// Phase 7-ref/table で imported global・参照型 global も SSA 適格になった。
/// immutable への `global.set`（不正 Wasm）は `global-immutable-set:<gidx>` と
/// して strict/非 strict を問わず明示エラーにする。v128 global を get/set する
/// 関数は Legacy モードではモジュール入口で `--ssa=on` を要求する。
///
/// Phase 7-call は同一モジュール内の定義関数への直接 `call $f` を SSA 適格に
/// する。呼び出し先は `ModulePlan.funcs[callee]` の `sig_id` / `slot_in_sig` を
/// 用い、IR は `OpKind::Call(func_idx, sig_id, slot, param_types, result_types,
/// args, results)`、root は `b.call(fidx, sig_id, slot, params, results)` へ写す。
/// Phase 7-ref/table で参照型の引数・戻り値と imported 関数呼び出しも SSA 適格、
/// Phase 7-multi で多値結果も SSA 適格になった。範囲外 index は
/// `call@<instr_index>`。
/// 直接 call された関数のシグネチャが v128 を使う場合、非 strict の Legacy
/// フォールバックは従来どおり禁止する（Legacy の Int slot 写像で v128 を運ばない）。
///
/// Phase 7-indirect は funcref table 経由の `call_indirect (type $t)` を SSA
/// 適格にする。table は定義済み funcref table（imported table は不適格理由
/// `call_indirect-table-import`）、`typeidx` は `m.types` の範囲で、
/// `ModulePlan.type_to_sig` が指す canonical signature が存在すれば適格。
/// 範囲外の table/type や canonical sig 欠落は `call_indirect@<instr_index>`。
/// 参照型シグネチャ・imported table は Phase 7-ref/table で、多値結果は
/// Phase 7-multi で適格になった。root は canonical sig の
/// `sig_id` と型列を `b.call_indirect(tableidx, typeidx, sig_id, params, results)`
/// へ渡す。v128 シグネチャの間接呼び出しは SSA で生成し、呼び出し側が別理由で
/// 不適格になった場合の非 strict フォールバックは明示エラーにする（Legacy の
/// Int slot 写像で v128 を運ばない）。
///
/// 混在モード（ssa-off / ssa-on）では、明示的に未対応の命令を含む関数だけを
/// Legacy 経路へ回し、理由と件数を統計へ記録する。内部エラー・Verifier 失敗・
/// lower 失敗はフォールバックせず TranspileError として表面化する。
///
/// 適格性の走査は到達不能コードをスキップする（設計 §5.5）。構造化制御では
/// 「領域の正常出口（Yield/self Br）が存在するか」で親の後続への到達性を伝播する
/// （Block は self Br も正常出口、Loop は Yield のみ、If は両枝のいずれか）。

///|
/// MoonBit native runtime `moonbit_unsafe_val_array_blit` は `len * elem_size` を
/// 符号付き int32 で計算する。`StringBuilder` は UTF-16 (`elem_size = 2`) 配列のため、
/// `len >= 2^30` (1,073,741,824) で `len * 2` がオーバーフローし SIGSEGV する。
/// 余裕を持って 2^29 (536,870,912 UTF-16 code units = 1 GiB) を上限とする。
const MAX_IN_MEMORY_SSA_DUMP_UTF16 : Int64 = 536870912L

///|
priv struct SsaBuildStats {
  mut functions : Int32
  // Phase 12 (P10-5): SSA lower が直接 call / fn_sig 経由 call を出した件数。
  mut direct_intra_chunk_calls : Int32
  mut indirect_cross_chunk_calls : Int32
  // Step 4: 静的 indirect call promotion の件数。
  // `icall_promoted_sites`: promotion で分岐チェーンに書き換えた CallIndirect サイト数。
  // `icall_inlined_after_promotion`: 昇格サイトの候補 callee のうち inliner が
  // 実際に展開した直接 call サイト数（同一 caller 内に元から存在した同じ callee への
  // 直接 call も含み得る上界。enable_inline=false では 0）。
  mut icall_promoted_sites : Int32
  mut icall_inlined_after_promotion : Int32
  op_counts : Map[String, Int32]
  simplify_applied : Map[String, Int32]
  simplify_rejected : Map[String, Int32]
  emit_dump : Bool
  dump_sink : ((String) -> Unit raise TranspileError)?
  dump_limit : Int64
  mut dump_len : Int64
  dump : StringBuilder
}

///|
fn SsaBuildStats::new(
  emit_dump~ : Bool = true,
  dump_sink~ : ((String) -> Unit raise TranspileError)? = None,
  dump_limit~ : Int64 = MAX_IN_MEMORY_SSA_DUMP_UTF16,
) -> SsaBuildStats {
  {
    functions: 0,
    direct_intra_chunk_calls: 0,
    indirect_cross_chunk_calls: 0,
    icall_promoted_sites: 0,
    icall_inlined_after_promotion: 0,
    op_counts: Map([]),
    simplify_applied: Map([]),
    simplify_rejected: Map([]),
    emit_dump,
    dump_sink,
    dump_limit,
    dump_len: 0L,
    dump: if emit_dump && dump_sink is None {
      StringBuilder()
    } else {
      StringBuilder(capacity=0)
    },
  }
}

///|
fn SsaBuildStats::write_dump_str(
  self : SsaBuildStats,
  s : String,
) -> Unit raise TranspileError {
  if !self.emit_dump {
    return
  }
  let add = s.length().to_int64()
  match self.dump_sink {
    Some(sink) => {
      sink(s)
      self.dump_len += add
    }
    None => {
      if self.dump_len + add > self.dump_limit {
        raise TranspileError(
          "SSA dump exceeds safe in-memory StringBuilder limit (\{self.dump_limit} UTF-16 units); use streaming --dump-ssa output",
        )
      }
      self.dump.write_string(s)
      self.dump_len += add
    }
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
fn ssa_map_to_sorted_array(m : Map[String, Int32]) -> Array[(String, Int32)] {
  let arr : Array[(String, Int32)] = []
  m.each(fn(k, v) { arr.push((k, v)) })
  arr.sort_by(fn(a, b) { a.0.compare(b.0) })
  arr
}

///|
fn SsaBuildStats::op_count_list(self : SsaBuildStats) -> Array[(String, Int32)] {
  ssa_map_to_sorted_array(self.op_counts)
}

///|
fn SsaBuildStats::simplify_applied_list(
  self : SsaBuildStats,
) -> Array[(String, Int32)] {
  ssa_map_to_sorted_array(self.simplify_applied)
}

///|
fn SsaBuildStats::simplify_rejected_list(
  self : SsaBuildStats,
) -> Array[(String, Int32)] {
  ssa_map_to_sorted_array(self.simplify_rejected)
}

///|
/// 簡約パスの規則別統計を加算する。`applied`/`rejected` は 1 関数分の結果を
/// 受け取り、関数横断の合計を `String::compare`（shortlex）昇順で保持する
/// （決定論。Map の反復順に依存しない）。
fn SsaBuildStats::record_simplify(
  self : SsaBuildStats,
  applied : Array[(String, Int32)],
  rejected : Array[(String, Int32)],
) -> Unit {
  for pair in applied {
    let (key, count) = pair
    if count > 0 {
      match self.simplify_applied.get(key) {
        Some(n) => self.simplify_applied[key] = n + count
        None => self.simplify_applied[key] = count
      }
    }
  }
  for pair in rejected {
    let (key, count) = pair
    if count > 0 {
      match self.simplify_rejected.get(key) {
        Some(n) => self.simplify_rejected[key] = n + count
        None => self.simplify_rejected[key] = count
      }
    }
  }
}

///|
/// Phase 12 (P10-6): lower 時の計画適用件数を規則別統計へ加算する
/// （ループ内 store 末尾化は `store-elim` 規則の lower 側適用として数える）。
fn SsaBuildStats::add_simplify_applied(
  self : SsaBuildStats,
  key : String,
  count : Int32,
) -> Unit {
  if count > 0 {
    match self.simplify_applied.get(key) {
      Some(n) => self.simplify_applied[key] = n + count
      None => self.simplify_applied[key] = count
    }
  }
}

///|
/// 簡約パス・解析の規則名（CLI・`SsaOptions.simplify`・統計キーで共通）。
/// Phase 5 の R01-R05 に、Phase 9 の独立パス constprop / cse / dce / range、
/// Phase 10 の load-fwd / store-elim / licm / addr / bce、Phase 11 の式復元
/// expr を加えた固定順。CLI の `all` と表示順の正とする。
fn ssa_simplify_all_rules() -> Array[String] {
  [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ]
}

///|
fn ssa_experimental_rules() -> Array[String] {
  [
    "loop-guard", "loop-unroll2", "loop-unroll4", "loop-unroll-adaptive", "demand-i64",
    "sroa",
  ]
}

///|
fn ssa_simplify_rule_known(rule : String) -> Bool {
  for r in ssa_experimental_rules() {
    if r == rule {
      return true
    }
  }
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
    | "expr"
    | "loop-guard"
    | "loop-unroll2"
    | "loop-unroll4"
    | "loop-unroll-adaptive"
    | "demand-i64" => true
    _ => false
  }
}

///|
/// `SsaOptions.simplify` を検証して正規化した規則列を返す。
///
/// - `mode == Legacy` かつ規則が指定された場合は明示エラー（簡約は SSA 経路専用）。
/// - 未知の規則名・空文字列はエラー（黙って無視しない）。
/// - 重複は先勝ちで除去し、結果は `ssa_simplify_all_rules()` の順に並べる
///   （呼び出し順に依存しない決定論）。
fn ssa_simplify_rules(ssa : SsaOptions) -> Array[String] raise TranspileError {
  for rule in ssa.simplify {
    if !ssa_simplify_rule_known(rule) {
      raise TranspileError(
        "invalid SsaOptions.simplify rule: \"\{rule}\" (expected r01..r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr,loop-guard,loop-unroll2,loop-unroll4,loop-unroll-adaptive,demand-i64,sroa)",
      )
    }
  }
  let enabled : Map[String, Bool] = Map([])
  for rule in ssa.simplify {
    enabled[rule] = true
  }
  if enabled.contains("loop-unroll2") && enabled.contains("loop-unroll4") {
    raise TranspileError(
      "conflicting SsaOptions.simplify rules: loop-unroll2 and loop-unroll4 are mutually exclusive",
    )
  }
  let out : Array[String] = []
  for rule in ssa_simplify_all_rules() {
    match enabled.get(rule) {
      Some(true) => out.push(rule)
      _ => ()
    }
  }
  for rule in ssa_experimental_rules() {
    match enabled.get(rule) {
      Some(true) => out.push(rule)
      _ => ()
    }
  }
  out
}

///|
/// Wasm AST の lane shape を SSI の lane 種別へ写す（S2 で追加された
/// 整数 lane 23 命令の唯一の変換点。replace/splat/bitmask/all_true は
/// 幅だけで意味が決まるが、S/U をそのまま保持する）。
fn ssa_lane_kind(shape : LaneShape) -> @ssa.V128LaneKind {
  match shape {
    I8x16S => @ssa.I8x16S
    I8x16U => @ssa.I8x16U
    I16x8S => @ssa.I16x8S
    I16x8U => @ssa.I16x8U
    I32x4 => @ssa.I32x4
    I64x2 => @ssa.I64x2
  }
}

///|
/// SIMD S4b: i8x16 の単項整数演算（abs/neg/popcnt）を IR の `UnOp` へ写す
/// 唯一の変換点。3 命令とも v128 -> v128 の pure 演算。
fn ssa_i8x16_unop(op : I8x16UnOp) -> @ssa.UnOp {
  match op {
    Abs => @ssa.I8x16Abs
    Neg => @ssa.I8x16Neg
    Popcnt => @ssa.I8x16Popcnt
  }
}

///|
/// SIMD S4b: i8x16 の二項整数演算 11 命令を IR の `BinOp` へ写す唯一の
/// 変換点。すべて (v128, v128) -> v128 の pure 演算（wrap/飽和/min/max/avgr）。
fn ssa_i8x16_binop(op : I8x16BinOp) -> @ssa.BinOp {
  match op {
    Add => @ssa.I8x16Add
    AddSatS => @ssa.I8x16AddSatS
    AddSatU => @ssa.I8x16AddSatU
    Sub => @ssa.I8x16Sub
    SubSatS => @ssa.I8x16SubSatS
    SubSatU => @ssa.I8x16SubSatU
    MinS => @ssa.I8x16MinS
    MinU => @ssa.I8x16MinU
    MaxS => @ssa.I8x16MaxS
    MaxU => @ssa.I8x16MaxU
    AvgrU => @ssa.I8x16AvgrU
  }
}

///|
/// SIMD S4d: i16x8 の単項整数演算（abs/neg）を IR の `UnOp` へ写す唯一の
/// 変換点。2 命令とも v128 -> v128 の pure 演算（abs(-32768) と
/// neg(-32768) は 0x8000 のまま wrap する）。
fn ssa_i16x8_unop(op : I16x8UnOp) -> @ssa.UnOp {
  match op {
    Abs => @ssa.I16x8Abs
    Neg => @ssa.I16x8Neg
  }
}

///|
/// SIMD S4d: i16x8 の二項整数演算 13 命令を IR の `BinOp` へ写す唯一の
/// 変換点。すべて (v128, v128) -> v128 の pure 演算（q15 丸め飽和・
/// wrap/飽和の add/sub・mul・min/max・avgr）。
fn ssa_i16x8_binop(op : I16x8BinOp) -> @ssa.BinOp {
  match op {
    Q15MulrSatS => @ssa.I16x8Q15MulrSatS
    Add => @ssa.I16x8Add
    AddSatS => @ssa.I16x8AddSatS
    AddSatU => @ssa.I16x8AddSatU
    Sub => @ssa.I16x8Sub
    SubSatS => @ssa.I16x8SubSatS
    SubSatU => @ssa.I16x8SubSatU
    Mul => @ssa.I16x8Mul
    MinS => @ssa.I16x8MinS
    MinU => @ssa.I16x8MinU
    MaxS => @ssa.I16x8MaxS
    MaxU => @ssa.I16x8MaxU
    AvgrU => @ssa.I16x8AvgrU
  }
}

///|
/// SIMD S4e: i32x4 の単項整数演算（abs/neg）を IR の `UnOp` へ写す唯一の
/// 変換点。2 命令とも v128 -> v128 の pure 演算（abs(-2147483648) と
/// neg(-2147483648) は 0x80000000 のまま wrap する）。
fn ssa_i32x4_unop(op : I32x4UnOp) -> @ssa.UnOp {
  match op {
    Abs => @ssa.I32x4Abs
    Neg => @ssa.I32x4Neg
  }
}

///|
/// SIMD S4e: i32x4 の二項整数演算 7 命令（add/sub/mul と
/// min_s/min_u/max_s/max_u）を IR の `BinOp` へ写す唯一の変換点。すべて
/// (v128, v128) -> v128 の pure 演算（add/sub/mul は 32-bit wrap、
/// min/max は signed/unsigned で比較する）。
fn ssa_i32x4_binop(op : I32x4BinOp) -> @ssa.BinOp {
  match op {
    Add => @ssa.I32x4Add
    Sub => @ssa.I32x4Sub
    Mul => @ssa.I32x4Mul
    MinS => @ssa.I32x4MinS
    MinU => @ssa.I32x4MinU
    MaxS => @ssa.I32x4MaxS
    MaxU => @ssa.I32x4MaxU
  }
}

///|
/// SIMD S4e: i64x2 の単項整数演算（abs/neg）を IR の `UnOp` へ写す唯一の
/// 変換点。2 命令とも v128 -> v128 の pure 演算（abs/neg(INT64_MIN) は
/// 0x8000000000000000 のまま wrap する）。
fn ssa_i64x2_unop(op : I64x2UnOp) -> @ssa.UnOp {
  match op {
    Abs => @ssa.I64x2Abs
    Neg => @ssa.I64x2Neg
  }
}

///|
/// SIMD S4e: i64x2 の二項整数演算 3 命令（add/sub/mul）を IR の `BinOp` へ
/// 写す唯一の変換点。すべて (v128, v128) -> v128 の 64-bit wrap pure 演算。
fn ssa_i64x2_binop(op : I64x2BinOp) -> @ssa.BinOp {
  match op {
    Add => @ssa.I64x2Add
    Sub => @ssa.I64x2Sub
    Mul => @ssa.I64x2Mul
  }
}

///|
/// SIMD S4f: narrow 4 命令の種別（AST `V128NarrowKind`）を IR の
/// `V128NarrowKind` へ写す唯一の変換点（1:1 の 4 variant）。2 入力
/// (v128, v128) -> v128 の pure 飽和変換で、引数順（a が下位、b が上位）は
/// そのまま op へ渡す。
fn ssa_v128_narrow_kind(kind : V128NarrowKind) -> @ssa.V128NarrowKind {
  match kind {
    I8x16I16x8S => @ssa.I8x16I16x8S
    I8x16I16x8U => @ssa.I8x16I16x8U
    I16x8I32x4S => @ssa.I16x8I32x4S
    I16x8I32x4U => @ssa.I16x8I32x4U
  }
}

///|
/// SIMD S4f: extend 12 命令の種別（AST `V128ExtendKind`）を IR の
/// `V128ExtendKind` へ写す唯一の変換点（1:1 の 12 variant）。1 入力
/// v128 -> v128 の pure 拡張で、下位/上位半分と符号/ゼロ拡張は kind が表す。
fn ssa_v128_extend_kind(kind : V128ExtendKind) -> @ssa.V128ExtendKind {
  match kind {
    I16x8LowI8x16S => @ssa.I16x8LowI8x16S
    I16x8HighI8x16S => @ssa.I16x8HighI8x16S
    I16x8LowI8x16U => @ssa.I16x8LowI8x16U
    I16x8HighI8x16U => @ssa.I16x8HighI8x16U
    I32x4LowI16x8S => @ssa.I32x4LowI16x8S
    I32x4HighI16x8S => @ssa.I32x4HighI16x8S
    I32x4LowI16x8U => @ssa.I32x4LowI16x8U
    I32x4HighI16x8U => @ssa.I32x4HighI16x8U
    I64x2LowI32x4S => @ssa.I64x2LowI32x4S
    I64x2HighI32x4S => @ssa.I64x2HighI32x4S
    I64x2LowI32x4U => @ssa.I64x2LowI32x4U
    I64x2HighI32x4U => @ssa.I64x2HighI32x4U
  }
}

///|
/// SIMD S4f: extmul 12 命令の種別（AST `V128ExtMulKind`）を IR の
/// `V128ExtMulKind` へ写す唯一の変換点（1:1 の 12 variant）。2 入力
/// (v128, v128) -> v128 の pure 拡張乗算。
fn ssa_v128_extmul_kind(kind : V128ExtMulKind) -> @ssa.V128ExtMulKind {
  match kind {
    I16x8LowI8x16S => @ssa.I16x8LowI8x16S
    I16x8HighI8x16S => @ssa.I16x8HighI8x16S
    I16x8LowI8x16U => @ssa.I16x8LowI8x16U
    I16x8HighI8x16U => @ssa.I16x8HighI8x16U
    I32x4LowI16x8S => @ssa.I32x4LowI16x8S
    I32x4HighI16x8S => @ssa.I32x4HighI16x8S
    I32x4LowI16x8U => @ssa.I32x4LowI16x8U
    I32x4HighI16x8U => @ssa.I32x4HighI16x8U
    I64x2LowI32x4S => @ssa.I64x2LowI32x4S
    I64x2HighI32x4S => @ssa.I64x2HighI32x4S
    I64x2LowI32x4U => @ssa.I64x2LowI32x4U
    I64x2HighI32x4U => @ssa.I64x2HighI32x4U
  }
}

///|
/// SIMD S4f: extadd_pairwise 4 命令の種別（AST `V128ExtAddKind`）を IR の
/// `V128ExtAddKind` へ写す唯一の変換点（1:1 の 4 variant）。1 入力
/// v128 -> v128 の pure 隣接ペア拡張加算。
fn ssa_v128_extadd_kind(kind : V128ExtAddKind) -> @ssa.V128ExtAddKind {
  match kind {
    I16x8I8x16S => @ssa.I16x8I8x16S
    I16x8I8x16U => @ssa.I16x8I8x16U
    I32x4I16x8S => @ssa.I32x4I16x8S
    I32x4I16x8U => @ssa.I32x4I16x8U
  }
}

///|
/// SIMD S5a: f32x4 の単項演算種別（AST `FloatUnOp` の 7 variant）を IR の
/// `F32UnOp` へ写す唯一の変換点（1:1）。shape は `SsaLeaf::of` が F32x4/F64x2
/// に分岐してから渡す（f64x2 は `ssa_float_unop_f64`）。
fn ssa_float_unop_f32(op : FloatUnOp) -> @ssa.F32UnOp {
  match op {
    Abs => @ssa.Abs
    Neg => @ssa.Neg
    Sqrt => @ssa.Sqrt
    Ceil => @ssa.Ceil
    Floor => @ssa.Floor
    Trunc => @ssa.Trunc
    Nearest => @ssa.Nearest
  }
}

///|
/// SIMD S5a: f64x2 の単項演算種別（AST `FloatUnOp` の 7 variant）を IR の
/// `F64UnOp` へ写す唯一の変換点（1:1）。f32x4 は `ssa_float_unop_f32`。
fn ssa_float_unop_f64(op : FloatUnOp) -> @ssa.F64UnOp {
  match op {
    Abs => @ssa.Abs
    Neg => @ssa.Neg
    Sqrt => @ssa.Sqrt
    Ceil => @ssa.Ceil
    Floor => @ssa.Floor
    Trunc => @ssa.Trunc
    Nearest => @ssa.Nearest
  }
}

///|
/// SIMD S5a: f32x4 の二項演算種別（AST `FloatBinOp` の 8 variant）を IR の
/// `F32BinOp` へ写す唯一の変換点（1:1）。f64x2 は `ssa_float_binop_f64`。
fn ssa_float_binop_f32(op : FloatBinOp) -> @ssa.F32BinOp {
  match op {
    Add => @ssa.Add
    Sub => @ssa.Sub
    Mul => @ssa.Mul
    Div => @ssa.Div
    Min => @ssa.Min
    Max => @ssa.Max
    Pmin => @ssa.Pmin
    Pmax => @ssa.Pmax
  }
}

///|
/// SIMD S5a: f64x2 の二項演算種別（AST `FloatBinOp` の 8 variant）を IR の
/// `F64BinOp` へ写す唯一の変換点（1:1）。f32x4 は `ssa_float_binop_f32`。
fn ssa_float_binop_f64(op : FloatBinOp) -> @ssa.F64BinOp {
  match op {
    Add => @ssa.Add
    Sub => @ssa.Sub
    Mul => @ssa.Mul
    Div => @ssa.Div
    Min => @ssa.Min
    Max => @ssa.Max
    Pmin => @ssa.Pmin
    Pmax => @ssa.Pmax
  }
}

///|
/// SIMD S5b: 浮動小数点比較 12 命令の演算子（AST `FloatCmpOp` の 6 variant）を
/// IR の `FloatCmpOp` へ写す唯一の変換点（1:1）。shape は `SsaLeaf::of` が
/// F32x4/F64x2 に分岐してから渡す（Builder は `v128_f32x4_cmp` /
/// `v128_f64x2_cmp`）。
fn ssa_float_cmp_op(op : FloatCmpOp) -> @ssa.FloatCmpOp {
  match op {
    Eq => @ssa.Eq
    Ne => @ssa.Ne
    Lt => @ssa.Lt
    Gt => @ssa.Gt
    Le => @ssa.Le
    Ge => @ssa.Ge
  }
}

///|
/// SIMD S5b: 変換 10 命令の種別（AST `V128ConvertKind` の 10 variant）を
/// IR の `V128ConvertKind` へ写す唯一の変換点（1:1）。demote/promote 2・
/// convert 4・trunc_sat 4 の写像で、Builder の `v128_convert` へ渡す。
fn ssa_v128_convert_kind(kind : V128ConvertKind) -> @ssa.V128ConvertKind {
  match kind {
    F32x4DemoteF64x2Zero => @ssa.F32x4DemoteF64x2Zero
    F64x2PromoteLowF32x4 => @ssa.F64x2PromoteLowF32x4
    I32x4TruncSatF32x4S => @ssa.I32x4TruncSatF32x4S
    I32x4TruncSatF32x4U => @ssa.I32x4TruncSatF32x4U
    F32x4ConvertI32x4S => @ssa.F32x4ConvertI32x4S
    F32x4ConvertI32x4U => @ssa.F32x4ConvertI32x4U
    I32x4TruncSatF64x2SZero => @ssa.I32x4TruncSatF64x2SZero
    I32x4TruncSatF64x2UZero => @ssa.I32x4TruncSatF64x2UZero
    F64x2ConvertLowI32x4S => @ssa.F64x2ConvertLowI32x4S
    F64x2ConvertLowI32x4U => @ssa.F64x2ConvertLowI32x4U
  }
}

///|
/// SIMD S4b: i8x16 の shift 種別（shl/shr_s/shr_u）を IR の `ShiftKind` へ
/// 写す唯一の変換点。シフト量のマスク（`count & 7`）は lower と MoonBit
/// simd ライブラリが担い、IR では i32 のまま保持する。
fn ssa_shift_kind(kind : ShiftKind) -> @ssa.ShiftKind {
  match kind {
    Shl => @ssa.Shl
    ShrS => @ssa.ShrS
    ShrU => @ssa.ShrU
  }
}

///|
/// SIMD S4c: 整数比較 36 命令の種別（AST `V128CmpKind`）を IR の
/// `V128CmpKind` へ写す唯一の変換点（1:1 の 36 variant）。結果は V128 の
/// マスクで、スカラー比較の i32 0/1 とは異なる。
fn ssa_v128_cmp_kind(kind : V128CmpKind) -> @ssa.V128CmpKind {
  match kind {
    I8x16Eq => @ssa.I8x16Eq
    I8x16Ne => @ssa.I8x16Ne
    I8x16LtS => @ssa.I8x16LtS
    I8x16LtU => @ssa.I8x16LtU
    I8x16GtS => @ssa.I8x16GtS
    I8x16GtU => @ssa.I8x16GtU
    I8x16LeS => @ssa.I8x16LeS
    I8x16LeU => @ssa.I8x16LeU
    I8x16GeS => @ssa.I8x16GeS
    I8x16GeU => @ssa.I8x16GeU
    I16x8Eq => @ssa.I16x8Eq
    I16x8Ne => @ssa.I16x8Ne
    I16x8LtS => @ssa.I16x8LtS
    I16x8LtU => @ssa.I16x8LtU
    I16x8GtS => @ssa.I16x8GtS
    I16x8GtU => @ssa.I16x8GtU
    I16x8LeS => @ssa.I16x8LeS
    I16x8LeU => @ssa.I16x8LeU
    I16x8GeS => @ssa.I16x8GeS
    I16x8GeU => @ssa.I16x8GeU
    I32x4Eq => @ssa.I32x4Eq
    I32x4Ne => @ssa.I32x4Ne
    I32x4LtS => @ssa.I32x4LtS
    I32x4LtU => @ssa.I32x4LtU
    I32x4GtS => @ssa.I32x4GtS
    I32x4GtU => @ssa.I32x4GtU
    I32x4LeS => @ssa.I32x4LeS
    I32x4LeU => @ssa.I32x4LeU
    I32x4GeS => @ssa.I32x4GeS
    I32x4GeU => @ssa.I32x4GeU
    I64x2Eq => @ssa.I64x2Eq
    I64x2Ne => @ssa.I64x2Ne
    I64x2LtS => @ssa.I64x2LtS
    I64x2GtS => @ssa.I64x2GtS
    I64x2LeS => @ssa.I64x2LeS
    I64x2GeS => @ssa.I64x2GeS
  }
}

///|
/// Wasm AST の `MemArg` を SSI の `MemArg` へ写す唯一の変換点（Phase 7）。
/// `offset` は u32 のビットを Int32 で保持し、`align` は decode の生値
/// （log2 指数）をそのまま渡す（実行時効果なし。`docs/ssa/memory-effects.md` §1）。
fn ssa_memarg(ma : MemArg) -> @ssa.MemArg {
  { align: ma.align, offset: ma.offset, }
}

///|
/// SIMD S3b: 拡張 load の種別（AST `ExtendKind`）を IR の `LoadKind` へ写す
/// 唯一の変換点。6 命令とも 8B 読みで、結果は同じ幅の lane へ拡張した v128。
fn ssa_extend_kind(kind : ExtendKind) -> @ssa.LoadKind {
  match kind {
    I8x8S => @ssa.V128Load8x8S
    I8x8U => @ssa.V128Load8x8U
    I16x4S => @ssa.V128Load16x4S
    I16x4U => @ssa.V128Load16x4U
    I32x2S => @ssa.V128Load32x2S
    I32x2U => @ssa.V128Load32x2U
  }
}

///|
/// SIMD S3b: splat load の幅（AST `LaneWidth`）を IR の `LoadKind` へ写す
/// 唯一の変換点（8→1B / 16→2B / 32→4B / 64→8B）。
fn ssa_splat_kind(width : LaneWidth) -> @ssa.LoadKind {
  match width {
    W8 => @ssa.V128Load8Splat
    W16 => @ssa.V128Load16Splat
    W32 => @ssa.V128Load32Splat
    W64 => @ssa.V128Load64Splat
  }
}

///|
/// SIMD S3b: zero load の幅（AST `LaneWidth`）を IR の `LoadKind` へ写す。
/// zero load は 32/64 ビットのみ（decode も W32/W64 しか作らない）。それ以外は
/// None にして適格性で明示的に弾く（黙って写像しない）。
fn ssa_zero_kind(width : LaneWidth) -> @ssa.LoadKind? {
  match width {
    W32 => Some(@ssa.V128Load32Zero)
    W64 => Some(@ssa.V128Load64Zero)
    _ => None
  }
}

///|
/// SIMD S3b: lane load の幅を IR の `LoadLaneKind` へ写す唯一の変換点。
fn ssa_load_lane_kind(width : LaneWidth) -> @ssa.LoadLaneKind {
  match width {
    W8 => @ssa.V128Load8Lane
    W16 => @ssa.V128Load16Lane
    W32 => @ssa.V128Load32Lane
    W64 => @ssa.V128Load64Lane
  }
}

///|
/// SIMD S3b: lane store の幅を IR の `StoreLaneKind` へ写す唯一の変換点。
fn ssa_store_lane_kind(width : LaneWidth) -> @ssa.StoreLaneKind {
  match width {
    W8 => @ssa.V128Store8Lane
    W16 => @ssa.V128Store16Lane
    W32 => @ssa.V128Store32Lane
    W64 => @ssa.V128Store64Lane
  }
}

///|
/// Phase 7-memory-1 の load 14 命令と SIMD S3a の `v128.load`、SIMD S3b の
/// 拡張 load 6・splat 4・zero 2 を SSI の `LoadKind` へ写す。対象外は None。
/// 幅・符号・結果型は `LoadKind` 側が唯一の情報源で、ここでは命令の対応だけを持つ。
fn ssa_load_kind(instr : Instr) -> (@ssa.LoadKind, @ssa.MemArg)? {
  match instr {
    I32Load(ma) => Some((@ssa.I32Load, ssa_memarg(ma)))
    I64Load(ma) => Some((@ssa.I64Load, ssa_memarg(ma)))
    F32Load(ma) => Some((@ssa.F32Load, ssa_memarg(ma)))
    F64Load(ma) => Some((@ssa.F64Load, ssa_memarg(ma)))
    I32Load8S(ma) => Some((@ssa.I32Load8S, ssa_memarg(ma)))
    I32Load8U(ma) => Some((@ssa.I32Load8U, ssa_memarg(ma)))
    I32Load16S(ma) => Some((@ssa.I32Load16S, ssa_memarg(ma)))
    I32Load16U(ma) => Some((@ssa.I32Load16U, ssa_memarg(ma)))
    I64Load8S(ma) => Some((@ssa.I64Load8S, ssa_memarg(ma)))
    I64Load8U(ma) => Some((@ssa.I64Load8U, ssa_memarg(ma)))
    I64Load16S(ma) => Some((@ssa.I64Load16S, ssa_memarg(ma)))
    I64Load16U(ma) => Some((@ssa.I64Load16U, ssa_memarg(ma)))
    I64Load32S(ma) => Some((@ssa.I64Load32S, ssa_memarg(ma)))
    I64Load32U(ma) => Some((@ssa.I64Load32U, ssa_memarg(ma)))
    V128Load(ma) => Some((@ssa.V128Load, ssa_memarg(ma)))
    // SIMD S3b: widen load 6 / splat 4 / zero 2（いずれも 1 入力・v128 結果）。
    V128LoadExtend(kind, ma) => Some((ssa_extend_kind(kind), ssa_memarg(ma)))
    V128LoadSplat(width, ma) => Some((ssa_splat_kind(width), ssa_memarg(ma)))
    V128LoadZero(width, ma) =>
      match ssa_zero_kind(width) {
        Some(kind) => Some((kind, ssa_memarg(ma)))
        None => None
      }
    _ => None
  }
}

///|
/// Phase 7-memory-1 の store 9 命令と SIMD S3a の `v128.store` を SSI の
/// `StoreKind` へ写す。対象外は None。
/// sub-width（store8/16/32）は書き込み幅だけを変え、値型は元の i32/i64 のまま。
fn ssa_store_kind(instr : Instr) -> (@ssa.StoreKind, @ssa.MemArg)? {
  match instr {
    I32Store(ma) => Some((@ssa.I32Store, ssa_memarg(ma)))
    I64Store(ma) => Some((@ssa.I64Store, ssa_memarg(ma)))
    F32Store(ma) => Some((@ssa.F32Store, ssa_memarg(ma)))
    F64Store(ma) => Some((@ssa.F64Store, ssa_memarg(ma)))
    I32Store8(ma) => Some((@ssa.I32Store8, ssa_memarg(ma)))
    I32Store16(ma) => Some((@ssa.I32Store16, ssa_memarg(ma)))
    I64Store8(ma) => Some((@ssa.I64Store8, ssa_memarg(ma)))
    I64Store16(ma) => Some((@ssa.I64Store16, ssa_memarg(ma)))
    I64Store32(ma) => Some((@ssa.I64Store32, ssa_memarg(ma)))
    V128Store(ma) => Some((@ssa.V128Store, ssa_memarg(ma)))
    _ => None
  }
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
fn ssa_stype_name(t : @ssa.SType) -> String {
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
/// Phase 4/6 の leaf 演算（二項・単項・比較）と Phase 7-memory-1 / SIMD S3a/S3b の
/// load/store。`BinOp`/`UnOp`/`CmpOp`/`LoadKind`/`StoreKind`/`LoadLaneKind`/
/// `StoreLaneKind` への写像を 1 か所に集約し、適格性ホワイトリストと構築時の
/// 配線がずれないようにする（どちらもこの関数を使う）。
priv enum SsaLeaf {
  Bin(@ssa.BinOp)
  Un(@ssa.UnOp)
  Cmp(@ssa.CmpOp)
  /// Phase 7-memory-1: 基本 load/store。memory 0 の適格性は呼び出し側
  /// （`ssa_instr_reason`）が確認してから Builder へ渡す。S3a の
  /// `V128Load`/`V128Store` と S3b の widen/splat/zero load 12 種も同じ経路
  /// （メモリ 0 の 32-bit のみ）。
  Load(@ssa.LoadKind, @ssa.MemArg)
  Store(@ssa.StoreKind, @ssa.MemArg)
  /// SIMD S3b: lane load/store（`v128.loadN_lane` / `v128.storeN_lane`）。
  /// 幅・lane は `kind` と即値で決まり、メモリゲートは Load/Store と同じ。
  LoadLane(@ssa.LoadLaneKind, @ssa.MemArg, Int32)
  StoreLane(@ssa.StoreLaneKind, @ssa.MemArg, Int32)
  /// Phase 8: atomic 命令（67 命令）。memory 0 の適格性は呼び出し側
  /// （`ssa_instr_reason`）が確認してから Builder へ渡す。`AtomicFence` は
  /// メモリを必要としないため memory ゲートを通さない。
  AtomicLoad(@ssa.AtomicShape, @ssa.MemArg)
  AtomicStore(@ssa.AtomicShape, @ssa.MemArg)
  AtomicRmw(@ssa.AtomicRmwOp, @ssa.AtomicShape, @ssa.MemArg)
  AtomicCmpxchg(@ssa.AtomicShape, @ssa.MemArg)
  AtomicWait(@ssa.AtomicWaitKind, @ssa.MemArg)
  AtomicNotify(@ssa.MemArg)
  AtomicFence
  /// SIMD S4a: 3 入力 bitselect（スタック a, b, mask を消費）と
  /// i8x16.shuffle（16 lane 即値、スタック a, b を消費）。どちらも pure。
  Bitselect
  Shuffle(Array[Int32])
  /// SIMD S4b: ベクタ shift（`i8x16.shl` / `shr_s` / `shr_u`）。スタックは
  /// [vec, i32]（i32 が上）で、Builder が shift を先に pop して v128 を push する。
  Shift(@ssa.ShiftKind)
  /// SIMD S4d: i16x8 のベクタ shift（`i16x8.shl` / `shr_s` / `shr_u`）。
  /// スタックは [vec, i32]（i32 が上）で、Builder の形状付き
  /// `v128_shift_w(ShiftShape::I16x8, kind)` へ写す（shape で `& 15` の
  /// マスク幅と lower の `@simd.i16x8_*` 呼び出しが決まる）。
  Shift16(@ssa.ShiftKind)
  /// SIMD S4e: i32x4 のベクタ shift（`i32x4.shl` / `shr_s` / `shr_u`）。
  /// スタックは [vec, i32]（i32 が上）で、Builder の形状付き
  /// `v128_shift_w(ShiftShape::I32x4, kind)` へ写す（shape で `& 31` の
  /// マスク幅と lower の `@simd.i32x4_*` 呼び出しが決まる）。
  Shift32(@ssa.ShiftKind)
  /// SIMD S4e: i64x2 のベクタ shift（`i64x2.shl` / `shr_s` / `shr_u`）。
  /// スタックは [vec, i32]（i32 が上）で、Builder の形状付き
  /// `v128_shift_w(ShiftShape::I64x2, kind)` へ写す（shape で `& 63`）。
  Shift64(@ssa.ShiftKind)
  /// SIMD S4c: 整数比較（36 命令）。スタックは [a, b]（b が上）で、結果は
  /// V128 のマスク（各 lane 全ビット 1/0）。Builder の `v128_cmp` へ写す。
  CmpV128(@ssa.V128CmpKind)
  /// SIMD S4f: narrow（4 命令）。スタックは [a, b]（b が上）で、結果は
  /// V128。Builder の `v128_narrow` へ写す（飽和は core simd library）。
  NarrowV128(@ssa.V128NarrowKind)
  /// SIMD S4f: extend（12 命令）。スタックは [v] で、結果は V128。
  /// Builder の `v128_extend` へ写す（下位/上位半分・s/u は kind）。
  ExtendV128(@ssa.V128ExtendKind)
  /// SIMD S4f: extmul（12 命令）。スタックは [a, b]（b が上）で、結果は
  /// V128。Builder の `v128_extmul` へ写す。
  ExtMulV128(@ssa.V128ExtMulKind)
  /// SIMD S4f: extadd_pairwise（4 命令）。スタックは [v] で、結果は V128。
  /// Builder の `v128_extadd_pairwise` へ写す。
  ExtAddPairwiseV128(@ssa.V128ExtAddKind)
  /// SIMD S4f: `i32x4.dot_i16x8_s`（1 命令）。スタックは [a, b]（b が上）で、
  /// 結果は V128。Builder の `v128_dot` へ写す。
  DotI16x8S
  /// SIMD S5a: f32x4.splat / f64x2.splat。スタックは [scalar]（f32/f64）で、
  /// 結果は V128。Builder の `v128_f32x4_splat` / `v128_f64x2_splat` へ写す。
  SplatF32
  SplatF64
  /// SIMD S5a: f32x4.extract_lane / f64x2.extract_lane。スタックは [v] で、
  /// 結果は scalar（F32/F64）。Builder の `v128_*_extract_lane(lane)` へ写す。
  ExtractLaneF32(Int32)
  ExtractLaneF64(Int32)
  /// SIMD S5a: f32x4.replace_lane / f64x2.replace_lane。スタックは
  /// [v, scalar]（scalar が上）で、結果は V128。Builder の
  /// `v128_*_replace_lane(lane)` へ写す（引数順は実 API の (v, x, lane)）。
  ReplaceLaneF32(Int32)
  ReplaceLaneF64(Int32)
  /// SIMD S5a: f32x4 / f64x2 の単項演算（abs/neg/sqrt + 丸め 4）。スタックは
  /// [v] で結果は V128。Builder の `v128_*_un(op)` へ写す。
  UnF32(@ssa.F32UnOp)
  UnF64(@ssa.F64UnOp)
  /// SIMD S5a: f32x4 / f64x2 の二項演算（add/sub/mul/div/min/max/pmin/pmax）。
  /// スタックは [a, b]（b が上）で結果は V128。Builder の `v128_*_bin(op)` へ写す。
  BinF32(@ssa.F32BinOp)
  BinF64(@ssa.F64BinOp)
  /// SIMD S5b: f32x4 / f64x2 の比較（eq/ne/lt/gt/le/ge）。スタックは [a, b]
  /// （b が上）で、結果は V128 の lane マスク（全ビット 1/0）。Builder の
  /// `v128_f32x4_cmp` / `v128_f64x2_cmp` へ写す。
  CmpF32(@ssa.FloatCmpOp)
  CmpF64(@ssa.FloatCmpOp)
  /// SIMD S5b: 変換 10 命令（demote/promote 2・convert 4・trunc_sat 4）。
  /// スタックは [v] で結果は V128。Builder の `v128_convert(kind)` へ写す。
  ConvertV128(@ssa.V128ConvertKind)
  /// Phase 7-global: 定義 global の読み書き（`global.get` / `global.set`）。
  /// 型はモジュールの global 表から解決し、Builder の
  /// `global_get(idx, ty)` / `global_set(idx, ty)` へ写す。imported global・
  /// 参照型 global・immutable への `global.set` は呼び出し側
  /// （`ssa_instr_reason`）が適格性・不正 Wasm として先に判定する。
  GetGlobal(Int32)
  SetGlobal(Int32)
  /// Phase 7-call: 定義関数への直接呼び出し（`call $f`）。呼び出し先の
  /// `sig_id` / `slot_in_sig` とシグネチャ型は `ModulePlan` から解決する。
  /// imported 関数・未対応型・多値結果・範囲外 index は `ssa_instr_reason` が
  /// 先に不適格にする。
  Call(Int32)
  /// Phase 7-indirect: funcref table 経由の間接呼び出し（`call_indirect`）。
  /// `typeidx` / `tableidx` は `m.types` / `m.tables` から解決し、canonical
  /// signature の `sig_id` と型列は `ModulePlan` で決まる。table/type の範囲・
  /// funcref・imported table・未対応型・多値結果は `ssa_instr_reason` が先に
  /// 判定する。
  CallIndirect(Int32, Int32)
  /// Phase 7-bulk: memory.size/grow と bulk memory（memory 0 固定）。
  MemorySize(Int32)
  MemoryGrow(Int32)
  MemoryInit(Int32, Int32)
  DataDrop(Int32)
  MemoryCopy(Int32, Int32)
  MemoryFill(Int32)
  /// Phase 7-ref/table: 参照型命令と table 命令。table の要素型は
  /// `plan.table_types` から解決する（imported table も含む）。
  RefNull(@ssa.SType)
  RefIsNull
  RefFunc(Int32)
  TableGet(Int32)
  TableSet(Int32)
  TableSize(Int32)
  TableGrow(Int32)
  TableFill(Int32)
  TableCopy(Int32, Int32)
  TableInit(Int32, Int32)
  ElemDrop(Int32)
}

///|
/// Phase 4/6 の leaf 演算と Phase 7-memory-1 / SIMD S3a の load/store を
/// SSI の演算へ写す。対象外は None。
/// Phase 6 はスカラー float の二項 14・単項 36（算術 14 + 変換 22）・比較 12 を
/// 加える。float の変換・trunc・reinterpret はすべて `UnOp`（`Builder::un`）。
fn SsaLeaf::of(instr : Instr) -> SsaLeaf? {
  match instr {
    // Phase 6: f32/f64 の二項算術（min/max/copysign は rt ヘルパへ lower）。
    F32Add => Some(Bin(@ssa.F32Add))
    F32Sub => Some(Bin(@ssa.F32Sub))
    F32Mul => Some(Bin(@ssa.F32Mul))
    F32Div => Some(Bin(@ssa.F32Div))
    F32Min => Some(Bin(@ssa.F32Min))
    F32Max => Some(Bin(@ssa.F32Max))
    F32Copysign => Some(Bin(@ssa.F32Copysign))
    F64Add => Some(Bin(@ssa.F64Add))
    F64Sub => Some(Bin(@ssa.F64Sub))
    F64Mul => Some(Bin(@ssa.F64Mul))
    F64Div => Some(Bin(@ssa.F64Div))
    F64Min => Some(Bin(@ssa.F64Min))
    F64Max => Some(Bin(@ssa.F64Max))
    F64Copysign => Some(Bin(@ssa.F64Copysign))
    // Phase 6: f32/f64 の単項算術。
    F32Abs => Some(Un(@ssa.F32Abs))
    F32Neg => Some(Un(@ssa.F32Neg))
    F32Ceil => Some(Un(@ssa.F32Ceil))
    F32Floor => Some(Un(@ssa.F32Floor))
    F32Trunc => Some(Un(@ssa.F32Trunc))
    F32Nearest => Some(Un(@ssa.F32Nearest))
    F32Sqrt => Some(Un(@ssa.F32Sqrt))
    F64Abs => Some(Un(@ssa.F64Abs))
    F64Neg => Some(Un(@ssa.F64Neg))
    F64Ceil => Some(Un(@ssa.F64Ceil))
    F64Floor => Some(Un(@ssa.F64Floor))
    F64Trunc => Some(Un(@ssa.F64Trunc))
    F64Nearest => Some(Un(@ssa.F64Nearest))
    F64Sqrt => Some(Un(@ssa.F64Sqrt))
    // Phase 6: 変換 22（convert 8 / trunc 8 / demote・promote 2 / reinterpret 4）。
    F32ConvertI32S => Some(Un(@ssa.F32ConvertI32S))
    F32ConvertI32U => Some(Un(@ssa.F32ConvertI32U))
    F32ConvertI64S => Some(Un(@ssa.F32ConvertI64S))
    F32ConvertI64U => Some(Un(@ssa.F32ConvertI64U))
    F64ConvertI32S => Some(Un(@ssa.F64ConvertI32S))
    F64ConvertI32U => Some(Un(@ssa.F64ConvertI32U))
    F64ConvertI64S => Some(Un(@ssa.F64ConvertI64S))
    F64ConvertI64U => Some(Un(@ssa.F64ConvertI64U))
    I32TruncF32S => Some(Un(@ssa.I32TruncF32S))
    I32TruncF32U => Some(Un(@ssa.I32TruncF32U))
    I32TruncF64S => Some(Un(@ssa.I32TruncF64S))
    I32TruncF64U => Some(Un(@ssa.I32TruncF64U))
    I64TruncF32S => Some(Un(@ssa.I64TruncF32S))
    I64TruncF32U => Some(Un(@ssa.I64TruncF32U))
    I64TruncF64S => Some(Un(@ssa.I64TruncF64S))
    I64TruncF64U => Some(Un(@ssa.I64TruncF64U))
    I32TruncSatF32S => Some(Un(@ssa.I32TruncSatF32S))
    I32TruncSatF32U => Some(Un(@ssa.I32TruncSatF32U))
    I32TruncSatF64S => Some(Un(@ssa.I32TruncSatF64S))
    I32TruncSatF64U => Some(Un(@ssa.I32TruncSatF64U))
    I64TruncSatF32S => Some(Un(@ssa.I64TruncSatF32S))
    I64TruncSatF32U => Some(Un(@ssa.I64TruncSatF32U))
    I64TruncSatF64S => Some(Un(@ssa.I64TruncSatF64S))
    I64TruncSatF64U => Some(Un(@ssa.I64TruncSatF64U))
    F32DemoteF64 => Some(Un(@ssa.F32DemoteF64))
    F64PromoteF32 => Some(Un(@ssa.F64PromoteF32))
    I32ReinterpretF32 => Some(Un(@ssa.I32ReinterpretF32))
    I64ReinterpretF64 => Some(Un(@ssa.I64ReinterpretF64))
    F32ReinterpretI32 => Some(Un(@ssa.F32ReinterpretI32))
    F64ReinterpretI64 => Some(Un(@ssa.F64ReinterpretI64))
    // Phase 6: f32/f64 の比較（結果は i32 の 0/1）。
    F32Eq => Some(Cmp(@ssa.F32Eq))
    F32Ne => Some(Cmp(@ssa.F32Ne))
    F32Lt => Some(Cmp(@ssa.F32Lt))
    F32Gt => Some(Cmp(@ssa.F32Gt))
    F32Le => Some(Cmp(@ssa.F32Le))
    F32Ge => Some(Cmp(@ssa.F32Ge))
    F64Eq => Some(Cmp(@ssa.F64Eq))
    F64Ne => Some(Cmp(@ssa.F64Ne))
    F64Lt => Some(Cmp(@ssa.F64Lt))
    F64Gt => Some(Cmp(@ssa.F64Gt))
    F64Le => Some(Cmp(@ssa.F64Le))
    F64Ge => Some(Cmp(@ssa.F64Ge))
    // i32 二項（Phase 1/2a の add/mul/div を含む全 15 命令）
    I32Add => Some(Bin(@ssa.I32Add))
    I32Sub => Some(Bin(@ssa.I32Sub))
    I32Mul => Some(Bin(@ssa.I32Mul))
    I32DivS => Some(Bin(@ssa.I32DivS))
    I32DivU => Some(Bin(@ssa.I32DivU))
    I32RemS => Some(Bin(@ssa.I32RemS))
    I32RemU => Some(Bin(@ssa.I32RemU))
    I32And => Some(Bin(@ssa.I32And))
    I32Or => Some(Bin(@ssa.I32Or))
    I32Xor => Some(Bin(@ssa.I32Xor))
    I32Shl => Some(Bin(@ssa.I32Shl))
    I32ShrS => Some(Bin(@ssa.I32ShrS))
    I32ShrU => Some(Bin(@ssa.I32ShrU))
    I32Rotl => Some(Bin(@ssa.I32Rotl))
    I32Rotr => Some(Bin(@ssa.I32Rotr))
    // i64 二項（全 15 命令）
    I64Add => Some(Bin(@ssa.I64Add))
    I64Sub => Some(Bin(@ssa.I64Sub))
    I64Mul => Some(Bin(@ssa.I64Mul))
    I64DivS => Some(Bin(@ssa.I64DivS))
    I64DivU => Some(Bin(@ssa.I64DivU))
    I64RemS => Some(Bin(@ssa.I64RemS))
    I64RemU => Some(Bin(@ssa.I64RemU))
    I64And => Some(Bin(@ssa.I64And))
    I64Or => Some(Bin(@ssa.I64Or))
    I64Xor => Some(Bin(@ssa.I64Xor))
    I64Shl => Some(Bin(@ssa.I64Shl))
    I64ShrS => Some(Bin(@ssa.I64ShrS))
    I64ShrU => Some(Bin(@ssa.I64ShrU))
    I64Rotl => Some(Bin(@ssa.I64Rotl))
    I64Rotr => Some(Bin(@ssa.I64Rotr))
    // i32 単項（計数・eqz・拡張・ラップ）
    I32Clz => Some(Un(@ssa.I32Clz))
    I32Ctz => Some(Un(@ssa.I32Ctz))
    I32Popcnt => Some(Un(@ssa.I32Popcnt))
    I32Eqz => Some(Un(@ssa.I32Eqz))
    I32WrapI64 => Some(Un(@ssa.I32WrapI64))
    I32Extend8S => Some(Un(@ssa.I32Extend8S))
    I32Extend16S => Some(Un(@ssa.I32Extend16S))
    // i64 単項（計数・eqz・拡張）
    I64Clz => Some(Un(@ssa.I64Clz))
    I64Ctz => Some(Un(@ssa.I64Ctz))
    I64Popcnt => Some(Un(@ssa.I64Popcnt))
    I64Eqz => Some(Un(@ssa.I64Eqz))
    I64Extend8S => Some(Un(@ssa.I64Extend8S))
    I64Extend16S => Some(Un(@ssa.I64Extend16S))
    I64Extend32S => Some(Un(@ssa.I64Extend32S))
    I64ExtendI32S => Some(Un(@ssa.I64ExtendI32S))
    I64ExtendI32U => Some(Un(@ssa.I64ExtendI32U))
    // i32 比較（結果は i32 の 0/1）
    I32Eq => Some(Cmp(@ssa.I32Eq))
    I32Ne => Some(Cmp(@ssa.I32Ne))
    I32LtS => Some(Cmp(@ssa.I32LtS))
    I32LtU => Some(Cmp(@ssa.I32LtU))
    I32GtS => Some(Cmp(@ssa.I32GtS))
    I32GtU => Some(Cmp(@ssa.I32GtU))
    I32LeS => Some(Cmp(@ssa.I32LeS))
    I32LeU => Some(Cmp(@ssa.I32LeU))
    I32GeS => Some(Cmp(@ssa.I32GeS))
    I32GeU => Some(Cmp(@ssa.I32GeU))
    // i64 比較（結果は i32 の 0/1）
    I64Eq => Some(Cmp(@ssa.I64Eq))
    I64Ne => Some(Cmp(@ssa.I64Ne))
    I64LtS => Some(Cmp(@ssa.I64LtS))
    I64LtU => Some(Cmp(@ssa.I64LtU))
    I64GtS => Some(Cmp(@ssa.I64GtS))
    I64GtU => Some(Cmp(@ssa.I64GtU))
    I64LeS => Some(Cmp(@ssa.I64LeS))
    I64LeU => Some(Cmp(@ssa.I64LeU))
    I64GeS => Some(Cmp(@ssa.I64GeS))
    I64GeU => Some(Cmp(@ssa.I64GeU))
    // SIMD S1（0xFD）: v128 のビット XOR。
    V128Xor => Some(Bin(@ssa.V128Xor))
    // SIMD S4a（0xFD）: v128 論理 5 命令と shuffle/swizzle。
    // not/and/andnot/or/swizzle は既存の Un/Bin 経路、bitselect/shuffle は
    // 専用の OpKind へ Builder を介して写す（引数順は Wasm のスタック順）。
    V128Not => Some(Un(@ssa.V128Not))
    V128And => Some(Bin(@ssa.V128And))
    V128AndNot => Some(Bin(@ssa.V128AndNot))
    V128Or => Some(Bin(@ssa.V128Or))
    I8x16Swizzle => Some(Bin(@ssa.I8x16Swizzle))
    V128Bitselect => Some(Bitselect)
    I8x16Shuffle(lanes) => Some(Shuffle(lanes))
    // SIMD S4b（0xFD）: i8x16 整数演算 17 命令。単項 3・二項 11 は既存の
    // Un/Bin 経路、shift 3 は専用の Shift leaf から Builder の v128_shift へ写す。
    I8x16Unary(op) => Some(Un(ssa_i8x16_unop(op)))
    I8x16Bin(op) => Some(Bin(ssa_i8x16_binop(op)))
    I8x16Shift(kind) => Some(Shift(ssa_shift_kind(kind)))
    // SIMD S4c（0xFD）: 整数比較 36 命令。結果は V128 のマスクで、既存の
    // スカラー比較 `Cmp`（i32 0/1）とは別の経路（Builder::v128_cmp）へ写す。
    V128Cmp(kind) => Some(CmpV128(ssa_v128_cmp_kind(kind)))
    // SIMD S4d（0xFD）: i16x8 整数演算 18 命令。単項 2・二項 13 は既存の
    // Un/Bin 経路、shift 3 は i16x8 形状の専用 Shift16 から Builder の
    // v128_shift_w(I16x8, kind) へ写す。
    I16x8Unary(op) => Some(Un(ssa_i16x8_unop(op)))
    I16x8Bin(op) => Some(Bin(ssa_i16x8_binop(op)))
    I16x8Shift(kind) => Some(Shift16(ssa_shift_kind(kind)))
    // SIMD S4e（0xFD）: i32x4 整数演算 12 命令と i64x2 整数演算 8 命令。
    // 単項・二項は既存の Un/Bin 経路、shift 3 は形状付き Shift32/Shift64 から
    // Builder の v128_shift_w(I32x4|I64x2, kind) へ写す。
    I32x4Unary(op) => Some(Un(ssa_i32x4_unop(op)))
    I32x4Bin(op) => Some(Bin(ssa_i32x4_binop(op)))
    I32x4Shift(kind) => Some(Shift32(ssa_shift_kind(kind)))
    I64x2Unary(op) => Some(Un(ssa_i64x2_unop(op)))
    I64x2Bin(op) => Some(Bin(ssa_i64x2_binop(op)))
    I64x2Shift(kind) => Some(Shift64(ssa_shift_kind(kind)))
    // SIMD S4f（0xFD）: narrow / extend / extmul / extadd_pairwise / dot の
    // 33 命令。2 入力系は [a, b]（b が上）、1 入力系は [v] を消費し、いずれも
    // V128 を push する専用 leaf から Builder の v128_* へ写す。
    V128Narrow(kind) => Some(NarrowV128(ssa_v128_narrow_kind(kind)))
    V128Extend(kind) => Some(ExtendV128(ssa_v128_extend_kind(kind)))
    V128ExtMul(kind) => Some(ExtMulV128(ssa_v128_extmul_kind(kind)))
    V128ExtAddPairwise(kind) =>
      Some(ExtAddPairwiseV128(ssa_v128_extadd_kind(kind)))
    V128DotI16x8S => Some(DotI16x8S)
    // SIMD S5a（0xFD）: f32x4 / f64x2 の float 36 命令。splat は [scalar]、lane
    // extract は [v]、replace は [v, scalar]、単項は [v]、二項は [a, b]（b が上）
    // を消費し、shape で Builder の f32x4 / f64x2 API を選び、演算種別は
    // 1:1 の変換点で IR の enum へ写す。
    V128SplatF(shape) =>
      match shape {
        F32x4 => Some(SplatF32)
        F64x2 => Some(SplatF64)
      }
    V128ExtractLaneF(shape, lane) =>
      match shape {
        F32x4 => Some(ExtractLaneF32(lane))
        F64x2 => Some(ExtractLaneF64(lane))
      }
    V128ReplaceLaneF(shape, lane) =>
      match shape {
        F32x4 => Some(ReplaceLaneF32(lane))
        F64x2 => Some(ReplaceLaneF64(lane))
      }
    V128FloatUn(shape, op) =>
      match shape {
        F32x4 => Some(UnF32(ssa_float_unop_f32(op)))
        F64x2 => Some(UnF64(ssa_float_unop_f64(op)))
      }
    V128FloatBin(shape, op) =>
      match shape {
        F32x4 => Some(BinF32(ssa_float_binop_f32(op)))
        F64x2 => Some(BinF64(ssa_float_binop_f64(op)))
      }
    // SIMD S5b（0xFD）: 浮動小数点比較 12 命令と変換 10 命令。比較は [a, b]
    // （b が上）を消費して V128 の lane マスクを push、変換は [v] を消費して
    // V128 を push する。shape で Builder の f32x4 / f64x2 比較 API を選び、
    // 比較演算子・変換種別は 1:1 の変換点で IR の enum へ写す。
    V128FloatCmp(shape, op) =>
      match shape {
        F32x4 => Some(CmpF32(ssa_float_cmp_op(op)))
        F64x2 => Some(CmpF64(ssa_float_cmp_op(op)))
      }
    V128Convert(kind) => Some(ConvertV128(ssa_v128_convert_kind(kind)))
    // Phase 7-global: 定義 global の get/set。適格性（imported / 参照型 /
    // immutable set）は `ssa_instr_reason` が `ssa_global_info` で判定する。
    GlobalGet(idx) => Some(GetGlobal(idx))
    GlobalSet(idx) => Some(SetGlobal(idx))
    // Phase 7-call: 直接呼び出し。適格性（imported / 未対応型 / 多値結果 /
    // 範囲外）は `ssa_instr_reason` が `ModulePlan` で判定する。
    Call(fidx) => Some(Call(fidx))
    // Phase 7-indirect: 間接呼び出し。適格性（table/type の範囲・funcref・
    // table import・シグネチャ型・多値結果）は `ssa_instr_reason` が
    // `ModulePlan` で判定する。
    CallIndirect(typeidx, tableidx) => Some(CallIndirect(typeidx, tableidx))
    // Phase 7-bulk: memory.size/grow と bulk memory。適格性は
    // `ssa_instr_reason` が memory ゲート・索引を判定する。
    MemorySize(memidx) => Some(MemorySize(memidx))
    MemoryGrow(memidx) => Some(MemoryGrow(memidx))
    MemoryInit(didx, midx) => Some(MemoryInit(didx, midx))
    DataDrop(didx) => Some(DataDrop(didx))
    MemoryCopy(dst, src) => Some(MemoryCopy(dst, src))
    MemoryFill(memidx) => Some(MemoryFill(memidx))
    // Phase 7-ref/table: 参照型命令と table 命令。
    RefNull(vt) => Some(RefNull(ssa_type(vt)))
    RefIsNull => Some(RefIsNull)
    RefFunc(fidx) => Some(RefFunc(fidx))
    TableGet(tidx) => Some(TableGet(tidx))
    TableSet(tidx) => Some(TableSet(tidx))
    TableSize(tidx) => Some(TableSize(tidx))
    TableGrow(tidx) => Some(TableGrow(tidx))
    TableFill(tidx) => Some(TableFill(tidx))
    TableCopy(dst, src) => Some(TableCopy(dst, src))
    TableInit(eidx, tidx) => Some(TableInit(eidx, tidx))
    ElemDrop(eidx) => Some(ElemDrop(eidx))
    // Phase 7-memory-1: memory 0 の基本 load/store 23 命令。
    // SIMD S3a: `v128.load`（16B）を同じ load 経路へ加える。
    // （適格性の memory ゲートは `ssa_instr_reason` が先に判定する。）
    I32Load(_)
    | I64Load(_)
    | F32Load(_)
    | F64Load(_)
    | I32Load8S(_)
    | I32Load8U(_)
    | I32Load16S(_)
    | I32Load16U(_)
    | I64Load8S(_)
    | I64Load8U(_)
    | I64Load16S(_)
    | I64Load16U(_)
    | I64Load32S(_)
    | I64Load32U(_)
    | V128Load(_)
    | V128LoadExtend(_, _)
    | V128LoadSplat(_, _)
    | V128LoadZero(_, _) =>
      match ssa_load_kind(instr) {
        Some((kind, ma)) => Some(Load(kind, ma))
        None => None
      }
    // SIMD S3a: `v128.store`（16B）を同じ store 経路へ加える。
    I32Store(_)
    | I64Store(_)
    | F32Store(_)
    | F64Store(_)
    | I32Store8(_)
    | I32Store16(_)
    | I64Store8(_)
    | I64Store16(_)
    | I64Store32(_)
    | V128Store(_) =>
      match ssa_store_kind(instr) {
        Some((kind, ma)) => Some(Store(kind, ma))
        None => None
      }
    // SIMD S3b: lane load / lane store。lane 即値は decode 済み（範囲外は
    // Builder/Verifier でも二重に検査される）。
    V128LoadLane(width, lane, ma) =>
      Some(LoadLane(ssa_load_lane_kind(width), ssa_memarg(ma), lane))
    V128StoreLane(width, lane, ma) =>
      Some(StoreLane(ssa_store_lane_kind(width), ssa_memarg(ma), lane))
    // Phase 8: atomic 命令（0xFE）67 命令。wasm mnemonic（instr_mnemonic）と
    // IR の shape / op / wait kind を 1:1 で対応付ける。
    // - load 7 / store 7 / wait 2 / notify 1 / fence 1
    I32AtomicLoad(ma) => Some(AtomicLoad(@ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicLoad(ma) => Some(AtomicLoad(@ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicLoad8U(ma) => Some(AtomicLoad(@ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicLoad16U(ma) => Some(AtomicLoad(@ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicLoad8U(ma) => Some(AtomicLoad(@ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicLoad16U(ma) => Some(AtomicLoad(@ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicLoad32U(ma) => Some(AtomicLoad(@ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicStore(ma) => Some(AtomicStore(@ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicStore(ma) => Some(AtomicStore(@ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicStore8(ma) => Some(AtomicStore(@ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicStore16(ma) =>
      Some(AtomicStore(@ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicStore8(ma) => Some(AtomicStore(@ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicStore16(ma) =>
      Some(AtomicStore(@ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicStore32(ma) =>
      Some(AtomicStore(@ssa.AtomicI64_32U, ssa_memarg(ma)))
    MemoryAtomicNotify(ma) => Some(AtomicNotify(ssa_memarg(ma)))
    MemoryAtomicWait32(ma) => Some(AtomicWait(@ssa.Wait32, ssa_memarg(ma)))
    MemoryAtomicWait64(ma) => Some(AtomicWait(@ssa.Wait64, ssa_memarg(ma)))
    AtomicFence => Some(AtomicFence)
    // - atomic RMW add/sub/and/or/xor/xchg（6 演算 × 7 形状 = 42 命令）
    I32AtomicRmwAdd(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwAdd(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8AddU(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16AddU(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8AddU(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16AddU(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32AddU(ma) =>
      Some(AtomicRmw(@ssa.RmwAdd, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicRmwSub(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwSub(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8SubU(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16SubU(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8SubU(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16SubU(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32SubU(ma) =>
      Some(AtomicRmw(@ssa.RmwSub, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicRmwAnd(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwAnd(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8AndU(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16AndU(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8AndU(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16AndU(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32AndU(ma) =>
      Some(AtomicRmw(@ssa.RmwAnd, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicRmwOr(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwOr(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8OrU(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16OrU(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8OrU(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16OrU(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32OrU(ma) =>
      Some(AtomicRmw(@ssa.RmwOr, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicRmwXor(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwXor(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8XorU(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16XorU(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8XorU(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16XorU(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32XorU(ma) =>
      Some(AtomicRmw(@ssa.RmwXor, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    I32AtomicRmwXchg(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwXchg(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8XchgU(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16XchgU(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8XchgU(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16XchgU(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32XchgU(ma) =>
      Some(AtomicRmw(@ssa.RmwXchg, @ssa.AtomicI64_32U, ssa_memarg(ma)))
    // - atomic cmpxchg（7 命令）
    I32AtomicRmwCmpxchg(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI32, ssa_memarg(ma)))
    I64AtomicRmwCmpxchg(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI64, ssa_memarg(ma)))
    I32AtomicRmw8CmpxchgU(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI32_8U, ssa_memarg(ma)))
    I32AtomicRmw16CmpxchgU(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI32_16U, ssa_memarg(ma)))
    I64AtomicRmw8CmpxchgU(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI64_8U, ssa_memarg(ma)))
    I64AtomicRmw16CmpxchgU(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI64_16U, ssa_memarg(ma)))
    I64AtomicRmw32CmpxchgU(ma) =>
      Some(AtomicCmpxchg(@ssa.AtomicI64_32U, ssa_memarg(ma)))
    _ => None
  }
}

///|
/// Phase 4 で SSI 構築できる命令か（構造命令と `br` 系は除く）。
/// `local.get` / `local.set` / `local.tee` は全 local（可変・不変）を許すが、
/// 範囲外の local 添字は不正 Wasm なので事前判定で不適格にする。
/// `select` は typed select（`Select(Some(types))`）も同じ演算として扱う
/// （型は Builder がオペランドから解決して検査する）。
/// 構造命令（`Block`/`Loop`/`If`/`Br`/`BrIf`/`BrTable`）は適格性走査の
/// 到達性判定と一緒に扱うため、この関数には含めない。
///
/// Phase 7-memory-1 の load/store は `SsaLeaf` に載るためここでは true に
/// なるが、memory 0 などのモジュール条件は `ssa_instr_reason` が先に判定する
/// （この関数を直接 load/store に使うと memory ゲートを飛ばすので注意）。
fn ssa_instruction_supported(instr : Instr, num_locals : Int32) -> Bool {
  let local_ok = fn(idx : Int32) { idx >= 0 && idx < num_locals }
  match instr {
    Nop | Unreachable | Return | Select(_) | Drop => true
    LocalGet(idx) | LocalSet(idx) | LocalTee(idx) => local_ok(idx)
    I32Const(_) | I64Const(_) => true
    // Phase 6: 浮動小数点定数。IR にはビットで入れる（NaN payload・-0.0 保持）。
    F32Const(_) | F64Const(_) => true
    // SIMD（0xFD）。S2 は v128.const / v128.xor に整数 lane 23 命令を加える。
    // v128 は S2 から引数・戻り・local に使える（lower は internal 側）。
    V128Const(_, _)
    | V128Xor
    | V128ExtractLane(_, _)
    | V128ReplaceLane(_, _)
    | V128Splat(_)
    | V128Bitmask(_)
    | V128AllTrue(_)
    | V128AnyTrue => true
    _ =>
      match SsaLeaf::of(instr) {
        Some(_) => true
        None => false
      }
  }
}

///|
/// Phase 7-memory-1 のモジュール条件（memory 0 の 32-bit のみ）。
/// 不適格なら理由キーを返す。理由キーは命令 index を付けないモジュール
/// レベルの性質なので、`multi-memory` / `memory64` / `memory-absent` を
/// そのまま統計・strict エラーに出す。
///
/// メモリ数は **定義メモリ + import メモリ** で数える（import メモリも
/// Legacy と同じく `rt.mem` として生成される）。import だけのモジュールを
/// `memory-absent` と誤判定しない。
fn ssa_memory_gate(m : WasmModule) -> String? {
  let mut count = m.memories.length()
  for imp in m.imports {
    match imp.desc {
      Memory(_) => count += 1
      _ => ()
    }
  }
  if count > 1 {
    return Some("multi-memory")
  }
  for imp in m.imports {
    match imp.desc {
      Memory(lim) => if lim.is_memory64 { return Some("memory64") }
      _ => ()
    }
  }
  for mem in m.memories {
    if mem.is_memory64 {
      return Some("memory64")
    }
  }
  if count == 0 {
    // Wasm としては不正（memory 無しの load/store）だが、decoder は受理する。
    // Legacy のゼロページ OOB に合わせず、SSA では明確に不適格にする（O7）。
    return Some("memory-absent")
  }
  None
}

///|
/// global 索引（imported global を先頭に定義 global を続けた通し番号）の
/// モジュール情報。imported / 定義の両方を SSA 適格とし、可変性は
/// `global.set` の検査に使う。
priv struct SsaGlobalInfo {
  val_type : ValType
  is_mut : Bool
}

///|
/// global 索引から型・可変性・imported かを引く。範囲外は None（不正 Wasm）。
/// `m.imports` の Global は定義順に global 索引の先頭を占める（Wasm の
/// 索引空間は imported global → 定義 global の順）。
fn ssa_global_info(m : WasmModule, gidx : Int32) -> SsaGlobalInfo? {
  if gidx < 0 {
    return None
  }
  let mut next = 0
  for imp in m.imports {
    match imp.desc {
      Global(vt, is_mut) => {
        if next == gidx {
          return Some({ val_type: vt, is_mut, })
        }
        next += 1
      }
      _ => ()
    }
  }
  let def_idx = gidx - next
  if def_idx >= 0 && def_idx < m.globals.length() {
    let g = m.globals[def_idx]
    Some({ val_type: g.val_type, is_mut: g.is_mut, })
  } else {
    None
  }
}

///|
/// global の値型が SSA global として扱える型か（設計 §4.3 の型付き global
/// op と同じく i32/i64/f32/f64/v128 のみ。参照型 global は Legacy へ回す）。
fn ssa_global_type_ok(vt : ValType) -> Bool {
  match vt {
    I32 | I64 | F32 | F64 | V128 | FuncRef | ExternRef => true
  }
}

///|
/// `global.get` / `global.set` 1 命令分の不適格理由。適格なら None。
/// - 範囲外: `<mnemonic>@<instr_index>`（他の不正 Wasm と同じ扱い）
/// - imported global: `global-import`（Legacy へフォールバック）
/// - 参照型 global: `global-type:<name>`（Legacy へフォールバック）
/// - immutable への `global.set`: `global-immutable-set:<gidx>`
///   （不正 Wasm。`emit_function` が strict/非 strict を問わず明示エラーにする）
fn ssa_global_access_reason(
  m : WasmModule,
  gidx : Int32,
  is_set : Bool,
  idx : Int32,
) -> String? {
  match ssa_global_info(m, gidx) {
    None =>
      Some(
        (if is_set { "global.set" } else { "global.get" }) +
        "@" +
        idx.to_string(),
      )
    Some(info) =>
      if !ssa_global_type_ok(info.val_type) {
        Some("global-type:" + ssa_type_name(info.val_type))
      } else if is_set && !info.is_mut {
        Some("global-immutable-set:" + gidx.to_string())
      } else {
        None
      }
  }
}

///|
/// 関数型の引数・戻り値を SSA の型配列へ写す（Phase 7-call / Phase 7-indirect の
/// Builder 写像と `ssa_call_reason` が共有する）。
fn ssa_func_type_stypes(
  ft : FuncType,
) -> (Array[@ssa.SType], Array[@ssa.SType]) {
  let params : Array[@ssa.SType] = []
  for p in ft.params {
    params.push(ssa_type(p))
  }
  let results : Array[@ssa.SType] = []
  for r in ft.results {
    results.push(ssa_type(r))
  }
  (params, results)
}

///|
/// Phase 7-call: 直接 `call $f` 1 命令分の不適格理由。適格なら None。
/// - 範囲外 index（不正 Wasm）・DCE 済み関数: `call@<instr_index>`
/// - imported 関数: `call-import`（Legacy へフォールバック。SIMD 文脈では
///   `emit_function` が非 strict でも明示エラーにする）
/// - 範囲外・DCE 済み以外の理由はない（参照型・imported 関数・多値結果は
///   Phase 7 で適格）。
fn ssa_call_reason(
  plan : ModulePlan,
  fidx : Int32,
  idx : Int32,
  allow_dropped : Bool,
) -> String? {
  if fidx < 0 || fidx >= plan.funcs.length() {
    return Some("call@" + idx.to_string())
  }
  let fp = plan.funcs[fidx]
  if !allow_dropped && fp.slot_in_sig < 0 {
    return Some("call@" + idx.to_string())
  }
  None
}

///|
/// Phase 7-ref/table: テーブル索引が範囲内で要素型が funcref なら true。
/// `plan.table_types` は imported table → 定義 table の順で全テーブルを持つ。
fn ssa_table_is_funcref(plan : ModulePlan, tableidx : Int32) -> Bool {
  tableidx >= 0 &&
  tableidx.to_int() < plan.table_types.length() &&
  plan.table_types[tableidx.to_int()] == FuncRef
}

///|
/// Phase 7-ref/table: table 索引の要素型を ValType で返す（範囲外は None）。
fn ssa_table_type_at(plan : ModulePlan, tableidx : Int32) -> ValType? {
  if tableidx < 0 || tableidx.to_int() >= plan.table_types.length() {
    None
  } else {
    Some(plan.table_types[tableidx.to_int()])
  }
}

///|
/// Phase 7-indirect: `call_indirect` の canonical signature を解決する。
/// `typeidx` が `m.types` の範囲で `plan.type_to_sig` が valid な sig_id を指し、
/// `plan.canonical_sigs` に存在すれば `(sig_id, canonical FuncType)`。不正
/// （範囲外・canonical sig 欠落）は None。
fn ssa_call_indirect_sig(
  m : WasmModule,
  plan : ModulePlan,
  typeidx : Int32,
) -> (Int32, FuncType)? {
  if typeidx < 0 || typeidx.to_int() >= m.types.length() {
    return None
  }
  let ti = typeidx.to_int()
  if ti >= plan.type_to_sig.length() {
    return None
  }
  let sid = plan.type_to_sig[ti]
  if sid < 0 || sid.to_int() >= plan.canonical_sigs.length() {
    return None
  }
  Some((sid, plan.canonical_sigs[sid.to_int()]))
}

///|
/// Phase 7-indirect: `call_indirect` 1 命令分の不適格理由。適格なら None。
/// - table/type 索引の範囲外・canonical sig 欠落（不正 Wasm）:
///   `call_indirect@<instr_index>`
/// - imported table: `call_indirect-table-import`（Legacy へフォールバック）
/// - funcref 以外の table: `call_indirect-table-type:<name>`（Legacy へフォールバック）
/// - 不正な table/type 以外の理由はない（参照型・imported table・多値結果は
///   Phase 7 で適格）。
fn ssa_call_indirect_reason(
  m : WasmModule,
  plan : ModulePlan,
  typeidx : Int32,
  tableidx : Int32,
  idx : Int32,
) -> String? {
  let invalid = Some("call_indirect@" + idx.to_string())
  match ssa_table_type_at(plan, tableidx) {
    None => return invalid
    Some(et) =>
      if et != FuncRef {
        return Some("call_indirect-table-type:" + ssa_type_name(et))
      }
  }
  match ssa_call_indirect_sig(m, plan, typeidx) {
    None => invalid
    Some(_) => None
  }
}

///|
/// Phase 7-bulk: memory 0 固定のゲート。モジュール条件（`ssa_memory_gate`）に
/// 加え、命令の memidx が 0 以外なら `multi-memory` として不適格にする。
fn ssa_bulk_memory_gate(m : WasmModule, memidx : Int32) -> String? {
  match ssa_memory_gate(m) {
    Some(r) => Some(r)
    None => if memidx != 0 { Some("multi-memory") } else { None }
  }
}

///|
/// Phase 7-bulk: bulk memory 索引の範囲検査（不正 Wasm は理由付きで不適格）。
fn ssa_bulk_index_reason(
  m : WasmModule,
  data_idx : Int32,
  idx : Int32,
) -> String? {
  if data_idx < 0 || data_idx.to_int() >= m.datas.length() {
    Some("<bulk>@" + idx.to_string())
  } else {
    None
  }
}

///|
/// Phase 7-ref/table: table 索引 1 個の不適格理由。範囲外は `<what>@<idx>`、
/// 要素型が参照型でない場合は `table-type:<name>`。
fn ssa_table_access_reason(
  plan : ModulePlan,
  tidx : Int32,
  what : String,
  idx : Int32,
) -> String? {
  match ssa_table_type_at(plan, tidx) {
    None => Some(what + "@" + idx.to_string())
    Some(et) =>
      if et == FuncRef || et == ExternRef {
        None
      } else {
        Some("table-type:" + ssa_type_name(et))
      }
  }
}

///|
/// 適格性走査 1 命令分の不適格理由。適格なら None。
/// - load/store: `multi-memory` / `memory64` / `memory-absent`
/// - global.get/set: `global-import` / `global-type:<name>` /
///   `global-immutable-set:<gidx>` / `<mnemonic>@<instr_index>`
/// - call: `call@<instr_index>`
/// - call_indirect: `call_indirect@<instr_index>` / `call_indirect-table-import` /
///   `call_indirect-table-type:<name>`
/// - その他: `<wasm mnemonic>@<instr_index>`
fn ssa_instr_reason(
  m : WasmModule,
  plan : ModulePlan,
  instr : Instr,
  num_locals : Int32,
  idx : Int32,
  allow_dropped : Bool,
) -> String? {
  match SsaLeaf::of(instr) {
    Some(Call(fidx)) => ssa_call_reason(plan, fidx, idx, allow_dropped)
    Some(CallIndirect(typeidx, tableidx)) =>
      ssa_call_indirect_reason(m, plan, typeidx, tableidx, idx)
    Some(Load(_, _))
    | Some(Store(_, _))
    | Some(LoadLane(_, _, _))
    | Some(StoreLane(_, _, _)) => ssa_memory_gate(m)
    // Phase 8: atomic 命令は memory 0（32-bit）を要求する。threads 仕様の
    // 検証規則は shared かどうかを検証条件にしない（atomic は shared /
    // unshared の両方で有効。wait は unshared で実行時に trap する仕様だが、
    // 既存 Legacy runtime は単一スレッド近似で shared を検査しないため、SSA
    // も同じ Runtime メソッドを呼んで Legacy と挙動を一致させる。Q3/Q17）。
    // atomic.fence は memory を必要としない（memory 無しでも適格）。
    Some(AtomicLoad(_, _))
    | Some(AtomicStore(_, _))
    | Some(AtomicRmw(_, _, _))
    | Some(AtomicCmpxchg(_, _))
    | Some(AtomicWait(_, _))
    | Some(AtomicNotify(_)) => ssa_memory_gate(m)
    Some(AtomicFence) => None
    Some(GetGlobal(gidx)) => ssa_global_access_reason(m, gidx, false, idx)
    Some(SetGlobal(gidx)) => ssa_global_access_reason(m, gidx, true, idx)
    Some(MemorySize(memidx))
    | Some(MemoryGrow(memidx))
    | Some(MemoryFill(memidx)) => ssa_bulk_memory_gate(m, memidx)
    Some(MemoryCopy(dst_mem, src_mem)) =>
      match ssa_bulk_memory_gate(m, dst_mem) {
        Some(r) => Some(r)
        None => ssa_bulk_memory_gate(m, src_mem)
      }
    Some(MemoryInit(data_idx, memidx)) =>
      match ssa_bulk_memory_gate(m, memidx) {
        Some(r) => Some(r)
        None =>
          match ssa_bulk_index_reason(m, data_idx, idx) {
            Some(_) => Some("memory.init@" + idx.to_string())
            None => None
          }
      }
    Some(DataDrop(data_idx)) =>
      match ssa_bulk_index_reason(m, data_idx, idx) {
        Some(_) => Some("data.drop@" + idx.to_string())
        None => None
      }
    Some(RefFunc(fidx)) =>
      if fidx < 0 || fidx >= plan.funcs.length() {
        Some("ref.func@" + idx.to_string())
      } else {
        None
      }
    Some(TableGet(tidx)) =>
      ssa_table_access_reason(plan, tidx, "table.get", idx)
    Some(TableSet(tidx)) =>
      ssa_table_access_reason(plan, tidx, "table.set", idx)
    Some(TableSize(tidx)) =>
      ssa_table_access_reason(plan, tidx, "table.size", idx)
    Some(TableGrow(tidx)) =>
      ssa_table_access_reason(plan, tidx, "table.grow", idx)
    Some(TableFill(tidx)) =>
      ssa_table_access_reason(plan, tidx, "table.fill", idx)
    Some(TableCopy(dst_tidx, src_tidx)) =>
      match ssa_table_access_reason(plan, dst_tidx, "table.copy", idx) {
        Some(r) => Some(r)
        None =>
          match ssa_table_access_reason(plan, src_tidx, "table.copy", idx) {
            Some(r) => Some(r)
            None => None
          }
      }
    Some(TableInit(eidx, tidx)) =>
      if eidx < 0 || eidx.to_int() >= m.elems.length() {
        Some("table.init@" + idx.to_string())
      } else {
        ssa_table_access_reason(plan, tidx, "table.init", idx)
      }
    Some(ElemDrop(eidx)) =>
      if eidx < 0 || eidx.to_int() >= m.elems.length() {
        Some("elem.drop@" + idx.to_string())
      } else {
        None
      }
    Some(_) => None
    None =>
      if ssa_instruction_supported(instr, num_locals) {
        None
      } else {
        Some(instr_mnemonic(instr) + "@" + idx.to_string())
      }
  }
}

///|
/// SIMD 命令（0xFD 由来）の mnemonic。SIMD 以外は None。
/// S1 の 3 命令に S2 の整数 lane 23 命令、S3a の `v128.load`/`v128.store`、
/// S3b のメモリ残り 20 命令、S4a の論理・bitselect・shuffle/swizzle 7 命令、
/// S4b の i8x16 整数演算 17 命令、S4c の整数比較 36 命令、S4d の i16x8
/// 整数演算 18 命令、S4e の i32x4 整数演算 12 命令と i64x2 整数演算 8 命令、
/// S4f の narrow 4・extend 12・extmul 12・extadd_pairwise 4・dot 1 命令、
/// S5a の f32x4 / f64x2 浮動小数点 36 命令（splat 2・lane 4・丸め 8・演算 22）、
/// S5b の浮動小数点比較 12 命令と変換 10 命令を加えた（236/236。
/// `instr_mnemonic` が wasm の命令名と 1 対 1 の正）。
fn ssa_simd_mnemonic(instr : Instr) -> String? {
  match instr {
    V128Const(_, _)
    | V128Xor
    | V128ExtractLane(_, _)
    | V128ReplaceLane(_, _)
    | V128Splat(_)
    | V128Bitmask(_)
    | V128AllTrue(_)
    | V128AnyTrue
    | V128Load(_)
    | V128Store(_)
    | V128LoadExtend(_, _)
    | V128LoadSplat(_, _)
    | V128LoadZero(_, _)
    | V128LoadLane(_, _, _)
    | V128StoreLane(_, _, _)
    | V128Not
    | V128And
    | V128AndNot
    | V128Or
    | V128Bitselect
    | I8x16Shuffle(_)
    | I8x16Swizzle
    | I8x16Unary(_)
    | I8x16Bin(_)
    | I8x16Shift(_)
    | I16x8Unary(_)
    | I16x8Bin(_)
    | I16x8Shift(_)
    | I32x4Unary(_)
    | I32x4Bin(_)
    | I32x4Shift(_)
    | I64x2Unary(_)
    | I64x2Bin(_)
    | I64x2Shift(_)
    | V128Cmp(_)
    | V128Narrow(_)
    | V128Extend(_)
    | V128ExtMul(_)
    | V128ExtAddPairwise(_)
    | V128DotI16x8S
    | V128SplatF(_)
    | V128ExtractLaneF(_, _)
    | V128ReplaceLaneF(_, _)
    | V128FloatUn(_, _)
    | V128FloatBin(_, _)
    | V128FloatCmp(_, _)
    | V128Convert(_) => Some(instr_mnemonic(instr))
    _ => None
  }
}

///|
/// 命令列に含まれる最初の SIMD 命令の mnemonic（ブロック本体も深さ優先で探索し、
/// 到達不能コードも含める）。Legacy の明示エラーと、SSA でフォールバックを
/// 禁止する関数の判定に使う。
fn ssa_find_simd_mnemonic(instrs : Array[Instr]) -> String? {
  let stack : Array[(Array[Instr], Int32)] = [(instrs, 0)]
  while stack.length() > 0 {
    let top = stack.length() - 1
    let (cur, idx) = stack[top]
    if idx >= cur.length() {
      let _ = stack.pop()
      continue
    }
    stack[top] = (cur, idx + 1)
    let instr = cur[idx]
    match ssa_simd_mnemonic(instr) {
      Some(op) => return Some(op)
      None =>
        match instr {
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
  None
}

///|
/// Wasm のブロック型を SSI の (params, results) へ解決する。
///
/// `TypeIdx` はモジュールの型表（関数型）を引く。多値ブロック型は
/// その関数型の params/results がそのままブロックの引数・結果になる。
/// 範囲外の type index は不正 Wasm なので Err（適格性では理由、構築では
/// BuildError として表面化する）。
fn ssa_blocktype_shape(
  m : WasmModule,
  bt : BlockType,
) -> Result[(Array[@ssa.SType], Array[@ssa.SType]), String] {
  match bt {
    Empty => Ok(([], []))
    Val(vt) => Ok(([], [ssa_type(vt)]))
    TypeIdx(idx) =>
      if idx < 0 || idx.to_int() >= m.types.length() {
        Err("block-type-index:\{idx}")
      } else {
        let ft = m.types[idx.to_int()]
        let params : Array[@ssa.SType] = []
        for p in ft.params {
          params.push(ssa_type(p))
        }
        let results : Array[@ssa.SType] = []
        for r in ft.results {
          results.push(ssa_type(r))
        }
        Ok((params, results))
      }
  }
}

///|
/// 現行 lower が扱える値型か。Phase 6 は宣言 local 型・関数型と同じく
/// i32/i64/f32/f64 を許可し、S4 準備で v128 の block/loop/if 領域値も許可する
/// （lower の型付き結果 slot は S2 で V128 対応済み、Phase 14 で参照型
/// funcref/externref も許可した）。
fn ssa_region_type_ok(ty : @ssa.SType) -> Bool {
  match ty {
    I32 | I64 | F32 | F64 | V128 | FuncRef | ExternRef => true
  }
}

///|
/// ブロック型に lower 未対応の値型が含まれる場合の理由キー。
/// 到達不能だけのブロックでも型付き slot の lower が必要になるため、
/// 関数シグネチャ・宣言 local と同じ `type:<name>` のゲートを掛ける
/// （Phase 6 で f32/f64、Phase 14 で参照型の領域値も lower できる）。
fn ssa_blocktype_reason(
  shape : (Array[@ssa.SType], Array[@ssa.SType]),
) -> String? {
  let (params, results) = shape
  for ty in params {
    if !ssa_region_type_ok(ty) {
      return Some("type:" + ssa_stype_name(ty))
    }
  }
  for ty in results {
    if !ssa_region_type_ok(ty) {
      return Some("type:" + ssa_stype_name(ty))
    }
  }
  None
}

///|
/// 構造化制御の到達性走査で使う領域種別。
/// 自己ラベル分岐が「正常出口」になるかが Block/If と Loop で異なる。
priv enum SsaScanKind {
  SsaScanBlock
  SsaScanIf
  SsaScanLoop
}

///|
/// 適格性走査の状態。`kinds`/`exits` は現在開いている領域のスタックで、
/// `exits[i]` は「その領域（Block/If）への分岐が 1 つ以上あった」ことを表す。
/// `next_idx` は AST の深さ優先通し位置（block/loop/if 自身を 1 個と数え、
/// Wasm AST に存在しない end は数えない）。`reason` は最初の不適格理由。
priv struct SsaScan {
  mut next_idx : Int32
  mut reason : String?
  kinds : Array[SsaScanKind]
  exits : Array[Bool]
  allow_dropped : Bool
}

///|
fn SsaScan::new(allow_dropped : Bool) -> SsaScan {
  { next_idx: 0, reason: None, kinds: [], exits: [], allow_dropped, }
}

///|
fn SsaScan::set_reason(self : SsaScan, key : String) -> Unit {
  if self.reason is None {
    self.reason = Some(key)
  }
}

///|
/// 分岐深さ `depth` のターゲットに「正常出口」フラグを立てる。
/// 関数ラベル（depth == 領域数）・不正深さはここでは何もしない
/// （関数ラベルは親の後続を持たず、不正 Wasm は Builder がエラーにする）。
/// Loop 自己ラベルは continue であり正常出口ではない。
fn SsaScan::mark_branch_exit(self : SsaScan, depth : Int32) -> Unit {
  let n = self.kinds.length()
  if depth < 0 || depth.to_int() >= n {
    return
  }
  let pos = n - 1 - depth.to_int()
  match self.kinds[pos] {
    SsaScanBlock | SsaScanIf => self.exits[pos] = true
    SsaScanLoop => ()
  }
}

///|
/// 現在の領域を閉じ、その領域への分岐（正常出口）があったかを返す。
fn SsaScan::close_region(self : SsaScan) -> Bool {
  let _ = self.kinds.pop()
  match self.exits.pop() {
    Some(b) => b
    None => false
  }
}

///|
priv enum ScanFrameKind {
  ScanRoot
  ScanBlock
  ScanLoop
  ScanIfThen(Array[Instr])
  ScanIfElse(Bool)
  ScanTryBody(Array[LegacyCatch], Int32)
  ScanTryCatch(Array[LegacyCatch], Int32, Bool, Int32)
}

///|
priv struct ScanFrame {
  instrs : Array[Instr]
  mut idx : Int32
  mut reachable : Bool
  kind : ScanFrameKind
}

///|
fn SsaScan::validate_catch_tag(
  self : SsaScan,
  m : WasmModule,
  c : LegacyCatch,
  idx : Int32,
) -> Unit {
  match c.tag {
    Some(tag) =>
      if tag < 0 || tag >= m.tags.length() {
        self.set_reason("catch-invalid-tag@\{idx}")
      } else {
        let tidx = m.tags[tag]
        for vt in m.types[tidx].params {
          match vt {
            I32 | I64 | F32 | F64 => ()
            _ => self.set_reason("catch-nonnumeric-payload@\{idx}")
          }
        }
      }
    None => ()
  }
}

///|
/// 命令列を深さ優先で反復走査し、終端まで到達可能（fallthrough する）なら true。
/// 到達不能になった時点で残りは走査しない（設計 §5.5）。構造命令は
/// 子領域の走査結果と分岐先フラグから親の後続への到達性を決める:
/// - Block: 子が fallthrough するか、Block 自身への br があれば到達可能
/// - Loop: 子が fallthrough する場合のみ到達可能（self br は continue）
/// - If: then/else のいずれかが fallthrough、または If 自身への br があれば到達可能
fn SsaScan::scan_instrs(
  self : SsaScan,
  m : WasmModule,
  plan : ModulePlan,
  instrs : Array[Instr],
  num_locals : Int32,
) -> Bool {
  let frames : Array[ScanFrame] = [
    { instrs, idx: 0, reachable: true, kind: ScanRoot, },
  ]
  while frames.length() > 0 {
    let top = frames.length() - 1
    let frame = frames[top]
    if !frame.reachable ||
      self.reason is Some(_) ||
      frame.idx >= frame.instrs.length() {
      let done = frames.pop().unwrap()
      let falls = done.reachable
      match done.kind {
        ScanRoot => return falls
        ScanBlock => {
          let exit = self.close_region()
          frames[frames.length() - 1].reachable = falls || exit
        }
        ScanLoop => {
          let _ = self.close_region()
          frames[frames.length() - 1].reachable = falls
        }
        ScanIfThen(else_b) =>
          frames.push({
            instrs: else_b,
            idx: 0,
            reachable: true,
            kind: ScanIfElse(falls),
          })
        ScanIfElse(then_falls) => {
          let exit = self.close_region()
          frames[frames.length() - 1].reachable = then_falls || falls || exit
        }
        ScanTryBody(catches, instr_idx) =>
          if catches.is_empty() {
            let exited = self.close_region()
            frames[frames.length() - 1].reachable = falls || exited
          } else {
            self.validate_catch_tag(m, catches[0], instr_idx)
            frames.push({
              instrs: catches[0].body,
              idx: 0,
              reachable: true,
              kind: ScanTryCatch(catches, 1, falls, instr_idx),
            })
          }
        ScanTryCatch(catches, next_ci, any_fall, instr_idx) => {
          let any_fall2 = any_fall || falls
          if next_ci < catches.length() {
            self.validate_catch_tag(m, catches[next_ci], instr_idx)
            frames.push({
              instrs: catches[next_ci].body,
              idx: 0,
              reachable: true,
              kind: ScanTryCatch(catches, next_ci + 1, any_fall2, instr_idx),
            })
          } else {
            let exited = self.close_region()
            frames[frames.length() - 1].reachable = any_fall2 || exited
          }
        }
      }
      continue
    }
    let instr = frame.instrs[frame.idx]
    frame.idx += 1
    let idx = self.next_idx
    self.next_idx += 1
    match instr {
      Block(bt, body) =>
        match ssa_blocktype_shape(m, bt) {
          Err(key) => {
            self.set_reason(key + "@" + idx.to_string())
            frame.reachable = false
          }
          Ok(shape) =>
            match ssa_blocktype_reason(shape) {
              Some(key) => {
                self.set_reason(key)
                frame.reachable = false
              }
              None => {
                self.kinds.push(SsaScanBlock)
                self.exits.push(false)
                frames.push({
                  instrs: body,
                  idx: 0,
                  reachable: true,
                  kind: ScanBlock,
                })
              }
            }
        }
      Loop(bt, body) =>
        match ssa_blocktype_shape(m, bt) {
          Err(key) => {
            self.set_reason(key + "@" + idx.to_string())
            frame.reachable = false
          }
          Ok(shape) =>
            match ssa_blocktype_reason(shape) {
              Some(key) => {
                self.set_reason(key)
                frame.reachable = false
              }
              None => {
                self.kinds.push(SsaScanLoop)
                self.exits.push(false)
                frames.push({
                  instrs: body,
                  idx: 0,
                  reachable: true,
                  kind: ScanLoop,
                })
              }
            }
        }
      If(bt, then_b, else_b) =>
        match ssa_blocktype_shape(m, bt) {
          Err(key) => {
            self.set_reason(key + "@" + idx.to_string())
            frame.reachable = false
          }
          Ok(shape) =>
            match ssa_blocktype_reason(shape) {
              Some(key) => {
                self.set_reason(key)
                frame.reachable = false
              }
              None => {
                self.kinds.push(SsaScanIf)
                self.exits.push(false)
                frames.push({
                  instrs: then_b,
                  idx: 0,
                  reachable: true,
                  kind: ScanIfThen(else_b),
                })
              }
            }
        }
      LegacyTry(bt, body, catches, _delegate) =>
        match ssa_blocktype_shape(m, bt) {
          Err(r) => {
            self.set_reason(r)
            frame.reachable = false
          }
          Ok(shape) =>
            match ssa_blocktype_reason(shape) {
              Some(r) => {
                self.set_reason(r)
                frame.reachable = false
              }
              None => {
                self.kinds.push(SsaScanBlock)
                self.exits.push(false)
                frames.push({
                  instrs: body,
                  idx: 0,
                  reachable: true,
                  kind: ScanTryBody(catches, idx),
                })
              }
            }
        }
      Throw(tag) => {
        if tag < 0 || tag >= m.tags.length() {
          self.set_reason("throw-invalid-tag@\{idx}")
        } else {
          let tidx = m.tags[tag]
          for vt in m.types[tidx].params {
            match vt {
              I32 | I64 | F32 | F64 => ()
              _ => self.set_reason("throw-nonnumeric-payload@\{idx}")
            }
          }
        }
        frame.reachable = false
      }
      Rethrow(_) => frame.reachable = false
      Br(depth) => {
        self.mark_branch_exit(depth)
        frame.reachable = false
      }
      BrIf(depth) => self.mark_branch_exit(depth)
      BrTable(targets, default) => {
        self.mark_branch_exit(default)
        for t in targets {
          self.mark_branch_exit(t)
        }
        frame.reachable = false
      }
      Unreachable => frame.reachable = false
      Return => frame.reachable = false
      _ =>
        match
          ssa_instr_reason(m, plan, instr, num_locals, idx, self.allow_dropped) {
          Some(key) => self.set_reason(key)
          None => ()
        }
    }
  }
  false
}

///|
/// Phase 4 の関数適格性を判定し、不適格なら理由キーを返す（設計 §9.2）。
///
/// 検査順は (a) シグネチャ型、(b) local 宣言型、
/// (c) 命令ホワイトリストと構造命令のブロック型。
/// Phase 4 では i32/i64 の全算術と `i64.const` をホワイトリストへ加え、
/// Phase 2a の `mutable-local` 拒否・Phase 2a/3 の命令ゲートは撤廃した。
/// S2 では v128、Phase 7 では参照型・多値結果も引数・戻り値・宣言 local に使える。
/// 理由キーは `"<mnemonic>@<instr_index>"` / `"multi-memory"` / `"memory64"` /
/// `"memory-absent"`。load/store は memory 0 の 32-bit のみ適格で、
/// multi-memory・memory64・memory 無しは命令 index を付けない理由キーにする。
/// `<instr_index>` は AST の深さ優先通し位置（block/loop/if 自身を 1 個と数える）。
fn ssa_eligibility_reason(
  m : WasmModule,
  plan : ModulePlan,
  ft : FuncType,
  fb : FuncBody,
  allow_dropped : Bool,
) -> String? {
  let num_locals = ft.params.length() + fb.locals.length()
  let scan = SsaScan::new(allow_dropped)
  let _ = scan.scan_instrs(m, plan, fb.body, num_locals)
  scan.reason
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
/// ブロック型を構築用に解決する。不正な type index は BuildError
/// （E_SSA_BUILD_BAD_REGION）として表面化する。
fn ssa_blocktype_build(
  m : WasmModule,
  bt : BlockType,
) -> (Array[@ssa.SType], Array[@ssa.SType]) raise @ssa.BuildError {
  match ssa_blocktype_shape(m, bt) {
    Ok(shape) => shape
    Err(key) =>
      raise @ssa.BuildError(
        @ssa.BuildErrorKind::BadRegion,
        "invalid block type: \{key}",
      )
  }
}

///|
/// Phase 4 の leaf 演算（二項・単項・比較）を Builder へ配線する。
/// leaf 演算なら true、対象外（構造・制御・local・定数など）なら false を返す。
/// 統計キーは wasm mnemonic（例 `i32.sub`, `i64.clz`, `i32.lt_s`）。
/// Phase 7-global の `global.get` / `global.set` はモジュールの global 型を
/// 解決して型付き Builder API（`global_get(gidx, ty)` / `global_set(gidx, ty)`）
/// へ写す。
/// Phase 7-indirect の `call_indirect` は `ModulePlan` から canonical sig の
/// `sig_id` と型列を解決し、`call_indirect(tableidx, typeidx, sig_id, params,
/// results)` へ写す。不適格（table/type の範囲・funcref・imported table・
/// 未対応型・多値結果）は `ssa_instr_reason` が先に弾く。
fn ssa_emit_leaf(
  m : WasmModule,
  plan : ModulePlan,
  b : @ssa.Builder,
  instr : Instr,
  stats : SsaBuildStats,
) -> Bool raise @ssa.BuildError {
  match SsaLeaf::of(instr) {
    Some(Bin(op)) => {
      b.bin(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(Un(op)) => {
      b.un(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(Cmp(op)) => {
      b.cmp(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // Phase 7-memory-1: load の out は Builder が push する（root では捨ててよい）。
    Some(Load(kind, ma)) => {
      let _ = b.load(kind, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // store は addr→val の順でスタックを消費する（Builder が val を先に pop）。
    Some(Store(kind, ma)) => {
      b.store(kind, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S3b: lane load は addr→vec の順でスタックを消費し、結果 v128 を
    // push する（root では捨ててよい）。lane store は addr→vec を消費する。
    Some(LoadLane(kind, ma, lane)) => {
      let _ = b.load_lane(kind, ma, lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(StoreLane(kind, ma, lane)) => {
      b.store_lane(kind, ma, lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // Phase 8: atomic 命令（67 命令）。Builder が Wasm のスタック順に
    // オペランドを pop して結果を push する（root では結果を捨ててよい。
    // 未使用結果でも trap/順序は lower が保持する）。統計キーは wasm
    // mnemonic で、SIMD 命令とは別の名前空間で個別に集計される。
    Some(AtomicLoad(shape, ma)) => {
      let _ = b.atomic_load(shape, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicStore(shape, ma)) => {
      b.atomic_store(shape, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicRmw(op, shape, ma)) => {
      let _ = b.atomic_rmw(op, shape, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicCmpxchg(shape, ma)) => {
      let _ = b.atomic_cmpxchg(shape, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicWait(kind, ma)) => {
      let _ = b.atomic_wait(kind, ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicNotify(ma)) => {
      let _ = b.atomic_notify(ma)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(AtomicFence) => {
      b.atomic_fence()
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4a: 3 入力 bitselect はスタック a, b, mask（mask が上）を消費し、
    // shuffle は a, b（b が上）と 16 lane 即値を消費して v128 を push する。
    Some(Bitselect) => {
      b.bitselect()
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(Shuffle(lanes)) => {
      b.shuffle(lanes)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4b: shift はスタック [vec, i32]（i32 が上）を消費して v128 を push
    // する。Builder が shift を先に pop し、施す shift 種別は kind で決まる。
    Some(Shift(kind)) => {
      b.v128_shift(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4d: i16x8 の shift もスタック [vec, i32]（i32 が上）を消費して
    // v128 を push する。形状付き Builder API で i8x16 と区別する
    // （lower は `@simd.i16x8_shl` 等を選び、マスク幅は `& 15`）。
    Some(Shift16(kind)) => {
      b.v128_shift_w(@ssa.I16x8, kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4e: i32x4 / i64x2 の shift もスタック [vec, i32]（i32 が上）を
    // 消費して v128 を push する。形状付き Builder API で形状ごとの lower
    // （`@simd.i32x4_shl` / `@simd.i64x2_shl` 等）を選び、マスク幅は
    // core simd ライブラリ実装内の `& 31` / `& 63`。
    Some(Shift32(kind)) => {
      b.v128_shift_w(@ssa.I32x4, kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(Shift64(kind)) => {
      b.v128_shift_w(@ssa.I64x2, kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4c: 比較はスタック [a, b]（b が上）を消費し、V128 のマスクを push
    // する。kind は 36 命令の比較種別（signed/unsigned を含む）。
    Some(CmpV128(kind)) => {
      b.v128_cmp(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S4f: narrow / extmul / dot はスタック [a, b]（b が上）を消費し、
    // extend / extadd_pairwise は [v] を消費して V128 を push する。Builder の
    // 専用 API へ kind をそのまま渡す（飽和・拡張・乗算・ペア和は lower と
    // core simd library が担う）。
    Some(NarrowV128(kind)) => {
      b.v128_narrow(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ExtendV128(kind)) => {
      b.v128_extend(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ExtMulV128(kind)) => {
      b.v128_extmul(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ExtAddPairwiseV128(kind)) => {
      b.v128_extadd_pairwise(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(DotI16x8S) => {
      b.v128_dot()
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S5a: splat は [scalar] を消費して V128、extract は [v] を消費して
    // scalar、replace は [v, scalar]（scalar が上）を消費して V128 を push する。
    // Builder が f32x4 / f64x2 の専用 API へ写し、lane 即値はそのまま渡す
    // （範囲は decode/Builder が二重に検査する）。
    Some(SplatF32) => {
      b.v128_f32x4_splat()
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(SplatF64) => {
      b.v128_f64x2_splat()
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ExtractLaneF32(lane)) => {
      b.v128_f32x4_extract_lane(lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ExtractLaneF64(lane)) => {
      b.v128_f64x2_extract_lane(lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ReplaceLaneF32(lane)) => {
      b.v128_f32x4_replace_lane(lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ReplaceLaneF64(lane)) => {
      b.v128_f64x2_replace_lane(lane)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S5a: 単項（abs/neg/sqrt/ceil/floor/trunc/nearest）は [v] を消費し、
    // 二項（add/sub/mul/div/min/max/pmin/pmax）は [a, b]（b が上）を消費して
    // V128 を push する。op は 1:1 の変換点で IR の enum へ写し済み。
    Some(UnF32(op)) => {
      b.v128_f32x4_un(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(UnF64(op)) => {
      b.v128_f64x2_un(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(BinF32(op)) => {
      b.v128_f32x4_bin(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(BinF64(op)) => {
      b.v128_f64x2_bin(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // SIMD S5b: 比較は [a, b]（b が上）を消費して V128 の lane マスクを push、
    // 変換は [v] を消費して V128 を push する。op/kind は 1:1 の変換点で IR の
    // enum へ写し済み（NaN・丸め・飽和は lower と core simd library が担う）。
    Some(CmpF32(op)) => {
      b.v128_f32x4_cmp(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(CmpF64(op)) => {
      b.v128_f64x2_cmp(op)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    Some(ConvertV128(kind)) => {
      b.v128_convert(kind)
      stats.record_op(instr_mnemonic(instr))
      true
    }
    // Phase 7-global: 定義 global の get/set。不適格（imported・参照型・
    // immutable set）は `ssa_instr_reason` が先に弾くため、ここへ来るのは
    // 定義 global の i32/i64/f32/f64/v128 だけ。global.set の値型検査は
    // Builder が stack 型で行う（不一致は BuildError）。
    Some(GetGlobal(gidx)) =>
      match ssa_global_info(m, gidx) {
        Some(info) => {
          let _ = b.global_get(gidx, ssa_type(info.val_type))
          stats.record_op("global.get")
          true
        }
        None =>
          abort("internal error: out-of-range global.get reached SSA builder")
      }
    Some(SetGlobal(gidx)) =>
      match ssa_global_info(m, gidx) {
        Some(info) => {
          b.global_set(gidx, ssa_type(info.val_type))
          stats.record_op("global.set")
          true
        }
        None =>
          abort("internal error: out-of-range global.set reached SSA builder")
      }
    // Phase 7-call: 定義関数への直接呼び出し。不適格（imported・未対応型・
    // 多値結果・範囲外）は `ssa_instr_reason` が先に弾くため、ここへ来るのは
    // 定義関数の 0/1 結果かつ i32/i64/f32/f64/v128 型のシグネチャだけ。
    // Builder がスタックから引数を右から（Wasm の引数順に）pop し、結果を
    // 0/1 個 push する。呼び出し先の `sig_id` / `slot_in_sig` は Lower が
    // `rt.fn_sig_{sig_id}[{slot}]` を引くために渡す。
    Some(Call(fidx)) => {
      let fp = plan.funcs[fidx]
      let (params, results) = ssa_func_type_stypes(
        plan.canonical_sigs[fp.sig_id],
      )
      b.call(fidx, fp.sig_id, fp.slot_in_sig, params, results)
      stats.record_op("call")
      true
    }
    // Phase 7-indirect: funcref table 経由の間接呼び出し。不適格（table/type
    // の範囲・funcref・imported table・未対応型・多値結果）は `ssa_instr_reason`
    // が先に弾くため、ここへ来るのは定義済み funcref table・i32/i64/f32/f64/v128
    // 型・0/1 結果のシグネチャだけ。Builder が index（最上）→引数を右から pop
    // して結果を 0/1 個 push する。
    Some(CallIndirect(typeidx, tableidx)) =>
      if !ssa_table_is_funcref(plan, tableidx) {
        abort("internal error: invalid call_indirect table reached SSA builder")
      } else {
        match ssa_call_indirect_sig(m, plan, typeidx) {
          Some((sid, ft)) => {
            let (params, results) = ssa_func_type_stypes(ft)
            b.call_indirect(tableidx, typeidx, sid, params, results)
            stats.record_op("call_indirect")
            true
          }
          None =>
            abort(
              "internal error: invalid call_indirect type reached SSA builder",
            )
        }
      }
    // Phase 7-bulk: memory.size/grow と bulk memory。memory 0 の適格性・
    // 索引の範囲は `ssa_instr_reason` が先に判定する。
    Some(MemorySize(memidx)) => {
      let _ = b.memory_size(memidx)
      stats.record_op("memory.size")
      true
    }
    Some(MemoryGrow(memidx)) => {
      let _ = b.memory_grow(memidx)
      stats.record_op("memory.grow")
      true
    }
    Some(MemoryInit(data_idx, mem_idx)) => {
      b.memory_init(data_idx, mem_idx)
      stats.record_op("memory.init")
      true
    }
    Some(DataDrop(data_idx)) => {
      b.data_drop(data_idx)
      stats.record_op("data.drop")
      true
    }
    Some(MemoryCopy(dst_mem, src_mem)) => {
      b.memory_copy(dst_mem, src_mem)
      stats.record_op("memory.copy")
      true
    }
    Some(MemoryFill(mem_idx)) => {
      b.memory_fill(mem_idx)
      stats.record_op("memory.fill")
      true
    }
    // Phase 7-ref/table: 参照型命令と table 命令。
    Some(RefNull(ty)) => {
      let _ = b.ref_null(ty)
      stats.record_op("ref.null")
      true
    }
    Some(RefIsNull) => {
      let _ = b.ref_is_null()
      stats.record_op("ref.is_null")
      true
    }
    Some(RefFunc(fidx)) => {
      let _ = b.ref_func(fidx)
      stats.record_op("ref.func")
      true
    }
    Some(TableGet(tidx)) =>
      match ssa_table_type_at(plan, tidx) {
        Some(et) => {
          let _ = b.table_get(tidx, ssa_type(et))
          stats.record_op("table.get")
          true
        }
        None =>
          abort("internal error: out-of-range table.get reached SSA builder")
      }
    Some(TableSet(tidx)) =>
      match ssa_table_type_at(plan, tidx) {
        Some(et) => {
          b.table_set(tidx, ssa_type(et))
          stats.record_op("table.set")
          true
        }
        None =>
          abort("internal error: out-of-range table.set reached SSA builder")
      }
    Some(TableSize(tidx)) => {
      let _ = b.table_size(tidx)
      stats.record_op("table.size")
      true
    }
    Some(TableGrow(tidx)) =>
      match ssa_table_type_at(plan, tidx) {
        Some(et) => {
          let _ = b.table_grow(tidx, ssa_type(et))
          stats.record_op("table.grow")
          true
        }
        None =>
          abort("internal error: out-of-range table.grow reached SSA builder")
      }
    Some(TableFill(tidx)) =>
      match ssa_table_type_at(plan, tidx) {
        Some(et) => {
          b.table_fill(tidx, ssa_type(et))
          stats.record_op("table.fill")
          true
        }
        None =>
          abort("internal error: out-of-range table.fill reached SSA builder")
      }
    Some(TableCopy(dst_tidx, src_tidx)) => {
      b.table_copy(dst_tidx, src_tidx)
      stats.record_op("table.copy")
      true
    }
    Some(TableInit(eidx, tidx)) => {
      b.table_init(eidx, tidx)
      stats.record_op("table.init")
      true
    }
    Some(ElemDrop(eidx)) => {
      b.elem_drop(eidx)
      stats.record_op("elem.drop")
      true
    }
    None => false
  }
}

///|
priv enum BuildWork {
  BuildSeq(Array[Instr], Int32)
  BuildEndBlock
  BuildEndLoop
  BuildElse
  BuildEndIf
  BuildCatch(Int32?, Array[@ssa.SType])
  BuildEndTry(Int32?)
}

///|
/// 関数本体の命令列を深さ優先で反復構築する。
///
/// 現在の領域が到達不能になったら（`is_terminated()`）その領域の残り命令は
/// 構築しない（設計 §5.5）。構造命令は Builder のイベント列 API へ写す。
fn ssa_build_instrs(
  m : WasmModule,
  plan : ModulePlan,
  b : @ssa.Builder,
  instrs : Array[Instr],
  stats : SsaBuildStats,
  preserve_try~ : Bool = false,
) -> Unit raise @ssa.BuildError {
  let work : Array[BuildWork] = [BuildSeq(instrs, 0)]
  while work.length() > 0 {
    let top = work.length() - 1
    match work[top] {
      BuildEndBlock => {
        let _ = work.pop()
        b.end_block()
      }
      BuildEndLoop => {
        let _ = work.pop()
        b.end_loop()
      }
      BuildElse => {
        let _ = work.pop()
        b.else_()
      }
      BuildEndIf => {
        let _ = work.pop()
        b.end_if()
      }
      BuildCatch(tag, payload_types) => {
        let _ = work.pop()
        b.catch_(tag, payload_types)
      }
      BuildEndTry(delegate) => {
        let _ = work.pop()
        b.end_try(delegate)
      }
      BuildSeq(cur, idx) => {
        if b.is_terminated() || idx >= cur.length() {
          let _ = work.pop()
          continue
        }
        work[top] = BuildSeq(cur, idx + 1)
        let instr = cur[idx]
        if !ssa_emit_leaf(m, plan, b, instr, stats) {
          match instr {
            Block(bt, body) => {
              let (params, results) = ssa_blocktype_build(m, bt)
              b.block(params, results)
              stats.record_op("block")
              work.push(BuildEndBlock)
              work.push(BuildSeq(body, 0))
            }
            Loop(bt, body) => {
              let (params, results) = ssa_blocktype_build(m, bt)
              b.loop_(params, results)
              stats.record_op("loop")
              work.push(BuildEndLoop)
              work.push(BuildSeq(body, 0))
            }
            If(bt, then_b, else_b) => {
              let (params, results) = ssa_blocktype_build(m, bt)
              b.if_(params, results)
              stats.record_op("if")
              work.push(BuildEndIf)
              work.push(BuildSeq(else_b, 0))
              work.push(BuildElse)
              work.push(BuildSeq(then_b, 0))
            }
            LegacyTry(bt, body, catches, delegate) => {
              let (params, results) = ssa_blocktype_build(m, bt)
              if (catches.is_empty() && delegate is None) ||
                (!preserve_try && !can_raise_wasm(body)) {
                b.block(params, results)
                stats.record_op("block")
                work.push(BuildEndBlock)
                work.push(BuildSeq(body, 0))
              } else {
                b.try_(params, results)
                stats.record_op("try")
                work.push(BuildEndTry(delegate))
                for i = catches.length() - 1; i >= 0; i = i - 1 {
                  let c = catches[i]
                  let payload_types = match c.tag {
                    Some(tag) => eh_tag_param_stypes(m, tag)
                    None => []
                  }
                  work.push(BuildSeq(c.body, 0))
                  work.push(BuildCatch(c.tag, payload_types))
                }
                work.push(BuildSeq(body, 0))
              }
            }
            Throw(tag) => {
              let payload_types = eh_tag_param_stypes(m, tag)
              b.throw_op(tag, payload_types)
              stats.record_op("throw")
            }
            Rethrow(depth) => {
              b.rethrow_op(depth)
              stats.record_op("rethrow")
            }
            Br(depth) => {
              b.br(depth)
              stats.record_op("br")
            }
            BrIf(depth) => {
              b.br_if(depth)
              stats.record_op("br_if")
            }
            BrTable(targets, default) => {
              // Builder の API は default を先頭にした深さ列を取る（設計 §4.2 の
              // BrTable は「先頭が default」）。
              let depths : Array[Int32] = [default]
              for t in targets {
                depths.push(t)
              }
              b.br_table(depths)
              stats.record_op("br_table")
            }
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
            I64Const(v) => {
              b.const_i64(v)
              stats.record_op("i64.const")
            }
            // Phase 6: float 定数は AST の Float/Double からビットを復元して
            // IR に入れる（decoder が `reinterpret_from_int` 系で作った値を
            // そのまま往復する。十進小数経由にしない）。
            F32Const(v) => {
              b.const_f32_bits(v.reinterpret_as_int())
              stats.record_op("f32.const")
            }
            F64Const(v) => {
              b.const_f64_bits(v.reinterpret_as_int64())
              stats.record_op("f64.const")
            }
            V128Const(w0, w1) => {
              b.const_v128(w0, w1)
              stats.record_op("v128.const")
            }
            // SIMD S2: 整数 lane 命令。lane 範囲は decode/Builder/Verifier が
            // それぞれ検査し、ここでは shape を IR へ写すだけにする。
            V128ExtractLane(shape, lane) => {
              b.extract_lane(ssa_lane_kind(shape), lane)
              stats.record_op(instr_mnemonic(instr))
            }
            V128ReplaceLane(shape, lane) => {
              b.replace_lane(ssa_lane_kind(shape), lane)
              stats.record_op(instr_mnemonic(instr))
            }
            V128Splat(shape) => {
              b.splat(ssa_lane_kind(shape))
              stats.record_op(instr_mnemonic(instr))
            }
            V128Bitmask(shape) => {
              b.bitmask(ssa_lane_kind(shape))
              stats.record_op(instr_mnemonic(instr))
            }
            V128AllTrue(shape) => {
              b.all_true(ssa_lane_kind(shape))
              stats.record_op(instr_mnemonic(instr))
            }
            V128AnyTrue => {
              b.any_true()
              stats.record_op("v128.any_true")
            }
            _ =>
              abort(
                "internal error: unsupported instruction reached SSA builder",
              )
          }
        }
      }
    }
  }
}

///|
/// 関数本体を Builder で構築し、Verifier を通す。
fn build_ssa_func(
  m : WasmModule,
  plan : ModulePlan,
  ft : FuncType,
  fb : FuncBody,
  simplify : Array[String],
  stats : SsaBuildStats,
  verify_each : Bool,
  prof~ : PhaseProfiler = PhaseProfiler::disabled(),
) -> (@ssa.Func, @ssa_pass.PrecomputedPlans) raise TranspileError {
  let t_build0 = prof.now()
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
    ssa_build_instrs(m, plan, b, fb.body, stats)
    if !b.is_terminated() {
      // 関数本体の通常出口（Wasm の暗黙 end）は Yield（design §4.1/§7.4）。
      b.fallthrough()
    }
    b.finish()
  } catch {
    e => raise TranspileError("SSA build failed: \{e}")
  }
  let t_build1 = prof.now()
  if prof.enabled {
    prof.ssa_build_ns += t_build1 - t_build0
    prof.total_ssa_values_pre += f.values.length().to_int64()
  }
  let errors = @ssa.verify(f)
  if errors.length() > 0 {
    raise TranspileError("internal error: SSA verifier failed: \{errors[0]}")
  }
  let t_ver1 = prof.now()
  if prof.enabled {
    prof.ssa_verify_ns += t_ver1 - t_build1
  }
  if simplify.length() == 0 {
    if prof.enabled {
      prof.total_ssa_values_post += f.values.length().to_int64()
    }
    return (f, @ssa_pass.PrecomputedPlans::none())
  }
  let (sf, plans) = ssa_apply_simplify_with_plans(
    f,
    simplify,
    stats,
    plan.has_memory,
    plan.mem_min,
    verify_each,
    mem_shared=plan.mem_shared,
  )
  let t_simp1 = prof.now()
  if prof.enabled {
    prof.ssa_simplify_ns += t_simp1 - t_ver1
    prof.total_ssa_values_post += sf.values.length().to_int64()
  }
  (sf, plans)
}

///|
/// Phase 5 の独立簡約パスを 1 関数へ適用し、規則別統計と事前計算済み計画を返す。
/// `simplify_with_plans` が出口で Verifier を通すため、重複する後検査を省く。
fn ssa_apply_simplify_with_plans(
  f : @ssa.Func,
  simplify : Array[String],
  stats : SsaBuildStats,
  has_memory : Bool,
  mem_min_pages : Int32,
  verify_each_pass : Bool,
  mem_shared~ : Bool = false,
) -> (@ssa.Func, @ssa_pass.PrecomputedPlans) raise TranspileError {
  if simplify.length() == 0 {
    return (f, @ssa_pass.PrecomputedPlans::none())
  }
  let cfg = ssa_pass_config(
    simplify,
    has_memory,
    mem_min_pages,
    verify_each_pass,
    mem_shared~,
  )
  let (result, plans) = @ssa_pass.simplify_with_plans(
    f,
    cfg,
    already_verified=true,
  ) catch {
    e =>
      raise TranspileError("internal error: SSA simplify verifier failed: \{e}")
  }
  stats.record_simplify(result.applied, result.rejected)
  (result.func, plans)
}

///|
/// `SsaOptions.simplify` の正規化済み規則列を `PassConfig` へ写す。
fn ssa_pass_config(
  simplify : Array[String],
  has_memory : Bool,
  mem_min_pages : Int32,
  verify_each_pass : Bool,
  mem_shared~ : Bool = false,
) -> @ssa_pass.PassConfig {
  let mut cfg : @ssa_pass.PassConfig = {
    ..@ssa_pass.PassConfig::default(),
    has_memory,
    mem_min_pages,
    mem_shared,
    verify_each_pass,
  }
  for rule in simplify {
    match rule {
      "r01" => cfg = { ..cfg, enable_r01: true, }
      "r02" => cfg = { ..cfg, enable_r02: true, }
      "r03" => cfg = { ..cfg, enable_r03: true, }
      "r04" => cfg = { ..cfg, enable_r04: true, }
      "r05" => cfg = { ..cfg, enable_r05: true, }
      "constprop" => cfg = { ..cfg, enable_constprop: true, }
      "cse" => cfg = { ..cfg, enable_cse: true, }
      "dce" => cfg = { ..cfg, enable_dce: true, }
      "range" => cfg = { ..cfg, enable_range: true, }
      "load-fwd" => cfg = { ..cfg, enable_load_fwd: true, }
      "store-elim" => cfg = { ..cfg, enable_store_elim: true, }
      "licm" => cfg = { ..cfg, enable_licm: true, }
      "addr" => cfg = { ..cfg, enable_addr: true, }
      "bce" => cfg = { ..cfg, enable_bce: true, }
      "expr" => cfg = { ..cfg, enable_expr: true, }
      "loop-guard" | "loop-unroll2" | "loop-unroll4" | "loop-unroll-adaptive" =>
        ()
      "demand-i64" => cfg = { ..cfg, enable_demand_i64: true, }
      "sroa" => cfg = { ..cfg, enable_sroa: true, }
      _ => abort("internal error: unvalidated SSA simplify rule: \{rule}")
    }
  }
  cfg
}

///|
/// Phase 10/11: `simplify` の有効規則とモジュールのメモリ情報から lower の
/// メモリ・式復元最適化オプションを作る。規則名は `simplify` と同じ
/// （addr / bce / licm / expr）。
fn ssa_lower_mem_opts(
  simplify : Array[String],
  plan : ModulePlan,
  fast_memory : Bool,
) -> @moon_backend.LowerMemOpts {
  let mut enable_addr = false
  let mut enable_bce = false
  let mut enable_licm = false
  let mut enable_expr = false
  let mut enable_store_sink = false
  let mut loop_guarded = false
  let mut loop_factor = @moon_backend.LoopFactor::One
  let mut enable_demand_i64 = false
  for rule in simplify {
    match rule {
      "addr" => enable_addr = true
      "bce" => enable_bce = true
      "licm" => enable_licm = true
      "expr" => enable_expr = true
      "store-elim" => enable_store_sink = true
      "loop-guard" => loop_guarded = true
      "loop-unroll2" => loop_factor = @moon_backend.LoopFactor::Two
      "loop-unroll4" => loop_factor = @moon_backend.LoopFactor::Four
      "loop-unroll-adaptive" => loop_factor = @moon_backend.LoopFactor::Adaptive
      "demand-i64" => enable_demand_i64 = true
      _ => ()
    }
  }
  {
    enable_addr,
    enable_bce,
    enable_licm,
    enable_expr,
    enable_demand_i64,
    direct_callees: Map([]),
    enable_store_sink,
    mem_shared: plan.mem_shared,
    has_memory: plan.has_memory,
    mem_min_pages: plan.mem_min,
    fast_memory,
    loop_guarded,
    loop_factor,
  }
}

///|
fn emit_ssa_function(
  m : WasmModule,
  plan : ModulePlan,
  def_idx : Int32,
  simplify : Array[String],
  stats : SsaBuildStats,
  direct_callees : Map[Int32, Bool],
  fast_memory : Bool,
  enable_inline : Bool,
  want_scalar : Bool,
  verify_each : Bool,
  enable_icall_promote : Bool,
  prof~ : PhaseProfiler = PhaseProfiler::disabled(),
) -> (String, String?) raise TranspileError {
  let t_fn0 = prof.now()
  let fidx = plan.num_imported_funcs + def_idx
  let fp = plan.funcs[fidx]
  let ft = plan.canonical_sigs[fp.sig_id]
  let base_fb = m.codes[def_idx]
  let promoted : IcallPromoteResult = if enable_icall_promote {
    icall_promote_func(plan, ft, base_fb)
  } else {
    { body: base_fb, promoted_sites: 0, promoted_callees: [], }
  }
  let t_icall1 = prof.now()
  if prof.enabled {
    prof.icall_promote_ns += t_icall1 - t_fn0
  }
  stats.icall_promoted_sites = stats.icall_promoted_sites +
    promoted.promoted_sites
  let fb = if enable_inline &&
    simplify.contains("expr") &&
    simplify.contains("dce") {
    let inlined_counts : Map[Int32, Int32] = Map([])
    let inlined = inline_small_calls(
      m,
      plan,
      fidx,
      ft,
      promoted.body,
      inlined_counts~,
    )
    let mut n_inlined = 0
    for callee in promoted.promoted_callees {
      match inlined_counts.get(callee) {
        Some(c) => n_inlined += c
        None => ()
      }
    }
    stats.icall_inlined_after_promotion = stats.icall_inlined_after_promotion +
      n_inlined
    inlined
  } else {
    promoted.body
  }
  let t_inl1 = prof.now()
  if prof.enabled {
    prof.inline_ns += t_inl1 - t_icall1
  }
  let doc : Array[String] = []
  match m.func_names.get(fidx) {
    Some(name) => doc.push("// wasm func #\{fidx}: \{name}")
    None => ()
  }
  let b_before = prof.ssa_build_ns
  let s_before = prof.ssa_simplify_ns
  let (f, precomputed_plans) = build_ssa_func(
    m,
    plan,
    ft,
    fb,
    simplify,
    stats,
    verify_each,
    prof~,
  )
  let fn_build_ns = prof.ssa_build_ns - b_before
  let fn_simp_ns = prof.ssa_simplify_ns - s_before
  stats.functions += 1
  if stats.emit_dump {
    stats.write_dump_str("// func #\{fidx} \{fp.mbt_name}\n")
    stats.write_dump_str(@ssa.dump(f))
    stats.write_dump_str("\n")
  }
  let mem_opts = ssa_lower_mem_opts(simplify, plan, fast_memory)
  // Phase 12 (P10-5): direct_callees は chunk ごとに呼び出し元が 1 回だけ構築する
  // （同一 chunk・非 override 定義関数のみ）。cross-chunk / imported / override は
  // 従来どおり rt.fn_sig 経由で、差し替え・登録テーブルを維持する。
  let mem_opts = { ..mem_opts, direct_callees, }
  let t_low0 = prof.now()
  let (mf, lstats) = @moon_backend.lower_func_with_opts_and_plans(
    fp.mbt_name,
    doc,
    f,
    mem_opts,
    precomputed_plans,
  ) catch {
    e =>
      raise TranspileError(
        "internal error: SSA lower failed in func #\{fidx}: \{e}",
      )
  }
  let t_low1 = prof.now()
  let fn_low_ns = t_low1 - t_low0
  if prof.enabled {
    prof.lower_ns += fn_low_ns
  }
  stats.direct_intra_chunk_calls = stats.direct_intra_chunk_calls +
    lstats.direct_calls
  stats.indirect_cross_chunk_calls = stats.indirect_cross_chunk_calls +
    lstats.indirect_calls
  stats.add_simplify_applied("store-elim", lstats.store_sink_applied)
  stats.add_simplify_applied("loop-guard", lstats.loop_guard_applied)
  if lstats.loop_unroll_applied > 0 {
    let loop_key = match mem_opts.loop_factor {
      @moon_backend.LoopFactor::Two => "loop-unroll2"
      @moon_backend.LoopFactor::Four => "loop-unroll4"
      @moon_backend.LoopFactor::Adaptive => "loop-unroll-adaptive"
      @moon_backend.LoopFactor::One => "loop-guard"
    }
    stats.add_simplify_applied(loop_key, lstats.loop_unroll_applied)
  }
  let raise_ty : String? = if plan.eh && plan.func_may_throw[fidx] {
    Some("@rt.WasmException")
  } else {
    None
  }
  let t_pr0 = prof.now()
  let native_src = @moon_ast.print_func_with_raise(mf, raise_ty)
  let scalar_src : String? = if want_scalar && @moon_ast.func_uses_simd(mf) {
    let rep_plan = @ssa_pass.analyze_simd_rep(f)
    Some(@moon_ast.print_func_scalar_with_plan(mf, raise_ty, rep_plan))
  } else {
    None
  }
  let t_pr1 = prof.now()
  if prof.enabled {
    let fn_pr_ns = t_pr1 - t_pr0
    prof.print_ns += fn_pr_ns
    let scalar_len = match scalar_src {
      Some(x) => x.length()
      None => 0
    }
    let src_bytes = native_src.length() + scalar_len
    prof.total_src_bytes += src_bytes.to_int64()
    prof.record_func({
      fidx,
      mbt_name: fp.mbt_name,
      chunk_id: fp.chunk_id,
      total_ns: t_pr1 - t_fn0,
      ssa_build_ns: fn_build_ns,
      ssa_simplify_ns: fn_simp_ns,
      lower_ns: fn_low_ns,
      print_ns: fn_pr_ns,
      values_post: f.values.length(),
      src_bytes,
    })
  }
  (native_src, scalar_src)
}

///|
fn can_raise_wasm(instrs : Array[Instr]) -> Bool {
  let stack : Array[Array[Instr]] = [instrs]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    for instr in cur {
      match instr {
        Throw(_) | Rethrow(_) | Call(_) | CallIndirect(_, _) => return true
        Block(_, body) | Loop(_, body) => stack.push(body)
        If(_, lhs, rhs) => {
          stack.push(rhs)
          stack.push(lhs)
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
  false
}

///|
fn eh_tag_param_stypes(m : WasmModule, tag : Int32) -> Array[@ssa.SType] {
  if tag < 0 || tag >= m.tags.length() {
    return []
  }
  let out : Array[@ssa.SType] = []
  for vt in m.types[m.tags[tag]].params {
    match vt {
      I32 => out.push(@ssa.I32)
      I64 => out.push(@ssa.I64)
      F32 => out.push(@ssa.F32)
      F64 => out.push(@ssa.F64)
      _ => ()
    }
  }
  out
}

///|
/// 関数単位の SSA 生成（Phase 14 で Legacy 経路を撤去）。
fn emit_function(
  m : WasmModule,
  plan : ModulePlan,
  def_idx : Int32,
  simplify : Array[String],
  stats : SsaBuildStats,
  direct_callees : Map[Int32, Bool],
  fast_memory : Bool,
  enable_inline : Bool,
  want_scalar : Bool,
  verify_each : Bool,
  enable_icall_promote : Bool,
  prof~ : PhaseProfiler = PhaseProfiler::disabled(),
) -> (String, String?) raise TranspileError {
  let fidx = plan.num_imported_funcs + def_idx
  let ft = plan.canonical_sigs[plan.funcs[fidx].sig_id]
  let fb = m.codes[def_idx]
  match ssa_eligibility_reason(m, plan, ft, fb, false) {
    Some(reason) =>
      if reason.has_prefix("global-immutable-set:") {
        raise TranspileError(
          "invalid wasm: global.set to immutable global (\{reason}, " +
          "function #\{fidx})",
        )
      } else {
        raise TranspileError(
          "strict SSA: function #\{fidx} is not eligible: \{reason}",
        )
      }
    None =>
      emit_ssa_function(
        m,
        plan,
        def_idx,
        simplify,
        stats,
        direct_callees,
        fast_memory,
        enable_inline,
        want_scalar,
        verify_each,
        enable_icall_promote,
        prof~,
      )
  }
}
