///|
/// SSI（Structured SSA IR）→ MoonBit AST の lower（design §8）。
///
/// Phase 4 の範囲（i32/i64 の全算術・比較・変換）:
/// - 二項: `add/sub/mul/div_s/div_u/rem_s/rem_u/and/or/xor/shl/shr_s/shr_u/
///   rotl/rotr`（i32・i64）
/// - 単項: `clz/ctz/popcnt/eqz/wrap/extend8_s/../extend_i32_s/u`
/// - 比較: `eq/ne/lt_s/lt_u/gt_s/gt_u/le_s/le_u/ge_s/ge_u`（i32・i64。
///   結果は i32 0/1）
/// - 定数: `i32.const` / `i64.const`
/// - 意味は Legacy `emitter_func.mbt` の各 arm と同一（式形・rt ヘルパ名・
///   trap 有無）。基本二項（add/sub/mul/and/or/xor）は MoonBit 演算子、
///   それ以外（div/rem/シフト/回転/計数/符号拡張）は `@rt.*` ヘルパ呼び出し、
///   比較は `@rt.b2i(<比較>)` で i32 化する。
///
/// Phase 6 の範囲（f32/f64 の全 64 命令）:
/// - 定数: `f32.const` / `f64.const` をビット保持の `MF32Bits` / `MF64Bits`
///   へ lower する（十進小数を経由しない）。
/// - 二項 14 / 単項 14 / 比較 12 / 変換 22: IR の float op を 1 対 1 で
///   `MBinOp` / `MUnOp` / `MCmpOp` へ写す。式形は Legacy と同じ
///   （`@rt.f32_min` 等の rt ヘルパ、`Float::from_double(...)`、`.to_double()`、
///   reinterpret）。比較は Bool を `@rt.b2i(...)` で i32 化する。
/// - trunc 変換 8 種は `@rt.i32_trunc_f64_s(...)` 等が NaN・範囲外で明示 trap
///   する。`UnOp::may_trap()` が true の単項は、結果が未使用でも文を残す
///   （Bin の div/rem と同じ DCE 規則）。
/// - f32→`Float`、f64→`Double`。params/results/local/select/構造制御の
///   slot は既存経路でそのまま運搬でき、zero 初期化は +0.0。
///
/// SIMD S2 の範囲（v128 の受け渡しと整数 lane 命令）:
/// - 型: `v128` を `MType::V128` へ lower する（関数引数/戻り値、local、
///   領域値、select）。未対応型（ref）は LowerError。
/// - 定数/ビット演算: `v128.const` は LE 2 ワードのビット保持、`v128.xor` は
///   `@simd.v128_xor` 呼び出し。f32/f64 の SIMD 命令は IR に現れない。
/// - 整数 lane 23 命令: extract（i8x16/i16x8 の s/u、i32x4、i64x2）/
///   replace / splat / bitmask / all_true / any_true。extract は戻り値の
///   UInt32/UInt64 を i32/i64 へ再解釈し、all_true/any_true は Bool を
///   既存の `@rt.b2i(...)` 経路で i32 化する。lane 範囲外は LowerError。
/// - v128 global は S1/S2 では対象外だったが、Phase 7-global で SSA IR に
///   global op が入ったため lower する（下記 Phase 7-global の範囲）。
///
/// Phase 7-global の範囲（定義 global の get/set）:
/// - IR の `GlobalGet(gidx, ty, out)` / `GlobalSet(gidx, ty, val)` を 1 対 1 で
///   `@moon_ast.GlobalGet(gidx, ty)` / `@moon_ast.GlobalSet(gidx, ty, value)` へ
///   写す。生成形は `let v_N = rt.g_<gidx>`（get）と
///   `rt.g_<gidx> = <value>`（set）で、`ty` は i32/i64/f32/f64/v128 を
///   `Int` / `Int64` / `Float` / `Double` / `V128` へ写す。
/// - 型検証: op の `ty` が lower 可能な scalar / v128 であること、get の出力型
///   と set の値型が `ty` に一致すること、global 添字が非負であることを検査し、
///   不正は LowerError。ref 型の global は lower しない。
/// - 効果と DCE: get は読み取りのみで未使用なら式ごと落とす（DCE 可）。set は
///   writes_global の副作用を持つため未使用でも削除せず、ops 配列順のまま
///   出力する（並べ替えない）。評価順は右辺式 → 代入。
/// - imported global / immutable global への set の可否は root の適格性・検証の
///   責務で、lower は Index・型だけを見る（Func 単体に global 表は無い）。
///
/// Phase 7-call の範囲（同一モジュール内の定義関数への直接 `call`）:
/// - IR の `Call(func_idx, sig_id, slot, param_types, result_types, args,
///   results)` を `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)` へ lower する。
///   callee は `@moon_ast.Call(@moon_ast.Index(@moon_ast.Field(Var("rt"),
///   "fn_sig_<sig_id>"), Lit(MI32(slot))), ...)` で組み立て、Printer が callee を
///   括弧で包んで Legacy `emit_call_expr` / boot の関数登録テーブルと同じ表記に
///   する。`rt` は関数第 1 引数。
/// - 結果は 0 個以上。1 結果は使用時に `let v_N = ...`、未使用時も呼び出しを
///   消さないため `let _ = ...`。0 結果は式文
///   `(rt.fn_sig_<sig_id>[<slot>])(rt, ...)`。多値結果はタプル分解 let で束縛し、
///   使用結果は名前・未使用結果は `_` にする。
/// - 引数は IR の `args` 順（Wasm 引数順、左から右）のまま渡し、評価順を
///   入れ替えない（SSA では各引数は先行 op の値で、lower は 1 op = 1 文を保つ）。
/// - 型検証: args 数と型が `param_types` に、results 数と型が `result_types` に
///   一致し、全型が i32/i64/f32/f64/v128 であること。`func_idx` / `sig_id` /
///   `slot` は非負（表の総数は Func 単体では分からないため上限は見ない）。
///   不正は LowerError。
/// - 効果と DCE: call は calls / may_trap の効果を持つため、結果が未使用でも
///   削除しない。ops 配列順のまま出力し、引数式も無条件に実体化する。
///
/// Phase 7-indirect の範囲（funcref table 経由の `call_indirect`）:
/// - IR の `CallIndirect(table_idx, type_idx, sig_id, param_types, result_types,
///   index, args, results)` を Legacy `emitter_func.mbt` の CallIndirect と同じ
///   意味論で複数文へ lower する。生成形は次のとおり（`index` / `args...` は
///   SSA 値名で、値の計算はこの op より前の ops 順に出る）:
///   1. OOB 検査 `if <index>.reinterpret_as_uint() >= rt.tables[<table_idx>].length().reinterpret_as_uint()`
///      → `abort("wasm trap: out of bounds table access")`。`rt.table_get` の
///      生配列アクセスは target 依存の panic（native はメッセージ無し、js は
///      "Index out of bounds"）で 4 target の trap が揃わないため、明示 bounds
///      check を置く。符号なし比較なので負の i32（Wasm では大きな u32）も OOB。
///   2. `let _ci_fidx = rt.table_get(<table_idx>, <index>)`
///   3. `if _ci_fidx < 0` → `abort("wasm trap: uninitialized table element")`
///   4. `let _ci_p = rt.func_packed[_ci_fidx]`
///   5. `if (_ci_p >> 20) != <sig_id>` → `abort("wasm trap: indirect call type mismatch")`
///   6. `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])(rt, args...)`
///      結果 0 個は式文、1 結果は使用時に `let v_N = ...`、未使用時は
///      `let _ = ...`。AST の整数リテラルは十進のため `& 0xFFFFF` は
///      `& 1048575` と描画される。
/// - 一時変数名は Legacy と同じ `_ci_fidx` / `_ci_p`。IR 値名（`p_N` / `v_N`）、
///   local slot（`l_N`）、構造 slot（`rs_` / `lp_`）と衝突せず、連続する
///   call_indirect では MoonBit の let シャドウイングで問題ない。
/// - 型検証: index は I32 の値、args 数・型は param_types、results 数・型は
///   result_types に一致し、results は 0 個以上（多値対応）。param_types / result_types は
///   i32/i64/f32/f64/v128 のみ lower 可能。`table_idx` / `type_idx` / `sig_id`
///   は非負（表の総数は Func 単体では分からないため上限は root / Verifier の
///   責務）。不正は LowerError。
/// - 評価順: Wasm は args を左から右に評価した後に index を評価する。IR の
///   値は先行 op で実体化済みであり、lower は op 順のまま出力する。index と
///   args は無条件に実体化する（DCE しない）。
///
/// Phase 7-memory-1 の範囲（memory 0 の基本 load/store 23 命令）:
/// - IR の `Load` / `Store` を `@moon_ast.MemLoad` / `@moon_ast.MemStore` へ
///   1 対 1 で写す。生成形は Legacy `emitter_func.mbt` の
///   `emit_mem_load` / `emit_mem_store` と同じ checked wrapper
///   （`rt.mem.load_i32` / `store_8` 等。`*_unchecked` は Phase 9/10 まで
///   使わない）。`MemArg.offset` は u32 ビット保持の `Int32` のまま渡す。
/// - load/store は全て `may_trap`（実効アドレス計算と幅込み境界検査）なので、
///   結果が未使用でも文を残す（DCE 対象外）。store は値も無条件に実体化する。
/// - 評価順は ops 配列（= 構築順・pos 順）のままで、store の生成式は
///   アドレス → 値の順（Wasm のスタック順。MoonBit は引数を左から評価する）。
/// - addr は i32、load の出力は kind の結果型、store の値は kind の値型
///   （sub-width も元の i32/i64）を検証し、不正は LowerError。
///
/// SIMD S3a の範囲（`v128.load` / `v128.store` の 2 命令）:
/// - IR の `Load(V128Load, ...)` / `Store(V128Store, ...)` を 1 対 1 で
///   `@moon_ast.MemLoad(V128, ...)` / `@moon_ast.MemStore(V128, ...)` へ写す。
///   幅 16・結果/値型 `V128` は `internal/ssa` の `width()` /
///   `result_type()` / `value_type()` を情報源とし、lower では再実装しない。
/// - 生成形は `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(...))` /
///   `@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(...), value)`（16B 幅の
///   境界検査は rt の `Memory::check_v128`）。トップレベルの `1 op = 1 文`
///   経路・評価順・未使用 trap 保持は i32/i64/f32/f64 と同じ。
///
/// SIMD S3b の範囲（SIMD メモリ残り 20 命令）:
/// - 拡張 load 6 / splat 4 / zero 2 は IR の `Load` の `LoadKind` を 1 対 1 で
///   `@moon_ast.MMemLoadKind` の 12 variant へ写す。結果型 `V128`・幅
///   （拡張 load は 6 命令すべて 8B、splat は 1/2/4/8B、zero は 4/8B）は
///   `@ssa.LoadKind` 側を情報源とし、生成形は
///   `@simd.<api>(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(addr, offset), <幅>))`。
/// - lane load / lane store は IR の `LoadLane` / `StoreLane` を 1 対 1 で
///   `@moon_ast.MemLoadLane` / `@moon_ast.MemStoreLane` へ写す。lane 幅は
///   `@ssa.LoadLaneKind` / `@ssa.StoreLaneKind` を `MMemLaneKind` へ写し、
///   lane 即値は `Int32` のまま保持する。生成形は
///   `@simd.v128_load<幅>_lane(_w2m_mem_data, rt.mem.check_bytes(..., <幅>), vec, lane)`
///   / `@simd.v128_store<幅>_lane(...)` で、実 API の引数順は
///   bytes → offset → value → lane。生成式は addr → vec → lane の順に評価する。
/// - 20 命令はすべて `may_trap`（実効アドレス計算と幅込み境界検査）なので、
///   未使用 load は `let _ = ...`、lane store は式文で残す（DCE 対象外）。
/// - Verifier: addr=i32、vec=V128、lane 範囲（16/8/4/2）、load 出力=V128、
///   lane store の値=V128。不正は LowerError。
///
/// SIMD S4a の範囲（v128 の論理・bitselect・shuffle/swizzle 7 命令）:
/// - `v128.not` は `UnOp::V128Not` を `MUnOp::V128Not` へ、`v128.and` /
///   `v128.andnot` / `v128.or` / `i8x16.swizzle` は `BinOp` を対応する
///   `MBinOp` へ 1 対 1 で写す（実 API 名は `v128_and_` / `v128_or_` の
///   末尾アンダースコア付き）。
/// - `v128.bitselect(a, b, mask)` は `OpKind::V128Bitselect` を
///   `MExpr::SimdBitselect(a, b, mask)` へ、`i8x16.shuffle` は
///   `OpKind::I8x16Shuffle(lanes, a, b)` を `MExpr::SimdShuffle(lanes, a, b)`
///   へ写す。bitselect は Wasm のスタック順 a, b, mask のまま生成し、
///   ライブラリの意味 `(a & mask) | (b & ~mask)` と一致する（引数順の
///   入れ替えはしない）。
/// - 7 命令はすべて pure（may_trap=false、memory 効果なし）なので、
///   結果が未使用なら式ごと落とす（DCE 対象）。
/// - Verifier: not は V128→V128、and/andnot/or/swizzle は V128,V128→V128、
///   bitselect は V128,V128,V128→V128、shuffle は lanes が 16 個かつ
///   0..31、a/b/out が V128。不正は LowerError。
///
/// SIMD S4b の範囲（i8x16 整数演算 17 命令）:
/// - 単項 3（abs/neg/popcnt）は `UnOp` の `I8x16Abs/Neg/Popcnt` を
///   `MUnOp` へ、二項 11（add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/
///   min_s/min_u/max_s/max_u/avgr_u）は `BinOp` を対応する `MBinOp` へ
///   1 対 1 で写す。生成形は `@simd.i8x16_abs/neg/popcnt(v)` と
///   `@simd.i8x16_<op>(a, b)`（実 API 名は wasm mnemonic の `.` を `_` に
///   したもの）。
/// - shift 3（shl/shr_s/shr_u）は `OpKind::V128Shift(ShiftKind, shift, vec,
///   out)`（スタック順 [vec, i32]）を `MExpr::SimdI8x16Shift(MShiftKind,
///   vec, shift)` へ写す。生成形は `@simd.i8x16_shl(vec, shift)` 等。
///   シフト量の mod 8 は MoonBit simd ライブラリの実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt` の `let shift = shift & 7`）
///   が行うため、呼び出し側で `& 7` を重ねず i32 の値をそのまま渡す。
/// - 17 命令はすべて pure（may_trap=false、memory 効果なし）なので、
///   結果が未使用なら式ごと落とす（DCE 対象）。
/// - Verifier: 単項・二項は V128→V128 / V128,V128→V128、shift は
///   vec=V128・shift=I32・out=V128。不正は LowerError。
///
/// SIMD S4c の範囲（v128 整数比較 36 命令）:
/// - IR の `OpKind::V128Cmp(V128CmpKind, a, b, out)` を
///   `MExpr::SimdCmp(MV128CmpKind, a, b)` へ 1 対 1 で写す。`@ssa.V128CmpKind`
///   → `@moon_ast.MV128CmpKind` の写像は `lower_v128_cmp_kind` が唯一の表で、
///   形状（i8x16/i16x8/i32x4/i64x2）・比較演算子・符号（s/u）を variant 名で
///   保持する。
/// - 生成形は `@simd.i8x16_eq(a, b)` / `@simd.i16x8_lt_u(a, b)` /
///   `@simd.i64x2_ge_s(a, b)` 等の 2 引数呼び出し。実 API はすべて
///   `(value : V128, other : V128) -> V128` で、Wasm のスタック順 a → b を
///   そのまま渡す。結果は V128 の lane マスク（真なら lane 全ビット 1、偽なら
///   0）で、`@rt.b2i` 等の int 化はしない。
/// - 36 命令はすべて pure（may_trap=false、memory 効果なし、movable）なので、
///   結果が未使用なら a / b の計算ごと式を落とす（DCE 対象）。
/// - Verifier: a / b / out がすべて V128。不正は LowerError（診断には wasm
///   mnemonic `i8x16.eq` 等を使う）。
///
/// SIMD S4d の範囲（i16x8 整数演算 18 命令）:
/// - 単項 2（abs/neg）は `UnOp::I16x8Abs/Neg` を `MUnOp` へ、二項 13
///   （q15mulr_sat_s/add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/mul/
///   min_s/min_u/max_s/max_u/avgr_u）は `BinOp` を対応する `MBinOp` へ
///   1 対 1 で写す。生成形は `@simd.i16x8_abs/neg(v)` と
///   `@simd.i16x8_<op>(a, b)`（実 API 名は wasm mnemonic の `.` を `_` に
///   したもの）。q15mulr_sat_s はコア実装（`simd_int_extend.mbt` の
///   `i16_q15mulr_sat_s`）が `(a*b + 0x4000) >> 15` を [-32768, 32767] に
///   飽和する wasm 仕様どおりの演算で、追加のラッパは不要。
/// - shift 3（shl/shr_s/shr_u）は `OpKind::V128Shift(shape, kind, shift, vec,
///   out)`（スタック順 [vec, i32]）を形状付き AST ノード
///   `MExpr::SimdI8x16Shift` / `MExpr::SimdI16x8Shift` へ写す。生成形は
///   `@simd.i8x16_shl(vec, shift)` / `@simd.i16x8_shl(vec, shift)` 等。
///   シフト量の mod は MoonBit simd ライブラリの実装
///   （i8x16 は `let shift = shift & 7`、i16x8 は `let shift = shift & 15`。
///   `~/.moon/lib/core/simd/simd_int_shift.mbt`）が行うため、呼び出し側で
///   マスクを重ねず i32 の値をそのまま渡す。
/// - 18 命令はすべて pure（may_trap=false、memory 効果なし）なので、
///   結果が未使用なら式ごと落とす（DCE 対象）。
/// - Verifier: 単項・二項は V128→V128 / V128,V128→V128、shift は
///   vec=V128・shift=I32・out=V128。不正は LowerError。
///
/// SIMD S4e の範囲（i32x4 / i64x2 整数演算 20 命令）:
/// - i32x4 の単項 2（abs/neg）は `UnOp::I32x4Abs/Neg` を `MUnOp` へ、
///   二項 7（add/sub/mul/min_s/min_u/max_s/max_u）は `BinOp` を対応する
///   `MBinOp` へ 1 対 1 で写す。生成形は `@simd.i32x4_abs/neg(v)` と
///   `@simd.i32x4_<op>(a, b)`。add/sub は 2 の補数 wrap、mul は下位 32bit の
///   wrap、min/max は符号付き/符号なしで variant を分ける。
/// - i64x2 の単項 2（abs/neg）と二項 3（add/sub/mul）も同様に 1 対 1 で
///   写す。生成形は `@simd.i64x2_abs/neg(v)` と `@simd.i64x2_<op>(a, b)`。
///   i64x2 には仕様上 min/max/sat はない。
/// - shift 3（shl/shr_s/shr_u）は両形状とも `OpKind::V128Shift(shape, kind,
///   shift, vec, out)`（スタック順 [vec, i32]）を形状付き AST ノード
///   `MExpr::SimdI32x4Shift` / `MExpr::SimdI64x2Shift` へ写す。生成形は
///   `@simd.i32x4_shl/shr_s/shr_u(vec, shift)` と
///   `@simd.i64x2_shl/shr_s/shr_u(vec, shift)`。
///   シフト量の mod は MoonBit simd ライブラリの実装
///   （`~/.moon/lib/core/simd/simd_int_shift.mbt` の `i32x4_shl` 等は
///   `let shift = shift & 31`、`i64x2_shl` 等は `let shift = shift & 63`）が
///   行うため、呼び出し側でマスクを重ねず i32 の値をそのまま渡す。
/// - 20 命令はすべて pure（may_trap=false、memory 効果なし）なので、
///   結果が未使用なら式ごと落とす（DCE 対象）。
/// - Verifier: 単項・二項は V128→V128 / V128,V128→V128、shift は
///   vec=V128・shift=I32・out=V128。不正は LowerError。
///
/// SIMD S4f の範囲（narrow / extend / extmul / extadd_pairwise / dot 33 命令）:
/// - IR の `OpKind::V128Narrow(V128NarrowKind, a, b, out)` を
///   `MExpr::SimdNarrow(MV128NarrowKind, a, b)` へ、`V128Extend` を
///   `MExpr::SimdExtend(MV128ExtendKind, v)` へ、`V128ExtMul` を
///   `MExpr::SimdExtMul(MV128ExtMulKind, a, b)` へ、`V128ExtAddPairwise` を
///   `MExpr::SimdExtAddPairwise(MV128ExtAddKind, v)` へ、`V128Dot(a, b, out)`
///   を `MExpr::SimdDot(a, b)` へ 1 対 1 で写す。`@ssa.V128*Kind` →
///   `@moon_ast.MV128*Kind` の写像は `lower_v128_narrow_kind` /
///   `lower_v128_extend_kind` / `lower_v128_extmul_kind` /
///   `lower_v128_extadd_kind` が唯一の表（variant 名は core と同一で、
///   形状・low/high・符号/ゼロ拡張を variant 名のまま写す。文字列は合成
///   しない。実 API 名は Printer の api 表が唯一の対応表）。
/// - 生成形は実 API 名の 2 引数呼び出し（narrow / extmul / dot:
///   `@simd.i8x16_narrow_i16x8_s(a, b)` /
///   `@simd.i16x8_extmul_high_i8x16_u(a, b)` / `@simd.i32x4_dot_i16x8_s(a, b)`）
///   と 1 引数呼び出し（extend / extadd_pairwise:
///   `@simd.i16x8_extend_low_i8x16_s(v)` /
///   `@simd.i32x4_extadd_pairwise_i16x8_u(v)`）。`tools/simd_spec/moonbit_api.tsv`
///   が正。2 入力は Wasm のスタック順 a → b のまま AST へ写し、評価順も
///   a → b（narrow は a が出力の下位半分・b が上位半分、extmul は同じ
///   半分どうしの積、dot は隣接ペア積和）。
/// - narrow の飽和は core simd library が担う。core 実装
///   （`~/.moon/lib/core/simd/simd_int_extend.mbt` の `narrow_i16_to_i8_s/u` /
///   `narrow_i32_to_i16_s/u`）は `_s` では入力を符号付きと解釈して符号付き
///   範囲（[-128, 127] / [-32768, 32767]）へ、`_u` でも入力を**符号付き**と
///   解釈して [0, 255] / [0, 65535] へ飽和する（負の入力は 0）。Wasm 仕様の
///   narrow_s/u と一致し、lower は追加のマスク・飽和・再解釈を付けず実 API を
///   そのまま呼ぶ。extend / extadd_pairwise の符号/ゼロ拡張、extmul の拡張
///   乗算、dot の 2 の補数 wrap も core 実装どおりで、lower は変換を付けない。
/// - 33 命令はすべて pure（may_trap=false、memory 効果なし、movable）なので、
///   結果が未使用なら入力の計算ごと式を落とす（DCE 対象）。
/// - Verifier: narrow / extmul / dot は a・b・out が V128、extend /
///   extadd_pairwise は input・out が V128。不正は LowerError（診断には wasm
///   mnemonic `i8x16.narrow_i16x8_s` 等を使う）。
///
/// SIMD S5a の範囲（f32x4 / f64x2 の浮動小数点 SIMD 36 命令）:
/// - IR の 10 種の OpKind（`F32x4Splat` / `F64x2Splat` / `F32x4ExtractLane` /
///   `F64x2ExtractLane` / `F32x4ReplaceLane` / `F64x2ReplaceLane` / `F32x4Un` /
///   `F64x2Un` / `F32x4Bin` / `F64x2Bin`）を、AST の
///   `SimdFloatSplat` / `SimdFloatExtractLane` / `SimdFloatReplaceLane` /
///   `SimdFloatUn` / `SimdFloatBin` へ 1 対 1 で写す。`@ssa.F32UnOp` /
///   `F64UnOp`（7 演算）→ `@moon_ast.MV128FloatUnKind`（14 値）、
///   `@ssa.F32BinOp` / `F64BinOp`（8 演算）→
///   `@moon_ast.MV128FloatBinKind`（16 値）の写像は
///   `lower_f32_un_kind` / `lower_f64_un_kind` / `lower_f32_bin_kind` /
///   `lower_f64_bin_kind` が唯一の表（形状は `MV128FloatShape` で分ける）。
///   文字列は合成しない。
/// - 生成形は `@simd.f32x4_splat(x)` / `@simd.f64x2_splat(x)`、
///   `@simd.f32x4_extract_lane(v, lane)` / `@simd.f64x2_extract_lane(v, lane)`、
///   **`@simd.f32x4_replace_lane(v, x, lane)`**（実 API は
///   `(value, replacement, lane)` 順）/ `@simd.f64x2_replace_lane(v, x, lane)`、
///   `@simd.f32x4_abs/neg/sqrt/ceil/floor/trunc/nearest(v)`、
///   `@simd.f32x4_add/sub/mul/div/min/max/pmin/pmax(a, b)`（f64x2 も同様）。
///   スカラーは F32 → `Float`、F64 → `Double` で、float リテラルは Phase 6 の
///   ビット保持描画（`Float::reinterpret_from_int(<bits>)` /
///   `(<bits>L).reinterpret_as_double()`）をそのまま通す。
/// - extract_lane の戻り値は `Float` / `Double` そのものなので、整数 lane の
///   extract と違う `.reinterpret_as_int()` は付けない。splat / replace_lane
///   のスカラーも再解釈・切り詰めを付けずそのまま渡す。replace_lane の子は
///   Wasm スタック順 `(v, scalar, lane)` の順に保持し、評価順も v → scalar。
/// - min/max の NaN 伝播・符号付きゼロ、pmin/pmax の擬似 min/max（NaN・ties
///   で第 1 オペランドが勝つ）、nearest の ties-to-even は core simd library
///   （`~/.moon/lib/core/simd/simd_float.mbt` の `f32_min` / `f32_max` /
///   `f32_pmin` / `f32_pmax` / `f32_nearest_even` 等）が Wasm 仕様どおりに
///   実装しているため、lower は 1 命令 = 1 実 API 呼び出しを確定させるだけで
///   スカラー演算へ分解したり rt ヘルパを挟んだりしない。NaN・丸めのため
///   定数畳み込み・代数簡約はしない。
/// - 36 命令はすべて pure（may_trap=false、memory 効果なし、movable）なので、
///   結果が未使用なら入力の計算ごと式を落とす（DCE 対象）。
/// - Verifier: splat は scalar=F32/F64・out=V128、extract_lane は v=V128・
///   out=F32/F64、replace_lane は v=V128・scalar=F32/F64・out=V128、un/bin は
///   V128 入出力。lane 範囲（f32x4 0..3、f64x2 0..1）は LowerError。不正は
///   LowerError（診断には wasm mnemonic `f32x4.add` 等を使う）。
///
/// SIMD S5b の範囲（f32x4 / f64x2 の浮動小数点比較 12・変換 10 の 22 命令）:
/// - IR の 3 種の OpKind（`F32x4Cmp` / `F64x2Cmp` / `V128Convert`）を、AST の
///   `SimdFloatCmp` / `SimdFloatConvert` へ 1 対 1 で写す。`@ssa.FloatCmpOp`
///   （6 演算子）→ `@moon_ast.MV128FloatCmpKind`（12 値）、
///   `@ssa.V128ConvertKind`（10 値）→ `@moon_ast.MV128FloatConvertKind`
///   （10 値）の写像は `lower_f32_cmp_kind` / `lower_f64_cmp_kind` /
///   `lower_v128_convert_kind` が唯一の表（比較の形状は
///   `MV128FloatCmpKind` で分け、変換は variant 名のまま写す）。文字列は
///   合成しない。
/// - 生成形は実 API 名の呼び出し（`tools/simd_spec/moonbit_api.tsv` が正）:
///   比較は `@simd.f32x4_eq(a, b)` / `@simd.f64x2_ge(a, b)` 等の 2 引数
///   （Wasm のスタック順 a → b）、変換は
///   `@simd.f32x4_demote_f64x2_zero(v)` /
///   `@simd.i32x4_trunc_sat_f32x4_s(v)` 等の 1 引数。結果はすべて V128 の
///   まま（比較マスクをも `@rt.b2i` 等で int 化しない）。
/// - 意味論は core simd library（`~/.moon/lib/core/simd/simd_float.mbt`）が
///   Wasm 仕様どおりに実装しているため、lower は 1 命令 = 1 実 API 呼び出しを
///   確定させるだけで、スカラー演算への分解・rt ヘルパ・マスク・飽和・
///   再解釈は付けない:
///   - 比較: lane ごとに V128 の全ビット 1 / 0 のマスク。NaN は eq/lt/gt/le/ge
///     が偽・ne のみ真、`-0` と `+0` は eq で真（core の `f32x4_compare` /
///     `f64x2_compare` が IEEE 754 の比較をそのまま使う）。
///   - `demote_f64x2_zero` / `promote_low_f32x4`: 下位 2 lane を変換し、demote
///     の上位 2 lane は 0（core は `@float.Float::from_double` / `.to_double()`）。
///   - `trunc_sat_*`: trap なしの飽和切り捨て。NaN → 0、±inf / 範囲外有限値は
///     飽和、`_u` は負値 → 0、小数は 0 方向へ切り捨て（core の
///     `f32_trunc_sat_s/u` / `f64_trunc_sat_s/u`）。`f64x2` 系の上位 2 lane は
///     0（`i32x4_const(..., 0, 0)`）。
///   - `convert_*`: i32 → f32 は ties-to-even 丸め（`Float::from_int` /
///     `Float::from_uint`）、i32 → f64 は下位 2 lane を正確に変換（`.to_double()`）。
/// - 22 命令はすべて pure（may_trap=false、memory 効果なし、movable）なので、
///   結果が未使用なら入力の計算ごと式を落とす（DCE 対象）。NaN・丸め・飽和の
///   ため定数畳み込み・代数簡約はしない。
/// - Verifier: 比較は a・b・out が V128、変換は v・out が V128。不正は
///   LowerError（診断には wasm mnemonic `f32x4.eq` / `f32x4.convert_i32x4_s`
///   等を使う）。
///
/// SIMD S6b の範囲（signaling NaN の quieting）:
/// - Wasm 仕様は算術演算の NaN 結果に quiet bit が立った arithmetic NaN を
///   要求するが、core simd の `f32x4_min/max/ceil/floor/trunc/nearest` と
///   `f64x2_min/max/ceil/floor/trunc/nearest` は signaling NaN 入力のビットを
///   quieting せずに返す（`0x7fa00000` / `0x7ff4000000000000` のまま）。
///   そのため対象 12 命令（6 演算 × 2 形状）の結果を `_w2m_quiet_f32x4(...)` /
///   `_w2m_quiet_f64x2(...)` の呼び出しで包み、NaN lane にだけ quiet bit を
///   OR する（非 NaN・±0・inf・qNaN のビットは不変）。
/// - 生成形は `let v_N = _w2m_quiet_f32x4(@simd.f32x4_min(a, b))` 等の
///   1 個の let（中間 let 無し）。ヘルパ定義は `emitter_pkg.mbt` が chunk の
///   funcs に呼び出しが現れるときだけ先頭へ追加する。
/// - `pmin/pmax` は core simd の `f32x4_pmin/pmax` が JS target で signaling
///   NaN を quiet 化するため使わない。Wasm 仕様の `pmin(a, b) =
///   if b < a then b else a` / `pmax(a, b) = if b > a then b else a` を
///   比較 + `@simd.v128_bitselect` のヘルパ `_w2m_pmin_f32x4(a, b)` /
///   `_w2m_pmax_f32x4(a, b)`（f64x2 も同形）へ直接写像する。NaN 比較は
///   false なので a が返り、signaling NaN のビットも quiet 化されず保持される。
/// - 対象外は包まない: `abs/neg`（ビット演算）、`add/sub/mul/div/sqrt`
///   （ハードウェアが quiet 化）。
/// - 包装後も式は pure（副作用なし）なので、未使用の結果は入力ごと DCE され、
///   ヘルパ呼び出しも生成されない。
///
/// Phase 3 の範囲（継続）:
/// - `block` / `loop` / `if` を MoonBit の構造化制御（ラベル付き block /
///   ラベル付き `while true` / 文 `if`）へ lower する。
/// - `br` / `br_if` / `br_table` を `break` / `continue` / `return` と
///   結果 slot への並列コピーへ lower する。
/// - 領域の多値 params/results（Wasm 部分 + 状態部分）を slot 変数で運搬する。
/// - `return` / `yield` / `unreachable` を尊重し、多値関数結果はタプルで返す。
///
/// 方針:
/// - 1 演算 = 1 文を原則とし、純粋で未使用の値は決定論的に落とす（§8.5）。
/// - ラベルは「分岐が実際にそのラベルをターゲットにした場合だけ」生成する
///   （MoonBit の未使用ラベル警告を出さない）。
/// - 状態 slot（`let mut l_<idx>`）は「実際に読まれる場合だけ」宣言し、
///   書くだけの slot は宣言も代入も出さない（未使用可変変数警告を出さない）。
///   状態 slot は `LocalSet`/`LocalTee` の位置で即時に更新し、領域入口は
///   slot から読み、分岐・出口では状態 slot へ書き戻さない（Phase 12c）。
/// - 並列コピー: 値結果 slot へのコピーでは、ソースは SSA 値の不変な名前、
///   出力先は slot 変数で、両者は種類が異なるため、順序どおりの単純コピーで
///   並列性が保たれる（同一 slot への二重書き込みは Verifier の arity 一致で起きない）。
/// - 未対応形状は内部 panic ではなく `LowerError`（§1.6）。

///|
pub(all) suberror LowerError {
  LowerError(String)
}

///|
/// 分岐先の種別。`Block`/`If` への分岐は脱出、`Loop` への分岐は continue。
priv enum DestKind {
  KBlock
  KLoop
  KIf
}

///|
/// コード生成時の分岐先記述。ラベル ID から MoonBit のラベル名・
/// 結果（またはループ引数）slot 名を引くための情報。
priv struct BranchDest {
  label : Int32
  kind : DestKind
  // Block/If: 結果 slot 名（Wasm 値結果の個数ぶん。不要位置は ""）
  // Loop: パラメータ slot 名（Wasm params の個数ぶん。不要位置は ""）
  value_slots : Array[String]
  // MoonBit のラベル名（`~` を除く）
  moon_label : String
}

///|
/// 領域の種別（lower 内部）。
priv enum LRKind {
  LBody
  LBlock
  LLoop
  LIf
}

///|
/// lower の作業コンテキスト。
priv struct LowerCtx {
  f : @ssa.Func
  fname : String
  p_count : Int32
  n_values : Int32
  n_locals : Int32
  state_types : Array[@ssa.SType]
  // 可変 local 判定ビットマップ（O(1) 参照、Phase 22 R22-02）
  is_mutable : FixedArray[Bool]
  // 合成ゼロ初期化の値 ID → 可変 local 添字（可変 local の init のみ。他は -1）
  init_local : FixedArray[Int32]
  // 解析結果（liveness / slot 読み）
  needed : FixedArray[Bool]
  slot_read : FixedArray[Bool]
  label_used : Map[Int32, Bool]
  // コード生成時に「その値の名前が現在のスコープに定義済みか」
  defined : FixedArray[Bool]
  seen_labels : Map[Int32, Bool]
  struct_pos : Map[Int32, Bool]
  completes_cache : Map[(Int32, Int32), Bool]
  mut changed : Bool
  // SIMD S7b: v128 メモリ式用の `_w2m_mem_data` 束縛のモード。
  // 0 = 束縛なし、1 = immutable `let`、2 = mutable `let mut`（call 後に再読込）。
  mut mem_data_mode : Int32
  // Phase 10: メモリ最適化（addr / bce / licm）の計画。
  memory_plan : @ssa_pass.MemoryPlan
  licm_plan : @ssa_pass.LicmPlan
  hoist_skip : Map[Int32, Bool]
  // Phase 11: 式復元（expr）の計画と、インライン化する値の展開式。
  // `inline_expr[v]` があれば use_expr は Var ではなくその式を返す。
  expr_plan : @ssa_pass.ExprPlan
  inline_expr : FixedArray[@moon_ast.MExpr?]
  // Phase 12 (P10-5): 直接 call 対象（func_idx -> true）と適用件数。
  direct_callees : Map[Int32, Bool]
  mut direct_calls : Int32
  mut indirect_calls : Int32
  // Phase 12 (P10-6): ループ内 store 末尾化の計画と、本体から省く store の pos。
  loop_store_sink_plan : @ssa_pass.LoopStoreSinkPlan
  sink_skip : Map[Int32, Bool]
  mem_shared : Bool
  fast_memory : Bool
  enable_expr : Bool
  // Phase 19 (B): i64 demanded-bits 計画（下位 32bit だけを Int で計算）。
  demand_i64_plan : @ssa_pass.DemandI64Plan
}

///|
/// Phase 10/11: lower 時のメモリ・ループ・式復元の最適化オプション。
/// 既定は全 OFF（生成コード不変）。
pub(all) struct LowerMemOpts {
  enable_addr : Bool
  enable_bce : Bool
  enable_licm : Bool
  // Phase 11: 式復元（単一使用の純粋・非 trap 式を使用箇所へ展開する）。
  enable_expr : Bool
  // Phase 19 (B): i64 の下位 32bit だけを観測する演算を Int で計算する。
  enable_demand_i64 : Bool
  // Phase 12 (P10-5): 同一 chunk の非 override 定義関数への直接 `call` を
  // `f_<func_idx>(rt, args...)` で lower する対象。キーは wasm 関数 index。
  // 空（既定）なら従来どおり `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)`。
  direct_callees : Map[Int32, Bool]
  // Phase 12 (P10-6): ループ内 store の末尾 1 回化（store-elim 規則で有効化）。
  enable_store_sink : Bool
  // shared メモリでは他スレッドがループ内 store を観測し得るため末尾化しない。
  mem_shared : Bool
  has_memory : Bool
  mem_min_pages : Int32
  // Opt-in unchecked memory mode for trusted workloads: skips bounds checks
  // and lowers non-negative offsets to direct address addition.
  fast_memory : Bool
  // Phase 19: counted-loop guard versioning and replication factor.
  loop_guarded : Bool
  loop_factor : LoopFactor
}

///|
pub fn LowerMemOpts::none() -> LowerMemOpts {
  {
    enable_addr: false,
    enable_bce: false,
    enable_licm: false,
    enable_expr: false,
    enable_demand_i64: false,
    direct_callees: Map([]),
    enable_store_sink: false,
    mem_shared: false,
    has_memory: false,
    mem_min_pages: 0,
    fast_memory: false,
    loop_guarded: false,
    loop_factor: LoopFactor::One,
  }
}

///|
/// Phase 10/11: lower が実際に適用した最適化の件数と不適用理由。
pub(all) struct LowerStats {
  addr_applied : Int32
  bce_applied : Int32
  licm_applied : Int32
  // Phase 11: 式復元で let を省いた値の計画件数（`expr_plan.applied`）。
  expr_applied : Int32
  // Phase 19 (B): i64 demanded-bits で狭めた定義と wrap の数。
  demand_i64_applied : Int32
  // Phase 12 (P10-5): 直接 call 化 / fn_sig 経由 call の件数。
  direct_calls : Int32
  indirect_calls : Int32
  // Phase 12 (P10-6): ループ内 store を末尾 1 回化した件数。
  store_sink_applied : Int32
  // Phase 19 (C): counted-loop の guard 適用ループ数・複製適用ループ数・
  // 生成したコピー総数。`ssa_simplify_applied` の loop-* キーへ渡す。
  loop_guard_applied : Int32
  loop_unroll_applied : Int32
  loop_copies : Int32
  rejected : Array[(String, Int32)]
}

///|
fn make_ctx(
  fname : String,
  f : @ssa.Func,
  opts : LowerMemOpts,
  plans : @ssa_pass.PrecomputedPlans,
) -> LowerCtx raise LowerError {
  let p_count = f.params.length()
  let n_values = f.values.length()
  let n_locals = p_count + f.locals.length()
  let shape = func_shape(fname, f)
  if n_values < p_count {
    raise LowerError(
      "invalid func shape: param count \{p_count} exceeds the value table \{n_values} (\{shape})",
    )
  }
  for i, ty in f.params {
    if f.values[i] != ty {
      raise LowerError(
        "param \{i} type \{ssa_type_name(f.values[i])} in the value table does not match the signature type \{ssa_type_name(ty)} (\{shape})",
      )
    }
  }
  // 関数本体領域の形（design §4.1 の関数本体例外）。
  if f.body.label is Some(_) ||
    f.body.params.length() != 0 ||
    f.body.param_values.length() != 0 ||
    f.body.value_param_count != 0 {
    raise LowerError(
      "phase 4 only lowers an unlabeled function-body region with no block params: \{region_shape(f.body)} (\{shape})",
    )
  }
  if f.body.results.length() != f.results.length() ||
    f.body.value_result_count != f.results.length() {
    raise LowerError(
      "function-body region results \{ssa_types_str(f.body.results)} (value_results=\{f.body.value_result_count}) do not match function results \{ssa_types_str(f.results)}: \{shape}",
    )
  }
  for i, ty in f.body.results {
    if ty != f.results[i] {
      raise LowerError(
        "function-body region result \{i} type \{ssa_type_name(ty)} does not match function result type \{ssa_type_name(f.results[i])}: \{shape}",
      )
    }
  }
  // mutable_locals の範囲・昇順・一意。同時に O(1) 判定ビットマップを構築。
  let is_mutable = FixedArray::make(n_locals, false)
  for i, idx in f.mutable_locals {
    check_local_index(fname, idx, n_locals)
    if i > 0 && f.mutable_locals[i - 1] >= idx {
      raise LowerError(
        "mutable_locals must be strictly ascending and unique (got \{idx} after \{f.mutable_locals[i - 1]}) in \{fname}",
      )
    }
    is_mutable[idx] = true
  }
  let state_types : Array[@ssa.SType] = []
  for idx in f.mutable_locals {
    state_types.push(local_type_at(f, p_count, idx))
  }
  // local_inits の形（昇順・一意・型一致）と、合成 init 演算の対応検査。
  let init_local = FixedArray::make(n_values, -1)
  let has_local_init = FixedArray::make(n_locals, false)
  let mut prev_init_idx : Int32 = -1
  for entry in f.local_inits {
    let (idx, vid) = entry
    check_local_index(fname, idx, n_locals)
    check_value_id(vid, n_values, "local init value in \{fname}")
    if vid.index < p_count {
      raise LowerError(
        "local init value v_\{vid.index} must not be a function argument in \{fname}",
      )
    }
    if idx <= prev_init_idx {
      raise LowerError(
        "local_inits must be strictly ascending by local index (got \{idx} after \{prev_init_idx}) in \{fname}",
      )
    }
    prev_init_idx = idx
    check_value_type(
      fname,
      f,
      vid,
      local_type_at(f, p_count, idx),
      "local init value",
    )
    has_local_init[idx] = true
    if is_mutable[idx] {
      init_local[vid.index] = idx
    }
  }
  for idx in f.mutable_locals {
    if idx >= p_count && !has_local_init[idx] {
      raise LowerError(
        "invalid func shape: mutable local l_\{idx} has no synthetic zero-init in local_inits (\{shape})",
      )
    }
  }
  // 本体先頭の合成 init 演算（pos<0）が local_inits と 1:1 対応することを検査する。
  let mut init_index : Int32 = 0
  let mut seen_real = false
  for op in f.body.ops {
    if op.pos >= 0 {
      seen_real = true
      continue
    }
    if seen_real {
      raise LowerError(
        "synthetic init op (pos \{op.pos}) must precede all instructions in \{fname}",
      )
    }
    if init_index >= f.local_inits.length() {
      raise LowerError(
        "unexpected synthetic init op (pos \{op.pos}) in \{fname}",
      )
    }
    let pair = f.local_inits[init_index.to_int()]
    if op.pos != -1 - init_index {
      raise LowerError(
        "synthetic init pos \{op.pos} != expected \{-1 - init_index} in \{fname}",
      )
    }
    match op.kind {
      @ssa.Const(lit, out) => {
        if out.index != pair.1.index {
          raise LowerError(
            "synthetic init output v_\{out.index} != local_inits[\{init_index}] value v_\{pair.1.index} in \{fname}",
          )
        }
        if !lower_zero_lit_ok(lit) {
          raise LowerError(
            "synthetic init for local l_\{pair.0} must be a zero literal in \{fname}",
          )
        }
      }
      _ => raise LowerError("synthetic init op must be Const (in \{fname})")
    }
    init_index = init_index + 1
  }
  if init_index != f.local_inits.length() {
    raise LowerError(
      "Func.local_inits has \{f.local_inits.length()} entries but body has \{init_index} synthetic init op(s) in \{fname}",
    )
  }
  // Phase 2a と同じく、可変 local の slot は常に宣言・更新する
  // （構造化制御の join / loop 運搬で必要になる。未使用 slot の警告は生成
  // パッケージ側の warnings 設定で抑止する。design §8.5 の DCE は値 let のみ）。
  let slot_read = FixedArray::make(n_locals, false)
  for idx in f.mutable_locals {
    slot_read[idx] = true
  }
  // Phase 22 (R22-07): Verify PrecomputedPlans provenance (IR fingerprint + config)
  // before reusing any cached plan; fall back to fresh computation on any mismatch.
  let plans_match_func = plans.matches_func(f)
  let memory_plan = match
    plans.valid_memory(
      plans_match_func,
      opts.has_memory,
      opts.mem_min_pages,
      opts.enable_addr,
      opts.enable_bce,
    ) {
    Some(p) => p
    None =>
      @ssa_pass.plan_memory(f, {
        has_memory: opts.has_memory,
        mem_min_pages: opts.mem_min_pages,
        enable_addr: opts.enable_addr,
        enable_bce: opts.enable_bce,
      })
  }
  let licm_plan = match plans.valid_licm(plans_match_func, opts.enable_licm) {
    Some(p) => p
    None => @ssa_pass.plan_licm(f, opts.enable_licm)
  }
  let demand_i64_plan = match
    plans.valid_demand_i64(plans_match_func, opts.enable_demand_i64) {
    Some(p) => p
    None => @ssa_pass.plan_demand_i64(f, opts.enable_demand_i64)
  }
  // Phase 11: 式復元は LICM の hoist 対象を除外して計画する（LICM 優先）。
  let expr_plan = match
    plans.valid_expr(plans_match_func, opts.enable_expr, opts.enable_licm) {
    Some(p) => p
    None =>
      @ssa_pass.plan_expr(f, opts.enable_expr, licm_plan.hoisted_positions())
  }
  // Phase 12 (P10-6): ループ内 store の末尾 1 回化計画。IR は変更しない。
  let loop_store_sink_plan = @ssa_pass.plan_loop_store_sink(
    f,
    opts.enable_store_sink,
    opts.has_memory,
    opts.mem_min_pages,
    opts.mem_shared,
  )
  let sink_skip : Map[Int32, Bool] = Map([])
  loop_store_sink_plan.entries.each(fn(_loop_pos, entry) {
    sink_skip[entry.store_pos] = true
  })
  {
    f,
    fname,
    p_count,
    n_values,
    n_locals,
    state_types,
    is_mutable,
    init_local,
    needed: FixedArray::make(n_values, false),
    slot_read,
    label_used: Map([]),
    defined: FixedArray::make(n_values, false),
    seen_labels: Map([]),
    struct_pos: Map([]),
    completes_cache: Map([]),
    changed: false,
    mem_data_mode: 0,
    memory_plan,
    licm_plan,
    hoist_skip: Map([]),
    expr_plan,
    inline_expr: FixedArray::make(n_values, None),
    direct_callees: opts.direct_callees,
    direct_calls: 0,
    indirect_calls: 0,
    loop_store_sink_plan,
    sink_skip,
    mem_shared: opts.mem_shared,
    fast_memory: opts.fast_memory,
    enable_expr: opts.enable_expr,
    demand_i64_plan,
  }
}

///|
fn LowerCtx::value_name(self : LowerCtx, id : @ssa.ValueId) -> String {
  value_name(id, self.p_count)
}

///|
fn LowerCtx::mark_needed(
  self : LowerCtx,
  id : @ssa.ValueId,
  what : String,
) -> Unit raise LowerError {
  check_value_id(id, self.n_values, "\{what} in \{self.fname}")
  if !self.needed[id.index] {
    self.needed[id.index] = true
    self.changed = true
  }
}

///|
fn LowerCtx::mark_slot_read(self : LowerCtx, idx : Int32) -> Unit {
  if !self.slot_read[idx] {
    self.slot_read[idx] = true
    self.changed = true
  }
}

///|
fn LowerCtx::state_local(self : LowerCtx, pos : Int32) -> Int32 {
  self.f.mutable_locals[pos]
}

///|
/// SSI 型 → MoonBit 型。Phase 4 の対象は `i32` / `i64`、S2 で `v128`
/// （MoonBit builtin の `V128`）を追加する（`Bool` は比較・eqz の中間表現で、
/// SSI の値型には現れない）。それ以外は LowerError（黙って Int 等へ
/// 変換しない）。
fn lower_type(
  _fname : String,
  _what : String,
  ty : @ssa.SType,
) -> @moon_ast.MType {
  match ty {
    I32 => @moon_ast.Int
    I64 => @moon_ast.Int64
    F32 => @moon_ast.Float
    F64 => @moon_ast.Double
    V128 => @moon_ast.V128
    // Phase 7-ref: funcref/externref は Legacy と同じ Int（null=-1 sentinel）で
    // 運搬する。
    FuncRef | ExternRef => @moon_ast.Int
  }
}

///|
/// lower 可能な型か（i32/i64、Phase 6 の f32/f64、S2 の v128）。
fn is_lowerable_type(ty : @ssa.SType) -> Bool {
  match ty {
    I32 | I64 | F32 | F64 | V128 | FuncRef | ExternRef => true
  }
}

///|
/// 診断用の SSI 型名（dump と同じ小文字表記）。
fn ssa_type_name(ty : @ssa.SType) -> String {
  match ty {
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
/// 診断用の型列表記（例: `[i32, i32]`）。
fn ssa_types_str(types : Array[@ssa.SType]) -> String {
  let sb = StringBuilder()
  sb.write_char('[')
  for i, ty in types {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(ssa_type_name(ty))
  }
  sb.write_char(']')
  sb.to_string()
}

///|
/// 診断用の関数形状。LowerError に含めて「どの Func が未対応だったか」を特定する。
fn func_shape(name : String, f : @ssa.Func) -> String {
  let sb = StringBuilder()
  sb.write_string("func ")
  sb.write_string(name)
  sb.write_string(" params=")
  sb.write_string(ssa_types_str(f.params))
  sb.write_string(" results=")
  sb.write_string(ssa_types_str(f.results))
  sb.write_string(" locals=")
  sb.write_string(f.locals.length().to_string())
  sb.write_string(" mutable_locals=")
  sb.write_string(f.mutable_locals.length().to_string())
  sb.to_string()
}

///|
/// 診断用の領域形状。
fn region_shape(r : @ssa.Region) -> String {
  let sb = StringBuilder()
  sb.write_string("region label=")
  match r.label {
    Some(label) => {
      sb.write_string("L")
      sb.write_string(label.index.to_string())
    }
    None => sb.write_string("none")
  }
  sb.write_string(" params=")
  sb.write_string(ssa_types_str(r.params))
  sb.write_string(" param_values=")
  sb.write_string(r.param_values.length().to_string())
  sb.write_string(" results=")
  sb.write_string(ssa_types_str(r.results))
  sb.write_string(" value_params=")
  sb.write_string(r.value_param_count.to_string())
  sb.write_string(" value_results=")
  sb.write_string(r.value_result_count.to_string())
  sb.to_string()
}

///|
/// 二項演算が trap し得るか（design §4.5）。IR の `BinOp::may_trap` と同じ判定で、
/// lower は trap し得る演算の結果が未使用でも文を残す（DCE で効果を消さない）。
fn bin_may_trap(op : @ssa.BinOp) -> Bool {
  op.may_trap()
}

///|
/// 単項演算が trap し得るか（Phase 6 の trunc 変換 8 種のみ）。
/// lower は trap し得る単項の結果が未使用でも文を残す（Bin と同じ）。
fn un_may_trap(op : @ssa.UnOp) -> Bool {
  op.may_trap()
}

///|
/// 二項演算のオペランド型と結果型（lower/検証の唯一の情報源）。
fn bin_operand_types(op : @ssa.BinOp) -> (@ssa.SType, @ssa.SType, @ssa.SType) {
  match op {
    I32Add
    | I32Sub
    | I32Mul
    | I32DivS
    | I32DivU
    | I32RemS
    | I32RemU
    | I32And
    | I32Or
    | I32Xor
    | I32Shl
    | I32ShrS
    | I32ShrU
    | I32Rotl
    | I32Rotr => (I32, I32, I32)
    I64Add
    | I64Sub
    | I64Mul
    | I64DivS
    | I64DivU
    | I64RemS
    | I64RemU
    | I64And
    | I64Or
    | I64Xor
    | I64Shl
    | I64ShrS
    | I64ShrU
    | I64Rotl
    | I64Rotr => (I64, I64, I64)
    // Phase 6: float 二項（f32 は Float、f64 は Double）。
    F32Add | F32Sub | F32Mul | F32Div | F32Min | F32Max | F32Copysign =>
      (F32, F32, F32)
    F64Add | F64Sub | F64Mul | F64Div | F64Min | F64Max | F64Copysign =>
      (F64, F64, F64)
    // SIMD S1/S4a: v128 のビット演算（xor/and/andnot/or）と swizzle は
    // v128, v128 -> v128（trap しない）。
    V128Xor | V128And | V128AndNot | V128Or | I8x16Swizzle => (V128, V128, V128)
    // SIMD S4b: i8x16 の二項整数演算 11 命令も v128, v128 -> v128。
    I8x16Add
    | I8x16AddSatS
    | I8x16AddSatU
    | I8x16Sub
    | I8x16SubSatS
    | I8x16SubSatU
    | I8x16MinS
    | I8x16MinU
    | I8x16MaxS
    | I8x16MaxU
    | I8x16AvgrU
    // SIMD S4d: i16x8 の二項整数演算 13 命令も v128, v128 -> v128。
    | I16x8Q15MulrSatS
    | I16x8Add
    | I16x8AddSatS
    | I16x8AddSatU
    | I16x8Sub
    | I16x8SubSatS
    | I16x8SubSatU
    | I16x8Mul
    | I16x8MinS
    | I16x8MinU
    | I16x8MaxS
    | I16x8MaxU
    | I16x8AvgrU
    // SIMD S4e: i32x4 の二項 7 命令と i64x2 の二項 3 命令も
    // v128, v128 -> v128。
    | I32x4Add
    | I32x4Sub
    | I32x4Mul
    | I32x4MinS
    | I32x4MinU
    | I32x4MaxS
    | I32x4MaxU
    | I64x2Add
    | I64x2Sub
    | I64x2Mul => (V128, V128, V128)
  }
}

///|
/// 単項演算のオペランド型と結果型（lower/検証の唯一の情報源。design §4.3）。
/// `I64Eqz` / `I32WrapI64` は結果が i32、`I64ExtendI32S/U` は結果が i64。
fn un_operand_types(op : @ssa.UnOp) -> (@ssa.SType, @ssa.SType) {
  match op {
    I32Clz | I32Ctz | I32Popcnt | I32Eqz => (I32, I32)
    I64Clz | I64Ctz | I64Popcnt => (I64, I64)
    I64Eqz => (I64, I32)
    I32WrapI64 => (I64, I32)
    I32Extend8S | I32Extend16S => (I32, I32)
    I64Extend8S | I64Extend16S | I64Extend32S => (I64, I64)
    I64ExtendI32S | I64ExtendI32U => (I32, I64)
    // Phase 6: f32/f64 の単項算術。
    F32Abs | F32Neg | F32Ceil | F32Floor | F32Trunc | F32Nearest | F32Sqrt =>
      (F32, F32)
    F64Abs | F64Neg | F64Ceil | F64Floor | F64Trunc | F64Nearest | F64Sqrt =>
      (F64, F64)
    // Phase 6: 整数 → float 変換。
    F32ConvertI32S | F32ConvertI32U => (I32, F32)
    F32ConvertI64S | F32ConvertI64U => (I64, F32)
    F64ConvertI32S | F64ConvertI32U => (I32, F64)
    F64ConvertI64S | F64ConvertI64U => (I64, F64)
    // Phase 6: float → 整数の trunc（may_trap）。
    I32TruncF32S | I32TruncF32U => (F32, I32)
    I32TruncF64S | I32TruncF64U => (F64, I32)
    I64TruncF32S | I64TruncF32U => (F32, I64)
    I64TruncF64S | I64TruncF64U => (F64, I64)
    // Phase 14: scalar trunc_sat（saturating）。
    I32TruncSatF32S | I32TruncSatF32U => (F32, I32)
    I32TruncSatF64S | I32TruncSatF64U => (F64, I32)
    I64TruncSatF32S | I64TruncSatF32U => (F32, I64)
    I64TruncSatF64S | I64TruncSatF64U => (F64, I64)
    // Phase 6: 幅変換とビット再解釈。
    F32DemoteF64 => (F64, F32)
    F64PromoteF32 => (F32, F64)
    I32ReinterpretF32 => (F32, I32)
    I64ReinterpretF64 => (F64, I64)
    F32ReinterpretI32 => (I32, F32)
    F64ReinterpretI64 => (I64, F64)
    // SIMD S4a: v128.not は v128 -> v128。
    V128Not => (V128, V128)
    // SIMD S4b: i8x16 の単項整数演算 3 命令は v128 -> v128。
    I8x16Abs | I8x16Neg | I8x16Popcnt => (V128, V128)
    // SIMD S4d: i16x8 の単項整数演算 2 命令も v128 -> v128。
    I16x8Abs | I16x8Neg => (V128, V128)
    // SIMD S4e: i32x4 / i64x2 の単項整数演算 4 命令も v128 -> v128。
    I32x4Abs | I32x4Neg | I64x2Abs | I64x2Neg => (V128, V128)
  }
}

///|
/// SIMD S4b: `@ssa.ShiftKind` → `@moon_ast.MShiftKind` の 1 対 1 写像。
/// シフト量の mod（i8x16 は 8、i16x8 は 16、i32x4 は 32、i64x2 は 64）は
/// ライブラリ側で行うため、Printer は
/// `@simd.<shape>_shl/shr_s/shr_u(vec, shift)` を直接描画する。
fn lower_shift_kind(kind : @ssa.ShiftKind) -> @moon_ast.MShiftKind {
  match kind {
    Shl => @moon_ast.Shl
    ShrS => @moon_ast.ShrS
    ShrU => @moon_ast.ShrU
  }
}

///|
/// SIMD S4b/S4d/S4e: 形状付きベクタ shift を AST の形状付きノードへ写す。
/// `@ssa.ShiftShape` が i8x16 / i16x8 / i32x4 / i64x2 を区別するため、生成形は
/// `@simd.i8x16_shl(...)` / `@simd.i16x8_shl(...)` / `@simd.i32x4_shl(...)` /
/// `@simd.i64x2_shl(...)` に確定する。シフト量は i32 のまま渡し、幅 mod の
/// マスク（`& 7` / `& 15` / `& 31` / `& 63`）はライブラリ実装に任せる。
fn lower_v128_shift_expr(
  shape : @ssa.ShiftShape,
  kind : @ssa.ShiftKind,
  value : @moon_ast.MExpr,
  shift : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match shape {
    I8x16 => @moon_ast.SimdI8x16Shift(lower_shift_kind(kind), value, shift)
    I16x8 => @moon_ast.SimdI16x8Shift(lower_shift_kind(kind), value, shift)
    I32x4 => @moon_ast.SimdI32x4Shift(lower_shift_kind(kind), value, shift)
    I64x2 => @moon_ast.SimdI64x2Shift(lower_shift_kind(kind), value, shift)
  }
}

///|
/// SIMD extract_lane の (入力型, 出力型, lane 数)。S2 は 6 shape
/// （i8x16/i16x8 の S/U と i32x4/i64x2）を扱う。型規則は @ssa の
/// `extract_result_type` / `lane_count` を唯一の情報源とする。
fn v128_lane_shape(kind : @ssa.V128LaneKind) -> (@ssa.SType, @ssa.SType, Int32) {
  (V128, kind.extract_result_type(), kind.lane_count())
}

///|
/// 比較演算のオペランド型と結果型（lower/検証の唯一の情報源）。結果は常に i32。
fn cmp_operand_types(op : @ssa.CmpOp) -> (@ssa.SType, @ssa.SType, @ssa.SType) {
  match op {
    I32Eq
    | I32Ne
    | I32LtS
    | I32LtU
    | I32GtS
    | I32GtU
    | I32LeS
    | I32LeU
    | I32GeS
    | I32GeU => (I32, I32, I32)
    I64Eq
    | I64Ne
    | I64LtS
    | I64LtU
    | I64GtS
    | I64GtU
    | I64LeS
    | I64LeU
    | I64GeS
    | I64GeU => (I64, I64, I32)
    // Phase 6: float 比較。結果は i32 0/1。
    F32Eq | F32Ne | F32Lt | F32Gt | F32Le | F32Ge => (F32, F32, I32)
    F64Eq | F64Ne | F64Lt | F64Gt | F64Le | F64Ge => (F64, F64, I32)
  }
}

///|
/// 診断用の lane 幅名（wasm の命令接頭辞と同じ小文字表記。S/U は区別しない）。
fn v128_lane_kind_name(kind : @ssa.V128LaneKind) -> String {
  kind.shape_name()
}

///|
/// 診断用の extract_lane mnemonic（`_s` / `_u` を区別する）。
fn v128_extract_mnemonic(kind : @ssa.V128LaneKind) -> String {
  kind.extract_mnemonic()
}

///|
/// @ssa の lane 種別 → @moon_ast の lane 幅。extract 以外の lane 命令は
/// S/U の区別が無いため、幅だけを AST へ渡す（decode は i8x16/i16x8 に
/// ついて U を正準に発行するが、S が来ても同じ幅として扱う）。
fn lower_lane_kind(kind : @ssa.V128LaneKind) -> @moon_ast.MLaneKind {
  match kind {
    I8x16S | I8x16U => @moon_ast.I8x16
    I16x8S | I16x8U => @moon_ast.I16x8
    I32x4 => @moon_ast.I32x4
    I64x2 => @moon_ast.I64x2
  }
}

///|
/// @ssa の lane 種別 → @moon_ast の extract 形状（S/U を保存する）。
fn lower_extract_kind(kind : @ssa.V128LaneKind) -> @moon_ast.MLaneExtractKind {
  match kind {
    I8x16S => @moon_ast.I8x16S
    I8x16U => @moon_ast.I8x16U
    I16x8S => @moon_ast.I16x8S
    I16x8U => @moon_ast.I16x8U
    I32x4 => @moon_ast.I32x4
    I64x2 => @moon_ast.I64x2
  }
}

///|
/// Phase 7-memory-1 / SIMD S3a: `@ssa.LoadKind` →
/// `@moon_ast.MMemLoadKind` の 1 対 1 写像。
/// 幅・符号・結果型の情報源は `internal/ssa` の `LoadKind` 側に置き、lower で
/// 再実装しない（`result_type()` / `width()` は validate_op が使う）。
/// `V128Load` だけは Printer が `@simd.v128_load` の生成形へ分岐する。
fn lower_load_kind(kind : @ssa.LoadKind) -> @moon_ast.MMemLoadKind {
  match kind {
    I32Load => @moon_ast.I32
    I64Load => @moon_ast.I64
    F32Load => @moon_ast.F32
    F64Load => @moon_ast.F64
    I32Load8S => @moon_ast.I32S8
    I32Load8U => @moon_ast.I32U8
    I32Load16S => @moon_ast.I32S16
    I32Load16U => @moon_ast.I32U16
    I64Load8S => @moon_ast.I64S8
    I64Load8U => @moon_ast.I64U8
    I64Load16S => @moon_ast.I64S16
    I64Load16U => @moon_ast.I64U16
    I64Load32S => @moon_ast.I64S32
    I64Load32U => @moon_ast.I64U32
    V128Load => @moon_ast.V128
    // SIMD S3b: 拡張 load 6（すべて 8B）。
    V128Load8x8S => @moon_ast.V128Load8x8S
    V128Load8x8U => @moon_ast.V128Load8x8U
    V128Load16x4S => @moon_ast.V128Load16x4S
    V128Load16x4U => @moon_ast.V128Load16x4U
    V128Load32x2S => @moon_ast.V128Load32x2S
    V128Load32x2U => @moon_ast.V128Load32x2U
    // SIMD S3b: splat 4（1/2/4/8B）。
    V128Load8Splat => @moon_ast.V128Load8Splat
    V128Load16Splat => @moon_ast.V128Load16Splat
    V128Load32Splat => @moon_ast.V128Load32Splat
    V128Load64Splat => @moon_ast.V128Load64Splat
    // SIMD S3b: zero 2（4/8B）。
    V128Load32Zero => @moon_ast.V128Load32Zero
    V128Load64Zero => @moon_ast.V128Load64Zero
  }
}

///|
/// SIMD S3b: `@ssa.LoadLaneKind` → `@moon_ast.MMemLaneKind` の 1 対 1 写像。
/// 幅（1/2/4/8B）と lane 数（16/8/4/2）の情報源は `internal/ssa` 側に置き、
/// lower で再実装しない。
fn lower_load_lane_kind(kind : @ssa.LoadLaneKind) -> @moon_ast.MMemLaneKind {
  match kind {
    V128Load8Lane => @moon_ast.Lane8
    V128Load16Lane => @moon_ast.Lane16
    V128Load32Lane => @moon_ast.Lane32
    V128Load64Lane => @moon_ast.Lane64
  }
}

///|
/// SIMD S3b: `@ssa.StoreLaneKind` → `@moon_ast.MMemLaneKind` の 1 対 1 写像。
fn lower_store_lane_kind(kind : @ssa.StoreLaneKind) -> @moon_ast.MMemLaneKind {
  match kind {
    V128Store8Lane => @moon_ast.Lane8
    V128Store16Lane => @moon_ast.Lane16
    V128Store32Lane => @moon_ast.Lane32
    V128Store64Lane => @moon_ast.Lane64
  }
}

///|
/// Phase 7-memory-1 / SIMD S3a: `@ssa.StoreKind` →
/// `@moon_ast.MMemStoreKind` の 1 対 1 写像。sub-width store の値型 truncate は
/// Printer が Legacy と同じ `.to_int()` を付ける（i64.store8/16/32）。
/// `V128Store` だけは Printer が `@simd.v128_store` の生成形へ分岐する。
fn lower_store_kind(kind : @ssa.StoreKind) -> @moon_ast.MMemStoreKind {
  match kind {
    I32Store => @moon_ast.I32
    I64Store => @moon_ast.I64
    F32Store => @moon_ast.F32
    F64Store => @moon_ast.F64
    I32Store8 => @moon_ast.I32_8
    I32Store16 => @moon_ast.I32_16
    I64Store8 => @moon_ast.I64_8
    I64Store16 => @moon_ast.I64_16
    I64Store32 => @moon_ast.I64_32
    V128Store => @moon_ast.V128
  }
}

///|
/// Phase 10: メモリ計画を反映した `MMemArg`。
fn lower_memarg_plan(
  memarg : @ssa.MemArg,
  plan : @ssa_pass.MemOpPlan,
  fast_memory : Bool,
) -> @moon_ast.MMemArg {
  {
    align: memarg.align,
    offset: memarg.offset,
    addr_mode: if plan.elide_addr || (fast_memory && memarg.offset >= 0) {
      @moon_ast.AddrDirect
    } else {
      @moon_ast.AddrMemAddr
    },
    check_mode: if plan.unchecked || fast_memory {
      @moon_ast.AccessUnchecked
    } else {
      @moon_ast.AccessChecked
    },
  }
}

///|
/// Runtime ヘルパ呼び出し（`@rt.<name>(args...)`）。
fn rt_call(name : String, args : Array[@moon_ast.MExpr]) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var(name), args)
}

///|
/// Phase 7-call: 同一モジュール内の定義関数への直接呼び出しの式を組み立てる。
/// 生成形は `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)`。
/// callee は `Runtime` の関数テーブル `fn_sig_<sig_id>` の `<slot>` 要素で、
/// Legacy `emit_call_expr` / boot の関数登録テーブルと同じ経路を引く。
/// `args` は Wasm の引数順（左から右）のまま渡し、`rt` を第 1 引数として
/// 先頭に付ける。Printer は callee が `Var` 以外のとき括弧で包む。
fn lower_call_expr(
  sig_id : Int32,
  slot : Int32,
  args : Array[@moon_ast.MExpr],
) -> @moon_ast.MExpr {
  let callee : @moon_ast.MExpr = @moon_ast.Index(
    @moon_ast.Field(@moon_ast.Var("rt"), "fn_sig_" + sig_id.to_string()),
    @moon_ast.Lit(@moon_ast.MI32(slot)),
  )
  let call_args : Array[@moon_ast.MExpr] = [@moon_ast.Var("rt")]
  for arg in args {
    call_args.push(arg)
  }
  @moon_ast.Call(callee, call_args)
}

///|
/// Phase 12 (P10-5): 同一 chunk の非 override 定義関数への直接呼び出し。
/// 生成形は Legacy `emit_call_expr` の直接 call と同じ `f_<func_idx>(rt, args...)`。
/// `rt` を第 1 引数に付ける。呼び出し先は同じ chunk package に定義済み。
fn lower_direct_call_expr(
  func_idx : Int32,
  args : Array[@moon_ast.MExpr],
) -> @moon_ast.MExpr {
  let callee : @moon_ast.MExpr = @moon_ast.Var("f_" + func_idx.to_string())
  let call_args : Array[@moon_ast.MExpr] = [@moon_ast.Var("rt")]
  for arg in args {
    call_args.push(arg)
  }
  @moon_ast.Call(callee, call_args)
}

///|
/// Phase 7-indirect: 間接呼び出しの式を組み立てる。
/// 生成形は `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])(rt, args...)`。
/// callee は `Runtime` の `fn_sig_<sig_id>` 配列を `_ci_p & 0xFFFFF` で引いた
/// 関数値で、Printer が callee を括弧で包む（Legacy `emitter_func.mbt` の
/// CallIndirect と同じ表記）。`args` は Wasm の引数順（左から右）のまま渡し、
/// `rt` を第 1 引数として先頭に付ける。
fn lower_call_indirect_expr(
  sig_id : Int32,
  args : Array[@moon_ast.MExpr],
) -> @moon_ast.MExpr {
  let callee : @moon_ast.MExpr = @moon_ast.Index(
    @moon_ast.Field(@moon_ast.Var("rt"), "fn_sig_" + sig_id.to_string()),
    @moon_ast.Bin(
      @moon_ast.And,
      @moon_ast.Var("_ci_p"),
      @moon_ast.Lit(@moon_ast.MI32(0xFFFFF)),
    ),
  )
  let call_args : Array[@moon_ast.MExpr] = [@moon_ast.Var("rt")]
  for arg in args {
    call_args.push(arg)
  }
  @moon_ast.Call(callee, call_args)
}

///|
/// 二項演算を構造化 AST へ lower する（Legacy `emitter_func.mbt` の各 arm と
/// 同意味・同ヘルパ名）:
/// - `add/sub/mul/and/or/xor` は MoonBit の二項演算子（Legacy と同じ式形）
/// - `div/rem` は `@rt.*`（ゼロ除算・MIN/-1 の trap 文言は Legacy と同じ）
/// - `shl/shr_s/shr_u/rotl/rotr` は `@rt.*`（シフト量の下位 5/6 ビットマスクは
///   ヘルパ側の意味）
fn lower_bin_expr(
  op : @ssa.BinOp,
  lhs : @moon_ast.MExpr,
  rhs : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match op {
    I32Add => @moon_ast.Bin(@moon_ast.Add, lhs, rhs)
    I32Sub => @moon_ast.Bin(@moon_ast.Sub, lhs, rhs)
    I32Mul => @moon_ast.Bin(@moon_ast.Mul, lhs, rhs)
    I32And => @moon_ast.Bin(@moon_ast.And, lhs, rhs)
    I32Or => @moon_ast.Bin(@moon_ast.Or, lhs, rhs)
    I32Xor => @moon_ast.Bin(@moon_ast.Xor, lhs, rhs)
    I32DivS => rt_call("@rt.i32_div_s", [lhs, rhs])
    I32DivU => rt_call("@rt.i32_div_u", [lhs, rhs])
    I32RemS => rt_call("@rt.i32_rem_s", [lhs, rhs])
    I32RemU => rt_call("@rt.i32_rem_u", [lhs, rhs])
    I32Shl => rt_call("@rt.i32_shl", [lhs, rhs])
    I32ShrS => rt_call("@rt.i32_shr_s", [lhs, rhs])
    I32ShrU => rt_call("@rt.i32_shr_u", [lhs, rhs])
    I32Rotl => rt_call("@rt.i32_rotl", [lhs, rhs])
    I32Rotr => rt_call("@rt.i32_rotr", [lhs, rhs])
    I64Add => @moon_ast.Bin(@moon_ast.Add, lhs, rhs)
    I64Sub => @moon_ast.Bin(@moon_ast.Sub, lhs, rhs)
    I64Mul => @moon_ast.Bin(@moon_ast.Mul, lhs, rhs)
    I64And => @moon_ast.Bin(@moon_ast.And, lhs, rhs)
    I64Or => @moon_ast.Bin(@moon_ast.Or, lhs, rhs)
    I64Xor => @moon_ast.Bin(@moon_ast.Xor, lhs, rhs)
    I64DivS => rt_call("@rt.i64_div_s", [lhs, rhs])
    I64DivU => rt_call("@rt.i64_div_u", [lhs, rhs])
    I64RemS => rt_call("@rt.i64_rem_s", [lhs, rhs])
    I64RemU => rt_call("@rt.i64_rem_u", [lhs, rhs])
    I64Shl => rt_call("@rt.i64_shl", [lhs, rhs])
    I64ShrS => rt_call("@rt.i64_shr_s", [lhs, rhs])
    I64ShrU => rt_call("@rt.i64_shr_u", [lhs, rhs])
    I64Rotl => rt_call("@rt.i64_rotl", [lhs, rhs])
    I64Rotr => rt_call("@rt.i64_rotr", [lhs, rhs])
    // Phase 6: float 二項。AST も幅付き variant で 1 対 1 に対応する
    // （加減乗除は中置式、min/max/copysign は Printer が rt 呼び出しへ描画）。
    F32Add => @moon_ast.Bin(@moon_ast.F32Add, lhs, rhs)
    F32Sub => @moon_ast.Bin(@moon_ast.F32Sub, lhs, rhs)
    F32Mul => @moon_ast.Bin(@moon_ast.F32Mul, lhs, rhs)
    F32Div => @moon_ast.Bin(@moon_ast.F32Div, lhs, rhs)
    F32Min => @moon_ast.Bin(@moon_ast.F32Min, lhs, rhs)
    F32Max => @moon_ast.Bin(@moon_ast.F32Max, lhs, rhs)
    F32Copysign => @moon_ast.Bin(@moon_ast.F32Copysign, lhs, rhs)
    F64Add => @moon_ast.Bin(@moon_ast.F64Add, lhs, rhs)
    F64Sub => @moon_ast.Bin(@moon_ast.F64Sub, lhs, rhs)
    F64Mul => @moon_ast.Bin(@moon_ast.F64Mul, lhs, rhs)
    F64Div => @moon_ast.Bin(@moon_ast.F64Div, lhs, rhs)
    F64Min => @moon_ast.Bin(@moon_ast.F64Min, lhs, rhs)
    F64Max => @moon_ast.Bin(@moon_ast.F64Max, lhs, rhs)
    F64Copysign => @moon_ast.Bin(@moon_ast.F64Copysign, lhs, rhs)
    // SIMD S1: 構造化ノード。Printer が `@simd.v128_xor(l, r)` へ描画する。
    V128Xor => @moon_ast.Bin(@moon_ast.V128Xor, lhs, rhs)
    // SIMD S4a: v128 のビット演算と swizzle。実 API 名は and/or だけ末尾
    // アンダースコア付き（Printer が variant から確定形を出す）。
    V128And => @moon_ast.Bin(@moon_ast.V128And, lhs, rhs)
    V128AndNot => @moon_ast.Bin(@moon_ast.V128AndNot, lhs, rhs)
    V128Or => @moon_ast.Bin(@moon_ast.V128Or, lhs, rhs)
    I8x16Swizzle => @moon_ast.Bin(@moon_ast.I8x16Swizzle, lhs, rhs)
    // SIMD S4b: i8x16 の二項整数演算 11 命令。実 API 名は variant 名に対応
    // する `@simd.i8x16_*` で、Printer が確定する。
    I8x16Add => @moon_ast.Bin(@moon_ast.I8x16Add, lhs, rhs)
    I8x16AddSatS => @moon_ast.Bin(@moon_ast.I8x16AddSatS, lhs, rhs)
    I8x16AddSatU => @moon_ast.Bin(@moon_ast.I8x16AddSatU, lhs, rhs)
    I8x16Sub => @moon_ast.Bin(@moon_ast.I8x16Sub, lhs, rhs)
    I8x16SubSatS => @moon_ast.Bin(@moon_ast.I8x16SubSatS, lhs, rhs)
    I8x16SubSatU => @moon_ast.Bin(@moon_ast.I8x16SubSatU, lhs, rhs)
    I8x16MinS => @moon_ast.Bin(@moon_ast.I8x16MinS, lhs, rhs)
    I8x16MinU => @moon_ast.Bin(@moon_ast.I8x16MinU, lhs, rhs)
    I8x16MaxS => @moon_ast.Bin(@moon_ast.I8x16MaxS, lhs, rhs)
    I8x16MaxU => @moon_ast.Bin(@moon_ast.I8x16MaxU, lhs, rhs)
    I8x16AvgrU => @moon_ast.Bin(@moon_ast.I8x16AvgrU, lhs, rhs)
    // SIMD S4d: i16x8 の二項整数演算 13 命令。実 API 名は variant 名に対応
    // する `@simd.i16x8_*` で、Printer が確定する。
    I16x8Q15MulrSatS => @moon_ast.Bin(@moon_ast.I16x8Q15MulrSatS, lhs, rhs)
    I16x8Add => @moon_ast.Bin(@moon_ast.I16x8Add, lhs, rhs)
    I16x8AddSatS => @moon_ast.Bin(@moon_ast.I16x8AddSatS, lhs, rhs)
    I16x8AddSatU => @moon_ast.Bin(@moon_ast.I16x8AddSatU, lhs, rhs)
    I16x8Sub => @moon_ast.Bin(@moon_ast.I16x8Sub, lhs, rhs)
    I16x8SubSatS => @moon_ast.Bin(@moon_ast.I16x8SubSatS, lhs, rhs)
    I16x8SubSatU => @moon_ast.Bin(@moon_ast.I16x8SubSatU, lhs, rhs)
    I16x8Mul => @moon_ast.Bin(@moon_ast.I16x8Mul, lhs, rhs)
    I16x8MinS => @moon_ast.Bin(@moon_ast.I16x8MinS, lhs, rhs)
    I16x8MinU => @moon_ast.Bin(@moon_ast.I16x8MinU, lhs, rhs)
    I16x8MaxS => @moon_ast.Bin(@moon_ast.I16x8MaxS, lhs, rhs)
    I16x8MaxU => @moon_ast.Bin(@moon_ast.I16x8MaxU, lhs, rhs)
    I16x8AvgrU => @moon_ast.Bin(@moon_ast.I16x8AvgrU, lhs, rhs)
    // SIMD S4e: i32x4 の二項 7 命令と i64x2 の二項 3 命令。実 API 名は
    // variant 名に対応する `@simd.i32x4_*` / `@simd.i64x2_*` で、Printer が
    // 確定する。
    I32x4Add => @moon_ast.Bin(@moon_ast.I32x4Add, lhs, rhs)
    I32x4Sub => @moon_ast.Bin(@moon_ast.I32x4Sub, lhs, rhs)
    I32x4Mul => @moon_ast.Bin(@moon_ast.I32x4Mul, lhs, rhs)
    I32x4MinS => @moon_ast.Bin(@moon_ast.I32x4MinS, lhs, rhs)
    I32x4MinU => @moon_ast.Bin(@moon_ast.I32x4MinU, lhs, rhs)
    I32x4MaxS => @moon_ast.Bin(@moon_ast.I32x4MaxS, lhs, rhs)
    I32x4MaxU => @moon_ast.Bin(@moon_ast.I32x4MaxU, lhs, rhs)
    I64x2Add => @moon_ast.Bin(@moon_ast.I64x2Add, lhs, rhs)
    I64x2Sub => @moon_ast.Bin(@moon_ast.I64x2Sub, lhs, rhs)
    I64x2Mul => @moon_ast.Bin(@moon_ast.I64x2Mul, lhs, rhs)
  }
}

///|
/// 単項演算を AST の `Un` ノードへ lower する。SSI の `UnOp` と
/// `MUnOp` は 1 対 1 対応（variant 名も同一）。
fn lower_un_expr(op : @ssa.UnOp, operand : @moon_ast.MExpr) -> @moon_ast.MExpr {
  let unop = match op {
    I32Clz => @moon_ast.I32Clz
    I32Ctz => @moon_ast.I32Ctz
    I32Popcnt => @moon_ast.I32Popcnt
    I32Eqz => @moon_ast.I32Eqz
    I64Clz => @moon_ast.I64Clz
    I64Ctz => @moon_ast.I64Ctz
    I64Popcnt => @moon_ast.I64Popcnt
    I64Eqz => @moon_ast.I64Eqz
    I32WrapI64 => @moon_ast.I32WrapI64
    I32Extend8S => @moon_ast.I32Extend8S
    I32Extend16S => @moon_ast.I32Extend16S
    I64Extend8S => @moon_ast.I64Extend8S
    I64Extend16S => @moon_ast.I64Extend16S
    I64Extend32S => @moon_ast.I64Extend32S
    I64ExtendI32S => @moon_ast.I64ExtendI32S
    I64ExtendI32U => @moon_ast.I64ExtendI32U
    // Phase 6: float 単項（算術 14）。
    F32Abs => @moon_ast.F32Abs
    F32Neg => @moon_ast.F32Neg
    F32Ceil => @moon_ast.F32Ceil
    F32Floor => @moon_ast.F32Floor
    F32Trunc => @moon_ast.F32Trunc
    F32Nearest => @moon_ast.F32Nearest
    F32Sqrt => @moon_ast.F32Sqrt
    F64Abs => @moon_ast.F64Abs
    F64Neg => @moon_ast.F64Neg
    F64Ceil => @moon_ast.F64Ceil
    F64Floor => @moon_ast.F64Floor
    F64Trunc => @moon_ast.F64Trunc
    F64Nearest => @moon_ast.F64Nearest
    F64Sqrt => @moon_ast.F64Sqrt
    // Phase 6: 整数 → float 変換。
    F32ConvertI32S => @moon_ast.F32ConvertI32S
    F32ConvertI32U => @moon_ast.F32ConvertI32U
    F32ConvertI64S => @moon_ast.F32ConvertI64S
    F32ConvertI64U => @moon_ast.F32ConvertI64U
    F64ConvertI32S => @moon_ast.F64ConvertI32S
    F64ConvertI32U => @moon_ast.F64ConvertI32U
    F64ConvertI64S => @moon_ast.F64ConvertI64S
    F64ConvertI64U => @moon_ast.F64ConvertI64U
    // Phase 6: float → 整数 trunc（may_trap は lower_op が扱う）。
    I32TruncF32S => @moon_ast.I32TruncF32S
    I32TruncF32U => @moon_ast.I32TruncF32U
    I32TruncF64S => @moon_ast.I32TruncF64S
    I32TruncF64U => @moon_ast.I32TruncF64U
    I64TruncF32S => @moon_ast.I64TruncF32S
    I64TruncF32U => @moon_ast.I64TruncF32U
    I64TruncF64S => @moon_ast.I64TruncF64S
    I64TruncF64U => @moon_ast.I64TruncF64U
    // Phase 14: scalar trunc_sat。
    I32TruncSatF32S => @moon_ast.I32TruncSatF32S
    I32TruncSatF32U => @moon_ast.I32TruncSatF32U
    I32TruncSatF64S => @moon_ast.I32TruncSatF64S
    I32TruncSatF64U => @moon_ast.I32TruncSatF64U
    I64TruncSatF32S => @moon_ast.I64TruncSatF32S
    I64TruncSatF32U => @moon_ast.I64TruncSatF32U
    I64TruncSatF64S => @moon_ast.I64TruncSatF64S
    I64TruncSatF64U => @moon_ast.I64TruncSatF64U
    // Phase 6: 幅変換・ビット再解釈。
    F32DemoteF64 => @moon_ast.F32DemoteF64
    F64PromoteF32 => @moon_ast.F64PromoteF32
    I32ReinterpretF32 => @moon_ast.I32ReinterpretF32
    I64ReinterpretF64 => @moon_ast.I64ReinterpretF64
    F32ReinterpretI32 => @moon_ast.F32ReinterpretI32
    F64ReinterpretI64 => @moon_ast.F64ReinterpretI64
    // SIMD S4a: v128.not。
    V128Not => @moon_ast.V128Not
    // SIMD S4b: i8x16 の単項整数演算 3 命令。
    I8x16Abs => @moon_ast.I8x16Abs
    I8x16Neg => @moon_ast.I8x16Neg
    I8x16Popcnt => @moon_ast.I8x16Popcnt
    // SIMD S4d: i16x8 の単項整数演算 2 命令。
    I16x8Abs => @moon_ast.I16x8Abs
    I16x8Neg => @moon_ast.I16x8Neg
    // SIMD S4e: i32x4 / i64x2 の単項整数演算 4 命令。
    I32x4Abs => @moon_ast.I32x4Abs
    I32x4Neg => @moon_ast.I32x4Neg
    I64x2Abs => @moon_ast.I64x2Abs
    I64x2Neg => @moon_ast.I64x2Neg
  }
  @moon_ast.Un(unop, operand)
}

///|
/// eqz の結果を i32 0/1 へ変換する必要があるか（Legacy と同じ `@rt.b2i(...)`）。
fn un_result_is_bool(op : @ssa.UnOp) -> Bool {
  match op {
    I32Eqz | I64Eqz => true
    _ => false
  }
}

///|
/// 比較演算を AST の `Cmp` ノードへ lower する。SSI の `CmpOp` と
/// `MCmpOp` は 1 対 1 対応（variant 名も同一）。
fn lower_cmp_expr(
  op : @ssa.CmpOp,
  lhs : @moon_ast.MExpr,
  rhs : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  let cmpop = match op {
    I32Eq => @moon_ast.I32Eq
    I32Ne => @moon_ast.I32Ne
    I32LtS => @moon_ast.I32LtS
    I32LtU => @moon_ast.I32LtU
    I32GtS => @moon_ast.I32GtS
    I32GtU => @moon_ast.I32GtU
    I32LeS => @moon_ast.I32LeS
    I32LeU => @moon_ast.I32LeU
    I32GeS => @moon_ast.I32GeS
    I32GeU => @moon_ast.I32GeU
    I64Eq => @moon_ast.I64Eq
    I64Ne => @moon_ast.I64Ne
    I64LtS => @moon_ast.I64LtS
    I64LtU => @moon_ast.I64LtU
    I64GtS => @moon_ast.I64GtS
    I64GtU => @moon_ast.I64GtU
    I64LeS => @moon_ast.I64LeS
    I64LeU => @moon_ast.I64LeU
    I64GeS => @moon_ast.I64GeS
    I64GeU => @moon_ast.I64GeU
    // Phase 6: float 比較（IEEE 準拠。Bool → i32 は呼び出し側で b2i）。
    F32Eq => @moon_ast.F32Eq
    F32Ne => @moon_ast.F32Ne
    F32Lt => @moon_ast.F32Lt
    F32Gt => @moon_ast.F32Gt
    F32Le => @moon_ast.F32Le
    F32Ge => @moon_ast.F32Ge
    F64Eq => @moon_ast.F64Eq
    F64Ne => @moon_ast.F64Ne
    F64Lt => @moon_ast.F64Lt
    F64Gt => @moon_ast.F64Gt
    F64Le => @moon_ast.F64Le
    F64Ge => @moon_ast.F64Ge
  }
  @moon_ast.Cmp(cmpop, lhs, rhs)
}

///|
/// SIMD S4c: `@ssa.V128CmpKind` → `@moon_ast.MV128CmpKind` の 1 対 1 写像。
/// 36 値すべて形状・比較演算子・符号を variant 名のまま写す（lower で文字列を
/// 合成しない。実 API 名は Printer の `v128_cmp_api` が唯一の対応表）。
fn lower_v128_cmp_kind(kind : @ssa.V128CmpKind) -> @moon_ast.MV128CmpKind {
  match kind {
    I8x16Eq => @moon_ast.I8x16Eq
    I8x16Ne => @moon_ast.I8x16Ne
    I8x16LtS => @moon_ast.I8x16LtS
    I8x16LtU => @moon_ast.I8x16LtU
    I8x16GtS => @moon_ast.I8x16GtS
    I8x16GtU => @moon_ast.I8x16GtU
    I8x16LeS => @moon_ast.I8x16LeS
    I8x16LeU => @moon_ast.I8x16LeU
    I8x16GeS => @moon_ast.I8x16GeS
    I8x16GeU => @moon_ast.I8x16GeU
    I16x8Eq => @moon_ast.I16x8Eq
    I16x8Ne => @moon_ast.I16x8Ne
    I16x8LtS => @moon_ast.I16x8LtS
    I16x8LtU => @moon_ast.I16x8LtU
    I16x8GtS => @moon_ast.I16x8GtS
    I16x8GtU => @moon_ast.I16x8GtU
    I16x8LeS => @moon_ast.I16x8LeS
    I16x8LeU => @moon_ast.I16x8LeU
    I16x8GeS => @moon_ast.I16x8GeS
    I16x8GeU => @moon_ast.I16x8GeU
    I32x4Eq => @moon_ast.I32x4Eq
    I32x4Ne => @moon_ast.I32x4Ne
    I32x4LtS => @moon_ast.I32x4LtS
    I32x4LtU => @moon_ast.I32x4LtU
    I32x4GtS => @moon_ast.I32x4GtS
    I32x4GtU => @moon_ast.I32x4GtU
    I32x4LeS => @moon_ast.I32x4LeS
    I32x4LeU => @moon_ast.I32x4LeU
    I32x4GeS => @moon_ast.I32x4GeS
    I32x4GeU => @moon_ast.I32x4GeU
    I64x2Eq => @moon_ast.I64x2Eq
    I64x2Ne => @moon_ast.I64x2Ne
    I64x2LtS => @moon_ast.I64x2LtS
    I64x2GtS => @moon_ast.I64x2GtS
    I64x2LeS => @moon_ast.I64x2LeS
    I64x2GeS => @moon_ast.I64x2GeS
  }
}

///|
/// SIMD S4c: v128 整数比較を AST の `SimdCmp` ノードへ lower する。
/// 結果は V128 の lane マスクなので Bool→i32 の `@rt.b2i` 経路は通さない。
/// 引数は Wasm のスタック順 a → b をそのまま保持する。
fn lower_v128_cmp_expr(
  kind : @ssa.V128CmpKind,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdCmp(lower_v128_cmp_kind(kind), a, b)
}

///|
/// SIMD S4f: `@ssa.V128NarrowKind` → `@moon_ast.MV128NarrowKind` の 1 対 1
/// 写像。4 値すべて形状（入力幅 → 出力幅）と飽和の符号解釈を variant 名の
/// まま写す（実 API 名は Printer の `v128_narrow_api` が唯一の対応表）。
fn lower_v128_narrow_kind(
  kind : @ssa.V128NarrowKind,
) -> @moon_ast.MV128NarrowKind {
  match kind {
    I8x16I16x8S => @moon_ast.I8x16I16x8S
    I8x16I16x8U => @moon_ast.I8x16I16x8U
    I16x8I32x4S => @moon_ast.I16x8I32x4S
    I16x8I32x4U => @moon_ast.I16x8I32x4U
  }
}

///|
/// SIMD S4f: `@ssa.V128ExtendKind` → `@moon_ast.MV128ExtendKind` の 1 対 1
/// 写像。12 値すべて形状・low/high・符号/ゼロ拡張を variant 名のまま写す。
fn lower_v128_extend_kind(
  kind : @ssa.V128ExtendKind,
) -> @moon_ast.MV128ExtendKind {
  match kind {
    I16x8LowI8x16S => @moon_ast.I16x8LowI8x16S
    I16x8HighI8x16S => @moon_ast.I16x8HighI8x16S
    I16x8LowI8x16U => @moon_ast.I16x8LowI8x16U
    I16x8HighI8x16U => @moon_ast.I16x8HighI8x16U
    I32x4LowI16x8S => @moon_ast.I32x4LowI16x8S
    I32x4HighI16x8S => @moon_ast.I32x4HighI16x8S
    I32x4LowI16x8U => @moon_ast.I32x4LowI16x8U
    I32x4HighI16x8U => @moon_ast.I32x4HighI16x8U
    I64x2LowI32x4S => @moon_ast.I64x2LowI32x4S
    I64x2HighI32x4S => @moon_ast.I64x2HighI32x4S
    I64x2LowI32x4U => @moon_ast.I64x2LowI32x4U
    I64x2HighI32x4U => @moon_ast.I64x2HighI32x4U
  }
}

///|
/// SIMD S4f: `@ssa.V128ExtMulKind` → `@moon_ast.MV128ExtMulKind` の 1 対 1
/// 写像。12 値すべて形状・low/high・符号/ゼロ拡張を variant 名のまま写す
/// （`MV128ExtendKind` と variant 名が同じだが、戻り型の型注釈で
/// `MV128ExtMulKind` 側に解決される）。
fn lower_v128_extmul_kind(
  kind : @ssa.V128ExtMulKind,
) -> @moon_ast.MV128ExtMulKind {
  match kind {
    I16x8LowI8x16S => @moon_ast.I16x8LowI8x16S
    I16x8HighI8x16S => @moon_ast.I16x8HighI8x16S
    I16x8LowI8x16U => @moon_ast.I16x8LowI8x16U
    I16x8HighI8x16U => @moon_ast.I16x8HighI8x16U
    I32x4LowI16x8S => @moon_ast.I32x4LowI16x8S
    I32x4HighI16x8S => @moon_ast.I32x4HighI16x8S
    I32x4LowI16x8U => @moon_ast.I32x4LowI16x8U
    I32x4HighI16x8U => @moon_ast.I32x4HighI16x8U
    I64x2LowI32x4S => @moon_ast.I64x2LowI32x4S
    I64x2HighI32x4S => @moon_ast.I64x2HighI32x4S
    I64x2LowI32x4U => @moon_ast.I64x2LowI32x4U
    I64x2HighI32x4U => @moon_ast.I64x2HighI32x4U
  }
}

///|
/// SIMD S4f: `@ssa.V128ExtAddKind` → `@moon_ast.MV128ExtAddKind` の 1 対 1
/// 写像。4 値すべて形状（入力幅 → 出力幅）と符号/ゼロ拡張を variant 名の
/// まま写す。
fn lower_v128_extadd_kind(
  kind : @ssa.V128ExtAddKind,
) -> @moon_ast.MV128ExtAddKind {
  match kind {
    I16x8I8x16S => @moon_ast.I16x8I8x16S
    I16x8I8x16U => @moon_ast.I16x8I8x16U
    I32x4I16x8S => @moon_ast.I32x4I16x8S
    I32x4I16x8U => @moon_ast.I32x4I16x8U
  }
}

///|
/// SIMD S4f: narrow を AST の `SimdNarrow` ノードへ lower する。
/// 2 入力は Wasm のスタック順 a → b（a が出力の下位半分、b が上位半分）を
/// そのまま保持し、飽和は core simd library に任せる。
fn lower_v128_narrow_expr(
  kind : @ssa.V128NarrowKind,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdNarrow(lower_v128_narrow_kind(kind), a, b)
}

///|
/// SIMD S4f: extend を AST の `SimdExtend` ノードへ lower する。
/// 1 入力 v の下位/上位半分を符号/ゼロ拡張する（core simd library）。
fn lower_v128_extend_expr(
  kind : @ssa.V128ExtendKind,
  v : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdExtend(lower_v128_extend_kind(kind), v)
}

///|
/// SIMD S4f: extmul を AST の `SimdExtMul` ノードへ lower する。
/// 2 入力 a → b の下位/上位半分どうしを拡張して乗算する（core simd library）。
fn lower_v128_extmul_expr(
  kind : @ssa.V128ExtMulKind,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdExtMul(lower_v128_extmul_kind(kind), a, b)
}

///|
/// SIMD S4f: extadd_pairwise を AST の `SimdExtAddPairwise` ノードへ lower
/// する。1 入力 v の隣接 2 lane を拡張して加算する（core simd library）。
fn lower_v128_extadd_expr(
  kind : @ssa.V128ExtAddKind,
  v : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdExtAddPairwise(lower_v128_extadd_kind(kind), v)
}

///|
/// SIMD S4f: `i32x4.dot_i16x8_s` を AST の `SimdDot` ノードへ lower する。
/// 2 入力 a → b の i16 lane 隣接ペア積和を i32 lane へ入れる（飽和なし、
/// core simd library の `i16_pair_dot` が 2 の補数 wrap を担う）。
fn lower_v128_dot_expr(
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdDot(a, b)
}

///|
/// SIMD S5a: `@ssa.F32UnOp` → `@moon_ast.MV128FloatUnKind` の 1 対 1 写像。
/// 形状は f32x4 に固定で、演算（abs/neg/sqrt/ceil/floor/trunc/nearest）を
/// variant 名のまま写す（実 API 名は Printer の `v128_float_un_api` が唯一の
/// 対応表）。
fn lower_f32_un_kind(op : @ssa.F32UnOp) -> @moon_ast.MV128FloatUnKind {
  match op {
    Abs => @moon_ast.F32x4Abs
    Neg => @moon_ast.F32x4Neg
    Sqrt => @moon_ast.F32x4Sqrt
    Ceil => @moon_ast.F32x4Ceil
    Floor => @moon_ast.F32x4Floor
    Trunc => @moon_ast.F32x4Trunc
    Nearest => @moon_ast.F32x4Nearest
  }
}

///|
/// SIMD S5a: `@ssa.F64UnOp` → `@moon_ast.MV128FloatUnKind` の 1 対 1 写像。
/// 形状は f64x2 に固定。
fn lower_f64_un_kind(op : @ssa.F64UnOp) -> @moon_ast.MV128FloatUnKind {
  match op {
    Abs => @moon_ast.F64x2Abs
    Neg => @moon_ast.F64x2Neg
    Sqrt => @moon_ast.F64x2Sqrt
    Ceil => @moon_ast.F64x2Ceil
    Floor => @moon_ast.F64x2Floor
    Trunc => @moon_ast.F64x2Trunc
    Nearest => @moon_ast.F64x2Nearest
  }
}

///|
/// SIMD S5a: `@ssa.F32BinOp` → `@moon_ast.MV128FloatBinKind` の 1 対 1 写像。
/// 形状は f32x4 に固定で、演算（add/sub/mul/div/min/max/pmin/pmax）を
/// variant 名のまま写す（実 API 名は Printer の `v128_float_bin_api` が唯一の
/// 対応表）。
fn lower_f32_bin_kind(op : @ssa.F32BinOp) -> @moon_ast.MV128FloatBinKind {
  match op {
    Add => @moon_ast.F32x4Add
    Sub => @moon_ast.F32x4Sub
    Mul => @moon_ast.F32x4Mul
    Div => @moon_ast.F32x4Div
    Min => @moon_ast.F32x4Min
    Max => @moon_ast.F32x4Max
    Pmin => @moon_ast.F32x4Pmin
    Pmax => @moon_ast.F32x4Pmax
  }
}

///|
/// SIMD S5a: `@ssa.F64BinOp` → `@moon_ast.MV128FloatBinKind` の 1 対 1 写像。
/// 形状は f64x2 に固定。
fn lower_f64_bin_kind(op : @ssa.F64BinOp) -> @moon_ast.MV128FloatBinKind {
  match op {
    Add => @moon_ast.F64x2Add
    Sub => @moon_ast.F64x2Sub
    Mul => @moon_ast.F64x2Mul
    Div => @moon_ast.F64x2Div
    Min => @moon_ast.F64x2Min
    Max => @moon_ast.F64x2Max
    Pmin => @moon_ast.F64x2Pmin
    Pmax => @moon_ast.F64x2Pmax
  }
}

///|
/// SIMD S5a: `f32x4.splat` を AST の `SimdFloatSplat(F32x4, scalar)` へ lower
/// する。スカラーは F32 式（`Float`）で、再解釈・切り詰めは付けず実 API に
/// そのまま渡す。
fn lower_f32x4_splat_expr(scalar : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatSplat(@moon_ast.F32x4, scalar)
}

///|
/// SIMD S5a: `f64x2.splat` を AST の `SimdFloatSplat(F64x2, scalar)` へ lower
/// する。スカラーは F64 式（`Double`）で、そのまま渡す。
fn lower_f64x2_splat_expr(scalar : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatSplat(@moon_ast.F64x2, scalar)
}

///|
/// SIMD S5a: `f32x4.extract_lane` を AST の
/// `SimdFloatExtractLane(F32x4, v, lane)` へ lower する。結果は `Float`
/// そのまま（整数 extract のような reinterpret は付けない）。
fn lower_f32x4_extract_expr(
  v : @moon_ast.MExpr,
  lane : Int32,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatExtractLane(@moon_ast.F32x4, v, lane)
}

///|
/// SIMD S5a: `f64x2.extract_lane` を AST の
/// `SimdFloatExtractLane(F64x2, v, lane)` へ lower する。結果は `Double`
/// そのまま。
fn lower_f64x2_extract_expr(
  v : @moon_ast.MExpr,
  lane : Int32,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatExtractLane(@moon_ast.F64x2, v, lane)
}

///|
/// SIMD S5a: `f32x4.replace_lane` を AST の
/// `SimdFloatReplaceLane(F32x4, v, scalar, lane)` へ lower する。子は実 API の
/// `(value, replacement, lane)` 順と同じ v → scalar → lane で保持する。
fn lower_f32x4_replace_expr(
  v : @moon_ast.MExpr,
  scalar : @moon_ast.MExpr,
  lane : Int32,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatReplaceLane(@moon_ast.F32x4, v, scalar, lane)
}

///|
/// SIMD S5a: `f64x2.replace_lane` を AST の
/// `SimdFloatReplaceLane(F64x2, v, scalar, lane)` へ lower する。
fn lower_f64x2_replace_expr(
  v : @moon_ast.MExpr,
  scalar : @moon_ast.MExpr,
  lane : Int32,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatReplaceLane(@moon_ast.F64x2, v, scalar, lane)
}

///|
/// SIMD S6b: signaling NaN を quiet 化するヘルパ（`_w2m_quiet_f32x4`）の
/// 呼び出しで式を包む。ヘルパ定義は emitter_pkg が chunk に必要なときだけ
/// 先頭へ追加する。
fn quiet_f32x4_expr(inner : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_quiet_f32x4"), [inner])
}

///|
/// SIMD S6b: signaling NaN を quiet 化するヘルパ（`_w2m_quiet_f64x2`）の
/// 呼び出しで式を包む。
fn quiet_f64x2_expr(inner : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_quiet_f64x2"), [inner])
}

///|
/// SIMD S6b: f32x4.neg は符号ビットの XOR で実装するヘルパ `_w2m_neg_f32x4`
/// 呼び出しへ写像する（core simd の JS target の neg は sNaN を quiet 化する）。
fn neg_f32x4_expr(v : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_neg_f32x4"), [v])
}

///|
/// SIMD S6b: f64x2.neg を `_w2m_neg_f64x2` 呼び出しへ写像する。
fn neg_f64x2_expr(v : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_neg_f64x2"), [v])
}

///|
/// SIMD S6b: pmin(a, b) = if b < a then b else a を比較 + bitselect のヘルパ
/// `_w2m_pmin_f32x4` 呼び出しへ写像する。引数は a → b の順。
fn pmin_f32x4_expr(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_pmin_f32x4"), [a, b])
}

///|
/// SIMD S6b: pmax(a, b) = if b > a then b else a を `_w2m_pmax_f32x4` へ写像する。
fn pmax_f32x4_expr(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_pmax_f32x4"), [a, b])
}

///|
/// SIMD S6b: f64x2 の pmin を `_w2m_pmin_f64x2` 呼び出しへ写像する。
fn pmin_f64x2_expr(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_pmin_f64x2"), [a, b])
}

///|
/// SIMD S6b: f64x2 の pmax を `_w2m_pmax_f64x2` 呼び出しへ写像する。
fn pmax_f64x2_expr(a : @moon_ast.MExpr, b : @moon_ast.MExpr) -> @moon_ast.MExpr {
  @moon_ast.Call(@moon_ast.Var("_w2m_pmax_f64x2"), [a, b])
}

///|
/// SIMD S5a: f32x4 の単項演算（abs/neg/sqrt/ceil/floor/trunc/nearest）を
/// AST の `SimdFloatUn` へ lower する。`@simd.f32x4_*` の 1 呼び出し。
/// S6b: ceil/floor/trunc/nearest は signaling NaN を quiet 化しないため
/// `_w2m_quiet_f32x4(...)` で包む。abs/neg/sqrt は包まない。
fn lower_f32x4_un_expr(
  op : @ssa.F32UnOp,
  v : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  let inner = @moon_ast.SimdFloatUn(lower_f32_un_kind(op), v)
  match op {
    Ceil | Floor | Trunc | Nearest => quiet_f32x4_expr(inner)
    Neg => neg_f32x4_expr(v)
    Abs | Sqrt => inner
  }
}

///|
/// SIMD S5a: f64x2 の単項演算を AST の `SimdFloatUn` へ lower する。
/// `@simd.f64x2_*` の 1 呼び出し。S6b: ceil/floor/trunc/nearest は
/// `_w2m_quiet_f64x2(...)` で包む。abs/neg/sqrt は包まない。
fn lower_f64x2_un_expr(
  op : @ssa.F64UnOp,
  v : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  let inner = @moon_ast.SimdFloatUn(lower_f64_un_kind(op), v)
  match op {
    Ceil | Floor | Trunc | Nearest => quiet_f64x2_expr(inner)
    Neg => neg_f64x2_expr(v)
    Abs | Sqrt => inner
  }
}

///|
/// SIMD S5a: f32x4 の二項演算（add/sub/mul/div/min/max/pmin/pmax）を AST の
/// `SimdFloatBin` へ lower する。引数は Wasm のスタック順 a → b のまま保持し、
/// `@simd.f32x4_*` の 2 引数呼び出しになる。S6b: min/max は signaling NaN を
/// quiet 化しないため `_w2m_quiet_f32x4(...)` で包む。pmin/pmax は
/// `_w2m_pmin_f32x4(a, b)` / `_w2m_pmax_f32x4(a, b)` へ直接写像する。
/// add/sub/mul/div は包まない。
fn lower_f32x4_bin_expr(
  op : @ssa.F32BinOp,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match op {
    Pmin => pmin_f32x4_expr(a, b)
    Pmax => pmax_f32x4_expr(a, b)
    Min | Max =>
      quiet_f32x4_expr(@moon_ast.SimdFloatBin(lower_f32_bin_kind(op), a, b))
    Add | Sub | Mul | Div =>
      @moon_ast.SimdFloatBin(lower_f32_bin_kind(op), a, b)
  }
}

///|
/// SIMD S5a: f64x2 の二項演算を AST の `SimdFloatBin` へ lower する。
/// 引数は a → b のまま保持し、`@simd.f64x2_*` の 2 引数呼び出しになる。
/// S6b: min/max は `_w2m_quiet_f64x2(...)` で包む。pmin/pmax は
/// `_w2m_pmin_f64x2(a, b)` / `_w2m_pmax_f64x2(a, b)` へ直接写像する。
/// add/sub/mul/div は包まない。
fn lower_f64x2_bin_expr(
  op : @ssa.F64BinOp,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  match op {
    Pmin => pmin_f64x2_expr(a, b)
    Pmax => pmax_f64x2_expr(a, b)
    Min | Max =>
      quiet_f64x2_expr(@moon_ast.SimdFloatBin(lower_f64_bin_kind(op), a, b))
    Add | Sub | Mul | Div =>
      @moon_ast.SimdFloatBin(lower_f64_bin_kind(op), a, b)
  }
}

///|
/// SIMD S5b: `@ssa.FloatCmpOp` → `@moon_ast.MV128FloatCmpKind`（f32x4）の
/// 1 対 1 写像。6 演算子（eq/ne/lt/gt/le/ge）を variant 名のまま写す（実 API
/// 名は Printer の `v128_float_cmp_api` が唯一の対応表）。
fn lower_f32_cmp_kind(op : @ssa.FloatCmpOp) -> @moon_ast.MV128FloatCmpKind {
  match op {
    Eq => @moon_ast.F32x4Eq
    Ne => @moon_ast.F32x4Ne
    Lt => @moon_ast.F32x4Lt
    Gt => @moon_ast.F32x4Gt
    Le => @moon_ast.F32x4Le
    Ge => @moon_ast.F32x4Ge
  }
}

///|
/// SIMD S5b: `@ssa.FloatCmpOp` → `@moon_ast.MV128FloatCmpKind`（f64x2）の
/// 1 対 1 写像。
fn lower_f64_cmp_kind(op : @ssa.FloatCmpOp) -> @moon_ast.MV128FloatCmpKind {
  match op {
    Eq => @moon_ast.F64x2Eq
    Ne => @moon_ast.F64x2Ne
    Lt => @moon_ast.F64x2Lt
    Gt => @moon_ast.F64x2Gt
    Le => @moon_ast.F64x2Le
    Ge => @moon_ast.F64x2Ge
  }
}

///|
/// SIMD S5b: `@ssa.V128ConvertKind` → `@moon_ast.MV128FloatConvertKind` の
/// 1 対 1 写像。10 命令（demote / promote / trunc_sat ×4 / convert ×4）を
/// variant 名のまま写す（実 API 名は Printer の `v128_float_convert_api` が
/// 唯一の対応表）。
fn lower_v128_convert_kind(
  kind : @ssa.V128ConvertKind,
) -> @moon_ast.MV128FloatConvertKind {
  match kind {
    F32x4DemoteF64x2Zero => @moon_ast.F32x4DemoteF64x2Zero
    F64x2PromoteLowF32x4 => @moon_ast.F64x2PromoteLowF32x4
    I32x4TruncSatF32x4S => @moon_ast.I32x4TruncSatF32x4S
    I32x4TruncSatF32x4U => @moon_ast.I32x4TruncSatF32x4U
    I32x4TruncSatF64x2SZero => @moon_ast.I32x4TruncSatF64x2SZero
    I32x4TruncSatF64x2UZero => @moon_ast.I32x4TruncSatF64x2UZero
    F32x4ConvertI32x4S => @moon_ast.F32x4ConvertI32x4S
    F32x4ConvertI32x4U => @moon_ast.F32x4ConvertI32x4U
    F64x2ConvertLowI32x4S => @moon_ast.F64x2ConvertLowI32x4S
    F64x2ConvertLowI32x4U => @moon_ast.F64x2ConvertLowI32x4U
  }
}

///|
/// SIMD S5b: f32x4 の比較を AST の `SimdFloatCmp` へ lower する。引数は Wasm の
/// スタック順 a → b のまま保持し、`@simd.f32x4_*` の 2 引数呼び出しになる。
/// 結果は V128 の lane マスクで、int 化しない。
fn lower_f32x4_cmp_expr(
  op : @ssa.FloatCmpOp,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatCmp(lower_f32_cmp_kind(op), a, b)
}

///|
/// SIMD S5b: f64x2 の比較を AST の `SimdFloatCmp` へ lower する。引数は a → b の
/// まま保持し、`@simd.f64x2_*` の 2 引数呼び出しになる。
fn lower_f64x2_cmp_expr(
  op : @ssa.FloatCmpOp,
  a : @moon_ast.MExpr,
  b : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatCmp(lower_f64_cmp_kind(op), a, b)
}

///|
/// SIMD S5b: 浮動小数点 SIMD の変換（demote / promote / trunc_sat ×4 /
/// convert ×4）を AST の `SimdFloatConvert` へ lower する。1 入力 v の
/// `@simd.<api>(v)` 呼び出しになり、結果は V128 のまま。
fn lower_v128_convert_expr(
  kind : @ssa.V128ConvertKind,
  v : @moon_ast.MExpr,
) -> @moon_ast.MExpr {
  @moon_ast.SimdFloatConvert(lower_v128_convert_kind(kind), v)
}

///|
/// lower する定数。f32/f64 はビット保持リテラルへ写す
/// （十進小数へ変換してビットを失う経路は作らない。契約 §7.3）。
fn lower_const(lit : @ssa.ConstLit) -> @moon_ast.MLit {
  match lit {
    I32(v) => @moon_ast.MI32(v)
    I64(v) => @moon_ast.MI64(v)
    F32Bits(bits) => @moon_ast.MF32Bits(bits)
    F64Bits(bits) => @moon_ast.MF64Bits(bits)
    // SIMD S1: 16 バイトを LE 2 ワードのままビット保持する。
    V128(w0, w1) => @moon_ast.MLit::V128Bits(w0, w1)
    // Phase 7-ref: null は Legacy と同じ -1 sentinel。
    NullRef(_) => @moon_ast.MI32(-1)
  }
}

///|
/// SSA 値の決定的な変数名。関数引数は `p_<id>`、演算結果は `v_<id>`（契約 §8.2）。
fn value_name(id : @ssa.ValueId, param_count : Int32) -> String {
  if id.index >= 0 && id.index < param_count {
    "p_" + id.index.to_string()
  } else {
    "v_" + id.index.to_string()
  }
}

///|
/// 可変 local の決定的な変数名（Wasm の local index。契約 §8.4）。
fn local_name(idx : Int32) -> String {
  "l_" + idx.to_string()
}

///|
/// 値 ID の範囲検査。範囲外は LowerError（panic や誤変換を避ける）。
fn check_value_id(
  id : @ssa.ValueId,
  count : Int32,
  what : String,
) -> Unit raise LowerError {
  if id.index < 0 || id.index >= count {
    raise LowerError(
      "\{what}: value v_\{id.index} is out of range (values=\{count})",
    )
  }
}

///|
/// 値の型検査（範囲検査済みの ID に対して使う）。
fn check_value_type(
  fname : String,
  f : @ssa.Func,
  id : @ssa.ValueId,
  expected : @ssa.SType,
  what : String,
) -> Unit raise LowerError {
  let actual = f.values[id.index]
  if actual != expected {
    raise LowerError(
      "\{what} v_\{id.index} has type \{ssa_type_name(actual)}, expected \{ssa_type_name(expected)} (in \{fname})",
    )
  }
}

///|
/// local index の範囲検査。
fn check_local_index(
  fname : String,
  idx : Int32,
  n_locals : Int32,
) -> Unit raise LowerError {
  if idx < 0 || idx >= n_locals {
    raise LowerError(
      "local index \{idx} is out of range (locals = \{n_locals}) in \{fname}",
    )
  }
}

///|
/// local idx が `mutable_locals` に含まれることの検査。
fn require_mutable_local(
  fname : String,
  what : String,
  idx : Int32,
  is_mutable : FixedArray[Bool],
) -> Unit raise LowerError {
  if idx < 0 || idx >= is_mutable.length() || !is_mutable[idx] {
    raise LowerError(
      "phase 4 only lowers \{what} of mutable locals: local \{idx} is not in mutable_locals (in \{fname})",
    )
  }
}

///|
/// Phase 7-global: global op の添字・型検証。
/// - `gidx` は非負（定義 global の総数は Func 単体では持たないため上限は
///   root / Verifier 側の責務）。
/// - `ty` は lower 可能な型（i32/i64/f32/f64/v128）。ref 型の global は
///   lower しないため `lower_type` の LowerError で拒否する。
fn validate_global_op(
  ctx : LowerCtx,
  what : String,
  gidx : Int32,
  ty : @ssa.SType,
) -> Unit raise LowerError {
  if gidx < 0 {
    raise LowerError(
      "\{what}: global index \{gidx} is out of range (in \{ctx.fname})",
    )
  }
  let _ = lower_type(ctx.fname, "\{what} (global #\{gidx})", ty)
}

///|
/// Phase 7-call: `@ssa.Call` の検証。
/// - `func_idx` / `sig_id` / `slot` は非負（関数表・Runtime のシグネチャ表の
///   総数は Func 単体では持たないため、上限は root / Verifier 側の責務）。
/// - args 数 == param_types 数、results 数 == result_types 数。
/// - results は 0 個以上（多値結果はタプル分解 let で lower）。
/// - param_types / result_types は lower 可能な型（i32/i64/f32/f64/v128）。
///   ref 型の引数・結果は lower しない。
/// - 各 arg / result の ValueId が範囲内で、その値型が宣言型に一致する。
fn validate_call_op(
  ctx : LowerCtx,
  func_idx : Int32,
  sig_id : Int32,
  slot : Int32,
  param_types : Array[@ssa.SType],
  result_types : Array[@ssa.SType],
  args : Array[@ssa.ValueId],
  results : Array[@ssa.ValueId],
) -> Unit raise LowerError {
  if func_idx < 0 {
    raise LowerError(
      "call function index \{func_idx} is out of range (in \{ctx.fname})",
    )
  }
  if sig_id < 0 {
    raise LowerError(
      "call signature index \{sig_id} is out of range (in \{ctx.fname})",
    )
  }
  if slot < 0 {
    raise LowerError("call slot \{slot} is out of range (in \{ctx.fname})")
  }
  if args.length() != param_types.length() {
    raise LowerError(
      "call: \{args.length()} argument(s), expected \{param_types.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  if results.length() != result_types.length() {
    raise LowerError(
      "call: \{results.length()} result(s), expected \{result_types.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  for i, ty in param_types {
    check_value_id(args[i], ctx.n_values, "call argument in \{ctx.fname}")
    check_value_type(ctx.fname, ctx.f, args[i], ty, "call argument \{i}")
    let _ = lower_type(ctx.fname, "call parameter \{i}", ty)
  }
  for i, ty in result_types {
    check_value_id(results[i], ctx.n_values, "call result in \{ctx.fname}")
    check_value_type(ctx.fname, ctx.f, results[i], ty, "call result \{i}")
    let _ = lower_type(ctx.fname, "call result \{i}", ty)
  }
}

///|
/// Phase 7-indirect: `@ssa.CallIndirect` の検証。
/// - `table_idx` / `type_idx` / `sig_id` は非負（テーブル数・型数・canonical
///   signature 数は Func 単体では持たないため、上限は root / Verifier 側の
///   責務）。
/// - `index` は範囲内の値で型が I32。
/// - args 数 == param_types 数、results 数 == result_types 数、results は
///   0 個以上（多値結果はタプル分解 let で lower）。
/// - param_types / result_types は lower 可能な型（i32/i64/f32/f64/v128）。
///   ref 型の引数・結果は lower しない。
/// - 各 arg / result の ValueId が範囲内で、その値型が宣言型に一致すること。
fn validate_call_indirect_op(
  ctx : LowerCtx,
  table_idx : Int32,
  type_idx : Int32,
  sig_id : Int32,
  param_types : Array[@ssa.SType],
  result_types : Array[@ssa.SType],
  index : @ssa.ValueId,
  args : Array[@ssa.ValueId],
  results : Array[@ssa.ValueId],
) -> Unit raise LowerError {
  if table_idx < 0 {
    raise LowerError(
      "call_indirect table index \{table_idx} is out of range (in \{ctx.fname})",
    )
  }
  if type_idx < 0 {
    raise LowerError(
      "call_indirect type index \{type_idx} is out of range (in \{ctx.fname})",
    )
  }
  if sig_id < 0 {
    raise LowerError(
      "call_indirect signature index \{sig_id} is out of range (in \{ctx.fname})",
    )
  }
  check_value_id(index, ctx.n_values, "call_indirect index in \{ctx.fname}")
  check_value_type(ctx.fname, ctx.f, index, I32, "call_indirect index")
  if args.length() != param_types.length() {
    raise LowerError(
      "call_indirect: \{args.length()} argument(s), expected \{param_types.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  if results.length() != result_types.length() {
    raise LowerError(
      "call_indirect: \{results.length()} result(s), expected \{result_types.length()} (\{func_shape(ctx.fname, ctx.f)})",
    )
  }
  for i, ty in param_types {
    check_value_id(
      args[i],
      ctx.n_values,
      "call_indirect argument in \{ctx.fname}",
    )
    check_value_type(
      ctx.fname,
      ctx.f,
      args[i],
      ty,
      "call_indirect argument \{i}",
    )
    let _ = lower_type(ctx.fname, "call_indirect parameter \{i}", ty)
  }
  for i, ty in result_types {
    check_value_id(
      results[i],
      ctx.n_values,
      "call_indirect result in \{ctx.fname}",
    )
    check_value_type(
      ctx.fname,
      ctx.f,
      results[i],
      ty,
      "call_indirect result \{i}",
    )
    let _ = lower_type(ctx.fname, "call_indirect result \{i}", ty)
  }
}

///|
/// local index の型（パラメータ領域は `params`、それ以降は `locals`）。
fn local_type_at(f : @ssa.Func, param_count : Int32, idx : Int32) -> @ssa.SType {
  if idx < param_count {
    f.params[idx]
  } else {
    f.locals[idx - param_count]
  }
}

///|
/// 可変 local / 結果 slot の型別ゼロ値リテラル（design §4.4）。
/// v128 のゼロ値は 16 バイト全ゼロで、Printer が
/// `@simd.i32x4_const(0, 0, 0, 0)` へ描画する（`V128Bits(0L, 0L)`）。
/// f32/f64 のゼロ値は wasm の local 初期値と同じ **+0.0** のビット
/// （`0x00000000` / `0x0000000000000000`）で、-0.0 ではない。
fn zero_lit(_fname : String, _what : String, ty : @ssa.SType) -> @moon_ast.MLit {
  match ty {
    I32 => @moon_ast.MI32(0)
    I64 => @moon_ast.MI64(0L)
    F32 => @moon_ast.MF32Bits(0)
    F64 => @moon_ast.MF64Bits(0L)
    V128 => @moon_ast.V128Bits(0L, 0L)
    // Phase 7-ref: 参照型のゼロ値は null（-1 sentinel）。
    FuncRef | ExternRef => @moon_ast.MI32(-1)
  }
}

///|
pub impl Show for LowerError with fn output(self, logger) {
  match self {
    LowerError(msg) => logger.write_string(msg)
  }
}

///|
/// SSI の ConstLit の型。
fn const_lit_type(lit : @ssa.ConstLit) -> @ssa.SType {
  match lit {
    I32(_) => I32
    I64(_) => I64
    F32Bits(_) => F32
    F64Bits(_) => F64
    V128(_, _) => V128
    NullRef(ty) => ty
  }
}

///|
/// 合成ゼロ初期化のリテラルがゼロか（design §4.4）。
fn lower_zero_lit_ok(lit : @ssa.ConstLit) -> Bool {
  match lit {
    I32(0) | I64(0L) | F32Bits(0) | F64Bits(0) => true
    V128(0L, 0L) => true
    NullRef(_) => true
    _ => false
  }
}
